import Foundation

/// Reads and writes GeoJSON FeatureCollection documents.
public enum GeoJsonSpatialFormat {
    // MARK: Read

    public static func read(data: Data, options: SpatialImportOptions, progress: ((SpatialImportProgress) -> Void)? = nil) throws -> MapDocument {
        guard let root = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            throw SpatialDataError.invalidData("The GeoJSON file does not contain a JSON object.")
        }
        let transform = try ProjectionService.createImportTransform(options)
        let document = MapDocument()
        var features: [MapFeature] = []
        var coordinateCount = 0

        func checkLimits() throws {
            if features.count > options.maxFeatures { throw SpatialDataError.limitExceeded("GeoJSON import exceeded \(options.maxFeatures) features.") }
            if coordinateCount > options.maxCoordinates { throw SpatialDataError.limitExceeded("GeoJSON import exceeded \(options.maxCoordinates) coordinates.") }
        }

        func readPosition(_ raw: Any) throws -> GeoPoint? {
            guard let array = raw as? [Any], array.count >= 2, let lon = numeric(array[0]), let lat = numeric(array[1]) else {
                throw SpatialDataError.invalidData("GeoJSON contains an invalid coordinate position.")
            }
            coordinateCount += 1
            if coordinateCount > options.maxCoordinates { throw SpatialDataError.limitExceeded("GeoJSON import exceeded \(options.maxCoordinates) coordinates.") }
            if !lon.isFinite || !lat.isFinite {
                throw SpatialDataError.invalidData("GeoJSON contains a non-finite coordinate.")
            }
            return try transform(lon, lat)
        }

        func readRing(_ raw: Any) throws -> [GeoPoint] {
            guard let array = raw as? [Any] else { throw SpatialDataError.invalidData("GeoJSON contains an invalid ring.") }
            var ring: [GeoPoint] = []
            for item in array {
                if let point = try readPosition(item) { ring.append(point) }
            }
            return ring
        }

        func readGeometry(_ geometry: [String: Any], attributes: [String: String]) throws {
            guard let type = geometry["type"] as? String else { return }
            switch type {
            case "Point":
                if let coordinates = geometry["coordinates"], let point = try readPosition(coordinates) {
                    features.append(MapFeature(geometryType: .point, parts: [[point]], attributes: attributes))
                }
            case "MultiPoint":
                if let list = geometry["coordinates"] as? [Any] {
                    for item in list {
                        if let point = try readPosition(item) {
                            features.append(MapFeature(geometryType: .point, parts: [[point]], attributes: attributes))
                        }
                    }
                }
            case "LineString":
                if let coordinates = geometry["coordinates"] as? [Any] {
                    var line: [GeoPoint] = []
                    for item in coordinates { if let point = try readPosition(item) { line.append(point) } }
                    if !line.isEmpty { features.append(MapFeature(geometryType: .lineString, parts: [line], attributes: attributes)) }
                }
            case "MultiLineString":
                if let lines = geometry["coordinates"] as? [Any] {
                    var parts: [[GeoPoint]] = []
                    for lineRaw in lines {
                        guard let coordinates = lineRaw as? [Any] else { continue }
                        var line: [GeoPoint] = []
                        for item in coordinates { if let point = try readPosition(item) { line.append(point) } }
                        if !line.isEmpty { parts.append(line) }
                    }
                    if !parts.isEmpty { features.append(MapFeature(geometryType: .lineString, parts: parts, attributes: attributes)) }
                }
            case "Polygon":
                if let rings = geometry["coordinates"] as? [Any] {
                    var parts: [[GeoPoint]] = []
                    for ringRaw in rings {
                        let ring = try readRing(ringRaw)
                        if !ring.isEmpty { parts.append(ring) }
                    }
                    if !parts.isEmpty { features.append(MapFeature(geometryType: .polygon, parts: parts, attributes: attributes)) }
                }
            case "MultiPolygon":
                if let polygons = geometry["coordinates"] as? [Any] {
                    for polygonRaw in polygons {
                        guard let rings = polygonRaw as? [Any] else { continue }
                        var parts: [[GeoPoint]] = []
                        for ringRaw in rings {
                            let ring = try readRing(ringRaw)
                            if !ring.isEmpty { parts.append(ring) }
                        }
                        if !parts.isEmpty { features.append(MapFeature(geometryType: .polygon, parts: parts, attributes: attributes)) }
                    }
                }
            case "GeometryCollection":
                if let geometries = geometry["geometries"] as? [[String: Any]] {
                    for child in geometries { try readGeometry(child, attributes: attributes) }
                }
            default:
                break
            }
        }

        func readFeature(_ object: [String: Any]) throws {
            try checkLimits()
            let attributes = stringAttributes(object["properties"] as? [String: Any])
            if let geometry = object["geometry"] as? [String: Any] {
                try readGeometry(geometry, attributes: attributes)
            } else if let geometries = object["geometries"] as? [[String: Any]] {
                for geometry in geometries { try readGeometry(geometry, attributes: attributes) }
            }
            progress?(SpatialImportProgress(featuresRead: features.count, stage: "features"))
        }

        if let type = root["type"] as? String {
            switch type {
            case "FeatureCollection":
                if let list = root["features"] as? [[String: Any]] {
                    for item in list { try readFeature(item) }
                }
            case "Feature":
                try readFeature(root)
            case "GeometryCollection":
                try readGeometry(root, attributes: [:])
            default:
                // Bare geometry object (Point, LineString, Polygon, ...).
                try readGeometry(root, attributes: [:])
            }
        }
        document.features = features
        document.invalidateSpatialIndex()
        document.markContentChanged()
        return document
    }

    private static func numeric(_ raw: Any) -> Double? {
        if let number = raw as? NSNumber { return number.doubleValue }
        if let text = raw as? String { return Double(text) }
        return nil
    }

    private static func stringAttributes(_ raw: [String: Any]?) -> [String: String] {
        guard let raw = raw else { return [:] }
        var attributes: [String: String] = [:]
        for (key, value) in raw {
            if value is NSNull { continue }
            if let text = value as? String {
                attributes[key] = text
            } else if let number = value as? NSNumber {
                // Distinguish booleans from numbers (NSNumber bridges both).
                if CFGetTypeID(number) == CFBooleanGetTypeID() {
                    attributes[key] = number.boolValue ? "true" : "false"
                } else {
                    let doubleValue = number.doubleValue
                    attributes[key] = doubleValue == doubleValue.rounded() && abs(doubleValue) < 1e15
                        ? String(format: "%.0f", doubleValue) : String(doubleValue)
                }
            } else if let array = value as? [Any] {
                attributes[key] = array.map { "\($0)" }.joined(separator: ";")
            } else {
                attributes[key] = "\(value)"
            }
        }
        return attributes
    }

    // MARK: Write

    public static func write(document: MapDocument) throws -> Data {
        var features: [[String: Any]] = []
        for feature in document.features {
            let geometry = geometryObject(for: feature)
            let properties = feature.attributes
            features.append([
                "type": "Feature",
                "properties": properties,
                "geometry": geometry,
            ])
        }
        let root: [String: Any] = ["type": "FeatureCollection", "features": features]
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted])
    }

    private static func ringArray(_ ring: [GeoPoint]) -> [[Double]] {
        ring.map { [$0.longitude, $0.latitude] }
    }

    private static func geometryObject(for feature: MapFeature) -> [String: Any] {
        switch feature.geometryType {
        case .point:
            let point = feature.points.first ?? GeoPoint(longitude: 0, latitude: 0)
            return ["type": "Point", "coordinates": [point.longitude, point.latitude]]
        case .lineString:
            if feature.parts.count <= 1 {
                return ["type": "LineString", "coordinates": ringArray(feature.parts.first ?? [])]
            }
            return ["type": "MultiLineString", "coordinates": feature.parts.map { ringArray($0) }]
        case .polygon:
            return ["type": "Polygon", "coordinates": feature.parts.map { ringArray($0) }]
        }
    }
}

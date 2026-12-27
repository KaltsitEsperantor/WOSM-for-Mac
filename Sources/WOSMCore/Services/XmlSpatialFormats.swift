import Foundation
import WOSMNative

public enum SpatialDataError: LocalizedError {
    case unsupportedFormat(String)
    case invalidData(String)
    case limitExceeded(String)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let message), .invalidData(let message), .limitExceeded(let message), .io(let message):
            return message
        }
    }
}

// MARK: - GPX

public enum GpxSpatialFormat {
    public static func read(data: Data, options: SpatialImportOptions, progress: ((SpatialImportProgress) -> Void)? = nil) throws -> [MapFeature] {
        let root = try XmlReader.parse(data)
        let transform = try ProjectionService.createImportTransform(options)
        var features: [MapFeature] = []
        var coordinates = 0

        func point(from node: XmlNode) throws -> GeoPoint? {
            guard let latText = node.attribute("lat"), let lonText = node.attribute("lon"),
                  let lat = Double(latText), let lon = Double(lonText) else { return nil }
            coordinates += 1
            if coordinates > options.maxCoordinates { throw SpatialDataError.limitExceeded("GPX import exceeded \(options.maxCoordinates) coordinates.") }
            return try transform(lon, lat)
        }

        func attributes(of node: XmlNode) -> [String: String] {
            var result: [String: String] = [:]
            for child in node.children {
                let value = child.trimmedText
                if value.isEmpty { continue }
                if ["name", "desc", "sym", "type", "time", "ele", "cmt"].contains(child.localName) {
                    result[child.localName] = value
                }
            }
            return result
        }

        func append(_ feature: MapFeature) throws {
            features.append(feature)
            if features.count > options.maxFeatures { throw SpatialDataError.limitExceeded("GPX import exceeded \(options.maxFeatures) features.") }
        }

        var waypoints: [XmlNode] = []
        var routes: [XmlNode] = []
        var tracks: [XmlNode] = []
        root.descendants("wpt", into: &waypoints)
        root.descendants("rte", into: &routes)
        root.descendants("trk", into: &tracks)

        for wpt in waypoints {
            if let p = try point(from: wpt) {
                try append(MapFeature(geometryType: .point, parts: [[p]], attributes: attributes(of: wpt)))
            }
        }
        for rte in routes {
            var line: [GeoPoint] = []
            for pt in rte.children("rtept") { if let p = try point(from: pt) { line.append(p) } }
            if !line.isEmpty { try append(MapFeature(geometryType: .lineString, parts: [line], attributes: attributes(of: rte))) }
        }
        for trk in tracks {
            var parts: [[GeoPoint]] = []
            for seg in trk.children("trkseg") {
                var line: [GeoPoint] = []
                for pt in seg.children("trkpt") { if let p = try point(from: pt) { line.append(p) } }
                if !line.isEmpty { parts.append(line) }
            }
            if !parts.isEmpty { try append(MapFeature(geometryType: .lineString, parts: parts, attributes: attributes(of: trk))) }
            progress?(SpatialImportProgress(featuresRead: features.count, stage: "tracks"))
        }
        return features
    }

    public static func write(document: MapDocument) -> String {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        out += "<gpx version=\"1.1\" creator=\"WOSM\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n"
        for feature in document.features {
            let name = feature.attributes["name"]
            let desc = feature.attributes["description"] ?? feature.attributes["desc"]
            switch feature.geometryType {
            case .point:
                guard let p = feature.points.first else { continue }
                out += "  <wpt lat=\"\(GeoFormat.number(p.latitude))\" lon=\"\(GeoFormat.number(p.longitude))\">"
                if let name = name { out += "<name>\(XmlEscape.text(name))</name>" }
                if let desc = desc { out += "<desc>\(XmlEscape.text(desc))</desc>" }
                if let sym = feature.attributes["sym"] { out += "<sym>\(XmlEscape.text(sym))</sym>" }
                out += "</wpt>\n"
            case .lineString, .polygon:
                out += "  <trk>"
                if let name = name { out += "<name>\(XmlEscape.text(name))</name>" }
                if let desc = desc { out += "<desc>\(XmlEscape.text(desc))</desc>" }
                for part in feature.parts where !part.isEmpty {
                    out += "<trkseg>"
                    for p in part {
                        out += "<trkpt lat=\"\(GeoFormat.number(p.latitude))\" lon=\"\(GeoFormat.number(p.longitude))\"/>"
                    }
                    out += "</trkseg>"
                }
                out += "</trk>\n"
            }
        }
        out += "</gpx>\n"
        return out
    }
}

// MARK: - KML / KMZ

public enum KmlSpatialFormat {
    private static func parseCoordinates(_ text: String) -> [(lon: Double, lat: Double)] {
        var result: [(Double, Double)] = []
        let tuples = text.split(whereSeparator: { $0.isWhitespace })
        for tuple in tuples {
            let parts = tuple.split(separator: ",")
            if parts.count >= 2, let lon = Double(parts[0]), let lat = Double(parts[1]) {
                result.append((lon, lat))
            }
        }
        return result
    }

    public static func read(data: Data, options: SpatialImportOptions, progress: ((SpatialImportProgress) -> Void)? = nil) throws -> [MapFeature] {
        let root = try XmlReader.parse(data)
        let transform = try ProjectionService.createImportTransform(options)
        var features: [MapFeature] = []
        var coordinates = 0

        func convert(_ list: [(lon: Double, lat: Double)]) throws -> [GeoPoint] {
            var result: [GeoPoint] = []
            for item in list {
                coordinates += 1
                if coordinates > options.maxCoordinates { throw SpatialDataError.limitExceeded("KML import exceeded \(options.maxCoordinates) coordinates.") }
                result.append(try transform(item.lon, item.lat))
            }
            return result
        }

        func readGeometry(_ node: XmlNode, attributes: [String: String]) throws {
            switch node.localName {
            case "Point":
                if let coords = node.first("coordinates"), let first = parseCoordinates(coords.trimmedText).first {
                    let points = try convert([first])
                    if let p = points.first { features.append(MapFeature(geometryType: .point, parts: [[p]], attributes: attributes)) }
                }
            case "LineString", "LinearRing":
                if let coords = node.first("coordinates") {
                    let line = try convert(parseCoordinates(coords.trimmedText))
                    if line.count >= 2 && node.localName == "LineString" {
                        features.append(MapFeature(geometryType: .lineString, parts: [line], attributes: attributes))
                    }
                }
            case "Polygon":
                var parts: [[GeoPoint]] = []
                for boundary in node.children where boundary.localName == "outerBoundaryIs" || boundary.localName == "innerBoundaryIs" {
                    if let ring = boundary.descendants("LinearRing").first, let coords = ring.first("coordinates") {
                        let points = try convert(parseCoordinates(coords.trimmedText))
                        if !points.isEmpty { parts.append(points) }
                    }
                }
                if !parts.isEmpty { features.append(MapFeature(geometryType: .polygon, parts: parts, attributes: attributes)) }
            case "MultiGeometry":
                for child in node.children { try readGeometry(child, attributes: attributes) }
            default:
                break
            }
        }

        func readPlacemark(_ placemark: XmlNode) throws {
            var attributes: [String: String] = [:]
            if let name = placemark.first("name")?.trimmedText, !name.isEmpty { attributes["name"] = name }
            if let description = placemark.first("description")?.trimmedText, !description.isEmpty { attributes["description"] = description }
            for child in placemark.children where ["Point", "LineString", "Polygon", "MultiGeometry"].contains(child.localName) {
                try readGeometry(child, attributes: attributes)
            }
            if features.count > options.maxFeatures { throw SpatialDataError.limitExceeded("KML import exceeded \(options.maxFeatures) features.") }
            progress?(SpatialImportProgress(featuresRead: features.count, stage: "placemarks"))
        }

        var placemarks: [XmlNode] = []
        root.descendants("Placemark", into: &placemarks)
        for placemark in placemarks { try readPlacemark(placemark) }
        return features
    }

    public static func readKmz(data: Data, options: SpatialImportOptions, progress: ((SpatialImportProgress) -> Void)? = nil) throws -> [MapFeature] {
        var error: NSError?
        guard let entries = WOSMZipReadEntries(data, 64 * 1024 * 1024, 64, &error) as? [[String: Any]] else {
            throw SpatialDataError.invalidData("The KMZ archive could not be read: \(error?.localizedDescription ?? "invalid archive")")
        }
        let kmlEntry = entries.first { (($0["name"] as? String) ?? "").lowercased().hasSuffix(".kml") }
        guard let entry = kmlEntry, let kmlData = entry["data"] as? Data else {
            throw SpatialDataError.invalidData("The KMZ archive does not contain a KML file.")
        }
        return try read(data: kmlData, options: options, progress: progress)
    }

    public static func write(document: MapDocument) -> String {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        out += "<kml xmlns=\"http://www.opengis.net/kml/2.2\">\n  <Document>\n"
        for feature in document.features {
            out += "    <Placemark>\n"
            if let name = feature.attributes["name"] { out += "      <name>\(XmlEscape.text(name))</name>\n" }
            if let desc = feature.attributes["description"] { out += "      <description>\(XmlEscape.text(desc))</description>\n" }
            out += "      <Geometry>\n"
            out += geometryKML(feature)
            out += "      </Geometry>\n"
            out += "    </Placemark>\n"
        }
        out += "  </Document>\n</kml>\n"
        // KML does not allow a <Geometry> wrapper; emit clean placemarks instead.
        out = out.replacingOccurrences(of: "      <Geometry>\n", with: "").replacingOccurrences(of: "      </Geometry>\n", with: "")
        return out
    }

    private static func coordinatesKML(_ points: [GeoPoint]) -> String {
        points.map { "\(GeoFormat.number($0.longitude)),\(GeoFormat.number($0.latitude))" }.joined(separator: " ")
    }

    private static func geometryKML(_ feature: MapFeature) -> String {
        switch feature.geometryType {
        case .point:
            let p = feature.points.first ?? GeoPoint(longitude: 0, latitude: 0)
            return "        <Point><coordinates>\(GeoFormat.number(p.longitude)),\(GeoFormat.number(p.latitude))</coordinates></Point>\n"
        case .lineString:
            if feature.parts.count == 1 {
                return "        <LineString><coordinates>\(coordinatesKML(feature.parts[0]))</coordinates></LineString>\n"
            }
            var out = "        <MultiGeometry>\n"
            for part in feature.parts where !part.isEmpty {
                out += "          <LineString><coordinates>\(coordinatesKML(part))</coordinates></LineString>\n"
            }
            return out + "        </MultiGeometry>\n"
        case .polygon:
            guard let outer = feature.parts.first, !outer.isEmpty else { return "" }
            var out = "        <Polygon>\n          <outerBoundaryIs><LinearRing><coordinates>\(coordinatesKML(outer))</coordinates></LinearRing></outerBoundaryIs>\n"
            for hole in feature.parts.dropFirst() where !hole.isEmpty {
                out += "          <innerBoundaryIs><LinearRing><coordinates>\(coordinatesKML(hole))</coordinates></LinearRing></innerBoundaryIs>\n"
            }
            return out + "        </Polygon>\n"
        }
    }
}

// MARK: - GML

public enum GmlSpatialFormat {
    public static func read(data: Data, options: SpatialImportOptions, progress: ((SpatialImportProgress) -> Void)? = nil) throws -> [MapFeature] {
        let root = try XmlReader.parse(data)
        let transform = try ProjectionService.createImportTransform(options)
        var features: [MapFeature] = []
        var coordinates = 0

        func numbers(_ text: String) -> [Double] {
            text.split(whereSeparator: { $0.isWhitespace || $0 == "," }).compactMap { Double($0) }
        }

        func posList(_ node: XmlNode) -> [(Double, Double)] {
            var values: [Double] = []
            for child in node.children where ["posList", "pos", "coordinates"].contains(child.localName) {
                values.append(contentsOf: numbers(child.trimmedText))
            }
            var pairs: [(Double, Double)] = []
            var index = 0
            while index + 1 < values.count {
                pairs.append((values[index], values[index + 1]))
                index += 2
            }
            return pairs
        }

        func convert(_ node: XmlNode, _ pairs: [(Double, Double)]) throws -> [GeoPoint] {
            let srs = node.attribute("srsName") ?? ""
            let latFirst = srs.contains("::4326")
            var result: [GeoPoint] = []
            for (a, b) in pairs {
                coordinates += 1
                if coordinates > options.maxCoordinates { throw SpatialDataError.limitExceeded("GML import exceeded \(options.maxCoordinates) coordinates.") }
                result.append(try transform(latFirst ? b : a, latFirst ? a : b))
            }
            return result
        }

        func readGeometry(_ node: XmlNode) throws {
            switch node.localName {
            case "Point":
                let pairs = posList(node)
                if let p = try convert(node, pairs).first { features.append(MapFeature(geometryType: .point, parts: [[p]])) }
            case "LineString", "Curve":
                let pairs = posList(node)
                if pairs.count >= 2 { features.append(MapFeature(geometryType: .lineString, parts: [try convert(node, pairs)])) }
            case "Polygon", "Surface":
                var parts: [[GeoPoint]] = []
                for boundary in node.children where ["exterior", "outerBoundaryIs", "interior", "innerBoundaryIs"].contains(boundary.localName) {
                    let rings = boundary.descendants("LinearRing") + (boundary.localName == "LinearRing" ? [boundary] : [])
                    let ringNode = rings.first ?? boundary
                    let pairs = posList(ringNode)
                    if pairs.count >= 3 { parts.append(try convert(node, pairs)) }
                }
                if !parts.isEmpty { features.append(MapFeature(geometryType: .polygon, parts: parts)) }
            case "MultiGeometry", "GeometryCollection", "MultiSurface", "MultiCurve", "MultiPoint":
                for child in node.children where ["Point", "LineString", "Curve", "Polygon", "Surface", "MultiGeometry", "GeometryCollection", "MultiSurface", "MultiCurve", "MultiPoint"].contains(child.localName) {
                    try readGeometry(child)
                }
            default:
                break
            }
            if features.count > options.maxFeatures { throw SpatialDataError.limitExceeded("GML import exceeded \(options.maxFeatures) features.") }
        }

        // Collect top-level geometry elements in document order (skip nested ones).
        var topLevel: [XmlNode] = []
        let geometryNames: Set<String> = ["Point", "LineString", "Polygon", "MultiGeometry", "Curve", "Surface", "GeometryCollection", "MultiSurface", "MultiCurve", "MultiPoint"]
        func collect(_ node: XmlNode) {
            for child in node.children {
                if geometryNames.contains(child.localName) {
                    if !geometryNames.contains(node.localName) { topLevel.append(child) }
                } else {
                    collect(child)
                }
            }
        }
        collect(root)
        for geometry in topLevel { try readGeometry(geometry) }
        progress?(SpatialImportProgress(featuresRead: features.count, stage: "geometries"))
        return features
    }

    public static func write(document: MapDocument) -> String {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        out += "<gml:FeatureCollection xmlns:gml=\"http://www.opengis.net/gml\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\">\n"
        var index = 0
        for feature in document.features {
            index += 1
            out += "  <gml:featureMember><wosm:Feature xmlns:wosm=\"http://wosm.org/gml\" gml:id=\"f\(index)\">\n"
            if let name = feature.attributes["name"] { out += "    <wosm:name>\(XmlEscape.text(name))</wosm:name>\n" }
            out += "    <wosm:geometry>\n"
            switch feature.geometryType {
            case .point:
                if let p = feature.points.first {
                    out += "      <gml:Point srsName=\"EPSG:4326\"><gml:pos>\(GeoFormat.number(p.longitude)) \(GeoFormat.number(p.latitude))</gml:pos></gml:Point>\n"
                }
            case .lineString:
                if feature.parts.count == 1 {
                    out += lineString(feature.parts[0], indent: "      ") + "\n"
                } else {
                    out += "      <gml:MultiGeometry>\n"
                    for part in feature.parts { out += lineString(part, indent: "        ") + "\n" }
                    out += "      </gml:MultiGeometry>\n"
                }
            case .polygon:
                guard let outer = feature.parts.first else { break }
                out += "      <gml:Polygon srsName=\"EPSG:4326\">\n"
                out += "        <gml:exterior><gml:LinearRing><gml:posList>\(posList(outer))</gml:posList></gml:LinearRing></gml:exterior>\n"
                for hole in feature.parts.dropFirst() {
                    out += "        <gml:interior><gml:LinearRing><gml:posList>\(posList(hole))</gml:posList></gml:LinearRing></gml:interior>\n"
                }
                out += "      </gml:Polygon>\n"
            }
            out += "    </wosm:geometry>\n  </wosm:Feature></gml:featureMember>\n"
        }
        out += "</gml:FeatureCollection>\n"
        return out
    }

    private static func posList(_ points: [GeoPoint]) -> String {
        points.map { "\(GeoFormat.number($0.longitude)) \(GeoFormat.number($0.latitude))" }.joined(separator: " ")
    }

    private static func lineString(_ points: [GeoPoint], indent: String) -> String {
        "\(indent)<gml:LineString srsName=\"EPSG:4326\"><gml:posList>\(posList(points))</gml:posList></gml:LineString>"
    }
}

// MARK: - OSM XML

public enum OsmXmlFormat {
    private static func tags(_ node: XmlNode) -> [String: String] {
        var tags: [String: String] = [:]
        for tag in node.children("tag") {
            if let key = tag.attribute("k"), let value = tag.attribute("v") { tags[key] = value }
        }
        return tags
    }

    public static func read(data: Data, options: SpatialImportOptions, progress: ((SpatialImportProgress) -> Void)? = nil) throws -> MapDocument {
        let root = try XmlReader.parse(data)
        let transform = try ProjectionService.createImportTransform(options)
        let dataset = OsmDataset()
        var rawNodes: [Int64: (lat: Double, lon: Double, tags: [String: String], version: Int)] = [:]
        var referenced = Set<Int64>()
        var coordinateCount = 0

        for node in root.children("node") {
            guard let id = node.attribute("id").flatMap({ Int64($0) }),
                  let lat = node.attribute("lat").flatMap({ Double($0) }),
                  let lon = node.attribute("lon").flatMap({ Double($0) }) else { continue }
            rawNodes[id] = (lat, lon, tags(node), Int(node.attribute("version") ?? "1") ?? 1)
            coordinateCount += 1
            if coordinateCount > options.maxCoordinates { throw SpatialDataError.limitExceeded("OSM import exceeded \(options.maxCoordinates) coordinates.") }
        }

        let document = MapDocument()
        var features: [MapFeature] = []
        var point = GeoPoint(longitude: 0, latitude: 0)
        func convertNode(_ id: Int64) throws -> GeoPoint? {
            guard let raw = rawNodes[id] else { return nil }
            point = try transform(raw.lon, raw.lat)
            return point
        }

        for wayNode in root.children("way") {
            guard let id = wayNode.attribute("id").flatMap({ Int64($0) }) else { continue }
            var nodeIds: [Int64] = []
            var coords: [GeoPoint] = []
            var references: [OsmNodeReference] = []
            for nd in wayNode.children("nd") {
                guard let ref = nd.attribute("ref").flatMap({ Int64($0) }) else { continue }
                referenced.insert(ref)
                if let raw = rawNodes[ref], let p = try convertNode(ref) {
                    nodeIds.append(ref)
                    coords.append(p)
                    references.append(OsmNodeReference(id: ref, version: raw.version, point: p))
                }
            }
            if coords.count < 2 { continue }
            let wayTags = tags(wayNode)
            let closed = coords.count >= 4 && coords.first == coords.last
            let areaTags = ["building", "landuse", "natural", "leisure", "amenity", "boundary", "area"]
            let isArea = closed && (wayTags.keys.contains { areaTags.contains($0) } || wayTags["area"] == "yes" || !wayTags.isEmpty && coords.count >= 4 && wayTags.keys.contains("highway") == false)
            let geometry: MapGeometryType = isArea ? .polygon : .lineString
            let feature = MapFeature(
                geometryType: geometry,
                parts: [coords],
                attributes: wayTags,
                osm: OsmFeatureMetadata(primitiveType: .way, id: id, version: Int(wayNode.attribute("version") ?? "1") ?? 1, nodeReferences: references))
            features.append(feature)
            _ = nodeIds
            if features.count > options.maxFeatures { throw SpatialDataError.limitExceeded("OSM import exceeded \(options.maxFeatures) features.") }
            progress?(SpatialImportProgress(featuresRead: features.count, stage: "ways"))
        }

        for (id, raw) in rawNodes where !referenced.contains(id) && !raw.tags.isEmpty {
            guard let p = try convertNode(id) else { continue }
            features.append(MapFeature(
                geometryType: .point,
                parts: [[p]],
                attributes: raw.tags,
                osm: OsmFeatureMetadata(primitiveType: .node, id: id, version: raw.version, nodeReferences: [OsmNodeReference(id: id, version: raw.version, point: p)])))
        }
        for (id, raw) in rawNodes {
            guard let p = try convertNode(id) else { continue }
            dataset.nodes[id] = OsmNode(id: id, version: raw.version, point: p, tags: raw.tags)
        }
        for wayNode in root.children("way") {
            guard let id = wayNode.attribute("id").flatMap({ Int64($0) }) else { continue }
            let refs = wayNode.children("nd").compactMap { $0.attribute("ref").flatMap { Int64($0) } }
            dataset.ways[id] = OsmWay(id: id, version: Int(wayNode.attribute("version") ?? "1") ?? 1, nodeIds: refs, tags: tags(wayNode))
        }
        for relationNode in root.children("relation") {
            guard let id = relationNode.attribute("id").flatMap({ Int64($0) }) else { continue }
            var members: [OsmRelationMember] = []
            for member in relationNode.children("member") {
                guard let typeText = member.attribute("type"), let ref = member.attribute("ref").flatMap({ Int64($0) }) else { continue }
                if let type = OsmRelationMemberType(rawValue: typeText) {
                    members.append(OsmRelationMember(type: type, id: ref, role: member.attribute("role") ?? ""))
                }
            }
            dataset.relations[id] = OsmRelation(id: id, version: Int(relationNode.attribute("version") ?? "1") ?? 1, members: members, tags: tags(relationNode))
        }
        dataset.normalizeTemporaryIds()
        document.features = features
        document.osm = dataset
        document.invalidateSpatialIndex()
        document.markContentChanged()
        return document
    }

    /// Serializes the document to OSM XML, assigning new negative ids to objects without
    /// existing OSM metadata. Coordinates shared by features reuse a single node.
    public static func write(document: MapDocument) throws -> String {
        let dataset = OsmDataset()
        dataset.normalizeTemporaryIds()
        var nodeByCoordinate: [String: Int64] = [:]
        var nodeTagsById: [Int64: [String: String]] = [:]

        func key(_ p: GeoPoint) -> String {
            String(format: "%.7f,%.7f", p.latitude, p.longitude)
        }
        if let existing = document.osm {
            dataset.nextNodeId = min(-1, existing.nextNodeId)
            dataset.nextWayId = min(-1, existing.nextWayId)
            dataset.nextRelationId = min(-1, existing.nextRelationId)
        }

        for feature in document.features {
            switch feature.geometryType {
            case .point:
                guard let p = feature.points.first else { continue }
                let k = key(p)
                let nodeId: Int64
                if let existingId = nodeByCoordinate[k] {
                    nodeId = existingId
                } else if let meta = feature.osm, meta.primitiveType == .node, meta.id > 0 || meta.id < 0 {
                    nodeId = meta.id
                    if dataset.nodes[nodeId] == nil {
                        dataset.nodes[nodeId] = OsmNode(id: nodeId, version: meta.version, point: p, tags: feature.attributes)
                        if nodeId <= dataset.nextNodeId { dataset.nextNodeId = nodeId - 1 }
                    } else {
                        dataset.nodes[nodeId]?.point = p
                        dataset.nodes[nodeId]?.tags = feature.attributes
                    }
                    nodeByCoordinate[k] = nodeId
                } else {
                    nodeId = dataset.createNode(point: p, tags: feature.attributes, version: 1)
                    nodeByCoordinate[k] = nodeId
                }
                nodeTagsById[nodeId] = feature.attributes
                feature.osm = OsmFeatureMetadata(primitiveType: .node, id: nodeId, version: dataset.nodes[nodeId]?.version ?? 1)
            case .lineString, .polygon:
                var nodeIds: [Int64] = []
                var references: [OsmNodeReference] = []
                for part in feature.parts {
                    for (index, p) in part.enumerated() {
                        let k = key(p)
                        if let existing = nodeByCoordinate[k] {
                            _ = index
                            nodeIds.append(existing)
                            references.append(OsmNodeReference(id: existing, version: dataset.nodes[existing]?.version ?? 1, point: p))
                        } else {
                            let newId = dataset.createNode(point: p, tags: nil, version: 1)
                            nodeByCoordinate[k] = newId
                            nodeIds.append(newId)
                            references.append(OsmNodeReference(id: newId, version: 1, point: p))
                        }
                    }
                }
                guard nodeIds.count >= 2 else { continue }
                let wayId: Int64
                if let meta = feature.osm, meta.primitiveType == .way {
                    wayId = meta.id
                    if dataset.ways[wayId] == nil {
                        dataset.ways[wayId] = OsmWay(id: wayId, version: meta.version, nodeIds: nodeIds, tags: feature.attributes)
                        if wayId <= dataset.nextWayId { dataset.nextWayId = wayId - 1 }
                    } else {
                        dataset.ways[wayId]?.nodeIds = nodeIds
                        dataset.ways[wayId]?.tags = feature.attributes
                    }
                } else {
                    wayId = dataset.createWay(nodeIds: nodeIds, tags: feature.attributes, version: 1)
                }
                feature.osm = OsmFeatureMetadata(primitiveType: .way, id: wayId, version: dataset.ways[wayId]?.version ?? 1, nodeReferences: references)
            }
        }
        if let existing = document.osm {
            for (id, relation) in existing.relations where dataset.relations[id] == nil {
                dataset.relations[id] = relation.clone()
                if id <= dataset.nextRelationId { dataset.nextRelationId = id - 1 }
            }
        }
        document.osm = dataset

        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        out += "<osm version=\"0.6\" generator=\"WOSM-macOS\">\n"
        for id in dataset.nodes.keys.sorted() {
            guard let node = dataset.nodes[id] else { continue }
            out += "  <node id=\"\(node.id)\" version=\"\(node.version)\" lat=\"\(GeoFormat.number(node.point.latitude))\" lon=\"\(GeoFormat.number(node.point.longitude))\""
            if node.tags.isEmpty {
                out += "/>\n"
            } else {
                out += ">\n"
                for key in node.tags.keys.sorted() { out += "    <tag k=\"\(XmlEscape.attribute(key))\" v=\"\(XmlEscape.attribute(node.tags[key] ?? ""))\"/>\n" }
                out += "  </node>\n"
            }
        }
        for id in dataset.ways.keys.sorted() {
            guard let way = dataset.ways[id] else { continue }
            out += "  <way id=\"\(way.id)\" version=\"\(way.version)\">\n"
            for ref in way.nodeIds { out += "    <nd ref=\"\(ref)\"/>\n" }
            for key in way.tags.keys.sorted() { out += "    <tag k=\"\(XmlEscape.attribute(key))\" v=\"\(XmlEscape.attribute(way.tags[key] ?? ""))\"/>\n" }
            out += "  </way>\n"
        }
        for id in dataset.relations.keys.sorted() {
            guard let relation = dataset.relations[id] else { continue }
            out += "  <relation id=\"\(relation.id)\" version=\"\(relation.version)\">\n"
            for member in relation.members { out += "    <member type=\"\(member.type.rawValue)\" ref=\"\(member.id)\" role=\"\(XmlEscape.attribute(member.role))\"/>\n" }
            for key in relation.tags.keys.sorted() { out += "    <tag k=\"\(XmlEscape.attribute(key))\" v=\"\(XmlEscape.attribute(relation.tags[key] ?? ""))\"/>\n" }
            out += "  </relation>\n"
        }
        out += "</osm>\n"
        return out
    }
}

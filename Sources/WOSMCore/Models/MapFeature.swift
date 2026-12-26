import Foundation

public enum MapGeometryType: String, Codable {
    case point
    case lineString
    case polygon
}

public enum OsmPrimitiveType: String, Codable {
    case node
    case way
    case relation
}

/// OpenStreetMap identity carried by a feature once it is synchronized with an OSM dataset.
public final class OsmFeatureMetadata {
    public var primitiveType: OsmPrimitiveType
    public var id: Int64
    public var version: Int
    public var nodeReferences: [OsmNodeReference]

    public init(primitiveType: OsmPrimitiveType, id: Int64, version: Int = 1, nodeReferences: [OsmNodeReference] = []) {
        self.primitiveType = primitiveType
        self.id = id
        self.version = version
        self.nodeReferences = nodeReferences
    }

    public func clone() -> OsmFeatureMetadata {
        OsmFeatureMetadata(primitiveType: primitiveType, id: id, version: version, nodeReferences: nodeReferences)
    }
}

public struct OsmNodeReference: Hashable {
    public var id: Int64
    public var version: Int
    public var point: GeoPoint

    public init(id: Int64, version: Int, point: GeoPoint) {
        self.id = id
        self.version = version
        self.point = point
    }
}

/// A single editable vector feature. Reference semantics match the original C# class:
/// editors mutate features in place and identify them by `id`.
public final class MapFeature {
    public let id: String
    public var geometryType: MapGeometryType
    /// Each part is a coordinate list. A polygon may have an exterior ring and holes;
    /// a line normally has one part; a point has one part with one coordinate.
    public var parts: [[GeoPoint]]
    public var attributes: [String: String]
    public var osm: OsmFeatureMetadata?
    public var isHidden: Bool
    public var isSelected: Bool

    private var cachedBounds: GeoBounds?
    private var cachedCoordinateCount: Int?

    public init(
        id: String = MapFeature.newId(),
        geometryType: MapGeometryType = .point,
        parts: [[GeoPoint]] = [],
        attributes: [String: String] = [:],
        osm: OsmFeatureMetadata? = nil,
        isHidden: Bool = false,
        isSelected: Bool = false
    ) {
        self.id = id
        self.geometryType = geometryType
        self.parts = parts
        self.attributes = attributes
        self.osm = osm
        self.isHidden = isHidden
        self.isSelected = isSelected
    }

    /// 32-character lowercase hex identifier, matching .NET `Guid.NewGuid().ToString("N")`.
    public static func newId() -> String {
        return UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// All coordinates of all parts in order.
    public var points: [GeoPoint] {
        var result: [GeoPoint] = []
        result.reserveCapacity(coordinateCount)
        for part in parts { result.append(contentsOf: part) }
        return result
    }

    public var bounds: GeoBounds {
        if let cached = cachedBounds { return cached }
        let computed = GeoBounds.from(points: parts.joined())
        cachedBounds = computed
        return computed
    }

    public var coordinateCount: Int {
        if let cached = cachedCoordinateCount { return cached }
        let count = parts.reduce(0) { $0 + $1.count }
        cachedCoordinateCount = count
        return count
    }

    /// Must be called whenever `parts` is mutated so cached bounds/counts are recomputed.
    public func invalidateGeometry() {
        cachedBounds = nil
        cachedCoordinateCount = nil
    }

    public func clone() -> MapFeature {
        MapFeature(
            id: id,
            geometryType: geometryType,
            parts: parts.map { $0 },  // GeoPoint is a value type; inner arrays are value-copied
            attributes: attributes,
            osm: osm?.clone(),
            isHidden: isHidden,
            isSelected: isSelected)
    }
}

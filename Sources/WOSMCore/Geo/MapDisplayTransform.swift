import Foundation

public struct MapDisplayAlignmentOptions {
    public var projectionId: String
    public var customProjectionWkt: String
    public var offsetX: Double
    public var offsetY: Double

    public init(
        projectionId: String = ProjectionService.wgs84Id,
        customProjectionWkt: String = "",
        offsetX: Double = 0,
        offsetY: Double = 0
    ) {
        self.projectionId = projectionId
        self.customProjectionWkt = customProjectionWkt
        self.offsetX = offsetX
        self.offsetY = offsetY
    }
}

/// Maps document WGS 84 points to the displayed (possibly re-projected / offset) WGS 84 frame.
public final class MapDisplayTransform {
    public static let identity = MapDisplayTransform(
        documentToDisplay: { $0 },
        displayToDocument: { $0 })

    private let transformDocumentToDisplay: (GeoPoint) -> GeoPoint
    private let transformDisplayToDocument: (GeoPoint) -> GeoPoint

    private init(documentToDisplay: @escaping (GeoPoint) -> GeoPoint, displayToDocument: @escaping (GeoPoint) -> GeoPoint) {
        self.transformDocumentToDisplay = documentToDisplay
        self.transformDisplayToDocument = displayToDocument
    }

    public func documentToDisplay(_ point: GeoPoint) -> GeoPoint {
        transformDocumentToDisplay(point)
    }

    public func displayToDocument(_ point: GeoPoint) -> GeoPoint {
        transformDisplayToDocument(point)
    }

    /// Creates a transform; returns `.identity` for nil options or WGS 84 with zero offsets.
    /// Throws `ProjectionError` when the configured WKT is missing or invalid.
    public static func create(_ options: MapDisplayAlignmentOptions?) throws -> MapDisplayTransform {
        guard let options = options, !isIdentity(options) else { return identity }
        let projectionId = ProjectionService.normalizeProjectionId(options.projectionId)
        let customWkt = options.customProjectionWkt.trimmingCharacters(in: .whitespacesAndNewlines)
        let fromWgs84 = try ProjectionService.createCoordinateTransform(
            sourceProjectionId: ProjectionService.wgs84Id, targetProjectionId: projectionId, targetCustomWkt: customWkt)
        let toWgs84 = try ProjectionService.createCoordinateTransform(
            sourceProjectionId: projectionId, targetProjectionId: ProjectionService.wgs84Id, sourceCustomWkt: customWkt)
        let offsetX = options.offsetX
        let offsetY = options.offsetY
        return MapDisplayTransform(
            documentToDisplay: { point in
                guard point.isValid else { return point }
                let projected = fromWgs84(point.longitude, point.latitude)
                let display = toWgs84(projected.x + offsetX, projected.y + offsetY)
                return clampDisplayPoint(display.x, display.y)
            },
            displayToDocument: { point in
                guard point.isValid else { return point }
                let projected = fromWgs84(point.longitude, point.latitude)
                let document = toWgs84(projected.x - offsetX, projected.y - offsetY)
                return clampDisplayPoint(document.x, document.y)
            })
    }

    /// Non-throwing convenience used by the UI; falls back to identity on bad configuration.
    public static func createOrIdentity(_ options: MapDisplayAlignmentOptions?) -> MapDisplayTransform {
        (try? create(options)) ?? identity
    }

    private static func isIdentity(_ options: MapDisplayAlignmentOptions) -> Bool {
        ProjectionService.normalizeProjectionId(options.projectionId) == ProjectionService.wgs84Id
            && abs(options.offsetX) < Double.leastNonzeroMagnitude
            && abs(options.offsetY) < Double.leastNonzeroMagnitude
    }

    private static func clampDisplayPoint(_ longitude: Double, _ latitude: Double) -> GeoPoint {
        guard longitude.isFinite, latitude.isFinite else {
            return GeoPoint(longitude: .nan, latitude: .nan)
        }
        return GeoPoint(
            longitude: min(max(longitude, -180.0), 180.0),
            latitude: GeoConverter.clampLatitude(latitude))
    }
}

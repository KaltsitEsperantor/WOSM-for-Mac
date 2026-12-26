import Foundation

/// Offset in meters from a `LocalMetricFrame` origin; X grows eastward, Y grows northward.
public struct LocalPoint: Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Equirectangular metric frame around an origin. The longitude scale is fixed at the origin
/// latitude, so the frame is only accurate for geometry spanning a few kilometers around it.
public struct LocalMetricFrame {
    public static let earthRadiusMeters: Double = 6378137.0

    public let origin: GeoPoint
    public let metersPerDegreeLongitude: Double
    public let metersPerDegreeLatitude: Double

    public init(origin: GeoPoint, metersPerDegreeLongitude: Double, metersPerDegreeLatitude: Double) {
        self.origin = origin
        self.metersPerDegreeLongitude = metersPerDegreeLongitude
        self.metersPerDegreeLatitude = metersPerDegreeLatitude
    }

    public static func create(origin: GeoPoint) -> LocalMetricFrame {
        let latitudeRadians = GeoConverter.clampLatitude(origin.latitude) * .pi / 180.0
        let metersPerDegreeLatitude = earthRadiusMeters * .pi / 180.0
        let metersPerDegreeLongitude = metersPerDegreeLatitude * cos(latitudeRadians)
        return LocalMetricFrame(origin: origin, metersPerDegreeLongitude: metersPerDegreeLongitude, metersPerDegreeLatitude: metersPerDegreeLatitude)
    }

    public func project(_ point: GeoPoint) -> LocalPoint {
        LocalPoint(
            x: (point.longitude - origin.longitude) * metersPerDegreeLongitude,
            y: (point.latitude - origin.latitude) * metersPerDegreeLatitude)
    }

    public func unproject(_ point: LocalPoint) -> GeoPoint {
        let longitudeOffset = abs(metersPerDegreeLongitude) <= Double.ulpOfOne ? 0 : point.x / metersPerDegreeLongitude
        return GeoPoint(
            longitude: min(max(origin.longitude + longitudeOffset, -180.0), 180.0),
            latitude: GeoConverter.clampLatitude(origin.latitude + point.y / metersPerDegreeLatitude))
    }

    public func delta(from start: GeoPoint, to end: GeoPoint) -> LocalPoint {
        LocalPoint(
            x: (end.longitude - start.longitude) * metersPerDegreeLongitude,
            y: (end.latitude - start.latitude) * metersPerDegreeLatitude)
    }
}

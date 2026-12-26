import Foundation

/// A WGS 84 longitude/latitude pair in degrees.
///
/// Mirrors `WPF_OpenStreetmap_Editor.Models.GeoPoint`. The field order in the
/// initializer follows the original constructor `(Longitude, Latitude)`.
public struct GeoPoint: Hashable, Codable, CustomStringConvertible {
    public var longitude: Double
    public var latitude: Double

    public init(longitude: Double, latitude: Double) {
        self.longitude = longitude
        self.latitude = latitude
    }

    /// Valid when both components are finite and inside the legal degree ranges.
    public var isValid: Bool {
        longitude.isFinite && latitude.isFinite
            && longitude >= -180 && longitude <= 180
            && latitude >= -90 && latitude <= 90
    }

    public var description: String {
        "GeoPoint(longitude: \(longitude), latitude: \(latitude))"
    }

    /// JSON uses the same PascalCase names as the original .NET serializer.
    private enum CodingKeys: String, CodingKey {
        case longitude = "Longitude"
        case latitude = "Latitude"
    }
}

/// Axis-aligned geographic rectangle. An empty rectangle is represented with NaN values.
public struct GeoBounds: Hashable, CustomStringConvertible {
    public var minLongitude: Double
    public var minLatitude: Double
    public var maxLongitude: Double
    public var maxLatitude: Double

    public init(minLongitude: Double, minLatitude: Double, maxLongitude: Double, maxLatitude: Double) {
        self.minLongitude = minLongitude
        self.minLatitude = minLatitude
        self.maxLongitude = maxLongitude
        self.maxLatitude = maxLatitude
    }

    /// An "empty" rectangle built from NaN values.
    public static let invalid = GeoBounds(
        minLongitude: .nan, minLatitude: .nan, maxLongitude: .nan, maxLatitude: .nan)

    public var isValid: Bool {
        minLongitude.isFinite && minLatitude.isFinite && maxLongitude.isFinite && maxLatitude.isFinite
            && minLongitude <= maxLongitude && minLatitude <= maxLatitude
    }

    public var center: GeoPoint {
        GeoPoint(
            longitude: (minLongitude + maxLongitude) / 2.0,
            latitude: (minLatitude + maxLatitude) / 2.0)
    }

    public func intersects(_ other: GeoBounds) -> Bool {
        minLongitude <= other.maxLongitude
            && maxLongitude >= other.minLongitude
            && minLatitude <= other.maxLatitude
            && maxLatitude >= other.minLatitude
    }

    /// Smallest bounds covering every valid point; `.invalid` when none are valid.
    public static func from(points: [GeoPoint]) -> GeoBounds {
        var hasPoint = false
        var minLon = Double.greatestFiniteMagnitude
        var minLat = Double.greatestFiniteMagnitude
        var maxLon = -Double.greatestFiniteMagnitude
        var maxLat = -Double.greatestFiniteMagnitude
        for point in points where point.isValid {
            hasPoint = true
            minLon = min(minLon, point.longitude)
            minLat = min(minLat, point.latitude)
            maxLon = max(maxLon, point.longitude)
            maxLat = max(maxLat, point.latitude)
        }
        return hasPoint ? GeoBounds(minLongitude: minLon, minLatitude: minLat, maxLongitude: maxLon, maxLatitude: maxLat) : .invalid
    }

    public static func from<S: Sequence>(points: S) -> GeoBounds where S.Element == GeoPoint {
        var hasPoint = false
        var minLon = Double.greatestFiniteMagnitude
        var minLat = Double.greatestFiniteMagnitude
        var maxLon = -Double.greatestFiniteMagnitude
        var maxLat = -Double.greatestFiniteMagnitude
        for point in points where point.isValid {
            hasPoint = true
            minLon = min(minLon, point.longitude)
            minLat = min(minLat, point.latitude)
            maxLon = max(maxLon, point.longitude)
            maxLat = max(maxLat, point.latitude)
        }
        return hasPoint ? GeoBounds(minLongitude: minLon, minLatitude: minLat, maxLongitude: maxLon, maxLatitude: maxLat) : .invalid
    }

    public var description: String {
        "GeoBounds(minLon: \(minLongitude), minLat: \(minLatitude), maxLon: \(maxLongitude), maxLat: \(maxLatitude))"
    }
}

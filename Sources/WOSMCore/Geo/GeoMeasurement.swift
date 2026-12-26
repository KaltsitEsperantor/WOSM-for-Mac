import Foundation

/// Great-circle measurements on a sphere of mean Earth radius, plus unit formatting.
public enum GeoMeasurement {
    public static let earthRadiusMeters: Double = 6_371_008.8

    public static func distanceMeters(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let latA = toRadians(a.latitude)
        let latB = toRadians(b.latitude)
        let sinHalfLat = sin((latB - latA) / 2.0)
        let sinHalfLon = sin(toRadians(b.longitude - a.longitude) / 2.0)
        let h = sinHalfLat * sinHalfLat + cos(latA) * cos(latB) * sinHalfLon * sinHalfLon
        return 2.0 * earthRadiusMeters * asin(sqrt(min(1.0, h)))
    }

    /// Initial bearing from `from` to `to` in degrees: 0 = north, 90 = east.
    public static func bearingDegrees(from: GeoPoint, to: GeoPoint) -> Double {
        let latFrom = toRadians(from.latitude)
        let latTo = toRadians(to.latitude)
        let deltaLon = toRadians(to.longitude - from.longitude)
        let y = sin(deltaLon) * cos(latTo)
        let x = cos(latFrom) * sin(latTo) - sin(latFrom) * cos(latTo) * cos(deltaLon)
        let degrees = atan2(y, x) * 180.0 / .pi
        return (degrees + 360.0).truncatingRemainder(dividingBy: 360.0)
    }

    public static func lengthMeters(_ points: [GeoPoint]) -> Double {
        var length = 0.0
        if points.count < 2 { return 0 }
        for i in 1..<points.count {
            length += distanceMeters(points[i - 1], points[i])
        }
        return length
    }

    /// Spherical excess area (Chamberlain & Duquette). The ring may be open or closed and wound
    /// either way; rings crossing the antimeridian are not handled.
    public static func areaSquareMeters(_ ring: [GeoPoint]) -> Double {
        let count = (ring.count > 1 && ring[0] == ring[ring.count - 1]) ? ring.count - 1 : ring.count
        if count < 3 || Set(ring.prefix(count)).count < 3 { return 0.0 }
        var sum = 0.0
        for i in 0..<count {
            let previous = ring[(i + count - 1) % count]
            let next = ring[(i + 1) % count]
            sum += toRadians(next.longitude - previous.longitude) * sin(toRadians(ring[i].latitude))
        }
        return abs(sum) * earthRadiusMeters * earthRadiusMeters / 2.0
    }

    /// `12.3 m`, `123 m`, `1.23 km` — thresholds use the rounded value.
    public static func formatLength(_ meters: Double) -> String {
        if roundHalfAway(meters, digits: 1) < 100 { return String(format: "%.1f m", meters) }
        if roundHalfAway(meters, digits: 0) < 1000 { return String(format: "%.0f m", meters) }
        return String(format: "%.2f km", meters / 1000.0)
    }

    /// `1234 m²`, `1.23 ha`, `1.23 km²`.
    public static func formatArea(_ squareMeters: Double) -> String {
        if roundHalfAway(squareMeters, digits: 0) < 10_000 { return String(format: "%.0f m²", squareMeters) }
        if squareMeters < 1_000_000 { return String(format: "%.2f ha", squareMeters / 10_000.0) }
        return String(format: "%.2f km²", squareMeters / 1_000_000.0)
    }

    private static func toRadians(_ degrees: Double) -> Double { degrees * .pi / 180.0 }

    /// MidpointRounding.AwayFromZero, matching .NET formatting thresholds.
    private static func roundHalfAway(_ value: Double, digits: Int) -> Double {
        let factor = pow(10.0, Double(digits))
        let scaled = value * factor
        let rounded = scaled >= 0 ? floor(scaled + 0.5) : ceil(scaled - 0.5)
        return rounded / factor
    }
}

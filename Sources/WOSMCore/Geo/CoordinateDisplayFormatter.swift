import Foundation

/// Formats pointer coordinates for the status bar: DDD°MM′SS.s″ when |latitude| >= 1°,
/// otherwise six-decimal degrees.
public enum CoordinateDisplayFormatter {
    public static func format(_ location: GeoPoint) -> String {
        let latDir: Character = location.latitude >= 0 ? "N" : "S"
        let lonDir: Character = location.longitude >= 0 ? "E" : "W"
        let lat = abs(location.latitude)
        let lon = abs(location.longitude)
        if lat >= 1.0 {
            let latDeg = Int(lat)
            let latMin = Int((lat - Double(latDeg)) * 60)
            let latSec = (lat - Double(latDeg) - Double(latMin) / 60.0) * 3600
            let lonDeg = Int(lon)
            let lonMin = Int((lon - Double(lonDeg)) * 60)
            let lonSec = (lon - Double(lonDeg) - Double(lonMin) / 60.0) * 3600
            return String(format: "%02d°%02d′%04.1f″%@  %03d°%02d′%04.1f″%@",
                          latDeg, latMin, latSec, String(latDir), lonDeg, lonMin, lonSec, String(lonDir))
        }
        return String(format: "Lat: %.6f°%@  Lon: %.6f°%@", lat, String(latDir), lon, String(lonDir))
    }
}

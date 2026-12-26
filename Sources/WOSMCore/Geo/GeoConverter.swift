import Foundation

/// Geographic coordinates <-> Slippy Map tile / world-pixel coordinates (Web Mercator EPSG:3857).
public enum GeoConverter {
    /// Standard tile size in pixels.
    public static let tileSize: Int = 256
    /// Web Mercator latitude limit in degrees.
    public static let maxLatitude: Double = 85.05112878
    public static let minZoom: Int = 0
    public static let maxZoom: Int = 22

    public static func clampLatitude(_ latitude: Double) -> Double {
        max(min(latitude, maxLatitude), -maxLatitude)
    }

    /// Number of tiles per axis at a zoom level (2^zoom).
    public static func tileCount(zoom: Int) -> Int {
        1 << zoom
    }

    /// Longitude/latitude -> Slippy tile index.
    public static func latLonToTileXY(latitude: Double, longitude: Double, zoom: Int) -> (tileX: Int, tileY: Int) {
        let n = Double(tileCount(zoom: zoom))
        let latRad = clampLatitude(latitude) * .pi / 180.0
        let tileX = Int(floor((longitude + 180.0) / 360.0 * n))
        let tileY = Int(floor((1.0 - log(tan(latRad) + 1.0 / cos(latRad)) / .pi) / 2.0 * n))
        return (tileX, tileY)
    }

    /// Longitude/latitude -> world pixel coordinates (0 ... worldSize) at the zoom level.
    public static func latLonToPixelXY(latitude: Double, longitude: Double, zoom: Int) -> (pixelX: Double, pixelY: Double) {
        let n = Double(tileCount(zoom: zoom))
        let world = Double(tileSize) * n
        let latRad = clampLatitude(latitude) * .pi / 180.0
        let px = (longitude + 180.0) / 360.0 * world
        let py = (1.0 - log(tan(latRad) + 1.0 / cos(latRad)) / .pi) / 2.0 * world
        return (px, py)
    }

    /// Ground resolution in meters per screen pixel (Web Mercator) at a latitude and zoom.
    public static func metersPerPixel(latitude: Double, zoom: Int) -> Double {
        let equatorialCircumferenceMeters = 2.0 * Double.pi * 6378137.0
        let latRad = clampLatitude(latitude) * .pi / 180.0
        return equatorialCircumferenceMeters * cos(latRad) / (Double(tileSize) * Double(tileCount(zoom: zoom)))
    }

    /// World pixel coordinates -> longitude/latitude.
    public static func pixelXYToLatLon(pixelX: Double, pixelY: Double, zoom: Int) -> (latitude: Double, longitude: Double) {
        let n = Double(tileCount(zoom: zoom))
        let world = Double(tileSize) * n
        let lon = pixelX / world * 360.0 - 180.0
        let nPi = Double.pi - 2.0 * Double.pi * pixelY / world
        let lat = (180.0 / Double.pi) * atan(sinh(nPi))
        return (lat, lon)
    }
}

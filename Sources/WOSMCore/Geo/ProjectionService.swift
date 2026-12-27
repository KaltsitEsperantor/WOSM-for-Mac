import Foundation

public struct ProjectionDefinition {
    public let id: String
    public let name: String
    public let wellKnownText: String?

    public init(id: String, name: String, wellKnownText: String? = nil) {
        self.id = id
        self.name = name
        self.wellKnownText = wellKnownText
    }
}

/// Options for importing vector data into WGS 84.
public struct SpatialImportOptions {
    public var maxFeatures: Int
    public var maxCoordinates: Int
    public var sourceProjectionId: String
    public var customProjectionWkt: String

    public init(
        maxFeatures: Int = 1_000_000,
        maxCoordinates: Int = 8_000_000,
        sourceProjectionId: String = ProjectionService.wgs84Id,
        customProjectionWkt: String = ""
    ) {
        self.maxFeatures = maxFeatures
        self.maxCoordinates = maxCoordinates
        self.sourceProjectionId = sourceProjectionId
        self.customProjectionWkt = customProjectionWkt
    }
}

/// Errors surfaced while creating or applying a projection. Messages match the original app.
public enum ProjectionError: LocalizedError {
    case invalidCoordinateRange
    case missingWkt
    case unparsableWkt

    public var errorDescription: String? {
        switch self {
        case .invalidCoordinateRange:
            return "Spatial data contains coordinates outside the valid longitude/latitude range. Select the correct import projection and try again."
        case .missingWkt:
            return "Enter a coordinate system WKT before using the custom projection."
        case .unparsableWkt:
            return "The configured projection WKT could not be parsed."
        }
    }
}

/// Coordinate reference system definitions and transforms.
///
/// The original wraps ProjNET. The port implements the projections the app offers (Web Mercator,
/// ellipsoidal Mercator, Transverse Mercator / UTM, Lambert Conformal Conic) directly. Geographic
/// datums without a datum-shift requirement (CGCS2000, JGD2000/2011, ETRS89) are treated as
/// WGS 84 longitude/latitude, as ProjNET does for the bundled definitions.
public enum ProjectionService {
    public static let wgs84Id = "epsg:4326"
    public static let webMercatorId = "epsg:3857"
    public static let cgcs2000Id = "epsg:4490"
    public static let cgcs2000MercatorId = "cgcs2000:mercator"
    public static let jgd2011Id = "epsg:6668"
    public static let jgd2000Id = "epsg:4612"
    public static let etrs89Id = "epsg:4258"
    public static let etrs89Utm32NId = "epsg:25832"
    public static let etrs89Utm33NId = "epsg:25833"
    public static let customWktId = "custom:wkt"

    private static let cgcs2000GeographicWkt =
        "GEOGCS[\"China Geodetic Coordinate System 2000\",DATUM[\"China_2000\",SPHEROID[\"CGCS2000\",6378137,298.257222101]],PRIMEM[\"Greenwich\",0],UNIT[\"degree\",0.0174532925199433],AUTHORITY[\"EPSG\",\"4490\"]]"
    private static let cgcs2000MercatorWkt =
        "PROJCS[\"CGCS2000 / Mercator\",GEOGCS[\"China Geodetic Coordinate System 2000\",DATUM[\"China_2000\",SPHEROID[\"CGCS2000\",6378137,298.257222101]],PRIMEM[\"Greenwich\",0],UNIT[\"degree\",0.0174532925199433]],PROJECTION[\"Mercator_1SP\"],PARAMETER[\"central_meridian\",0],PARAMETER[\"scale_factor\",1],PARAMETER[\"false_easting\",0],PARAMETER[\"false_northing\",0],UNIT[\"metre\",1]]"
    private static let jgd2011GeographicWkt =
        "GEOGCS[\"JGD2011\",DATUM[\"Japanese_Geodetic_Datum_2011\",SPHEROID[\"GRS 1980\",6378137,298.257222101]],PRIMEM[\"Greenwich\",0],UNIT[\"degree\",0.0174532925199433],AUTHORITY[\"EPSG\",\"6668\"]]"
    private static let jgd2000GeographicWkt =
        "GEOGCS[\"JGD2000\",DATUM[\"Japanese_Geodetic_Datum_2000\",SPHEROID[\"GRS 1980\",6378137,298.257222101]],PRIMEM[\"Greenwich\",0],UNIT[\"degree\",0.0174532925199433],AUTHORITY[\"EPSG\",\"4612\"]]"
    private static let etrs89GeographicWkt =
        "GEOGCS[\"ETRS89\",DATUM[\"European_Terrestrial_Reference_System_1989\",SPHEROID[\"GRS 1980\",6378137,298.257222101,AUTHORITY[\"EPSG\",\"7019\"]],AUTHORITY[\"EPSG\",\"6258\"]],PRIMEM[\"Greenwich\",0,AUTHORITY[\"EPSG\",\"8901\"]],UNIT[\"degree\",0.0174532925199433,AUTHORITY[\"EPSG\",\"9122\"]],AUTHORITY[\"EPSG\",\"4258\"]]"
    private static let etrs89Utm32NWkt =
        "PROJCS[\"ETRS89 / UTM zone 32N\",GEOGCS[\"ETRS89\",DATUM[\"European_Terrestrial_Reference_System_1989\",SPHEROID[\"GRS 1980\",6378137,298.257222101,AUTHORITY[\"EPSG\",\"7019\"]],TOWGS84[0,0,0,0,0,0,0],AUTHORITY[\"EPSG\",\"6258\"]],PRIMEM[\"Greenwich\",0,AUTHORITY[\"EPSG\",\"8901\"]],UNIT[\"degree\",0.0174532925199433,AUTHORITY[\"EPSG\",\"9122\"]],AUTHORITY[\"EPSG\",\"4258\"]],PROJECTION[\"Transverse_Mercator\"],PARAMETER[\"latitude_of_origin\",0],PARAMETER[\"central_meridian\",9],PARAMETER[\"scale_factor\",0.9996],PARAMETER[\"false_easting\",500000],PARAMETER[\"false_northing\",0],UNIT[\"metre\",1,AUTHORITY[\"EPSG\",\"9001\"]],AXIS[\"Easting\",EAST],AXIS[\"Northing\",NORTH],AUTHORITY[\"EPSG\",\"25832\"]]"
    private static let etrs89Utm33NWkt =
        "PROJCS[\"ETRS89 / UTM zone 33N\",GEOGCS[\"ETRS89\",DATUM[\"European_Terrestrial_Reference_System_1989\",SPHEROID[\"GRS 1980\",6378137,298.257222101,AUTHORITY[\"EPSG\",\"7019\"]],TOWGS84[0,0,0,0,0,0,0],AUTHORITY[\"EPSG\",\"6258\"]],PRIMEM[\"Greenwich\",0,AUTHORITY[\"EPSG\",\"8901\"]],UNIT[\"degree\",0.0174532925199433,AUTHORITY[\"EPSG\",\"9122\"]],AUTHORITY[\"EPSG\",\"4258\"]],PROJECTION[\"Transverse_Mercator\"],PARAMETER[\"latitude_of_origin\",0],PARAMETER[\"central_meridian\",15],PARAMETER[\"scale_factor\",0.9996],PARAMETER[\"false_easting\",500000],PARAMETER[\"false_northing\",0],UNIT[\"metre\",1,AUTHORITY[\"EPSG\",\"9001\"]],AXIS[\"Easting\",EAST],AXIS[\"Northing\",NORTH],AUTHORITY[\"EPSG\",\"25833\"]]"

    private static let builtInDefinitions: [ProjectionDefinition] = [
        ProjectionDefinition(id: wgs84Id, name: "WGS 84 longitude/latitude (EPSG:4326)"),
        ProjectionDefinition(id: webMercatorId, name: "Web Mercator meters (EPSG:3857)"),
        ProjectionDefinition(id: cgcs2000Id, name: "CGCS2000 longitude/latitude (EPSG:4490)", wellKnownText: cgcs2000GeographicWkt),
        ProjectionDefinition(id: cgcs2000MercatorId, name: "CGCS2000 Mercator meters", wellKnownText: cgcs2000MercatorWkt),
        ProjectionDefinition(id: jgd2011Id, name: "JGD2011 longitude/latitude (EPSG:6668)", wellKnownText: jgd2011GeographicWkt),
        ProjectionDefinition(id: jgd2000Id, name: "JGD2000 longitude/latitude (EPSG:4612)", wellKnownText: jgd2000GeographicWkt),
        ProjectionDefinition(id: etrs89Id, name: "ETRS89 longitude/latitude (EPSG:4258)", wellKnownText: etrs89GeographicWkt),
        ProjectionDefinition(id: etrs89Utm32NId, name: "ETRS89 / UTM zone 32N (EPSG:25832)", wellKnownText: etrs89Utm32NWkt),
        ProjectionDefinition(id: etrs89Utm33NId, name: "ETRS89 / UTM zone 33N (EPSG:25833)", wellKnownText: etrs89Utm33NWkt),
        ProjectionDefinition(id: customWktId, name: "Custom WKT"),
    ]

    private static let projectionAliases: [String: String] = [
        "wgs84": wgs84Id, "wgs 84": wgs84Id, "epsg4326": wgs84Id, "epsg:4326": wgs84Id,
        "webmercator": webMercatorId, "web mercator": webMercatorId, "epsg3857": webMercatorId,
        "epsg:3857": webMercatorId, "epsg900913": webMercatorId, "epsg:900913": webMercatorId,
        "epsg102100": webMercatorId, "epsg:102100": webMercatorId,
        "cgcs2000": cgcs2000Id, "epsg4490": cgcs2000Id, "epsg:4490": cgcs2000Id,
        "cgcs2000:mercator": cgcs2000MercatorId,
        "jgd2011": jgd2011Id, "epsg6668": jgd2011Id, "epsg:6668": jgd2011Id,
        "jgd2000": jgd2000Id, "epsg4612": jgd2000Id, "epsg:4612": jgd2000Id,
        "etrs89": etrs89Id, "epsg4258": etrs89Id, "epsg:4258": etrs89Id,
        "etrs89utm32n": etrs89Utm32NId, "etrs89 / utm zone 32n": etrs89Utm32NId, "utm32n": etrs89Utm32NId,
        "epsg25832": etrs89Utm32NId, "epsg:25832": etrs89Utm32NId,
        "etrs89utm33n": etrs89Utm33NId, "etrs89 / utm zone 33n": etrs89Utm33NId, "utm33n": etrs89Utm33NId,
        "epsg25833": etrs89Utm33NId, "epsg:25833": etrs89Utm33NId,
        "custom": customWktId, "custom:wkt": customWktId,
    ]

    public static func getDefinitions() -> [ProjectionDefinition] {
        builtInDefinitions
    }

    /// Trims and resolves aliases case-insensitively; blank or unknown ids fall back to WGS 84.
    public static func normalizeProjectionId(_ projectionId: String?) -> String {
        guard let raw = projectionId, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return wgs84Id
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let known = projectionAliases[trimmed.lowercased()] { return known }
        // ASCII case-insensitive match covers non-ASCII whitespace differences too.
        for (alias, id) in projectionAliases where alias.caseInsensitiveCompare(trimmed) == .orderedSame {
            return id
        }
        return wgs84Id
    }

    public static func createImportTransform(_ options: SpatialImportOptions) throws -> (Double, Double) throws -> GeoPoint {
        try createImportTransform(projectionId: options.sourceProjectionId, customWkt: options.customProjectionWkt)
    }

    /// Returns a closure converting source coordinates to validated WGS 84 points.
    public static func createImportTransform(
        projectionId: String?,
        customWkt: String? = nil
    ) throws -> (Double, Double) throws -> GeoPoint {
        let normalizedId = normalizeProjectionId(projectionId)
        if normalizedId == wgs84Id {
            return { x, y in try validatePoint(longitude: x, latitude: y) }
        }
        let transform = try createCoordinateTransform(sourceProjectionId: normalizedId, targetProjectionId: wgs84Id, sourceCustomWkt: customWkt)
        return { x, y in
            let result = transform(x, y)
            return try validatePoint(longitude: result.x, latitude: result.y)
        }
    }

    /// Returns a non-throwing coordinate transform between two projections.
    /// Throws `ProjectionError` when a custom/built-in WKT is missing or cannot be parsed.
    public static func createCoordinateTransform(
        sourceProjectionId: String?,
        targetProjectionId: String?,
        sourceCustomWkt: String? = nil,
        targetCustomWkt: String? = nil
    ) throws -> (Double, Double) -> (x: Double, y: Double) {
        let normalizedSource = normalizeProjectionId(sourceProjectionId)
        let normalizedTarget = normalizeProjectionId(targetProjectionId)
        if normalizedSource == normalizedTarget {
            return { x, y in (x, y) }
        }
        let source = try createCoordinateSystem(normalizedSource, customWkt: sourceCustomWkt)
        let target = try createCoordinateSystem(normalizedTarget, customWkt: targetCustomWkt)
        return { x, y in
            let wgs = source.toWGS84(x, y)
            return target.fromWGS84(wgs.lon, wgs.lat)
        }
    }

    /// Builds an import transform from a WKT coordinate system string (e.g. a Shapefile `.prj`).
    public static func createImportTransform(wkt: String) throws -> (Double, Double) throws -> GeoPoint {
        let text = wkt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ProjectionError.missingWkt }
        let crs = try WKTParser.parse(text)
        return { x, y in
            let wgs = crs.toWGS84(x, y)
            return try validatePoint(longitude: wgs.lon, latitude: wgs.lat)
        }
    }

    /// Rejects points outside the valid longitude/latitude range.
    public static func validatePoint(longitude: Double, latitude: Double) throws -> GeoPoint {
        let point = GeoPoint(longitude: longitude, latitude: latitude)
        guard point.isValid else { throw ProjectionError.invalidCoordinateRange }
        return point
    }

    // MARK: - Coordinate systems

    private static func createCoordinateSystem(_ projectionId: String, customWkt: String?) throws -> CoordinateSystem {
        switch projectionId {
        case wgs84Id:
            return .geographic(radiansToDegrees: 1.0)
        case webMercatorId:
            return .projected(ProjectedCRS(sphericalWebMercator: ()))
        default:
            let wkt: String?
            if projectionId == customWktId {
                wkt = customWkt?.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                wkt = builtInDefinitions.first { $0.id == projectionId }?.wellKnownText
            }
            guard let text = wkt, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ProjectionError.missingWkt
            }
            return try WKTParser.parse(text)
        }
    }
}

// MARK: - Projected CRS math

/// A projected coordinate reference system defined by forward (lon/lat degrees -> easting/northing)
/// and inverse (easting/northing -> lon/lat degrees) closures.
struct ProjectedCRS {
    let forward: (Double, Double) -> (x: Double, y: Double)
    let inverse: (Double, Double) -> (lon: Double, lat: Double)

    private init(forward: @escaping (Double, Double) -> (x: Double, y: Double),
                 inverse: @escaping (Double, Double) -> (lon: Double, lat: Double)) {
        self.forward = forward
        self.inverse = inverse
    }

    /// Spherical pseudo-Mercator (EPSG:3857) with R = 6378137.
    init(sphericalWebMercator: Void) {
        let radius = 6378137.0
        let degToRad = Double.pi / 180.0
        let radToDeg = 180.0 / Double.pi
        self.init(
            forward: { lon, lat in
                let clamped = GeoConverter.clampLatitude(lat) * degToRad
                return (radius * lon * degToRad, radius * log(tan(Double.pi / 4 + clamped / 2)))
            },
            inverse: { x, y in
                let lon = x / radius * radToDeg
                let lat = (2 * atan(exp(y / radius)) - Double.pi / 2) * radToDeg
                return (lon, lat)
            })
    }

    init(mercator a: Double, inverseFlattening: Double, centralMeridian: Double, scaleFactor: Double, falseEasting: Double, falseNorthing: Double) {
        let f = 1.0 / inverseFlattening
        let e = sqrt(f * (2 - f))
        let degToRad = Double.pi / 180.0
        let radToDeg = 180.0 / Double.pi
        let lon0 = centralMeridian * degToRad
        let ak0 = a * scaleFactor
        self.init(
            forward: { lon, lat in
                let phi = lat * degToRad
                let sinPhi = sin(phi)
                let t = tan(Double.pi / 4 + phi / 2) * pow((1 - e * sinPhi) / (1 + e * sinPhi), e / 2)
                return (ak0 * (lon * degToRad - lon0) + falseEasting, ak0 * log(t) + falseNorthing)
            },
            inverse: { x, y in
                let lon = (x - falseEasting) / ak0 + lon0
                let t = exp(-(y - falseNorthing) / ak0)
                var phi = Double.pi / 2 - 2 * atan(t)
                for _ in 0..<12 {
                    let sinPhi = sin(phi)
                    let next = Double.pi / 2 - 2 * atan(t * pow((1 - e * sinPhi) / (1 + e * sinPhi), e / 2))
                    if abs(next - phi) < 1e-14 {
                        phi = next
                        break
                    }
                    phi = next
                }
                return (lon * radToDeg, phi * radToDeg)
            })
    }

    /// Spherical Mercator with a custom radius (WKT "Mercator_Auxiliary_Sphere" style).
    init(auxiliarySphere a: Double, centralMeridian: Double, scaleFactor: Double, falseEasting: Double, falseNorthing: Double) {
        let degToRad = Double.pi / 180.0
        let radToDeg = 180.0 / Double.pi
        let lon0 = centralMeridian * degToRad
        let ak0 = a * scaleFactor
        self.init(
            forward: { lon, lat in
                let phi = GeoConverter.clampLatitude(lat) * degToRad
                return (ak0 * (lon * degToRad - lon0) + falseEasting, ak0 * log(tan(Double.pi / 4 + phi / 2)) + falseNorthing)
            },
            inverse: { x, y in
                let lon = (x - falseEasting) / ak0 + lon0
                let lat = 2 * atan(exp((y - falseNorthing) / ak0)) - Double.pi / 2
                return (lon * radToDeg, lat * radToDeg)
            })
    }

    init(transverseMercator a: Double, inverseFlattening: Double, latitudeOfOrigin: Double, centralMeridian: Double, scaleFactor: Double, falseEasting: Double, falseNorthing: Double) {
        let f = 1.0 / inverseFlattening
        let e2 = f * (2 - f)
        let ep2 = e2 / (1 - e2)
        let degToRad = Double.pi / 180.0
        let radToDeg = 180.0 / Double.pi
        let k0 = scaleFactor
        let lon0 = centralMeridian * degToRad
        let phi0 = latitudeOfOrigin * degToRad
        // Meridional arc coefficients (Snyder eq. 3-21..3-24).
        let e4 = e2 * e2
        let e6 = e4 * e2
        let mCoef0 = 1 - e2 / 4 - 3 * e4 / 64 - 5 * e6 / 256
        let mCoef2 = 3 * e2 / 8 + 3 * e4 / 32 + 45 * e6 / 1024
        let mCoef4 = 15 * e4 / 256 + 45 * e6 / 1024
        let mCoef6 = 35 * e6 / 3072
        func meridionalArc(_ phi: Double) -> Double {
            a * (mCoef0 * phi - mCoef2 * sin(2 * phi) + mCoef4 * sin(4 * phi) - mCoef6 * sin(6 * phi))
        }
        let m0 = meridionalArc(phi0)
        let e1 = (1 - sqrt(1 - e2)) / (1 + sqrt(1 - e2))
        let e1Sq = e1 * e1
        let e1Cu = e1Sq * e1
        let e1Qu = e1Sq * e1Sq
        self.init(
            forward: { lon, lat in
                let phi = lat * degToRad
                let sinPhi = sin(phi)
                let cosPhi = cos(phi)
                let tanPhi = tan(phi)
                let n = a / sqrt(1 - e2 * sinPhi * sinPhi)
                let t = tanPhi * tanPhi
                let c = ep2 * cosPhi * cosPhi
                let aa = (lon * degToRad - lon0) * cosPhi
                let aa2 = aa * aa
                let aa3 = aa2 * aa
                let aa4 = aa2 * aa2
                let aa5 = aa4 * aa
                let aa6 = aa3 * aa3
                let m = meridionalArc(phi)
                let x = k0 * n * (aa + (1 - t + c) * aa3 / 6 + (5 - 18 * t + t * t + 72 * c - 58 * ep2) * aa5 / 120) + falseEasting
                let y = k0 * (m - m0 + n * tanPhi * (aa2 / 2 + (5 - t + 9 * c + 4 * c * c) * aa4 / 24 + (61 - 58 * t + t * t + 600 * c - 330 * ep2) * aa6 / 720)) + falseNorthing
                return (x, y)
            },
            inverse: { x, y in
                let m1 = m0 + (y - falseNorthing) / k0
                let mu = m1 / (a * mCoef0)
                let phi1 = mu
                    + (3 * e1 / 2 - 27 * e1Cu / 32) * sin(2 * mu)
                    + (21 * e1Sq / 16 - 55 * e1Qu / 32) * sin(4 * mu)
                    + (151 * e1Cu / 96) * sin(6 * mu)
                    + (1097 * e1Qu / 512) * sin(8 * mu)
                let sinPhi1 = sin(phi1)
                let cosPhi1 = cos(phi1)
                let tanPhi1 = tan(phi1)
                let c1 = ep2 * cosPhi1 * cosPhi1
                let t1 = tanPhi1 * tanPhi1
                let n1 = a / sqrt(1 - e2 * sinPhi1 * sinPhi1)
                let r1 = a * (1 - e2) / pow(1 - e2 * sinPhi1 * sinPhi1, 1.5)
                let d = (x - falseEasting) / (n1 * k0)
                let d2 = d * d
                let d3 = d2 * d
                let d4 = d2 * d2
                let d5 = d4 * d
                let d6 = d3 * d3
                let phi = phi1 - (n1 * tanPhi1 / r1) * (d2 / 2 - (5 + 3 * t1 + 10 * c1 - 4 * c1 * c1 - 9 * ep2) * d4 / 24 + (61 + 90 * t1 + 298 * c1 + 45 * t1 * t1 - 252 * ep2 - 3 * c1 * c1) * d6 / 720)
                let lon = lon0 + (d - (1 + 2 * t1 + c1) * d3 / 6 + (5 - 2 * c1 + 28 * t1 - 3 * c1 * c1 + 8 * ep2 + 24 * t1 * t1) * d5 / 120) / cosPhi1
                return (lon * radToDeg, phi * radToDeg)
            })
    }

    init(lambertConformalConic2SP a: Double, inverseFlattening: Double, standardParallel1: Double, standardParallel2: Double, latitudeOfOrigin: Double, centralMeridian: Double, falseEasting: Double, falseNorthing: Double) {
        let f = 1.0 / inverseFlattening
        let e = sqrt(f * (2 - f))
        let degToRad = Double.pi / 180.0
        let radToDeg = 180.0 / Double.pi
        let phi1 = standardParallel1 * degToRad
        let phi2 = standardParallel2 * degToRad
        let phi0 = latitudeOfOrigin * degToRad
        let lon0 = centralMeridian * degToRad
        func m(_ phi: Double) -> Double { cos(phi) / sqrt(1 - e * e * sin(phi) * sin(phi)) }
        func t(_ phi: Double) -> Double {
            let sinPhi = sin(phi)
            return tan(Double.pi / 4 - phi / 2) / pow((1 - e * sinPhi) / (1 + e * sinPhi), e / 2)
        }
        let m1 = m(phi1)
        let m2 = m(phi2)
        let t1 = t(phi1)
        let t0 = t(phi0)
        // Degenerate equal-standard-parallel case falls back to Lambert 1SP.
        let n: Double
        if abs(phi1 - phi2) < 1e-10 {
            n = sin(phi1)
        } else {
            n = log(m1 / m2) / log(t1 / t(phi2))
        }
        let fConst = m1 / (n * pow(t1, n))
        let rho0 = a * fConst * pow(t0, n)
        self.init(
            forward: { lon, lat in
                let phi = lat * degToRad
                let rho = a * fConst * pow(t(phi), n)
                let theta = n * (lon * degToRad - lon0)
                return (falseEasting + rho * sin(theta), falseNorthing + rho0 - rho * cos(theta))
            },
            inverse: { x, y in
                let dx = x - falseEasting
                let dy = rho0 - (y - falseNorthing)
                let rho = copysign(sqrt(dx * dx + dy * dy), n)
                let theta = atan2(dx, dy)
                let tt = pow(rho / (a * fConst), 1 / n)
                var phi = Double.pi / 2 - 2 * atan(tt)
                for _ in 0..<15 {
                    let sinPhi = sin(phi)
                    let next = Double.pi / 2 - 2 * atan(tt * pow((1 - e * sinPhi) / (1 + e * sinPhi), e / 2))
                    if abs(next - phi) < 1e-14 {
                        phi = next
                        break
                    }
                    phi = next
                }
                return ((lon0 + theta / n) * radToDeg, phi * radToDeg)
            })
    }
}

// MARK: - WKT parsing

/// Minimal WKT (OGC 01-009) parser supporting GEOGCS and PROJCS with the projections WOSM uses.
enum WKTParser {
    indirect enum Node {
        case text(String)
        case number(Double)
        case list(String, [Node])

        var name: String? {
            if case .list(let name, _) = self { return name.uppercased() }
            return nil
        }

        var children: [Node] {
            if case .list(_, let items) = self { return items }
            return []
        }

        var stringValue: String? {
            if case .text(let value) = self { return value }
            return nil
        }

        var doubleValue: Double? {
            if case .number(let value) = self { return value }
            return nil
        }

        var stringValueFlexible: String? {
            switch self {
            case .text(let value): return value
            case .number(let value): return String(value)
            default: return nil
            }
        }

        func child(_ name: String) -> Node? {
            children.first { $0.name == name }
        }

        func children(named name: String) -> [Node] {
            children.filter { $0.name == name }
        }
    }

    enum ParseFailure: Error { case syntax, unsupported }

    static func parse(_ wkt: String) throws -> CoordinateSystem {
        var tokenizer = Tokenizer(wkt)
        do {
            let root = try tokenizer.parseNode()
            tokenizer.skipWhitespace()
            guard tokenizer.isAtEnd else { throw ParseFailure.syntax }
            return try buildCoordinateSystem(root)
        } catch {
            throw ProjectionError.unparsableWkt
        }
    }

    private static func buildCoordinateSystem(_ root: Node) throws -> CoordinateSystem {
        switch root.name {
        case "GEOGCS", "GEOCCS", "GEOGRAPHIC":
            let angularFactor = angularDegreesFactor(geogcs: root)
            return .geographic(radiansToDegrees: angularFactor)
        case "PROJCS", "PROJCRS", "PROJECTEDCRS":
            return .projected(try buildProjectedCRS(root))
        default:
            throw ParseFailure.unsupported
        }
    }

    private static func angularDegreesFactor(geogcs: Node) -> Double {
        // UNIT["degree", 0.0174532925199433] -> radians per unit; convert to degrees per unit.
        if let unit = geogcs.child("UNIT"), unit.children.count >= 2, let radPerUnit = unit.children[1].doubleValue {
            return radPerUnit * 180.0 / Double.pi
        }
        return 1.0
    }

    private static func findGeogcs(_ node: Node) -> Node? {
        if node.name == "GEOGCS" { return node }
        for child in node.children {
            if let found = findGeogcs(child) { return found }
        }
        return nil
    }

    private static func buildProjectedCRS(_ root: Node) throws -> ProjectedCRS {
        guard let projectionNode = root.child("PROJECTION"),
              let projection = projectionNode.children.first?.stringValue else {
            throw ParseFailure.syntax
        }
        var params: [String: Double] = [:]
        for parameter in root.children(named: "PARAMETER") {
            guard parameter.children.count >= 2,
                  let key = parameter.children[0].stringValue,
                  let value = parameter.children[1].doubleValue else { continue }
            params[key.lowercased()] = value
        }
        var a = 6378137.0
        var inverseFlattening = 298.257223563
        if let geogcs = findGeogcs(root), let datum = geogcs.child("DATUM"), let spheroid = datum.child("SPHEROID"),
           spheroid.children.count >= 3 {
            if let semiMajor = spheroid.children[1].doubleValue { a = semiMajor }
            if let invF = spheroid.children[2].doubleValue, invF > 0 { inverseFlattening = invF }
        }
        // Convert linear units to metres if the PROJCS declares a non-metre unit.
        var linearUnit = 1.0
        if let unit = root.child("UNIT"), unit.children.count >= 2, let metresPerUnit = unit.children[1].doubleValue, metresPerUnit > 0 {
            linearUnit = metresPerUnit
        }
        let fe = (params["false_easting"] ?? 0) * linearUnit
        let fn = (params["false_northing"] ?? 0) * linearUnit
        let lon0 = params["central_meridian"] ?? params["longitude_of_center"] ?? 0
        let lat0 = params["latitude_of_origin"] ?? params["latitude_of_center"] ?? 0
        let k0 = params["scale_factor"] ?? 1

        switch projection.uppercased() {
        case "TRANSVERSE_MERCATOR":
            return ProjectedCRS(transverseMercator: a, inverseFlattening: inverseFlattening, latitudeOfOrigin: lat0, centralMeridian: lon0, scaleFactor: k0, falseEasting: fe, falseNorthing: fn)
        case "MERCATOR_1SP":
            return ProjectedCRS(mercator: a, inverseFlattening: inverseFlattening, centralMeridian: lon0, scaleFactor: k0, falseEasting: fe, falseNorthing: fn)
        case "MERCATOR_2SP":
            // Scale factor at the standard parallel.
            let latTs = params["standard_parallel_1"] ?? lat0
            let phi1 = latTs * Double.pi / 180.0
            let f = 1.0 / inverseFlattening
            let e2 = f * (2 - f)
            let scale = cos(phi1) / sqrt(1 - e2 * sin(phi1) * sin(phi1))
            return ProjectedCRS(mercator: a, inverseFlattening: inverseFlattening, centralMeridian: lon0, scaleFactor: scale, falseEasting: fe, falseNorthing: fn)
        case "MERCATOR_AUXILIARY_SPHERE", "POPULAR_VISUALISATION_PSEUDO_MERCATOR", "WEB_MERCATOR_AUXILIARY_SPHERE":
            return ProjectedCRS(auxiliarySphere: a, centralMeridian: lon0, scaleFactor: k0, falseEasting: fe, falseNorthing: fn)
        case "LAMBERT_CONFORMAL_CONIC_2SP", "LAMBERT_CONFORMAL_CONIC_1SP":
            let sp1 = params["standard_parallel_1"] ?? lat0
            let sp2 = params["standard_parallel_2"] ?? sp1
            return ProjectedCRS(lambertConformalConic2SP: a, inverseFlattening: inverseFlattening, standardParallel1: sp1, standardParallel2: sp2, latitudeOfOrigin: lat0, centralMeridian: lon0, falseEasting: fe, falseNorthing: fn)
        default:
            throw ParseFailure.unsupported
        }
    }

    private struct Tokenizer {
        private let scalars: [Character]
        private var index = 0

        init(_ text: String) {
            scalars = Array(text)
        }

        var isAtEnd: Bool { index >= scalars.count }

        mutating func skipWhitespace() {
            while index < scalars.count, scalars[index].isWhitespace { index += 1 }
        }

        mutating func parseNode() throws -> Node {
            skipWhitespace()
            let name = try parseIdentifier()
            skipWhitespace()
            guard !isAtEnd, scalars[index] == "[" else { throw ParseFailure.syntax }
            index += 1
            var items: [Node] = []
            skipWhitespace()
            if index < scalars.count, scalars[index] == "]" {
                index += 1
                return .list(name.uppercased(), items)
            }
            while true {
                skipWhitespace()
                guard index < scalars.count else { throw ParseFailure.syntax }
                let ch = scalars[index]
                if ch == "\"" {
                    items.append(.text(try parseQuoted()))
                } else if ch == "-" || ch == "+" || ch == "." || ch.isNumber {
                    items.append(.number(try parseNumber()))
                } else if ch.isLetter || ch == "_" {
                    // Nested node or bare keyword (e.g. EAST).
                    let saved = index
                    let identifier = try parseIdentifier()
                    skipWhitespace()
                    if index < scalars.count, scalars[index] == "[" {
                        index = saved
                        items.append(try parseNode())
                    } else {
                        items.append(.text(identifier))
                    }
                } else {
                    throw ParseFailure.syntax
                }
                skipWhitespace()
                guard index < scalars.count else { throw ParseFailure.syntax }
                if scalars[index] == "," {
                    index += 1
                    continue
                }
                if scalars[index] == "]" {
                    index += 1
                    return .list(name.uppercased(), items)
                }
                throw ParseFailure.syntax
            }
        }

        private mutating func parseIdentifier() throws -> String {
            let start = index
            while index < scalars.count, scalars[index].isLetter || scalars[index].isNumber || scalars[index] == "_" {
                index += 1
            }
            guard index > start else { throw ParseFailure.syntax }
            return String(scalars[start..<index])
        }

        private mutating func parseQuoted() throws -> String {
            index += 1
            var result = ""
            while index < scalars.count {
                let ch = scalars[index]
                index += 1
                if ch == "\"" {
                    if index < scalars.count, scalars[index] == "\"" {
                        result.append("\"")
                        index += 1
                        continue
                    }
                    return result
                }
                result.append(ch)
            }
            throw ParseFailure.syntax
        }

        private mutating func parseNumber() throws -> Double {
            let start = index
            while index < scalars.count {
                let ch = scalars[index]
                if ch.isNumber || ch == "-" || ch == "+" || ch == "." || ch == "e" || ch == "E" {
                    index += 1
                } else {
                    break
                }
            }
            guard let value = Double(String(scalars[start..<index])) else { throw ParseFailure.syntax }
            return value
        }
    }
}

/// Internal coordinate reference system used by `ProjectionService`.
enum CoordinateSystem {
    /// Geographic CRS; coordinates are transformed to degrees using the given factor.
    case geographic(radiansToDegrees: Double)
    /// Projected CRS with forward/inverse closures in degrees <-> easting/northing.
    case projected(ProjectedCRS)

    func toWGS84(_ x: Double, _ y: Double) -> (lon: Double, lat: Double) {
        switch self {
        case .geographic(let factor):
            return (x * factor, y * factor)
        case .projected(let crs):
            return crs.inverse(x, y)
        }
    }

    func fromWGS84(_ lon: Double, _ lat: Double) -> (x: Double, y: Double) {
        switch self {
        case .geographic(let factor):
            return (lon / factor, lat / factor)
        case .projected(let crs):
            return crs.forward(lon, lat)
        }
    }
}

import Foundation

/// Feature style categories, mirroring `VectorFeatureStyler` in the original application.
public enum VectorStyleKind: String {
    // Areas
    case genericArea, farmland, forest, park, builtArea, water, building
    // Lines
    case genericLine, boundary, waterway, rail, path, trackRoad, serviceRoad, residentialRoad,
         livingStreetRoad, unclassifiedRoad, localRoad, tertiaryRoad, secondaryRoad, primaryRoad,
         trunkRoad, motorway
    // Points
    case genericPoint, poi, foodPoint, parkingPoint, medicalPoint, educationPoint, transitPoint,
         fuelPoint, bankPoint, toiletPoint, safetyPoint, postPoint, hotelPoint, shopPoint,
         tourismPoint, place
}

/// Extra line decorations read from feature tags (bridge / tunnel / ford / embankment / cutting).
public struct VectorFeatureModifier: OptionSet, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let bridge = VectorFeatureModifier(rawValue: 1)
    public static let tunnel = VectorFeatureModifier(rawValue: 2)
    public static let ford = VectorFeatureModifier(rawValue: 4)
    public static let embankment = VectorFeatureModifier(rawValue: 8)
    public static let cutting = VectorFeatureModifier(rawValue: 16)
}

public enum VectorFeatureRenderMode {
    case area
    case line
    case point
}

public struct VectorStylePaint: Equatable {
    public var fill: RGBAColor?
    public var stroke: RGBAColor?
    public var strokeWidth: Double
    public var casing: RGBAColor?
    public var casingWidth: Double
    public var dash: [Double]?
    public var radius: Double
    public var fillOpacity: Double
    public var layerOrder: Int

    public init(fill: RGBAColor?, stroke: RGBAColor?, strokeWidth: Double, casing: RGBAColor? = nil, casingWidth: Double = 0, dash: [Double]? = nil, radius: Double = 0, fillOpacity: Double = 0.38, layerOrder: Int = 0) {
        self.fill = fill
        self.stroke = stroke
        self.strokeWidth = strokeWidth
        self.casing = casing
        self.casingWidth = casingWidth
        self.dash = dash
        self.radius = radius
        self.fillOpacity = fillOpacity
        self.layerOrder = layerOrder
    }
}

/// Resolved drawing instructions for one feature under the active (light/dark) palette.
public struct VectorFeaturePaint: Equatable {
    public var kind: VectorStyleKind
    public var renderMode: VectorFeatureRenderMode
    public var modifiers: VectorFeatureModifier
    public var fill: RGBAColor?
    public var fillOpacity: Double
    public var stroke: RGBAColor?
    public var strokeWidth: Double
    public var casing: RGBAColor?
    public var casingWidth: Double
    public var dash: [Double]?
    public var radius: Double
    public var layerOrder: Int
}

public enum VectorRenderPalette {
    private static func c(_ hex: String) -> RGBAColor { RGBAColor(hex: hex) ?? RGBAColor(red: 0, green: 0, blue: 0) }

    private struct AreaColors { let fill: String; let stroke: String; let width: Double }
    private static let areaLight: [VectorStyleKind: AreaColors] = [
        .genericArea: AreaColors(fill: "#E6E8EB", stroke: "#AAB3BC", width: 0.8),
        .water: AreaColors(fill: "#AAD3DF", stroke: "#72B4C7", width: 0.9),
        .farmland: AreaColors(fill: "#EEF0D5", stroke: "#C7C9AE", width: 0.8),
        .forest: AreaColors(fill: "#ADD19E", stroke: "#7FA36E", width: 0.8),
        .park: AreaColors(fill: "#C8FACC", stroke: "#83B36A", width: 0.8),
        .builtArea: AreaColors(fill: "#E0DFDF", stroke: "#B9B9B9", width: 0.8),
        .building: AreaColors(fill: "#D9D0C9", stroke: "#B5A99F", width: 0.9),
    ]
    private static let areaDark: [VectorStyleKind: AreaColors] = [
        .genericArea: AreaColors(fill: "#343A42", stroke: "#69717A", width: 0.8),
        .water: AreaColors(fill: "#264F67", stroke: "#5DA7C8", width: 0.9),
        .farmland: AreaColors(fill: "#4C4930", stroke: "#8B8754", width: 0.8),
        .forest: AreaColors(fill: "#1F3F2C", stroke: "#4D8B58", width: 0.8),
        .park: AreaColors(fill: "#284B32", stroke: "#62A36A", width: 0.8),
        .builtArea: AreaColors(fill: "#3A3A38", stroke: "#62625D", width: 0.8),
        .building: AreaColors(fill: "#6B5540", stroke: "#B08A62", width: 0.9),
    ]

    private struct LineColors { let stroke: String; let casing: String; let width: Double; let casingWidth: Double; let dash: [Double]? }
    private static let lineLight: [VectorStyleKind: LineColors] = [
        .genericLine: LineColors(stroke: "#6F7A86", casing: "#6F7A86", width: 1.2, casingWidth: 1.2, dash: nil),
        .boundary: LineColors(stroke: "#8C78A8", casing: "#8C78A8", width: 1.2, casingWidth: 1.2, dash: [6, 4]),
        .waterway: LineColors(stroke: "#5BA7C8", casing: "#5BA7C8", width: 1.6, casingWidth: 1.6, dash: nil),
        .rail: LineColors(stroke: "#777777", casing: "#FFFFFF", width: 1.4, casingWidth: 3.2, dash: [8, 3]),
        .path: LineColors(stroke: "#D27C5D", casing: "#D27C5D", width: 1.3, casingWidth: 1.3, dash: [4, 3]),
        .trackRoad: LineColors(stroke: "#A98B6C", casing: "#D2C0AD", width: 0.9, casingWidth: 1.6, dash: [6, 4]),
        .serviceRoad: LineColors(stroke: "#FFFFFF", casing: "#D0D6DD", width: 1.0, casingWidth: 2.2, dash: nil),
        .residentialRoad: LineColors(stroke: "#F7F7F7", casing: "#C8CDD2", width: 1.8, casingWidth: 3.4, dash: nil),
        .livingStreetRoad: LineColors(stroke: "#F8F5F0", casing: "#C7C0B8", width: 1.8, casingWidth: 3.2, dash: nil),
        .unclassifiedRoad: LineColors(stroke: "#F1E9DF", casing: "#BDB4A8", width: 2.0, casingWidth: 3.4, dash: nil),
        .localRoad: LineColors(stroke: "#FFFFFF", casing: "#B8B8B8", width: 2.2, casingWidth: 4.0, dash: nil),
        .tertiaryRoad: LineColors(stroke: "#F8F7D8", casing: "#8F9B2A", width: 2.6, casingWidth: 4.4, dash: nil),
        .secondaryRoad: LineColors(stroke: "#F7FABF", casing: "#707D05", width: 3.0, casingWidth: 5.0, dash: nil),
        .primaryRoad: LineColors(stroke: "#FCD6A4", casing: "#A06B00", width: 3.4, casingWidth: 5.6, dash: nil),
        .trunkRoad: LineColors(stroke: "#F0B8C0", casing: "#B44D72", width: 3.8, casingWidth: 6.2, dash: nil),
        .motorway: LineColors(stroke: "#E892A2", casing: "#DC2A67", width: 4.2, casingWidth: 6.8, dash: nil),
    ]
    private static let lineDark: [VectorStyleKind: LineColors] = [
        .genericLine: LineColors(stroke: "#CBD5E1", casing: "#CBD5E1", width: 1.2, casingWidth: 1.2, dash: nil),
        .boundary: LineColors(stroke: "#C3A7FF", casing: "#C3A7FF", width: 1.2, casingWidth: 1.2, dash: [6, 4]),
        .waterway: LineColors(stroke: "#66C2FF", casing: "#66C2FF", width: 1.6, casingWidth: 1.6, dash: nil),
        .rail: LineColors(stroke: "#C9CDD2", casing: "#1B1E22", width: 1.4, casingWidth: 3.2, dash: [8, 3]),
        .path: LineColors(stroke: "#F0A070", casing: "#F0A070", width: 1.3, casingWidth: 1.3, dash: [4, 3]),
        .trackRoad: LineColors(stroke: "#B09A7F", casing: "#5A4A3A", width: 0.9, casingWidth: 1.6, dash: [6, 4]),
        .serviceRoad: LineColors(stroke: "#E8EBEE", casing: "#5C646C", width: 1.0, casingWidth: 2.2, dash: nil),
        .residentialRoad: LineColors(stroke: "#EDEDED", casing: "#60666D", width: 1.8, casingWidth: 3.4, dash: nil),
        .livingStreetRoad: LineColors(stroke: "#E9E3DC", casing: "#6B615A", width: 1.8, casingWidth: 3.2, dash: nil),
        .unclassifiedRoad: LineColors(stroke: "#E2DDD4", casing: "#6D655C", width: 2.0, casingWidth: 3.4, dash: nil),
        .localRoad: LineColors(stroke: "#EDEDED", casing: "#60666D", width: 2.2, casingWidth: 4.0, dash: nil),
        .tertiaryRoad: LineColors(stroke: "#F0E1A6", casing: "#84743D", width: 2.6, casingWidth: 4.4, dash: nil),
        .secondaryRoad: LineColors(stroke: "#F2D46B", casing: "#7A6943", width: 3.0, casingWidth: 5.0, dash: nil),
        .primaryRoad: LineColors(stroke: "#F3A65E", casing: "#815837", width: 3.4, casingWidth: 5.6, dash: nil),
        .trunkRoad: LineColors(stroke: "#FF99A8", casing: "#8F515E", width: 3.8, casingWidth: 6.2, dash: nil),
        .motorway: LineColors(stroke: "#FF7F92", casing: "#894654", width: 4.2, casingWidth: 6.8, dash: nil),
    ]

    private struct PointColors { let fill: String; let stroke: String; let radius: Double; let strokeWidth: Double }
    private static let pointLight: [VectorStyleKind: PointColors] = [
        .genericPoint: PointColors(fill: "#FFFFFF", stroke: "#4A5562", radius: 3.5, strokeWidth: 1.0),
        .poi: PointColors(fill: "#FFFFFF", stroke: "#4A5562", radius: 4.0, strokeWidth: 1.0),
        .foodPoint: PointColors(fill: "#FFF3BF", stroke: "#8C5A00", radius: 5.0, strokeWidth: 1.0),
        .parkingPoint: PointColors(fill: "#DEEFFF", stroke: "#246BA7", radius: 5.0, strokeWidth: 1.0),
        .medicalPoint: PointColors(fill: "#FFE3E3", stroke: "#C92A2A", radius: 5.0, strokeWidth: 1.0),
        .educationPoint: PointColors(fill: "#FFFFE5", stroke: "#736C1D", radius: 5.0, strokeWidth: 1.0),
        .transitPoint: PointColors(fill: "#E7F5FF", stroke: "#1864AB", radius: 5.0, strokeWidth: 1.0),
        .fuelPoint: PointColors(fill: "#FFF4CC", stroke: "#B26A00", radius: 5.0, strokeWidth: 1.0),
        .bankPoint: PointColors(fill: "#E8F0FF", stroke: "#4263EB", radius: 5.0, strokeWidth: 1.0),
        .toiletPoint: PointColors(fill: "#F1F3F5", stroke: "#495057", radius: 5.0, strokeWidth: 1.0),
        .safetyPoint: PointColors(fill: "#FFE3E3", stroke: "#D9480F", radius: 5.0, strokeWidth: 1.0),
        .postPoint: PointColors(fill: "#FFF0F6", stroke: "#C2255C", radius: 5.0, strokeWidth: 1.0),
        .hotelPoint: PointColors(fill: "#F3E8FF", stroke: "#7048E8", radius: 5.0, strokeWidth: 1.0),
        .shopPoint: PointColors(fill: "#FFE8F0", stroke: "#A61E4D", radius: 5.0, strokeWidth: 1.0),
        .tourismPoint: PointColors(fill: "#F3E8FF", stroke: "#660033", radius: 5.0, strokeWidth: 1.0),
        .place: PointColors(fill: "#3B4148", stroke: "#FFFFFF", radius: 4.5, strokeWidth: 1.4),
    ]
    private static let pointDark: [VectorStyleKind: PointColors] = [
        .genericPoint: PointColors(fill: "#1B1E22", stroke: "#E5E7EB", radius: 3.5, strokeWidth: 1.0),
        .poi: PointColors(fill: "#1B1E22", stroke: "#E5E7EB", radius: 4.0, strokeWidth: 1.0),
        .foodPoint: PointColors(fill: "#4B3B12", stroke: "#FFD43B", radius: 5.0, strokeWidth: 1.0),
        .parkingPoint: PointColors(fill: "#16324A", stroke: "#74C0FC", radius: 5.0, strokeWidth: 1.0),
        .medicalPoint: PointColors(fill: "#4A1D1D", stroke: "#FF8787", radius: 5.0, strokeWidth: 1.0),
        .educationPoint: PointColors(fill: "#47451A", stroke: "#FFF3BF", radius: 5.0, strokeWidth: 1.0),
        .transitPoint: PointColors(fill: "#12324A", stroke: "#66D9E8", radius: 5.0, strokeWidth: 1.0),
        .fuelPoint: PointColors(fill: "#4B3B12", stroke: "#FFD43B", radius: 5.0, strokeWidth: 1.0),
        .bankPoint: PointColors(fill: "#1B2D4A", stroke: "#74C0FC", radius: 5.0, strokeWidth: 1.0),
        .toiletPoint: PointColors(fill: "#2A2D31", stroke: "#ADB5BD", radius: 5.0, strokeWidth: 1.0),
        .safetyPoint: PointColors(fill: "#4A1D1D", stroke: "#FF8787", radius: 5.0, strokeWidth: 1.0),
        .postPoint: PointColors(fill: "#3F1730", stroke: "#F783AC", radius: 5.0, strokeWidth: 1.0),
        .hotelPoint: PointColors(fill: "#2D1632", stroke: "#E599F7", radius: 5.0, strokeWidth: 1.0),
        .shopPoint: PointColors(fill: "#4A1F32", stroke: "#F783AC", radius: 5.0, strokeWidth: 1.0),
        .tourismPoint: PointColors(fill: "#2D1632", stroke: "#E599F7", radius: 5.0, strokeWidth: 1.0),
        .place: PointColors(fill: "#F4F6F8", stroke: "#1B1E22", radius: 4.5, strokeWidth: 1.4),
    ]

    /// Layer order for a style category (areas < lines < points).
    public static func layerOrder(for kind: VectorStyleKind) -> Int {
        switch kind {
        case .genericArea: return 10
        case .farmland: return 20
        case .forest: return 25
        case .park: return 30
        case .builtArea: return 35
        case .water: return 40
        case .building: return 50
        case .genericLine: return 100
        case .boundary: return 110
        case .waterway: return 115
        case .rail: return 120
        case .path: return 125
        case .trackRoad: return 128
        case .serviceRoad: return 130
        case .residentialRoad: return 132
        case .livingStreetRoad: return 134
        case .unclassifiedRoad: return 136
        case .localRoad: return 138
        case .tertiaryRoad: return 140
        case .secondaryRoad: return 145
        case .primaryRoad: return 150
        case .trunkRoad: return 155
        case .motorway: return 160
        case .genericPoint: return 200
        case .poi: return 210
        case .place: return 220
        default: return 211
        }
    }

    /// `#F08A24` token for the downloaded-area overlay (`Theme.DownloadedAreaBrush`).
    public static let downloadedAreaColor = RGBAColor(hex: "#F08A24") ?? RGBAColor(red: 0.94, green: 0.54, blue: 0.14)

    /// `Theme.Map.BuildingStrokeBrush` (tunnel underlay fallback).
    public static func buildingStrokeColor(dark: Bool) -> RGBAColor {
        return dark ? c("#B08A62") : c("#B5A99F")
    }

    /// `Theme.Map.WaterwayStrokeBrush` (ford overlay fallback).
    public static func waterwayStrokeColor(dark: Bool) -> RGBAColor {
        return dark ? c("#66C2FF") : c("#5BA7C8")
    }

    /// Render mode implied by a style kind (areas 10–50, lines 100–160, points 200–220).
    public static func renderMode(for kind: VectorStyleKind) -> VectorFeatureRenderMode {
        switch kind {
        case .genericArea, .farmland, .forest, .park, .builtArea, .water, .building:
            return .area
        case .genericLine, .boundary, .waterway, .rail, .path, .trackRoad, .serviceRoad, .residentialRoad,
             .livingStreetRoad, .unclassifiedRoad, .localRoad, .tertiaryRoad, .secondaryRoad, .primaryRoad,
             .trunkRoad, .motorway:
            return .line
        default:
            return .point
        }
    }

    /// Paint for a style kind under light or dark rendering. Areas/lines/points use the theme tables.
    public static func paint(for kind: VectorStyleKind, dark: Bool) -> VectorStylePaint {
        if let area = (dark ? areaDark : areaLight)[kind] {
            let outline = kind == .building || kind == .builtArea || kind == .genericArea
            let width = max(area.width, outline ? 2.4 : 1.3)
            return VectorStylePaint(fill: c(area.fill), stroke: c(area.stroke), strokeWidth: width, fillOpacity: outline ? 0.28 : 0.38, layerOrder: layerOrder(for: kind))
        }
        if let line = (dark ? lineDark : lineLight)[kind] {
            return VectorStylePaint(fill: nil, stroke: c(line.stroke), strokeWidth: line.width, casing: c(line.casing), casingWidth: line.casingWidth, dash: line.dash, layerOrder: layerOrder(for: kind))
        }
        if let point = (dark ? pointDark : pointLight)[kind] {
            return VectorStylePaint(fill: c(point.fill), stroke: c(point.stroke), strokeWidth: point.strokeWidth, radius: point.radius, layerOrder: layerOrder(for: kind))
        }
        let fallback = dark ? pointDark[.genericPoint]! : pointLight[.genericPoint]!
        return VectorStylePaint(fill: c(fallback.fill), stroke: c(fallback.stroke), strokeWidth: fallback.strokeWidth, radius: fallback.radius, layerOrder: 200)
    }
}

/// Classifies features into style kinds from their tags (order mirrors the original classifier).
public enum VectorFeatureStyler {
    /// Style kind following the original decision order:
    /// point → area classifier (polygons) → highway → waterway → active railway → boundary → generic.
    public static func classify(_ feature: MapFeature) -> VectorStyleKind {
        let tags = feature.attributes
        if feature.geometryType == .point {
            return classifyPoint(tags)
        }
        if feature.geometryType == .polygon, let area = classifyArea(tags) {
            return area
        }
        if let highway = value(tags, "highway") {
            if feature.geometryType == .polygon, isEnabled(tags, "area") {
                return .builtArea
            }
            return highwayKind(highway)
        }
        if value(tags, "waterway") != nil { return .waterway }
        if let railway = value(tags, "railway"), !["abandoned", "razed", "dismantled", "proposed", "construction"].contains(railway) {
            return .rail
        }
        if value(tags, "boundary") != nil { return .boundary }
        return feature.geometryType == .polygon ? .genericArea : .genericLine
    }

    /// Line decorations for non-point features (bridges, tunnels, fords, embankments, cuttings).
    public static func modifiers(for feature: MapFeature) -> VectorFeatureModifier {
        guard feature.geometryType != .point else { return [] }
        let tags = feature.attributes
        var modifiers: VectorFeatureModifier = []
        if isEnabled(tags, "bridge") { modifiers.insert(.bridge) }
        if isEnabled(tags, "tunnel") { modifiers.insert(.tunnel) }
        if isEnabled(tags, "ford") { modifiers.insert(.ford) }
        if isEnabled(tags, "embankment") || value(tags, "man_made") == "embankment" { modifiers.insert(.embankment) }
        if isEnabled(tags, "cutting") || value(tags, "man_made") == "cutting" { modifiers.insert(.cutting) }
        return modifiers
    }

    public static func paint(for feature: MapFeature, dark: Bool) -> VectorFeaturePaint {
        let kind = classify(feature)
        let paint = VectorRenderPalette.paint(for: kind, dark: dark)
        let mode = VectorRenderPalette.renderMode(for: kind)
        let modifiers: VectorFeatureModifier = (mode == .point || feature.geometryType == .point) ? [] : modifiers(for: feature)
        return VectorFeaturePaint(kind: kind, renderMode: mode, modifiers: modifiers, fill: paint.fill, fillOpacity: paint.fillOpacity, stroke: paint.stroke, strokeWidth: paint.strokeWidth, casing: paint.casing, casingWidth: paint.casingWidth, dash: paint.dash, radius: paint.radius, layerOrder: paint.layerOrder)
    }

    private static func value(_ tags: [String: String], _ key: String) -> String? {
        if let exact = tags[key] { return exact.trimmingCharacters(in: .whitespaces).lowercased() }
        for (k, v) in tags where k.caseInsensitiveCompare(key) == .orderedSame {
            return v.trimmingCharacters(in: .whitespaces).lowercased()
        }
        return nil
    }

    /// True when the attribute is present, non-blank and not one of `no`, `false`, `0`.
    private static func isEnabled(_ tags: [String: String], _ key: String) -> Bool {
        guard let v = value(tags, key), !v.isEmpty else { return false }
        return !["no", "false", "0"].contains(v)
    }

    private static func isYes(_ tags: [String: String], _ key: String) -> Bool {
        return isEnabled(tags, key)
    }

    private static func classifyArea(_ tags: [String: String]) -> VectorStyleKind? {
        if let natural = value(tags, "natural"), ["water", "bay", "strait"].contains(natural) { return .water }
        if let waterway = value(tags, "waterway"), ["riverbank", "dock"].contains(waterway) { return .water }
        if let landuse = value(tags, "landuse"), ["reservoir", "basin"].contains(landuse) { return .water }
        if value(tags, "reservoir") == "yes" { return .water }
        if value(tags, "building") != nil { return .building }
        if let leisure = value(tags, "leisure"), ["park", "garden", "playground", "pitch", "recreation_ground", "nature_reserve"].contains(leisure) { return .park }
        if let landuse = value(tags, "landuse"), ["village_green", "grass", "recreation_ground"].contains(landuse) { return .park }
        if value(tags, "boundary") == "national_park" { return .park }
        if let natural = value(tags, "natural"), ["wood", "forest", "scrub", "heath"].contains(natural) { return .forest }
        if value(tags, "landuse") == "forest" { return .forest }
        if let leaf = value(tags, "leaf_type"), ["broadleaved", "needleleaved", "mixed"].contains(leaf) { return .forest }
        if let landuse = value(tags, "landuse"), ["farmland", "farmyard", "meadow", "orchard", "vineyard", "plant_nursery"].contains(landuse) { return .farmland }
        if value(tags, "natural") == "grassland" { return .farmland }
        if let landuse = value(tags, "landuse"), ["residential", "commercial", "industrial", "retail", "construction", "brownfield", "garages"].contains(landuse) { return .builtArea }
        if let amenity = value(tags, "amenity"), ["parking", "school", "university", "hospital"].contains(amenity) { return .builtArea }
        return nil
    }

    public static func highwayKind(_ value: String) -> VectorStyleKind {
        switch value {
        case "motorway", "motorway_link": return .motorway
        case "trunk", "trunk_link": return .trunkRoad
        case "primary", "primary_link": return .primaryRoad
        case "secondary", "secondary_link": return .secondaryRoad
        case "tertiary", "tertiary_link": return .tertiaryRoad
        case "unclassified": return .unclassifiedRoad
        case "residential": return .residentialRoad
        case "living_street": return .livingStreetRoad
        case "service": return .serviceRoad
        case "track": return .trackRoad
        case "footway", "path", "cycleway", "bridleway", "steps", "pedestrian": return .path
        default: return .localRoad
        }
    }

    private static func classifyPoint(_ tags: [String: String]) -> VectorStyleKind {
        if value(tags, "place") != nil { return .place }
        if let amenity = value(tags, "amenity") {
            switch amenity {
            case "restaurant", "cafe", "fast_food", "food_court", "bar", "pub", "biergarten", "ice_cream": return .foodPoint
            case "bicycle_parking": return .parkingPoint
            case "parking", "parking_space", "motorcycle_parking": return .parkingPoint
            case "hospital", "clinic", "doctors", "dentist", "pharmacy", "veterinary": return .medicalPoint
            case "library", "school", "university", "college", "kindergarten": return .educationPoint
            case "bus_station", "ferry_terminal", "taxi": return .transitPoint
            case "charging_station", "fuel": return .fuelPoint
            case "bank", "atm", "bureau_de_change": return .bankPoint
            case "toilets", "shower": return .toiletPoint
            case "fire_station", "police", "ranger_station": return .safetyPoint
            case "post_office", "post_box": return .postPoint
            case "place_of_worship", "grave_yard", "crematorium", "arts_centre", "cinema", "theatre", "casino", "social_centre", "community_centre", "events_venue", "townhall", "courthouse", "embassy", "public_bookcase", "marketplace": return .tourismPoint
            default: return .poi
            }
        }
        if value(tags, "healthcare") != nil { return .medicalPoint }
        if let emergency = value(tags, "emergency") { return ["ambulance_station", "defibrillator", "first_aid_kit"].contains(emergency) ? .medicalPoint : .safetyPoint }
        if value(tags, "shop") != nil { return .shopPoint }
        if let tourism = value(tags, "tourism") {
            return ["hotel", "motel", "hostel", "guest_house", "apartment"].contains(tourism) ? .hotelPoint : .tourismPoint
        }
        if let highway = value(tags, "highway") {
            if highway == "bus_stop" { return .transitPoint }
            if highway == "traffic_signals" { return .poi }
            if ["crossing", "stop", "give_way", "turning_circle", "mini_roundabout", "milestone"].contains(highway) { return .poi }
        }
        if let pt = value(tags, "public_transport"), ["station", "platform", "stop_position"].contains(pt) { return .transitPoint }
        if let railway = value(tags, "railway"), ["station", "halt", "tram_stop"].contains(railway) { return .transitPoint }
        if value(tags, "aeroway") != nil { return .transitPoint }
        if value(tags, "aerialway") != nil { return .transitPoint }
        if value(tags, "leisure") != nil { return .tourismPoint }
        if value(tags, "sport") != nil || value(tags, "golf") != nil || value(tags, "climbing") != nil { return .tourismPoint }
        if value(tags, "playground") != nil || value(tags, "attraction") != nil { return .tourismPoint }
        if value(tags, "historic") != nil { return .tourismPoint }
        if let office = value(tags, "office") { return ["government", "administrative", "diplomatic", "embassy", "consulate"].contains(office) ? .bankPoint : .poi }
        if value(tags, "craft") != nil { return .poi }
        if value(tags, "natural") != nil { return .tourismPoint }
        if value(tags, "waterway") != nil { return .tourismPoint }
        if value(tags, "power") != nil { return .poi }
        if value(tags, "barrier") != nil { return .poi }
        if value(tags, "man_made") != nil { return .poi }
        if value(tags, "building") != nil { return .poi }
        if value(tags, "military") != nil { return .safetyPoint }
        if value(tags, "seamark") != nil || value(tags, "seamark:type") != nil { return .tourismPoint }
        if value(tags, "public_transport") != nil || value(tags, "entrance") != nil || value(tags, "advertising") != nil || value(tags, "club") != nil { return .poi }
        return .genericPoint
    }
}

/// Chooses a short label for a feature (name, preferred-language name, address or type).
public enum MapFeatureLabeler {
    public static func label(for feature: MapFeature) -> String? {
        let tags = feature.attributes
        let language = LocalizationService.shared.resolvedLanguageId
        let candidates: [String]
        if language == "zh-Hans" {
            candidates = ["name:zh-Hans", "name:zh", "name", "brand", "operator", "ref"]
        } else if language == "zh-Hant" {
            candidates = ["name:zh-Hant", "name:zh", "name", "brand", "operator", "ref"]
        } else {
            candidates = ["name:\(language)", "name", "brand", "operator", "ref"]
        }
        for key in candidates {
            if let value = tags[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { return value }
        }
        for (key, value) in tags where key.lowercased() == "name" {
            if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return value }
        }
        if let number = tags["addr:housenumber"], let street = tags["addr:street"], !number.isEmpty {
            return "\(street) \(number)"
        }
        for key in ["amenity", "shop", "tourism", "historic", "leisure", "natural", "highway", "waterway", "place", "landuse", "building", "railway", "office"] {
            if let value = tags[key], !value.isEmpty, value != "yes" {
                return value.replacingOccurrences(of: "_", with: " ")
            }
        }
        return nil
    }
}

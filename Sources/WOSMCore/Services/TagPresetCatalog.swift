import Foundation

/// Built-in tagging presets and preset search, mirroring `TagPresetCatalog` in the original application.
public enum TagPresetCatalog {
    private static let accessChoices: [TagPresetChoice] = choices(
        ("yes", "Allowed"), ("no", "Prohibited"), ("private", "Private"), ("permissive", "Permissive"))
    private static let surfaceChoices: [TagPresetChoice] = choices(
        ("asphalt", "Asphalt"), ("concrete", "Concrete"), ("paved", "Paved"),
        ("gravel", "Gravel"), ("dirt", "Dirt"), ("ground", "Ground"))

    /// The 20 built-in presets (category, geometry, fixed tags, fields and search terms follow the original catalog).
    public static let all: [TagPreset] = [
        preset("road.residential", "Residential Road", .road, .line,
               tags(("highway", "residential")), [
                   name(),
                   field("maxspeed", "Speed limit", .number),
                   field("lanes", "Lanes", .number),
                   field("ref", "Reference", .text),
                   checkbox("bridge", "Bridge"),
                   checkbox("tunnel", "Tunnel"),
                   checkbox("ford", "Ford"),
                   checkbox("embankment", "Embankment"),
                   checkbox("cutting", "Cutting"),
                   choice("layer", "Layer", choices(("5", "5"), ("4", "4"), ("3", "3"), ("2", "2"), ("1", "1"), ("-1", "-1"), ("-2", "-2"), ("-3", "-3"), ("-4", "-4"), ("-5", "-5"))),
                   choice("surface", "Surface", surfaceChoices),
               ], "street", "highway"),
        preset("road.service", "Service Road", .road, .line,
               tags(("highway", "service")), [name(), choice("access", "Access", accessChoices), choice("surface", "Surface", surfaceChoices)],
               "driveway", "alley"),
        preset("path.footway", "Footway", .path, .line,
               tags(("highway", "footway")), [name(), choice("surface", "Surface", surfaceChoices), choice("access", "Access", accessChoices)],
               "walking", "sidewalk"),
        preset("path.cycleway", "Cycleway", .path, .line,
               tags(("highway", "cycleway")), [name(), choice("surface", "Surface", surfaceChoices), choice("foot", "Pedestrian access", accessChoices)],
               "bicycle", "bike"),
        preset("building.generic", "Building", .building, .area,
               tags(("building", "yes")), [name(), field("building:levels", "Levels", .number), field("height", "Height", .number)],
               "structure"),
        preset("building.house", "House", .building, .area,
               tags(("building", "house")), [name(), field("building:levels", "Levels", .number), field("addr:housenumber", "House number", .text)],
               "home", "residential"),
        preset("address", "Address", .address, [.point, .area],
               [:], [required("addr:housenumber", "House number"), required("addr:street", "Street"), field("addr:city", "City", .text), field("addr:postcode", "Postcode", .text)],
               "postal", "house number"),
        preset("place.locality", "Locality", .place, [.point, .area],
               tags(("place", "locality")), [required("name", "Name"), field("population", "Population", .number)],
               "named place"),
        preset("place.village", "Village", .place, [.point, .area],
               tags(("place", "village")), [required("name", "Name"), field("population", "Population", .number)],
               "settlement"),
        preset("amenity.restaurant", "Restaurant", .amenity, [.point, .area],
               tags(("amenity", "restaurant")), [name(), field("cuisine", "Cuisine", .text), checkbox("takeaway", "Takeaway")],
               "food", "dining"),
        preset("amenity.school", "School", .amenity, [.point, .area],
               tags(("amenity", "school")), [name(), field("operator", "Operator", .text), field("website", "Website", .text)],
               "education"),
        preset("amenity.parking", "Parking", .amenity, [.point, .area],
               tags(("amenity", "parking")), [name(), choice("access", "Access", accessChoices), field("capacity", "Capacity", .number)],
               "car park"),
        preset("shop.supermarket", "Supermarket", .shop, [.point, .area],
               tags(("shop", "supermarket")), [name(), field("brand", "Brand", .text), field("opening_hours", "Opening hours", .text)],
               "grocery", "store"),
        preset("shop.convenience", "Convenience Store", .shop, [.point, .area],
               tags(("shop", "convenience")), [name(), field("brand", "Brand", .text), field("opening_hours", "Opening hours", .text)],
               "grocery", "minimart"),
        preset("landuse.residential", "Residential Land Use", .landUse, .area,
               tags(("landuse", "residential")), [name()], "housing", "neighbourhood"),
        preset("landuse.forest", "Managed Forest", .landUse, .area,
               tags(("landuse", "forest")), [name(), field("leaf_type", "Leaf type", .text)],
               "forestry", "woodland"),
        preset("natural.wood", "Natural Wood", .natural, [.point, .area],
               tags(("natural", "wood")), [name(), field("leaf_type", "Leaf type", .text)],
               "forest", "trees"),
        preset("natural.water", "Water Body", .natural, .area,
               tags(("natural", "water")), [name(), field("water", "Water type", .text)],
               "lake", "pond", "reservoir"),
        preset("public_transport.platform", "Public Transport Platform", .publicTransport, [.point, .line, .area],
               tags(("public_transport", "platform")), [name(), field("ref", "Reference", .text), checkbox("shelter", "Shelter")],
               "bus stop", "railway", "transit"),
        preset("public_transport.stop_position", "Stop Position", .publicTransport, .point,
               tags(("public_transport", "stop_position")), [name(), field("ref", "Reference", .text)],
               "bus", "tram", "train", "transit"),
    ]

    /// Searches presets: every whitespace-separated term must match (case-insensitive substring of the ID,
    /// name, category, search terms, fixed tags or field keys/labels). Results are ordered by category then name.
    public static func search(_ query: String?, geometry: MapGeometryType? = nil) -> [TagPreset] {
        return search(all, query: query, geometry: geometry)
    }

    /// Searches a custom preset list with the same semantics as `search(_:geometry:)`.
    public static func search(_ source: [TagPreset], query: String?, geometry: MapGeometryType? = nil) -> [TagPreset] {
        let trimmedQuery = (query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let terms: [String] = trimmedQuery.isEmpty
            ? []
            : trimmedQuery.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var indexed: [(offset: Int, preset: TagPreset)] = []
        for (offset, preset) in source.enumerated() {
            if let geometry = geometry, !supportsGeometry(preset, geometry) { continue }
            if terms.allSatisfy({ matches(preset, $0) }) { indexed.append((offset, preset)) }
        }
        indexed.sort { left, right in
            if left.preset.category.rawValue != right.preset.category.rawValue {
                return left.preset.category.rawValue < right.preset.category.rawValue
            }
            let leftName = left.preset.name.lowercased()
            let rightName = right.preset.name.lowercased()
            if leftName != rightName { return leftName < rightName }
            return left.offset < right.offset
        }
        return indexed.map { $0.preset }
    }

    /// True when the preset supports a feature with the given geometry type.
    public static func supportsGeometry(_ preset: TagPreset, _ geometry: MapGeometryType) -> Bool {
        let flag: TagPresetGeometry
        switch geometry {
        case .point: flag = .point
        case .lineString: flag = .line
        case .polygon: flag = .area
        }
        return !preset.geometries.intersection(flag).isEmpty
    }

    private static func matches(_ preset: TagPreset, _ term: String) -> Bool {
        let needle = term.lowercased()
        func contains(_ value: String) -> Bool { value.lowercased().contains(needle) }
        if contains(preset.id) || contains(preset.name) || contains(preset.category.name) { return true }
        for value in preset.searchTerms where contains(value) { return true }
        for (key, value) in preset.tags where contains(key) || contains(value) || contains("\(key)=\(value)") { return true }
        for field in preset.fields where contains(field.key) || contains(field.label) { return true }
        return false
    }

    // MARK: Catalog builders

    private static func preset(
        _ id: String,
        _ name: String,
        _ category: TagPresetCategory,
        _ geometries: TagPresetGeometry,
        _ tags: [String: String],
        _ fields: [TagPresetField],
        _ searchTerms: String...
    ) -> TagPreset {
        return TagPreset(id: id, name: name, category: category, geometries: geometries, tags: tags, fields: fields, searchTerms: searchTerms, icon: nil, nameContext: nil)
    }

    private static func tags(_ pairs: (String, String)...) -> [String: String] {
        var result: [String: String] = [:]
        for pair in pairs { result[pair.0] = pair.1 }
        return result
    }

    private static func name() -> TagPresetField {
        return required("name", "Name")
    }

    private static func required(_ key: String, _ label: String) -> TagPresetField {
        return field(key, label, .text, .recommended)
    }

    private static func field(
        _ key: String,
        _ label: String,
        _ kind: TagPresetFieldKind,
        _ importance: TagPresetFieldImportance = .optional
    ) -> TagPresetField {
        return TagPresetField(key: key, label: label, kind: kind, importance: importance)
    }

    private static func choice(_ key: String, _ label: String, _ choices: [TagPresetChoice]) -> TagPresetField {
        return TagPresetField(key: key, label: label, kind: .choice, importance: .optional, choices: choices)
    }

    private static func checkbox(_ key: String, _ label: String) -> TagPresetField {
        return field(key, label, .checkbox)
    }

    private static func choices(_ pairs: (String, String)...) -> [TagPresetChoice] {
        return pairs.map { TagPresetChoice(value: $0.0, label: $0.1) }
    }
}

public extension TagPresetCategory {
    /// Enum member name as used by preset search (`Category.ToString()` in the original).
    var name: String {
        switch self {
        case .road: return "Road"
        case .path: return "Path"
        case .building: return "Building"
        case .address: return "Address"
        case .place: return "Place"
        case .amenity: return "Amenity"
        case .shop: return "Shop"
        case .landUse: return "LandUse"
        case .natural: return "Natural"
        case .publicTransport: return "PublicTransport"
        case .custom: return "Custom"
        }
    }
}

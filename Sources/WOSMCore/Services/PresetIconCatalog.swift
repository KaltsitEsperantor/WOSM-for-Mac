import Foundation

/// Maps a JOSM preset/group icon attribute plus its name to a Lucide icon-kind name
/// (e.g. `Ship`, `Trophy`, `Route`), mirroring the original `PresetIconCatalog`.
public enum PresetIconCatalog {
    private static let rules: [([String], String)] = [
        (["ferry", "ship", "boat", "harbour", "harbor", "boatyard", "maritime"], "Ship"),
        (["soccer", "football", "basketball", "tennis", "volleyball", "sport", "sports", "stadium", "pitch"], "Trophy"),
        (["wind turbine", "windmill", "windpump"], "Wind"),
        (["lighthouse"], "Lamp"),
        (["water tower"], "TowerControl"),
        (["man made", "factory", "works", "industrial", "chimney", "crane", "silo", "kiln"], "Factory"),
        (["power", "electricity", "generator", "transformer"], "Zap"),
        (["emergency", "fire station", "ambulance", "hydrant"], "Siren"),
        (["medical", "hospital", "clinic", "doctor", "dentist", "pharmacy"], "HeartPulse"),
        (["recycling", "waste", "rubbish", "sanitary dump"], "Recycle"),
        (["drinking water", "fountain", "spring"], "Droplets"),
        (["information", "tourist info", "guidepost"], "Info"),
        (["viewpoint", "lookout"], "Binoculars"),
        (["camp site", "camp pitch", "tent", "shelter"], "TentTree"),
        (["bench", "picnic table"], "Armchair"),
        (["playground", "leisure", "recreation", "attraction", "golf", "climbing"], "Play"),
        (["motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "highway", "road", "street"], "Route"),
        (["cycleway", "bicycle", "bike"], "Bike"),
        (["footway", "footpath", "path", "steps", "pedestrian", "bridleway", "trail", "hiking"], "Footprints"),
        (["building", "house", "residential", "apartment"], "Building2"),
        (["addr", "address", "postal", "housenumber"], "Mail"),
        (["place", "village", "town", "city", "locality", "hamlet", "suburb"], "MapPin"),
        (["water", "river", "lake", "stream", "harbour", "wetland", "dam", "canal"], "Waves"),
        (["forest", "wood", "tree", "natural", "park", "garden", "grass"], "TreePine"),
        (["shop", "store", "supermarket", "market", "mall"], "ShoppingBag"),
        (["restaurant", "cafe", "food", "fast food", "bar", "pub", "bakery"], "Utensils"),
        (["school", "kindergarten", "university", "college", "library"], "GraduationCap"),
        (["parking", "garage"], "SquareParking"),
        (["railway", "station", "train", "tram", "subway", "aerialway"], "TrainFront"),
        (["bus", "taxi", "ferry", "transport", "platform"], "BusFront"),
        (["religion", "church", "mosque", "temple", "worship", "cemetery"], "Church"),
        (["office", "administration", "government"], "Building"),
        (["craft", "workshop", "carpenter", "blacksmith"], "Hammer"),
        (["landuse", "land use", "field", "farm", "meadow", "orchard"], "Sprout"),
        (["amenity", "facility"], "CircleDot"),
    ]

    public static func resolve(icon: String?, name: String?) -> String? {
        let hint = "\(icon ?? "") \(name ?? "")"
            .lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        for (keywords, kind) in rules {
            if keywords.contains(where: { containsWordOrPhrase(hint, $0) }) { return kind }
        }
        if let name = name, !name.isEmpty { return "Tags" }
        return nil
    }

    /// True when `keyword` occurs in `text` bounded by non-alphanumeric characters (or the string edges).
    private static func containsWordOrPhrase(_ text: String, _ keyword: String) -> Bool {
        let characters = Array(text)
        let needle = Array(keyword)
        guard !needle.isEmpty, characters.count >= needle.count else { return false }
        let limit = characters.count - needle.count
        var start = 0
        while start <= limit {
            var matched = true
            for offset in 0..<needle.count where characters[start + offset] != needle[offset] {
                matched = false
                break
            }
            if matched {
                let end = start + needle.count
                let startsAtBoundary = start == 0 || !isWordCharacter(characters[start - 1])
                let endsAtBoundary = end == characters.count || !isWordCharacter(characters[end])
                if startsAtBoundary && endsAtBoundary { return true }
            }
            start += 1
        }
        return false
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        return character.isLetter || character.isNumber
    }

    /// Converts a Lucide kind name (`TowerControl`, `Building2`) to the bundled SVG asset file name
    /// (`tower-control`, `building-2`).
    public static func assetName(forKind kind: String) -> String {
        var result = ""
        let characters = Array(kind)
        for (index, character) in characters.enumerated() {
            if character.isUppercase {
                if index > 0 { result.append("-") }
                result.append(character.lowercased())
            } else if character.isNumber {
                if index > 0, characters[index - 1].isLetter { result.append("-") }
                result.append(character)
            } else {
                result.append(character)
            }
        }
        return result
    }
}

import Foundation

/// Parsed JOSM tagging preset document: root groups plus every preset in document order.
public struct TagPresetSet {
    public var rootGroups: [TagPresetGroup]
    public var presets: [TagPreset]

    public init(rootGroups: [TagPresetGroup], presets: [TagPreset]) {
        self.rootGroups = rootGroups
        self.presets = presets
    }
}

/// Parses JOSM preset XML (tagging-preset 1.0) with the same rules as the original `TagPresetXmlParser`:
/// `<presets>` root, `<group>` / `<item>` nodes, `<chunk>` / `<reference>` expansion, and combo/text/check fields.
public enum TagPresetXmlParser {
    public struct Result {
        public var groups: [TagPresetGroup]
        public var presets: [TagPreset]

        public var set: TagPresetSet { TagPresetSet(rootGroups: groups, presets: presets) }
    }

    private static let skippedElements: Set<String> = [
        "space", "separator", "link", "label", "preset_link", "role", "comment", "deprecated",
    ]
    private static let wrapperElements: Set<String> = ["optional", "checkgroup", "conditional", "set"]

    private final class ParseContext {
        let chunks: [String: XmlNode]
        var usedIds: Set<String> = []

        init(chunks: [String: XmlNode]) {
            self.chunks = chunks
        }

        func parseNode(_ element: XmlNode, groupPath: String, presets: inout [TagPreset]) -> TagPresetGroup? {
            if element.localName == "group" {
                return parseGroup(element, groupPath: groupPath, presets: &presets)
            }
            if element.localName == "item" {
                presets.append(parseItem(element, groupPath: groupPath))
            }
            return nil
        }

        private func parseGroup(_ group: XmlNode, groupPath: String, presets: inout [TagPreset]) -> TagPresetGroup {
            let name = group.attribute("name") ?? "Group"
            let key = groupPath.isEmpty ? name : "\(groupPath)/\(name)"
            let icon = group.attribute("icon")
            let nameContext = group.attribute("name_context")
            var childGroups: [TagPresetGroup] = []
            var items: [TagPreset] = []
            for child in effectiveChildren(of: group) {
                if child.localName == "group" {
                    childGroups.append(parseGroup(child, groupPath: key, presets: &presets))
                } else if child.localName == "item" {
                    let preset = parseItem(child, groupPath: key)
                    items.append(preset)
                    presets.append(preset)
                }
            }
            return TagPresetGroup(key: key, name: name, icon: icon, groups: childGroups, items: items, nameContext: nameContext)
        }

        private func parseItem(_ item: XmlNode, groupPath: String) -> TagPreset {
            let name = item.attribute("name") ?? "Untitled preset"
            let icon = item.attribute("icon")
            let nameContext = item.attribute("name_context")
            let geometries = TagPresetXmlParser.parseGeometries(item.attribute("type"))

            var tags: [String: String] = [:]
            var tagPairs: [(key: String, value: String)] = []
            var fields: [TagPresetField] = []
            for child in effectiveChildren(of: item) {
                let localName = child.localName
                if localName == "key" || localName == "tag" {
                    guard let key = child.attribute("key") ?? child.attribute("k"),
                          let value = child.attribute("value") ?? child.attribute("v") else { continue }
                    if tags[key] == nil {
                        tags[key] = value
                        tagPairs.append((key, value))
                    }
                } else if let field = TagPresetXmlParser.parseField(child) {
                    fields.append(field)
                }
            }

            let category = TagPresetXmlParser.categorize(tagPairs, groupPath: groupPath)
            let searchTerms = TagPresetXmlParser.buildSearchTerms(name: name, tagPairs: tagPairs, fields: fields)
            return TagPreset(
                id: createUniqueId(groupPath: groupPath, name: name),
                name: name,
                category: category,
                geometries: geometries,
                tags: tags,
                fields: fields,
                searchTerms: searchTerms,
                icon: icon,
                nameContext: nameContext)
        }

        private func createUniqueId(groupPath: String, name: String) -> String {
            let baseId = groupPath.isEmpty ? "xml:\(name)" : "xml:\(groupPath)/\(name)"
            var id = baseId
            var suffix = 2
            while usedIds.contains(id) {
                id = "\(baseId)#\(suffix)"
                suffix += 1
            }
            usedIds.insert(id)
            return id
        }

        /// Expands chunks inline, unwraps wrapper elements, skips non-data elements and yields everything else.
        private func effectiveChildren(of container: XmlNode, visited: inout Set<String>) -> [XmlNode] {
            var result: [XmlNode] = []
            for child in container.children {
                let localName = child.localName
                if localName == "reference" {
                    if let ref = child.attribute("ref"), !visited.contains(ref), let chunk = chunks[ref] {
                        visited.insert(ref)
                        result.append(contentsOf: effectiveChildren(of: chunk, visited: &visited))
                    }
                } else if TagPresetXmlParser.wrapperElements.contains(localName) {
                    result.append(contentsOf: effectiveChildren(of: child, visited: &visited))
                } else if TagPresetXmlParser.skippedElements.contains(localName) {
                    continue
                } else {
                    result.append(child)
                }
            }
            return result
        }

        private func effectiveChildren(of container: XmlNode) -> [XmlNode] {
            var visited: Set<String> = []
            return effectiveChildren(of: container, visited: &visited)
        }
    }

    public static func parse(data: Data) throws -> Result {
        let root = try XmlReader.parse(data)
        var chunkNodes: [XmlNode] = []
        for child in root.children where child.localName == "chunk" {
            if let id = child.attribute("id"), !id.isEmpty { chunkNodes.append(child) }
        }
        var chunks: [String: XmlNode] = [:]
        for chunk in chunkNodes {
            if let id = chunk.attribute("id"), chunks[id] == nil { chunks[id] = chunk }
        }

        let context = ParseContext(chunks: chunks)
        var presets: [TagPreset] = []
        var roots: [TagPresetGroup] = []
        for child in root.children {
            guard child.localName == "group" || child.localName == "item" else { continue }
            if let group = context.parseNode(child, groupPath: "", presets: &presets) {
                roots.append(group)
            }
        }
        return Result(groups: roots, presets: presets)
    }

    public static func parse(xml: String) throws -> Result {
        return try parse(data: Data(xml.utf8))
    }

    // MARK: Field and geometry parsing

    static func parseField(_ element: XmlNode) -> TagPresetField? {
        guard let key = element.attribute("key") else { return nil }
        let label = element.attribute("text")
            ?? element.attribute("title")
            ?? element.attribute("description")
            ?? key
        switch element.localName {
        case "combo", "multiselect", "multi_select":
            return TagPresetField(key: key, label: label, kind: .choice, importance: .optional, choices: parseChoices(element))
        case "check", "checkbox":
            return TagPresetField(key: key, label: label, kind: .checkbox, importance: .optional)
        default:
            let kind: TagPresetFieldKind = isNumericKey(key) ? .number : .text
            return TagPresetField(key: key, label: label, kind: kind, importance: .optional)
        }
    }

    static func parseChoices(_ element: XmlNode) -> [TagPresetChoice] {
        var choices: [TagPresetChoice] = []
        for listEntry in element.children where listEntry.localName == "list_entry" {
            guard let value = listEntry.attribute("value") else { continue }
            let display = listEntry.attribute("display_value") ?? listEntry.attribute("short_description") ?? value
            choices.append(TagPresetChoice(value: value, label: display))
        }
        if !choices.isEmpty { return choices }

        guard let values = element.attribute("values") else { return [] }
        // JOSM combos split on "," and multiselects on ";" unless the element overrides the delimiter.
        let defaultDelimiter = element.localName == "combo" ? "," : ";"
        let custom = element.attribute("delimiter")
        let delimiter = (custom?.isEmpty == false ? custom! : defaultDelimiter)
        let parsedValues = splitValues(values, delimiter: delimiter)
        let displayValues = element.attribute("display_values").map { splitValues($0, delimiter: delimiter) }
        return parsedValues.enumerated().map { index, value in
            let display = (displayValues != nil && displayValues!.count == parsedValues.count) ? displayValues![index] : value
            return TagPresetChoice(value: value, label: display)
        }
    }

    private static func splitValues(_ raw: String, delimiter: String) -> [String] {
        // Splitting on a string delimiter (custom delimiters can be longer than one character).
        var parts: [String] = []
        var current = ""
        var index = raw.startIndex
        while index < raw.endIndex {
            if raw[index...].hasPrefix(delimiter) {
                parts.append(current)
                current = ""
                index = raw.index(index, offsetBy: delimiter.count)
            } else {
                current.append(raw[index])
                index = raw.index(after: index)
            }
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func isNumericKey(_ key: String) -> Bool {
        let lower = key.lowercased()
        if lower.contains("max") || lower.contains(":lanes") { return true }
        return ["lanes", "capacity", "levels", "height", "width", "length", "population", "ele"].contains(key)
    }

    /// Maps the `type` attribute tokens to geometry flags. `relation` is intentionally unmapped; an empty
    /// or missing attribute means any geometry while unknown tokens alone produce an empty set.
    static func parseGeometries(_ type: String?) -> TagPresetGeometry {
        guard let type = type, !type.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .any }
        var flags = TagPresetGeometry.none
        for token in type.split(separator: ",") {
            switch token.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "node": flags.insert(.point)
            case "way": flags.insert(.line)
            case "closedway": flags.formUnion([.line, .area])
            case "area", "multipolygon": flags.insert(.area)
            default: break
            }
        }
        return flags
    }

    static func categorize(_ tagPairs: [(key: String, value: String)], groupPath: String) -> TagPresetCategory {
        for (key, value) in tagPairs {
            if key.hasPrefix("addr") { return .address }
            if key == "highway" {
                switch value {
                case "footway", "cycleway", "path", "steps", "bridleway", "track", "pedestrian": return .path
                default: return .road
                }
            }
            switch key {
            case "building": return .building
            case "place": return .place
            case "amenity": return .amenity
            case "shop": return .shop
            case "landuse": return .landUse
            case "natural": return .natural
            case "public_transport", "railway", "aerialway", "aeroway", "waterway", "route": return .publicTransport
            default: break
            }
        }
        return groupCategory(groupPath)
    }

    private static func groupCategory(_ groupPath: String) -> TagPresetCategory {
        func has(_ needle: String) -> Bool { groupPath.range(of: needle, options: .caseInsensitive) != nil }
        if has("Address") { return .address }
        if has("Build") || has("House") { return .building }
        if has("Foot") || has("Path") || has("Bicycl") || has("Pedestrian") { return .path }
        if has("Highway") || has("Street") || has("Road") { return .road }
        if has("Transport") || has("Rail") || has("Aerial") || has("Airport") { return .publicTransport }
        if has("Shop") || has("Store") { return .shop }
        if has("Amenit") || has("Facilit") { return .amenity }
        if has("Land") { return .landUse }
        if has("Natural") || has("Water") || has("Forest") || has("Wood") || has("Coast") { return .natural }
        if has("Place") || has("City") || has("Town") || has("Village") { return .place }
        return .custom
    }

    private static func buildSearchTerms(name: String, tagPairs: [(key: String, value: String)], fields: [TagPresetField]) -> [String] {
        var terms: [String] = [name]
        for pair in tagPairs {
            terms.append(pair.key)
            terms.append("\(pair.key)=\(pair.value)")
            terms.append(pair.value)
        }
        for field in fields {
            terms.append(field.key)
            terms.append(field.label)
        }
        return terms
    }
}

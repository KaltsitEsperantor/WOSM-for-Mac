import Foundation

/// JOSM tagging preset catalog loaded from the bundled `defaultpresets.xml`.
public final class TagPresetCatalog {
    public static let shared = TagPresetCatalog()

    public private(set) var groups: [TagPresetGroup] = []
    public private(set) var allPresets: [TagPreset] = []
    public private(set) var isLoaded = false
    private var loadError: Error?

    private init() {}

    /// Loads the bundled catalog on first use (main thread recommended; parsing is cached).
    public func loadIfNeeded() {
        if isLoaded { return }
        isLoaded = true
        guard let url = AppInfo.resourceDirectory("Assets")?.appendingPathComponent("defaultpresets.xml"),
              let data = try? Data(contentsOf: url) else {
            return
        }
        do {
            let parsed = try TagPresetXmlParser.parse(data: data)
            groups = parsed.groups
            allPresets = parsed.presets
        } catch {
            loadError = error
            Logger.error("Failed to load default presets", error)
        }
    }

    /// Case-insensitive search over preset name, localized name, search terms and fixed tags.
    public func search(_ query: String, limit: Int = 200) -> [TagPreset] {
        loadIfNeeded()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.isEmpty { return Array(allPresets.prefix(limit)) }
        var scored: [(preset: TagPreset, score: Int)] = []
        for preset in allPresets {
            var score = 0
            let name = preset.name.lowercased()
            if name == text { score = 100 } else if name.hasPrefix(text) { score = 80 } else if name.contains(text) { score = 60 }
            if score == 0 {
                let localized = preset.displayName.lowercased()
                if localized.contains(text) { score = 55 }
            }
            if score == 0 {
                for term in preset.searchTerms where term.lowercased().contains(text) { score = 40; break }
            }
            if score == 0 {
                for (key, value) in preset.tags where key.lowercased().contains(text) || value.lowercased().contains(text) { score = 30; break }
            }
            if score > 0 { scored.append((preset, score)) }
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.preset.name < $1.preset.name }
        return scored.prefix(limit).map { $0.preset }
    }

    /// Group path for a preset (used in the browser list), e.g. "Roads / Highway".
    public func groupPath(for preset: TagPreset) -> String {
        loadIfNeeded()
        var path: [String] = []
        var visited = Set<ObjectIdentifier>()
        func find(in group: TagPresetGroup) -> Bool {
            if visited.contains(ObjectIdentifier(group)) { return false }
            visited.insert(ObjectIdentifier(group))
            if group.items.contains(where: { $0.id == preset.id }) {
                path.insert(group.displayName, at: 0)
                return true
            }
            for child in group.groups where find(in: child) {
                path.insert(group.displayName, at: 0)
                return true
            }
            return false
        }
        for group in groups where find(in: group) { break }
        if path.isEmpty, let group = groups.first(where: { $0.name == preset.categoryName() }) {
            path.append(group.displayName)
        }
        return path.joined(separator: " / ")
    }

    /// Returns the attributes obtained by applying `preset` to a feature's existing attributes:
    /// fixed tags are set, empty-value keys are removed, and text fields keep existing values.
    public static func apply(_ preset: TagPreset, to attributes: [String: String]) -> [String: String] {
        var result = attributes
        for (key, value) in preset.tags {
            if value.isEmpty {
                result.removeValue(forKey: key)
            } else {
                result[key] = value
            }
        }
        return result
    }
}

private extension TagPreset {
    func categoryName() -> String { "" }
}

/// Parses JOSM preset XML (groups, items, chunks/references, combo/text/check fields).
public enum TagPresetXmlParser {
    public struct Result {
        public var groups: [TagPresetGroup]
        public var presets: [TagPreset]
    }

    public static func parse(data: Data) throws -> Result {
        let root = try XmlReader.parse(data)
        var chunks: [String: XmlNode] = [:]
        for chunk in root.children("chunk") {
            if let id = chunk.attribute("id") { chunks[id] = chunk }
        }
        var allPresets: [TagPreset] = []
        var nextId = 0
        func makeId(_ name: String) -> String {
            nextId += 1
            return "preset-\(nextId)-\(name.lowercased().replacingOccurrences(of: " ", with: "-"))"
        }

        func parseGeometry(_ type: String?) -> TagPresetGeometry {
            guard let type = type?.lowercased(), !type.isEmpty else { return .any }
            var geometry = TagPresetGeometry.none
            for token in type.split(separator: ",") {
                switch token.trimmingCharacters(in: .whitespaces) {
                case "node": geometry.insert(.point)
                case "way": geometry.insert(.line)
                case "closedway", "area": geometry.insert(.area)
                case "relation", "multipolygon": break
                default: break
                }
            }
            return geometry.isEmpty ? .any : geometry
        }

        func parseItem(_ node: XmlNode) -> TagPreset {
            let name = node.attribute("name") ?? "Unnamed"
            let icon = node.attribute("icon").map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".svg", with: "") }
            var tags: [String: String] = [:]
            var fields: [TagPresetField] = []
            var searchTerms: [String] = []
            var context: String?
            var depth = 0
            var guardCount = 0

            func readChildren(_ parent: XmlNode, optional: Bool) {
                for child in parent.children {
                    guardCount += 1
                    if guardCount > 20_000 { return }
                    switch child.localName {
                    case "key":
                        guard let key = child.attribute("key"), !key.isEmpty else { continue }
                        let value = child.attribute("value") ?? ""
                        if !value.isEmpty || optional == false {
                            if value.isEmpty {
                                fields.append(TagPresetField(key: key, label: child.attribute("text") ?? key, kind: .text, importance: optional ? .optional : .recommended))
                            } else {
                                tags[key] = value
                            }
                        }
                    case "text", "textarea", "number", "url", "email", "identifier":
                        guard let key = child.attribute("key") else { continue }
                        let kind: TagPresetFieldKind = child.localName == "number" ? .number : .text
                        fields.append(TagPresetField(key: key, label: child.attribute("text") ?? key, kind: kind, importance: optional ? .optional : .recommended))
                    case "check":
                        guard let key = child.attribute("key") else { continue }
                        fields.append(TagPresetField(key: key, label: child.attribute("text") ?? key, kind: .checkbox, importance: optional ? .optional : .recommended))
                    case "combo", "multiselect":
                        guard let key = child.attribute("key") else { continue }
                        let raw = child.attribute("values") ?? ""
                        var choices: [TagPresetChoice] = []
                        for value in raw.split(separator: ",") {
                            let trimmed = value.trimmingCharacters(in: .whitespaces)
                            if !trimmed.isEmpty { choices.append(TagPresetChoice(value: trimmed, label: trimmed)) }
                        }
                        for entry in child.children("list_entry") {
                            if let value = entry.attribute("value"), let label = entry.attribute("short_description") ?? entry.attribute("display_values") ?? entry.attribute("value") {
                                choices.append(TagPresetChoice(value: value, label: label))
                            }
                        }
                        fields.append(TagPresetField(key: key, label: child.attribute("text") ?? key, kind: .choice, importance: optional ? .optional : .recommended, choices: choices.isEmpty ? nil : choices))
                    case "optional":
                        readChildren(child, optional: true)
                    case "preset":
                        // Nested convenience presets are flattened as their own presets.
                        break
                    case "reference":
                        if let ref = child.attribute("ref"), let chunk = chunks[ref], depth < 4 {
                            depth += 1
                            readChildren(chunk, optional: optional)
                            depth -= 1
                        }
                    case "label":
                        if let text = child.attribute("text"), !text.isEmpty { searchTerms.append(text) }
                    case "preset_name_label":
                        if child.attribute("text") != nil { context = "name" }
                    default:
                        break
                    }
                }
            }
            readChildren(node, optional: false)
            var category = TagPresetCategory.custom
            let lowerName = name.lowercased()
            if ["motorway", "trunk", "primary", "secondary", "tertiary", "residential", "road", "ring road"].contains(where: { lowerName.contains($0) }) { category = .road }
            else if lowerName.contains("path") || lowerName.contains("footway") || lowerName.contains("cycleway") { category = .path }
            else if lowerName.contains("building") { category = .building }
            else if lowerName.contains("address") { category = .address }
            let preset = TagPreset(
                id: makeId(name),
                name: name,
                category: category,
                geometries: parseGeometry(node.attribute("type")),
                tags: tags,
                fields: fields,
                searchTerms: searchTerms,
                icon: icon,
                nameContext: context)
            allPresets.append(preset)
            return preset
        }

        func parseGroup(_ node: XmlNode, parentPath: [String]) -> TagPresetGroup {
            let name = node.attribute("name") ?? "Group"
            let path = parentPath + [name]
            var items: [TagPreset] = []
            var subgroups: [TagPresetGroup] = []
            for child in node.children {
                switch child.localName {
                case "item": items.append(parseItem(child))
                case "group": subgroups.append(parseGroup(child, parentPath: path))
                default: break
                }
            }
            return TagPresetGroup(
                key: path.joined(separator: "/").lowercased().replacingOccurrences(of: " ", with: "-"),
                name: name,
                icon: node.attribute("icon").map { ($0 as NSString).lastPathComponent },
                groups: subgroups,
                items: items,
                nameContext: nil)
        }

        var groups: [TagPresetGroup] = []
        for node in root.children {
            switch node.localName {
            case "group": groups.append(parseGroup(node, parentPath: []))
            case "item": _ = parseItem(node)
            default: break
            }
        }
        if allPresets.isEmpty && !groups.isEmpty {
            // Defensive: nothing parsed.
            Logger.info("Default preset catalog is empty")
        }
        return Result(groups: groups, presets: allPresets)
    }
}

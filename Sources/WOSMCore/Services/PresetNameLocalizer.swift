import Foundation

/// Resolves localized display names for tagging presets and groups from the bundled
/// JOSM translation datasets (`PresetNames.<lang>.xml`). Mirrors JOSM: entries with a
/// `Context` are keyed by (name, context); missing translations fall back to the English name.
public enum PresetNameLocalizer {
    private static let keySeparator = "\u{1F}"
    private static let lock = NSLock()
    private static var cache: [String: [String: String]] = [:]

    public static func name(for preset: TagPreset?) -> String {
        guard let preset = preset else { return "" }
        return name(preset.name, context: preset.nameContext)
    }

    public static func name(for group: TagPresetGroup?) -> String {
        guard let group = group else { return "" }
        return name(group.name, context: group.nameContext)
    }

    public static func name(_ name: String?, context: String? = nil) -> String {
        guard let name = name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return name ?? ""
        }
        return nameForLanguage(LocalizationService.shared.resolvedLanguageId, name, context: context)
    }

    public static func nameForLanguage(_ languageId: String, _ name: String?, context: String? = nil) -> String {
        guard let name = name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return name ?? ""
        }
        if languageId.isEmpty || languageId.lowercased() == "en" { return name }
        let entries = load(languageId)
        guard !entries.isEmpty else { return name }
        let key = name + keySeparator + (context ?? "")
        return entries[key] ?? name
    }

    /// Clears cached translation tables (used by tests).
    public static func clearCache() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
    }

    private static func load(_ languageId: String) -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[languageId] { return cached }
        var entries: [String: String] = [:]
        if let directory = AppInfo.resourceDirectory("Assets") {
            let url = directory.appendingPathComponent("PresetNames.\(languageId).xml")
            if let data = try? Data(contentsOf: url) {
                entries = parse(data)
            }
        }
        cache[languageId] = entries
        return entries
    }

    private static func parse(_ data: Data) -> [String: String] {
        var entries: [String: String] = [:]
        let delegate = EntryDelegate { name, context, value in
            let key = name + keySeparator + (context ?? "")
            if entries[key] == nil { entries[key] = value }
        }
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return entries
    }

    private final class EntryDelegate: NSObject, XMLParserDelegate {
        private let onEntry: (String, String?, String) -> Void

        init(onEntry: @escaping (String, String?, String) -> Void) {
            self.onEntry = onEntry
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            guard elementName == "Entry", let name = attributeDict["Name"], let value = attributeDict["Value"] else { return }
            onEntry(name, attributeDict["Context"], value)
        }
    }
}

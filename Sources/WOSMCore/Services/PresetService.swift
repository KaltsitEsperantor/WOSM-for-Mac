import Foundation

/// A source of preset groups and presets (built-in catalog or one JOSM XML document).
public protocol TagPresetSource {
    var id: String { get }
    var name: String { get }
    var rootGroups: [TagPresetGroup] { get }
    var presets: [TagPreset] { get }
    func findPreset(_ presetId: String?) -> TagPreset?
    func findGroup(_ groupKey: String?) -> TagPresetGroup?
}

/// The 20 built-in presets exposed as a single `builtin` root group.
public final class BuiltInPresetSource: TagPresetSource {
    public static let shared = BuiltInPresetSource()

    public let id = "builtin"
    public let name = "Built-in"
    public let presets: [TagPreset] = TagPresetCatalog.all
    public let rootGroups: [TagPresetGroup]

    private init() {
        rootGroups = [TagPresetGroup(key: "builtin", name: "Built-in", icon: nil, groups: [], items: TagPresetCatalog.all, nameContext: nil)]
    }

    public func findPreset(_ presetId: String?) -> TagPreset? {
        guard let presetId = presetId else { return nil }
        return presets.first { $0.id == presetId }
    }

    public func findGroup(_ groupKey: String?) -> TagPresetGroup? {
        guard let groupKey = groupKey else { return nil }
        return rootGroups.first { $0.key == groupKey }
    }
}

/// Presets parsed from JOSM XML: the bundled `defaultpresets.xml`, or the user file
/// `~/Library/Application Support/WOSM/presets.xml` when present.
public final class XmlTagPresetSource: TagPresetSource {
    public let id = "xml"
    public let name = "JOSM XML presets"
    public let presetSet: TagPresetSet
    private let presetsById: [String: TagPreset]
    private let groupsByKey: [String: TagPresetGroup]

    /// Loads the bundled preset file, replacing it with the user `presets.xml` when readable.
    public static func createBundled() throws -> XmlTagPresetSource {
        guard let url = AppInfo.resourceDirectory("Assets")?.appendingPathComponent("defaultpresets.xml") else {
            throw NSError(domain: "WOSM.Presets", code: 1, userInfo: [NSLocalizedDescriptionKey: "Bundled defaultpresets.xml was not found."])
        }
        var data = try Data(contentsOf: url)
        let userFile = AppPaths.presetsFile
        if FileManager.default.fileExists(atPath: userFile.path) {
            do {
                data = try Data(contentsOf: userFile)
            } catch {
                Logger.error("Failed to read user preset file", error)
            }
        }
        return try XmlTagPresetSource(set: TagPresetXmlParser.parse(data: data).set)
    }

    public static func fromXml(_ xml: String) throws -> XmlTagPresetSource {
        return try XmlTagPresetSource(set: TagPresetXmlParser.parse(xml: xml).set)
    }

    public static func fromSet(_ set: TagPresetSet) -> XmlTagPresetSource {
        return XmlTagPresetSource(set: set)
    }

    private init(set: TagPresetSet) {
        self.presetSet = set
        var byId: [String: TagPreset] = [:]
        for preset in set.presets where byId[preset.id] == nil { byId[preset.id] = preset }
        presetsById = byId
        var groups: [String: TagPresetGroup] = [:]
        func collect(_ group: TagPresetGroup) {
            if groups[group.key] == nil { groups[group.key] = group }
            for child in group.groups { collect(child) }
        }
        for group in set.rootGroups { collect(group) }
        groupsByKey = groups
    }

    public var rootGroups: [TagPresetGroup] { presetSet.rootGroups }
    public var presets: [TagPreset] { presetSet.presets }

    public func findPreset(_ presetId: String?) -> TagPreset? {
        guard let presetId = presetId else { return nil }
        return presetsById[presetId]
    }

    public func findGroup(_ groupKey: String?) -> TagPresetGroup? {
        guard let groupKey = groupKey else { return nil }
        return groupsByKey[groupKey]
    }
}

/// Facade over the built-in catalog and the bundled/user JOSM XML presets.
public final class PresetService {
    public static let shared: PresetService = {
        var sources: [TagPresetSource] = [BuiltInPresetSource.shared]
        do {
            sources.append(try XmlTagPresetSource.createBundled())
        } catch {
            Logger.error("Failed to load JOSM XML presets", error)
        }
        return PresetService(sources: sources)
    }()

    public let sources: [TagPresetSource]
    public let rootGroups: [TagPresetGroup]
    public let presets: [TagPreset]
    private let presetsById: [String: TagPreset]
    private let groupsByKey: [String: TagPresetGroup]

    public init(sources: [TagPresetSource]) {
        self.sources = sources
        rootGroups = sources.flatMap { $0.rootGroups }
        presets = sources.flatMap { $0.presets }
        var byId: [String: TagPreset] = [:]
        for preset in presets where byId[preset.id] == nil { byId[preset.id] = preset }
        presetsById = byId
        var groups: [String: TagPresetGroup] = [:]
        func collect(_ group: TagPresetGroup) {
            if groups[group.key] == nil { groups[group.key] = group }
            for child in group.groups { collect(child) }
        }
        for group in rootGroups { collect(group) }
        groupsByKey = groups
    }

    /// Exact (case-sensitive) preset lookup by ID; works for the built-in and XML sources.
    public func findPreset(_ presetId: String?) -> TagPreset? {
        guard let presetId = presetId else { return nil }
        return presetsById[presetId]
    }

    /// Exact group lookup by key; first group wins when keys repeat.
    public func findGroup(_ groupKey: String?) -> TagPresetGroup? {
        guard let groupKey = groupKey else { return nil }
        return groupsByKey[groupKey]
    }

    /// Group items first, then each child group's items recursively (pre-order).
    public static func flattenItems(_ group: TagPresetGroup) -> [TagPreset] {
        var items = group.items
        for child in group.groups { items.append(contentsOf: flattenItems(child)) }
        return items
    }

    /// The group path of a preset for display, e.g. "Highways / Streets".
    public func groupPath(for preset: TagPreset) -> String {
        var path: [String] = []
        var visited = Set<ObjectIdentifier>()
        func find(_ group: TagPresetGroup) -> Bool {
            if visited.contains(ObjectIdentifier(group)) { return false }
            visited.insert(ObjectIdentifier(group))
            if group.items.contains(where: { $0.id == preset.id }) {
                path.insert(group.displayName, at: 0)
                return true
            }
            for child in group.groups where find(child) {
                path.insert(group.displayName, at: 0)
                return true
            }
            return false
        }
        for group in rootGroups where find(group) { break }
        return path.joined(separator: " / ")
    }
}

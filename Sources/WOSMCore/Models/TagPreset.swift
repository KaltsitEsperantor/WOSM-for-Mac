import Foundation

public struct TagPresetGeometry: OptionSet, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let none = TagPresetGeometry([])
    public static let point = TagPresetGeometry(rawValue: 1)
    public static let line = TagPresetGeometry(rawValue: 2)
    public static let area = TagPresetGeometry(rawValue: 4)
    public static let any: TagPresetGeometry = [.point, .line, .area]
}

public enum TagPresetCategory: Int, CaseIterable {
    case road = 0
    case path
    case building
    case address
    case place
    case amenity
    case shop
    case landUse
    case natural
    case publicTransport
    case custom
}

public enum TagPresetFieldKind: Int {
    case text = 0
    case number
    case choice
    case checkbox
}

public enum TagPresetFieldImportance: Int {
    case recommended = 0
    case optional
}

public struct TagPresetChoice: Hashable {
    public let value: String
    public let label: String

    public init(value: String, label: String) {
        self.value = value
        self.label = label
    }
}

public struct TagPresetField: Hashable {
    public let key: String
    public let label: String
    public let kind: TagPresetFieldKind
    public let importance: TagPresetFieldImportance
    public let choices: [TagPresetChoice]?

    public init(
        key: String,
        label: String,
        kind: TagPresetFieldKind,
        importance: TagPresetFieldImportance = .optional,
        choices: [TagPresetChoice]? = nil
    ) {
        self.key = key
        self.label = label
        self.kind = kind
        self.importance = importance
        self.choices = choices
    }
}

/// A JOSM-style tagging preset.
public struct TagPreset: Hashable {
    public let id: String
    public let name: String
    public let category: TagPresetCategory
    public let geometries: TagPresetGeometry
    public let tags: [String: String]
    public let fields: [TagPresetField]
    public let searchTerms: [String]
    public let icon: String?
    public let nameContext: String?

    public init(
        id: String,
        name: String,
        category: TagPresetCategory,
        geometries: TagPresetGeometry,
        tags: [String: String],
        fields: [TagPresetField] = [],
        searchTerms: [String] = [],
        icon: String? = nil,
        nameContext: String? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.geometries = geometries
        self.tags = tags
        self.fields = fields
        self.searchTerms = searchTerms
        self.icon = icon
        self.nameContext = nameContext
    }

    /// Localized display name for the current UI language, falling back to the English name.
    public var displayName: String {
        PresetNameLocalizer.name(name, context: nameContext)
    }
}

public final class TagPresetGroup {
    public let key: String
    public let name: String
    public let icon: String?
    public let groups: [TagPresetGroup]
    public let items: [TagPreset]
    public let nameContext: String?

    public init(
        key: String,
        name: String,
        icon: String? = nil,
        groups: [TagPresetGroup] = [],
        items: [TagPreset] = [],
        nameContext: String? = nil
    ) {
        self.key = key
        self.name = name
        self.icon = icon
        self.groups = groups
        self.items = items
        self.nameContext = nameContext
    }

    /// Localized display name for the current UI language, falling back to the English name.
    public var displayName: String {
        PresetNameLocalizer.name(name, context: nameContext)
    }
}

/// Persisted configuration for one custom button on the preset toolbar.
public final class PresetToolbarButton: Codable {
    public var id: String
    public var presetId: String?
    public var groupKey: String?
    public var label: String
    public var icon: String?

    public init(id: String = MapFeature.newId(), presetId: String? = nil, groupKey: String? = nil, label: String = "", icon: String? = nil) {
        self.id = id
        self.presetId = presetId
        self.groupKey = groupKey
        self.label = label
        self.icon = icon
    }

    public func clone() -> PresetToolbarButton {
        PresetToolbarButton(id: id, presetId: presetId, groupKey: groupKey, label: label, icon: icon)
    }

    private enum CodingKeys: String, CodingKey {
        case id = "Id"
        case presetId = "PresetId"
        case groupKey = "GroupKey"
        case label = "Label"
        case icon = "Icon"
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? MapFeature.newId()
        presetId = try container.decodeIfPresent(String.self, forKey: .presetId)
        groupKey = try container.decodeIfPresent(String.self, forKey: .groupKey)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
    }

    /// Writes every key, emitting JSON `null` for unset nullable fields (matching the original settings shape).
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        if let presetId = presetId { try container.encode(presetId, forKey: .presetId) } else { try container.encodeNil(forKey: .presetId) }
        if let groupKey = groupKey { try container.encode(groupKey, forKey: .groupKey) } else { try container.encodeNil(forKey: .groupKey) }
        try container.encode(label, forKey: .label)
        if let icon = icon { try container.encode(icon, forKey: .icon) } else { try container.encodeNil(forKey: .icon) }
    }
}

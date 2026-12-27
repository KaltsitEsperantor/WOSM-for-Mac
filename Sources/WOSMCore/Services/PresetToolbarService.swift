import Foundation

public enum PresetToolbarActionKind {
    case single
    case group
}

/// One resolved button on the preset toolbar: either a single preset or a group whose click opens a menu.
public struct PresetToolbarAction {
    public let buttonId: String
    public let label: String
    public let icon: String?
    public let kind: PresetToolbarActionKind
    public let preset: TagPreset?
    public let group: TagPresetGroup?
    public let groupPresets: [TagPreset]

    public init(
        buttonId: String,
        label: String,
        icon: String?,
        kind: PresetToolbarActionKind,
        preset: TagPreset? = nil,
        group: TagPresetGroup? = nil,
        groupPresets: [TagPreset] = []
    ) {
        self.buttonId = buttonId
        self.label = label
        self.icon = icon
        self.kind = kind
        self.preset = preset
        self.group = group
        self.groupPresets = groupPresets
    }
}

/// Resolves persisted preset toolbar buttons against the preset catalog.
public enum PresetToolbarService {
    /// Persisted order is kept; entries whose preset/group no longer resolves (or groups without items) are skipped.
    /// A non-empty `PresetId` takes precedence over `GroupKey`, matching the original.
    public static func resolve(_ buttons: [PresetToolbarButton], _ service: PresetService) -> [PresetToolbarAction] {
        var actions: [PresetToolbarAction] = []
        actions.reserveCapacity(buttons.count)
        for button in buttons {
            if let presetId = button.presetId, !presetId.isEmpty {
                guard let preset = service.findPreset(presetId) else { continue }
                let label = button.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? preset.name : button.label
                actions.append(PresetToolbarAction(
                    buttonId: button.id,
                    label: label,
                    icon: button.icon ?? preset.icon,
                    kind: .single,
                    preset: preset))
            } else if let groupKey = button.groupKey, !groupKey.isEmpty {
                guard let group = service.findGroup(groupKey) else { continue }
                let items = PresetService.flattenItems(group)
                if items.isEmpty { continue }
                let label = button.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? group.name : button.label
                actions.append(PresetToolbarAction(
                    buttonId: button.id,
                    label: label,
                    icon: button.icon ?? group.icon,
                    kind: .group,
                    group: group,
                    groupPresets: items))
            }
        }
        return actions
    }

    /// Removes entries that resolve to neither a preset nor a group; returns true when the list changed.
    @discardableResult
    public static func removeUnresolvable(_ buttons: inout [PresetToolbarButton], _ service: PresetService) -> Bool {
        var changed = false
        var index = buttons.count - 1
        while index >= 0 {
            let button = buttons[index]
            let presetResolvable = !(button.presetId ?? "").isEmpty && service.findPreset(button.presetId) != nil
            let groupResolvable = !(button.groupKey ?? "").isEmpty && service.findGroup(button.groupKey) != nil
            if !presetResolvable && !groupResolvable {
                buttons.remove(at: index)
                changed = true
            }
            index -= 1
        }
        return changed
    }
}

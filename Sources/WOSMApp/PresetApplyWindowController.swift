import AppKit
import WOSMCore

/// Modal window that shows a preset's fields, pre-fills them from the selected features and returns a
/// `key → value?` map for tag application. Mirrors the original `PresetApplyWindow` (520×620, min 420×380).
final class PresetApplyWindowController: NSWindowController {
    private let preset: TagPreset
    private let features: [MapFeature]

    private enum Editor {
        case text(NSTextField)
        case choice(NSComboBox, [TagPresetChoice])
        case checkbox(NSButton, initial: String?)
    }

    private var editors: [(field: TagPresetField, editor: Editor)] = []
    /// Result of the last Apply click (`nil` = leave the tag unchanged).
    private(set) var fieldValues: [String: String?] = [:]

    init(preset: TagPreset, features: [MapFeature]) {
        self.preset = preset
        self.features = features
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 620),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false)
        window.title = L10n.t("PresetFields.Title")
        window.minSize = NSSize(width: 420, height: 380)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        ThemeUI.applyWindowAppearance(to: window)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        // Header: preset display name, description, fixed tags line.
        let nameLabel = NSTextField(wrappingLabelWithString: preset.displayName)
        nameLabel.font = NSFont.systemFont(ofSize: 16, weight: .semibold)
        nameLabel.textColor = ThemeUI.text

        let descriptionLabel = NSTextField(wrappingLabelWithString: L10n.t("PresetFields.Description"))
        descriptionLabel.font = NSFont.systemFont(ofSize: 12)
        descriptionLabel.textColor = ThemeUI.mutedText

        let fixedTagsText = preset.tags.map { "\($0.key)=\($0.value)" }.joined(separator: "   ")
        let fixedTagsLabel = NSTextField(wrappingLabelWithString: fixedTagsText.isEmpty ? "" : OSMMessageFormat.format(L10n.t("PresetFields.FixedTagsFormat"), [fixedTagsText]))
        fixedTagsLabel.font = NSFont(name: "Menlo", size: 11) ?? NSFont.systemFont(ofSize: 11)
        fixedTagsLabel.textColor = ThemeUI.mutedText
        fixedTagsLabel.isHidden = preset.tags.isEmpty

        let header = NSStackView(views: [nameLabel, descriptionLabel, fixedTagsLabel])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 4
        header.setCustomSpacing(8, after: descriptionLabel)
        header.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(header)

        // Fields inside a vertical scroll view.
        let fieldsStack = NSStackView()
        fieldsStack.orientation = .vertical
        fieldsStack.alignment = .leading
        fieldsStack.spacing = 8
        fieldsStack.translatesAutoresizingMaskIntoConstraints = false
        for field in preset.fields {
            let row = makeFieldRow(field)
            fieldsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: fieldsStack.widthAnchor).isActive = true
        }
        if preset.fields.contains(where: { $0.importance == .recommended }) {
            let hint = NSTextField(wrappingLabelWithString: L10n.t("PresetFields.RecommendedHint"))
            hint.font = NSFont.systemFont(ofSize: 11)
            hint.textColor = ThemeUI.mutedText
            fieldsStack.addArrangedSubview(hint)
            hint.widthAnchor.constraint(equalTo: fieldsStack.widthAnchor).isActive = true
        }

        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        let documentView = FlippedContainerView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(fieldsStack)
        scrollView.documentView = documentView
        root.addSubview(scrollView)
        NSLayoutConstraint.activate([
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            fieldsStack.topAnchor.constraint(equalTo: documentView.topAnchor),
            fieldsStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            fieldsStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -8),
            fieldsStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
        ])

        // Bottom buttons: Apply (default) and Cancel.
        let applyButton = NSButton.pushButton(L10n.t("PresetFields.Apply"), target: self, action: #selector(applyClicked(_:)))
        applyButton.keyEquivalent = "\r"
        let cancelButton = NSButton.pushButton(L10n.t("Common.Cancel"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        let buttonRow = NSStackView(views: [applyButton, cancelButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 6
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(buttonRow)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            nameLabel.widthAnchor.constraint(equalTo: header.widthAnchor),
            descriptionLabel.widthAnchor.constraint(equalTo: header.widthAnchor),
            fixedTagsLabel.widthAnchor.constraint(equalTo: header.widthAnchor),
            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            scrollView.bottomAnchor.constraint(equalTo: buttonRow.topAnchor, constant: -12),
            buttonRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            buttonRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
            applyButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
        ])
    }

    private func makeFieldRow(_ field: TagPresetField) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let initial = initialValue(for: field.key)
        let editorView: NSView
        let labelText = fieldLabel(field)
        switch field.kind {
        case .choice:
            let combo = NSComboBox()
            combo.translatesAutoresizingMaskIntoConstraints = false
            combo.isEditable = true
            combo.completes = true
            combo.numberOfVisibleItems = 12
            let choices = field.choices ?? []
            combo.addItems(withObjectValues: [""] + choices.map { $0.label })
            if let initial = initial {
                combo.stringValue = initial
                if let index = choices.firstIndex(where: { $0.value == initial }) {
                    combo.selectItem(at: index + 1)
                }
            }
            editorView = combo
            editors.append((field, .choice(combo, choices)))
        case .checkbox:
            let checkbox = NSButton(checkboxWithTitle: labelText, target: nil, action: nil)
            checkbox.translatesAutoresizingMaskIntoConstraints = false
            checkbox.allowsMixedState = true
            if let initial = initial {
                checkbox.state = isNegativeValue(initial) ? .off : .on
            } else {
                checkbox.state = .mixed
            }
            editorView = checkbox
            editors.append((field, .checkbox(checkbox, initial: initial)))
        case .text, .number:
            let textField = NSTextField()
            textField.translatesAutoresizingMaskIntoConstraints = false
            textField.font = NSFont.systemFont(ofSize: 13)
            textField.stringValue = initial ?? ""
            textField.placeholderString = field.importance == .recommended ? "*" : ""
            editorView = textField
            editors.append((field, .text(textField)))
        }

        let label = NSTextField(wrappingLabelWithString: labelText)
        label.font = NSFont.systemFont(ofSize: 13)
        label.textColor = ThemeUI.text
        label.translatesAutoresizingMaskIntoConstraints = false
        label.isHidden = field.kind == .checkbox
        row.addSubview(label)
        row.addSubview(editorView)

        var constraints: [NSLayoutConstraint] = [
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.topAnchor.constraint(equalTo: row.topAnchor, constant: 2),
            label.widthAnchor.constraint(equalToConstant: 158),
            editorView.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 170),
            editorView.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            editorView.topAnchor.constraint(equalTo: row.topAnchor),
            editorView.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ]
        if field.kind != .checkbox {
            constraints.append(label.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        return row
    }

    private func initialValue(for key: String) -> String? {
        let values = features.map { $0.attributes[key] }
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        if let first = first, !first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return first }
        if first == nil, let presetValue = preset.tags[key] { return presetValue }
        return nil
    }

    private func isNegativeValue(_ value: String) -> Bool {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "no" || normalized == "false" || normalized == "0"
    }

    private func fieldLabel(_ field: TagPresetField) -> String {
        let key: String
        switch field.key.lowercased() {
        case "name": key = "PresetFields.Field.Name"
        case "maxspeed": key = "PresetFields.Field.SpeedLimit"
        case "lanes": key = "PresetFields.Field.Lanes"
        case "lanes:forward": key = "PresetFields.Field.LanesForward"
        case "lanes:backward": key = "PresetFields.Field.LanesBackward"
        case "ref": key = "PresetFields.Field.Reference"
        case "bridge": key = "PresetFields.Field.Bridge"
        case "tunnel": key = "PresetFields.Field.Tunnel"
        case "ford": key = "PresetFields.Field.Ford"
        case "embankment": key = "PresetFields.Field.Embankment"
        case "cutting": key = "PresetFields.Field.Cutting"
        case "layer": key = "PresetFields.Field.Layer"
        case "surface": key = "PresetFields.Field.Surface"
        case "access": key = "PresetFields.Field.Access"
        case "oneway": key = "PresetFields.Field.OneWay"
        case "width": key = "PresetFields.Field.Width"
        case "height": key = "PresetFields.Field.Height"
        case "building:levels": key = "PresetFields.Field.BuildingLevels"
        default: key = ""
        }
        let localized = key.isEmpty ? "" : L10n.t(key)
        let text = (localized.isEmpty || localized == key) ? field.label : localized
        return field.importance == .recommended ? "\(text) *" : text
    }

    @objc private func applyClicked(_ sender: Any?) {
        var values: [String: String?] = [:]
        for (field, editor) in editors {
            switch editor {
            case .checkbox(let checkbox, let initial):
                if checkbox.state == .mixed {
                    values[field.key] = nil
                } else {
                    let isChecked = checkbox.state == .on
                    if let existing = initial, isNegativeValue(existing) == !isChecked {
                        values[field.key] = existing
                    } else {
                        values[field.key] = isChecked ? "yes" : "no"
                    }
                }
            case .choice(let combo, let choices):
                let index = combo.indexOfSelectedItem
                let text = combo.stringValue
                if index >= 0, index < choices.count + 1, choices.indices.contains(index - 1) {
                    let choice = choices[index - 1]
                    if text == choice.label {
                        values[field.key] = choice.value.isEmpty ? nil : choice.value
                        continue
                    }
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                values[field.key] = trimmed.isEmpty ? nil : trimmed
            case .text(let textField):
                let trimmed = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                values[field.key] = trimmed.isEmpty ? nil : trimmed
            }
        }
        fieldValues = values
        finish(true)
    }

    @objc private func cancelClicked(_ sender: Any?) {
        finish(false)
    }

    private func finish(_ accepted: Bool) {
        if let window = window {
            if let parent = window.sheetParent {
                parent.endSheet(window, returnCode: accepted ? .OK : .cancel)
            } else {
                window.orderOut(nil)
            }
        }
    }
}

/// Flipped, non-drawing container used as the document view of scroll views built from Auto Layout stacks.
final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
}

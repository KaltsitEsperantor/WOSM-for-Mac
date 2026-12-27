import AppKit
import WOSMCore

/// Modal editor for a user theme: name, author, base appearance, font family and the 12 color
/// tokens. Mirrors the original `ThemeEditorWindow` (validation and saving live in `ThemeService`).
final class ThemeEditorWindowController: NSWindowController {
    private let source: ThemeDefinition?
    private let existing: ThemeDefinition?
    /// The saved theme; valid after the sheet finishes with `.OK`.
    private(set) var savedTheme: ThemeDefinition?

    private let nameField = NSTextField()
    private let authorField = NSTextField()
    private let basePopup = NSPopUpButton()
    private let fontField = NSTextField()
    private var colorFields: [(token: String, field: NSTextField)] = []

    private static let colorLabels: [(token: String, key: String)] = [
        ("window", "Settings.ThemeColorWindow"),
        ("surface", "Settings.ThemeColorSurface"),
        ("surfaceAlt", "Settings.ThemeColorSurfaceAlt"),
        ("text", "Settings.ThemeColorText"),
        ("mutedText", "Settings.ThemeColorMutedText"),
        ("border", "Settings.ThemeColorBorder"),
        ("accent", "Settings.ThemeColorAccent"),
        ("accentText", "Settings.ThemeColorAccentText"),
        ("selection", "Settings.ThemeColorSelection"),
        ("selectionText", "Settings.ThemeColorSelectionText"),
        ("mapBackground", "Settings.ThemeColorMapBackground"),
        ("error", "Settings.ThemeColorError"),
    ]

    init(source: ThemeDefinition?, existing: ThemeDefinition?, defaultName: String) {
        self.source = source
        self.existing = existing
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false)
        window.title = L10n.t("Settings.ThemeEditorTitle")
        window.minSize = NSSize(width: 460, height: 420)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        ThemeUI.applyWindowAppearance(to: window)
        buildUI(defaultName: defaultName)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI(defaultName: String) {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let document = FlippedContainerView()
        document.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document
        root.addSubview(scroll)
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -14),
        ])

        func configure(_ field: NSTextField, width: CGFloat? = nil) {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.font = NSFont.systemFont(ofSize: 12)
            if let width = width {
                field.widthAnchor.constraint(equalToConstant: width).isActive = true
            }
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        func formRow(_ labelText: String, _ content: NSView, labelWidth: CGFloat = 120) -> NSView {
            let label = NSTextField(wrappingLabelWithString: labelText)
            label.font = NSFont.systemFont(ofSize: 12)
            label.textColor = ThemeUI.text
            label.translatesAutoresizingMaskIntoConstraints = false
            label.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
            content.translatesAutoresizingMaskIntoConstraints = false
            let row = NSStackView(views: [label, content])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 10
            row.translatesAutoresizingMaskIntoConstraints = false
            return row
        }
        func addFullWidth(_ view: NSView) {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        configure(nameField)
        configure(authorField)
        configure(fontField)
        basePopup.translatesAutoresizingMaskIntoConstraints = false
        basePopup.addItem(withTitle: L10n.t("Settings.ThemeBaseLight"))
        basePopup.lastItem?.representedObject = "light"
        basePopup.addItem(withTitle: L10n.t("Settings.ThemeBaseDark"))
        basePopup.lastItem?.representedObject = "dark"
        basePopup.widthAnchor.constraint(equalToConstant: 180).isActive = true

        nameField.stringValue = existing?.name ?? defaultName
        authorField.stringValue = existing?.author ?? source?.author ?? ""
        let base = (existing?.baseTheme ?? source?.baseTheme ?? "light").lowercased()
        basePopup.selectItem(at: base == "dark" ? 1 : 0)
        fontField.stringValue = existing?.fontFamily ?? source?.fontFamily ?? "Segoe UI"

        addFullWidth(formRow(L10n.t("Settings.ThemeName"), nameField))
        addFullWidth(formRow(L10n.t("Settings.ThemeAuthor"), authorField))
        addFullWidth(formRow(L10n.t("Settings.ThemeBase"), basePopup))
        addFullWidth(formRow(L10n.t("Settings.ThemeFontFamily"), fontField))

        let colorsTitle = NSTextField.label(L10n.t("Settings.ThemeColors"), size: 14, color: ThemeUI.text, weight: .semibold)
        addFullWidth(colorsTitle)
        let formatNote = NSTextField(wrappingLabelWithString: L10n.t("Settings.ThemeColorFormat"))
        formatNote.font = NSFont.systemFont(ofSize: 11)
        formatNote.textColor = ThemeUI.mutedText
        addFullWidth(formatNote)

        // Resolved starting colors: base defaults overlaid with the source theme's explicit colors.
        var initialColors = ThemeService.defaultColors(forBase: base)
        if let source = source {
            for (key, value) in source.colors where ThemeService.isValidHexColor(value) { initialColors[key] = value }
        }
        for entry in ThemeEditorWindowController.colorLabels {
            let field = NSTextField()
            configure(field, width: 120)
            field.stringValue = initialColors[entry.token] ?? ""
            field.font = NSFont(name: "Menlo", size: 12) ?? NSFont.systemFont(ofSize: 12)
            colorFields.append((entry.token, field))
            let labelText = L10n.t(entry.key)
            let label = labelText == entry.key ? entry.token : labelText
            addFullWidth(formRow(label, field, labelWidth: 180))
        }

        let cancelButton = NSButton.pushButton(L10n.t("Settings.ThemeCancel"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        let saveButton = NSButton.pushButton(L10n.t("Settings.ThemeSave"), target: self, action: #selector(saveClicked(_:)))
        saveButton.keyEquivalent = "\r"
        let buttonRow = NSStackView(views: [NSView(), cancelButton, saveButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(buttonRow)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: buttonRow.topAnchor, constant: -8),
            buttonRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            buttonRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            cancelButton.widthAnchor.constraint(equalToConstant: 90),
            saveButton.widthAnchor.constraint(equalToConstant: 90),
        ])
    }

    @objc private func saveClicked(_ sender: Any?) {
        var colors: [String: String] = [:]
        for entry in colorFields { colors[entry.token] = entry.field.stringValue }
        let base = (basePopup.selectedItem?.representedObject as? String) ?? "light"
        do {
            let saved = try ThemeService.shared.saveUserTheme(
                existing: existing,
                source: source,
                name: nameField.stringValue,
                author: authorField.stringValue,
                version: existing?.version ?? "1.0",
                baseTheme: base,
                fontFamily: fontField.stringValue,
                colors: colors)
            savedTheme = saved
            finish(true)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.t("Settings.ThemeSaveErrorTitle")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: L10n.t("Common.Close"))
            if let window = window {
                alert.beginSheetModal(for: window, completionHandler: nil)
            } else {
                alert.runModal()
            }
        }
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

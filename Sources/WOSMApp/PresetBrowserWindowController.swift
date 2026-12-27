import AppKit
import WOSMCore

/// Searchable JOSM preset browser: applies a preset's fixed tags to the selected features.
final class PresetBrowserWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let session: EditorSession
    private let searchField = NSSearchField()
    private let table = NSTableView()
    private let summaryLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
    private var results: [TagPreset] = []
    private let catalog = TagPresetCatalog.shared

    init(session: EditorSession) {
        self.session = session
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 520),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Presets"
        window.minSize = NSSize(width: 420, height: 320)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        buildUI()
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Search presets (e.g. Motorway, Cafe, Building)…"
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))

        table.translatesAutoresizingMaskIntoConstraints = false
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 20
        table.backgroundColor = ThemeUI.surface
        table.target = self
        table.doubleAction = #selector(applyPreset(_:))
        let nameColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameColumn.title = "Preset"
        nameColumn.width = 240
        let pathColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        pathColumn.title = "Group"
        pathColumn.width = 220
        let tagsColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tags"))
        tagsColumn.title = "Tags"
        tagsColumn.width = 160
        table.addTableColumn(nameColumn)
        table.addTableColumn(pathColumn)
        table.addTableColumn(tagsColumn)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        root.addSubview(searchField)
        root.addSubview(scroll)

        let applyButton = NSButton.pushButton("Apply to selection", target: self, action: #selector(applyPreset(_:)))
        applyButton.keyEquivalent = "\r"
        let closeButton = NSButton.pushButton(L10n.t("Common.Close"), target: self, action: #selector(closeWindow(_:)))
        for view in [summaryLabel, applyButton, closeButton] { root.addSubview(view) }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: applyButton.topAnchor, constant: -10),
            applyButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            applyButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            summaryLabel.centerYAnchor.constraint(equalTo: applyButton.centerYAnchor),
            summaryLabel.leadingAnchor.constraint(equalTo: applyButton.trailingAnchor, constant: 12),
            summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -8),
            closeButton.centerYAnchor.constraint(equalTo: applyButton.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            closeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 70),
        ])
    }

    private func reload() {
        catalog.loadIfNeeded()
        results = catalog.search(searchField.stringValue)
        table.reloadData()
        if catalog.allPresets.isEmpty {
            summaryLabel.stringValue = "No presets found in the bundled catalog."
        } else if table.selectedRow >= 0 && table.selectedRow < results.count {
            summaryLabel.stringValue = "\(results.count) of \(catalog.allPresets.count) presets"
        } else {
            summaryLabel.stringValue = "\(results.count) of \(catalog.allPresets.count) presets — \(session.selectedFeatures.count) selected feature(s)"
        }
    }

    @objc private func searchChanged(_ sender: Any?) {
        reload()
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSSearchField, field === searchField { reload() }
    }

    @objc private func applyPreset(_ sender: Any?) {
        let row = table.selectedRow
        guard row >= 0 && row < results.count else { return }
        let preset = results[row]
        let features = session.selectedFeatures
        guard !features.isEmpty else {
            summaryLabel.stringValue = "Select one or more features on the map first."
            return
        }
        for feature in features {
            let merged = TagPresetCatalog.apply(preset, to: feature.attributes)
            session.setAttributes(merged, for: feature)
        }
        let name = preset.displayName
        summaryLabel.stringValue = "Applied '\(name)' to \(features.count) feature(s)"
    }

    @objc private func closeWindow(_ sender: Any?) {
        window?.orderOut(nil)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("cell-" + (tableColumn?.identifier.rawValue ?? ""))
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let field = NSTextField(labelWithString: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingTail
            field.font = NSFont.systemFont(ofSize: 11)
            cell.addSubview(field)
            cell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -3),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        let preset = results[row]
        switch tableColumn?.identifier.rawValue {
        case "name":
            cell.textField?.stringValue = preset.displayName
            cell.textField?.textColor = ThemeUI.text
            cell.textField?.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        case "path":
            cell.textField?.stringValue = catalog.groupPath(for: preset)
            cell.textField?.textColor = ThemeUI.mutedText
        default:
            cell.textField?.stringValue = preset.tags.keys.sorted().map { "\($0)=\(preset.tags[$0] ?? "")" }.joined(separator: ", ")
            cell.textField?.textColor = ThemeUI.mutedText
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        if row >= 0 && row < results.count {
            let preset = results[row]
            let tags = preset.tags.keys.sorted().map { "\($0)=\(preset.tags[$0] ?? "")" }.joined(separator: ", ")
            summaryLabel.stringValue = "\(preset.displayName): \(tags.isEmpty ? "no fixed tags" : tags)"
        }
    }
}

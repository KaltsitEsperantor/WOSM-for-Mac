import AppKit
import WOSMCore

/// Settings sheet: General (language, theme), Imagery (sources, tokens) and Data (projections).
final class SettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    var onApply: ((AppSettings) -> Void)?
    var onCancel: (() -> Void)?

    private var settings: AppSettings
    private let tabView = NSTabView()
    private let languagePopup = NSPopUpButton()
    private let themePopup = NSPopUpButton()

    private let sourcesTable = NSTableView()
    private let sourceNameField = NSTextField()
    private let sourceUrlField = NSTextField()
    private let sourceMapZoomField = NSTextField()
    private let sourceImageZoomField = NSTextField()
    private let sourceAttributionField = NSTextField()
    private let sourceAttributionUrlField = NSTextField()
    private let sourceTokenField = NSTextField()
    private let setActiveButton = NSButton()
    private let addSourceButton = NSButton()
    private let removeSourceButton = NSButton()
    private var isSyncing = false
    private var editingSource: TileSourcePreset?

    private let projectionPopup = NSPopUpButton()
    private let customWktField = NSTextField()

    init(settings: AppSettings) {
        self.settings = settings
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = L10n.t("Common.Settings")
        super.init(window: window)
        buildUI()
        populate()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.tabViewType = .topTabsBezelBorder
        root.addSubview(tabView)

        let general = NSTabViewItem(identifier: "general")
        general.label = L10n.t("Settings.General") == "Settings.General" ? "General" : L10n.t("Settings.General")
        general.view = buildGeneralTab()
        let imagery = NSTabViewItem(identifier: "imagery")
        imagery.label = L10n.t("Main.Menu.Imagery") == "Main.Menu.Imagery" ? "Imagery" : L10n.t("Main.Menu.Imagery")
        imagery.view = buildImageryTab()
        let data = NSTabViewItem(identifier: "data")
        data.label = L10n.t("Settings.Data") == "Settings.Data" ? "Data" : L10n.t("Settings.Data")
        data.view = buildDataTab()
        tabView.addTabViewItem(general)
        tabView.addTabViewItem(imagery)
        tabView.addTabViewItem(data)

        let cancelButton = NSButton.pushButton(L10n.t("Common.Cancel"), target: self, action: #selector(cancel(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        let okButton = NSButton.pushButton(L10n.t("Common.Save"), target: self, action: #selector(apply(_:)))
        okButton.keyEquivalent = "\r"
        root.addSubview(cancelButton)
        root.addSubview(okButton)

        NSLayoutConstraint.activate([
            tabView.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            tabView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            tabView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            tabView.bottomAnchor.constraint(equalTo: okButton.topAnchor, constant: -10),
            okButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            okButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            cancelButton.centerYAnchor.constraint(equalTo: okButton.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: okButton.leadingAnchor, constant: -8),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
        ])
    }

    private func makeTabView() -> ThemedView {
        let view = ThemedView()
        view.background = ThemeUI.window
        return view
    }

    private func buildGeneralTab() -> NSView {
        let view = makeTabView()
        let languageLabel = NSTextField.label(L10n.t("Settings.Language") == "Settings.Language" ? "Language" : L10n.t("Settings.Language"))
        let themeLabel = NSTextField.label(L10n.t("Settings.Theme") == "Settings.Theme" ? "Theme" : L10n.t("Settings.Theme"))
        languagePopup.translatesAutoresizingMaskIntoConstraints = false
        themePopup.translatesAutoresizingMaskIntoConstraints = false
        let note = NSTextField(wrappingLabelWithString: "Language and theme changes apply immediately.\nKeyboard shortcuts use ⌘ where the original Windows app used Ctrl. Plain tool keys work on the map when no text field is focused.")
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = ThemeUI.mutedText
        note.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(languageLabel)
        view.addSubview(languagePopup)
        view.addSubview(themeLabel)
        view.addSubview(themePopup)
        view.addSubview(note)
        NSLayoutConstraint.activate([
            languageLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            languageLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            languageLabel.widthAnchor.constraint(equalToConstant: 120),
            languagePopup.centerYAnchor.constraint(equalTo: languageLabel.centerYAnchor),
            languagePopup.leadingAnchor.constraint(equalTo: languageLabel.trailingAnchor, constant: 12),
            languagePopup.widthAnchor.constraint(equalToConstant: 240),
            themeLabel.topAnchor.constraint(equalTo: languageLabel.bottomAnchor, constant: 20),
            themeLabel.leadingAnchor.constraint(equalTo: languageLabel.leadingAnchor),
            themePopup.centerYAnchor.constraint(equalTo: themeLabel.centerYAnchor),
            themePopup.leadingAnchor.constraint(equalTo: languagePopup.leadingAnchor),
            themePopup.widthAnchor.constraint(equalToConstant: 240),
            note.topAnchor.constraint(equalTo: themeLabel.bottomAnchor, constant: 28),
            note.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            note.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])
        return view
    }

    private func buildImageryTab() -> NSView {
        let view = makeTabView()
        sourcesTable.translatesAutoresizingMaskIntoConstraints = false
        sourcesTable.dataSource = self
        sourcesTable.delegate = self
        sourcesTable.headerView = nil
        sourcesTable.rowHeight = 20
        sourcesTable.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("source")))
        sourcesTable.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = sourcesTable
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        view.addSubview(scroll)

        func label(_ text: String) -> NSTextField {
            NSTextField.label(text, size: 11, color: ThemeUI.mutedText)
        }
        func field(_ field: NSTextField) -> NSTextField {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.font = NSFont.systemFont(ofSize: 11)
            field.controlSize = .small
            field.delegate = self
            return field
        }
        let nameLabel = label("Name")
        let urlLabel = label("URL template")
        let mapZoomLabel = label("Map max zoom")
        let imageZoomLabel = label("Image max zoom")
        let attributionLabel = label("Attribution")
        let attributionUrlLabel = label("Attribution URL")
        let tokenLabel = label("Access token (session only)")
        let hint = NSTextField(wrappingLabelWithString: "Supported templates: xyz:https://…/{z}/{x}/{y}.png, tms:…, {-y}, {s}, {switch:a,b,c}, {zoom}/{y}/{x}, {TileMatrix}/{TileRow}/{TileCol}, {access_token}.")
        hint.font = NSFont.systemFont(ofSize: 10)
        hint.textColor = ThemeUI.mutedText
        hint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hint)
        for (l, f) in [(nameLabel, sourceNameField), (urlLabel, sourceUrlField), (mapZoomLabel, sourceMapZoomField), (imageZoomLabel, sourceImageZoomField), (attributionLabel, sourceAttributionField), (attributionUrlLabel, sourceAttributionUrlField), (tokenLabel, sourceTokenField)] {
            view.addSubview(l)
            view.addSubview(field(f))
            NSLayoutConstraint.activate([
                l.widthAnchor.constraint(equalToConstant: 140),
                l.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: 0),
            ])
        }
        setActiveButton.title = "Set active"; setActiveButton.bezelStyle = .rounded; setActiveButton.controlSize = .small
        setActiveButton.target = self; setActiveButton.action = #selector(setActiveSource(_:))
        addSourceButton.title = L10n.t("Common.Add"); addSourceButton.bezelStyle = .rounded; addSourceButton.controlSize = .small
        addSourceButton.target = self; addSourceButton.action = #selector(addSource(_:))
        removeSourceButton.title = L10n.t("Common.Remove"); removeSourceButton.bezelStyle = .rounded; removeSourceButton.controlSize = .small
        removeSourceButton.target = self; removeSourceButton.action = #selector(removeSource(_:))
        for b in [setActiveButton, addSourceButton, removeSourceButton] {
            b.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(b)
        }
        var previous: NSView = sourcesTable
        let pairs: [(NSTextField, NSTextField)] = [(nameLabel, sourceNameField), (urlLabel, sourceUrlField), (mapZoomLabel, sourceMapZoomField), (imageZoomLabel, sourceImageZoomField), (attributionLabel, sourceAttributionField), (attributionUrlLabel, sourceAttributionUrlField), (tokenLabel, sourceTokenField)]
        for (index, (l, f)) in pairs.enumerated() {
            NSLayoutConstraint.activate([
                l.leadingAnchor.constraint(equalTo: sourcesTable.trailingAnchor, constant: 14),
                l.topAnchor.constraint(equalTo: view.topAnchor, constant: 30 + CGFloat(index) * 30),
                f.centerYAnchor.constraint(equalTo: l.centerYAnchor),
                f.leadingAnchor.constraint(equalTo: l.trailingAnchor, constant: 8),
                f.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            ])
            previous = l
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            scroll.widthAnchor.constraint(equalToConstant: 220),
            scroll.bottomAnchor.constraint(equalTo: sourcesTable.bottomAnchor, constant: 0),
            sourcesTable.heightAnchor.constraint(equalToConstant: 390),
            addSourceButton.topAnchor.constraint(equalTo: sourcesTable.bottomAnchor, constant: 10),
            addSourceButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            removeSourceButton.centerYAnchor.constraint(equalTo: addSourceButton.centerYAnchor),
            removeSourceButton.leadingAnchor.constraint(equalTo: addSourceButton.trailingAnchor, constant: 6),
            setActiveButton.centerYAnchor.constraint(equalTo: addSourceButton.centerYAnchor),
            setActiveButton.leadingAnchor.constraint(equalTo: removeSourceButton.trailingAnchor, constant: 6),
            hint.topAnchor.constraint(equalTo: sourceTokenField.bottomAnchor, constant: 16),
            hint.leadingAnchor.constraint(equalTo: sourcesTable.trailingAnchor, constant: 14),
            hint.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            setActiveButton.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -8),
        ])
        _ = previous
        return view
    }

    private func buildDataTab() -> NSView {
        let view = makeTabView()
        let projectionLabel = NSTextField.label("Default import projection")
        projectionPopup.translatesAutoresizingMaskIntoConstraints = false
        let wktLabel = NSTextField.label("Custom projection WKT")
        customWktField.translatesAutoresizingMaskIntoConstraints = false
        customWktField.font = NSFont.systemFont(ofSize: 11)
        customWktField.placeholderString = "PROJCS[\"…\",GEOGCS[…],PROJECTION[\"Transverse_Mercator\"],…]"
        let note = NSTextField(wrappingLabelWithString: "Used when importing projected GeoJSON, GML or other vector data. OSM, GPX and KML are always longitude/latitude. Supported built-in projections: WGS 84, Web Mercator, CGCS2000 (geographic and Mercator), JGD2011/JGD2000, ETRS89 (geographic and UTM 32N/33N), and custom WKT (Transverse Mercator, Mercator, Lambert Conformal Conic).")
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = ThemeUI.mutedText
        note.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(projectionLabel)
        view.addSubview(projectionPopup)
        view.addSubview(wktLabel)
        view.addSubview(customWktField)
        view.addSubview(note)
        NSLayoutConstraint.activate([
            projectionLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
            projectionLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            projectionLabel.widthAnchor.constraint(equalToConstant: 170),
            projectionPopup.centerYAnchor.constraint(equalTo: projectionLabel.centerYAnchor),
            projectionPopup.leadingAnchor.constraint(equalTo: projectionLabel.trailingAnchor, constant: 12),
            projectionPopup.widthAnchor.constraint(equalToConstant: 320),
            wktLabel.topAnchor.constraint(equalTo: projectionLabel.bottomAnchor, constant: 22),
            wktLabel.leadingAnchor.constraint(equalTo: projectionLabel.leadingAnchor),
            wktLabel.widthAnchor.constraint(equalToConstant: 170),
            customWktField.centerYAnchor.constraint(equalTo: wktLabel.centerYAnchor),
            customWktField.leadingAnchor.constraint(equalTo: projectionPopup.leadingAnchor),
            customWktField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            note.topAnchor.constraint(equalTo: wktLabel.bottomAnchor, constant: 24),
            note.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            note.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])
        return view
    }

    private func populate() {
        LocalizationService.shared.languages.forEach { language in
            languagePopup.addItem(withTitle: language.displayName)
            languagePopup.lastItem?.representedObject = language.id
        }
        let normalizedLanguage = LocalizationService.normalizeLanguageId(settings.languageId)
        if let index = LocalizationService.shared.languages.firstIndex(where: { $0.id == normalizedLanguage }) {
            languagePopup.selectItem(at: index)
        }

        let themes = ThemeService.shared.themes
        let builtInOrder = ["system", "light", "dark"]
        let ordered = themes.filter { builtInOrder.contains($0.id) }.sorted { (builtInOrder.firstIndex(of: $0.id) ?? 0) < (builtInOrder.firstIndex(of: $1.id) ?? 0) }
            + themes.filter { !builtInOrder.contains($0.id) }
        for theme in ordered {
            let title: String
            switch theme.id {
            case "system": title = L10n.t("Settings.ThemeSystem") == "Settings.ThemeSystem" ? "System" : L10n.t("Settings.ThemeSystem")
            case "light": title = L10n.t("Settings.ThemeLight") == "Settings.ThemeLight" ? "Light" : L10n.t("Settings.ThemeLight")
            case "dark": title = L10n.t("Settings.ThemeDark") == "Settings.ThemeDark" ? "Dark" : L10n.t("Settings.ThemeDark")
            default: title = theme.name
            }
            themePopup.addItem(withTitle: title)
            themePopup.lastItem?.representedObject = theme.id
        }
        if let index = themePopup.itemArray.firstIndex(where: { ($0.representedObject as? String)?.caseInsensitiveCompare(settings.themeId) == .orderedSame }) {
            themePopup.selectItem(at: index)
        }

        sourcesTable.reloadData()
        if !settings.tileSources.isEmpty {
            let activeIndex = settings.tileSources.firstIndex(where: { $0.name == settings.activeSourceName }) ?? 0
            sourcesTable.selectRowIndexes(IndexSet(integer: activeIndex), byExtendingSelection: false)
            loadSelectedSourceFields()
        }

        for definition in ProjectionService.getDefinitions() {
            projectionPopup.addItem(withTitle: definition.name)
            projectionPopup.lastItem?.representedObject = definition.id
        }
        let projectionId = ProjectionService.normalizeProjectionId(settings.defaultImportProjectionId)
        if let index = projectionPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == projectionId }) {
            projectionPopup.selectItem(at: index)
        }
        customWktField.stringValue = settings.customImportProjectionWkt
    }

    // MARK: Sources table

    func numberOfRows(in tableView: NSTableView) -> Int {
        settings.tileSources.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("sourceCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let field = NSTextField(labelWithString: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.font = NSFont.systemFont(ofSize: 11)
            field.lineBreakMode = .byTruncatingTail
            cell.addSubview(field)
            cell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -3),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        let source = settings.tileSources[row]
        let marker = source.name == settings.activeSourceName ? "● " : "   "
        cell.textField?.stringValue = marker + source.name
        cell.textField?.textColor = ThemeUI.text
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncing else { return }
        // Persist edits of the previously shown source before switching the form.
        commitSelectedSourceFields()
        loadSelectedSourceFields()
    }

    private var selectedSource: TileSourcePreset? {
        let row = sourcesTable.selectedRow
        guard row >= 0 && row < settings.tileSources.count else { return nil }
        return settings.tileSources[row]
    }

    private func loadSelectedSourceFields() {
        isSyncing = true
        defer { isSyncing = false }
        guard let source = selectedSource else {
            editingSource = nil
            for f in [sourceNameField, sourceUrlField, sourceMapZoomField, sourceImageZoomField, sourceAttributionField, sourceAttributionUrlField, sourceTokenField] { f.stringValue = ""; f.isEnabled = false }
            return
        }
        editingSource = source
        for f in [sourceNameField, sourceUrlField, sourceMapZoomField, sourceImageZoomField, sourceAttributionField, sourceAttributionUrlField, sourceTokenField] { f.isEnabled = true }
        sourceNameField.stringValue = source.name
        sourceUrlField.stringValue = source.source
        sourceMapZoomField.stringValue = String(source.mapMaxZoom)
        sourceImageZoomField.stringValue = String(source.imageMaxZoom)
        sourceAttributionField.stringValue = source.attributionText
        sourceAttributionUrlField.stringValue = source.attributionUrl
        sourceTokenField.stringValue = source.accessToken
        setActiveButton.isEnabled = source.name != settings.activeSourceName
    }

    /// Copies the form fields back into the source preset currently shown in the form.
    private func commitSelectedSourceFields() {
        guard let source = editingSource else { return }
        let newName = sourceNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldName = source.name
        if !newName.isEmpty { source.name = newName }
        source.source = sourceUrlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Int(sourceMapZoomField.stringValue) { source.mapMaxZoom = min(max(value, 0), GeoConverter.maxZoom) }
        if let value = Int(sourceImageZoomField.stringValue) { source.imageMaxZoom = min(max(value, 0), GeoConverter.maxZoom) }
        source.attributionText = sourceAttributionField.stringValue
        source.attributionUrl = sourceAttributionUrlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        source.accessToken = sourceTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if settings.activeSourceName == oldName && oldName != source.name { settings.activeSourceName = source.name }
        // Update layers pointing at this source so they pick up the new URL/name.
        for layer in settings.imageLayers where layer.kind != .data && layer.sourceName == oldName {
            layer.sourceName = source.name
            layer.source = source.source
            if layer.name == oldName { layer.name = source.name }
        }
    }

    @objc private func addSource(_ sender: Any?) {
        commitSelectedSourceFields()
        let preset = TileSourcePreset(name: "New source", source: "xyz:https://tile.openstreetmap.org/{z}/{x}/{y}.png", mapMaxZoom: 22, imageMaxZoom: 19, isKnownSource: false, attributionText: "", attributionUrl: "https://www.openstreetmap.org/copyright", isVisible: true)
        settings.tileSources.append(preset)
        sourcesTable.reloadData()
        let row = settings.tileSources.count - 1
        sourcesTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        loadSelectedSourceFields()
    }

    @objc private func removeSource(_ sender: Any?) {
        let row = sourcesTable.selectedRow
        guard row >= 0 && row < settings.tileSources.count else { return }
        if settings.tileSources.count <= 1 {
            NSSound.beep()
            return
        }
        let removed = settings.tileSources.remove(at: row)
        if settings.activeSourceName == removed.name {
            settings.activeSourceName = settings.tileSources.first?.name ?? ""
        }
        sourcesTable.reloadData()
        let next = min(row, settings.tileSources.count - 1)
        sourcesTable.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        loadSelectedSourceFields()
    }

    @objc private func setActiveSource(_ sender: Any?) {
        commitSelectedSourceFields()
        guard let source = selectedSource else { return }
        settings.activeSourceName = source.name
        sourcesTable.reloadData()
        sourcesTable.selectRowIndexes(IndexSet(integer: settings.tileSources.firstIndex(where: { $0 === source }) ?? 0), byExtendingSelection: false)
        loadSelectedSourceFields()
    }

    // MARK: Apply / cancel

    @objc private func apply(_ sender: Any?) {
        commitSelectedSourceFields()
        if let languageId = languagePopup.selectedItem?.representedObject as? String {
            settings.languageId = languageId
        }
        if let themeId = themePopup.selectedItem?.representedObject as? String {
            settings.themeId = themeId
        }
        if let projectionId = projectionPopup.selectedItem?.representedObject as? String {
            settings.defaultImportProjectionId = projectionId
        }
        settings.customImportProjectionWkt = customWktField.stringValue
        AppSettingsService.ensureDefaults(settings)
        window?.orderOut(nil)
        onApply?(settings)
    }

    @objc private func cancel(_ sender: Any?) {
        window?.orderOut(nil)
        onCancel?()
    }
}

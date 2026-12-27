import AppKit
import WOSMCore

/// Right-side dock: Layers (imagery/data visibility, opacity, add/remove), Features (list +
/// search synced with canvas selection) and Tags (edit the single selected feature).
final class RightPanelView: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let root: ThemedView = ThemedView()
    private let session: EditorSession
    private let settings: AppSettings

    var onLayersChanged: (() -> Void)?
    var onSessionSelectionChanged: (() -> Void)?
    var onStatus: ((String) -> Void)?

    private let layersTable = NSTableView()
    private let featuresTable = NSTableView()
    private let tagsTable = NSTableView()
    private let searchField = NSSearchField()
    private let opacitySlider = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let addImageryButton = NSButton()
    private let removeLayerButton = NSButton()
    private let rotateButton = NSButton()
    private let layersSummary = NSTextField.label("")
    private let featuresSummary = NSTextField.label("")
    private let tagsSummary = NSTextField.label("")
    private let keyField = NSTextField()
    private let valueField = NSTextField()
    private let applyTagButton = NSButton()
    private let deleteTagButton = NSButton()

    private var layerRows: [MapImageLayer] = []
    private var featureRows: [MapFeature] = []
    private var tagRows: [(key: String, value: String)] = []
    private var isSyncingSelection = false
    private var isReloadingLayers = false

    init(session: EditorSession, settings: AppSettings) {
        self.session = session
        self.settings = settings
        super.init()
        buildLayout()
        reloadLayers()
        reloadFeatures()
        reloadTags()
    }

    // MARK: Layout

    private func buildLayout() {
        root.background = ThemeUI.surface
        root.translatesAutoresizingMaskIntoConstraints = false

        let layersHeader = NSTextField.label(L10n.t("Main.Layers.Title") == "Main.Layers.Title" ? "Layers" : L10n.t("Main.Layers.Title"), size: 12, color: ThemeUI.text, weight: .semibold)
        layersSummary.font = NSFont.systemFont(ofSize: 10)
        layersSummary.textColor = ThemeUI.mutedText
        configureTable(layersTable)
        layersTable.allowsEmptySelection = false
        let checkColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("visible"))
        checkColumn.width = 26
        checkColumn.minWidth = 26
        checkColumn.maxWidth = 26
        let nameColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameColumn.width = 250
        layersTable.addTableColumn(checkColumn)
        layersTable.addTableColumn(nameColumn)
        layersTable.headerView = nil
        layersTable.rowHeight = 22
        let layersScroll = makeScrollView(for: layersTable)

        addImageryButton.title = L10n.t("Main.Layers.AddImagery") == "Main.Layers.AddImagery" ? "Add imagery" : L10n.t("Main.Layers.AddImagery")
        addImageryButton.bezelStyle = .rounded
        addImageryButton.controlSize = .small
        addImageryButton.font = NSFont.systemFont(ofSize: 11)
        addImageryButton.target = self
        addImageryButton.action = #selector(showAddImageryMenu(_:))
        removeLayerButton.title = L10n.t("Common.Remove")
        removeLayerButton.bezelStyle = .rounded
        removeLayerButton.controlSize = .small
        removeLayerButton.font = NSFont.systemFont(ofSize: 11)
        removeLayerButton.target = self
        removeLayerButton.action = #selector(removeLayer(_:))
        rotateButton.title = L10n.t("Main.Menu.ImageryOrder") == "Main.Menu.ImageryOrder" ? "Rotate" : L10n.t("Main.Menu.ImageryOrder")
        rotateButton.bezelStyle = .rounded
        rotateButton.controlSize = .small
        rotateButton.font = NSFont.systemFont(ofSize: 11)
        rotateButton.target = self
        rotateButton.action = #selector(rotateOrder(_:))

        let layerButtons = NSStackView(views: [addImageryButton, removeLayerButton, rotateButton])
        layerButtons.orientation = .horizontal
        layerButtons.spacing = 4
        layerButtons.translatesAutoresizingMaskIntoConstraints = false

        let opacityLabel = NSTextField.label("Opacity", size: 10, color: ThemeUI.mutedText)
        opacitySlider.translatesAutoresizingMaskIntoConstraints = false
        opacitySlider.controlSize = .small
        opacitySlider.isContinuous = true
        opacitySlider.target = self
        opacitySlider.action = #selector(opacityChanged(_:))
        let opacityRow = NSStackView(views: [opacityLabel, opacitySlider])
        opacityRow.orientation = .horizontal
        opacityRow.spacing = 6
        opacityRow.translatesAutoresizingMaskIntoConstraints = false

        let featuresHeader = NSTextField.label(L10n.t("Main.Features.Title") == "Main.Features.Title" ? "Features" : L10n.t("Main.Features.Title"), size: 12, color: ThemeUI.text, weight: .semibold)
        featuresSummary.font = NSFont.systemFont(ofSize: 10)
        featuresSummary.textColor = ThemeUI.mutedText
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = L10n.t("Main.Menu.FindFeatures") == "Main.Menu.FindFeatures" ? "Search features" : L10n.t("Main.Menu.FindFeatures")
        searchField.controlSize = .small
        searchField.font = NSFont.systemFont(ofSize: 11)
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        configureTable(featuresTable)
        featuresTable.allowsMultipleSelection = true
        let featureColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("feature"))
        featureColumn.width = 280
        featuresTable.addTableColumn(featureColumn)
        featuresTable.headerView = nil
        featuresTable.rowHeight = 20
        let featuresScroll = makeScrollView(for: featuresTable)

        let tagsHeader = NSTextField.label("Tags", size: 12, color: ThemeUI.text, weight: .semibold)
        tagsSummary.font = NSFont.systemFont(ofSize: 10)
        tagsSummary.textColor = ThemeUI.mutedText
        configureTable(tagsTable)
        let keyColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("key"))
        keyColumn.title = "Key"
        keyColumn.width = 105
        let valueColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("value"))
        valueColumn.title = "Value"
        valueColumn.width = 180
        tagsTable.addTableColumn(keyColumn)
        tagsTable.addTableColumn(valueColumn)
        tagsTable.rowHeight = 20
        let tagsScroll = makeScrollView(for: tagsTable)

        keyField.translatesAutoresizingMaskIntoConstraints = false
        keyField.controlSize = .small
        keyField.font = NSFont.systemFont(ofSize: 11)
        keyField.placeholderString = "Key"
        valueField.translatesAutoresizingMaskIntoConstraints = false
        valueField.controlSize = .small
        valueField.font = NSFont.systemFont(ofSize: 11)
        valueField.placeholderString = "Value"
        applyTagButton.title = L10n.t("Common.Add")
        applyTagButton.bezelStyle = .rounded
        applyTagButton.controlSize = .small
        applyTagButton.font = NSFont.systemFont(ofSize: 11)
        applyTagButton.target = self
        applyTagButton.action = #selector(applyTag(_:))
        deleteTagButton.title = L10n.t("Common.Delete")
        deleteTagButton.bezelStyle = .rounded
        deleteTagButton.controlSize = .small
        deleteTagButton.font = NSFont.systemFont(ofSize: 11)
        deleteTagButton.target = self
        deleteTagButton.action = #selector(deleteTag(_:))

        let tagFields = NSStackView(views: [keyField, valueField, applyTagButton])
        tagFields.orientation = .horizontal
        tagFields.spacing = 4
        tagFields.translatesAutoresizingMaskIntoConstraints = false
        let tagButtons = NSStackView(views: [deleteTagButton, tagsSummary])
        tagButtons.orientation = .horizontal
        tagButtons.spacing = 6
        tagButtons.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [layersHeader, layersSummary, layersScroll, layerButtons, opacityRow, separator(),
                                        featuresHeader, featuresSummary, searchField, featuresScroll, separator(),
                                        tagsHeader, tagsScroll, tagFields, tagButtons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
            layersScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            layersScroll.heightAnchor.constraint(equalToConstant: 112),
            layerButtons.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            opacityRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            featuresSummary.widthAnchor.constraint(equalTo: stack.widthAnchor),
            searchField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            featuresScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            tagsScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            tagFields.widthAnchor.constraint(equalTo: stack.widthAnchor),
            keyField.widthAnchor.constraint(equalToConstant: 96),
            featuresScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            tagsScroll.heightAnchor.constraint(equalToConstant: 140),
        ])
        let ratio = featuresScroll.heightAnchor.constraint(equalTo: layersScroll.heightAnchor, multiplier: 1.3)
        ratio.priority = NSLayoutConstraint.Priority(500)
        ratio.isActive = true
    }

    private func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(greaterThanOrEqualToConstant: 10).isActive = true
        return box
    }

    private func configureTable(_ table: NSTableView) {
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = ThemeUI.surface
        table.gridStyleMask = []
        table.intercellSpacing = NSSize(width: 4, height: 2)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.translatesAutoresizingMaskIntoConstraints = false
    }

    private func makeScrollView(for table: NSTableView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = ThemeUI.surface
        return scroll
    }

    // MARK: Reload

    func reloadLayers() {
        isReloadingLayers = true
        defer { isReloadingLayers = false }
        layerRows = settings.imageLayers
        layersTable.reloadData()
        let primary = settings.getActiveLayer()
        if let primary = primary, let row = layerRows.firstIndex(where: { $0 === primary }) {
            layersTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            opacitySlider.doubleValue = primary.opacity
        } else if layerRows.isEmpty {
            layersTable.deselectAll(nil)
            opacitySlider.doubleValue = 1
        } else {
            opacitySlider.doubleValue = 1
        }
        let rasterCount = layerRows.filter { $0.kind == .raster }.count
        layersSummary.stringValue = "\(rasterCount) imagery · \(layerRows.count - rasterCount) data"
    }

    func reloadFeatures() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let all = session.activeLayer.features
        if query.isEmpty {
            featureRows = all
        } else {
            featureRows = all.filter { feature in
                if let label = MapFeatureLabeler.label(for: feature), label.lowercased().contains(query) { return true }
                for (k, v) in feature.attributes where k.lowercased().contains(query) || v.lowercased().contains(query) { return true }
                return false
            }
        }
        isSyncingSelection = true
        featuresTable.reloadData()
        var indexes = IndexSet()
        for (row, feature) in featureRows.enumerated() where feature.isSelected { indexes.insert(row) }
        featuresTable.selectRowIndexes(indexes, byExtendingSelection: false)
        isSyncingSelection = false
        let selectedCount = session.selectedFeatures.count
        let total = all.count
        featuresSummary.stringValue = selectedCount > 0
            ? "\(total) features · \(selectedCount) selected"
            : "\(total) features · \(featureRows.count) shown"
    }

    func reloadTags() {
        let selected = session.selectedFeatures
        applyTagButton.isEnabled = selected.count == 1
        deleteTagButton.isEnabled = selected.count == 1 && tagsTable.selectedRow >= 0
        keyField.isEnabled = selected.count == 1
        valueField.isEnabled = selected.count == 1
        guard selected.count == 1 else {
            tagRows = []
            tagsTable.reloadData()
            tagsSummary.stringValue = selected.isEmpty ? "No selection" : "\(selected.count) features selected"
            return
        }
        let feature = selected[0]
        tagRows = feature.attributes.keys.sorted().map { ($0, feature.attributes[$0] ?? "") }
        tagsTable.reloadData()
        tagsSummary.stringValue = "\(tagRows.count) tags"
        if tagsTable.selectedRow >= 0 && tagsTable.selectedRow < tagRows.count {
            deleteTagButton.isEnabled = true
        }
    }

    /// Full refresh after an external (canvas/menu) selection or document change.
    func refreshAll() {
        reloadLayers()
        reloadFeatures()
        reloadTags()
    }

    // MARK: Actions

    @objc private func showAddImageryMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (index, source) in settings.tileSources.enumerated() where source.isVisible {
            let item = NSMenuItem(title: source.name, action: #selector(addImageryFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            menu.addItem(item)
        }
        if menu.items.isEmpty {
            onStatus?("No imagery sources configured")
            return
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc private func addImageryFromMenu(_ sender: NSMenuItem) {
        let sources = settings.tileSources
        guard sources.indices.contains(sender.tag) else { return }
        let layer = MapImageLayer.fromSource(sources[sender.tag])
        layer.isPrimary = false
        settings.imageLayers.append(layer)
        onLayersChanged?()
        reloadLayers()
    }

    @objc private func removeLayer(_ sender: Any?) {
        let row = layersTable.selectedRow
        guard row >= 0 && row < layerRows.count else { return }
        let layer = layerRows[row]
        if layer.kind == .data {
            onStatus?("The data layer cannot be removed; use File > New to start a new map.")
            return
        }
        if layer.isReferenceImage {
            try? FileManager.default.removeItem(atPath: layer.referencePreviewPath)
        }
        settings.imageLayers.removeAll { $0 === layer }
        AppSettingsService.ensureDefaults(settings)
        onLayersChanged?()
        reloadLayers()
    }

    @objc private func rotateOrder(_ sender: Any?) {
        if AppSettingsService.rotateRasterLayerOrder(settings) {
            onLayersChanged?()
            reloadLayers()
        }
    }

    @objc private func opacityChanged(_ sender: NSSlider) {
        let row = layersTable.selectedRow
        guard row >= 0 && row < layerRows.count else { return }
        let layer = layerRows[row]
        layer.opacity = sender.doubleValue
        // Apply to the active document layer too when this is the data layer.
        if layer.kind == .data {
            for dataLayer in session.document.dataLayers { dataLayer.opacity = sender.doubleValue }
        }
        onLayersChanged?()
    }

    @objc private func searchChanged(_ sender: Any?) {
        reloadFeatures()
    }

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSSearchField, field === searchField {
            reloadFeatures()
        }
    }

    // MARK: Table data source / delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === layersTable { return layerRows.count }
        if tableView === featuresTable { return featureRows.count }
        return tagRows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === layersTable {
            if tableColumn?.identifier.rawValue == "visible" {
                let identifier = NSUserInterfaceItemIdentifier("check")
                let button: NSButton
                if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSButton {
                    button = reused
                } else {
                    button = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleLayerVisibility(_:)))
                    button.identifier = identifier
                    button.translatesAutoresizingMaskIntoConstraints = false
                }
                button.state = layerRows[row].isVisible ? .on : .off
                button.tag = row
                return button
            }
            let identifier = NSUserInterfaceItemIdentifier("layerName")
            let cell: NSTableCellView
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
                cell = reused
            } else {
                cell = makeTextCell(identifier: identifier)
            }
            let layer = layerRows[row]
            let prefix = layer.kind == .data ? "▦ " : (layer.isReferenceImage ? "▣ " : "▤ ")
            cell.textField?.stringValue = prefix + (layer.name.isEmpty ? layer.sourceName : layer.name)
            cell.textField?.font = NSFont.systemFont(ofSize: 11, weight: layer.isPrimary ? .semibold : .regular)
            cell.textField?.textColor = layer.isVisible ? ThemeUI.text : ThemeUI.mutedText
            return cell
        }
        if tableView === featuresTable {
            let identifier = NSUserInterfaceItemIdentifier("featureCell")
            let cell: NSTableCellView
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
                cell = reused
            } else {
                cell = makeTextCell(identifier: identifier)
            }
            let feature = featureRows[row]
            cell.textField?.stringValue = featureSummary(feature)
            cell.textField?.font = NSFont.systemFont(ofSize: 11)
            cell.textField?.textColor = feature.isHidden ? ThemeUI.mutedText : ThemeUI.text
            return cell
        }
        // Tags
        let identifier = NSUserInterfaceItemIdentifier("tagCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = makeTextCell(identifier: identifier)
        }
        let tag = tagRows[row]
        cell.textField?.stringValue = tableColumn?.identifier.rawValue == "key" ? tag.key : tag.value
        cell.textField?.font = NSFont.systemFont(ofSize: 11, weight: tableColumn?.identifier.rawValue == "key" ? .medium : .regular)
        cell.textField?.textColor = ThemeUI.text
        return cell
    }

    private func makeTextCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.lineBreakMode = .byTruncatingTail
        field.font = NSFont.systemFont(ofSize: 11)
        field.textColor = ThemeUI.text
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func featureSummary(_ feature: MapFeature) -> String {
        let type: String
        switch feature.geometryType {
        case .point: type = "•"
        case .lineString: type = "╱"
        case .polygon: type = "▱"
        }
        let label = MapFeatureLabeler.label(for: feature)
        let index = feature.osm.map { " #\($0.id)" } ?? ""
        var text = "\(type) \(label ?? "feature")\(index)"
        if feature.isHidden { text += " (hidden)" }
        if feature.attributes.isEmpty && label == nil { text += "  [no tags]" }
        return text
    }

    @objc private func toggleLayerVisibility(_ sender: NSButton) {
        let row = sender.tag
        guard row >= 0 && row < layerRows.count else { return }
        let layer = layerRows[row]
        layer.isVisible = sender.state == .on
        if layer.kind == .data {
            for dataLayer in session.document.dataLayers { dataLayer.isVisible = layer.isVisible }
        }
        onLayersChanged?()
        reloadLayers()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let table = notification.object as? NSTableView else { return }
        if table === layersTable {
            guard !isReloadingLayers else { return }
            let row = layersTable.selectedRow
            guard row >= 0 && row < layerRows.count else { return }
            let layer = layerRows[row]
            opacitySlider.doubleValue = layer.opacity
            // Selecting a layer makes it the primary active layer.
            for candidate in settings.imageLayers { candidate.isPrimary = (candidate === layer) }
            settings.activeLayerId = layer.id
            if layer.kind != .data, let source = settings.getSourceForLayer(layer) {
                settings.activeSourceName = source.name
            }
            onLayersChanged?()
            reloadLayers()
        } else if table === featuresTable {
            guard !isSyncingSelection else { return }
            let selected = featuresTable.selectedRowIndexes.compactMap { $0 < featureRows.count ? featureRows[$0] : nil }
            isSyncingSelection = true
            session.selectOnly(selected)
            isSyncingSelection = false
            reloadTags()
            onSessionSelectionChanged?()
        } else if table === tagsTable {
            let row = tagsTable.selectedRow
            if row >= 0 && row < tagRows.count {
                keyField.stringValue = tagRows[row].key
                valueField.stringValue = tagRows[row].value
                deleteTagButton.isEnabled = true
            } else {
                deleteTagButton.isEnabled = false
            }
        }
    }

    @objc private func applyTag(_ sender: Any?) {
        guard let feature = session.selectedFeatures.first, session.selectedFeatures.count == 1 else { return }
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = valueField.stringValue
        guard !key.isEmpty else {
            onStatus?("Enter a tag key")
            return
        }
        var attributes = feature.attributes
        attributes[key] = value
        session.setAttributes(attributes, for: feature)
        keyField.stringValue = ""
        valueField.stringValue = ""
    }

    @objc private func deleteTag(_ sender: Any?) {
        guard let feature = session.selectedFeatures.first, session.selectedFeatures.count == 1 else { return }
        let row = tagsTable.selectedRow
        let key: String
        if row >= 0 && row < tagRows.count {
            key = tagRows[row].key
        } else if !keyField.stringValue.isEmpty {
            key = keyField.stringValue
        } else {
            return
        }
        var attributes = feature.attributes
        attributes.removeValue(forKey: key)
        session.setAttributes(attributes, for: feature)
        keyField.stringValue = ""
        valueField.stringValue = ""
    }
}

import AppKit
import WOSMCore

/// Modal "Layer manager" window mirroring the original `LayersWindow` (480×420): add custom XYZ/TMS
/// layer URLs, keep a saved list in `layers.json`, and load the selected layer as the map.
final class LayersWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let urlField = NSTextField()
    private let typePopup = NSPopUpButton()
    private let table = NSTableView()
    private var items: [String] = []
    /// Parsed selection set when the sheet closes with `.OK`.
    private(set) var pendingLoad: (type: String, url: String)?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
            styleMask: [.titled],
            backing: .buffered,
            defer: false)
        window.title = L10n.t("Layers.Title")
        super.init(window: window)
        window.isReleasedWhenClosed = false
        ThemeUI.applyWindowAppearance(to: window)
        buildUI()
        reloadItems()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        let urlLabel = NSTextField.label(L10n.t("Layers.Url"), size: 12, color: ThemeUI.text)
        urlLabel.translatesAutoresizingMaskIntoConstraints = false
        urlField.translatesAutoresizingMaskIntoConstraints = false
        urlField.font = NSFont.systemFont(ofSize: 12)
        urlField.delegate = self
        urlField.target = self
        urlField.action = #selector(addLayer(_:))
        urlField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        typePopup.translatesAutoresizingMaskIntoConstraints = false
        typePopup.addItems(withTitles: ["XYZ", "TMS"])
        typePopup.selectItem(at: 0)
        typePopup.widthAnchor.constraint(equalToConstant: 80).isActive = true
        let topRow = NSStackView(views: [urlLabel, urlField, typePopup])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 6
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("layer"))
        column.width = 440
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 22
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.backgroundColor = ThemeUI.surface

        func button(_ title: String, _ action: Selector, width: CGFloat) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: width).isActive = true
            return b
        }
        let addButton = button(L10n.t("Common.Add"), #selector(addLayer(_:)), width: 80)
        let removeButton = button(L10n.t("Layers.RemoveSelected"), #selector(removeLayer(_:)), width: 120)
        let loadButton = button(L10n.t("Layers.LoadSelected"), #selector(loadSelected(_:)), width: 110)
        let closeButton = button(L10n.t("Common.Close"), #selector(closeClicked(_:)), width: 80)
        closeButton.keyEquivalent = "\u{1b}"
        let bottomRow = NSStackView(views: [closeButton, NSView(), addButton, removeButton, loadButton])
        bottomRow.orientation = .horizontal
        bottomRow.alignment = .centerY
        bottomRow.spacing = 6
        bottomRow.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(topRow)
        root.addSubview(scroll)
        root.addSubview(bottomRow)
        NSLayoutConstraint.activate([
            topRow.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            topRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            topRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: bottomRow.topAnchor, constant: -6),
            bottomRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            bottomRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            bottomRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
        ])
    }

    private func reloadItems() {
        items = LayerService.loadLayers()
        table.reloadData()
    }

    private func showError(_ message: String, title: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L10n.t("Common.Close"))
        if let window = window {
            alert.beginSheetModal(for: window, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }

    @objc private func addLayer(_ sender: Any?) {
        let url = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            showError(L10n.t("Layers.UrlRequired"), title: L10n.t("Common.Settings"))
            return
        }
        let type = typePopup.titleOfSelectedItem ?? "XYZ"
        let item = "[\(type)] \(url)"
        items.append(item)
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: items.count - 1), byExtendingSelection: false)
        urlField.stringValue = ""
        if !LayerService.saveLayers(items) {
            items.removeLast()
            table.reloadData()
            showError("Could not save layers.", title: L10n.t("Common.Error"))
        }
    }

    @objc private func removeLayer(_ sender: Any?) {
        let row = table.selectedRow
        guard row >= 0, row < items.count else { return }
        let removed = items.remove(at: row)
        table.reloadData()
        if !LayerService.saveLayers(items) {
            items.insert(removed, at: min(row, items.count))
            table.reloadData()
            showError("Could not save layers.", title: L10n.t("Common.Error"))
        }
    }

    @objc private func loadSelected(_ sender: Any?) {
        let row = table.selectedRow
        guard row >= 0, row < items.count else {
            showError(L10n.t("Layers.SelectLayer"), title: L10n.t("Layers.Title"))
            return
        }
        let item = items[row]
        var type = ""
        var url = item
        if item.hasPrefix("["), let close = item.firstIndex(of: "]"), close > item.index(after: item.startIndex) {
            type = String(item[item.index(after: item.startIndex)..<close]).trimmingCharacters(in: .whitespaces)
            let remainder = item[item.index(after: close)...]
            url = remainder.trimmingCharacters(in: .whitespaces)
        }
        if type.caseInsensitiveCompare("WMS") == .orderedSame {
            showError(L10n.t("Layers.UnsupportedWms"), title: L10n.t("Layers.UnsupportedTitle"))
            return
        }
        pendingLoad = (type, url)
        finish(.OK)
    }

    @objc private func closeClicked(_ sender: Any?) {
        finish(.cancel)
    }

    private func finish(_ response: NSApplication.ModalResponse) {
        guard let window = window else { return }
        if let parent = window.sheetParent {
            parent.endSheet(window, returnCode: response)
        } else {
            window.orderOut(nil)
        }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("layerCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let field = NSTextField(labelWithString: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.font = NSFont.systemFont(ofSize: 12)
            field.lineBreakMode = .byTruncatingMiddle
            cell.addSubview(field)
            cell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        cell.textField?.stringValue = row < items.count ? items[row] : ""
        cell.textField?.textColor = ThemeUI.text
        return cell
    }
}

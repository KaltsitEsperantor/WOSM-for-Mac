import AppKit
import WOSMCore

/// Modal window to pin preset groups or single presets to the main toolbar and remove pinned buttons.
/// Mirrors the original `PresetToolbarSetupWindow` (800×580, min 680×420).
final class PresetToolbarSetupWindowController: NSWindowController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private final class PresetTreeNode: NSObject {
        let group: TagPresetGroup?
        let item: TagPreset?
        var children: [PresetTreeNode] = []
        var loaded = false

        init(group: TagPresetGroup) {
            self.group = group
            self.item = nil
        }

        init(item: TagPreset) {
            self.group = nil
            self.item = item
        }

        var isGroup: Bool { group != nil }

        var hasChildren: Bool {
            guard let group = group else { return false }
            return !group.items.isEmpty || !group.groups.isEmpty
        }

        /// Lazily builds the group's children: items first, then child groups, in catalog order.
        func loadIfNeeded() {
            guard let group = group, !loaded else { return }
            loaded = true
            var result: [PresetTreeNode] = group.items.map { PresetTreeNode(item: $0) }
            result.append(contentsOf: group.groups.map { PresetTreeNode(group: $0) })
            children = result
        }
    }

    private let presets: PresetService
    private var buttons: [PresetToolbarButton]
    private var rootNodes: [PresetTreeNode] = []
    private(set) var result: [PresetToolbarButton] = []
    private(set) var changed = false

    private let outlineView = NSOutlineView()
    private let pinnedTable = NSTableView()
    private let pinGroupButton = NSButton()
    private let pinItemButton = NSButton()
    private let removeButton = NSButton()

    init(current: [PresetToolbarButton], presets: PresetService) {
        self.presets = presets
        self.buttons = current.map { $0.clone() }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 580),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false)
        window.title = L10n.t("PresetToolbar.Title")
        window.minSize = NSSize(width: 680, height: 420)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        ThemeUI.applyWindowAppearance(to: window)
        rootNodes = presets.rootGroups.map { PresetTreeNode(group: $0) }
        buildUI()
        reloadOutline()
        refreshPinnedList()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        let descriptionLabel = NSTextField(wrappingLabelWithString: L10n.t("PresetToolbar.Description"))
        descriptionLabel.font = NSFont.systemFont(ofSize: 12)
        descriptionLabel.textColor = ThemeUI.mutedText
        descriptionLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(descriptionLabel)

        // Left column: preset tree + pin buttons.
        let leftTitle = NSTextField.label(L10n.t("PresetToolbar.Presets"), size: 12, color: ThemeUI.text, weight: .semibold)
        leftTitle.translatesAutoresizingMaskIntoConstraints = false
        let treeColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("preset"))
        treeColumn.title = L10n.t("PresetToolbar.Presets")
        treeColumn.width = 420
        outlineView.addTableColumn(treeColumn)
        outlineView.outlineTableColumn = treeColumn
        outlineView.headerView = nil
        outlineView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outlineView.rowHeight = 20
        outlineView.indentationPerLevel = 14
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        let treeScroll = NSScrollView()
        treeScroll.translatesAutoresizingMaskIntoConstraints = false
        treeScroll.documentView = outlineView
        treeScroll.hasVerticalScroller = true
        treeScroll.hasHorizontalScroller = true
        treeScroll.autohidesScrollers = true
        treeScroll.borderType = .bezelBorder
        treeScroll.backgroundColor = ThemeUI.surface

        pinGroupButton.title = L10n.t("PresetToolbar.PinGroup")
        pinGroupButton.bezelStyle = .rounded
        pinGroupButton.target = self
        pinGroupButton.action = #selector(pinGroupClicked(_:))
        pinGroupButton.isEnabled = false
        pinGroupButton.translatesAutoresizingMaskIntoConstraints = false

        pinItemButton.title = L10n.t("PresetToolbar.PinItem")
        pinItemButton.bezelStyle = .rounded
        pinItemButton.target = self
        pinItemButton.action = #selector(pinItemClicked(_:))
        pinItemButton.isEnabled = false
        pinItemButton.translatesAutoresizingMaskIntoConstraints = false

        let pinRow = NSStackView(views: [pinGroupButton, pinItemButton, NSView()])
        pinRow.orientation = .horizontal
        pinRow.spacing = 8
        pinRow.translatesAutoresizingMaskIntoConstraints = false

        let leftColumn = NSStackView(views: [leftTitle, treeScroll, pinRow])
        leftColumn.orientation = .vertical
        leftColumn.alignment = .leading
        leftColumn.spacing = 6
        leftColumn.translatesAutoresizingMaskIntoConstraints = false
        leftColumn.setHuggingPriority(.defaultLow, for: .horizontal)
        root.addSubview(leftColumn)

        // Right column: pinned list + Remove.
        let rightTitle = NSTextField.label(L10n.t("PresetToolbar.Pinned"), size: 12, color: ThemeUI.text, weight: .semibold)
        rightTitle.translatesAutoresizingMaskIntoConstraints = false
        let pinnedColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pinned"))
        pinnedColumn.title = L10n.t("PresetToolbar.Pinned")
        pinnedColumn.width = 240
        pinnedTable.addTableColumn(pinnedColumn)
        pinnedTable.headerView = nil
        pinnedTable.rowHeight = 20
        pinnedTable.dataSource = self
        pinnedTable.delegate = self
        pinnedTable.allowsMultipleSelection = false
        pinnedTable.allowsEmptySelection = true
        let pinnedScroll = NSScrollView()
        pinnedScroll.translatesAutoresizingMaskIntoConstraints = false
        pinnedScroll.documentView = pinnedTable
        pinnedScroll.hasVerticalScroller = true
        pinnedScroll.autohidesScrollers = true
        pinnedScroll.borderType = .bezelBorder
        pinnedScroll.backgroundColor = ThemeUI.surface

        removeButton.title = L10n.t("Common.Remove")
        removeButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(removeClicked(_:))
        removeButton.isEnabled = false
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        let removeRow = NSStackView(views: [NSView(), removeButton])
        removeRow.orientation = .horizontal
        removeRow.translatesAutoresizingMaskIntoConstraints = false

        let rightColumn = NSStackView(views: [rightTitle, pinnedScroll, removeRow])
        rightColumn.orientation = .vertical
        rightColumn.alignment = .leading
        rightColumn.spacing = 6
        rightColumn.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(rightColumn)

        // Bottom buttons: Save (default) / Cancel.
        let saveButton = NSButton.pushButton(L10n.t("Common.Save"), target: self, action: #selector(saveClicked(_:)))
        saveButton.keyEquivalent = "\r"
        let cancelButton = NSButton.pushButton(L10n.t("Common.Cancel"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        let buttonRow = NSStackView(views: [saveButton, cancelButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 6
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(buttonRow)

        NSLayoutConstraint.activate([
            descriptionLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            descriptionLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            descriptionLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            leftColumn.topAnchor.constraint(equalTo: descriptionLabel.bottomAnchor, constant: 12),
            leftColumn.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            leftColumn.bottomAnchor.constraint(equalTo: buttonRow.topAnchor, constant: -12),
            treeScroll.widthAnchor.constraint(equalTo: leftColumn.widthAnchor),
            pinRow.widthAnchor.constraint(equalTo: leftColumn.widthAnchor),

            rightColumn.topAnchor.constraint(equalTo: leftColumn.topAnchor),
            rightColumn.leadingAnchor.constraint(equalTo: leftColumn.trailingAnchor, constant: 12),
            rightColumn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            rightColumn.bottomAnchor.constraint(equalTo: leftColumn.bottomAnchor),
            rightColumn.widthAnchor.constraint(equalToConstant: 240),
            leftColumn.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
            pinnedScroll.widthAnchor.constraint(equalTo: rightColumn.widthAnchor),
            removeRow.widthAnchor.constraint(equalTo: rightColumn.widthAnchor),

            buttonRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            buttonRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            saveButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
        ])
    }

    private func reloadOutline() {
        outlineView.reloadData()
        for node in rootNodes where node.hasChildren {
            outlineView.expandItem(node)
        }
    }

    private func refreshPinnedList() {
        pinnedTable.reloadData()
        removeButton.isEnabled = pinnedTable.selectedRow >= 0 && pinnedTable.selectedRow < buttons.count
    }

    private func updatePinButtons() {
        let row = outlineView.selectedRow
        let node = row >= 0 ? outlineView.item(atRow: row) as? PresetTreeNode : nil
        pinGroupButton.isEnabled = node?.isGroup == true
        pinItemButton.isEnabled = node?.item != nil
    }

    private func pinnedDisplay(_ button: PresetToolbarButton) -> String {
        if let presetId = button.presetId, !presetId.isEmpty, let preset = presets.findPreset(presetId) {
            return "\(preset.displayName)  [\(L10n.t("PresetToolbar.Item"))]"
        }
        if let groupKey = button.groupKey, !groupKey.isEmpty, let group = presets.findGroup(groupKey) {
            return "\(group.displayName)  [\(L10n.t("PresetToolbar.Group"))]"
        }
        let kind = (button.presetId?.isEmpty == false) ? L10n.t("PresetToolbar.Item") : L10n.t("PresetToolbar.Group")
        return "\(button.label)  [\(kind)]"
    }

    // MARK: - NSOutlineViewDataSource / Delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? PresetTreeNode else { return rootNodes.count }
        // Children are built on first request, i.e. when the group is expanded.
        node.loadIfNeeded()
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        return (item as? PresetTreeNode)?.hasChildren == true
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? PresetTreeNode else { return rootNodes[index] }
        node.loadIfNeeded()
        return node.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? PresetTreeNode else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("PresetTreeCell")
        let cell: NSTableCellView
        if let reused = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let imageView = NSImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.imageScaling = .scaleProportionallyDown
            let textField = NSTextField(labelWithString: "")
            textField.translatesAutoresizingMaskIntoConstraints = false
            textField.font = NSFont.systemFont(ofSize: 12)
            textField.lineBreakMode = .byTruncatingTail
            cell.addSubview(imageView)
            cell.addSubview(textField)
            cell.imageView = imageView
            cell.textField = textField
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                imageView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                imageView.widthAnchor.constraint(equalToConstant: 15),
                imageView.heightAnchor.constraint(equalToConstant: 15),
                textField.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 6),
                textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        let group = node.group
        let preset = node.item
        cell.textField?.stringValue = group?.displayName ?? preset?.displayName ?? ""
        cell.textField?.textColor = ThemeUI.text
        let iconAttribute = group?.icon ?? preset?.icon
        let rawName = group?.name ?? preset?.name
        var iconImage: NSImage?
        if let kind = PresetIconCatalog.resolve(icon: iconAttribute, name: rawName) {
            iconImage = LucideIcon.image(PresetIconCatalog.assetName(forKind: kind), size: 15)
        }
        cell.imageView?.image = iconImage
        cell.imageView?.isHidden = iconImage == nil
        if #available(macOS 10.14, *) {
            cell.imageView?.contentTintColor = ThemeUI.mutedText
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        updatePinButtons()
    }

    // MARK: - NSTableViewDataSource / Delegate (pinned list)

    func numberOfRows(in tableView: NSTableView) -> Int {
        return buttons.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("PinnedCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let textField = NSTextField(labelWithString: "")
            textField.translatesAutoresizingMaskIntoConstraints = false
            textField.font = NSFont.systemFont(ofSize: 12)
            textField.lineBreakMode = .byTruncatingTail
            cell.addSubview(textField)
            cell.textField = textField
            NSLayoutConstraint.activate([
                textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        cell.textField?.stringValue = buttons.indices.contains(row) ? pinnedDisplay(buttons[row]) : ""
        cell.textField?.textColor = ThemeUI.text
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if (notification.object as? NSTableView) === pinnedTable {
            let row = pinnedTable.selectedRow
            removeButton.isEnabled = row >= 0 && row < buttons.count
        }
    }

    // MARK: - Actions

    @objc private func pinGroupClicked(_ sender: Any?) {
        let row = outlineView.selectedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? PresetTreeNode, let group = node.group else { return }
        if PresetService.flattenItems(group).isEmpty { return }
        if buttons.contains(where: { $0.groupKey == group.key }) { return }
        buttons.append(PresetToolbarButton(groupKey: group.key, label: group.name, icon: group.icon))
        refreshPinnedList()
    }

    @objc private func pinItemClicked(_ sender: Any?) {
        let row = outlineView.selectedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? PresetTreeNode, let preset = node.item else { return }
        if buttons.contains(where: { $0.presetId == preset.id }) { return }
        buttons.append(PresetToolbarButton(presetId: preset.id, label: preset.name, icon: preset.icon))
        refreshPinnedList()
    }

    @objc private func removeClicked(_ sender: Any?) {
        let row = pinnedTable.selectedRow
        guard row >= 0, row < buttons.count else { return }
        buttons.remove(at: row)
        refreshPinnedList()
    }

    @objc private func saveClicked(_ sender: Any?) {
        result = buttons
        changed = true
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

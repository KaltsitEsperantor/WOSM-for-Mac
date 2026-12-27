import AppKit
import WOSMCore

/// Values returned when the user confirms the upload dialog.
struct OsmUploadSelection {
    var comment: String
    var source: String
    var reviewRequested: Bool
    var strategy: OsmUploadStrategy
    var chunkSize: Int
    var metadataChanged: Bool
}

/// Replica of the original `OsmUploadWindow`: lists objects to create/modify/delete, edits
/// changeset metadata (comment, source, review request, upload strategy, chunk size), exposes
/// "Generate with AI" and "Edit raw ID", validates the form and returns the chosen options.
final class OsmUploadWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    var onConfirm: ((OsmUploadSelection) -> Void)?
    var onCancel: (() -> Void)?

    private let account: OsmAccount
    private var preview: OsmChangeBuildResult
    private let mapDocument: MapDocument?
    private let previewFactory: () -> OsmChangeBuildResult
    private let metadataUpdater: (MapFeature, OsmFeatureMetadata?) -> Bool
    private let aiClient: BetterIdAiClient?

    private var metadataChanged = false
    private var isSyncingLists = false
    private var isGeneratingAi = false
    private var incompleteReport = IncompleteRelationUploadReport()

    private struct ChangeRow {
        let type: OsmPrimitiveType
        let id: Int64
        let label: String
        let feature: MapFeature?
    }
    private var createRows: [ChangeRow] = []
    private var modifyRows: [ChangeRow] = []
    private var deleteRows: [ChangeRow] = []

    private let createHeader = NSTextField.label("Create", size: 11, color: ThemeUI.text, weight: .semibold)
    private let modifyHeader = NSTextField.label("Modify", size: 11, color: ThemeUI.text, weight: .semibold)
    private let deleteHeader = NSTextField.label("Delete", size: 11, color: ThemeUI.text, weight: .semibold)
    private let createTable = NSTableView()
    private let modifyTable = NSTableView()
    private let deleteTable = NSTableView()
    private let accountLabel = NSTextField(wrappingLabelWithString: "")
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let commentCombo = NSComboBox()
    private let aiButton = NSButton()
    private let reviewCheckbox = NSButton()
    private let strategyPopup = NSPopUpButton()
    private let chunkField = NSTextField()
    private let chunkLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
    private let incompleteLabel = NSTextField(wrappingLabelWithString: "")
    private let sourceCombo = NSComboBox()
    private let settingsLabel = NSTextField(wrappingLabelWithString: "")
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let editMetadataButton = NSButton()
    private let cancelButton = NSButton()
    private let uploadButton = NSButton()

    init(account: OsmAccount, preview: OsmChangeBuildResult, document: MapDocument?, previewFactory: @escaping () -> OsmChangeBuildResult, metadataUpdater: @escaping (MapFeature, OsmFeatureMetadata?) -> Bool, aiClient: BetterIdAiClient?) {
        self.account = account
        self.preview = preview
        self.mapDocument = document
        self.previewFactory = previewFactory
        self.metadataUpdater = metadataUpdater
        self.aiClient = aiClient
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 560),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = L10n.t("Osm.Upload.Title")
        window.minSize = NSSize(width: 720, height: 460)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        ThemeUI.applyWindowAppearance(to: window)
        buildUI()
        refreshPreview()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - Layout

    private func makeBox() -> ThemedView {
        let box = ThemedView()
        box.background = ThemeUI.surface
        box.drawsBorder = true
        box.cornerRadius = 2
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }

    private func configureList(_ table: NSTableView) {
        table.dataSource = self
        table.delegate = self
        table.headerView = nil
        table.rowHeight = 20
        table.backgroundColor = ThemeUI.surface
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.width = 230
        table.addTableColumn(column)
    }

    private func makeListBox(header: NSTextField, table: NSTableView) -> NSView {
        let box = makeBox()
        configureList(table)
        header.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        box.addSubview(header)
        box.addSubview(scroll)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: box.topAnchor, constant: 5),
            header.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            header.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4),
        ])
        return box
    }

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        // Left column: create / modify / delete lists (equal height).
        let leftStack = NSStackView(views: [
            makeListBox(header: createHeader, table: createTable),
            makeListBox(header: modifyHeader, table: modifyTable),
            makeListBox(header: deleteHeader, table: deleteTable),
        ])
        leftStack.orientation = .vertical
        leftStack.distribution = .fillEqually
        leftStack.spacing = 8
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        // Right column.
        accountLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        accountLabel.maximumNumberOfLines = 0
        accountLabel.lineBreakMode = .byWordWrapping
        summaryLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        summaryLabel.maximumNumberOfLines = 0

        let commentTitle = NSTextField.label(L10n.t("Osm.Upload.ChangesetComment"), size: 11, color: ThemeUI.mutedText)
        commentCombo.translatesAutoresizingMaskIntoConstraints = false
        commentCombo.isEditable = true
        commentCombo.completes = false
        commentCombo.numberOfVisibleItems = 6
        commentCombo.addItems(withObjectValues: [
            L10n.t("Osm.Upload.DefaultComment.Update"),
            L10n.t("Osm.Upload.DefaultComment.Fix"),
            L10n.t("Osm.Upload.DefaultComment.Add"),
        ])
        commentCombo.stringValue = ""
        let aiAvailable = mapDocument != nil && aiClient != nil
        aiButton.title = L10n.t("Osm.Upload.GenerateAi")
        aiButton.bezelStyle = .rounded
        aiButton.controlSize = .small
        aiButton.font = NSFont.systemFont(ofSize: 11)
        aiButton.isEnabled = aiAvailable
        aiButton.toolTip = aiAvailable ? L10n.t("Osm.Upload.AiAvailable") : L10n.t("Osm.Upload.AiUnavailableTooltip")
        aiButton.target = self
        aiButton.action = #selector(aiSummaryClicked(_:))
        aiButton.translatesAutoresizingMaskIntoConstraints = false
        let commentRow = NSStackView(views: [commentCombo, aiButton])
        commentRow.orientation = .horizontal
        commentRow.spacing = 6
        commentRow.translatesAutoresizingMaskIntoConstraints = false

        reviewCheckbox.title = L10n.t("Osm.Upload.RequestReview")
        reviewCheckbox.setButtonType(.switch)
        reviewCheckbox.font = NSFont.systemFont(ofSize: 11)

        let strategyTitle = NSTextField.label(L10n.t("Osm.Upload.Strategy"), size: 11, color: ThemeUI.mutedText)
        strategyPopup.translatesAutoresizingMaskIntoConstraints = false
        strategyPopup.controlSize = .small
        strategyPopup.font = NSFont.systemFont(ofSize: 11)
        strategyPopup.addItems(withTitles: [
            L10n.t("Osm.Upload.Strategy.Single"),
            L10n.t("Osm.Upload.Strategy.Chunked"),
            L10n.t("Osm.Upload.Strategy.Individual"),
        ])
        strategyPopup.selectItem(at: 1) // default: Chunked
        strategyPopup.target = self
        strategyPopup.action = #selector(strategyChanged(_:))
        chunkField.translatesAutoresizingMaskIntoConstraints = false
        chunkField.controlSize = .small
        chunkField.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        chunkField.stringValue = "1000"
        chunkField.alignment = .right
        let strategyRow = NSStackView(views: [strategyTitle, strategyPopup, chunkField, chunkLabel])
        strategyRow.orientation = .horizontal
        strategyRow.spacing = 6
        strategyRow.alignment = .centerY
        strategyRow.translatesAutoresizingMaskIntoConstraints = false
        chunkLabel.stringValue = ""

        incompleteLabel.font = NSFont.systemFont(ofSize: 11)
        incompleteLabel.textColor = ThemeUI.mutedText
        incompleteLabel.maximumNumberOfLines = 0
        incompleteLabel.lineBreakMode = .byWordWrapping
        incompleteLabel.isHidden = true

        let sourceTitle = NSTextField.label(L10n.t("Osm.Upload.Source"), size: 11, color: ThemeUI.mutedText)
        sourceCombo.translatesAutoresizingMaskIntoConstraints = false
        sourceCombo.isEditable = true
        sourceCombo.completes = false
        sourceCombo.numberOfVisibleItems = 6
        sourceCombo.addItems(withObjectValues: ["survey", "local knowledge", "Bing aerial imagery", "OpenStreetMap"])
        sourceCombo.stringValue = ""
        let sourceRow = NSStackView(views: [sourceTitle, sourceCombo])
        sourceRow.orientation = .horizontal
        sourceRow.spacing = 6
        sourceRow.alignment = .centerY
        sourceRow.translatesAutoresizingMaskIntoConstraints = false

        settingsLabel.font = NSFont.systemFont(ofSize: 11)
        settingsLabel.textColor = ThemeUI.mutedText
        settingsLabel.maximumNumberOfLines = 0
        settingsLabel.lineBreakMode = .byWordWrapping
        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = ThemeUI.mutedText
        statusLabel.maximumNumberOfLines = 0
        statusLabel.lineBreakMode = .byWordWrapping

        editMetadataButton.title = L10n.t("Osm.Upload.EditRawId")
        editMetadataButton.bezelStyle = .rounded
        editMetadataButton.controlSize = .small
        editMetadataButton.font = NSFont.systemFont(ofSize: 11)
        editMetadataButton.target = self
        editMetadataButton.action = #selector(editMetadataClicked(_:))
        editMetadataButton.isEnabled = false
        cancelButton.title = L10n.t("Common.Cancel")
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked(_:))
        uploadButton.title = L10n.t("Osm.Upload.UploadChanges")
        uploadButton.bezelStyle = .rounded
        uploadButton.keyEquivalent = "\r"
        uploadButton.target = self
        uploadButton.action = #selector(uploadClicked(_:))
        let buttonsRow = NSStackView(views: [editMetadataButton, NSView(), cancelButton, uploadButton])
        buttonsRow.orientation = .horizontal
        buttonsRow.spacing = 8
        buttonsRow.translatesAutoresizingMaskIntoConstraints = false

        let rightStack = NSStackView(views: [
            accountLabel, summaryLabel,
            commentTitle, commentRow, reviewCheckbox,
            strategyRow,
            incompleteLabel,
            sourceRow,
            settingsLabel, statusLabel,
            NSView(),
            buttonsRow,
        ])
        rightStack.orientation = .vertical
        rightStack.alignment = .leading
        rightStack.spacing = 6
        rightStack.detachesHiddenViews = true
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        rightStack.setCustomSpacing(10, after: summaryLabel)

        root.addSubview(leftStack)
        root.addSubview(rightStack)
        NSLayoutConstraint.activate([
            leftStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            leftStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            leftStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            leftStack.widthAnchor.constraint(equalToConstant: 260),
            rightStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            rightStack.leadingAnchor.constraint(equalTo: leftStack.trailingAnchor, constant: 14),
            rightStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            rightStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            accountLabel.widthAnchor.constraint(equalTo: rightStack.widthAnchor),
            summaryLabel.widthAnchor.constraint(equalTo: rightStack.widthAnchor),
            commentRow.widthAnchor.constraint(equalTo: rightStack.widthAnchor),
            strategyRow.widthAnchor.constraint(equalTo: rightStack.widthAnchor),
            sourceRow.widthAnchor.constraint(equalTo: rightStack.widthAnchor),
            incompleteLabel.widthAnchor.constraint(equalTo: rightStack.widthAnchor),
            settingsLabel.widthAnchor.constraint(equalTo: rightStack.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: rightStack.widthAnchor),
            buttonsRow.widthAnchor.constraint(equalTo: rightStack.widthAnchor),
            commentCombo.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            chunkField.widthAnchor.constraint(equalToConstant: 72),
            sourceCombo.widthAnchor.constraint(equalToConstant: 220),
        ])
        window.defaultButtonCell = uploadButton.cell as? NSButtonCell
        updateStrategyControls()
    }

    // MARK: - Preview & lists

    private func parseRows() -> (create: [ChangeRow], modify: [ChangeRow], delete: [ChangeRow]) {
        var create: [ChangeRow] = []
        var modify: [ChangeRow] = []
        var delete: [ChangeRow] = []
        guard let data = preview.xml.data(using: .utf8), let root = try? XmlReader.parse(data) else { return (create, modify, delete) }
        func primitiveLabel(_ type: OsmPrimitiveType) -> String {
            switch type {
            case .node: return L10n.t("Osm.Upload.Primitive.Node")
            case .way: return L10n.t("Osm.Upload.Primitive.Way")
            case .relation: return L10n.t("Osm.Upload.Primitive.Relation")
            }
        }
        for section in root.children {
            guard ["create", "modify", "delete"].contains(section.localName) else { continue }
            var rows: [ChangeRow] = []
            for type in [OsmPrimitiveType.node, .way, .relation] {
                for element in section.children(type.rawValue) {
                    guard let id = element.attribute("id").flatMap({ Int64($0) }) else { continue }
                    var details = ""
                    switch type {
                    case .node: details = ""
                    case .way:
                        let count = element.children("nd").count
                        details = " " + OSMMessageFormat.format(L10n.t("Osm.Upload.WayDetails"), [OSMMessageFormat.group(count)])
                    case .relation:
                        let count = element.children("member").count
                        details = " " + OSMMessageFormat.format(L10n.t("Osm.Upload.RelationDetails"), [OSMMessageFormat.group(count)])
                    }
                    let feature = preview.featureByOsmKey[OsmObjectKey(type: type, id: id)]
                    rows.append(ChangeRow(type: type, id: id, label: "\(primitiveLabel(type)) \(id)\(details)", feature: feature))
                }
            }
            switch section.localName {
            case "create": create = rows
            case "modify": modify = rows
            case "delete": delete = rows
            default: break
            }
        }
        return (create, modify, delete)
    }

    private func refreshPreview() {
        let rows = parseRows()
        createRows = rows.create
        modifyRows = rows.modify
        deleteRows = rows.delete
        createHeader.stringValue = createRows.isEmpty ? L10n.t("Osm.Upload.Create") : OSMMessageFormat.format(L10n.t("Osm.Upload.CreateCount"), [OSMMessageFormat.group(createRows.count)])
        modifyHeader.stringValue = modifyRows.isEmpty ? L10n.t("Osm.Upload.Modify") : OSMMessageFormat.format(L10n.t("Osm.Upload.ModifyCount"), [OSMMessageFormat.group(modifyRows.count)])
        deleteHeader.stringValue = deleteRows.isEmpty ? L10n.t("Osm.Upload.Delete") : OSMMessageFormat.format(L10n.t("Osm.Upload.DeleteCount"), [OSMMessageFormat.group(deleteRows.count)])
        isSyncingLists = true
        createTable.reloadData()
        modifyTable.reloadData()
        deleteTable.reloadData()
        isSyncingLists = false

        accountLabel.stringValue = OSMMessageFormat.format(L10n.t("Osm.Upload.AccountFormat"), [
            account.apiBaseUrl, account.displayName, OsmAuthenticationMethodDisplay.name(account.authenticationMethod),
        ])
        summaryLabel.stringValue = OSMMessageFormat.format(L10n.t("Osm.Upload.Summary"), [
            OSMMessageFormat.group(preview.createCount), OSMMessageFormat.group(preview.modifyCount), OSMMessageFormat.group(preview.deleteCount),
        ])
        settingsLabel.stringValue = OSMMessageFormat.format(L10n.t("Osm.Upload.SettingsText"), [OSMMessageFormat.group(preview.totalCount)])
        if let document = mapDocument {
            incompleteReport = OsmRelationCompleteness.findIncompleteUploadedRelations(document: document, build: preview)
        } else {
            incompleteReport = IncompleteRelationUploadReport()
        }
        if incompleteReport.hasIncompleteRelations {
            incompleteLabel.stringValue = OSMMessageFormat.format(L10n.t("Osm.Upload.IncompleteRelationsWarning"), [
                OSMMessageFormat.group(incompleteReport.relations.count), OSMMessageFormat.group(incompleteReport.missingMemberCount),
            ])
            incompleteLabel.isHidden = false
        } else {
            incompleteLabel.stringValue = ""
            incompleteLabel.isHidden = true
        }
        selectFirstChangeItem()
        updateEditButton()
    }

    private func selectFirstChangeItem() {
        isSyncingLists = true
        createTable.deselectAll(nil)
        modifyTable.deselectAll(nil)
        deleteTable.deselectAll(nil)
        isSyncingLists = false
        if !modifyRows.isEmpty {
            modifyTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        } else if !createRows.isEmpty {
            createTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        } else if !deleteRows.isEmpty {
            deleteTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    private var selectedChangeRow: ChangeRow? {
        let pairs: [(NSTableView, [ChangeRow])] = [(modifyTable, modifyRows), (createTable, createRows), (deleteTable, deleteRows)]
        for (table, rows) in pairs {
            let row = table.selectedRow
            if row >= 0 && row < rows.count { return rows[row] }
        }
        return nil
    }

    private func updateEditButton() {
        editMetadataButton.isEnabled = selectedChangeRow?.feature != nil
    }

    // MARK: - Table data source / delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === createTable { return createRows.count }
        if tableView === modifyTable { return modifyRows.count }
        return deleteRows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let rows: [ChangeRow]
        if tableView === createTable { rows = createRows } else if tableView === modifyTable { rows = modifyRows } else { rows = deleteRows }
        guard row < rows.count else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("changeRow")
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
            field.textColor = ThemeUI.text
            cell.addSubview(field)
            cell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -3),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        cell.textField?.stringValue = rows[row].label
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncingLists, let table = notification.object as? NSTableView else { return }
        let row = table.selectedRow
        guard row >= 0 else {
            updateEditButton()
            return
        }
        isSyncingLists = true
        for other in [createTable, modifyTable, deleteTable] where other !== table {
            other.deselectAll(nil)
        }
        isSyncingLists = false
        updateEditButton()
    }

    // MARK: - Actions

    private func showAlert(style: NSAlert.Style, title: String, message: String, buttons: [String]) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        for button in buttons { alert.addButton(withTitle: button) }
        return alert.runModal()
    }

    @objc private func strategyChanged(_ sender: Any?) {
        updateStrategyControls()
    }

    private func updateStrategyControls() {
        let chunked = strategyPopup.indexOfSelectedItem == 1
        chunkField.isHidden = !chunked
        chunkLabel.isHidden = !chunked
        chunkField.isEnabled = chunked
    }

    private func selectedStrategy() -> OsmUploadStrategy {
        switch strategyPopup.indexOfSelectedItem {
        case 0: return .singleRequest
        case 2: return .individualObjects
        default: return .chunked
        }
    }

    @objc private func aiSummaryClicked(_ sender: Any?) {
        guard !isGeneratingAi, let document = mapDocument, let client = aiClient else {
            return
        }
        isGeneratingAi = true
        aiButton.isEnabled = false
        statusLabel.stringValue = L10n.t("Osm.Upload.AiGenerating")
        let freshPreview = previewFactory()
        let summary = OsmAiChangesetSummaryBuilder.build(document: document, preview: freshPreview)
        client.summarizeChanges(summary) { [weak self] result in
            guard let self = self else { return }
            self.isGeneratingAi = false
            self.aiButton.isEnabled = self.mapDocument != nil && self.aiClient != nil
            switch result {
            case .success(let comment):
                self.commentCombo.stringValue = comment
                self.statusLabel.stringValue = L10n.t("Osm.Upload.AiGenerated")
            case .failure(let error):
                Logger.error("Failed to generate AI changeset summary", error)
                self.statusLabel.stringValue = OSMMessageFormat.format(L10n.t("Osm.Upload.AiFailed"), [error.localizedDescription])
            }
        }
    }

    @objc private func editMetadataClicked(_ sender: Any?) {
        guard let row = selectedChangeRow, let feature = row.feature else {
            _ = showAlert(style: .informational, title: L10n.t("Osm.Upload.EditRawIdTitle"), message: L10n.t("Osm.Upload.SelectEditableFeature"), buttons: [L10n.t("Common.Close")])
            return
        }
        let controller = OsmFeatureMetadataController(feature: feature, parentWindow: window)
        guard let sheet = controller.window, let host = window else { return }
        host.beginSheet(sheet) { [weak self, weak controller] response in
            guard let self = self, let controller = controller, response == .OK else { return }
            let changed = self.metadataUpdater(feature, controller.metadata)
            if !changed { return }
            self.metadataChanged = true
            do {
                self.preview = self.previewFactory()
                self.refreshPreview()
                self.statusLabel.stringValue = L10n.t("Osm.Upload.MetadataUpdated")
            } catch {
                self.statusLabel.stringValue = error.localizedDescription
                _ = self.showAlert(style: .warning, title: L10n.t("Osm.Upload.RefreshPreviewTitle"), message: error.localizedDescription, buttons: [L10n.t("Common.Close")])
            }
        }
    }

    @objc private func cancelClicked(_ sender: Any?) {
        onCancel?()
    }

    @objc private func uploadClicked(_ sender: Any?) {
        let comment = commentCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !comment.isEmpty else {
            _ = showAlert(style: .warning, title: L10n.t("Osm.Upload.Title"), message: L10n.t("Osm.Upload.CommentRequired"), buttons: [L10n.t("Common.Close")])
            return
        }
        guard preview.totalCount > 0 else {
            _ = showAlert(style: .informational, title: L10n.t("Osm.Upload.Title"), message: L10n.t("Osm.Upload.NoChanges"), buttons: [L10n.t("Common.Close")])
            return
        }
        let strategy = selectedStrategy()
        let chunkSize = Int(chunkField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        if strategy == .chunked && chunkSize <= 0 {
            _ = showAlert(style: .warning, title: L10n.t("Osm.Upload.Title"), message: L10n.t("Osm.Upload.InvalidChunkSize"), buttons: [L10n.t("Common.Close")])
            return
        }
        if incompleteReport.hasIncompleteRelations {
            let message = OSMMessageFormat.format(L10n.t("Osm.Upload.IncompleteRelationsConfirm"), [
                OSMMessageFormat.group(incompleteReport.relations.count), OSMMessageFormat.group(incompleteReport.missingMemberCount),
            ])
            let response = showAlert(style: .warning, title: L10n.t("Common.Warning"), message: message, buttons: [L10n.t("Common.Yes") == "Common.Yes" ? "Yes" : L10n.t("Common.Yes"), L10n.t("Common.No") == "Common.No" ? "No" : L10n.t("Common.No")])
            if response != .alertFirstButtonReturn { return }
        }
        onConfirm?(OsmUploadSelection(
            comment: comment,
            source: sourceCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            reviewRequested: reviewCheckbox.state == .on,
            strategy: strategy,
            chunkSize: chunkSize,
            metadataChanged: metadataChanged))
    }
}

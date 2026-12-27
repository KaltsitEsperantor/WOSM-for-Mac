import AppKit
import WOSMCore

struct OsmRevertOutcome {
    var revertedChangesetId: Int64
    var uploadedChangesetId: Int64
    var uploadWarning: String?
}

/// Replica of the original `OsmRevertWindow`: review an inverse of an OSM changeset and upload it.
final class OsmRevertController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    var onNotify: ((String, Bool) -> Void)?
    var onCompleted: ((OsmRevertOutcome) -> Void)?

    private let account: OsmAccount
    private let credential: OsmAccountCredential
    private let service: OsmRevertService

    private let changesetField = NSTextField()
    private let reasonField = NSTextField()
    private let reviewButton = NSButton()
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let table = NSTableView()
    private let confirmCheckbox = NSButton()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let uploadButton = NSButton()
    private let cancelButton = NSButton()

    private var plan: OsmRevertPlan?
    private var isBusy = false
    private var allowClose = false
    private var uploadedChangesetId: Int64 = 0
    private var uploadWarning: String?

    init(account: OsmAccount, credential: OsmAccountCredential, api: OsmApiClient = OsmApiClient()) {
        self.account = account
        self.credential = credential
        self.service = OsmRevertService(api: api)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = L10n.t("Osm.Revert.Title")
        window.minSize = NSSize(width: 720, height: 560)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        ThemeUI.applyWindowAppearance(to: window)
        buildUI()
        updateUploadButton()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        let descriptionLabel = NSTextField(wrappingLabelWithString: L10n.t("Osm.Revert.Description"))
        descriptionLabel.font = NSFont.systemFont(ofSize: 11)
        descriptionLabel.textColor = ThemeUI.mutedText
        descriptionLabel.translatesAutoresizingMaskIntoConstraints = false

        let idLabel = NSTextField.label(L10n.t("Osm.Revert.ChangesetId"), size: 11, color: ThemeUI.mutedText)
        changesetField.translatesAutoresizingMaskIntoConstraints = false
        changesetField.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        changesetField.delegate = self
        reviewButton.title = L10n.t("Osm.Revert.Review")
        reviewButton.bezelStyle = .rounded
        reviewButton.target = self
        reviewButton.action = #selector(reviewClicked(_:))
        let idRow = NSStackView(views: [idLabel, changesetField, reviewButton])
        idRow.orientation = .horizontal
        idRow.spacing = 8
        idRow.alignment = .centerY
        idRow.translatesAutoresizingMaskIntoConstraints = false

        let reasonLabel = NSTextField.label(L10n.t("Osm.Revert.Reason"), size: 11, color: ThemeUI.mutedText)
        reasonLabel.widthAnchor.constraint(equalToConstant: 76).isActive = true
        reasonField.translatesAutoresizingMaskIntoConstraints = false
        reasonField.font = NSFont.systemFont(ofSize: 12)
        reasonField.delegate = self
        reasonField.isAutomaticTextCompletionEnabled = false
        let reasonRow = NSStackView(views: [reasonLabel, reasonField])
        reasonRow.orientation = .horizontal
        reasonRow.spacing = 8
        reasonRow.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        summaryLabel.maximumNumberOfLines = 0
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.stringValue = L10n.t("Osm.Revert.NoPreview")

        table.dataSource = self
        table.delegate = self
        table.rowHeight = 20
        table.allowsMultipleSelection = false
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = ThemeUI.surface
        let columns: [(String, String, CGFloat)] = [
            ("object", L10n.t("Osm.Revert.Column.Object"), 200),
            ("action", L10n.t("Osm.Revert.Column.Action"), 170),
            ("status", L10n.t("Osm.Revert.Column.Status"), 320),
        ]
        for (id, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let safetyLabel = NSTextField(wrappingLabelWithString: L10n.t("Osm.Revert.SafetyWarning"))
        safetyLabel.font = NSFont.systemFont(ofSize: 11)
        safetyLabel.textColor = ThemeUI.mutedText
        safetyLabel.translatesAutoresizingMaskIntoConstraints = false

        confirmCheckbox.title = L10n.t("Osm.Revert.Confirm")
        confirmCheckbox.setButtonType(.switch)
        confirmCheckbox.font = NSFont.systemFont(ofSize: 11)
        confirmCheckbox.isEnabled = false
        confirmCheckbox.target = self
        confirmCheckbox.action = #selector(confirmChanged(_:))
        confirmCheckbox.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = ThemeUI.mutedText
        statusLabel.maximumNumberOfLines = 0
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        uploadButton.title = L10n.t("Osm.Revert.Upload")
        uploadButton.bezelStyle = .rounded
        uploadButton.target = self
        uploadButton.action = #selector(uploadClicked(_:))
        uploadButton.isEnabled = false
        uploadButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.title = L10n.t("Common.Cancel")
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked(_:))
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        let buttonsRow = NSStackView(views: [statusLabel, uploadButton, cancelButton])
        buttonsRow.orientation = .horizontal
        buttonsRow.spacing = 8
        buttonsRow.alignment = .centerY
        buttonsRow.translatesAutoresizingMaskIntoConstraints = false

        for view in [descriptionLabel, idRow, reasonRow, summaryLabel, scroll, safetyLabel, confirmCheckbox, buttonsRow] as [NSView] {
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            descriptionLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            descriptionLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            descriptionLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            idRow.topAnchor.constraint(equalTo: descriptionLabel.bottomAnchor, constant: 10),
            idRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            changesetField.widthAnchor.constraint(equalToConstant: 180),
            reasonRow.topAnchor.constraint(equalTo: idRow.bottomAnchor, constant: 8),
            reasonRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            reasonRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            summaryLabel.topAnchor.constraint(equalTo: reasonRow.bottomAnchor, constant: 10),
            summaryLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            summaryLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: summaryLabel.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scroll.bottomAnchor.constraint(equalTo: safetyLabel.topAnchor, constant: -10),
            safetyLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            safetyLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            safetyLabel.bottomAnchor.constraint(equalTo: confirmCheckbox.topAnchor, constant: -8),
            confirmCheckbox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            confirmCheckbox.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -14),
            confirmCheckbox.bottomAnchor.constraint(equalTo: buttonsRow.topAnchor, constant: -10),
            buttonsRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            buttonsRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            buttonsRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            statusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            uploadButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
        ])
    }

    // MARK: - State

    private func updateUploadButton() {
        let ready = plan?.readyCount ?? 0
        uploadButton.isEnabled = !isBusy && ready > 0 && confirmCheckbox.state == .on
        confirmCheckbox.isEnabled = !isBusy && ready > 0
    }

    private func setBusy(_ busy: Bool) {
        isBusy = busy
        changesetField.isEnabled = !busy
        reasonField.isEnabled = !busy
        reviewButton.isEnabled = !busy
        cancelButton.isEnabled = !busy
        updateUploadButton()
    }

    private func setStatus(_ text: String) {
        statusLabel.stringValue = text
        statusLabel.toolTip = text
    }

    // MARK: - Actions

    @objc private func confirmChanged(_ sender: Any?) {
        updateUploadButton()
    }

    @objc private func cancelClicked(_ sender: Any?) {
        guard !isBusy else { return }
        closeSheet(false)
    }

    private func closeSheet(_ completed: Bool) {
        allowClose = true
        if let window = window {
            if let parent = window.sheetParent {
                parent.endSheet(window, returnCode: completed ? .OK : .cancel)
            } else {
                window.orderOut(nil)
            }
        }
        if completed, let plan = plan {
            onCompleted?(OsmRevertOutcome(revertedChangesetId: plan.changesetId, uploadedChangesetId: uploadedChangesetId, uploadWarning: uploadWarning))
        }
    }

    @objc private func reviewClicked(_ sender: Any?) {
        plan = nil
        confirmCheckbox.state = .off
        confirmCheckbox.isEnabled = false
        table.reloadData()
        summaryLabel.stringValue = L10n.t("Osm.Revert.NoPreview")
        setStatus("")
        updateUploadButton()

        let text = changesetField.stringValue
        guard !text.isEmpty, text.allSatisfy({ $0.isNumber }), let changesetId = Int64(text), changesetId > 0 else {
            setStatus(L10n.t("Osm.Revert.InvalidChangesetId"))
            return
        }
        setBusy(true)
        summaryLabel.stringValue = L10n.t("Osm.Revert.Loading")
        service.prepare(apiBaseUrl: account.apiBaseUrl, changesetId: changesetId) { [weak self] result in
            guard let self = self else { return }
            self.setBusy(false)
            switch result {
            case .success(let prepared):
                self.plan = prepared
                self.table.reloadData()
                self.summaryLabel.stringValue = OSMMessageFormat.format(L10n.t("Osm.Revert.Summary"), [
                    OSMMessageFormat.group(prepared.readyCount), OSMMessageFormat.group(prepared.skippedCount),
                ])
                self.setStatus(prepared.readyCount > 0 ? L10n.t("Osm.Revert.ReviewComplete") : L10n.t("Osm.Revert.NothingSafeToUpload"))
                self.updateUploadButton()
            case .failure(let error):
                Logger.error("Failed to prepare revert for OSM changeset \(changesetId)", error)
                self.summaryLabel.stringValue = L10n.t("Osm.Revert.NoPreview")
                if let apiError = error as? OsmApiError, let status = apiError.statusCode {
                    self.setStatus(OSMMessageFormat.format(L10n.t("Osm.Revert.RequestFailed"), [String(status), apiError.responseBody.trimmingCharacters(in: .whitespacesAndNewlines)]))
                } else {
                    self.setStatus(OSMMessageFormat.format(L10n.t("Osm.Revert.Error"), [error.localizedDescription]))
                }
            }
        }
    }

    @objc private func uploadClicked(_ sender: Any?) {
        guard let plan = plan, confirmCheckbox.state == .on, !isBusy else { return }
        setBusy(true)
        service.upload(apiBaseUrl: account.apiBaseUrl, credential: credential, plan: plan, reason: reasonField.stringValue) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let newId):
                self.uploadedChangesetId = newId
                self.setStatus(OSMMessageFormat.format(L10n.t("Osm.Revert.Uploaded"), [String(newId)]))
                self.setBusy(false)
                self.closeSheet(true)
            case .failure(let error):
                if let closeError = error as? OsmRevertCloseException {
                    self.uploadedChangesetId = closeError.changesetId
                    let warning = OSMMessageFormat.format(L10n.t("Osm.Revert.UploadedCloseFailed"), [String(closeError.changesetId), closeError.underlying.localizedDescription])
                    self.uploadWarning = warning
                    self.setStatus(warning)
                    self.setBusy(false)
                    self.closeSheet(true)
                    return
                }
                self.setBusy(false)
                if let apiError = error as? OsmApiError, let status = apiError.statusCode {
                    Logger.error("OSM revert upload failed: HTTP \(status)", apiError)
                    let body = apiError.responseBody.trimmingCharacters(in: .whitespacesAndNewlines)
                    let statusText = OSMMessageFormat.format(L10n.t("Osm.Revert.UploadFailed"), [String(status), body.isEmpty ? "" : "\n" + body])
                    self.setStatus(statusText)
                    self.onNotify?(statusText, true)
                    if status == 401 || status == 403 {
                        let message = OSMMessageFormat.format(L10n.t("Osm.Revert.AuthorizationFailed"), [String(status)])
                        self.presentErrorPanel(message, title: L10n.t("Osm.Revert.Title"))
                    }
                } else {
                    Logger.error("OSM revert upload failed", error)
                    let statusText = OSMMessageFormat.format(L10n.t("Osm.Revert.Error"), [error.localizedDescription])
                    self.setStatus(statusText)
                    self.onNotify?(statusText, true)
                }
            }
        }
    }

    private func presentErrorPanel(_ message: String, title: String) {
        let controller = OsmUploadErrorController(message: message, title: title)
        guard let sheet = controller.window else { return }
        window?.beginSheet(sheet, completionHandler: nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isBusy && !allowClose { return false }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        allowClose = true
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        plan?.items.count ?? 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let plan = plan, row < plan.items.count, let columnId = tableColumn?.identifier.rawValue else { return nil }
        let item = plan.items[row]
        let identifier = NSUserInterfaceItemIdentifier("rev-" + columnId)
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
        switch columnId {
        case "object": cell.textField?.stringValue = item.objectLabel
        case "action": cell.textField?.stringValue = item.isReady ? item.actionLabel : ""
        default: cell.textField?.stringValue = item.statusLabel
        }
        cell.textField?.textColor = item.isReady ? ThemeUI.text : ThemeUI.mutedText
        return cell
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === reasonField else { return }
        if field.stringValue.count > 200 {
            field.stringValue = String(field.stringValue.prefix(200))
        }
    }
}

import AppKit
import WOSMCore

/// Lists data validation issues for the current document and lets the user jump to the feature.
final class DataValidatorWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelectFeature: ((String) -> Void)?

    private let session: EditorSession
    private let table = NSTableView()
    private let summaryLabel = NSTextField.label("")
    private var issues: [ValidationIssue] = []

    init(session: EditorSession) {
        self.session = session
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 460),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = L10n.t("Main.Menu.DataValidator") == "Main.Menu.DataValidator" ? "Data Validator" : L10n.t("Main.Menu.DataValidator")
        window.minSize = NSSize(width: 480, height: 300)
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

        table.translatesAutoresizingMaskIntoConstraints = false
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 20
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = ThemeUI.surface
        let severityColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("severity"))
        severityColumn.title = "Severity"
        severityColumn.width = 80
        let messageColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("message"))
        messageColumn.title = "Issue"
        messageColumn.width = 400
        let targetColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("target"))
        targetColumn.title = "Feature"
        targetColumn.width = 160
        table.addTableColumn(severityColumn)
        table.addTableColumn(messageColumn)
        table.addTableColumn(targetColumn)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        root.addSubview(scroll)

        summaryLabel.font = NSFont.systemFont(ofSize: 11)
        summaryLabel.textColor = ThemeUI.mutedText
        let validateButton = NSButton.pushButton("Validate again", target: self, action: #selector(revalidate(_:)))
        let selectButton = NSButton.pushButton("Select && Zoom", target: self, action: #selector(selectIssue(_:)))
        let closeButton = NSButton.pushButton(L10n.t("Common.Close"), target: self, action: #selector(closeWindow(_:)))
        for view in [summaryLabel, validateButton, selectButton, closeButton] { root.addSubview(view) }

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: validateButton.topAnchor, constant: -10),
            validateButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            validateButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            selectButton.centerYAnchor.constraint(equalTo: validateButton.centerYAnchor),
            selectButton.leadingAnchor.constraint(equalTo: validateButton.trailingAnchor, constant: 8),
            summaryLabel.centerYAnchor.constraint(equalTo: validateButton.centerYAnchor),
            summaryLabel.leadingAnchor.constraint(equalTo: selectButton.trailingAnchor, constant: 12),
            summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -10),
            closeButton.centerYAnchor.constraint(equalTo: validateButton.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            closeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 70),
        ])
    }

    func reload() {
        issues = ValidationService.validate(document: session.document)
        table.reloadData()
        let errors = issues.filter { $0.severity == .error }.count
        let warnings = issues.filter { $0.severity == .warning }.count
        summaryLabel.stringValue = "\(issues.count) issues · \(errors) errors · \(warnings) warnings"
    }

    @objc private func revalidate(_ sender: Any?) {
        reload()
    }

    @objc private func selectIssue(_ sender: Any?) {
        let row = table.selectedRow
        guard row >= 0 && row < issues.count else { return }
        onSelectFeature?(issues[row].target.id)
    }

    @objc private func closeWindow(_ sender: Any?) {
        window?.orderOut(nil)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { issues.count }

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
        let issue = issues[row]
        switch tableColumn?.identifier.rawValue {
        case "severity":
            switch issue.severity {
            case .error: cell.textField?.stringValue = "Error"; cell.textField?.textColor = ThemeUI.error
            case .warning: cell.textField?.stringValue = "Warning"; cell.textField?.textColor = ThemeUI.text
            case .information: cell.textField?.stringValue = "Info"; cell.textField?.textColor = ThemeUI.mutedText
            }
        case "message":
            cell.textField?.stringValue = issue.message
            cell.textField?.textColor = ThemeUI.text
        default:
            let feature = session.activeLayer.features.first { $0.id == issue.target.id }
            var label = feature.flatMap { MapFeatureLabeler.label(for: $0) } ?? "feature"
            if let osmId = feature?.osm?.id { label += " #\(osmId)" }
            cell.textField?.stringValue = label
            cell.textField?.textColor = ThemeUI.mutedText
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // Double-click also jumps to the feature.
        if table.clickedRow >= 0, table.clickedRow == table.selectedRow, NSApp.currentEvent?.clickCount == 2 {
            selectIssue(nil)
        }
    }
}

import AppKit

/// Borderless, non-activating panel used for tag key/value autocomplete suggestions so that
/// keyboard focus never leaves the text field being edited.
final class SuggestionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class SuggestionTableView: NSTableView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Suggestion popup shown under a tag editor field: max height 220, min width = field width,
/// keyboard highlight wraps, Enter/Tab accepts the highlighted item and mouse clicks accept too.
final class TagSuggestionPopup: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let panel = SuggestionPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let tableView = SuggestionTableView()
    private let scrollView = NSScrollView()
    private let container = ThemedView()
    private var suggestions: [String] = []
    private var highlightedRow = -1
    private weak var field: NSTextField?

    override init() {
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        container.background = ThemeUI.surface
        container.drawsBorder = true
        container.cornerRadius = 2
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("suggestion"))
        column.width = 180
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 18
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.selectionHighlightStyle = .regular
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked(_:))
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        scrollView.documentView = tableView
        container.addSubview(scrollView)
        panel.contentView = container
    }

    var isVisible: Bool { panel.isVisible }
    var highlightedIndex: Int { highlightedRow }
    var currentSuggestions: [String] { suggestions }

    func show(suggestions: [String], below field: NSTextField) {
        guard !suggestions.isEmpty, let window = field.window else {
            close()
            return
        }
        self.suggestions = suggestions
        self.field = field
        highlightedRow = -1
        tableView.reloadData()
        tableView.deselectAll(nil)
        let fieldRect = field.convert(field.bounds, to: nil)
        let screenField = window.convertToScreen(fieldRect)
        let height = min(220, CGFloat(suggestions.count) * 19 + 2)
        let width = max(field.bounds.width, 160)
        let origin = NSPoint(x: screenField.minX, y: screenField.minY - height - 1)
        panel.setFrame(NSRect(x: origin.x, y: origin.y, width: width, height: height), display: true)
        container.frame = NSRect(x: 0, y: 0, width: width, height: height)
        scrollView.frame = container.bounds.insetBy(dx: 1, dy: 1)
        if !panel.isVisible { panel.orderFront(nil) }
    }

    func close() {
        if panel.isVisible { panel.orderOut(nil) }
        suggestions = []
        highlightedRow = -1
    }

    @discardableResult
    func moveHighlight(by delta: Int) -> Bool {
        guard !suggestions.isEmpty else { return false }
        if highlightedRow < 0 {
            highlightedRow = delta >= 0 ? 0 : suggestions.count - 1
        } else {
            highlightedRow = (highlightedRow + delta + suggestions.count) % suggestions.count
        }
        tableView.selectRowIndexes(IndexSet(integer: highlightedRow), byExtendingSelection: false)
        tableView.scrollRowToVisible(highlightedRow)
        return true
    }

    @discardableResult
    func acceptHighlighted() -> Bool {
        guard highlightedRow >= 0, suggestions.indices.contains(highlightedRow) else { return false }
        let value = suggestions[highlightedRow]
        field?.stringValue = value
        if let editor = field?.currentEditor() as? NSTextView {
            editor.string = value
            editor.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
        }
        close()
        return true
    }

    @objc private func rowClicked(_ sender: Any?) {
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        guard row >= 0, suggestions.indices.contains(row) else { return }
        highlightedRow = row
        _ = acceptHighlighted()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { suggestions.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("suggestionCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let textField = NSTextField(labelWithString: "")
            textField.translatesAutoresizingMaskIntoConstraints = false
            textField.font = NSFont.systemFont(ofSize: 11)
            textField.lineBreakMode = .byTruncatingTail
            cell.addSubview(textField)
            cell.textField = textField
            NSLayoutConstraint.activate([
                textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        cell.textField?.stringValue = row < suggestions.count ? suggestions[row] : ""
        cell.textField?.textColor = ThemeUI.text
        return cell
    }
}

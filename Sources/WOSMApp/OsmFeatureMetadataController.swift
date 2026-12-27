import AppKit
import WOSMCore

/// Modal dialog for manually binding/unbinding a feature's raw OSM identity (type, id, version,
/// way node references). Mirrors the original `OsmFeatureMetadataWindow`.
final class OsmFeatureMetadataController: NSWindowController {
    private let feature: MapFeature
    /// Result metadata (nil = clear binding). Only valid after `onFinish(true)`.
    private(set) var metadata: OsmFeatureMetadata?
    var onFinish: ((Bool) -> Void)?

    private let typePopup = NSPopUpButton()
    private let idField = NSTextField()
    private let versionField = NSTextField()
    private let referencesTextView = NSTextView()

    init(feature: MapFeature, parentWindow: NSWindow?) {
        self.feature = feature
        self.metadata = feature.osm?.clone()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = L10n.t("Osm.Metadata.Title")
        window.minSize = NSSize(width: 500, height: 360)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        ThemeUI.applyWindowAppearance(to: window)
        buildUI()
        populate()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        let geometryName: String
        switch feature.geometryType {
        case .point: geometryName = "Point"
        case .lineString: geometryName = "LineString"
        case .polygon: geometryName = "Polygon"
        }
        let featureLabel = NSTextField(labelWithString: OSMMessageFormat.format(L10n.t("Osm.Metadata.FeatureFormat"), [feature.id, geometryName]))
        featureLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        featureLabel.lineBreakMode = .byTruncatingMiddle

        let typeLabel = NSTextField.label(L10n.t("Osm.Metadata.PrimitiveType"), size: 11, color: ThemeUI.mutedText)
        typeLabel.widthAnchor.constraint(equalToConstant: 110).isActive = true
        typePopup.translatesAutoresizingMaskIntoConstraints = false
        typePopup.addItems(withTitles: ["Node", "Way", "Relation"])
        typePopup.target = self
        typePopup.action = #selector(typeChanged(_:))
        let typeRow = NSStackView(views: [typeLabel, typePopup])
        typeRow.orientation = .horizontal
        typeRow.spacing = 8

        let idLabel = NSTextField.label("OSM ID", size: 11, color: ThemeUI.mutedText)
        idLabel.widthAnchor.constraint(equalToConstant: 110).isActive = true
        idField.translatesAutoresizingMaskIntoConstraints = false
        idField.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        idField.widthAnchor.constraint(equalToConstant: 200).isActive = true
        let idRow = NSStackView(views: [idLabel, idField])
        idRow.orientation = .horizontal
        idRow.spacing = 8

        let versionLabel = NSTextField.label(L10n.t("Osm.Metadata.Version"), size: 11, color: ThemeUI.mutedText)
        versionLabel.widthAnchor.constraint(equalToConstant: 110).isActive = true
        versionField.translatesAutoresizingMaskIntoConstraints = false
        versionField.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        versionField.widthAnchor.constraint(equalToConstant: 200).isActive = true
        let versionRow = NSStackView(views: [versionLabel, versionField])
        versionRow.orientation = .horizontal
        versionRow.spacing = 8

        let helpLabel = NSTextField(wrappingLabelWithString: L10n.t("Osm.Metadata.NodeReferencesHelp"))
        helpLabel.font = NSFont.systemFont(ofSize: 11)
        helpLabel.textColor = ThemeUI.mutedText
        helpLabel.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        referencesTextView.isRichText = false
        referencesTextView.isAutomaticQuoteSubstitutionEnabled = false
        referencesTextView.isAutomaticDashSubstitutionEnabled = false
        referencesTextView.isAutomaticTextReplacementEnabled = false
        referencesTextView.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        referencesTextView.textColor = ThemeUI.text
        referencesTextView.backgroundColor = ThemeUI.surface
        referencesTextView.isVerticallyResizable = true
        referencesTextView.isHorizontallyResizable = true
        referencesTextView.autoresizingMask = [.width]
        referencesTextView.textContainer?.widthTracksTextView = false
        referencesTextView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = referencesTextView

        let clearButton = NSButton.pushButton(L10n.t("Osm.Metadata.ClearBinding"), target: self, action: #selector(clearBinding(_:)))
        let cancelButton = NSButton.pushButton(L10n.t("Common.Cancel"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        let saveButton = NSButton.pushButton(L10n.t("Common.Save"), target: self, action: #selector(saveClicked(_:)))
        saveButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [clearButton, NSView(), cancelButton, saveButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false

        for view in [featureLabel, typeRow, idRow, versionRow, helpLabel, scroll, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            featureLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            featureLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            featureLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            typeRow.topAnchor.constraint(equalTo: featureLabel.bottomAnchor, constant: 14),
            typeRow.leadingAnchor.constraint(equalTo: featureLabel.leadingAnchor),
            idRow.topAnchor.constraint(equalTo: typeRow.bottomAnchor, constant: 10),
            idRow.leadingAnchor.constraint(equalTo: featureLabel.leadingAnchor),
            versionRow.topAnchor.constraint(equalTo: idRow.bottomAnchor, constant: 10),
            versionRow.leadingAnchor.constraint(equalTo: featureLabel.leadingAnchor),
            helpLabel.topAnchor.constraint(equalTo: versionRow.bottomAnchor, constant: 14),
            helpLabel.leadingAnchor.constraint(equalTo: featureLabel.leadingAnchor),
            helpLabel.trailingAnchor.constraint(equalTo: featureLabel.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: helpLabel.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: featureLabel.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: featureLabel.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.leadingAnchor.constraint(equalTo: featureLabel.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: featureLabel.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            saveButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
        ])
        window.defaultButtonCell = saveButton.cell as? NSButtonCell
    }

    private func populate() {
        let meta = feature.osm
        if let meta = meta {
            switch meta.primitiveType {
            case .node: typePopup.selectItem(at: 0)
            case .way: typePopup.selectItem(at: 1)
            case .relation: typePopup.selectItem(at: 2)
            }
            idField.stringValue = meta.id > 0 ? String(meta.id) : ""
            versionField.stringValue = meta.version > 0 ? String(meta.version) : "1"
            referencesTextView.string = meta.nodeReferences.map { "\($0.id):\($0.version)" }.joined(separator: "\n")
        } else {
            typePopup.selectItem(at: feature.geometryType == .point ? 0 : 1)
            idField.stringValue = ""
            versionField.stringValue = "1"
            referencesTextView.string = ""
        }
        updateFieldStates()
    }

    @objc private func typeChanged(_ sender: Any?) {
        updateFieldStates()
    }

    private func updateFieldStates() {
        let isWay = typePopup.indexOfSelectedItem == 1
        referencesTextView.isEditable = isWay
        referencesTextView.textColor = isWay ? ThemeUI.text : ThemeUI.mutedText
    }

    @objc private func clearBinding(_ sender: Any?) {
        metadata = nil
        finish(true)
    }

    @objc private func cancelClicked(_ sender: Any?) {
        finish(false)
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.t("Osm.Metadata.Title")
        alert.informativeText = message
        alert.addButton(withTitle: L10n.t("Common.Close"))
        alert.runModal()
    }

    @objc private func saveClicked(_ sender: Any?) {
        let type: OsmPrimitiveType
        switch typePopup.indexOfSelectedItem {
        case 0: type = .node
        case 2: type = .relation
        default: type = .way
        }
        guard let id = Int64(idField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0 else {
            showError(L10n.t("Osm.Metadata.IdRequired"))
            return
        }
        guard let version = Int(versionField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)), version > 0 else {
            showError(L10n.t("Osm.Metadata.VersionRequired"))
            return
        }
        var references: [OsmNodeReference] = []
        if type == .way {
            let lines = referencesTextView.string
                .replacingOccurrences(of: "\r\n", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !lines.isEmpty {
                let points = feature.parts.count == 1 ? feature.parts[0] : []
                guard lines.count == points.count else {
                    showError(OSMMessageFormat.format(L10n.t("Osm.Metadata.NodeReferenceCount"), [OSMMessageFormat.group(points.count)]))
                    return
                }
                for (index, line) in lines.enumerated() {
                    let parts = line.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                    guard let nodeId = Int64(parts[0]), nodeId > 0 else {
                        showError(OSMMessageFormat.format(L10n.t("Osm.Metadata.NodeIdInvalid"), [OSMMessageFormat.group(index + 1)]))
                        return
                    }
                    var nodeVersion = 1
                    if parts.count > 1 && !parts[1].isEmpty {
                        guard let parsed = Int(parts[1]), parsed > 0 else {
                            showError(OSMMessageFormat.format(L10n.t("Osm.Metadata.NodeVersionInvalid"), [OSMMessageFormat.group(index + 1)]))
                            return
                        }
                        nodeVersion = parsed
                    }
                    references.append(OsmNodeReference(id: nodeId, version: nodeVersion, point: points[index]))
                }
            }
        }
        metadata = OsmFeatureMetadata(primitiveType: type, id: id, version: version, nodeReferences: references)
        finish(true)
    }

    private func finish(_ accepted: Bool) {
        if let window = window {
            if let parent = window.sheetParent { parent.endSheet(window, returnCode: accepted ? .OK : .cancel) } else { window.orderOut(nil) }
        }
        onFinish?(accepted)
    }
}

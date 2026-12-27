import AppKit
import WOSMCore

/// Sheet asking for a bounding box and downloading OpenStreetMap data from the OSM API.
final class OSMDownloadController: NSWindowController {
    var onCancel: (() -> Void)?
    var onDownload: ((GeoBounds) -> Void)?

    private let minLonField = NSTextField()
    private let minLatField = NSTextField()
    private let maxLonField = NSTextField()
    private let maxLatField = NSTextField()
    private let errorLabel = NSTextField.label("", size: 11, color: ThemeUI.error)

    init(bounds: GeoBounds) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 250),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = L10n.t("Osm.Download.Title")
        super.init(window: window)
        buildUI()
        if bounds.isValid {
            minLonField.stringValue = GeoFormat.number(bounds.minLongitude, decimals: 5)
            minLatField.stringValue = GeoFormat.number(bounds.minLatitude, decimals: 5)
            maxLonField.stringValue = GeoFormat.number(bounds.maxLongitude, decimals: 5)
            maxLatField.stringValue = GeoFormat.number(bounds.maxLatitude, decimals: 5)
        } else {
            minLonField.stringValue = "13.37"
            minLatField.stringValue = "52.50"
            maxLonField.stringValue = "13.42"
            maxLatField.stringValue = "52.53"
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        let title = NSTextField.label(L10n.t("Osm.Download.Title"), size: 13, color: ThemeUI.text, weight: .semibold)
        let hint = NSTextField(wrappingLabelWithString: "The bounding box is pre-filled from the current view. Data © OpenStreetMap contributors, available under the Open Database License (ODbL). Maximum area: 0.25 square degrees.")
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = ThemeUI.mutedText
        hint.translatesAutoresizingMaskIntoConstraints = false

        func makeField(_ field: NSTextField) -> NSTextField {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            field.controlSize = .small
            field.alignment = .right
            return field
        }
        for f in [minLonField, minLatField, maxLonField, maxLatField] { _ = makeField(f) }

        func row(_ label: String, _ field: NSTextField, _ hint: String) -> NSStackView {
            let l = NSTextField.label(label, size: 12)
            l.widthAnchor.constraint(equalToConstant: 110).isActive = true
            field.widthAnchor.constraint(equalToConstant: 130).isActive = true
            let h = NSTextField.label(hint, size: 10, color: ThemeUI.mutedText)
            let stack = NSStackView(views: [l, field, h])
            stack.orientation = .horizontal
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            return stack
        }

        let grid = NSStackView(views: [
            row("Min longitude", minLonField, "-180 … 180"),
            row("Min latitude", minLatField, "-90 … 90"),
            row("Max longitude", maxLonField, "-180 … 180"),
            row("Max latitude", maxLatField, "-90 … 90"),
        ])
        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false

        let cancelButton = NSButton.pushButton(L10n.t("Common.Cancel"), target: self, action: #selector(cancel(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        let downloadButton = NSButton.pushButton(L10n.t("Common.Download"), target: self, action: #selector(download(_:)))
        downloadButton.keyEquivalent = "\r"

        for view in [title, hint, grid, errorLabel, cancelButton, downloadButton] { root.addSubview(view) }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            hint.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            hint.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            grid.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 12),
            grid.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            errorLabel.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 8),
            errorLabel.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            errorLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            downloadButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            downloadButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            downloadButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
            cancelButton.centerYAnchor.constraint(equalTo: downloadButton.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: downloadButton.leadingAnchor, constant: -8),
        ])
    }

    @objc private func cancel(_ sender: Any?) {
        onCancel?()
    }

    @objc private func download(_ sender: Any?) {
        guard let minLon = Double(minLonField.stringValue.trimmingCharacters(in: .whitespaces)),
              let minLat = Double(minLatField.stringValue.trimmingCharacters(in: .whitespaces)),
              let maxLon = Double(maxLonField.stringValue.trimmingCharacters(in: .whitespaces)),
              let maxLat = Double(maxLatField.stringValue.trimmingCharacters(in: .whitespaces)) else {
            errorLabel.stringValue = "Enter valid decimal coordinates."
            return
        }
        let bounds = GeoBounds(minLongitude: minLon, minLatitude: minLat, maxLongitude: maxLon, maxLatitude: maxLat)
        guard bounds.isValid else {
            errorLabel.stringValue = "Minimum values must not exceed maximum values, and coordinates must be in range."
            return
        }
        onDownload?(bounds)
    }
}

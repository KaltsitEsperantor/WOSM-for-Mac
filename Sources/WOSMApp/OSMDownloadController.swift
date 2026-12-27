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
    private let searchField = NSTextField()
    private let searchButton = NSButton()
    private let searchResultLabel = NSTextField.label("", size: 10, color: ThemeUI.mutedText)

    init(bounds: GeoBounds) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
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

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.controlSize = .small
        searchField.font = NSFont.systemFont(ofSize: 12)
        searchField.placeholderString = "Search place or address (Nominatim)…"
        searchField.target = self
        searchField.action = #selector(runSearch(_:))
        searchButton.title = L10n.t("Osm.Download.SearchButton") == "Osm.Download.SearchButton" ? "Search" : L10n.t("Osm.Download.SearchButton")
        searchButton.bezelStyle = .rounded
        searchButton.controlSize = .small
        searchButton.target = self
        searchButton.action = #selector(runSearch(_:))
        searchButton.translatesAutoresizingMaskIntoConstraints = false
        searchResultLabel.translatesAutoresizingMaskIntoConstraints = false
        let searchRow = NSStackView(views: [searchField, searchButton])
        searchRow.orientation = .horizontal
        searchRow.spacing = 6
        searchRow.translatesAutoresizingMaskIntoConstraints = false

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

        for view in [title, hint, searchRow, searchResultLabel, grid, errorLabel, cancelButton, downloadButton] { root.addSubview(view) }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            hint.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            hint.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            searchRow.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 10),
            searchRow.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            searchRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            searchResultLabel.topAnchor.constraint(equalTo: searchRow.bottomAnchor, constant: 4),
            searchResultLabel.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            searchResultLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            grid.topAnchor.constraint(equalTo: searchResultLabel.bottomAnchor, constant: 8),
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

    @objc private func runSearch(_ sender: Any?) {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        var components = URLComponents(string: "https://nominatim.openstreetmap.org/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "limit", value: "1"),
        ]
        guard let url = components?.url else { return }
        searchResultLabel.stringValue = "Searching…"
        var request = URLRequest(url: url)
        request.setValue("WOSM-macOS/\(AppInfo.version) (OpenStreetMap editor)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                func fail(_ message: String) {
                    self.searchResultLabel.stringValue = message
                }
                guard error == nil, let data = data,
                      let list = try? JSONSerialization.jsonObject(with: data, options: []) as? [[String: Any]],
                      let first = list.first,
                      let box = first["boundingbox"] as? [String], box.count == 4,
                      let south = Double(box[0]), let north = Double(box[1]), let west = Double(box[2]), let east = Double(box[3]) else {
                    fail("No place was found for \(query).")
                    return
                }
                self.minLonField.stringValue = GeoFormat.number(west, decimals: 5)
                self.minLatField.stringValue = GeoFormat.number(south, decimals: 5)
                self.maxLonField.stringValue = GeoFormat.number(east, decimals: 5)
                self.maxLatField.stringValue = GeoFormat.number(north, decimals: 5)
                let name = (first["display_name"] as? String) ?? query
                self.searchResultLabel.stringValue = "Showing \(name)"
            }
        }.resume()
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

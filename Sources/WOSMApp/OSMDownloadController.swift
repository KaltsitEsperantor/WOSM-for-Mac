import AppKit
import WOSMCore

/// Replica of the original `OsmDownloadWindow`: pick a geographic rectangle on an OSM standard-tile
/// preview map (left-drag selects, right-drag pans, wheel zooms, place search via Nominatim) and
/// download the selected area (standard OSM API, Overpass fallback above 0.25 square degrees).
final class OSMDownloadController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    /// Called on the main thread with the imported document. Return true when the host accepted
    /// it (confirmed discarding changes and replaced the document); false keeps the dialog open
    /// with the "download canceled" status.
    var onReplaceDocument: ((MapDocument) -> Bool)?
    /// Called once when the dialog has finished closing (sheet dismissed).
    var onClosed: (() -> Void)?

    static let maximumDownloadArea = 0.25
    static let maximumOverpassArea = 25.0

    private let mapView = OsmDownloadMapView()
    private let titleLabel = NSTextField.label("", size: 15, color: ThemeUI.text, weight: .semibold)
    private let searchField = NSTextField()
    private let searchButton = NSButton()
    private let clearButton = NSButton()
    private let zoomLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
    private let zoomInButton = NSButton()
    private let zoomOutButton = NSButton()
    private let gestureHint = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
    private let attributionButton = NSButton()
    private let statusLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
    private let progressBar = NSProgressIndicator()
    private let cancelButton = NSButton()
    private let downloadButton = NSButton()

    private var selectedBounds: GeoBounds?
    private var isDownloading = false
    private var isSearching = false
    private var tileAvailable = true
    private var searchTask: URLSessionDataTask?
    private var searchGeneration = 0
    private var downloadTask: URLSessionDataTask?
    private var downloadSession: URLSession?
    private var downloadGeneration = 0
    private var didNotifyClosed = false
    private var isCancelingDownload = false

    private enum BoundsValidation {
        case ok(area: Double)
        case overpass(area: Double)
        case invalid(message: String)
    }

    init() {
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let width = min(1000, max(720, visible.width - 20))
        let height = min(720, max(520, visible.height - 20))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = L10n.t("Osm.Download.Title")
        window.minSize = NSSize(width: min(720, width), height: min(520, height))
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        ThemeUI.applyWindowAppearance(to: window)
        buildUI()
        wireMap()
        updateLocalizedTexts()
        updateSelectionStatus()
        updateControls()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - Layout

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        // Header row: title | search box | search / clear buttons | zoom level label.
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.controlSize = .regular
        searchField.font = NSFont.systemFont(ofSize: 12)
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(performSearch(_:))
        searchField.isAutomaticTextCompletionEnabled = false
        searchButton.isBordered = false
        searchButton.image = LucideIcon.image("search", size: 16)
        searchButton.imagePosition = .imageOnly
        searchButton.target = self
        searchButton.action = #selector(performSearch(_:))
        searchButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.isBordered = false
        clearButton.image = LucideIcon.image("x", size: 14)
        clearButton.imagePosition = .imageOnly
        clearButton.target = self
        clearButton.action = #selector(clearSearch(_:))
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        zoomLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let header = NSStackView(views: [titleLabel, searchField, searchButton, clearButton, zoomLabel])
        header.orientation = .horizontal
        header.spacing = 6
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(header)

        // Map container with pinned controls: zoom buttons top-left, gesture hint bottom-left,
        // attribution link bottom-right.
        let mapContainer = ThemedView()
        mapContainer.background = ThemeUI.mapBackground
        mapContainer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mapContainer)
        mapContainer.addSubview(mapView)

        for (button, icon, action) in [(zoomInButton, "plus", #selector(zoomInClicked(_:))), (zoomOutButton, "minus", #selector(zoomOutClicked(_:)))] {
            button.isBordered = false
            button.image = LucideIcon.image(icon, size: 18)
            button.imagePosition = .imageOnly
            button.target = self
            button.action = action
            button.translatesAutoresizingMaskIntoConstraints = false
            button.wantsLayer = true
            button.layer?.backgroundColor = ThemeUI.surface.withAlphaComponent(0.9).cgColor
            button.layer?.cornerRadius = 3
            mapContainer.addSubview(button)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 34),
                button.heightAnchor.constraint(equalToConstant: 34),
                button.leadingAnchor.constraint(equalTo: mapContainer.leadingAnchor, constant: 8),
            ])
        }
        zoomInButton.topAnchor.constraint(equalTo: mapContainer.topAnchor, constant: 8).isActive = true
        zoomOutButton.topAnchor.constraint(equalTo: zoomInButton.bottomAnchor, constant: 4).isActive = true

        gestureHint.font = NSFont.systemFont(ofSize: 11)
        gestureHint.textColor = ThemeUI.mutedText
        gestureHint.translatesAutoresizingMaskIntoConstraints = false
        gestureHint.wantsLayer = true
        gestureHint.layer?.backgroundColor = ThemeUI.surface.withAlphaComponent(0.85).cgColor
        gestureHint.layer?.cornerRadius = 3
        mapContainer.addSubview(gestureHint)

        attributionButton.isBordered = false
        attributionButton.target = self
        attributionButton.action = #selector(openAttribution(_:))
        attributionButton.translatesAutoresizingMaskIntoConstraints = false
        mapContainer.addSubview(attributionButton)

        // Footer: status label | progress bar | cancel | download.
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.style = .bar
        progressBar.isIndeterminate = true
        progressBar.controlSize = .small
        progressBar.isHidden = true
        cancelButton.title = L10n.t("Common.Cancel")
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked(_:))
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        downloadButton.title = L10n.t("Common.Download")
        downloadButton.image = LucideIcon.image("download", size: 16)
        downloadButton.imagePosition = .imageLeading
        downloadButton.bezelStyle = .rounded
        downloadButton.keyEquivalent = "\r"
        downloadButton.target = self
        downloadButton.action = #selector(downloadClicked(_:))
        downloadButton.translatesAutoresizingMaskIntoConstraints = false
        let footer = NSStackView(views: [statusLabel, progressBar, cancelButton, downloadButton])
        footer.orientation = .horizontal
        footer.spacing = 8
        footer.alignment = .centerY
        footer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            header.heightAnchor.constraint(equalToConstant: 28),
            searchField.heightAnchor.constraint(equalToConstant: 26),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            searchButton.widthAnchor.constraint(equalToConstant: 26),
            searchButton.heightAnchor.constraint(equalToConstant: 26),
            clearButton.widthAnchor.constraint(equalToConstant: 26),
            clearButton.heightAnchor.constraint(equalToConstant: 26),
            mapContainer.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            mapContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            mapContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            mapContainer.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -10),
            mapView.topAnchor.constraint(equalTo: mapContainer.topAnchor),
            mapView.leadingAnchor.constraint(equalTo: mapContainer.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: mapContainer.trailingAnchor),
            mapView.bottomAnchor.constraint(equalTo: mapContainer.bottomAnchor),
            gestureHint.leadingAnchor.constraint(equalTo: mapContainer.leadingAnchor, constant: 8),
            gestureHint.bottomAnchor.constraint(equalTo: mapContainer.bottomAnchor, constant: -8),
            attributionButton.trailingAnchor.constraint(equalTo: mapContainer.trailingAnchor, constant: -8),
            attributionButton.bottomAnchor.constraint(equalTo: mapContainer.bottomAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            footer.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
            progressBar.widthAnchor.constraint(equalToConstant: 140),
            progressBar.heightAnchor.constraint(equalToConstant: 6),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
            downloadButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
        ])
    }

    private func wireMap() {
        mapView.onSelectionChanged = { [weak self] bounds in
            guard let self = self else { return }
            self.selectedBounds = bounds
            if bounds == nil && !self.isDownloading && !self.isSearching {
                self.updateSelectionStatus()
            } else if bounds != nil {
                self.updateSelectionStatus()
            }
            self.updateControls()
        }
        mapView.onZoomChanged = { [weak self] zoom in
            self?.zoomLabel.stringValue = OSMDownloadController.formatMessage(L10n.t("Osm.Download.ZoomLevel"), [String(zoom)])
        }
        mapView.onTileAvailabilityChanged = { [weak self] available in
            guard let self = self, self.tileAvailable != available else { return }
            self.tileAvailable = available
            if self.selectedBounds == nil && !self.isDownloading && !self.isSearching {
                self.updateSelectionStatus()
            }
        }
    }

    private func updateLocalizedTexts() {
        titleLabel.stringValue = L10n.t("Osm.Download.StandardMap")
        window?.title = L10n.t("Osm.Download.Title")
        searchField.toolTip = L10n.t("Osm.Download.SearchTooltip")
        searchButton.toolTip = L10n.t("Osm.Download.SearchButton")
        clearButton.toolTip = L10n.t("Osm.Download.ClearSearch")
        zoomInButton.toolTip = L10n.t("Osm.Download.ZoomIn")
        zoomOutButton.toolTip = L10n.t("Osm.Download.ZoomOut")
        zoomLabel.stringValue = OSMDownloadController.formatMessage(L10n.t("Osm.Download.ZoomLevel"), [String(mapView.zoom)])
        gestureHint.stringValue = " " + L10n.t("Osm.Download.MapGestureHint") + " "
        let link = NSAttributedString(string: "© OpenStreetMap contributors", attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: ThemeUI.text,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ])
        attributionButton.attributedTitle = link
    }

    // MARK: - Status & validation

    private func setStatus(_ text: String, isError: Bool) {
        statusLabel.stringValue = text
        statusLabel.textColor = isError ? ThemeUI.error : ThemeUI.mutedText
        statusLabel.toolTip = text
    }

    private func validateBounds(_ bounds: GeoBounds) -> BoundsValidation {
        guard bounds.isValid, bounds.minLongitude >= -180, bounds.maxLongitude <= 180,
              bounds.minLatitude >= -90, bounds.maxLatitude <= 90,
              bounds.minLongitude != bounds.maxLongitude, bounds.minLatitude != bounds.maxLatitude else {
            return .invalid(message: "OSM download range is invalid.")
        }
        let area = (bounds.maxLongitude - bounds.minLongitude) * (bounds.maxLatitude - bounds.minLatitude)
        if area > OSMDownloadController.maximumOverpassArea {
            return .invalid(message: String(format: "The selected area is %.4f square degrees, which exceeds the %.2f square degree download limit. Shrink the selection and try again.", area, OSMDownloadController.maximumOverpassArea))
        }
        if area > OSMDownloadController.maximumDownloadArea {
            return .overpass(area: area)
        }
        return .ok(area: area)
    }

    private func updateSelectionStatus() {
        guard let bounds = selectedBounds else {
            if tileAvailable {
                setStatus(L10n.t("Osm.Download.NoSelection"), isError: false)
            } else {
                setStatus(L10n.t("Osm.Download.TileUnavailable"), isError: false)
            }
            return
        }
        switch validateBounds(bounds) {
        case .invalid(let message):
            setStatus(message, isError: true)
        case .overpass(let area):
            setStatus(OSMDownloadController.formatMessage(L10n.t("Osm.Download.AreaOverpass"), [String(format: "%.4f", area)]), isError: true)
        case .ok(let area):
            let args = [
                String(format: "%.5f", bounds.minLongitude), String(format: "%.5f", bounds.minLatitude),
                String(format: "%.5f", bounds.maxLongitude), String(format: "%.5f", bounds.maxLatitude),
                String(format: "%.4f", area),
            ]
            setStatus(OSMDownloadController.formatMessage(L10n.t("Osm.Download.AreaSelected"), args), isError: false)
        }
    }

    /// Replaces `{0}`, `{0:0.####}`, ... placeholders with the given arguments.
    static func formatMessage(_ template: String, _ args: [String]) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\{(\\d+)(?::[^}]*)?\\}") else { return template }
        let mutable = NSMutableString(string: template)
        let matches = regex.matches(in: template, options: [], range: NSRange(template.startIndex..<template.endIndex, in: template))
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2, let range = Range(match.range(at: 1), in: template), let index = Int(template[range]), index < args.count else { continue }
            mutable.replaceCharacters(in: match.range, with: args[index])
        }
        return mutable as String
    }

    private func updateControls() {
        let busy = isDownloading || isSearching
        searchField.isEnabled = !busy
        let hasQuery = !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        searchButton.isEnabled = !busy && hasQuery
        clearButton.isEnabled = !busy && hasQuery
        downloadButton.isEnabled = !busy && selectedBounds != nil
        mapView.isInteractionEnabled = !isDownloading
        if !isDownloading { cancelButton.isEnabled = true }
    }

    // MARK: - Place search (Nominatim)

    @objc private func performSearch(_ sender: Any?) {
        guard !isDownloading, !isSearching else { return }
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        isSearching = true
        updateControls()
        setStatus(OSMDownloadController.formatMessage(L10n.t("Osm.Download.Searching"), [query]), isError: false)

        var components = URLComponents(string: "https://nominatim.openstreetmap.org/search")
        components?.queryItems = [
            URLQueryItem(name: "format", value: "jsonv2"),
            URLQueryItem(name: "addressdetails", value: "1"),
            URLQueryItem(name: "limit", value: "1"),
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "accept-language", value: LocalizationService.shared.resolvedLanguageId),
        ]
        guard let url = components?.url else {
            isSearching = false
            updateControls()
            return
        }
        var request = URLRequest(url: url)
        request.setValue("WOSM-macOS/\(AppInfo.version) (OpenStreetMap editor)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let task = URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            DispatchQueue.main.async {
                guard let self = self, generation == self.searchGeneration else { return }
                self.searchTask = nil
                self.isSearching = false
                defer { self.updateControls() }
                if let error = error {
                    if (error as NSError).code == NSURLErrorCancelled { return }
                    Logger.error("OSM place search failed", error)
                    self.setStatus(L10n.t("Osm.Download.SearchError"), isError: true)
                    return
                }
                guard let data = data,
                      let list = try? JSONSerialization.jsonObject(with: data, options: []) as? [[String: Any]],
                      let first = list.first,
                      let latText = first["lat"] as? String, let lat = Double(latText),
                      let lonText = first["lon"] as? String, let lon = Double(lonText) else {
                    self.setStatus(OSMDownloadController.formatMessage(L10n.t("Osm.Download.SearchNoResults"), [query]), isError: true)
                    return
                }
                var searchBounds: GeoBounds?
                if let box = first["boundingbox"] as? [String], box.count == 4,
                   let south = Double(box[0]), let north = Double(box[1]), let west = Double(box[2]), let east = Double(box[3]) {
                    let candidate = GeoBounds(minLongitude: west, minLatitude: south, maxLongitude: east, maxLatitude: north)
                    if candidate.isValid { searchBounds = candidate }
                }
                let name = (first["display_name"] as? String) ?? query
                self.mapView.focus(on: GeoPoint(longitude: lon, latitude: lat), bounds: searchBounds)
                self.selectedBounds = nil
                self.setStatus(OSMDownloadController.formatMessage(L10n.t("Osm.Download.SearchResult"), [name]), isError: false)
            }
        }
        searchTask = task
        task.resume()
    }

    @objc private func clearSearch(_ sender: Any?) {
        searchGeneration += 1
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        searchField.stringValue = ""
        updateControls()
        if selectedBounds != nil {
            updateSelectionStatus()
        } else {
            updateSelectionStatus()
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === searchField else { return }
        updateControls()
    }

    /// Developer/CI hooks used by the snapshot harness.
    func debugSetSelection(screenRect rect: NSRect) {
        mapView.debugSetSelection(screenRect: rect)
    }

    func debugSetSelection(_ bounds: GeoBounds) {
        selectedBounds = bounds
        mapView.debugSetSelection(bounds)
        updateSelectionStatus()
        updateControls()
    }

    func debugStartDownload() {
        downloadClicked(nil)
    }

    // MARK: - Map controls

    @objc private func zoomInClicked(_ sender: Any?) { mapView.changeZoom(by: 1, anchor: nil) }
    @objc private func zoomOutClicked(_ sender: Any?) { mapView.changeZoom(by: -1, anchor: nil) }

    @objc private func openAttribution(_ sender: Any?) {
        if let url = URL(string: "https://www.openstreetmap.org/copyright") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Download

    @objc private func downloadClicked(_ sender: Any?) {
        guard let bounds = selectedBounds, !isDownloading else { return }
        switch validateBounds(bounds) {
        case .invalid(let message):
            setStatus(message, isError: true)
            return
        case .ok(let area):
            startDownload(bounds: bounds, area: area)
        case .overpass(let area):
            startDownload(bounds: bounds, area: area)
        }
    }

    private func startDownload(bounds: GeoBounds, area: Double) {
        isDownloading = true
        isCancelingDownload = false
        updateControls()
        cancelButton.isEnabled = true
        progressBar.isHidden = false
        progressBar.startAnimation(nil)

        let query = [bounds.minLongitude, bounds.minLatitude, bounds.maxLongitude, bounds.maxLatitude]
            .map { GeoFormat.number($0, decimals: 7) }.joined(separator: ",")
        let useOverpass = area > OSMDownloadController.maximumDownloadArea
        let standardUrl = URL(string: "https://api.openstreetmap.org/api/0.6/map?bbox=\(query)")
        let overpassUrl = URL(string: "https://overpass-api.de/api/map?bbox=\(query)")
        downloadGeneration += 1
        let generation = downloadGeneration

        if useOverpass {
            setStatus(L10n.t("Osm.Download.Progress.Overpass"), isError: false)
            guard let url = overpassUrl else {
                finishDownload(withError: L10n.t("Osm.Download.Error.Generic"))
                return
            }
            fetch(url: url, generation: generation, isFallback: true, bounds: bounds)
        } else {
            setStatus(L10n.t("Osm.Download.Progress.StandardApi"), isError: false)
            guard let url = standardUrl else {
                finishDownload(withError: L10n.t("Osm.Download.Error.Generic"))
                return
            }
            fetch(url: url, generation: generation, isFallback: false, bounds: bounds)
        }
    }

    private func fetch(url: URL, generation: Int, isFallback: Bool, bounds: GeoBounds) {
        downloadSession?.invalidateAndCancel()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 180
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config)
        downloadSession = session
        var request = URLRequest(url: url)
        request.setValue("WOSM-macOS/\(AppInfo.version) (OpenStreetMap editor)", forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self, generation == self.downloadGeneration else { return }
                self.downloadTask = nil
                if let error = error {
                    let nsError = error as NSError
                    if nsError.code == NSURLErrorCancelled {
                        self.finishDownload(withError: L10n.t("Osm.Download.CanceledRetry"))
                    } else if nsError.code == NSURLErrorTimedOut {
                        self.finishDownload(withError: L10n.t("Osm.Download.Error.Timeout"))
                    } else {
                        Logger.error("OSM download failed", error)
                        self.finishDownload(withError: L10n.t("Osm.Download.Error.Connection"))
                    }
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(status), let data = data {
                    if data.count > 128 * 1024 * 1024 {
                        self.finishDownload(withError: "The downloaded OSM data exceeds the 128 MB limit. Shrink the selected area and try again.")
                        return
                    }
                    self.importDownloadedData(data, bounds: bounds, generation: generation)
                    return
                }
                // Standard API rejected the area (400/413/414): retry through Overpass once.
                if !isFallback, [400, 413, 414].contains(status) {
                    Logger.error("OSM map API rejected the selected bounds; retrying with Overpass")
                    self.setStatus(L10n.t("Osm.Download.Progress.Overpass"), isError: false)
                    let query = [bounds.minLongitude, bounds.minLatitude, bounds.maxLongitude, bounds.maxLatitude]
                        .map { GeoFormat.number($0, decimals: 7) }.joined(separator: ",")
                    if let overpass = URL(string: "https://overpass-api.de/api/map?bbox=\(query)") {
                        self.fetch(url: overpass, generation: generation, isFallback: true, bounds: bounds)
                    } else {
                        self.finishDownload(withError: L10n.t("Osm.Download.Error.FallbackFailed"))
                    }
                    return
                }
                let message: String
                if isFallback, [400, 413, 414].contains(status) {
                    message = L10n.t("Osm.Download.Error.FallbackFailed")
                } else {
                    switch status {
                    case 400: message = L10n.t("Osm.Download.Error.BadRequest")
                    case 429: message = L10n.t("Osm.Download.Error.TooManyRequests")
                    default: message = OSMDownloadController.formatMessage(L10n.t("Osm.Download.Error.HttpStatus"), [String(status)])
                    }
                }
                Logger.error("OSM download failed: HTTP \(status)")
                self.finishDownload(withError: message)
            }
        }
        downloadTask = task
        task.resume()
    }

    private func importDownloadedData(_ data: Data, bounds: GeoBounds, generation: Int) {
        setStatus(L10n.t("Osm.Download.Progress.Importing"), isError: false)
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<MapDocument, Error>
            do {
                let document = try OsmXmlFormat.read(data: data, options: SpatialImportOptions())
                result = .success(document)
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, generation == self.downloadGeneration else { return }
                switch result {
                case .success(let document):
                    let bbox = [bounds.minLongitude, bounds.minLatitude, bounds.maxLongitude, bounds.maxLatitude]
                        .map { GeoFormat.number($0, decimals: 5) }.joined(separator: ",")
                    document.name = "OSM \(bbox).osm"
                    document.sourceFormat = .osmXml
                    document.downloadBounds = bounds
                    document.markClean(compactOsmHistory: true)
                    let accepted = self.onReplaceDocument?(document) ?? false
                    if accepted {
                        self.endDownloading()
                        self.dismissSheet()
                    } else {
                        self.finishDownload(withError: L10n.t("Osm.Download.CanceledRetry"))
                    }
                case .failure(let error):
                    Logger.error("OSM download failed", error)
                    self.finishDownload(withError: (error as? SpatialDataError)?.errorDescription ?? L10n.t("Osm.Download.Error.Generic"))
                }
            }
        }
    }

    private func endDownloading() {
        isDownloading = false
        isCancelingDownload = false
        downloadSession?.invalidateAndCancel()
        downloadSession = nil
        progressBar.stopAnimation(nil)
        progressBar.isHidden = true
        updateControls()
    }

    private func finishDownload(withError message: String) {
        endDownloading()
        setStatus(message, isError: true)
    }

    // MARK: - Cancel / close

    @objc private func cancelClicked(_ sender: Any?) {
        if isDownloading {
            beginCancelDownload()
        } else {
            dismissSheet()
        }
    }

    private func beginCancelDownload() {
        guard isDownloading, !isCancelingDownload else { return }
        isCancelingDownload = true
        cancelButton.isEnabled = false
        setStatus(L10n.t("Osm.Download.Canceling"), isError: false)
        downloadTask?.cancel()
        downloadSession?.invalidateAndCancel()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isDownloading {
            beginCancelDownload()
            return false
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        cleanup()
    }

    private func dismissSheet() {
        guard let window = window else { return }
        cleanup()
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window.orderOut(nil)
        }
    }

    private func cleanup() {
        downloadGeneration += 1
        searchGeneration += 1
        downloadTask?.cancel()
        searchTask?.cancel()
        downloadSession?.invalidateAndCancel()
        downloadSession = nil
        mapView.shutdown()
        if !didNotifyClosed {
            didNotifyClosed = true
            onClosed?()
        }
    }
}

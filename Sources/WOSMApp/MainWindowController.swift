import AppKit
import WOSMCore

/// Main application window: toolbar, map canvas, right panel and status bar, plus all menu actions.
final class MainWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate {
    var settings: AppSettings
    let session = EditorSession()

    private var canvas: MapCanvasView!
    private var panel: RightPanelView!
    private var splitView: NSSplitView!
    private var toolbarView: ThemedView!
    private var statusView: ThemedView!
    private var coordLabel: NSTextField!
    private var messageLabel: NSTextField!
    private var rightStatusLabel: NSTextField!
    private var toolButtons: [EditorMode: NSButton] = [:]
    private var isRightPanelVisible = true
    private var keyCommandBuffer = ""
    private var tileServiceCache: [String: TileService] = [:]
    private var downloadController: OSMDownloadController?
    private var settingsController: SettingsWindowController?
    private var helpController: HelpWindowController?
    private var validatorController: DataValidatorWindowController?
    private var presetBrowserController: PresetBrowserWindowController?
    private var currentHoverGeo: GeoPoint?

    init(settings: AppSettings) {
        self.settings = settings
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.title = AppInfo.name
        window.minSize = NSSize(width: 900, height: 560)
        window.backgroundColor = ThemeUI.window
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.setFrameAutosaveName("WOSMMainWindow")
        isRightPanelVisible = settings.workbenchLayout.isRightPanelVisible
        buildUI()
        wireSession()
        applySettingsToCanvas()
        syncDataLayerEntry()
        window.makeFirstResponder(canvas)
        updateWindowTitle()
        showStatus("Ready — open a map file (⌘O) or add an imagery layer.")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - UI construction

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.window
        window.contentView = root

        toolbarView = ThemedView()
        toolbarView.background = ThemeUI.surface
        toolbarView.drawsBottomBorder = true
        toolbarView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(toolbarView)

        canvas = MapCanvasView(session: session)
        canvas.controller = self
        canvas.onCursorGeo = { [weak self] geo in self?.updateCoordinateLabel(geo) }

        panel = RightPanelView(session: session, settings: settings)
        panel.onLayersChanged = { [weak self] in self?.layersDidChange() }
        panel.onSessionSelectionChanged = { [weak self] in self?.canvas.needsDisplay = true; self?.updateStatusSummary() }
        panel.onStatus = { [weak self] message in self?.showStatus(message) }

        splitView = NSSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = self
        splitView.translatesAutoresizingMaskIntoConstraints = false
        splitView.addArrangedSubview(canvas)
        splitView.addArrangedSubview(panel.root)
        root.addSubview(splitView)

        statusView = ThemedView()
        statusView.background = ThemeUI.surface
        statusView.drawsTopBorder = true
        statusView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(statusView)

        coordLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
        coordLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        coordLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        messageLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rightStatusLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
        rightStatusLabel.alignment = .right
        rightStatusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let statusStack = NSStackView(views: [coordLabel, messageLabel, rightStatusLabel])
        statusStack.orientation = .horizontal
        statusStack.spacing = 12
        statusStack.distribution = .fill
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusView.addSubview(statusStack)

        NSLayoutConstraint.activate([
            toolbarView.topAnchor.constraint(equalTo: root.topAnchor),
            toolbarView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbarView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbarView.heightAnchor.constraint(equalToConstant: 42),
            splitView.topAnchor.constraint(equalTo: toolbarView.bottomAnchor),
            splitView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: statusView.topAnchor),
            statusView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusView.heightAnchor.constraint(equalToConstant: 26),
            statusStack.leadingAnchor.constraint(equalTo: statusView.leadingAnchor, constant: 10),
            statusStack.trailingAnchor.constraint(equalTo: statusView.trailingAnchor, constant: -10),
            statusStack.centerYAnchor.constraint(equalTo: statusView.centerYAnchor),
            coordLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 190),
            rightStatusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 170),
            canvas.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
            panel.root.widthAnchor.constraint(greaterThanOrEqualToConstant: 280),
            panel.root.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
        ])

        buildToolbar()
        panel.root.isHidden = !isRightPanelVisible
        let panelWidth = CGFloat(settings.workbenchLayout.rightPanelWidth)
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let sv = self.splitView else { return }
            let position = sv.bounds.width - (self.isRightPanelVisible ? panelWidth : 0)
            sv.setPosition(max(320, position), ofDividerAt: 0)
        }
    }

    private func buildToolbar() {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 3
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        toolbarView.addSubview(stack)

        func button(_ title: String, _ tooltip: String, _ action: Selector, toggle: Bool = false) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .texturedRounded
            b.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            b.toolTip = tooltip
            b.translatesAutoresizingMaskIntoConstraints = false
            b.setContentHuggingPriority(.required, for: .horizontal)
            if toggle {
                b.setButtonType(.pushOnPushOff)
            }
            return b
        }
        func separator() -> NSView {
            let view = NSView()
            view.wantsLayer = true
            view.layer?.backgroundColor = ThemeUI.border.cgColor
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([view.widthAnchor.constraint(equalToConstant: 1), view.heightAnchor.constraint(equalToConstant: 22)])
            return view
        }

        stack.addArrangedSubview(button("Open", L10n.t("Main.Tooltip.Import"), #selector(openDocument(_:))))
        stack.addArrangedSubview(button("Save", L10n.t("Main.Tooltip.SaveMap"), #selector(saveDocument(_:))))
        stack.addArrangedSubview(separator())
        stack.addArrangedSubview(button("Undo", L10n.t("Main.Menu.Undo"), #selector(undo(_:))))
        stack.addArrangedSubview(button("Redo", L10n.t("Main.Menu.Redo"), #selector(redo(_:))))
        stack.addArrangedSubview(separator())
        let select = button("Select", "Select (S)", #selector(selectTool(_:)), toggle: true)
        let box = button("Box", "Box select (V)", #selector(boxSelectTool(_:)), toggle: true)
        let line = button("Line", "Draw line (A, double-click/Enter to finish)", #selector(drawLineTool(_:)), toggle: true)
        let area = button("Area", "Draw area (closes on first vertex or Enter)", #selector(drawAreaTool(_:)), toggle: true)
        let point = button("Point", "Add point", #selector(addPointTool(_:)), toggle: true)
        let move = button("Move", "Move mode (M) — or drag a selected feature", #selector(moveTool(_:)), toggle: true)
        let rotate = button("Rotate", "Rotate mode (R) — drag around selection", #selector(rotateTool(_:)), toggle: true)
        toolButtons[.select] = select
        toolButtons[.boxSelect] = box
        toolButtons[.drawLine] = line
        toolButtons[.drawArea] = area
        toolButtons[.addPoint] = point
        toolButtons[.move] = move
        toolButtons[.rotate] = rotate
        for b in [select, box, line, area, point, move, rotate] { stack.addArrangedSubview(b) }
        stack.addArrangedSubview(separator())
        stack.addArrangedSubview(button("Delete", L10n.t("Main.Menu.DeleteSelected"), #selector(deleteSelection(_:))))
        stack.addArrangedSubview(separator())
        stack.addArrangedSubview(button("⤢-", "Zoom out (-)", #selector(zoomOut(_:))))
        stack.addArrangedSubview(button("⤢+", "Zoom in (+)", #selector(zoomIn(_:))))
        stack.addArrangedSubview(button("Fit", L10n.t("Main.Menu.FitData"), #selector(fitToData(_:))))
        stack.addArrangedSubview(separator())
        stack.addArrangedSubview(button("OSM ⭳", L10n.t("Osm.Download.Title"), #selector(showDownloadDialog(_:))))
        stack.addArrangedSubview(button("⚙", L10n.t("Common.Settings"), #selector(openSettings(_:))))
        select.state = .on

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: toolbarView.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: toolbarView.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: toolbarView.bottomAnchor, constant: -4),
        ])
    }

    private func wireSession() {
        session.onChange = { [weak self] in self?.sessionDidChange() }
        session.onStatus = { [weak self] message in self?.showStatus(message) }
    }

    // MARK: - Settings → canvas / tiles

    private func applySettingsToCanvas() {
        canvas.maxZoom = settings.mapMaxZoom
        canvas.displayTransform = MapDisplayTransform.createOrIdentity(MapDisplayAlignmentOptions(
            projectionId: settings.displayAlignmentProjectionId,
            customProjectionWkt: settings.customDisplayAlignmentProjectionWkt,
            offsetX: settings.displayAlignmentOffsetX,
            offsetY: settings.displayAlignmentOffsetY))
        canvas.darkAppearance = ThemeService.shared.effectiveThemeId == "dark"
        rebuildTileServices()
        let dataEntry = settings.imageLayers.first(where: { $0.kind == .data })
        canvas.dataLayerVisible = dataEntry?.isVisible ?? true
        canvas.dataLayerOpacity = dataEntry?.opacity ?? 1.0
    }

    private func tileSignature(for layer: MapImageLayer) -> String {
        let token = settings.getSourceForLayer(layer)?.accessToken ?? ""
        return layer.source + "|" + layer.sourceName + "|" + token
    }

    private func rebuildTileServices() {
        for layer in settings.imageLayers where layer.kind == .raster && !layer.isReferenceImage {
            guard let preset = settings.getSourceForLayer(layer) else {
                canvas.setTileService(nil, forLayerId: layer.id, signature: tileSignature(for: layer))
                continue
            }
            let signature = tileSignature(for: layer)
            let cacheKey = layer.id + "|" + signature
            let service: TileService
            if let cached = tileServiceCache[cacheKey] {
                service = cached
            } else {
                do {
                    let source = try TileSource(preset: preset)
                    let created = TileService(source: source, accessToken: preset.accessToken)
                    tileServiceCache[cacheKey] = created
                    service = created
                } catch {
                    showStatus("Imagery source '\(preset.name)' is not usable: \(error.localizedDescription)")
                    canvas.setTileService(nil, forLayerId: layer.id, signature: signature)
                    continue
                }
            }
            canvas.setTileService(service, forLayerId: layer.id, signature: signature)
        }
    }

    func tileService(for layer: MapImageLayer) -> TileService? {
        canvas.tileService(forLayerId: layer.id, signature: tileSignature(for: layer))
    }

    func visibleRasterLayers() -> [MapImageLayer] {
        settings.imageLayers.filter { $0.kind == .raster && !$0.isReferenceImage && $0.isVisible }
    }

    private func layersDidChange() {
        canvas.dataLayerVisible = settings.imageLayers.first(where: { $0.kind == .data })?.isVisible ?? true
        canvas.dataLayerOpacity = settings.imageLayers.first(where: { $0.kind == .data })?.opacity ?? 1.0
        rebuildTileServices()
        AppSettingsService.save(settings)
        canvas.needsDisplay = true
    }

    /// Keeps a single `Kind == .data` entry in `settings.imageLayers` in sync with the document.
    private func syncDataLayerEntry() {
        let dataEntries = settings.imageLayers.filter { $0.kind == .data }
        let entry: MapImageLayer
        if let first = dataEntries.first {
            entry = first
            for extra in dataEntries.dropFirst() { settings.imageLayers.removeAll { $0 === extra } }
        } else {
            entry = MapImageLayer(name: session.document.name, isVisible: true, isPrimary: true, kind: .data, opacity: 1.0, dataPath: session.document.sourcePath ?? "")
            settings.imageLayers.append(entry)
        }
        entry.name = session.document.name
        entry.dataPath = session.document.sourcePath ?? ""
        for layer in settings.imageLayers { layer.isPrimary = (layer === entry) }
        settings.activeLayerId = entry.id
        canvas.dataLayerVisible = entry.isVisible
        canvas.dataLayerOpacity = entry.opacity
        for docLayer in session.document.dataLayers { docLayer.isVisible = entry.isVisible }
    }

    // MARK: - Session notifications

    private func sessionDidChange() {
        panel.reloadFeatures()
        panel.reloadTags()
        canvas.needsDisplay = true
        updateWindowTitle()
        updateStatusSummary()
    }

    func canvasViewportDidChange() {
        updateStatusSummary()
    }

    func canvasGeometryDidChange() {
        panel.reloadFeatures()
        panel.reloadTags()
        updateWindowTitle()
        updateStatusSummary()
    }

    func canvasStatusChanged() {
        updateStatusSummary()
    }

    func selectionDidChangeExternally() {
        panel.reloadFeatures()
        panel.reloadTags()
        updateStatusSummary()
    }

    private func updateWindowTitle() {
        let name = session.document.name
        window?.title = "\(name)\(session.isDirty ? " •" : "") — \(AppInfo.name)"
        window?.isDocumentEdited = session.isDirty
    }

    private func updateStatusSummary() {
        let selected = session.selectedFeatures
        var parts: [String] = ["z\(canvas.zoom)"]
        parts.append("\(session.activeLayer.features.count) features")
        if !selected.isEmpty {
            var length = 0.0
            var area = 0.0
            for feature in selected {
                switch feature.geometryType {
                case .lineString: length += feature.parts.reduce(0) { $0 + GeoMeasurement.lengthMeters($1) }
                case .polygon:
                    for part in feature.parts { length += GeoMeasurement.lengthMeters(part) }
                    if let outer = feature.parts.first, outer.count >= 3 {
                        var total = GeoMeasurement.areaSquareMeters(outer)
                        for hole in feature.parts.dropFirst() { total -= GeoMeasurement.areaSquareMeters(hole) }
                        area += max(0, total)
                    }
                default: break
                }
            }
            if area > 0 { parts.append("area \(GeoMeasurement.formatArea(area))") }
            if length > 0 { parts.append("length \(GeoMeasurement.formatLength(length))") }
            parts.append("\(selected.count) selected")
        }
        if !keyCommandBuffer.isEmpty { parts.append("command \(keyCommandBuffer)") }
        rightStatusLabel.stringValue = parts.joined(separator: " · ")
    }

    private func showStatus(_ message: String) {
        messageLabel.stringValue = message
    }

    private func updateCoordinateLabel(_ geo: GeoPoint?) {
        currentHoverGeo = geo
        if let geo = geo, geo.isValid {
            coordLabel.stringValue = CoordinateDisplayFormatter.format(geo)
        } else {
            coordLabel.stringValue = ""
        }
    }

    private func setMode(_ mode: EditorMode) {
        canvas.mode = mode
        for (candidate, button) in toolButtons {
            button.state = candidate == mode ? .on : .off
        }
        canvas.needsDisplay = true
        window?.makeFirstResponder(canvas)
    }

    // MARK: - Menu actions: File

    @objc func newDocument(_ sender: Any?) {
        confirmDiscardIfNeeded { [weak self] in
            guard let self = self else { return }
            self.session.setDocument(MapDocument())
            self.session.document.name = "Untitled map"
            self.syncDataLayerEntry()
            self.canvas.centerLat = 20
            self.canvas.centerLon = 0
            self.canvas.zoom = 2
            self.canvas.needsDisplay = true
            self.panel.refreshAll()
            self.updateWindowTitle()
            self.showStatus("New map")
        }
    }

    private func confirmDiscardIfNeeded(_ proceed: @escaping () -> Void) {
        guard session.isDirty, let window = window else {
            proceed()
            return
        }
        Alerts.confirm(on: window, title: L10n.t("Main.Confirm.DiscardTitle") == "Main.Confirm.DiscardTitle" ? "Discard unsaved changes?" : L10n.t("Main.Confirm.DiscardTitle"),
                       message: "The current map has unsaved changes.", confirmTitle: "Discard", destructive: true) { confirmed in
            if confirmed { proceed() }
        }
    }

    @objc func openDocument(_ sender: Any?) {
        confirmDiscardIfNeeded { [weak self] in
            guard let self = self, let window = self.window else { return }
            let openPanel = NSOpenPanel()
            openPanel.allowedFileTypes = SpatialDataService.openFileExtensions
            openPanel.allowsMultipleSelection = false
            openPanel.canChooseDirectories = false
            openPanel.message = L10n.t("Main.Menu.Open")
            openPanel.beginSheetModal(for: window) { response in
                guard response == .OK, let url = openPanel.url else { return }
                self.openFile(path: url.path)
            }
        }
    }

    func openFile(path: String) {
        var options = SpatialImportOptions()
        options.sourceProjectionId = settings.defaultImportProjectionId
        options.customProjectionWkt = settings.customImportProjectionWkt
        showStatus("Importing \(URL(fileURLWithPath: path).lastPathComponent)…")
        SpatialDataService.importDocument(path: path, options: options, progress: { [weak self] progress in
            DispatchQueue.main.async {
                self?.showStatus("Importing: \(progress.stage) — \(progress.featuresRead) features")
            }
        }, completion: { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let document):
                self.adoptDocument(document)
                self.showStatus("Imported \(document.features.count) features from \(document.name)")
            case .failure(let error):
                self.showStatus("Import failed")
                Alerts.showError(on: self.window, title: "Import failed", message: error.localizedDescription)
            }
        })
    }

    private func adoptDocument(_ document: MapDocument) {
        session.setDocument(document)
        syncDataLayerEntry()
        canvas.mode = .select
        setMode(.select)
        panel.refreshAll()
        let bounds = document.bounds
        if bounds.isValid {
            canvas.fit(to: bounds)
        }
        canvas.needsDisplay = true
        updateWindowTitle()
        updateStatusSummary()
    }

    @objc func saveDocument(_ sender: Any?) {
        if let path = session.document.sourcePath, !path.isEmpty {
            performSave(to: path)
        } else {
            saveDocumentAs(sender)
        }
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        guard let window = window else { return }
        let savePanel = NSSavePanel()
        savePanel.allowedFileTypes = SpatialDataService.saveFileExtensions
        savePanel.nameFieldStringValue = suggestedFileName()
        savePanel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = savePanel.url else { return }
            self?.performSave(to: url.path)
        }
    }

    private func suggestedFileName() -> String {
        let name = session.document.name
        if !name.isEmpty, SpatialDataService.detectFormat(name) != nil { return name }
        let base = name.isEmpty ? "map" : name
        switch session.document.sourceFormat {
        case .osmXml: return base + ".osm"
        case .gpx: return base + ".gpx"
        case .kml: return base + ".kml"
        case .gml: return base + ".gml"
        default: return base + ".geojson"
        }
    }

    private func performSave(to path: String) {
        let snapshot = session.document.createSnapshot()
        let backup = settings.keepBackupFileOnSave
        showStatus("Saving…")
        SpatialDataService.save(document: snapshot, to: path, backup: backup) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success:
                let url = URL(fileURLWithPath: path)
                self.session.document.sourcePath = path
                self.session.document.sourceFormat = SpatialDataService.detectFormat(path)
                self.session.document.name = url.lastPathComponent
                self.session.document.markSaved()
                self.session.commandStack.clear()
                self.syncDataLayerEntry()
                self.panel.refreshAll()
                self.canvas.needsDisplay = true
                self.updateWindowTitle()
                self.showStatus("Saved \(path)")
                if self.settings.notifyOnEverySave {
                    self.showStatus(L10n.f("Notification.Saved.Title") == "Notification.Saved.Title" ? "Saved \(url.lastPathComponent)" : "Saved")
                }
            case .failure(let error):
                self.showStatus("Save failed")
                Alerts.showError(on: self.window, title: "Save failed", message: error.localizedDescription)
            }
        }
    }

    @objc func exportGpx(_ sender: Any?) {
        guard let window = window else { return }
        let savePanel = NSSavePanel()
        savePanel.allowedFileTypes = ["gpx"]
        let base = (session.document.name as NSString).deletingPathExtension
        savePanel.nameFieldStringValue = (base.isEmpty ? "map" : base) + ".gpx"
        savePanel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = savePanel.url, let self = self else { return }
            let snapshot = self.session.document.createSnapshot()
            SpatialDataService.save(document: snapshot, to: url.path) { result in
                switch result {
                case .success: self.showStatus("Exported \(url.lastPathComponent)")
                case .failure(let error): Alerts.showError(on: self.window, title: "Export failed", message: error.localizedDescription)
                }
            }
        }
    }

    @objc func showDownloadDialog(_ sender: Any?) {
        guard downloadController == nil, let window = window else { return }
        let controller = OSMDownloadController(bounds: canvas.visibleGeoBounds)
        downloadController = controller
        controller.onCancel = { [weak self] in
            guard let self = self else { return }
            self.window?.endSheet(controller.window!)
            self.downloadController = nil
        }
        controller.onDownload = { [weak self] bounds in
            guard let self = self else { return }
            self.window?.endSheet(controller.window!)
            self.downloadController = nil
            self.startOsmDownload(bounds)
        }
        window.beginSheet(controller.window!, completionHandler: nil)
    }

    private func startOsmDownload(_ bounds: GeoBounds) {
        guard bounds.isValid else {
            Alerts.showError(on: window, title: L10n.t("Osm.Download.Title"), message: "The selected bounding box is invalid.")
            return
        }
        let width = bounds.maxLongitude - bounds.minLongitude
        let height = bounds.maxLatitude - bounds.minLatitude
        if width * height > 0.25 {
            Alerts.showError(on: window, title: L10n.t("Osm.Download.Title"), message: "The selected area is too large (maximum 0.25 square degrees). Zoom in and try again.")
            return
        }
        let bbox = "\(GeoFormat.number(bounds.minLongitude)),\(GeoFormat.number(bounds.minLatitude)),\(GeoFormat.number(bounds.maxLongitude)),\(GeoFormat.number(bounds.maxLatitude))"
        guard let url = URL(string: "https://api.openstreetmap.org/api/0.6/map?bbox=\(bbox)") else { return }
        showStatus("Downloading OSM data…")
        var request = URLRequest(url: url)
        request.setValue("WOSM-macOS/\(AppInfo.version) (OpenStreetMap editor)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 120
        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error {
                    self.showStatus("OSM download failed")
                    Alerts.showError(on: self.window, title: L10n.t("Osm.Download.Title"), message: error.localizedDescription)
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200, let data = data else {
                    let message: String
                    switch status {
                    case 400: message = "The OSM server rejected this area. Shrink the selected area and try again."
                    case 429: message = "The OSM server received too many requests. Try again later."
                    default: message = "The OSM server returned HTTP \(status). Try again later."
                    }
                    self.showStatus("OSM download failed")
                    Alerts.showError(on: self.window, title: L10n.t("Osm.Download.Title"), message: message)
                    return
                }
                do {
                    let document = try OsmXmlFormat.read(data: data, options: SpatialImportOptions())
                    document.name = "OSM \(bbox).osm"
                    document.sourceFormat = .osmXml
                    document.downloadBounds = bounds
                    document.markClean(compactOsmHistory: true)
                    self.confirmDiscardIfNeeded {
                        self.adoptDocument(document)
                        self.canvas.fit(to: bounds)
                        self.showStatus("Downloaded \(document.features.count) features")
                    }
                } catch {
                    Alerts.showError(on: self.window, title: L10n.t("Osm.Download.Title"), message: error.localizedDescription)
                }
            }
        }
        task.resume()
    }

    // MARK: - Menu actions: Edit

    @objc func undo(_ sender: Any?) {
        if session.isDrafting { session.removeLastDraftPoint(); return }
        if !session.undo() { showStatus("Nothing to undo") }
    }

    @objc func redo(_ sender: Any?) {
        if !session.redo() { showStatus("Nothing to redo") }
    }

    @objc func copyFeatures(_ sender: Any?) { session.copySelected() }
    @objc func cutFeatures(_ sender: Any?) { session.cutSelected() }
    @objc func pasteFeatures(_ sender: Any?) { session.pasteFeatures() }
    @objc func pasteTags(_ sender: Any?) { session.pasteTagsToSelection() }
    @objc func duplicateFeatures(_ sender: Any?) { session.duplicateSelected() }
    @objc func deleteSelection(_ sender: Any?) {
        if canvas.deleteHoveredVertex() { return }
        if session.isDrafting { session.removeLastDraftPoint(); return }
        session.deleteSelected()
    }
    @objc func hideSelected(_ sender: Any?) { session.hideSelected() }
    @objc func showAllFeaturesAction(_ sender: Any?) { session.showAllFeatures() }
    @objc func selectAllFeatures(_ sender: Any?) { session.selectAll() }

    // MARK: - Menu actions: View

    @objc func zoomIn(_ sender: Any?) { canvas.zoomIn() }
    @objc func zoomOut(_ sender: Any?) { canvas.zoomOut() }

    @objc func fitToData(_ sender: Any?) {
        let bounds = session.document.bounds
        if bounds.isValid {
            canvas.fit(to: bounds)
        } else {
            showStatus("No map data to fit")
        }
    }

    @objc func toggleRightPanel(_ sender: Any?) {
        isRightPanelVisible.toggle()
        panel.root.isHidden = !isRightPanelVisible
        settings.workbenchLayout.isRightPanelVisible = isRightPanelVisible
        if isRightPanelVisible {
            let width = CGFloat(settings.workbenchLayout.rightPanelWidth)
            splitView.setPosition(max(320, splitView.bounds.width - width), ofDividerAt: 0)
        }
        canvas.needsDisplay = true
    }

    @objc func rotateImageryOrder(_ sender: Any?) {
        if AppSettingsService.rotateRasterLayerOrder(settings) {
            AppSettingsService.save(settings)
            panel.reloadLayers()
            canvas.needsDisplay = true
            showStatus("Imagery layer order rotated")
        }
    }

    // MARK: - Tools

    @objc func selectTool(_ sender: Any?) { setMode(.select) }
    @objc func boxSelectTool(_ sender: Any?) { setMode(.boxSelect) }
    @objc func drawLineTool(_ sender: Any?) { setMode(.drawLine); showStatus("Draw line: click to add vertices, double-click or Enter to finish, Esc cancels.") }
    @objc func drawAreaTool(_ sender: Any?) { setMode(.drawArea); showStatus("Draw area: click around the outline; click the first vertex or press Enter to close.") }
    @objc func addPointTool(_ sender: Any?) { setMode(.addPoint); showStatus("Add point: click on the map to place a node.") }
    @objc func moveTool(_ sender: Any?) { setMode(.move); showStatus("Move mode: drag selected features to move them.") }
    @objc func rotateTool(_ sender: Any?) { setMode(.rotate); showStatus("Rotate mode: select features, then drag around them to rotate.") }

    @objc func orthogonalize(_ sender: Any?) { session.orthogonalizeSelected(); showStatus("Orthogonalized selection") }
    @objc func alignCircle(_ sender: Any?) { session.alignSelectedInCircle(); showStatus("Aligned vertices in circle") }
    @objc func alignLine(_ sender: Any?) { session.alignSelectedInLine(); showStatus("Aligned vertices in line") }
    @objc func distribute(_ sender: Any?) { session.distributeSelected(); showStatus("Distributed vertices") }
    @objc func mirror(_ sender: Any?) { session.mirrorSelectedEastWest(); showStatus("Mirrored selection") }
    @objc func createCircle(_ sender: Any?) {
        if session.createCircleFromSelection() != nil { showStatus("Created circle") } else { showStatus("Select two or more vertices to define the circle diameter") }
    }
    @objc func simplify(_ sender: Any?) { session.simplifySelected(); showStatus("Simplified selection") }
    @objc func reverseLines(_ sender: Any?) { session.reverseSelected(); showStatus("Reversed selection") }

    // MARK: - Settings / Help

    @objc func openSettings(_ sender: Any?) {
        guard settingsController == nil, let window = window else { return }
        let controller = SettingsWindowController(settings: settings.clone())
        settingsController = controller
        controller.onApply = { [weak self] updated in
            guard let self = self else { return }
            self.window?.endSheet(controller.window!)
            self.settingsController = nil
            self.applyUpdatedSettings(updated)
        }
        controller.onCancel = { [weak self] in
            guard let self = self else { return }
            self.window?.endSheet(controller.window!)
            self.settingsController = nil
        }
        window.beginSheet(controller.window!, completionHandler: nil)
    }

    private func applyUpdatedSettings(_ updated: AppSettings) {
        // Keep runtime-only data layer bookkeeping consistent with the edited values.
        settings = updated
        AppSettingsService.ensureDefaults(settings)
        LocalizationService.shared.applyLanguage(settings.languageId)
        ThemeService.shared.applyTheme(settings.themeId)
        let saved = AppSettingsService.saveReturningError(settings)
        if let error = saved {
            Alerts.showError(on: window, title: L10n.t("Common.Error"), message: error.localizedDescription)
        }
        applySettingsToCanvas()
        syncDataLayerEntry()
        applyThemeToUI()
        panel.refreshAll()
        canvas.clearTileCaches()
        updateWindowTitle()
        updateStatusSummary()
        showStatus("Settings saved")
    }

    private func applyThemeToUI() {
        window?.backgroundColor = ThemeUI.window
        (window?.contentView as? ThemedView)?.background = ThemeUI.window
        (window?.contentView as? ThemedView)?.needsDisplay = true
        toolbarView.background = ThemeUI.surface
        toolbarView.needsDisplay = true
        statusView.background = ThemeUI.surface
        statusView.needsDisplay = true
        coordLabel.textColor = ThemeUI.mutedText
        messageLabel.textColor = ThemeUI.mutedText
        rightStatusLabel.textColor = ThemeUI.mutedText
        panel.root.background = ThemeUI.surface
        panel.root.needsDisplay = true
        canvas.needsDisplay = true
    }

    @objc func showAbout(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "\(AppInfo.name) \(AppInfo.version)"
        alert.informativeText = "OpenStreetMap editor for macOS — a native port of WPF OpenStreetMap Editor.\n\nGNU General Public License v3.0.\nImagery: OpenStreetMap contributors (ODbL), Esri, Mapbox, OpenAerialMap, OpenTopoMap."
        alert.addButton(withTitle: L10n.t("Common.Close"))
        if let window = window {
            alert.beginSheetModal(for: window, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }

    @objc func showPresetBrowser(_ sender: Any?) {
        if presetBrowserController == nil {
            presetBrowserController = PresetBrowserWindowController(session: session)
        }
        presetBrowserController?.showWindow(nil)
        presetBrowserController?.window?.makeKeyAndOrderFront(nil)
    }

    @objc func showDataValidator(_ sender: Any?) {
        if validatorController == nil {
            let controller = DataValidatorWindowController(session: session)
            controller.onSelectFeature = { [weak self] featureId in self?.selectAndZoom(toFeatureId: featureId) }
            validatorController = controller
        }
        validatorController?.reload()
        validatorController?.showWindow(nil)
        validatorController?.window?.makeKeyAndOrderFront(nil)
    }

    /// Selects a feature by document id and centers the map on it.
    func selectAndZoom(toFeatureId id: String) {
        guard let feature = session.activeLayer.features.first(where: { $0.id == id }) else { return }
        session.select(feature, additive: false)
        let bounds = feature.bounds
        if bounds.isValid {
            let center = bounds.center
            canvas.centerLat = center.latitude
            canvas.centerLon = center.longitude
            canvas.needsDisplay = true
            canvas.zoom = max(canvas.zoom, 16)
            canvas.needsDisplay = true
            canvasViewportDidChange()
        }
        window?.makeFirstResponder(canvas)
    }

    @objc func showHelp(_ sender: Any?) {
        if helpController == nil { helpController = HelpWindowController() }
        helpController?.showWindow(nil)
        helpController?.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Canvas keyboard handling

    func handleCanvasKey(_ event: NSEvent, canvas: MapCanvasView) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) || flags.contains(.option) { return false }
        let shift = flags.contains(.shift)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let keyCode = event.keyCode

        switch keyCode {
        case 53: // Escape
            if !keyCommandBuffer.isEmpty {
                keyCommandBuffer = ""
                updateStatusSummary()
                return true
            }
            if session.isDrafting {
                session.cancelDraft()
                canvas.needsDisplay = true
                return true
            }
            setMode(.select)
            return true
        case 36: // Return
            if !keyCommandBuffer.isEmpty {
                applyKeyboardCommand(keyCommandBuffer)
                keyCommandBuffer = ""
                updateStatusSummary()
                return true
            }
            if session.isDrafting {
                session.finishDraft(area: canvas.mode == .drawArea)
                updateStatusSummary()
                return true
            }
            return false
        case 51, 117: // Delete / Forward delete
            if !keyCommandBuffer.isEmpty {
                keyCommandBuffer.removeLast()
                updateStatusSummary()
                return true
            }
            if session.isDrafting {
                session.removeLastDraftPoint()
                return true
            }
            if !canvas.deleteHoveredVertex() {
                session.deleteSelected()
            }
            return true
        case 122: // F1
            showHelp(nil)
            return true
        case 115, 116: // Home, Page Up
            canvas.zoomIn()
            return true
        case 119, 121: // End, Page Down
            canvas.zoomOut()
            return true
        case 114: // Help/Insert key
            addPointAtCenter()
            return true
        default:
            break
        }

        // Typed edit commands (r20, mx10, mx10y-5, ...).
        if !keyCommandBuffer.isEmpty {
            let allowed = "0123456789.-xysd "
            if chars.count == 1, allowed.contains(chars) {
                keyCommandBuffer += chars
                updateStatusSummary()
                return true
            }
            if chars.count == 1, chars == "m" || chars == "e" || chars == "r" {
                applyKeyboardCommand(keyCommandBuffer)
                keyCommandBuffer = ""
                updateStatusSummary()
                return true
            }
            keyCommandBuffer = ""
        }
        if let ch = chars.first, chars.count == 1, "0123456789".contains(ch) {
            keyCommandBuffer = chars
            updateStatusSummary()
            return true
        }

        switch chars {
        case "s": setMode(.select); return true
        case "v": setMode(.boxSelect); return true
        case "a":
            keyCommandBuffer = "a"
            setMode(.drawLine)
            updateStatusSummary()
            return true
        case "r":
            keyCommandBuffer = "r"
            setMode(.rotate)
            updateStatusSummary()
            return true
        case "m":
            keyCommandBuffer = "m"
            setMode(.move)
            updateStatusSummary()
            return true
        case "e":
            keyCommandBuffer = "e"
            updateStatusSummary()
            return true
        case "q": session.orthogonalizeSelected(); return true
        case "o": shift ? createCircle(nil) : alignCircle(nil); return true
        case "l": alignLine(nil); return true
        case "b" where shift: distribute(nil); return true
        case "m" where shift: mirror(nil); return true
        case "h": session.hideSelected(); return true
        case "+", "=": canvas.zoomIn(); return true
        case "-", "_": canvas.zoomOut(); return true
        case "`": rotateImageryOrder(nil); return true
        case "w":
            showStatus("Wand / quick-select tools are not implemented in this build")
            return true
        case "p", "c", "j":
            showStatus("Topology tool '\(chars.uppercased())' is not implemented in this build")
            return true
        case "w" where shift: return true
        default:
            return false
        }
    }

    private func addPointAtCenter() {
        let center = GeoPoint(longitude: canvas.centerLon, latitude: canvas.centerLat)
        let docCenter = canvas.displayTransform.displayToDocument(center)
        session.addPointFeature(at: docCenter)
        showStatus("Added point at map center")
    }

    /// Applies a typed command: `r<deg>` rotate, `mx<n>y<n>` move (decimetres), `ex/ey/es` extrude.
    private func applyKeyboardCommand(_ raw: String) {
        let text = raw.lowercased().replacingOccurrences(of: " ", with: "")
        guard !text.isEmpty else { return }
        if text == "a" {
            if session.isDrafting { session.finishDraft(area: canvas.mode == .drawArea) }
            return
        }
        if text == "r" {
            // Double-tap R: nothing pending; rotation is interactive via drag in rotate mode.
            return
        }
        if text.hasPrefix("r"), let degrees = Double(text.dropFirst()) {
            session.rotateSelected(degrees: degrees)
            showStatus("Rotated selection by \(degrees)°")
            return
        }
        if text.hasPrefix("m") {
            // m [x<n>] [y<n>] in decimetres (e.g. mx10, mx10y-5).
            let regex = try? NSRegularExpression(pattern: "^m(?:x(-?[0-9.]+))?(?:y(-?[0-9.]+))?$")
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            guard let match = regex?.firstMatch(in: text, options: [], range: range) else { return }
            func group(_ index: Int) -> Double {
                guard match.range(at: index).location != NSNotFound, let r = Range(match.range(at: index), in: text) else { return 0 }
                return Double(text[r]) ?? 0
            }
            let eastMeters = group(1) / 10.0
            let northMeters = group(2) / 10.0
            if eastMeters == 0 && northMeters == 0 { return }
            let points = session.selectedFeatures.flatMap { $0.points }
            guard !points.isEmpty else { return }
            let center = GeoBounds.from(points: points).center
            let frame = LocalMetricFrame.create(origin: center)
            let local = frame.project(center)
            let target = frame.unproject(LocalPoint(x: local.x + eastMeters, y: local.y + northMeters))
            session.translateSelected(dLon: target.longitude - center.longitude, dLat: target.latitude - center.latitude)
            showStatus("Moved selection")
            return
        }
        if text.hasPrefix("es") || text.hasPrefix("ex") || text.hasPrefix("ey") {
            showStatus("Extrude commands are not implemented in this build")
            return
        }
    }

    /// One-line description of window/view visibility state, used by the WOSM_DIAG hook.
    func diagnosticsSummary() -> String {
        guard let window = window, let root = window.contentView else { return "no window" }
        let screen = window.screen?.visibleFrame ?? .zero
        var parts: [String] = []
        parts.append("bundle=\(Bundle.main.bundleIdentifier ?? "nil")")
        parts.append("active=\(NSApp.isActive) key=\(window.isKeyWindow) visible=\(window.isVisible) occlusion=\(window.occlusionState.rawValue)")
        parts.append("win=\(NSStringFromRect(window.frame)) screen=\(NSStringFromRect(screen))")
        parts.append("root=\(NSStringFromRect(root.frame)) flipped=\(root.isFlipped) subviews=\(root.subviews.count) layer=\(root.layer != nil)")
        func rectInWindow(_ v: NSView) -> String {
            let r = v.convert(v.bounds, to: nil)
            return "\(NSStringFromRect(r))[\(v.subviews.count) sub, hidden=\(v.isHidden), layer=\(v.layer != nil), alpha=\(v.alphaValue)]"
        }
        parts.append("toolbarInWin=\(rectInWindow(toolbarView))")
        parts.append("splitInWin=\(rectInWindow(splitView))")
        parts.append("canvasInWin=\(rectInWindow(canvas))")
        parts.append("panelInWin=\(rectInWindow(panel.root))")
        parts.append("statusInWin=\(rectInWindow(statusView))")
        parts.append("theme=\(ThemeService.shared.effectiveThemeId) zoom=\(canvas.zoom) draws=\(canvas.drawCallCount) tilesDrawn=\(canvas.tilesDrawnCount) featuresDrawn=\(canvas.vectorFeaturesDrawnCount)")
        return parts.joined(separator: " | ")
    }

    /// Recursive dump of the layer tree: frame, hidden, contents presence.
    func layerTreeDump() -> String {
        guard let root = window?.contentView, let layer = root.layer else { return "no layer" }
        var lines: [String] = []
        func dump(_ l: CALayer, _ depth: Int) {
            if lines.count > 80 { return }
            let indent = String(repeating: "  ", count: depth)
            let contents = l.contents != nil ? "contents=yes" : "contents=nil"
            let cls = String(describing: type(of: l))
            lines.append("\(indent)\(cls) frame=\(NSStringFromRect(l.frame)) bounds=\(NSStringFromRect(l.bounds)) hidden=\(l.isHidden) opacity=\(l.opacity) \(contents) masks=\(l.masksToBounds) opaque=\(l.isOpaque) sublayers=\(l.sublayers?.count ?? 0)")
            for sub in l.sublayers ?? [] { dump(sub, depth + 1) }
        }
        dump(layer, 0)
        return lines.joined(separator: "\n")
    }

    var debugZoom: Int { canvas.zoom }
    var debugCanvasSize: String { "\(Int(canvas.bounds.width))x\(Int(canvas.bounds.height))" }

    /// Developer hook: returns the main visual components for snapshot capture.
    func snapshotComponents() -> [(String, NSView)] {
        let items: [(String, NSView)] = [("toolbar", toolbarView), ("canvas", canvas), ("panel", panel.root), ("status", statusView)]
        return items
    }

    // MARK: - NSSplitViewDelegate / NSWindowDelegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        320
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        splitView.bounds.width - 280
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        if let panelView = panel?.root, !panelView.isHidden {
            let width = panelView.frame.width
            if width >= WorkbenchLayoutSettings.minRightPanelWidth && width <= WorkbenchLayoutSettings.maxRightPanelWidth {
                settings.workbenchLayout.rightPanelWidth = Double(width)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        settings.workbenchLayout.isRightPanelVisible = isRightPanelVisible
        AppSettingsService.save(settings)
    }
}

import AppKit
import WOSMCore

/// A tool-rail / toolbar button that paints a selection background while active, matching the
/// original WPF tool buttons.
final class ActiveHighlightButton: NSButton {
    var isActive = false {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isActive {
            ThemeUI.selection.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2).fill()
        }
        super.draw(dirtyRect)
    }
}

/// Preset toolbar button: left click runs `onLeftClick`; right click runs `onRightClick` (context menu).
final class PresetToolbarButtonView: NSButton {
    var onLeftClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?

    override func mouseDown(with event: NSEvent) {
        if let handler = onLeftClick {
            handler()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let handler = onRightClick {
            handler(event)
        } else {
            super.rightMouseDown(with: event)
        }
    }
}

/// Boxes a `TagPreset` for `NSMenuItem.representedObject`.
private final class PresetMenuItemBox: NSObject {
    let preset: TagPreset

    init(_ preset: TagPreset) {
        self.preset = preset
    }
}

/// Draggable vertical splitter between the map area and the right panel.
final class PanelSplitterView: NSView {
    weak var controller: MainWindowController?
    private var dragStartX: CGFloat = 0
    private var dragStartWidth: CGFloat = 0

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        context.cgContext.clip(to: bounds)
        ThemeUI.window.setFill()
        dirtyRect.intersection(bounds).fill()
        ThemeUI.border.setFill()
        NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height).fill()
        context.restoreGraphicsState()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        dragStartX = convert(event.locationInWindow, from: nil).x
        dragStartWidth = controller?.currentPanelWidth ?? 380
    }

    override func mouseDragged(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        controller?.setPanelWidth(dragStartWidth - (x - dragStartX))
    }

    override func mouseUp(with event: NSEvent) {
        controller?.panelWidthDidFinishChanging()
    }
}

/// Main application window mirroring the original WPF layout:
/// toolbar row (icon buttons + layer/mode status) / left tool rail (60px) / centre map area
/// (zoom row + bordered viewport) / right panel (380px) / status bar + bottom-right toast overlay.
final class MainWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    var settings: AppSettings
    let session = EditorSession()

    private var rootView: ThemedView!
    private var toolbarRow: ThemedView!
    private var activeLayerLabel: NSTextField!
    private var modeStatusLabel: NSTextField!
    private var contentRow: ThemedView!
    private var railView: ThemedView!
    private var centerArea: ThemedView!
    private var viewportFrame: ThemedView!
    private var canvas: MapCanvasView!
    private var panel: RightPanelView!
    private var panelSplitter: PanelSplitterView!
    private var panelWidthConstraint: NSLayoutConstraint!
    private var panelTrailingToContent: NSLayoutConstraint!
    private var centerTrailingToContent: NSLayoutConstraint!
    private var centerToSplitter: NSLayoutConstraint!
    private var splitterToPanel: NSLayoutConstraint!
    private var statusBar: ThemedView!
    private var docStatusLabel: NSTextField!
    private var measurementLabel: NSTextField!
    private var pointerLabel: NSTextField!
    private var selectionCountLabel: NSTextField!
    private var togglePanelButton: NSButton!
    private var zoomField: NSTextField!
    private var toastStack: NSStackView!
    private var toasts: [NSView] = []

    private var toolbarButtons: [NSButton] = []
    private var railButtons: [EditorMode: ActiveHighlightButton] = [:]
    private var railOrder: [ActiveHighlightButton] = []
    private var isRightPanelVisible = true
    private var keyCommandBuffer = ""
    private var tileServiceCache: [String: TileService] = [:]
    private struct TileHealth {
        var successes = 0
        var failures = 0
        var lastStatus: Int?
    }
    /// Network outcome counters per `layerId|signature` (used to detect blocked/unreachable sources).
    private var tileHealthByKey: [String: TileHealth] = [:]
    /// Imagery source names already attempted for a layer id (prevents failover loops).
    private var tileFailoverTriedSources: [String: Set<String>] = [:]
    /// `layerId|signature` keys for which every candidate source has been tried.
    private var tileFailoverExhausted: Set<String> = []
    private let tileFailureThreshold = 3
    private var downloadController: OSMDownloadController?
    private var settingsController: SettingsWindowController?
    private var layersController: LayersWindowController?
    private var helpController: HelpWindowController?
    private var validatorController: DataValidatorWindowController?
    private var presetApplyController: PresetApplyWindowController?
    private var presetSetupController: PresetToolbarSetupWindowController?
    private var presetToolbarSeparator: NSView!
    private let presetToolbarPanel = NSStackView()
    private let presetService = PresetService.shared
    private let accountStore = OsmAccountStore()
    private var accountsController: OsmAccountsController?
    private var uploadController: OsmUploadWindowController?
    private var revertController: OsmRevertController?
    private var currentHoverGeo: GeoPoint?
    private var lastDocumentStatus = ""

    init(settings: AppSettings) {
        self.settings = settings
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = min(1920, max(900, screen.width * 0.92))
        let height = min(1080, max(560, screen.height * 0.92))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.title = AppInfo.name
        window.minSize = NSSize(width: 820, height: 520)
        window.backgroundColor = ThemeUI.window
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.center()
        isRightPanelVisible = settings.workbenchLayout.isRightPanelVisible
        buildUI()
        wireSession()
        applySettingsToCanvas()
        syncDataLayerEntry()
        setMode(.select, silent: true)
        ThemeUI.applyWindowAppearance(to: window)
        window.makeFirstResponder(canvas)
        updateWindowTitle()
        updateDocumentStatus("Ready — open a map file (⌘O) or add an imagery layer.")
        updateZoomUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - UI construction

    private func buildUI() {
        guard let window = window else { return }
        rootView = ThemedView()
        rootView.background = ThemeUI.window
        window.contentView = rootView

        // Row 1: toolbar (on window background, like the original).
        toolbarRow = ThemedView()
        toolbarRow.background = ThemeUI.window
        toolbarRow.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(toolbarRow)

        // Row 2: content row (rail / centre / panel).
        contentRow = ThemedView()
        contentRow.background = ThemeUI.window
        contentRow.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(contentRow)

        // Row 3: status bar.
        statusBar = ThemedView()
        statusBar.background = ThemeUI.surface
        statusBar.drawsTopBorder = true
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(statusBar)

        NSLayoutConstraint.activate([
            toolbarRow.topAnchor.constraint(equalTo: rootView.topAnchor),
            toolbarRow.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            toolbarRow.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            toolbarRow.heightAnchor.constraint(equalToConstant: 46),
            contentRow.topAnchor.constraint(equalTo: toolbarRow.bottomAnchor),
            contentRow.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            contentRow.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            contentRow.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 28),
        ])

        buildToolbarRow()
        buildStatusBar()

        // Content row children: tool rail (60), centre area, right panel (splittable).
        railView = ThemedView()
        railView.background = ThemeUI.window
        railView.translatesAutoresizingMaskIntoConstraints = false
        contentRow.addSubview(railView)
        buildToolRail()

        centerArea = ThemedView()
        centerArea.background = ThemeUI.surfaceAlt
        centerArea.translatesAutoresizingMaskIntoConstraints = false

        canvas = MapCanvasView(session: session)
        canvas.controller = self
        canvas.onCursorGeo = { [weak self] geo in self?.updatePointerLabel(geo) }

        panel = RightPanelView(session: session, settings: settings)
        panel.onLayersChanged = { [weak self] in self?.layersDidChange() }
        panel.onSessionSelectionChanged = { [weak self] in
            self?.canvas.needsDisplay = true
            self?.updateStatusSummary()
        }
        panel.onStatus = { [weak self] message in self?.showStatus(message) }
        panel.onOpenSettings = { [weak self] in self?.openSettings(section: .sources) }
        panel.onAddImagerySource = { [weak self] name in self?.addImagerySource(named: name) }
        panel.onApplyPreset = { [weak self] preset in self?.applyPresetToSelection(preset) }
        panel.onPinPreset = { [weak self] preset in self?.pinPreset(preset) }

        panelSplitter = PanelSplitterView()
        panelSplitter.controller = self
        panelSplitter.translatesAutoresizingMaskIntoConstraints = false
        contentRow.addSubview(centerArea)
        contentRow.addSubview(panelSplitter)
        contentRow.addSubview(panel.root)

        panelWidthConstraint = panel.root.widthAnchor.constraint(equalToConstant: isRightPanelVisible ? CGFloat(settings.workbenchLayout.rightPanelWidth) : 0)
        centerTrailingToContent = centerArea.trailingAnchor.constraint(equalTo: contentRow.trailingAnchor)
        panelTrailingToContent = panel.root.trailingAnchor.constraint(equalTo: contentRow.trailingAnchor)
        centerToSplitter = centerArea.trailingAnchor.constraint(equalTo: panelSplitter.leadingAnchor)
        splitterToPanel = panel.root.leadingAnchor.constraint(equalTo: panelSplitter.trailingAnchor)
        panel.root.isHidden = !isRightPanelVisible
        panelSplitter.isHidden = !isRightPanelVisible
        if isRightPanelVisible {
            centerToSplitter.isActive = true
            splitterToPanel.isActive = true
            panelTrailingToContent.isActive = true
        } else {
            centerTrailingToContent.isActive = true
            panelTrailingToContent.isActive = true
        }

        NSLayoutConstraint.activate([
            railView.topAnchor.constraint(equalTo: contentRow.topAnchor),
            railView.leadingAnchor.constraint(equalTo: contentRow.leadingAnchor),
            railView.bottomAnchor.constraint(equalTo: contentRow.bottomAnchor),
            railView.widthAnchor.constraint(equalToConstant: 60),
            centerArea.topAnchor.constraint(equalTo: contentRow.topAnchor),
            centerArea.leadingAnchor.constraint(equalTo: railView.trailingAnchor),
            centerArea.bottomAnchor.constraint(equalTo: contentRow.bottomAnchor),
            centerArea.widthAnchor.constraint(greaterThanOrEqualToConstant: 280),
            panelSplitter.topAnchor.constraint(equalTo: contentRow.topAnchor),
            panelSplitter.bottomAnchor.constraint(equalTo: contentRow.bottomAnchor),
            panelSplitter.widthAnchor.constraint(equalToConstant: 6),
            panel.root.topAnchor.constraint(equalTo: contentRow.topAnchor),
            panel.root.bottomAnchor.constraint(equalTo: contentRow.bottomAnchor),
            panelWidthConstraint,
        ])

        // Toast overlay (bottom-right of the content row).
        toastStack = NSStackView()
        toastStack.orientation = .vertical
        toastStack.alignment = .trailing
        toastStack.spacing = 8
        toastStack.translatesAutoresizingMaskIntoConstraints = false
        contentRow.addSubview(toastStack)
        NSLayoutConstraint.activate([
            toastStack.trailingAnchor.constraint(equalTo: contentRow.trailingAnchor, constant: -12),
            toastStack.bottomAnchor.constraint(equalTo: contentRow.bottomAnchor, constant: -12),
            toastStack.widthAnchor.constraint(lessThanOrEqualToConstant: 620),
        ])

        buildCentreArea()
    }

    private func iconButton(_ icon: String, size: CGFloat, tooltip: String, action: Selector, side: CGFloat = 34) -> NSButton {
        let button = NSButton()
        button.isBordered = false
        button.image = LucideIcon.image(icon, size: size) ?? NSImage(size: NSSize(width: size, height: size))
        button.imagePosition = .imageOnly
        button.toolTip = tooltip
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: side), button.heightAnchor.constraint(equalToConstant: side)])
        return button
    }

    private func toolbarSeparator() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = ThemeUI.border.cgColor
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([view.widthAnchor.constraint(equalToConstant: 1), view.heightAnchor.constraint(equalToConstant: 24)])
        return view
    }

    private func buildToolbarRow() {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        toolbarRow.addSubview(stack)

        func tool(_ icon: String, _ tooltip: String, _ action: Selector) -> NSButton {
            let b = iconButton(icon, size: 18, tooltip: tooltip, action: action)
            toolbarButtons.append(b)
            return b
        }
        stack.addArrangedSubview(tool("folder-open", L10n.t("Main.Tooltip.Import"), #selector(openDocument(_:))))
        stack.addArrangedSubview(tool("save", L10n.t("Main.Tooltip.SaveMap"), #selector(saveDocument(_:))))
        stack.addArrangedSubview(toolbarSeparator())
        stack.addArrangedSubview(tool("undo-2", L10n.t("Main.Menu.Undo"), #selector(undo(_:))))
        stack.addArrangedSubview(tool("redo-2", L10n.t("Main.Menu.Redo"), #selector(redo(_:))))
        stack.addArrangedSubview(toolbarSeparator())
        stack.addArrangedSubview(tool("search", L10n.t("Main.Menu.FindFeatures"), #selector(focusFeatureSearch(_:))))
        stack.addArrangedSubview(tool("tags", L10n.t("Main.Menu.EditTags"), #selector(editTagsSelected(_:))))
        stack.addArrangedSubview(tool("git-fork", L10n.t("Main.Tooltip.CreateRelation"), #selector(createRelationFromSelection(_:))))
        stack.addArrangedSubview(tool("trash-2", L10n.t("Main.Menu.DeleteSelected"), #selector(deleteSelection(_:))))
        stack.addArrangedSubview(toolbarSeparator())
        stack.addArrangedSubview(tool("square", L10n.t("Main.Menu.OrthogonalizeSelected"), #selector(orthogonalize(_:))))
        stack.addArrangedSubview(tool("circle", L10n.t("Main.Align.Circle"), #selector(alignCircle(_:))))
        stack.addArrangedSubview(tool("spline", L10n.t("Main.Align.Line"), #selector(alignLine(_:))))
        stack.addArrangedSubview(tool("align-horizontal-distribute-center", L10n.t("Main.Align.Distribute"), #selector(distribute(_:))))
        stack.addArrangedSubview(tool("flip-horizontal", L10n.t("Main.Align.Mirror"), #selector(mirror(_:))))
        stack.addArrangedSubview(tool("circle-plus", L10n.t("Main.Align.CreateCircle"), #selector(createCircle(_:))))
        stack.addArrangedSubview(toolbarSeparator())
        stack.addArrangedSubview(tool("download", L10n.t("Osm.Download.Title"), #selector(showDownloadDialog(_:))))
        stack.addArrangedSubview(tool("upload", L10n.t("Osm.Upload.Title"), #selector(uploadOsmData(_:))))

        // Preset toolbar: separator + pinned preset/group buttons (hidden until something is pinned).
        presetToolbarSeparator = toolbarSeparator()
        presetToolbarSeparator.isHidden = true
        stack.addArrangedSubview(presetToolbarSeparator)
        presetToolbarPanel.orientation = .horizontal
        presetToolbarPanel.alignment = .centerY
        presetToolbarPanel.spacing = 0
        presetToolbarPanel.isHidden = true
        presetToolbarPanel.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(presetToolbarPanel)
        rebuildPresetToolbar()

        activeLayerLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
        activeLayerLabel.lineBreakMode = .byTruncatingTail
        modeStatusLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
        modeStatusLabel.alignment = .right
        modeStatusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.addArrangedSubview(activeLayerLabel)
        stack.addArrangedSubview(modeStatusLabel)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: toolbarRow.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: toolbarRow.trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: toolbarRow.centerYAnchor),
            activeLayerLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
            modeStatusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
        ])
        activeLayerLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    private func buildToolRail() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 4
        stack.alignment = .centerX
        stack.translatesAutoresizingMaskIntoConstraints = false
        railView.addSubview(stack)

        func rail(_ icon: String, _ tooltip: String, _ action: Selector, mode: EditorMode?) -> ActiveHighlightButton {
            let b = ActiveHighlightButton()
            b.isBordered = false
            b.image = LucideIcon.image(icon, size: 21)
            b.imagePosition = .imageOnly
            b.toolTip = tooltip
            b.target = self
            b.action = action
            b.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([b.widthAnchor.constraint(equalToConstant: 44), b.heightAnchor.constraint(equalToConstant: 44)])
            railOrder.append(b)
            if let mode = mode { railButtons[mode] = b }
            return b
        }
        stack.addArrangedSubview(rail("hand", L10n.t("Main.Tooltip.Pan"), #selector(panTool(_:)), mode: .pan))
        stack.addArrangedSubview(rail("mouse-pointer-2", L10n.t("Main.Tooltip.Select"), #selector(selectTool(_:)), mode: .select))
        stack.addArrangedSubview(rail("lasso-select", L10n.t("Main.Tooltip.BoxSelect"), #selector(boxSelectTool(_:)), mode: .boxSelect))
        stack.addArrangedSubview(rail("pen-line", L10n.t("Main.Tooltip.DrawLine"), #selector(drawLineTool(_:)), mode: .drawLine))
        stack.addArrangedSubview(rail("pen-tool", L10n.t("Main.Tooltip.Pen"), #selector(penTool(_:)), mode: nil))
        stack.addArrangedSubview(rail("building-2", L10n.t("Main.Tooltip.Building"), #selector(buildingTool(_:)), mode: nil))
        stack.addArrangedSubview(rail("wand-sparkles", L10n.t("Main.Tooltip.MagicWand"), #selector(magicWandTool(_:)), mode: nil))
        stack.addArrangedSubview(rail("paintbrush", L10n.t("Main.Tooltip.QuickSelect"), #selector(quickSelectTool(_:)), mode: nil))
        stack.addArrangedSubview(rail("map-pin-plus", L10n.t("Main.Tooltip.AddNode"), #selector(addPointAtCenterAction(_:)), mode: nil))
        stack.addArrangedSubview(rail("eye-off", L10n.t("Main.Tooltip.HideSelected"), #selector(hideSelected(_:)), mode: nil))
        stack.addArrangedSubview(rail("spline", L10n.t("Main.Mode.Extrude"), #selector(extrudeTool(_:)), mode: nil))
        stack.addArrangedSubview(rail("undo-2", L10n.t("Osm.Revert.Title") == "Osm.Revert.Title" ? "Revert OSM changeset" : L10n.t("Osm.Revert.Title"), #selector(revertOsmChangeset(_:)), mode: nil))
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: railView.topAnchor, constant: 4),
            stack.centerXAnchor.constraint(equalTo: railView.centerXAnchor),
        ])
    }

    private func buildCentreArea() {
        // Zoom row: "Zoom:" + read-only zoom box (48) + "+" / "-" buttons (28x22).
        let zoomLabel = NSTextField.label(L10n.t("Main.Zoom"), size: 12, color: ThemeUI.text)
        zoomField = NSTextField(string: "2")
        zoomField.translatesAutoresizingMaskIntoConstraints = false
        zoomField.alignment = .center
        zoomField.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        zoomField.isEditable = false
        zoomField.isSelectable = false
        zoomField.isBezeled = true
        zoomField.bezelStyle = .squareBezel
        let plusButton = NSButton(title: "+", target: self, action: #selector(zoomIn(_:)))
        plusButton.bezelStyle = .rounded
        plusButton.translatesAutoresizingMaskIntoConstraints = false
        let minusButton = NSButton(title: "-", target: self, action: #selector(zoomOut(_:)))
        minusButton.bezelStyle = .rounded
        minusButton.translatesAutoresizingMaskIntoConstraints = false
        let zoomRow = NSStackView(views: [zoomLabel, zoomField, plusButton, minusButton])
        zoomRow.orientation = .horizontal
        zoomRow.spacing = 6
        zoomRow.alignment = .centerY
        zoomRow.translatesAutoresizingMaskIntoConstraints = false
        centerArea.addSubview(zoomRow)

        // Map viewport inside a 1px border, margin 6, map background.
        viewportFrame = ThemedView()
        viewportFrame.background = ThemeUI.mapBackground
        viewportFrame.drawsBorder = true
        viewportFrame.cornerRadius = 0
        viewportFrame.translatesAutoresizingMaskIntoConstraints = false
        centerArea.addSubview(viewportFrame)
        canvas.translatesAutoresizingMaskIntoConstraints = false
        viewportFrame.addSubview(canvas)

        NSLayoutConstraint.activate([
            zoomRow.topAnchor.constraint(equalTo: centerArea.topAnchor, constant: 4),
            zoomRow.leadingAnchor.constraint(equalTo: centerArea.leadingAnchor, constant: 6),
            zoomRow.trailingAnchor.constraint(lessThanOrEqualTo: centerArea.trailingAnchor, constant: -6),
            zoomField.widthAnchor.constraint(equalToConstant: 48),
            zoomField.heightAnchor.constraint(equalToConstant: 22),
            plusButton.widthAnchor.constraint(equalToConstant: 28),
            plusButton.heightAnchor.constraint(equalToConstant: 22),
            minusButton.widthAnchor.constraint(equalToConstant: 28),
            minusButton.heightAnchor.constraint(equalToConstant: 22),
            viewportFrame.topAnchor.constraint(equalTo: zoomRow.bottomAnchor, constant: 4),
            viewportFrame.leadingAnchor.constraint(equalTo: centerArea.leadingAnchor, constant: 6),
            viewportFrame.trailingAnchor.constraint(equalTo: centerArea.trailingAnchor, constant: -6),
            viewportFrame.bottomAnchor.constraint(equalTo: centerArea.bottomAnchor, constant: -6),
            canvas.topAnchor.constraint(equalTo: viewportFrame.topAnchor, constant: 1),
            canvas.leadingAnchor.constraint(equalTo: viewportFrame.leadingAnchor, constant: 1),
            canvas.trailingAnchor.constraint(equalTo: viewportFrame.trailingAnchor, constant: -1),
            canvas.bottomAnchor.constraint(equalTo: viewportFrame.bottomAnchor, constant: -1),
        ])
    }

    private func buildStatusBar() {
        docStatusLabel = NSTextField.label("", size: 11, color: ThemeUI.text)
        docStatusLabel.lineBreakMode = .byTruncatingTail
        docStatusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        measurementLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
        measurementLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        pointerLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
        pointerLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        pointerLabel.alignment = .right
        pointerLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        selectionCountLabel = NSTextField.label("", size: 11, color: ThemeUI.mutedText)
        selectionCountLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        togglePanelButton = iconButton("panel-right", size: 15, tooltip: L10n.t("Main.Menu.TogglePanels"), action: #selector(toggleRightPanel(_:)), side: 22)
        NSLayoutConstraint.activate([togglePanelButton.widthAnchor.constraint(equalToConstant: 26), togglePanelButton.heightAnchor.constraint(equalToConstant: 22)])
        let stack = NSStackView(views: [docStatusLabel, measurementLabel, pointerLabel, selectionCountLabel, togglePanelButton])
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            pointerLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 210),
            selectionCountLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 34),
            measurementLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 0),
        ])
    }

    // MARK: - Wiring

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
        canvas.showDownloadedArea = settings.showDownloadedArea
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
            let layerId = layer.id
            service.onFetchOutcome = { [weak self] outcome in
                DispatchQueue.main.async {
                    self?.handleTileFetchOutcome(layerId: layerId, signature: signature, outcome: outcome)
                }
            }
            canvas.setTileService(service, forLayerId: layer.id, signature: signature)
        }
    }

    /// Counts tile fetch outcomes per layer/source; after repeated failures with no success (for example
    /// HTTP 403 from a blocked imagery host) the layer is temporarily switched to another tile source.
    private func handleTileFetchOutcome(layerId: String, signature: String, outcome: TileService.TileFetchOutcome) {
        guard let layer = settings.imageLayers.first(where: { $0.id == layerId && $0.kind == .raster && !$0.isReferenceImage }),
              tileSignature(for: layer) == signature else { return }
        let key = layerId + "|" + signature
        switch outcome {
        case .loaded:
            tileHealthByKey[key, default: TileHealth()].successes += 1
        case .noTile:
            break
        case .failed(let statusCode):
            var health = tileHealthByKey[key] ?? TileHealth()
            health.failures += 1
            if let statusCode = statusCode { health.lastStatus = statusCode }
            tileHealthByKey[key] = health
            if health.successes == 0, health.failures >= tileFailureThreshold, !tileFailoverExhausted.contains(key) {
                attemptTileFailover(for: layer, signature: signature, statusCode: health.lastStatus)
            }
        }
    }

    /// Switches a failing imagery layer to the next usable source in memory (not persisted): OpenStreetMap
    /// standard first, then the other bundled sources. If every candidate fails, a single error toast is shown.
    private func attemptTileFailover(for layer: MapImageLayer, signature: String, statusCode: Int?) {
        let layerId = layer.id
        let failedSourceName = settings.getSourceForLayer(layer)?.name ?? layer.sourceName
        var tried = tileFailoverTriedSources[layerId] ?? []
        tried.insert(failedSourceName)
        tileFailoverTriedSources[layerId] = tried

        let statusText = statusCode.map { "HTTP \($0)" } ?? L10n.t("Imagery.TileFailover.NetworkError")
        let preferredNames = [
            "OpenStreetMap（标准）",
            "Esri 清晰世界影像（测试版）",
            "OpenTopoMap",
            "OpenAerialMap 融合图层，由 Kontur.io 提供",
            "Mapbox 卫星",
        ]
        let candidates = settings.tileSources.filter { source in
            source.isVisible && !source.source.isEmpty && !tried.contains(source.name) && source.name != failedSourceName
                && (try? TileSource(preset: source)) != nil
        }
        var ordered = preferredNames.compactMap { name in candidates.first { $0.name == name } }
        ordered.append(contentsOf: candidates.filter { source in !preferredNames.contains(source.name) })
        guard let replacement = ordered.first else {
            tileFailoverExhausted.insert(layerId + "|" + signature)
            showToast(
                title: L10n.t("Imagery.TileFailover.Title"),
                message: OSMMessageFormat.format(L10n.t("Imagery.TileFailover.Exhausted"), [failedSourceName, statusText]),
                isError: true,
                duration: 10)
            return
        }

        // Drop the failing source's health counters, service and staged tiles, then point the layer at the fallback.
        tileHealthByKey = tileHealthByKey.filter { !$0.key.hasPrefix(layerId + "|") }
        discardTileServices(forLayerId: layerId)
        let previousSourceName = layer.sourceName
        layer.sourceName = replacement.name
        layer.source = replacement.source
        if layer.name == previousSourceName || layer.name.isEmpty || layer.name == failedSourceName {
            layer.name = replacement.name
        }
        rebuildTileServices()
        canvas.needsDisplay = true
        updateActiveLayerLabel()
        panel.reloadLayers()
        showToast(
            title: L10n.t("Imagery.TileFailover.Title"),
            message: OSMMessageFormat.format(L10n.t("Imagery.TileFailover.Switched"), [failedSourceName, statusText, replacement.name]),
            isError: true,
            duration: 10)
    }

    private func discardTileServices(forLayerId layerId: String) {
        let prefix = layerId + "|"
        for key in tileServiceCache.keys where key.hasPrefix(prefix) {
            if let service = tileServiceCache.removeValue(forKey: key) {
                service.onFetchOutcome = nil
                service.shutdown()
            }
        }
    }

    func tileService(for layer: MapImageLayer) -> TileService? {
        canvas.tileService(forLayerId: layer.id, signature: tileSignature(for: layer))
    }

    func visibleRasterLayers() -> [MapImageLayer] {
        settings.imageLayers.filter { $0.kind == .raster && !$0.isReferenceImage && $0.isVisible }
    }

    var tilePerformanceMode: TilePerformanceMode { settings.tilePerformanceMode }

    /// Per-source worker limits: 2 for the OSM volunteer server, otherwise 4 (MemorySaver) or 8 (Responsive).
    func tileWorkerCount(for layer: MapImageLayer) -> Int {
        guard let service = tileService(for: layer) else { return 4 }
        if service.source.containsOpenStreetMap { return 2 }
        return settings.tilePerformanceMode == .memorySaver ? 4 : 8
    }

    /// Attribution lines (joined by " | ") of the visible raster layers, top-most first.
    func canvasAttributionText() -> String {
        var parts: [String] = []
        for layer in visibleRasterLayers() where layer.isVisible && layer.opacity > 0 {
            if let preset = settings.getSourceForLayer(layer), !preset.attributionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !parts.contains(preset.attributionText) { parts.append(preset.attributionText) }
            }
        }
        return parts.joined(separator: " | ")
    }

    private func layersDidChange() {
        let dataEntry = settings.imageLayers.first(where: { $0.kind == .data })
        canvas.dataLayerVisible = dataEntry?.isVisible ?? true
        canvas.dataLayerOpacity = dataEntry?.opacity ?? 1.0
        rebuildTileServices()
        AppSettingsService.save(settings)
        canvas.needsDisplay = true
        updateActiveLayerLabel()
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
        updateActiveLayerLabel()
    }

    // MARK: - Session notifications

    private func sessionDidChange() {
        panel.reloadTags()
        panel.reloadFeatures()
        canvas.needsDisplay = true
        updateWindowTitle()
        updateStatusSummary()
    }

    func canvasViewportDidChange() {
        updateZoomUI()
        updateStatusSummary()
        updateDocumentStatus()
    }

    func canvasGeometryDidChange() {
        panel.reloadTags()
        panel.reloadFeatures()
        updateWindowTitle()
        updateStatusSummary()
    }

    func canvasStatusChanged() {
        updateStatusSummary()
    }

    func selectionDidChangeExternally() {
        panel.reloadTags()
        panel.reloadFeatures()
        updateStatusSummary()
    }

    private func updateZoomUI() {
        zoomField?.stringValue = String(canvas.zoom)
    }

    private func updateActiveLayerLabel() {
        let name = settings.getActiveLayer()?.name ?? settings.getActiveSource().name
        activeLayerLabel?.stringValue = name
    }

    private func updateWindowTitle() {
        let name = session.document.name
        window?.title = "\(name)\(session.isDirty ? " •" : "") — \(AppInfo.name)"
        window?.isDocumentEdited = session.isDirty
    }

    private func updateDocumentStatus(_ explicit: String? = nil) {
        let name = session.document.name
        let count = session.activeLayer.features.count
        var text: String
        if let explicit = explicit {
            text = explicit
            lastDocumentStatus = explicit
        } else if !lastDocumentStatus.isEmpty {
            text = lastDocumentStatus
        } else {
            text = "\(name): \(count) features"
        }
        docStatusLabel?.stringValue = text
    }

    private func updateStatusSummary() {
        let selected = session.selectedFeatures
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
        var parts: [String] = []
        if area > 0 { parts.append(GeoMeasurement.formatArea(area)) }
        if length > 0 { parts.append(GeoMeasurement.formatLength(length)) }
        if !keyCommandBuffer.isEmpty { parts.append(", command \(keyCommandBuffer)") }
        measurementLabel?.stringValue = parts.joined(separator: " · ")
        selectionCountLabel?.stringValue = "#\(selected.count)"
        updateDocumentStatus()
    }

    private func showStatus(_ message: String) {
        lastDocumentStatus = message
        docStatusLabel?.stringValue = message
    }

    private func updatePointerLabel(_ geo: GeoPoint?) {
        currentHoverGeo = geo
        guard let geo = geo, geo.isValid else {
            pointerLabel?.stringValue = ""
            return
        }
        pointerLabel?.stringValue = String(format: "Lat %.6f  Lon %.6f", geo.latitude, geo.longitude)
    }

    // MARK: - Mode handling

    private func setMode(_ mode: EditorMode, silent: Bool = false) {
        canvas.mode = mode
        for (candidate, button) in railButtons {
            button.isActive = candidate == mode
        }
        // Select-family modes highlight the Select rail button, matching the original mapping.
        if [.move, .rotate].contains(mode) {
            railButtons[.select]?.isActive = true
        }
        let key: String
        switch mode {
        case .pan: key = "Main.Mode.Pan"
        case .select: key = "Main.Mode.Select"
        case .boxSelect: key = "Main.Mode.BoxSelect"
        case .drawLine: key = "Main.Tooltip.DrawLine"
        case .drawArea: key = "Main.Tooltip.DrawLine"
        case .addPoint: key = "Main.Tooltip.AddNode"
        case .move: key = "Main.Mode.Move"
        case .rotate: key = "Main.Mode.Rotate"
        }
        let text = L10n.t(key)
        modeStatusLabel.stringValue = text == key ? "" : text
        if !silent { window?.makeFirstResponder(canvas) }
        canvas.needsDisplay = true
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
            self.canvas.clearTileCaches()
            self.canvas.needsDisplay = true
            self.panel.refreshAll()
            self.updateWindowTitle()
            self.updateZoomUI()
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
                let message = "Imported \(document.features.count) features from \(document.name)"
                self.showStatus(message)
                self.showToast(title: nil, message: message, isError: false)
            case .failure(let error):
                self.showStatus("Import failed")
                self.showToast(title: "Import failed", message: error.localizedDescription, isError: true)
                Alerts.showError(on: self.window, title: "Import failed", message: error.localizedDescription)
            }
        })
    }

    private func adoptDocument(_ document: MapDocument) {
        session.setDocument(document)
        syncDataLayerEntry()
        setMode(.select, silent: true)
        panel.refreshAll()
        let bounds = document.bounds
        if bounds.isValid {
            canvas.fit(to: bounds)
        }
        canvas.needsDisplay = true
        updateWindowTitle()
        updateZoomUI()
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
        showStatus("Saving \(URL(fileURLWithPath: path).lastPathComponent)…")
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
                    self.showToast(title: "Saved", message: url.lastPathComponent, isError: false)
                }
            case .failure(let error):
                self.showStatus("Save failed")
                self.showToast(title: "Save failed", message: error.localizedDescription, isError: true)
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
                case .failure(let error):
                    self.showToast(title: "Export failed", message: error.localizedDescription, isError: true)
                }
            }
        }
    }

    // MARK: - OSM upload / accounts / revert

    private func showOsmAlert(title: String, message: String, style: NSAlert.Style = .warning) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L10n.t("Common.Close"))
        if let window = window, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }

    @objc func showAccounts(_ sender: Any?) {
        openAccounts(sender)
    }

    @objc private func openAccounts(_ sender: Any?) {
        guard accountsController == nil, let window = window, window.attachedSheet == nil else { return }
        let controller = OsmAccountsController(store: accountStore)
        accountsController = controller
        window.beginSheet(controller.window!) { [weak self] _ in
            self?.accountsController = nil
        }
    }

    /// Resolves the active OSM account and its stored credential; opens the account manager when
    /// no active account exists.
    private func requireOsmAccount(completion: @escaping (OsmAccount, OsmAccountCredential) -> Void) {
        if let account = accountStore.getActive(), let credential = accountStore.getCredential(account) {
            completion(account, credential)
            return
        }
        if accountStore.getActive() == nil, let window = window, window.attachedSheet == nil {
            let controller = OsmAccountsController(store: accountStore)
            accountsController = controller
            window.beginSheet(controller.window!) { [weak self] _ in
                guard let self = self else { return }
                self.accountsController = nil
                if let account = self.accountStore.getActive(), let credential = self.accountStore.getCredential(account) {
                    completion(account, credential)
                } else {
                    self.showStatus(L10n.t("Main.OsmUpload.NoCredential"))
                }
            }
            return
        }
        showStatus(L10n.t("Main.OsmUpload.NoCredential"))
        showToast(title: L10n.t("Main.OsmUpload.Title"), message: L10n.t("Main.OsmUpload.NoCredential"), isError: true)
        if let window = window, window.attachedSheet == nil {
            let controller = OsmAccountsController(store: accountStore)
            accountsController = controller
            window.beginSheet(controller.window!) { [weak self] _ in self?.accountsController = nil }
        }
    }

    @objc func uploadOsmData(_ sender: Any?) {
        guard window?.attachedSheet == nil else { return }
        let document = session.document
        let preview: OsmChangeBuildResult
        do {
            preview = try OsmChangeSerializer.build(document: document, changesetId: 0)
        } catch {
            showOsmAlert(title: L10n.t("Osm.Upload.Title"), message: error.localizedDescription)
            return
        }
        guard preview.totalCount > 0 else {
            showStatus(L10n.t("Main.OsmUpload.NoChanges"))
            showOsmAlert(title: L10n.t("Osm.Upload.Title"), message: L10n.t("Main.OsmUpload.NoChanges"), style: .informational)
            return
        }
        requireOsmAccount { [weak self] account, credential in
            guard let self = self, let window = self.window, window.attachedSheet == nil else { return }
            let controller = OsmUploadWindowController(
                account: account,
                preview: preview,
                document: document,
                previewFactory: {
                    (try? OsmChangeSerializer.build(document: self.session.document, changesetId: 0)) ?? preview
                },
                metadataUpdater: { [weak self] feature, metadata in
                    self?.session.setOsmMetadata(metadata, for: feature) ?? false
                },
                aiClient: BetterIdAiClient())
            self.uploadController = controller
            controller.onCancel = { [weak self, weak controller] in
                guard let self = self else { return }
                if let sheet = controller?.window { window.endSheet(sheet) }
                self.uploadController = nil
                self.updateWindowTitle()
                self.panel.refreshAll()
                self.canvas.needsDisplay = true
            }
            controller.onConfirm = { [weak self, weak controller] selection in
                guard let self = self else { return }
                if let sheet = controller?.window { window.endSheet(sheet) }
                self.uploadController = nil
                self.performOsmUpload(account: account, credential: credential, selection: selection)
            }
            window.beginSheet(controller.window!, completionHandler: nil)
        }
    }

    private func createOsmChangeset(account: OsmAccount, credential: OsmAccountCredential, selection: OsmUploadSelection, completion: @escaping (Result<Int64, Error>) -> Void) {
        OsmApiClient().createChangeset(apiBaseUrl: account.apiBaseUrl, credential: credential, comment: selection.comment, source: selection.source, reviewRequested: selection.reviewRequested) { result in
            completion(result)
        }
    }

    private func closeOsmChangesets(_ ids: [Int64], account: OsmAccount, credential: OsmAccountCredential, completion: (() -> Void)? = nil) {
        guard let first = ids.first else {
            completion?()
            return
        }
        let rest = Array(ids.dropFirst())
        OsmApiClient().closeChangeset(apiBaseUrl: account.apiBaseUrl, credential: credential, changesetId: first) { [weak self] result in
            if case .failure(let error) = result {
                Logger.error("Failed to close OSM changeset \(first)", error)
            }
            self?.closeOsmChangesets(rest, account: account, credential: credential, completion: completion)
        }
    }

    private func performOsmUpload(account: OsmAccount, credential: OsmAccountCredential, selection: OsmUploadSelection) {
        let document = session.document
        let apiBaseUrl = account.apiBaseUrl
        var createdChangesets: [Int64] = []
        showStatus(L10n.t("Main.OsmUpload.CreatingChangeset"))
        createOsmChangeset(account: account, credential: credential, selection: selection) { [weak self] createResult in
            guard let self = self else { return }
            switch createResult {
            case .failure(let error):
                self.finishOsmUploadFailure(error, account: account, credential: credential, createdChangesets: createdChangesets)
            case .success(let changesetId):
                createdChangesets.append(changesetId)
                let build: OsmChangeBuildResult
                do {
                    build = try OsmChangeSerializer.build(document: document, changesetId: changesetId)
                } catch {
                    self.closeOsmChangesets(createdChangesets, account: account, credential: credential)
                    self.finishOsmUploadFailure(error, account: account, credential: credential, createdChangesets: createdChangesets)
                    return
                }
                self.showStatus(OSMMessageFormat.format(L10n.t("Main.OsmUpload.UploadingChanges"), [OSMMessageFormat.group(build.totalCount)]))
                let coordinator = OsmChangeUploadCoordinator(apiBaseUrl: apiBaseUrl, credential: credential)
                let progress: (OsmUploadProgress) -> Void = { [weak self] update in
                    let text = OSMMessageFormat.format(L10n.t("Main.OsmUpload.Progress"), [
                        OSMMessageFormat.group(update.completedObjectCount), OSMMessageFormat.group(update.totalObjectCount),
                        update.batchLabel, update.operation, OSMMessageFormat.group(update.batchObjectCount),
                    ])
                    self?.showStatus(text)
                }
                let createAdditional: (@escaping (Result<Int64, Error>) -> Void) -> Void = { [weak self] completion in
                    guard let self = self else { return }
                    self.createOsmChangeset(account: account, credential: credential, selection: selection) { result in
                        if case .success(let newId) = result { createdChangesets.append(newId) }
                        completion(result)
                    }
                }
                coordinator.upload(document: document, build: build, strategy: selection.strategy, chunkSize: selection.chunkSize,
                                   createAdditionalChangeset: createAdditional, progress: progress) { [weak self] result in
                    guard let self = self else { return }
                    // Close every changeset we created, regardless of the outcome.
                    self.closeOsmChangesets(createdChangesets, account: account, credential: credential)
                    switch result {
                    case .success(let outcome):
                        do {
                            try OsmChangeSerializer.applyDiffResult(document: document, build: build, responseXml: outcome.responseXml)
                            self.session.commandStack.clear()
                            self.syncDataLayerEntry()
                            self.panel.refreshAll()
                            self.canvas.needsDisplay = true
                            self.updateWindowTitle()
                            self.updateStatusSummary()
                            let ids = outcome.changesetIds.isEmpty ? createdChangesets : outcome.changesetIds
                            let idList = ids.map { String($0) }.joined(separator: ", ")
                            let message = ids.count <= 1
                                ? OSMMessageFormat.format(L10n.t("Main.OsmUpload.Completed"), [idList])
                                : OSMMessageFormat.format(L10n.t("Main.OsmUpload.CompletedMultiple"), [idList])
                            self.showStatus(message)
                            self.showToast(title: L10n.t("Main.OsmUpload.CompletedTitle"), message: message, isError: false)
                        } catch {
                            self.showStatus(L10n.t("Main.OsmUpload.Failed"))
                            self.showToast(title: L10n.t("Main.OsmUpload.Title"), message: error.localizedDescription, isError: true)
                        }
                    case .failure(let error):
                        self.finishOsmUploadFailure(error, account: account, credential: credential, createdChangesets: createdChangesets)
                    }
                }
            }
        }
    }

    private func finishOsmUploadFailure(_ error: Error, account: OsmAccount, credential: OsmAccountCredential, createdChangesets: [Int64]) {
        showStatus(L10n.t("Main.OsmUpload.Failed"))
        var apiError: OsmApiError?
        var batchInfo: OsmUploadBatchInfo?
        if let uploadError = error as? OsmUploadError {
            apiError = uploadError.apiError
            batchInfo = uploadError.batch
        } else if let direct = error as? OsmApiError {
            apiError = direct
        }
        guard let failure = apiError else {
            Logger.error("OSM upload failed", error)
            showToast(title: L10n.t("Main.OsmUpload.Title"), message: error.localizedDescription, isError: true)
            return
        }
        Logger.error("OSM upload failed: \(failure.localizedDescription)")
        var lines: [String] = []
        if let status = failure.statusCode {
            lines.append(OSMMessageFormat.format(L10n.t("Main.OsmUpload.FailedWithStatus"), [String(status)]))
        } else {
            lines.append(L10n.t("Main.OsmUpload.Failed"))
        }
        if let batch = batchInfo {
            let successful = batch.successfulBatches.isEmpty ? L10n.t("Main.OsmUpload.NoSuccessfulBatches") : batch.successfulBatches.joined(separator: ", ")
            lines.append(OSMMessageFormat.format(L10n.t("Main.OsmUpload.BatchFailureDetails"), [
                batch.batchLabel, batch.operation, batch.objects, String(batch.objectCount), String(batch.xmlBytes), successful,
            ]))
        }
        let body = failure.responseBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty {
            lines.append(OSMMessageFormat.format(L10n.t("Main.OsmUpload.ServerResponse"), [String(body.prefix(1000))]))
        }
        showToast(title: L10n.t("Main.OsmUpload.Title"), message: lines.joined(separator: "\n"), isError: true)
        if failure.isInsufficientWritePermission {
            presentUploadErrorPanel(message: L10n.t("Main.OsmUpload.WritePermissionRequired"))
        } else if failure.isUnauthorized {
            presentUploadErrorPanel(message: L10n.t("Main.OsmUpload.AuthenticationFailed"))
        }
    }

    private func presentUploadErrorPanel(message: String) {
        guard let window = window, window.attachedSheet == nil else { return }
        let controller = OsmUploadErrorController(message: message, title: L10n.t("Main.OsmUpload.Title"))
        guard let sheet = controller.window else { return }
        window.beginSheet(sheet) { [weak controller] _ in _ = controller }
        // Keep the controller alive until the sheet is dismissed.
        objc_setAssociatedObject(window, Unmanaged.passUnretained(window).toOpaque(), controller, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    @objc func showDownloadDialog(_ sender: Any?) {
        guard downloadController == nil, let window = window else { return }
        let controller = OSMDownloadController()
        downloadController = controller
        controller.onReplaceDocument = { [weak self] document in
            guard let self = self else { return false }
            if self.session.isDirty {
                guard let sheet = controller.window else { return false }
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L10n.t("Main.Confirm.DiscardTitle") == "Main.Confirm.DiscardTitle" ? "Discard unsaved changes?" : L10n.t("Main.Confirm.DiscardTitle")
                alert.informativeText = "Downloading OpenStreetMap data replaces the current map. The current map has unsaved changes."
                alert.addButton(withTitle: "Discard")
                alert.addButton(withTitle: L10n.t("Common.Cancel"))
                guard alert.runModal() == .alertFirstButtonReturn else { return false }
                _ = sheet
            }
            self.adoptDocument(document)
            let bounds = document.downloadBounds
            if let bounds = bounds, bounds.isValid { self.canvas.fit(to: bounds) }
            let message = "Downloaded \(document.features.count) features"
            self.showStatus(message)
            self.showToast(title: L10n.t("Osm.Download.Title"), message: message, isError: false)
            return true
        }
        controller.onClosed = { [weak self] in
            self?.downloadController = nil
            self?.window?.makeFirstResponder(self?.canvas)
        }
        window.beginSheet(controller.window!, completionHandler: nil)
    }

    /// Developer/CI hook: opens the OSM download sheet for snapshot verification.
    func debugOpenDownloadSheet() {
        showDownloadDialog(nil)
    }

    /// Developer/CI hook: opens the settings sheet on a specific tab.
    func debugOpenSettings(section: SettingsSection) {
        openSettings(section: section)
    }

    /// Developer/CI hook: sets the active layer's download bounds for the downloaded-area overlay.
    func debugSetDownloadBounds(_ bounds: GeoBounds) {
        session.document.downloadBounds = bounds
        canvas.needsDisplay = true
    }

    /// Developer/CI hook: open the preset apply dialog for a geometry-compatible selection.
    func debugOpenPresetApplySheet() {
        guard let preset = presetService.findPreset("road.residential") ?? presetService.presets.first else { return }
        if session.selectedFeatures.isEmpty,
           let feature = session.activeLayer.features.first(where: { TagPresetCatalog.supportsGeometry(preset, $0.geometryType) }) {
            session.selectOnly([feature])
        }
        applyPresetToSelection(preset)
    }

    /// Developer/CI hook: open the preset toolbar setup sheet.
    func debugOpenPresetToolbarSetup() {
        showPresetToolbarSetup(nil)
    }

    /// Developer/CI hook: pins presets/groups in memory (not persisted) and rebuilds the toolbar.
    func debugPinPresetIds(_ ids: [String]) {
        for id in ids {
            if let preset = presetService.findPreset(id) {
                if !settings.presetToolbarButtons.contains(where: { $0.presetId == id }) {
                    settings.presetToolbarButtons.append(PresetToolbarButton(presetId: preset.id, label: preset.name, icon: preset.icon))
                }
            } else if let group = presetService.findGroup(id) {
                if !settings.presetToolbarButtons.contains(where: { $0.groupKey == id }) {
                    settings.presetToolbarButtons.append(PresetToolbarButton(groupKey: group.key, label: group.name, icon: group.icon))
                }
            }
        }
        rebuildPresetToolbar()
    }

    /// Developer/CI hooks: open upload / accounts / revert sheets for snapshot verification.
    private func demoAccount() -> OsmAccount {
        var account = OsmAccount()
        account.displayName = "Demo Mapper"
        account.authenticationMethod = .oauth2
        account.isActive = true
        return account
    }

    func debugOpenUploadSheet() {
        guard let window = window, window.attachedSheet == nil else { return }
        let document = session.document
        guard let preview = try? OsmChangeSerializer.build(document: document, changesetId: 0) else { return }
        let controller = OsmUploadWindowController(
            account: demoAccount(), preview: preview, document: document,
            previewFactory: { (try? OsmChangeSerializer.build(document: self.session.document, changesetId: 0)) ?? preview },
            metadataUpdater: { [weak self] feature, metadata in self?.session.setOsmMetadata(metadata, for: feature) ?? false },
            aiClient: BetterIdAiClient())
        uploadController = controller
        window.beginSheet(controller.window!, completionHandler: nil)
    }

    func debugOpenAccountsSheet() {
        guard window?.attachedSheet == nil else { return }
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("wosm-demo-accounts.json")
        let store = OsmAccountStore(fileURL: tempFile, credentialStore: MemoryCredentialStore())
        var demo = OsmAccount()
        demo.displayName = "Demo Mapper"
        demo.authenticationMethod = .oauth2
        demo.isActive = true
        try? store.saveAccount(demo, secret: "demo-token")
        let controller = OsmAccountsController(store: store)
        accountsController = controller
        window?.beginSheet(controller.window!, completionHandler: nil)
    }

    func debugOpenRevertSheet() {
        guard let window = window, window.attachedSheet == nil else { return }
        let account = demoAccount()
        let credential = OsmAccountCredential(method: .oauth2, userName: account.displayName, secret: "demo-token")
        let controller = OsmRevertController(account: account, credential: credential)
        revertController = controller
        window.beginSheet(controller.window!, completionHandler: nil)
    }

    var debugDownloadController: OSMDownloadController? { downloadController }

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

    @objc func focusFeatureSearch(_ sender: Any?) {
        if !isRightPanelVisible { toggleRightPanel(nil) }
        panel.focusFeatureSearch()
    }

    @objc func editTagsSelected(_ sender: Any?) {
        if !isRightPanelVisible { toggleRightPanel(nil) }
        panel.focusTagEditor()
    }

    @objc func createRelationFromSelection(_ sender: Any?) {
        showStatus("Relation editing is not implemented in this build")
    }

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
        settings.workbenchLayout.isRightPanelVisible = isRightPanelVisible
        panel.root.isHidden = !isRightPanelVisible
        panelSplitter.isHidden = !isRightPanelVisible
        centerToSplitter.isActive = false
        splitterToPanel.isActive = false
        centerTrailingToContent.isActive = false
        panelTrailingToContent.isActive = false
        if isRightPanelVisible {
            centerToSplitter.isActive = true
            splitterToPanel.isActive = true
            panelTrailingToContent.isActive = true
            panelWidthConstraint.constant = CGFloat(settings.workbenchLayout.rightPanelWidth)
        } else {
            panelWidthConstraint.constant = 0
            centerTrailingToContent.isActive = true
            panelTrailingToContent.isActive = true
        }
        viewportFrame.needsDisplay = true
        canvas.needsDisplay = true
        canvasViewportDidChange()
    }

    var currentPanelWidth: CGFloat {
        settings.workbenchLayout.rightPanelWidth
    }

    func setPanelWidth(_ width: CGFloat) {
        let clamped = min(max(width, CGFloat(WorkbenchLayoutSettings.minRightPanelWidth)), CGFloat(WorkbenchLayoutSettings.maxRightPanelWidth))
        settings.workbenchLayout.rightPanelWidth = Double(clamped)
        panelWidthConstraint.constant = clamped
        panelSplitter.needsDisplay = true
        canvas.needsDisplay = true
    }

    func panelWidthDidFinishChanging() {
        AppSettingsService.save(settings)
        updateStatusSummary()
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

    @objc func panTool(_ sender: Any?) { setMode(.pan) }
    @objc func selectTool(_ sender: Any?) { setMode(.select) }
    @objc func boxSelectTool(_ sender: Any?) { setMode(.boxSelect) }
    @objc func drawLineTool(_ sender: Any?) {
        setMode(.drawLine)
        showStatus("Draw line: click to add vertices, click the first vertex to close, double-click or Enter to finish, Esc cancels.")
    }
    @objc func drawAreaTool(_ sender: Any?) { drawLineTool(nil) }
    @objc func addPointTool(_ sender: Any?) { setMode(.addPoint); showStatus("Add point: click on the map to place a node.") }
    @objc func moveTool(_ sender: Any?) { setMode(.move); showStatus("Move mode: drag selected features to move them.") }
    @objc func rotateTool(_ sender: Any?) { setMode(.rotate); showStatus("Rotate mode: select features, then drag around them to rotate.") }

    @objc func addPointAtCenterAction(_ sender: Any?) {
        let center = GeoPoint(longitude: canvas.centerLon, latitude: canvas.centerLat)
        let docCenter = canvas.displayTransform.displayToDocument(center)
        session.addPointFeature(at: docCenter)
        showStatus("Added point at map center")
    }

    private func notAvailable(_ feature: String) {
        showStatus("\(feature) is not implemented in this build")
    }
    @objc func penTool(_ sender: Any?) { notAvailable("Pen tool") }
    @objc func buildingTool(_ sender: Any?) { notAvailable("Building tool") }
    @objc func magicWandTool(_ sender: Any?) { notAvailable("Magic wand") }
    @objc func quickSelectTool(_ sender: Any?) { notAvailable("Quick select") }
    @objc func extrudeTool(_ sender: Any?) { notAvailable("Extrude mode") }
    @objc func revertOsmChangeset(_ sender: Any?) {
        guard window?.attachedSheet == nil else { return }
        requireOsmAccount { [weak self] account, credential in
            guard let self = self, let window = self.window, window.attachedSheet == nil else { return }
            let controller = OsmRevertController(account: account, credential: credential)
            self.revertController = controller
            controller.onNotify = { [weak self] message, isError in
                self?.showToast(title: L10n.t("Osm.Revert.Title"), message: message, isError: isError, duration: 8)
            }
            controller.onCompleted = { [weak self] outcome in
                guard let self = self else { return }
                let message = outcome.uploadWarning ?? OSMMessageFormat.format(L10n.t("Osm.Revert.UploadNotification"), [String(outcome.revertedChangesetId), String(outcome.uploadedChangesetId)])
                self.showStatus(message)
                self.showToast(title: L10n.t("Osm.Revert.Title"), message: message, isError: outcome.uploadWarning != nil, duration: 8)
            }
            window.beginSheet(controller.window!) { [weak self] _ in
                self?.revertController = nil
            }
        }
    }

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

    // MARK: - Imagery sources and layer manager

    /// Imagery ▸ Imagery options…: opens the Tile sources tab of the settings window.
    @objc func imageryOptions(_ sender: Any?) {
        openSettings(section: .sources)
    }

    /// Imagery ▸ <source>: adds the chosen tile source as an imagery layer.
    @objc func addImagerySourceMenuItem(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        addImagerySource(named: name)
    }

    func addImagerySource(named name: String) {
        guard let source = settings.tileSources.first(where: { $0.name == name }) else { return }
        addImageLayer(source)
    }

    /// Adds a tile source as an imagery layer (reusing an existing layer for the same source): inserted at
    /// index 0 with the source's default visibility, the current primary layer is preserved, settings are saved.
    func addImageLayer(_ source: TileSourcePreset) {
        let resolved = settings.tileSources.first { $0 === source }
            ?? settings.tileSources.first { $0.name == source.name }
            ?? source
        guard (try? TileSource(preset: resolved)) != nil else {
            showOsmAlert(title: L10n.t("Common.Warning"), message: L10n.t("Main.UnsupportedLegacySource"), style: .warning)
            return
        }
        var layer = settings.imageLayers.first {
            $0.kind == .raster && !$0.isReferenceImage
                && ($0.sourceName == resolved.name || (!resolved.source.isEmpty && $0.source == resolved.source))
        }
        if layer == nil {
            let created = MapImageLayer.fromSource(resolved)
            created.isVisible = resolved.isVisible
            settings.imageLayers.insert(created, at: 0)
            layer = created
        }
        AppSettingsService.ensureDefaults(settings)
        AppSettingsService.save(settings)
        applySettingsToCanvas()
        panel.reloadLayers()
        updateActiveLayerLabel()
        canvas.needsDisplay = true
        updateStatusSummary()
    }

    /// Tools ▸ Layers…: modal layer manager for adding/removing/loading custom XYZ/TMS layer URLs.
    @objc func showLayersWindow(_ sender: Any?) {
        guard layersController == nil, let window = window, window.attachedSheet == nil else { return }
        let controller = LayersWindowController()
        guard let sheet = controller.window else { return }
        layersController = controller
        window.beginSheet(sheet) { [weak self, weak controller] response in
            guard let self = self else { return }
            let pending = controller?.pendingLoad
            self.layersController = nil
            guard response == .OK, let load = pending, !load.url.isEmpty else { return }
            if load.type.isEmpty {
                self.loadMapFromUrl(load.url)
            } else {
                self.loadLayer(type: load.type, url: load.url)
            }
        }
    }

    /// Loads a map from an imagery URL (blank type prefix → XYZ, matching the original `LoadMapFromUrl`).
    func loadMapFromUrl(_ url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let source = getOrCreateCustomSource(baseName: L10n.t("Main.CustomSource"), sourceUrl: trimmed)
        addImageLayer(source)
    }

    /// Loads a layer with a type prefix (XYZ/TMS) and URL (`LoadLayer` in the original).
    func loadLayer(type: String, url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = MainWindowController.normalizeLayerSource(type: type, url: trimmed)
        let source = getOrCreateCustomSource(baseName: L10n.t("Main.CustomLayer"), sourceUrl: normalized)
        addImageLayer(source)
    }

    /// Prepends `type:` (default `xyz`) when the URL starts with http(s):// and lower-cases the prefix.
    static func normalizeLayerSource(type: String, url: String) -> String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return trimmed }
        let trimmedType = type.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = trimmedType.isEmpty ? "xyz" : trimmedType.lowercased()
        return "\(prefix):\(trimmed)"
    }

    /// Reuses a tile source with the same URL or creates a unique-named custom source (with the
    /// non-WGS84/proprietary safety warning), saves settings and refreshes the Imagery menu.
    func getOrCreateCustomSource(baseName: String, sourceUrl: String) -> TileSourcePreset {
        if let existing = settings.tileSources.first(where: { $0.source == sourceUrl }) { return existing }
        let source = TileSourcePreset(
            name: TileSourceNameService.createUniqueName(settings.tileSources, baseName: baseName),
            source: sourceUrl,
            mapMaxZoom: GeoConverter.maxZoom,
            imageMaxZoom: GeoConverter.maxZoom,
            isKnownSource: false,
            attributionText: "",
            attributionUrl: "",
            isVisible: true)
        let warning = TileSourceSafetyService.getWarningKind(name: source.name, source: source.source)
        if warning != .none {
            showOsmAlert(title: L10n.t("Common.Warning"), message: TileSourceSafetyService.getWarningMessage(warning), style: .warning)
        }
        settings.tileSources.append(source)
        AppSettingsService.save(settings)
        (NSApp.delegate as? AppDelegate)?.rebuildMenus()
        return source
    }

    /// Developer/CI hook: opens the layer manager sheet for snapshot verification.
    func debugOpenLayersWindow() {
        showLayersWindow(nil)
    }

    // MARK: - Settings / Help / dialogs

    @objc func openSettings(_ sender: Any?) {
        openSettings(section: .appearance)
    }

    func openSettings(section: SettingsSection) {
        guard settingsController == nil, let window = window else { return }
        let controller = SettingsWindowController(settings: settings.clone(), section: section)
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
        settings = updated
        AppSettingsService.ensureDefaults(settings)
        // Settings may have changed tile sources manually; start tile health/failover tracking fresh.
        tileHealthByKey.removeAll()
        tileFailoverTriedSources.removeAll()
        tileFailoverExhausted.removeAll()
        LocalizationService.shared.applyLanguage(settings.languageId)
        ThemeService.shared.applyTheme(settings.themeId)
        if let error = AppSettingsService.saveReturningError(settings) {
            Alerts.showError(on: window, title: L10n.t("Common.Error"), message: error.localizedDescription)
        }
        applySettingsToCanvas()
        syncDataLayerEntry()
        applyThemeToUI()
        panel.refreshAll()
        rebuildPresetToolbar()
        (NSApp.delegate as? AppDelegate)?.rebuildMenus()
        canvas.clearTileCaches()
        updateWindowTitle()
        updateStatusSummary()
        updateActiveLayerLabel()
        showStatus("Settings saved")
    }

    private func applyThemeToUI() {
        ThemeUI.applyWindowAppearance(to: window)
        window?.backgroundColor = ThemeUI.window
        for view in [rootView, toolbarRow, contentRow, railView] { view?.background = ThemeUI.window; view?.needsDisplay = true }
        centerArea?.background = ThemeUI.surfaceAlt
        centerArea?.needsDisplay = true
        viewportFrame?.background = ThemeUI.mapBackground
        viewportFrame?.needsDisplay = true
        statusBar?.background = ThemeUI.surface
        statusBar?.needsDisplay = true
        docStatusLabel?.textColor = ThemeUI.text
        for label in [measurementLabel, pointerLabel, selectionCountLabel, activeLayerLabel, modeStatusLabel] { label?.textColor = ThemeUI.mutedText }
        panel.root.background = ThemeUI.window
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
            canvas.zoom = max(canvas.zoom, 16)
            canvas.needsDisplay = true
            canvasViewportDidChange()
        }
        window?.makeFirstResponder(canvas)
    }

    // MARK: - Presets (panel, apply dialog, toolbar)

    /// View ▸ Draw boundaries of downloaded data: toggles the orange hatch outside the download bounds.
    @objc func toggleDownloadedArea(_ sender: Any?) {
        let previous = settings.showDownloadedArea
        let isEnabled = !previous
        settings.showDownloadedArea = isEnabled
        guard AppSettingsService.save(settings) else {
            settings.showDownloadedArea = previous
            return
        }
        canvas.showDownloadedArea = isEnabled
        canvas.needsDisplay = true
        (sender as? NSMenuItem)?.state = isEnabled ? .on : .off
    }

    /// Keeps checkable menu items in sync with the current settings (AppKit does not auto-toggle state).
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleDownloadedArea(_:)) {
            menuItem.state = settings.showDownloadedArea ? .on : .off
        }
        return true
    }

    /// Presets ▸ Open presets panel: shows the right panel, expands the preset expander and focuses its search box.
    @objc func showPresetsPanel(_ sender: Any?) {
        if !isRightPanelVisible { toggleRightPanel(nil) }
        panel.showPresetPanel()
    }

    /// Presets ▸ Preset toolbar…: modal setup window editing a clone of the pinned button list.
    @objc func showPresetToolbarSetup(_ sender: Any?) {
        guard presetSetupController == nil, let window = window else { return }
        let controller = PresetToolbarSetupWindowController(current: settings.presetToolbarButtons, presets: presetService)
        guard let sheet = controller.window else { return }
        presetSetupController = controller
        window.beginSheet(sheet) { [weak self, weak controller] response in
            guard let self = self else { return }
            if response == .OK, let controller = controller, controller.changed {
                self.settings.presetToolbarButtons = controller.result
                AppSettingsService.save(self.settings)
                self.rebuildPresetToolbar()
            }
            self.presetSetupController = nil
        }
    }

    /// Filters the selection by the preset's supported geometries, opens the field dialog and applies the
    /// resulting tag patch as one undo step.
    func applyPresetToSelection(_ preset: TagPreset) {
        let selected = session.selectedFeatures
        if selected.isEmpty {
            showOsmAlert(title: L10n.t("Main.Presets.MismatchTitle"), message: L10n.t("Main.Presets.SelectFeatureFirst"), style: .informational)
            return
        }
        let targets = selected.filter { TagPresetCatalog.supportsGeometry(preset, $0.geometryType) }
        if targets.isEmpty {
            showPresetGeometryMismatch(preset)
            return
        }
        guard presetApplyController == nil, let window = window else { return }
        let dialog = PresetApplyWindowController(preset: preset, features: targets)
        guard let sheet = dialog.window else { return }
        presetApplyController = dialog
        window.beginSheet(sheet) { [weak self, weak dialog] response in
            guard let self = self else { return }
            self.presetApplyController = nil
            guard response == .OK, let dialog = dialog else { return }
            let patch = TagPresetApplicationService.buildTagPatch(preset, dialog.fieldValues)
            _ = self.session.applyTagPatch(patch, to: targets)
            self.panel.refreshAll()
            self.canvas.needsDisplay = true
        }
    }

    private func showPresetGeometryMismatch(_ preset: TagPreset) {
        let message = OSMMessageFormat.format(L10n.t("Main.Presets.MismatchMessage"), [
            preset.displayName,
            describeGeometries(preset.geometries),
            describeSelectionGeometries(),
        ])
        showOsmAlert(title: L10n.t("Main.Presets.MismatchTitle"), message: message, style: .warning)
    }

    private func describeGeometries(_ geometries: TagPresetGeometry) -> String {
        var labels: [String] = []
        if geometries.contains(.point) { labels.append(L10n.t("Main.Presets.GeometryPoint")) }
        if geometries.contains(.line) { labels.append(L10n.t("Main.Presets.GeometryLine")) }
        if geometries.contains(.area) { labels.append(L10n.t("Main.Presets.GeometryArea")) }
        return labels.isEmpty ? L10n.t("Main.Presets.GeometryNone") : labels.joined(separator: ", ")
    }

    private func describeSelectionGeometries() -> String {
        let selected = session.selectedFeatures
        let ordered: [(MapGeometryType, String)] = [
            (.point, L10n.t("Main.Presets.GeometryPoint")),
            (.lineString, L10n.t("Main.Presets.GeometryLine")),
            (.polygon, L10n.t("Main.Presets.GeometryArea")),
        ]
        var groups: [String] = []
        for (type, label) in ordered {
            let count = selected.filter { $0.geometryType == type }.count
            if count > 0 { groups.append("\(label) (\(count))") }
        }
        return groups.joined(separator: ", ")
    }

    /// Adds the preset to the toolbar (deduplicated by preset ID) and saves the settings immediately.
    func pinPreset(_ preset: TagPreset) {
        if settings.presetToolbarButtons.contains(where: { $0.presetId == preset.id }) {
            rebuildPresetToolbar()
            return
        }
        settings.presetToolbarButtons.append(PresetToolbarButton(presetId: preset.id, label: preset.name, icon: preset.icon))
        AppSettingsService.save(settings)
        rebuildPresetToolbar()
    }

    private func removePresetToolbarButton(id: String) {
        let before = settings.presetToolbarButtons.count
        settings.presetToolbarButtons.removeAll { $0.id == id }
        if before == settings.presetToolbarButtons.count { return }
        AppSettingsService.save(settings)
        rebuildPresetToolbar()
    }

    /// Rebuilds the pinned preset toolbar from `settings.presetToolbarButtons`; stale entries are skipped.
    private func rebuildPresetToolbar() {
        guard presetToolbarPanel != nil, presetToolbarSeparator != nil else { return }
        for view in presetToolbarPanel.arrangedSubviews {
            presetToolbarPanel.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let actions = PresetToolbarService.resolve(settings.presetToolbarButtons, presetService)
        let hasActions = !actions.isEmpty
        presetToolbarPanel.isHidden = !hasActions
        presetToolbarSeparator.isHidden = !hasActions
        guard hasActions else { return }
        for action in actions {
            presetToolbarPanel.addArrangedSubview(makePresetToolbarButton(action))
        }
    }

    private func presetDisplayLabel(_ action: PresetToolbarAction) -> String {
        return action.preset?.displayName ?? action.group?.displayName ?? action.label
    }

    private func makePresetToolbarButton(_ action: PresetToolbarAction) -> PresetToolbarButtonView {
        let displayLabel = presetDisplayLabel(action)
        let button = PresetToolbarButtonView()
        button.isBordered = false
        button.translatesAutoresizingMaskIntoConstraints = false
        button.toolTip = action.kind == .group
            ? OSMMessageFormat.format(L10n.t("PresetToolbar.GroupTooltip"), [displayLabel, String(action.groupPresets.count)])
            : OSMMessageFormat.format(L10n.t("PresetToolbar.ItemTooltip"), [displayLabel])
        button.setAccessibilityLabel(displayLabel)
        var iconImage: NSImage?
        if let kind = PresetIconCatalog.resolve(icon: action.icon, name: action.label) {
            iconImage = LucideIcon.image(PresetIconCatalog.assetName(forKind: kind), size: 18)
        }
        if let iconImage = iconImage {
            button.image = iconImage
            button.imagePosition = .imageOnly
            if #available(macOS 10.14, *) {
                button.contentTintColor = ThemeUI.text
            }
        } else {
            let shortLabel = String(displayLabel.prefix(3))
            button.attributedTitle = NSAttributedString(
                string: shortLabel,
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: ThemeUI.text])
            button.alignment = .center
            button.imagePosition = .noImage
        }
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 34),
            button.heightAnchor.constraint(equalToConstant: 34),
        ])
        button.onLeftClick = { [weak self, weak button] in
            guard let self = self else { return }
            if action.kind == .single, let preset = action.preset {
                self.applyPresetToSelection(preset)
            } else if let button = button {
                let menu = self.makePresetToolbarMenu(for: action)
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 1), in: button)
            }
        }
        button.onRightClick = { [weak self, weak button] event in
            guard let self = self, let button = button else { return }
            let menu = self.makePresetToolbarContextMenu(for: action)
            NSMenu.popUpContextMenu(menu, with: event, for: button)
        }
        return button
    }

    /// Group menu: disabled header, separator, then one item per preset in the group (in flattened order).
    private func makePresetToolbarMenu(for action: PresetToolbarAction) -> NSMenu {
        let menu = NSMenu()
        guard action.kind == .group else { return menu }
        let header = NSMenuItem(title: presetDisplayLabel(action), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        for preset in action.groupPresets {
            let item = NSMenuItem(title: preset.displayName, action: #selector(presetToolbarMenuItemChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = PresetMenuItemBox(preset)
            menu.addItem(item)
        }
        return menu
    }

    /// Right-click menu: group → header + items; single → "Remove from toolbar".
    private func makePresetToolbarContextMenu(for action: PresetToolbarAction) -> NSMenu {
        if action.kind == .group { return makePresetToolbarMenu(for: action) }
        let menu = NSMenu()
        let remove = NSMenuItem(title: L10n.t("PresetToolbar.RemoveFromToolbar"), action: #selector(removePresetToolbarButtonAction(_:)), keyEquivalent: "")
        remove.target = self
        remove.representedObject = action.buttonId
        menu.addItem(remove)
        return menu
    }

    @objc private func presetToolbarMenuItemChosen(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? PresetMenuItemBox else { return }
        applyPresetToSelection(box.preset)
    }

    @objc private func removePresetToolbarButtonAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        removePresetToolbarButton(id: id)
    }

    @objc func showHelp(_ sender: Any?) {
        if helpController == nil { helpController = HelpWindowController() }
        helpController?.showWindow(nil)
        helpController?.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Toasts (bottom-right overlay, max 4)

    func showToast(title: String?, message: String, isError: Bool, duration: TimeInterval? = nil) {
        let toast = ThemedView()
        toast.background = ThemeUI.surface
        toast.drawsBorder = true
        toast.cornerRadius = 3
        toast.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(wrappingLabelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = NSFont.systemFont(ofSize: 12)
        label.textColor = isError ? ThemeUI.error : ThemeUI.text
        label.maximumNumberOfLines = 0
        if let title = title, !title.isEmpty {
            let attributed = NSMutableAttributedString(string: title + "\n", attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: isError ? ThemeUI.error : ThemeUI.text])
            attributed.append(NSAttributedString(string: message, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: isError ? ThemeUI.error : ThemeUI.text]))
            label.attributedStringValue = attributed
        } else {
            label.stringValue = message
        }
        toast.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: toast.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: toast.bottomAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: toast.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: toast.trailingAnchor, constant: -12),
            toast.widthAnchor.constraint(lessThanOrEqualToConstant: 620),
        ])
        toasts.append(toast)
        toastStack.addArrangedSubview(toast)
        while toasts.count > 4 {
            let oldest = toasts.removeFirst()
            toastStack.removeArrangedSubview(oldest)
            oldest.removeFromSuperview()
        }
        let lifetime = duration ?? (isError ? 30 : 6)
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime) { [weak self, weak toast] in
            guard let self = self, let toast = toast else { return }
            self.toasts.removeAll { $0 === toast }
            self.toastStack.removeArrangedSubview(toast)
            toast.removeFromSuperview()
        }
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
                setMode(.select)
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
            addPointAtCenterAction(nil)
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
            notAvailable("Magic wand / quick-select")
            return true
        case "p", "c", "j":
            notAvailable("Topology tool '\(chars.uppercased())'")
            return true
        default:
            return false
        }
    }

    /// Applies a typed command: `r<deg>` rotate, `mx<n>y<n>` move (decimetres), `ex/ey/es` extrude.
    private func applyKeyboardCommand(_ raw: String) {
        let text = raw.lowercased().replacingOccurrences(of: " ", with: "")
        guard !text.isEmpty else { return }
        if text == "a" {
            if session.isDrafting { session.finishDraft(area: canvas.mode == .drawArea) }
            return
        }
        if text == "r" { return }
        if text.hasPrefix("r"), let degrees = Double(text.dropFirst()) {
            session.rotateSelected(degrees: degrees)
            showStatus("Rotated selection by \(degrees)°")
            return
        }
        if text.hasPrefix("m") {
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
            notAvailable("Extrude commands")
            return
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        settings.workbenchLayout.isRightPanelVisible = isRightPanelVisible
        AppSettingsService.save(settings)
    }

    // MARK: - Diagnostics / snapshot hooks

    /// One-line description of window/view visibility state, used by the WOSM_DIAG hook.
    func diagnosticsSummary() -> String {
        guard let window = window, let root = window.contentView else { return "no window" }
        let screen = window.screen?.visibleFrame ?? .zero
        var parts: [String] = []
        parts.append("bundle=\(Bundle.main.bundleIdentifier ?? "nil")")
        parts.append("active=\(NSApp.isActive) key=\(window.isKeyWindow) visible=\(window.isVisible) occlusion=\(window.occlusionState.rawValue)")
        parts.append("win=\(NSStringFromRect(window.frame)) screen=\(NSStringFromRect(screen))")
        parts.append("root=\(NSStringFromRect(root.frame)) flipped=\(root.isFlipped) subviews=\(root.subviews.count)")
        func rectInWindow(_ v: NSView) -> String {
            let r = v.convert(v.bounds, to: nil)
            return "\(NSStringFromRect(r))[\(v.subviews.count) sub, hidden=\(v.isHidden)]"
        }
        parts.append("toolbarInWin=\(rectInWindow(toolbarRow))")
        parts.append("railInWin=\(rectInWindow(railView))")
        parts.append("centerInWin=\(rectInWindow(centerArea))")
        parts.append("canvasInWin=\(rectInWindow(canvas))")
        parts.append("panelInWin=\(rectInWindow(panel.root))")
        parts.append("statusInWin=\(rectInWindow(statusBar))")
        parts.append("theme=\(ThemeService.shared.effectiveThemeId) zoom=\(canvas.zoom) draws=\(canvas.drawCallCount) tilesDrawn=\(canvas.tilesDrawnCount) featuresDrawn=\(canvas.vectorFeaturesDrawnCount)")
        return parts.joined(separator: " | ")
    }

    /// Recursive dump of the layer tree: frame, hidden, contents presence.
    func layerTreeDump() -> String {
        guard let root = window?.contentView, let layer = root.layer else { return "no layer" }
        var lines: [String] = []
        func dump(_ l: CALayer, _ depth: Int) {
            if lines.count > 60 { return }
            let indent = String(repeating: "  ", count: depth)
            let contents = l.contents != nil ? "contents=yes" : "contents=nil"
            lines.append("\(indent)\(String(describing: type(of: l))) frame=\(NSStringFromRect(l.frame)) hidden=\(l.isHidden) \(contents)")
            for sub in l.sublayers ?? [] { dump(sub, depth + 1) }
        }
        dump(layer, 0)
        return lines.joined(separator: "\n")
    }

    /// Developer/CI hook: selects the first feature (exercises tag editor + selection overlay).
    func debugSelectFirstFeature() {
        if let feature = session.activeLayer.features.first {
            session.select(feature, additive: false)
        }
    }

    var debugZoom: Int { canvas.zoom }
    var debugCanvasSize: String { "\(Int(canvas.bounds.width))x\(Int(canvas.bounds.height))" }

    /// Developer hook: returns the main visual components for snapshot capture.
    func snapshotComponents() -> [(String, NSView)] {
        let items: [(String, NSView)] = [("toolbar", toolbarRow), ("rail", railView), ("canvas", canvas), ("panel", panel.root), ("status", statusBar)]
        return items
    }
}

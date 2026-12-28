import AppKit
import WOSMCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var mainWindowController: MainWindowController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = AppSettingsService.load()
        AppSettingsService.ensureDefaults(settings)

        // Localization and theme must be ready before any window or menu is built.
        LocalizationService.shared.initialize(settings.languageId)
        ThemeService.shared.systemAppearanceProvider = {
            if #available(macOS 10.14, *) {
                let name = NSApp.effectiveAppearance.name
                if name == .darkAqua || name == .accessibilityHighContrastDarkAqua { return .dark }
                return .light
            }
            return .light
        }
        ThemeService.shared.initialize(themeId: settings.themeId)
        NotificationCenter.default.addObserver(self, selector: #selector(systemAppearanceChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)

        mainWindowController = MainWindowController(settings: settings)
        buildMenuBar()
        mainWindowController.showWindow(nil)
        presentMainWindow()
        // When launched from Xcode or a terminal (no app bundle), the first activation request
        // can be ignored by the window server; retry briefly so the window always comes forward.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.presentMainWindow() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.presentMainWindow() }

        if ProcessInfo.processInfo.environment["WOSM_DIAG"] == "1" {
            let logDiag = { (tag: String) in
                let line = "WOSM_DIAG[\(tag)] " + self.mainWindowController.diagnosticsSummary()
                FileHandle.standardError.write(Data((line + "\n").utf8))
            }
            logDiag("launch")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { logDiag("t+1s") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { logDiag("t+2.5s") }
        }

        // Always record a compact startup diagnostics line so Xcode/terminal/bundle runs can be compared.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self else { return }
            Logger.startup("startup diagnostics: " + self.mainWindowController.diagnosticsSummary())
        }

        // Developer/CI smoke-test hook: optionally open a file and write a PNG snapshot of the
        // window contents, then quit. Triggered only through environment variables.
        let env = ProcessInfo.processInfo.environment
        if let snapshotPath = env["WOSM_SNAPSHOT_PATH"] {
            if let file = env["WOSM_OPEN_FILE"], !file.isEmpty {
                mainWindowController.openFile(path: file)
            }
            let parseBounds: (String) -> GeoBounds? = { text in
                let parts = text.split(separator: ",").compactMap { Double($0) }
                guard parts.count == 4 else { return nil }
                return GeoBounds(minLongitude: parts[0], minLatitude: parts[1], maxLongitude: parts[2], maxLatitude: parts[3])
            }
            if let boundsText = env["WOSM_DOWNLOAD_BOUNDS"], let bounds = parseBounds(boundsText) {
                // The file import completes asynchronously; apply the bounds once the document is loaded.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    self.mainWindowController.debugSetDownloadBounds(bounds)
                }
            }
            if let sheetKind = env["WOSM_SHEET_PREVIEW"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    switch sheetKind {
                    case "upload": self.mainWindowController.debugOpenUploadSheet()
                    case "accounts": self.mainWindowController.debugOpenAccountsSheet()
                    case "revert": self.mainWindowController.debugOpenRevertSheet()
                    case "presetApply": self.mainWindowController.debugOpenPresetApplySheet()
                    case "presetToolbar": self.mainWindowController.debugOpenPresetToolbarSetup()
                    case "settings": self.mainWindowController.debugOpenSettings(section: .appearance)
                    case "settingsData": self.mainWindowController.debugOpenSettings(section: .data)
                    case "settingsGps": self.mainWindowController.debugOpenSettings(section: .gpsPoints)
                    case "settingsSources": self.mainWindowController.debugOpenSettings(section: .sources)
                    case "layers": self.mainWindowController.debugOpenLayersWindow()
                    default: break
                    }
                }
            }
            if let pinText = env["WOSM_PIN_PRESETS"], !pinText.isEmpty {
                let ids = pinText.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.mainWindowController.debugPinPresetIds(ids)
                }
            }
            if env["WOSM_PRESET_PANEL"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    self.mainWindowController.showPresetsPanel(nil)
                }
            }
            if env["WOSM_DOWNLOAD_PREVIEW"] == "1" || env["WOSM_DOWNLOAD_AUTO"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    self.mainWindowController.debugOpenDownloadSheet()
                }
                if let selectionText = env["WOSM_DOWNLOAD_SELECT"], let bounds = parseBounds(selectionText) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                        self.mainWindowController.debugDownloadController?.debugSetSelection(bounds)
                    }
                }
                if let rectText = env["WOSM_DOWNLOAD_SCREEN_RECT"] {
                    let parts = rectText.split(separator: ",").compactMap { Double($0) }
                    if parts.count == 4 {
                        let rect = NSRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            self.mainWindowController.debugDownloadController?.debugSetSelection(screenRect: rect)
                        }
                    }
                }
                if env["WOSM_DOWNLOAD_AUTO"] == "1" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                        self.mainWindowController.debugDownloadController?.debugStartDownload()
                    }
                }
            }
            if env["WOSM_SELECT_FIRST"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self.mainWindowController.debugSelectFirstFeature()
                }
            }
            let delay = Double(env["WOSM_SNAPSHOT_DELAY"] ?? "5") ?? 5
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if let window = self.mainWindowController.window, let view = window.contentView {
                    let bounds = view.bounds
                    if let rep = view.bitmapImageRepForCachingDisplay(in: bounds) {
                        view.cacheDisplay(in: bounds, to: rep)
                        if let data = rep.representation(using: .png, properties: [:]) {
                            try? data.write(to: URL(fileURLWithPath: snapshotPath))
                        }
                    }
                    // Render the Core Animation layer tree: this shows what the window server actually composites.
                    if let root = view.superview ?? Optional(view), let layer = root.layer {
                        let width = Int(root.bounds.width), height = Int(root.bounds.height)
                        if width > 0 && height > 0, let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                            layer.render(in: ctx)
                            if let image = ctx.makeImage() {
                                let rep = NSBitmapImageRep(cgImage: image)
                                if let data = rep.representation(using: .png, properties: [:]) {
                                    try? data.write(to: URL(fileURLWithPath: (snapshotPath as NSString).deletingPathExtension + "-layer.png"))
                                }
                            }
                        }
                    }
                    if let sheet = window.attachedSheet, let sheetFrame = sheet.contentView?.superview?.layer {
                        let sw = Int(sheetFrame.bounds.width), sh = Int(sheetFrame.bounds.height)
                        if sw > 0, sh > 0, let ctx = CGContext(data: nil, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                            sheetFrame.render(in: ctx)
                            if let image = ctx.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                                try? data.write(to: URL(fileURLWithPath: (snapshotPath as NSString).deletingPathExtension + "-sheet-layer.png"))
                            }
                        }
                    }
                    let directory = (snapshotPath as NSString).deletingPathExtension
                    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: nil)
                    for (name, component) in self.mainWindowController.snapshotComponents() {
                        component.layoutSubtreeIfNeeded()
                        let b = component.bounds
                        guard b.width > 0, b.height > 0, let partRep = component.bitmapImageRepForCachingDisplay(in: b) else { continue }
                        component.cacheDisplay(in: b, to: partRep)
                        if let data = partRep.representation(using: .png, properties: [:]) {
                            try? data.write(to: URL(fileURLWithPath: directory + "/" + name + ".png"))
                        }
                    }
                    let info = "zoom=\(self.mainWindowController.debugZoom) canvas=\(self.mainWindowController.debugCanvasSize) features=\(self.mainWindowController.session.activeLayer.features.count)\n"
                    try? info.write(toFile: directory + "/info.txt", atomically: true, encoding: .utf8)
                    try? (self.mainWindowController.diagnosticsSummary() + "\n\n" + self.mainWindowController.layerTreeDump()).write(toFile: directory + "/details.txt", atomically: true, encoding: .utf8)
                }
                if let window = self.mainWindowController.window, let sheet = window.attachedSheet {
                    window.endSheet(sheet)
                }
                NSApp.terminate(nil)
            }
        }
    }

    /// Brings the main window to the front using the activation API of the running system.
    /// `activate(ignoringOtherApps:)` is a no-op on macOS 14+, so newer systems use `activate()`.
    private func presentMainWindow() {
        guard let window = mainWindowController.window else { return }
        NSApp.setActivationPolicy(.regular)
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        mainWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func systemAppearanceChanged() {
        // Dark mode switches change the effective appearance on macOS 10.14+; re-apply "system".
        if ThemeService.shared.themeId == ThemeService.systemThemeId {
            ThemeService.shared.applyTheme(ThemeService.systemThemeId)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        mainWindowController.openFile(path: filename)
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { mainWindowController.showWindow(nil) }
        return true
    }

    // MARK: Menu bar

    /// Rebuilds the menu bar (called after a language change).
    func rebuildMenus() {
        buildMenuBar()
    }

    private func buildMenuBar() {
        let mainMenu = NSMenu()
        let target = mainWindowController as AnyObject

        // Application menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L10n.f("App.About", AppInfo.name), action: #selector(MainWindowController.showAbout(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = appMenu.addItem(withTitle: L10n.t("Common.Settings") + "…", action: #selector(MainWindowController.openSettings(_:)), keyEquivalent: ",")
        settingsItem.target = target
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L10n.t("Menu.Hide") == "Menu.Hide" ? "Hide \(AppInfo.name)" : L10n.t("Menu.Hide"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(AppInfo.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for item in appMenu.items where item.action != #selector(NSApplication.terminate(_:)) && item.target == nil && item.action != #selector(NSApplication.hide(_:)) && item.action != #selector(NSApplication.hideOtherApplications(_:)) && item.action != #selector(NSApplication.unhideAllApplications(_:)) {
            item.target = item.action == #selector(MainWindowController.showAbout(_:)) || item.action == #selector(MainWindowController.openSettings(_:)) ? mainWindowController : nil
        }
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        func addMenu(_ title: String, _ build: (NSMenu) -> Void) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            build(menu)
            item.submenu = menu
            mainMenu.addItem(item)
        }

        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [.command]) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
            item.target = target
            menu.addItem(item)
        }

        addMenu(L10n.t("Main.Menu.File")) { menu in
            add(menu, L10n.t("Main.Menu.New"), #selector(MainWindowController.newDocument(_:)), "n", [.command, .shift])
            add(menu, L10n.t("Main.Menu.Open") + "…", #selector(MainWindowController.openDocument(_:)), "o")
            menu.addItem(.separator())
            add(menu, L10n.t("Common.Save"), #selector(MainWindowController.saveDocument(_:)), "s")
            add(menu, L10n.t("Main.Menu.SaveAs") + "…", #selector(MainWindowController.saveDocumentAs(_:)), "s", [.command, .shift])
            add(menu, L10n.t("Main.Menu.ExportGpx") == "Main.Menu.ExportGpx" ? "Export GPX…" : L10n.t("Main.Menu.ExportGpx"), #selector(MainWindowController.exportGpx(_:)), "e")
            menu.addItem(.separator())
            add(menu, L10n.t("Osm.Download.Title") + "…", #selector(MainWindowController.showDownloadDialog(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .shift])
            add(menu, L10n.t("Main.Menu.AttachOsm") == "Main.Menu.AttachOsm" ? "Open OSM XML…" : L10n.t("Main.Menu.AttachOsm"), #selector(MainWindowController.openDocument(_:)), "o", [.command, .option])
            menu.addItem(.separator())
            let closeItem = NSMenuItem(title: L10n.t("Common.Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
            closeItem.keyEquivalentModifierMask = [.command]
            closeItem.target = nil
            menu.addItem(closeItem)
        }

        addMenu(L10n.t("Main.Menu.Edit")) { menu in
            add(menu, L10n.t("Main.Menu.Undo"), #selector(MainWindowController.undo(_:)), "z")
            add(menu, L10n.t("Main.Menu.Redo"), #selector(MainWindowController.redo(_:)), "z", [.command, .shift])
            menu.addItem(.separator())
            add(menu, L10n.t("Main.Menu.CopySelected"), #selector(MainWindowController.copyFeatures(_:)), "c")
            add(menu, L10n.t("Main.Menu.CutSelected") == "Main.Menu.CutSelected" ? "Cut" : L10n.t("Main.Menu.CutSelected"), #selector(MainWindowController.cutFeatures(_:)), "x")
            add(menu, L10n.t("Main.Menu.PasteFeatures"), #selector(MainWindowController.pasteFeatures(_:)), "v")
            add(menu, L10n.t("Main.Menu.PasteTags"), #selector(MainWindowController.pasteTags(_:)), "v", [.command, .shift])
            add(menu, L10n.t("Main.Menu.DuplicateSelected"), #selector(MainWindowController.duplicateFeatures(_:)), "d")
            menu.addItem(.separator())
            add(menu, L10n.t("Main.Menu.DeleteSelected"), #selector(MainWindowController.deleteSelection(_:)), "")
            add(menu, L10n.t("Main.Menu.HideSelected"), #selector(MainWindowController.hideSelected(_:)), "")
            add(menu, L10n.t("Main.Menu.ShowAll"), #selector(MainWindowController.showAllFeaturesAction(_:)), "")
            menu.addItem(.separator())
            add(menu, L10n.t("Main.Menu.SelectAll") == "Main.Menu.SelectAll" ? "Select All" : L10n.t("Main.Menu.SelectAll"), #selector(MainWindowController.selectAllFeatures(_:)), "a")
        }

        addMenu(L10n.t("Main.Menu.Presets") == "Main.Menu.Presets" ? "Presets" : L10n.t("Main.Menu.Presets")) { menu in
            add(menu, L10n.t("Main.Presets.ShowPanel") == "Main.Presets.ShowPanel" ? "Open presets panel" : L10n.t("Main.Presets.ShowPanel"), #selector(MainWindowController.showPresetsPanel(_:)), "")
            add(menu, L10n.t("Main.Menu.PresetToolbar") == "Main.Menu.PresetToolbar" ? "Preset toolbar…" : L10n.t("Main.Menu.PresetToolbar"), #selector(MainWindowController.showPresetToolbarSetup(_:)), "")
        }

        addMenu(L10n.t("Main.Menu.View")) { menu in
            add(menu, L10n.t("Main.Menu.ZoomIn") == "Main.Menu.ZoomIn" ? "Zoom In" : L10n.t("Main.Menu.ZoomIn"), #selector(MainWindowController.zoomIn(_:)), "+")
            add(menu, L10n.t("Main.Menu.ZoomOut") == "Main.Menu.ZoomOut" ? "Zoom Out" : L10n.t("Main.Menu.ZoomOut"), #selector(MainWindowController.zoomOut(_:)), "-")
            add(menu, L10n.t("Main.Menu.FitData"), #selector(MainWindowController.fitToData(_:)), "0")
            let downloadedArea = NSMenuItem(
                title: L10n.t("Main.Menu.DownloadedArea"),
                action: #selector(MainWindowController.toggleDownloadedArea(_:)),
                keyEquivalent: "")
            downloadedArea.target = target
            downloadedArea.state = mainWindowController.settings.showDownloadedArea ? .on : .off
            menu.addItem(downloadedArea)
            menu.addItem(.separator())
            add(menu, L10n.t("Main.Menu.TogglePanels"), #selector(MainWindowController.toggleRightPanel(_:)), "p", [.command, .option])
            add(menu, L10n.t("Main.Menu.ImageryOrder") == "Main.Menu.ImageryOrder" ? "Rotate Imagery Order" : L10n.t("Main.Menu.ImageryOrder"), #selector(MainWindowController.rotateImageryOrder(_:)), "`", [.command, .shift])
        }

        addMenu(L10n.t("Main.Menu.Imagery")) { menu in
            add(menu, L10n.t("Main.Menu.ImageryOptions"), #selector(MainWindowController.imageryOptions(_:)), "")
            menu.addItem(.separator())
            for source in mainWindowController.settings.tileSources {
                let item = NSMenuItem(title: source.name, action: #selector(MainWindowController.addImagerySourceMenuItem(_:)), keyEquivalent: "")
                item.target = target
                item.representedObject = source.name
                let supported = (try? TileSource(preset: source)) != nil
                item.isEnabled = supported
                if !supported { item.toolTip = L10n.t("Main.UnsupportedLegacySource") }
                menu.addItem(item)
            }
        }

        addMenu(L10n.t("Main.Menu.Tools")) { menu in
            add(menu, L10n.t("Main.Menu.PenTool") == "Main.Menu.PenTool" ? "Select" : "Select", #selector(MainWindowController.selectTool(_:)), "")
            add(menu, "Box Select", #selector(MainWindowController.boxSelectTool(_:)), "")
            add(menu, L10n.t("Main.Menu.DrawLine") == "Main.Menu.DrawLine" ? "Draw Line" : L10n.t("Main.Menu.DrawLine"), #selector(MainWindowController.drawLineTool(_:)), "")
            add(menu, L10n.t("Main.Menu.DrawArea") == "Main.Menu.DrawArea" ? "Draw Area" : L10n.t("Main.Menu.DrawArea"), #selector(MainWindowController.drawAreaTool(_:)), "")
            add(menu, L10n.t("Main.Menu.AddPoint") == "Main.Menu.AddPoint" ? "Add Point" : L10n.t("Main.Menu.AddPoint"), #selector(MainWindowController.addPointTool(_:)), "")
            add(menu, L10n.t("Main.Mode.Move") == "Main.Mode.Move" ? "Move Mode" : L10n.t("Main.Mode.Move"), #selector(MainWindowController.moveTool(_:)), "")
            add(menu, L10n.t("Main.Mode.Rotate") == "Main.Mode.Rotate" ? "Rotate Mode" : L10n.t("Main.Mode.Rotate"), #selector(MainWindowController.rotateTool(_:)), "")
            menu.addItem(.separator())
            add(menu, L10n.t("Main.Menu.OrthogonalizeSelected"), #selector(MainWindowController.orthogonalize(_:)), "")
            add(menu, L10n.t("Main.Align.Circle"), #selector(MainWindowController.alignCircle(_:)), "")
            add(menu, L10n.t("Main.Align.Line"), #selector(MainWindowController.alignLine(_:)), "")
            add(menu, L10n.t("Main.Align.Distribute"), #selector(MainWindowController.distribute(_:)), "")
            add(menu, L10n.t("Main.Align.Mirror"), #selector(MainWindowController.mirror(_:)), "")
            add(menu, L10n.t("Main.Align.CreateCircle"), #selector(MainWindowController.createCircle(_:)), "")
            add(menu, L10n.t("Main.Topology.Simplify"), #selector(MainWindowController.simplify(_:)), "")
            add(menu, L10n.t("Main.Topology.Reverse"), #selector(MainWindowController.reverseLines(_:)), "")
            menu.addItem(.separator())
            add(menu, L10n.t("Main.Menu.Layers"), #selector(MainWindowController.showLayersWindow(_:)), "")
            add(menu, L10n.t("Main.Menu.DataValidator") == "Main.Menu.DataValidator" ? "Data Validator…" : L10n.t("Main.Menu.DataValidator") + "…", #selector(MainWindowController.showDataValidator(_:)), "")
            add(menu, L10n.t("Osm.Accounts.Title"), #selector(MainWindowController.showAccounts(_:)), "")
            menu.addItem(.separator())
            add(menu, L10n.t("Common.Settings") + "…", #selector(MainWindowController.openSettings(_:)), ",")
        }

        addMenu(L10n.t("Main.Menu.Help")) { menu in
            add(menu, L10n.t("Main.Menu.HelpAbout"), #selector(MainWindowController.showHelp(_:)), "?", [.command, .shift])
        }

        NSApp.mainMenu = mainMenu

        // App menu items are static titles; refresh them for the active language.
        if let appMenu = mainMenu.items.first?.submenu {
            appMenu.items.first?.title = L10n.f("App.About", AppInfo.name)
            appMenu.items.first?.target = mainWindowController
            appMenu.items[2].title = L10n.t("Common.Settings") + "…"
            appMenu.items[2].target = mainWindowController
        }
    }
}

private extension NSMenu {
    @discardableResult
    func add(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        addItem(item)
        return item
    }
}

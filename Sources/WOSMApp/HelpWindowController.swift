import AppKit
import WOSMCore

/// Help & keyboard reference window.
final class HelpWindowController: NSWindowController {
    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 680),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = L10n.t("Main.Menu.HelpAbout")
        window.minSize = NSSize(width: 480, height: 320)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func text(_ key: String, fallback: String) -> String {
        let value = L10n.t(key)
        return value == key ? fallback : value
    }

    private func buildUI() {
        guard let window = window else { return }
        let root = ThemedView()
        root.background = ThemeUI.surface
        window.contentView = root

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = ThemeUI.surface
        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = true
        textView.backgroundColor = ThemeUI.surface
        textView.textColor = ThemeUI.text
        textView.font = NSFont.systemFont(ofSize: 12.5)
        textView.textContainerInset = NSSize(width: 18, height: 16)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = makeContent()
        scroll.documentView = textView
        root.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
    }

    private func makeContent() -> String {
        var lines: [String] = []
        lines.append("\(AppInfo.name) \(AppInfo.version) — macOS")
        lines.append("")
        lines.append("\(text("Help.Section.GetStarted", fallback: "Getting started"))")
        lines.append("  " + text("Help.GetStarted.Open", fallback: "Open or import map data from the File menu, then pan and zoom to inspect the area."))
        lines.append("  " + text("Help.GetStarted.Layers", fallback: "Use the layer panel to choose imagery and data layers, then adjust visibility and opacity."))
        lines.append("  " + text("Help.GetStarted.Save", fallback: "Save the current map with File > Save as after editing."))
        lines.append("  Supported import formats: GeoJSON, OSM XML, GPX, KML/KMZ, GML. Save as GeoJSON, OSM XML, GPX, KML or GML.")
        lines.append("")
        lines.append("\(text("Help.Section.MapEditing", fallback: "Map editing"))")
        lines.append("  Tools: Select (S), Box select (V), Draw line (A), Draw area, Add point, Move (M), Rotate (R).")
        lines.append("  Draw line: click to place vertices; snapping reuses existing vertices and segments; double-click or Enter finishes; Backspace removes the last vertex; Esc cancels.")
        lines.append("  Draw area: click around the outline, then click the first vertex or press Enter to close the ring.")
        lines.append("  Select: click a feature to select it (Shift toggles). Drag a selected feature to move it; drag a vertex handle to move the vertex and all connected vertices. Double-click a line segment to insert a vertex. Delete removes the hovered vertex or the selected features.")
        lines.append("  Typed commands (press keys, then Enter): r20 rotates 20° counter-clockwise; mx10 moves 1 m east; mx10y-5 moves 1 m east and 0.5 m south (decimetres); a finishes a draft line.")
        lines.append("  Geometry tools: Q orthogonalize, O align in circle, Shift+O create circle from two selected vertices, L align in line, Shift+B distribute, Shift+M mirror east-west.")
        lines.append("  Tag editor: select features and edit tags in the right panel (Add / Delete). ⌘C/⌘V copy and paste features, ⇧⌘V pastes copied tags.")
        lines.append("")
        lines.append("\(text("Help.Section.SourcesThemes", fallback: "Sources and themes"))")
        lines.append("  " + text("Help.SourcesThemes.Settings", fallback: "Configure imagery sources and application theme from Settings (⌘,)."))
        lines.append("  Imagery sources use XYZ/TMS templates such as https://tile.openstreetmap.org/{z}/{x}/{y}.png. Use the Layers panel to add a source as an imagery layer; Alt/Option-click not required — use the \"Add imagery\" menu.")
        lines.append("  Pan with the right mouse button (or two-finger scroll to pan and click-drag to pan with the middle button); scroll to zoom around the pointer; + / - / Page Up / Page Down also zoom; ⌘0 fits the map data.")
        lines.append("")
        lines.append("\(text("Help.Section.OsmPlugins", fallback: "OSM and plugins"))")
        lines.append("  File > Download OSM Data… (⇧⌘↓) fetches OpenStreetMap data for the visible bounding box from the OSM API (max 0.25 square degrees).")
        lines.append("  Editing plugins is not included in this build; OSM upload/accounts are planned for a later iteration.")
        lines.append("")
        lines.append("Keyboard reference (macOS uses ⌘ where Windows used Ctrl)")
        let shortcuts: [(String, String)] = [
            ("⌘O", "Open map file"),
            ("⌘S / ⇧⌘S", "Save / Save as"),
            ("⌘E", "Export GPX"),
            ("⇧⌘↓", "Download OSM data"),
            ("⌘Z / ⇧⌘Z (Ctrl+Y)", "Undo / Redo"),
            ("⌘C / ⌘X / ⌘V", "Copy / Cut / Paste features"),
            ("⇧⌘V", "Paste tags onto selection"),
            ("⌘D", "Duplicate selection"),
            ("⌘A", "Select all"),
            ("⌘0 / ⌘+ / ⌘-", "Fit data / Zoom in / Zoom out"),
            ("⌥⌘P", "Toggle right panel"),
            ("⌘,", "Settings"),
            ("S / V / A", "Select / Box select / Draw line"),
            ("R / M", "Rotate mode / Move mode"),
            ("Q / O / L", "Orthogonalize / Align circle / Align line"),
            ("Shift+B / Shift+M / Shift+O", "Distribute / Mirror / Create circle"),
            ("H", "Hide selected"),
            ("Delete / Backspace", "Delete hovered vertex or selected features"),
            ("Esc", "Cancel drawing / return to select mode"),
            ("← → ↑ ↓ / + / - / PgUp / PgDn", "Zoom out / Zoom in"),
            ("F1 / ⇧⌘?", "Help"),
        ]
        for (key, description) in shortcuts {
            lines.append("  \(key.padding(toLength: 30, withPad: " ", startingAt: 0)) \(description)")
        }
        lines.append("")
        lines.append("License: GNU General Public License v3.0. Map data © OpenStreetMap contributors (ODbL).")
        return lines.joined(separator: "\n")
    }
}

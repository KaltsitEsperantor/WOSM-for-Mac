import AppKit
import WOSMCore

extension RGBAColor {
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    func nsColor(alpha: Double) -> NSColor {
        NSColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }
}

/// Current theme palette and convenience colors for AppKit views.
enum ThemeUI {
    static var palette: ThemePalette { ThemeService.shared.palette }

    static var window: NSColor { palette.window.nsColor }
    static var surface: NSColor { palette.surface.nsColor }
    static var surfaceAlt: NSColor { palette.surfaceAlt.nsColor }
    static var text: NSColor { palette.text.nsColor }
    static var mutedText: NSColor { palette.mutedText.nsColor }
    static var border: NSColor { palette.border.nsColor }
    static var accent: NSColor { palette.accent.nsColor }
    static var selection: NSColor { palette.selection.nsColor }
    static var selectionText: NSColor { palette.selectionText.nsColor }
    static var mapBackground: NSColor { palette.mapBackground.nsColor }
    static var accentText: NSColor { palette.accentText.nsColor }
    static var error: NSColor { palette.error.nsColor }

    /// Makes standard AppKit controls (buttons, tables, template icons, scrollbars) follow the
    /// active WOSM theme's light/dark mode instead of the system appearance.
    static func applyWindowAppearance(to window: NSWindow?) {
        if #available(macOS 10.14, *) {
            let dark = ThemeService.shared.effectiveThemeId == "dark"
            window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        }
    }

    static func applyNavigationBarAppearance() {
        // Make standard NSToolbar/NavigationBar-style controls blend into the palette on 10.13 too.
        // The app draws its own palette; keep the Aqua control appearance on 10.13.
        _ = NSAppearance(named: .aqua)
    }
}

/// A plain view with a solid themed background.
final class ThemedView: NSView {
    var background: NSColor = ThemeUI.window { didSet { needsDisplay = true } }
    var drawsTopBorder = false
    var drawsBottomBorder = false
    var drawsBorder = false
    var cornerRadius: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // AppKit's layer-backed drawing passes a dirty rect in the window-sized shared backing
        // surface that extends beyond this view's bounds (macOS 26); without clipping, filling
        // dirtyRect would paint over sibling views across the whole window.
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        context.cgContext.clip(to: bounds)
        if cornerRadius > 0 || drawsBorder {
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
            background.setFill()
            path.fill()
            if drawsBorder {
                ThemeUI.border.setStroke()
                path.lineWidth = 1
                path.stroke()
            }
        } else {
            background.setFill()
            dirtyRect.intersection(bounds).fill()
        }
        ThemeUI.border.setFill()
        if drawsTopBorder {
            NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        }
        if drawsBottomBorder {
            NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        }
        context.restoreGraphicsState()
    }
}

extension NSTextField {
    static func label(_ text: String, size: CGFloat = 12, color: NSColor = ThemeUI.text, weight: NSFont.Weight = .regular) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = NSFont.systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }
}

extension NSButton {
    static func pushButton(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }
}

/// Simple alert helpers shown as sheets on the given window.
enum Alerts {
    static func showError(on window: NSWindow?, title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L10n.t("Common.Close"))
        if let window = window {
            alert.beginSheetModal(for: window, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }

    static func confirm(on window: NSWindow, title: String, message: String, confirmTitle: String, destructive: Bool = false, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = destructive ? .critical : .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: L10n.t("Common.Cancel"))
        alert.beginSheetModal(for: window) { response in
            completion(response == .alertFirstButtonReturn)
        }
    }
}

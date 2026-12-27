import Foundation

/// RGBA color in 0...1 components, independent of AppKit.
public struct RGBAColor: Equatable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// Parses `#RGB`, `#RRGGBB` or `#AARRGGBB` (the original WPF format).
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard let value = UInt64(text, radix: 16) else { return nil }
        switch text.count {
        case 6:
            red = Double((value >> 16) & 0xFF) / 255.0
            green = Double((value >> 8) & 0xFF) / 255.0
            blue = Double(value & 0xFF) / 255.0
            alpha = 1.0
        case 8:
            alpha = Double((value >> 24) & 0xFF) / 255.0
            red = Double((value >> 16) & 0xFF) / 255.0
            green = Double((value >> 8) & 0xFF) / 255.0
            blue = Double(value & 0xFF) / 255.0
        case 3:
            red = Double(((value >> 8) & 0xF) * 17) / 255.0
            green = Double(((value >> 4) & 0xF) * 17) / 255.0
            blue = Double((value & 0xF) * 17) / 255.0
            alpha = 1.0
        default:
            return nil
        }
    }

    public func withAlpha(_ alpha: Double) -> RGBAColor {
        RGBAColor(red: red, green: green, blue: blue, alpha: alpha)
    }
}

/// Semantic color tokens of the active theme.
public struct ThemePalette: Equatable {
    public var window: RGBAColor
    public var surface: RGBAColor
    public var surfaceAlt: RGBAColor
    public var text: RGBAColor
    public var mutedText: RGBAColor
    public var border: RGBAColor
    public var accent: RGBAColor
    public var accentText: RGBAColor
    public var selection: RGBAColor
    public var selectionText: RGBAColor
    public var mapBackground: RGBAColor
    public var error: RGBAColor

    public static let light = ThemePalette(
        window: RGBAColor(hex: "#F4F6F8")!, surface: RGBAColor(hex: "#FFFFFF")!,
        surfaceAlt: RGBAColor(hex: "#E9EDF2")!, text: RGBAColor(hex: "#171A1F")!,
        mutedText: RGBAColor(hex: "#5B6470")!, border: RGBAColor(hex: "#B8C0CA")!,
        accent: RGBAColor(hex: "#0067C0")!, accentText: RGBAColor(hex: "#FFFFFF")!,
        selection: RGBAColor(hex: "#CCE8FF")!, selectionText: RGBAColor(hex: "#171A1F")!,
        mapBackground: RGBAColor(hex: "#D8DEE6")!, error: RGBAColor(hex: "#C42B1C")!)

    public static let dark = ThemePalette(
        window: RGBAColor(hex: "#181A1D")!, surface: RGBAColor(hex: "#22252A")!,
        surfaceAlt: RGBAColor(hex: "#2D3137")!, text: RGBAColor(hex: "#F4F6F8")!,
        mutedText: RGBAColor(hex: "#B4BBC4")!, border: RGBAColor(hex: "#59616C")!,
        accent: RGBAColor(hex: "#4CC2FF")!, accentText: RGBAColor(hex: "#0B1B24")!,
        selection: RGBAColor(hex: "#155778")!, selectionText: RGBAColor(hex: "#FFFFFF")!,
        mapBackground: RGBAColor(hex: "#343A42")!, error: RGBAColor(hex: "#FF99A4")!)
}

public enum SystemAppearance: String {
    case light
    case dark
}

/// A theme definition from a built-in or installed `theme.json`.
public struct ThemeDefinition: Equatable {
    public var id: String
    public var name: String
    public var author: String
    public var version: String
    public var baseTheme: String
    public var colors: [String: String]
    public var palette: ThemePalette
    public var isBuiltIn: Bool
    public var fontFamily: String
    /// Description text (from `theme.json` or the theme's `README.md`).
    public var description: String
    /// Absolute path to the theme's `icon.png`, when present.
    public var iconPath: String?
    /// Absolute path to the theme folder (nil for built-in themes that are embedded).
    public var directoryPath: String?

    public init(
        id: String,
        name: String,
        author: String,
        version: String,
        baseTheme: String,
        colors: [String: String],
        isBuiltIn: Bool,
        fontFamily: String = "Segoe UI",
        description: String = "",
        iconPath: String? = nil,
        directoryPath: String? = nil
    ) {
        self.id = id
        self.name = name
        self.author = author
        self.version = version
        self.baseTheme = baseTheme
        self.colors = colors
        self.isBuiltIn = isBuiltIn
        self.fontFamily = fontFamily
        self.description = description
        self.iconPath = iconPath
        self.directoryPath = directoryPath
        var resolved = baseTheme.lowercased() == "dark" ? ThemePalette.dark : ThemePalette.light
        func color(_ key: String, _ current: inout RGBAColor) {
            if let hex = colors[key], let parsed = RGBAColor(hex: hex) { current = parsed }
        }
        color("window", &resolved.window)
        color("surface", &resolved.surface)
        color("surfaceAlt", &resolved.surfaceAlt)
        color("text", &resolved.text)
        color("mutedText", &resolved.mutedText)
        color("border", &resolved.border)
        color("accent", &resolved.accent)
        color("accentText", &resolved.accentText)
        color("selection", &resolved.selection)
        color("selectionText", &resolved.selectionText)
        color("mapBackground", &resolved.mapBackground)
        color("error", &resolved.error)
        self.palette = resolved
    }
}

/// Loads and applies themes; posts `didChangeNotification` when the active palette changes.
public final class ThemeService {
    public static let shared = ThemeService()
    public static let systemThemeId = "system"
    public static let didChangeNotification = Notification.Name("WOSM.themeDidChange")

    public private(set) var themeId: String = systemThemeId
    public private(set) var effectiveThemeId: String = "light"
    public private(set) var palette: ThemePalette = .light
    public private(set) var themes: [ThemeDefinition] = []

    /// Set by the app layer: reads the OS appearance. On macOS 10.13 this stays `.light`.
    public var systemAppearanceProvider: (() -> SystemAppearance)?

    private init() {}

    public func initialize(themeId: String?) {
        reloadCatalog()
        applyTheme(themeId)
    }

    public func applyTheme(_ themeId: String?) {
        let trimmed = (themeId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.themeId = trimmed.isEmpty ? ThemeService.systemThemeId : trimmed
        if themes.isEmpty { reloadCatalog() }
        if self.themeId.caseInsensitiveCompare(ThemeService.systemThemeId) == .orderedSame {
            let appearance = systemAppearanceProvider?() ?? .light
            let resolvedId = appearance == .dark ? "dark" : "light"
            effectiveThemeId = resolvedId
            palette = themes.first(where: { $0.id == resolvedId })?.palette ?? (appearance == .dark ? .dark : .light)
        } else if let theme = themes.first(where: { $0.id.caseInsensitiveCompare(self.themeId) == .orderedSame }) {
            effectiveThemeId = theme.id
            palette = theme.palette
        } else {
            effectiveThemeId = "light"
            palette = themes.first(where: { $0.id == "light" })?.palette ?? .light
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: ThemeService.didChangeNotification, object: self)
        }
    }

    /// Re-reads built-in themes from the bundle and third-party themes from `AppPaths.themesDirectory`.
    public func reloadCatalog() {
        var loaded: [ThemeDefinition] = []
        if let builtInDirectory = AppInfo.resourceDirectory("Themes")?.appendingPathComponent("BuiltIn", isDirectory: true) {
            for id in ["system", "light", "dark"] {
                let url = builtInDirectory.appendingPathComponent(id, isDirectory: true).appendingPathComponent("theme.json")
                if let definition = ThemeService.loadDefinition(from: url, isBuiltIn: true) {
                    loaded.append(definition)
                }
            }
        }
        let fm = FileManager.default
        if let entries = try? fm.contentsOfDirectory(at: AppPaths.themesDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for entry in entries {
                let manifest = entry.appendingPathComponent("theme.json")
                if let definition = ThemeService.loadDefinition(from: manifest, isBuiltIn: false),
                   !definition.id.isEmpty, !loaded.contains(where: { $0.id == definition.id }) {
                    loaded.append(definition)
                }
            }
        }
        themes = loaded
    }

    public func theme(withId id: String) -> ThemeDefinition? {
        themes.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    public static func loadDefinition(from url: URL, isBuiltIn: Bool) -> ThemeDefinition? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = object as? [String: Any] else { return nil }
        let directory = url.deletingLastPathComponent()
        let id = (dict["id"] as? String) ?? ""
        let name = (dict["name"] as? String) ?? id
        let author = (dict["author"] as? String) ?? ""
        let version = (dict["version"] as? String) ?? "1.0"
        let fontFamily = (dict["fontFamily"] as? String) ?? "Segoe UI"
        var base = (dict["baseTheme"] as? String) ?? "light"
        if id == "dark" { base = "dark" }
        var colors: [String: String] = [:]
        if let rawColors = dict["colors"] as? [String: Any] {
            for (key, value) in rawColors {
                if let hex = value as? String, ThemeService.isValidHexColor(hex) { colors[key] = hex }
            }
        }
        var description = (dict["description"] as? String) ?? ""
        let readme = directory.appendingPathComponent("README.md")
        if description.isEmpty, let text = try? String(contentsOf: readme, encoding: .utf8) {
            description = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let icon = directory.appendingPathComponent("icon.png")
        let iconPath = FileManager.default.fileExists(atPath: icon.path) ? icon.path : nil
        return ThemeDefinition(
            id: id,
            name: name,
            author: author,
            version: version,
            baseTheme: base,
            colors: colors,
            isBuiltIn: isBuiltIn,
            fontFamily: fontFamily,
            description: description,
            iconPath: iconPath,
            directoryPath: directory.path)
    }
}

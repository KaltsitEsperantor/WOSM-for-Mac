import Foundation
import WOSMNative

/// Raised when a theme cannot be validated, saved, imported or removed.
public struct ThemeValidationError: LocalizedError {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

public extension ThemeService {
    /// The 12 color tokens stored in every `theme.json`.
    static let colorTokenKeys: [String] = [
        "window", "surface", "surfaceAlt", "text", "mutedText", "border",
        "accent", "accentText", "selection", "selectionText", "mapBackground", "error",
    ]

    /// Token pairs that must keep a WCAG contrast ratio of at least 4.5:1.
    static let contrastPairs: [(foreground: String, background: String)] = [
        ("text", "window"), ("text", "surface"), ("mutedText", "surface"),
        ("accentText", "accent"), ("selectionText", "selection"),
    ]

    static let minimumContrastRatio = 4.5

    static func isValidHexColor(_ value: String) -> Bool {
        let characters = Array(value)
        guard characters.count == 7, characters[0] == "#" else { return false }
        return characters.dropFirst().allSatisfy { character in
            (character >= "0" && character <= "9") || (character >= "a" && character <= "f") || (character >= "A" && character <= "F")
        }
    }

    /// Default colors of a base appearance as `#RRGGBB` strings.
    static func defaultColors(forBase baseTheme: String) -> [String: String] {
        let palette = baseTheme.lowercased() == "dark" ? ThemePalette.dark : ThemePalette.light
        return [
            "window": hexString(palette.window),
            "surface": hexString(palette.surface),
            "surfaceAlt": hexString(palette.surfaceAlt),
            "text": hexString(palette.text),
            "mutedText": hexString(palette.mutedText),
            "border": hexString(palette.border),
            "accent": hexString(palette.accent),
            "accentText": hexString(palette.accentText),
            "selection": hexString(palette.selection),
            "selectionText": hexString(palette.selectionText),
            "mapBackground": hexString(palette.mapBackground),
            "error": hexString(palette.error),
        ]
    }

    static func hexString(_ color: RGBAColor) -> String {
        let red = Int((min(max(color.red, 0), 1) * 255).rounded())
        let green = Int((min(max(color.green, 0), 1) * 255).rounded())
        let blue = Int((min(max(color.blue, 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", red, green, blue)
    }

    static func contrastRatio(_ first: String, _ second: String) -> Double? {
        guard let l1 = relativeLuminance(first), let l2 = relativeLuminance(second) else { return nil }
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func relativeLuminance(_ hex: String) -> Double? {
        let characters = Array(hex)
        guard characters.count == 7, characters[0] == "#", let value = UInt32(String(characters.dropFirst()), radix: 16) else { return nil }
        func linear(_ channel: Double) -> Double {
            return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let red = linear(Double((value >> 16) & 0xFF) / 255.0)
        let green = linear(Double((value >> 8) & 0xFF) / 255.0)
        let blue = linear(Double(value & 0xFF) / 255.0)
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    /// Validates that all 12 tokens are `#RRGGBB` values and that the required text pairs reach 4.5:1 contrast.
    static func validatePaletteColors(_ colors: [String: String]) throws {
        var normalized: [String: String] = [:]
        for token in colorTokenKeys {
            guard let raw = colors[token]?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw ThemeValidationError("Theme color \"\(token)\" is missing.")
            }
            guard isValidHexColor(raw) else {
                throw ThemeValidationError("Theme color \"\(token)\" must use #RRGGBB (got \"\(raw)\").")
            }
            normalized[token] = raw
        }
        for pair in contrastPairs {
            guard let ratio = contrastRatio(normalized[pair.foreground]!, normalized[pair.background]!) else { continue }
            if ratio < minimumContrastRatio {
                throw ThemeValidationError(String(
                    format: "Insufficient contrast between \"%@\" and \"%@\" (%.2f:1, minimum %.1f:1).",
                    pair.foreground, pair.background, ratio, minimumContrastRatio))
            }
        }
    }
}

public extension ThemeService {
    private static let reservedThemeIds: Set<String> = ["system", "light", "dark"]

    /// Validates name/author/version and returns the trimmed manifest values.
    private static func validatedManifest(
        name: String, author: String, version: String, baseTheme: String, fontFamily: String, colors: [String: String]
    ) throws -> (name: String, author: String, version: String, baseTheme: String, fontFamily: String, colors: [String: String]) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(trimmedName.count) else {
            throw ThemeValidationError("Theme name must be 1–64 characters.")
        }
        let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(trimmedAuthor.count) else {
            throw ThemeValidationError("Theme author must be 1–64 characters.")
        }
        var trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedVersion.isEmpty { trimmedVersion = "1.0" }
        guard trimmedVersion.count <= 32 else {
            throw ThemeValidationError("Theme version must be at most 32 characters.")
        }
        let base = baseTheme.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "dark" ? "dark" : "light"
        let font = fontFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedFont = font.isEmpty ? "Segoe UI" : font
        guard resolvedFont.count <= 128 else {
            throw ThemeValidationError("Font family must be at most 128 characters.")
        }
        var trimmedColors: [String: String] = [:]
        for token in colorTokenKeys {
            trimmedColors[token] = colors[token]?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try validatePaletteColors(trimmedColors)
        return (trimmedName, trimmedAuthor, trimmedVersion, base, resolvedFont, trimmedColors)
    }

    private static func manifestDictionary(
        id: String, name: String, author: String, version: String, baseTheme: String, fontFamily: String,
        colors: [String: String], description: String?, backgroundImage: String?
    ) -> [String: Any] {
        var manifest: [String: Any] = [
            "schemaVersion": 1,
            "id": id,
            "name": name,
            "author": author,
            "version": version,
            "baseTheme": baseTheme,
            "fontFamily": fontFamily,
        ]
        var orderedColors: [String: String] = [:]
        for token in colorTokenKeys { orderedColors[token] = colors[token] ?? "" }
        manifest["colors"] = orderedColors
        if let description = description, !description.isEmpty { manifest["description"] = description }
        if let backgroundImage = backgroundImage, !backgroundImage.isEmpty { manifest["backgroundImage"] = backgroundImage }
        return manifest
    }

    private static func writeManifest(_ manifest: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try AtomicFile.write(data, to: url)
    }

    /// Creates a new user theme (when `existing` is nil) or updates an existing user theme in place.
    /// New themes copy `icon.png` / `README.md` from `source` when available; built-in IDs are never overwritten.
    @discardableResult
    func saveUserTheme(
        existing: ThemeDefinition?,
        source: ThemeDefinition?,
        name: String,
        author: String,
        version: String,
        baseTheme: String,
        fontFamily: String,
        colors: [String: String]
    ) throws -> ThemeDefinition {
        let values = try ThemeService.validatedManifest(
            name: name, author: author, version: version, baseTheme: baseTheme, fontFamily: fontFamily, colors: colors)
        if let existing = existing {
            guard !existing.isBuiltIn else {
                throw ThemeValidationError("Built-in themes cannot be edited in place; save a copy instead.")
            }
        }
        let id = existing?.id ?? ("custom-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        if ThemeService.reservedThemeIds.contains(id.lowercased()) {
            throw ThemeValidationError("The theme ID \"\(id)\" is reserved.")
        }
        let directory = AppPaths.themesDirectory.appendingPathComponent(id, isDirectory: true)
        let fileManager = FileManager.default
        if existing == nil {
            if fileManager.fileExists(atPath: directory.path) {
                throw ThemeValidationError("A theme folder named \"\(id)\" already exists.")
            }
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
            if let sourceDirectory = source?.directoryPath {
                let sourceURL = URL(fileURLWithPath: sourceDirectory, isDirectory: true)
                for asset in ["icon.png", "README.md"] {
                    let from = sourceURL.appendingPathComponent(asset)
                    let to = directory.appendingPathComponent(asset)
                    if fileManager.fileExists(atPath: from.path) {
                        try? fileManager.copyItem(at: from, to: to)
                    }
                }
            }
            if !fileManager.fileExists(atPath: directory.appendingPathComponent("README.md").path) {
                let readme = (source?.description.isEmpty == false ? source!.description : values.name) + "\n"
                try? Data(readme.utf8).write(to: directory.appendingPathComponent("README.md"))
            }
        } else {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        }
        let manifest = ThemeService.manifestDictionary(
            id: id, name: values.name, author: values.author, version: values.version,
            baseTheme: values.baseTheme, fontFamily: values.fontFamily, colors: values.colors,
            description: nil, backgroundImage: nil)
        try ThemeService.writeManifest(manifest, to: directory.appendingPathComponent("theme.json"))
        reloadCatalog()
        guard let saved = theme(withId: id) else {
            throw ThemeValidationError("The saved theme could not be loaded back.")
        }
        return saved
    }

    /// Removes an installed (non built-in) theme folder.
    func deleteTheme(_ theme: ThemeDefinition) throws {
        guard !theme.isBuiltIn, !ThemeService.reservedThemeIds.contains(theme.id.lowercased()) else {
            throw ThemeValidationError("Built-in themes cannot be removed.")
        }
        guard let directoryPath = theme.directoryPath else {
            throw ThemeValidationError("The theme folder could not be located.")
        }
        let directory = URL(fileURLWithPath: directoryPath, isDirectory: true).standardizedFileURL
        let root = AppPaths.themesDirectory.standardizedFileURL
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard directory.path.hasPrefix(rootPrefix), directory.path != root.path else {
            throw ThemeValidationError("The theme folder is outside the themes directory.")
        }
        try FileManager.default.removeItem(at: directory)
        reloadCatalog()
    }

    /// Installs a theme package (`.wosm-theme` / `.zip`) from disk and returns the installed theme.
    func importTheme(from url: URL) throws -> ThemeDefinition {
        let ext = url.pathExtension.lowercased()
        guard ext == "wosm-theme" || ext == "zip" else {
            throw ThemeValidationError("Choose a .wosm-theme or .zip theme package.")
        }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty, data.count <= 20 * 1024 * 1024 else {
            throw ThemeValidationError("The theme package must be between 1 byte and 20 MiB.")
        }
        var zipError: NSError?
        guard let rawEntries = WOSMZipReadEntries(data, 32 * 1024 * 1024, 64, &zipError) as? [[String: Any]] else {
            throw ThemeValidationError(zipError?.localizedDescription ?? "The theme package could not be read.")
        }
        var files: [String: Data] = [:]
        for entry in rawEntries {
            guard let rawName = entry["name"] as? String, let entryData = entry["data"] as? Data else { continue }
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
            guard !name.isEmpty, !name.hasPrefix("/"), !name.contains(":"), !name.contains("/"), name != ".", name != ".." else {
                throw ThemeValidationError("Unexpected file path \"\(rawName)\" in the theme package.")
            }
            guard files[name] == nil else {
                throw ThemeValidationError("Duplicate file \"\(name)\" in the theme package.")
            }
            files[name] = entryData
        }
        guard let manifestData = files["theme.json"], manifestData.count <= 64 * 1024 else {
            throw ThemeValidationError("The theme package is missing theme.json.")
        }
        guard let manifestObject = try? JSONSerialization.jsonObject(with: manifestData, options: []),
              let manifest = manifestObject as? [String: Any] else {
            throw ThemeValidationError("theme.json is not valid JSON.")
        }
        guard let schemaVersion = manifest["schemaVersion"] as? Int, schemaVersion == 1 else {
            throw ThemeValidationError("Unsupported theme schema version.")
        }
        let id = ((manifest["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard ThemeService.isValidThemeId(id) else {
            throw ThemeValidationError("Theme ID \"\(id)\" is invalid.")
        }
        guard !ThemeService.reservedThemeIds.contains(id.lowercased()) else {
            throw ThemeValidationError("Theme ID \"\(id)\" is reserved.")
        }
        let name = (manifest["name"] as? String) ?? ""
        let author = (manifest["author"] as? String) ?? ""
        let version = (manifest["version"] as? String) ?? "1.0"
        let base = (manifest["baseTheme"] as? String) ?? "light"
        let fontFamily = (manifest["fontFamily"] as? String) ?? "Segoe UI"
        var colors: [String: String] = [:]
        if let rawColors = manifest["colors"] as? [String: Any] {
            for (key, value) in rawColors {
                if let hex = value as? String { colors[key] = hex }
            }
        }
        let values = try ThemeService.validatedManifest(
            name: name, author: author, version: version, baseTheme: base, fontFamily: fontFamily, colors: colors)

        var backgroundEntry: String?
        if let declared = (manifest["backgroundImage"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !declared.isEmpty {
            let normalized = declared.replacingOccurrences(of: "\\", with: "/")
            guard files[normalized] != nil else {
                throw ThemeValidationError("The declared background image \"\(declared)\" is missing from the package.")
            }
            backgroundEntry = normalized
        }
        let allowed = Set(["theme.json", "icon.png", "README.md"] + (backgroundEntry.map { [$0] } ?? []))
        for fileName in files.keys where !allowed.contains(fileName) {
            throw ThemeValidationError("Undeclared file \"\(fileName)\" in the theme package.")
        }
        if themes.contains(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) {
            throw ThemeValidationError("A theme with ID \"\(id)\" is already installed.")
        }
        let directory = AppPaths.themesDirectory.appendingPathComponent(id, isDirectory: true)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: directory.path) {
            throw ThemeValidationError("A theme folder named \"\(id)\" already exists.")
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        let finalManifest = ThemeService.manifestDictionary(
            id: id, name: values.name, author: values.author, version: values.version,
            baseTheme: values.baseTheme, fontFamily: values.fontFamily, colors: values.colors,
            description: nil, backgroundImage: backgroundEntry == nil ? nil : "background.png")
        try ThemeService.writeManifest(finalManifest, to: directory.appendingPathComponent("theme.json"))
        if let icon = files["icon.png"], icon.count <= 1024 * 1024 {
            try icon.write(to: directory.appendingPathComponent("icon.png"))
        }
        if let readme = files["README.md"], readme.count <= 32 * 1024 {
            try readme.write(to: directory.appendingPathComponent("README.md"))
        }
        if let backgroundEntry = backgroundEntry, let background = files[backgroundEntry] {
            try background.write(to: directory.appendingPathComponent("background.png"))
        }
        reloadCatalog()
        guard let installed = theme(withId: id) else {
            throw ThemeValidationError("The imported theme could not be loaded.")
        }
        return installed
    }

    private static func isValidThemeId(_ id: String) -> Bool {
        let characters = Array(id)
        guard let first = characters.first, characters.count <= 64 else { return false }
        func isLowerAlphanumeric(_ character: Character) -> Bool {
            return (character >= "a" && character <= "z") || (character >= "0" && character <= "9")
        }
        guard isLowerAlphanumeric(first) else { return false }
        for character in characters.dropFirst() {
            if !(isLowerAlphanumeric(character) || character == "." || character == "-") { return false }
        }
        return true
    }
}

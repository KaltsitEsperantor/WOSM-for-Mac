import Foundation

public struct AppLanguage: Equatable {
    public let id: String
    public let displayName: String

    public init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

/// Localized string catalog loaded from the JSON files converted from the original
/// `Localization/Strings.*.xaml` resources. Falls back to English, then to the key itself.
public final class LocalizationService {
    public static let shared = LocalizationService()
    public static let systemLanguageId = "system"

    /// Posted on the main queue whenever `applyLanguage` changes the active language.
    public static let didChangeNotification = Notification.Name("WOSM.localizationDidChange")

    /// Maps culture names (case-insensitive) to bundled language ids.
    private static let cultureResourceNames: [String: String] = [
        "en": "en", "en-us": "en", "en-gb": "en",
        "zh-hans": "zh-Hans", "zh-cn": "zh-Hans", "zh-sg": "zh-Hans",
        "zh-hant": "zh-Hant", "zh-tw": "zh-Hant", "zh-hk": "zh-Hant", "zh-mo": "zh-Hant",
        "ja": "ja", "ja-jp": "ja",
        "de": "de", "de-de": "de",
        "ru": "ru", "ru-ru": "ru",
        "uk": "uk", "uk-ua": "uk",
        "be": "be", "be-by": "be",
        "ce": "ce", "ce-ru": "ce",
        "sr": "sr", "sr-rs": "sr", "sr-cyrl": "sr", "sr-cyrl-rs": "sr", "sr-latn": "sr", "sr-latn-rs": "sr",
    ]

    public let languages: [AppLanguage] = [
        AppLanguage(id: systemLanguageId, displayName: "Use system setting"),
        AppLanguage(id: "en", displayName: "English"),
        AppLanguage(id: "zh-Hans", displayName: "简体中文"),
        AppLanguage(id: "zh-Hant", displayName: "繁體中文"),
        AppLanguage(id: "ja", displayName: "日本語"),
        AppLanguage(id: "de", displayName: "Deutsch"),
        AppLanguage(id: "ru", displayName: "Русский"),
        AppLanguage(id: "uk", displayName: "Українська"),
        AppLanguage(id: "be", displayName: "Беларуская"),
        AppLanguage(id: "ce", displayName: "Нохчийн мотт"),
        AppLanguage(id: "sr", displayName: "Српски"),
    ]

    /// Language preference id ("system" or a canonical language id).
    public private(set) var languageId: String = systemLanguageId
    /// Concrete language id currently loaded ("en", "zh-Hans", ...).
    public private(set) var resolvedLanguageId: String = "en"

    private let lock = NSLock()
    private var strings: [String: String] = [:]
    private var loadedForLanguage: String?
    /// System culture captured at startup (like the original's `_startupUiCulture`).
    private let startupCulture: String

    private init() {
        // macOS preferred language tags look like "zh-Hans-CN", "en-US", "de-DE".
        startupCulture = Locale.preferredLanguages.first ?? "en"
    }

    public subscript(key: String) -> String { string(key) }

    public func initialize(_ languageId: String?) {
        applyLanguage(languageId)
    }

    /// Switches the active language and posts `didChangeNotification` on the main queue.
    public func applyLanguage(_ languageId: String?) {
        let normalized = LocalizationService.normalizeLanguageId(languageId)
        let resolved = resolveLanguageId(normalized)
        lock.lock()
        self.languageId = normalized
        self.resolvedLanguageId = resolved
        let table = LocalizationService.loadStrings(resolved)
        strings = table
        loadedForLanguage = resolved
        lock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: LocalizationService.didChangeNotification, object: self)
        }
    }

    public func string(_ key: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        if loadedForLanguage != resolvedLanguageId {
            strings = LocalizationService.loadStrings(resolvedLanguageId)
            loadedForLanguage = resolvedLanguageId
        }
        return strings[key] ?? key
    }

    public func format(_ key: String, _ args: CVarArg...) -> String {
        String(format: string(key), arguments: args)
    }

    public static func normalizeLanguageId(_ languageId: String?) -> String {
        guard let raw = languageId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return systemLanguageId
        }
        if raw.caseInsensitiveCompare(systemLanguageId) == .orderedSame { return systemLanguageId }
        return cultureResourceNames[raw.lowercased()] ?? systemLanguageId
    }

    public func resolveLanguageId(_ languageId: String) -> String {
        if languageId.caseInsensitiveCompare(LocalizationService.systemLanguageId) != .orderedSame {
            return LocalizationService.cultureResourceNames[languageId.lowercased()] ?? "en"
        }
        return LocalizationService.resolveSystemLanguageId(startupCulture)
    }

    /// Maps a system culture tag (e.g. "zh-Hant-TW") to a bundled language id.
    public static func resolveSystemLanguageId(_ culture: String) -> String {
        let lower = culture.lowercased()
        if lower == "zh" || lower.hasPrefix("zh-") || lower.hasPrefix("zh_") {
            if lower.contains("hant") || lower.hasSuffix("-tw") || lower.hasSuffix("-hk") || lower.hasSuffix("-mo") {
                return "zh-Hant"
            }
            return "zh-Hans"
        }
        for prefix in ["ja", "de", "ru", "uk", "be", "ce", "sr"] where lower == prefix || lower.hasPrefix(prefix + "-") || lower.hasPrefix(prefix + "_") {
            return prefix
        }
        return "en"
    }

    /// All strings of a resolved language overlaid on English.
    private static func loadStrings(_ resolvedLanguageId: String) -> [String: String] {
        var table = loadLanguageFile("en")
        if resolvedLanguageId != "en" {
            for (key, value) in loadLanguageFile(resolvedLanguageId) {
                table[key] = value
            }
        }
        return table
    }

    private static func loadLanguageFile(_ languageId: String) -> [String: String] {
        guard let directory = AppInfo.resourceDirectory("Localization") else { return [:] }
        let url = directory.appendingPathComponent("\(languageId).json")
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let dictionary = object as? [String: Any] else {
            return [:]
        }
        var result: [String: String] = [:]
        result.reserveCapacity(dictionary.count)
        for (key, value) in dictionary {
            if let text = value as? String { result[key] = text }
        }
        return result
    }
}

/// Terse accessors for localized UI text.
public enum L10n {
    public static func t(_ key: String) -> String {
        LocalizationService.shared.string(key)
    }

    public static func f(_ key: String, _ args: CVarArg...) -> String {
        String(format: LocalizationService.shared.string(key), arguments: args)
    }
}

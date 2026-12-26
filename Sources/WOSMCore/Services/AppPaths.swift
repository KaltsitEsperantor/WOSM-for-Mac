import Foundation

/// Runtime file locations on macOS:
/// - Data: `~/Library/Application Support/WOSM/`
/// - Tile cache: `~/Library/Caches/WOSM/Tiles/`
/// - Logs: `~/Library/Logs/WOSM/`
///
/// Legacy files from the Windows app name (`~/Library/Application Support/WPF-OpenStreetmap-Editor/`)
/// are read through `resolveReadPath(current:legacy:)` and never written.
public enum AppPaths {
    public static let appFolderName = "WOSM"
    public static let legacyFolderName = "WPF-OpenStreetmap-Editor"

    /// Test hook: redirects all data/cache/log roots under a temporary directory.
    public static var rootOverride: URL?

    private static let lock = NSLock()
    private static var cachedDataDirectory: URL?
    private static var cachedCacheDirectory: URL?
    private static var cachedLogsDirectory: URL?

    private static var libraryDirectory: URL {
        if let override = rootOverride { return override }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library", isDirectory: true)
    }

    /// Directory containing the running executable.
    public static var baseDirectory: URL {
        Bundle.main.bundleURL
    }

    public static var dataDirectory: URL {
        resolved(&cachedDataDirectory) {
            if let override = rootOverride { return override.appendingPathComponent(appFolderName, isDirectory: true) }
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? libraryDirectory.appendingPathComponent("Application Support", isDirectory: true)
            return support.appendingPathComponent(appFolderName, isDirectory: true)
        }
    }

    public static var cacheRootDirectory: URL {
        resolved(&cachedCacheDirectory) {
            if let override = rootOverride { return override.appendingPathComponent("Caches/\(appFolderName)", isDirectory: true) }
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? libraryDirectory.appendingPathComponent("Caches", isDirectory: true)
            return caches.appendingPathComponent(appFolderName, isDirectory: true)
        }
    }

    public static var logsDirectory: URL {
        resolved(&cachedLogsDirectory) {
            if let override = rootOverride { return override.appendingPathComponent("Logs/\(appFolderName)", isDirectory: true) }
            return libraryDirectory.appendingPathComponent("Logs/\(appFolderName)", isDirectory: true)
        }
    }

    public static var legacyDataDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? libraryDirectory.appendingPathComponent("Application Support", isDirectory: true)
        return support.appendingPathComponent(legacyFolderName, isDirectory: true)
    }

    public static var tileCacheDirectory: URL { cacheRootDirectory.appendingPathComponent("Tiles", isDirectory: true) }
    public static var referenceImagesDirectory: URL { dataDirectory.appendingPathComponent("ReferenceImages", isDirectory: true) }
    public static var themesDirectory: URL { dataDirectory.appendingPathComponent("Themes", isDirectory: true) }
    public static var layersFile: URL { dataDirectory.appendingPathComponent("layers.json") }
    public static var settingsFile: URL { dataDirectory.appendingPathComponent("settings.json") }
    public static var windowStateFile: URL { dataDirectory.appendingPathComponent("window_state.json") }
    public static var tileRequestsLogFile: URL { logsDirectory.appendingPathComponent("tile_requests.log") }
    public static var startupLogFile: URL { logsDirectory.appendingPathComponent("startup.log") }
    public static var pluginsDirectory: URL { dataDirectory.appendingPathComponent("Plugins", isDirectory: true) }
    public static var pluginStateFile: URL { dataDirectory.appendingPathComponent("plugins.state.json") }
    public static var osmAccountsFile: URL { dataDirectory.appendingPathComponent("osm.accounts.json") }
    public static var documentBackupsDirectory: URL { dataDirectory.appendingPathComponent("Backups", isDirectory: true) }
    public static var presetsFile: URL { dataDirectory.appendingPathComponent("presets.xml") }
    public static var temporaryDirectory: URL { URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent(appFolderName, isDirectory: true) }

    public static var legacyLayersFile: URL { legacyDataDirectory.appendingPathComponent("layers.json") }
    public static var legacySettingsFile: URL { legacyDataDirectory.appendingPathComponent("settings.json") }
    public static var legacyWindowStateFile: URL { legacyDataDirectory.appendingPathComponent("window_state.json") }

    /// Returns `current` if it exists or `legacy` does not exist; otherwise `legacy`.
    public static func resolveReadPath(current: URL, legacy: URL) -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: current.path) { return current }
        if !fm.fileExists(atPath: legacy.path) { return current }
        return legacy
    }

    /// Joins path components and standardizes the result.
    public static func combine(_ directory: URL, _ component: String) -> URL {
        URL(fileURLWithPath: component, relativeTo: directory).standardizedFileURL
    }

    /// Creates the directory (and intermediates) if missing. Returns true on success.
    @discardableResult
    public static func ensureDirectory(_ url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
            return true
        } catch {
            return false
        }
    }

    private static func resolved(_ cache: inout URL?, _ builder: () -> URL) -> URL {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache, rootOverride == nil { return cached }
        let value = builder().standardizedFileURL
        if rootOverride == nil { cache = value }
        return value
    }
}

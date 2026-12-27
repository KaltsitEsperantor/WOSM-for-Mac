import Foundation

/// Persisted application settings (`settings.json`). Field names and defaults match the
/// original Windows application so existing files remain readable.
public final class AppSettings: Codable {
    public static let defaultTileCacheMaxAgeDays = 30
    public static let minTileCacheMaxAgeDays = 1
    public static let maxTileCacheMaxAgeDays = 3650
    public static let defaultAutosaveIntervalSeconds = 300
    public static let minAutosaveIntervalSeconds = 10
    public static let maxAutosaveIntervalSeconds = 86_400
    public static let defaultAutosaveFilesPerLayer = 1
    public static let minAutosaveFilesPerLayer = 1
    public static let maxAutosaveFilesPerLayer = 100

    public var themeId: String = "system"
    public var languageId: String = LocalizationService.systemLanguageId
    public var activeSourceName: String = "Esri 世界影像"
    public var activeLayerId: String = ""
    public var mapMaxZoom: Int = GeoConverter.maxZoom
    public var experimentalSmoothZoom: Bool = false
    public var tilePerformanceMode: TilePerformanceMode = .responsive
    public var tileCacheMaxAgeDays: Int = AppSettings.defaultTileCacheMaxAgeDays
    public var defaultImportProjectionId: String = ProjectionService.wgs84Id
    public var customImportProjectionWkt: String = ""
    public var displayAlignmentProjectionId: String = ProjectionService.wgs84Id
    public var customDisplayAlignmentProjectionWkt: String = ""
    public var displayAlignmentOffsetX: Double = 0
    public var displayAlignmentOffsetY: Double = 0
    public var gpsDrawLinesBetweenPoints: Bool = false
    public var gpsLineMinimumDistancePixels: Int = 40
    public var gpsDrawLargeGpsPoints: Bool = false
    public var gpsTrackDrawingWidth: Double = 0
    public var gpsTrackColorMode: GpsTrackColorMode = .singleColor
    public var gpsSpeedProfile: String = "Car"
    public var gpsHeatmapBlendMode: GpsHeatmapBlendMode = .normal
    public var gpsHeatmapOverlayAdjustment: Double = 0
    public var gpsHeatmapUseTargetColor: Bool = false
    public var showThirdPartyIcons: Bool = true
    public var showDownloadedArea: Bool = true
    public var autosaveEnabled: Bool = true
    public var autosaveIntervalSeconds: Int = AppSettings.defaultAutosaveIntervalSeconds
    public var autosaveFilesPerLayer: Int = AppSettings.defaultAutosaveFilesPerLayer
    public var keepBackupFileOnSave: Bool = false
    public var notifyOnEverySave: Bool = false
    public var debugMode: Bool = false
    public var workbenchLayout: WorkbenchLayoutSettings = WorkbenchLayoutSettings()
    public var tileSources: [TileSourcePreset] = TileSourcePreset.createDefaults()
    public var imageLayers: [MapImageLayer] = []
    public var presetToolbarButtons: [PresetToolbarButton] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case themeId = "ThemeId", languageId = "LanguageId", activeSourceName = "ActiveSourceName",
             activeLayerId = "ActiveLayerId", mapMaxZoom = "MapMaxZoom", experimentalSmoothZoom = "ExperimentalSmoothZoom",
             tilePerformanceMode = "TilePerformanceMode", tileCacheMaxAgeDays = "TileCacheMaxAgeDays",
             defaultImportProjectionId = "DefaultImportProjectionId", customImportProjectionWkt = "CustomImportProjectionWkt",
             displayAlignmentProjectionId = "DisplayAlignmentProjectionId",
             customDisplayAlignmentProjectionWkt = "CustomDisplayAlignmentProjectionWkt",
             displayAlignmentOffsetX = "DisplayAlignmentOffsetX", displayAlignmentOffsetY = "DisplayAlignmentOffsetY",
             gpsDrawLinesBetweenPoints = "GpsDrawLinesBetweenPoints",
             gpsLineMinimumDistancePixels = "GpsLineMinimumDistancePixels",
             gpsDrawLargeGpsPoints = "GpsDrawLargeGpsPoints", gpsTrackDrawingWidth = "GpsTrackDrawingWidth",
             gpsTrackColorMode = "GpsTrackColorMode", gpsSpeedProfile = "GpsSpeedProfile",
             gpsHeatmapBlendMode = "GpsHeatmapBlendMode", gpsHeatmapOverlayAdjustment = "GpsHeatmapOverlayAdjustment",
             gpsHeatmapUseTargetColor = "GpsHeatmapUseTargetColor", showThirdPartyIcons = "ShowThirdPartyIcons",
             showDownloadedArea = "ShowDownloadedArea", autosaveEnabled = "AutosaveEnabled",
             autosaveIntervalSeconds = "AutosaveIntervalSeconds", autosaveFilesPerLayer = "AutosaveFilesPerLayer",
             keepBackupFileOnSave = "KeepBackupFileOnSave", notifyOnEverySave = "NotifyOnEverySave",
             debugMode = "DebugMode", workbenchLayout = "WorkbenchLayout", tileSources = "TileSources",
             imageLayers = "ImageLayers", presetToolbarButtons = "PresetToolbarButtons"
    }

    public required init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        themeId = try c.decodeIfPresent(String.self, forKey: .themeId) ?? "system"
        languageId = try c.decodeIfPresent(String.self, forKey: .languageId) ?? LocalizationService.systemLanguageId
        activeSourceName = try c.decodeIfPresent(String.self, forKey: .activeSourceName) ?? "Esri 世界影像"
        activeLayerId = try c.decodeIfPresent(String.self, forKey: .activeLayerId) ?? ""
        mapMaxZoom = try c.decodeIfPresent(Int.self, forKey: .mapMaxZoom) ?? GeoConverter.maxZoom
        experimentalSmoothZoom = try c.decodeIfPresent(Bool.self, forKey: .experimentalSmoothZoom) ?? false
        tilePerformanceMode = TilePerformanceMode(rawValue: try c.decodeIfPresent(Int.self, forKey: .tilePerformanceMode) ?? 1) ?? .responsive
        tileCacheMaxAgeDays = try c.decodeIfPresent(Int.self, forKey: .tileCacheMaxAgeDays) ?? AppSettings.defaultTileCacheMaxAgeDays
        defaultImportProjectionId = try c.decodeIfPresent(String.self, forKey: .defaultImportProjectionId) ?? ProjectionService.wgs84Id
        customImportProjectionWkt = try c.decodeIfPresent(String.self, forKey: .customImportProjectionWkt) ?? ""
        displayAlignmentProjectionId = try c.decodeIfPresent(String.self, forKey: .displayAlignmentProjectionId) ?? ProjectionService.wgs84Id
        customDisplayAlignmentProjectionWkt = try c.decodeIfPresent(String.self, forKey: .customDisplayAlignmentProjectionWkt) ?? ""
        displayAlignmentOffsetX = try c.decodeIfPresent(Double.self, forKey: .displayAlignmentOffsetX) ?? 0
        displayAlignmentOffsetY = try c.decodeIfPresent(Double.self, forKey: .displayAlignmentOffsetY) ?? 0
        gpsDrawLinesBetweenPoints = try c.decodeIfPresent(Bool.self, forKey: .gpsDrawLinesBetweenPoints) ?? false
        gpsLineMinimumDistancePixels = try c.decodeIfPresent(Int.self, forKey: .gpsLineMinimumDistancePixels) ?? 40
        gpsDrawLargeGpsPoints = try c.decodeIfPresent(Bool.self, forKey: .gpsDrawLargeGpsPoints) ?? false
        gpsTrackDrawingWidth = try c.decodeIfPresent(Double.self, forKey: .gpsTrackDrawingWidth) ?? 0
        gpsTrackColorMode = GpsTrackColorMode(rawValue: try c.decodeIfPresent(Int.self, forKey: .gpsTrackColorMode) ?? 0) ?? .singleColor
        gpsSpeedProfile = try c.decodeIfPresent(String.self, forKey: .gpsSpeedProfile) ?? "Car"
        gpsHeatmapBlendMode = GpsHeatmapBlendMode(rawValue: try c.decodeIfPresent(Int.self, forKey: .gpsHeatmapBlendMode) ?? 0) ?? .normal
        gpsHeatmapOverlayAdjustment = try c.decodeIfPresent(Double.self, forKey: .gpsHeatmapOverlayAdjustment) ?? 0
        gpsHeatmapUseTargetColor = try c.decodeIfPresent(Bool.self, forKey: .gpsHeatmapUseTargetColor) ?? false
        showThirdPartyIcons = try c.decodeIfPresent(Bool.self, forKey: .showThirdPartyIcons) ?? true
        showDownloadedArea = try c.decodeIfPresent(Bool.self, forKey: .showDownloadedArea) ?? true
        autosaveEnabled = try c.decodeIfPresent(Bool.self, forKey: .autosaveEnabled) ?? true
        autosaveIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .autosaveIntervalSeconds) ?? AppSettings.defaultAutosaveIntervalSeconds
        autosaveFilesPerLayer = try c.decodeIfPresent(Int.self, forKey: .autosaveFilesPerLayer) ?? AppSettings.defaultAutosaveFilesPerLayer
        keepBackupFileOnSave = try c.decodeIfPresent(Bool.self, forKey: .keepBackupFileOnSave) ?? false
        notifyOnEverySave = try c.decodeIfPresent(Bool.self, forKey: .notifyOnEverySave) ?? false
        debugMode = try c.decodeIfPresent(Bool.self, forKey: .debugMode) ?? false
        workbenchLayout = try c.decodeIfPresent(WorkbenchLayoutSettings.self, forKey: .workbenchLayout) ?? WorkbenchLayoutSettings()
        // Null arrays are treated as empty (hardening over the original, which discarded the file).
        tileSources = try c.decodeIfPresent([TileSourcePreset].self, forKey: .tileSources) ?? []
        imageLayers = try c.decodeIfPresent([MapImageLayer].self, forKey: .imageLayers) ?? []
        presetToolbarButtons = try c.decodeIfPresent([PresetToolbarButton].self, forKey: .presetToolbarButtons) ?? []
    }

    public func getActiveSource() -> TileSourcePreset {
        if let match = tileSources.first(where: { $0.name == activeSourceName }) { return match }
        if let first = tileSources.first { return first }
        return TileSourcePreset.createDefaults()[0]
    }

    public func getActiveLayer() -> MapImageLayer? {
        if let primary = imageLayers.first(where: { $0.isPrimary }) { return primary }
        if let byId = imageLayers.first(where: { $0.id == activeLayerId }) { return byId }
        if let visible = imageLayers.last(where: { $0.isVisible }) { return visible }
        return imageLayers.last
    }

    public func getSourceForLayer(_ layer: MapImageLayer?) -> TileSourcePreset? {
        guard let layer = layer else { return nil }
        if let byName = tileSources.first(where: { $0.name == layer.sourceName }) { return byName }
        return tileSources.first(where: { $0.source == layer.source })
    }

    public func clone() -> AppSettings {
        let copy = AppSettings()
        copy.themeId = themeId
        copy.languageId = languageId
        copy.activeSourceName = activeSourceName
        copy.activeLayerId = activeLayerId
        copy.mapMaxZoom = mapMaxZoom
        copy.experimentalSmoothZoom = experimentalSmoothZoom
        copy.tilePerformanceMode = tilePerformanceMode
        copy.tileCacheMaxAgeDays = tileCacheMaxAgeDays
        copy.defaultImportProjectionId = defaultImportProjectionId
        copy.customImportProjectionWkt = customImportProjectionWkt
        copy.displayAlignmentProjectionId = displayAlignmentProjectionId
        copy.customDisplayAlignmentProjectionWkt = customDisplayAlignmentProjectionWkt
        copy.displayAlignmentOffsetX = displayAlignmentOffsetX
        copy.displayAlignmentOffsetY = displayAlignmentOffsetY
        copy.gpsDrawLinesBetweenPoints = gpsDrawLinesBetweenPoints
        copy.gpsLineMinimumDistancePixels = gpsLineMinimumDistancePixels
        copy.gpsDrawLargeGpsPoints = gpsDrawLargeGpsPoints
        copy.gpsTrackDrawingWidth = gpsTrackDrawingWidth
        copy.gpsTrackColorMode = gpsTrackColorMode
        copy.gpsSpeedProfile = gpsSpeedProfile
        copy.gpsHeatmapBlendMode = gpsHeatmapBlendMode
        copy.gpsHeatmapOverlayAdjustment = gpsHeatmapOverlayAdjustment
        copy.gpsHeatmapUseTargetColor = gpsHeatmapUseTargetColor
        copy.showThirdPartyIcons = showThirdPartyIcons
        copy.showDownloadedArea = showDownloadedArea
        copy.autosaveEnabled = autosaveEnabled
        copy.autosaveIntervalSeconds = autosaveIntervalSeconds
        copy.autosaveFilesPerLayer = autosaveFilesPerLayer
        copy.keepBackupFileOnSave = keepBackupFileOnSave
        copy.notifyOnEverySave = notifyOnEverySave
        copy.debugMode = debugMode
        copy.workbenchLayout = workbenchLayout.clone()
        copy.tileSources = tileSources.map { $0.clone() }
        copy.imageLayers = imageLayers.map { $0.clone() }
        copy.presetToolbarButtons = presetToolbarButtons.map { $0.clone() }
        return copy
    }
}

/// Load/save and normalization of `AppSettings`.
public enum AppSettingsService {
    // MARK: Load / Save

    public static func load() -> AppSettings {
        do {
            let path = AppPaths.resolveReadPath(current: AppPaths.settingsFile, legacy: AppPaths.legacySettingsFile)
            guard FileManager.default.fileExists(atPath: path.path) else { return AppSettings() }
            let data = try Data(contentsOf: path)
            let containsToken = containsPersistedAccessToken(data)
            let settings = (try? JSONDecoder().decode(AppSettings.self, from: data)) ?? AppSettings()
            ensureDefaults(settings)
            if containsToken {
                try? removePersistedAccessTokens(at: path, data: data)
            }
            if containsToken || path.standardizedFileURL.path.lowercased() != AppPaths.settingsFile.standardizedFileURL.path.lowercased() {
                save(settings)
            }
            return settings
        } catch {
            Logger.error("Failed to load settings", error)
            return AppSettings()
        }
    }

    @discardableResult
    public static func save(_ settings: AppSettings) -> Bool {
        saveReturningError(settings) == nil
    }

    /// Saves settings and returns the error on failure (nil on success).
    public static func saveReturningError(_ settings: AppSettings) -> Error? {
        do {
            let data = try encodePretty(settings)
            try AtomicFile.write(data, to: AppPaths.settingsFile)
            return nil
        } catch {
            Logger.error("Failed to save settings", error)
            return error
        }
    }

    /// Indented JSON without escaped slashes, matching System.Text.Json's WriteIndented output.
    public static func encodePretty<T: Encodable>(_ value: T) throws -> Data {
        let raw = try JSONEncoder().encode(value)
        let object = try JSONSerialization.jsonObject(with: raw, options: [.fragmentsAllowed])
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted])
    }

    public static func hasAppearanceChanges(baseline: AppSettings, updated: AppSettings) -> Bool {
        baseline.themeId.lowercased() != updated.themeId.lowercased()
            || baseline.languageId.lowercased() != updated.languageId.lowercased()
    }

    // MARK: Access-token sanitization

    public static func containsPersistedAccessToken(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: []) else { return false }
        return jsonContainsKey(object, key: "accesstoken")
    }

    private static func jsonContainsKey(_ object: Any, key: String) -> Bool {
        if let dict = object as? [String: Any] {
            for (k, v) in dict {
                if k.lowercased() == key || jsonContainsKey(v, key: key) { return true }
            }
        } else if let array = object as? [Any] {
            return array.contains { jsonContainsKey($0, key: key) }
        }
        return false
    }

    /// Rewrites `url` without any `AccessToken` properties, preserving unknown fields.
    public static func removePersistedAccessTokens(at url: URL, data: Data) throws {
        guard var object = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else { return }
        stripToken(&object)
        let cleaned = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted])
        try AtomicFile.write(cleaned, to: url)
    }

    private static func stripToken(_ object: inout [String: Any]) {
        for key in object.keys where key.lowercased() == "accesstoken" {
            object.removeValue(forKey: key)
        }
        for (key, value) in object {
            if var dict = value as? [String: Any] {
                stripToken(&dict)
                object[key] = dict
            } else if let array = value as? [Any] {
                object[key] = array.map { item -> Any in
                    if var dict = item as? [String: Any] {
                        stripToken(&dict)
                        return dict
                    }
                    return item
                }
            }
        }
    }

    // MARK: Image layer ordering

    @discardableResult
    public static func moveImageLayer(_ settings: AppSettings, layer: MapImageLayer, insertIndex: Int) -> Bool {
        guard let oldIndex = settings.imageLayers.firstIndex(where: { $0 === layer || ($0.id == layer.id && !$0.id.isEmpty) }) else {
            return false
        }
        var insert = min(max(insertIndex, 0), settings.imageLayers.count)
        if insert > oldIndex { insert -= 1 }
        if insert == oldIndex { return false }
        let moved = settings.imageLayers.remove(at: oldIndex)
        settings.imageLayers.insert(moved, at: min(insert, settings.imageLayers.count))
        return true
    }

    @discardableResult
    public static func rotateRasterLayerOrder(_ settings: AppSettings) -> Bool {
        let rasterIndices = settings.imageLayers.enumerated().filter { $0.element.kind == .raster }.map { $0.offset }
        guard rasterIndices.count >= 2 else { return false }
        // Move the first raster layer into the last raster slot; non-raster layers keep their positions.
        let first = settings.imageLayers[rasterIndices[0]]
        for i in 1..<rasterIndices.count {
            settings.imageLayers[rasterIndices[i - 1]] = settings.imageLayers[rasterIndices[i]]
        }
        settings.imageLayers[rasterIndices[rasterIndices.count - 1]] = first
        return true
    }

    // MARK: EnsureDefaults

    /// Normalizes values in place: clamps ranges, restores built-in sources and keeps the
    /// active layer/source metadata consistent.
    public static func ensureDefaults(_ settings: AppSettings) {
        if settings.themeId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { settings.themeId = "system" }
        settings.languageId = LocalizationService.normalizeLanguageId(settings.languageId)
        settings.mapMaxZoom = clamp(settings.mapMaxZoom, 0, GeoConverter.maxZoom)
        settings.tilePerformanceMode = TilePerformanceMode(rawValue: settings.tilePerformanceMode.rawValue) ?? .responsive
        settings.tileCacheMaxAgeDays = clamp(settings.tileCacheMaxAgeDays, AppSettings.minTileCacheMaxAgeDays, AppSettings.maxTileCacheMaxAgeDays)
        settings.defaultImportProjectionId = ProjectionService.normalizeProjectionId(settings.defaultImportProjectionId)
        settings.customImportProjectionWkt = settings.customImportProjectionWkt.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.displayAlignmentProjectionId = ProjectionService.normalizeProjectionId(settings.displayAlignmentProjectionId)
        settings.customDisplayAlignmentProjectionWkt = settings.customDisplayAlignmentProjectionWkt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !settings.displayAlignmentOffsetX.isFinite { settings.displayAlignmentOffsetX = 0 }
        if !settings.displayAlignmentOffsetY.isFinite { settings.displayAlignmentOffsetY = 0 }
        settings.gpsLineMinimumDistancePixels = clamp(settings.gpsLineMinimumDistancePixels, 0, 10_000)
        if !settings.gpsTrackDrawingWidth.isFinite { settings.gpsTrackDrawingWidth = 0 }
        settings.gpsTrackDrawingWidth = clamp(settings.gpsTrackDrawingWidth, 0, 100)
        settings.gpsTrackColorMode = GpsTrackColorMode(rawValue: settings.gpsTrackColorMode.rawValue) ?? .singleColor
        if settings.gpsSpeedProfile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { settings.gpsSpeedProfile = "Car" }
        settings.gpsHeatmapBlendMode = GpsHeatmapBlendMode(rawValue: settings.gpsHeatmapBlendMode.rawValue) ?? .normal
        if !settings.gpsHeatmapOverlayAdjustment.isFinite { settings.gpsHeatmapOverlayAdjustment = 0 }
        settings.gpsHeatmapOverlayAdjustment = clamp(settings.gpsHeatmapOverlayAdjustment, -10, 10)
        settings.autosaveIntervalSeconds = clamp(settings.autosaveIntervalSeconds, AppSettings.minAutosaveIntervalSeconds, AppSettings.maxAutosaveIntervalSeconds)
        settings.autosaveFilesPerLayer = clamp(settings.autosaveFilesPerLayer, AppSettings.minAutosaveFilesPerLayer, AppSettings.maxAutosaveFilesPerLayer)
        if !settings.workbenchLayout.rightPanelWidth.isFinite { settings.workbenchLayout.rightPanelWidth = WorkbenchLayoutSettings.defaultRightPanelWidth }
        settings.workbenchLayout.rightPanelWidth = clamp(settings.workbenchLayout.rightPanelWidth, WorkbenchLayoutSettings.minRightPanelWidth, WorkbenchLayoutSettings.maxRightPanelWidth)

        mergeDefaultTileSources(settings)
        for source in settings.tileSources {
            source.mapMaxZoom = clamp(source.mapMaxZoom, 0, GeoConverter.maxZoom)
            source.imageMaxZoom = clamp(source.imageMaxZoom, 0, GeoConverter.maxZoom)
        }

        // Image layer reconciliation.
        if settings.imageLayers.isEmpty {
            settings.imageLayers.append(MapImageLayer.fromSource(settings.getActiveSource()))
        }
        for layer in settings.imageLayers {
            if layer.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { layer.id = MapFeature.newId() }
            if !layer.opacity.isFinite { layer.opacity = 1.0 }
            layer.opacity = clamp(layer.opacity, 0, 1)
            if layer.kind != .data, let source = settings.getSourceForLayer(layer) {
                layer.sourceName = source.name
                layer.source = source.source
                if layer.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { layer.name = source.name }
            }
        }
        ensureSinglePrimaryLayer(settings)
        settings.activeLayerId = settings.getActiveLayer()?.id ?? ""
        if let activeLayer = settings.getActiveLayer(), let source = settings.getSourceForLayer(activeLayer) {
            settings.activeSourceName = source.name
        } else if settings.getActiveSource().name.count > 0 {
            settings.activeSourceName = settings.getActiveSource().name
        }

        for button in settings.presetToolbarButtons where button.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            button.id = MapFeature.newId()
        }
    }

    private static func ensureSinglePrimaryLayer(_ settings: AppSettings) {
        let chosen = settings.imageLayers.first(where: { $0.isPrimary })
            ?? settings.imageLayers.first(where: { $0.kind == .data })
            ?? settings.imageLayers.first(where: { $0.id == settings.activeLayerId })
            ?? settings.imageLayers.first
        for layer in settings.imageLayers {
            layer.isPrimary = (layer === chosen)
        }
    }

    private static func normalizeSourceForDefaultMatch(_ source: String) -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: "://") {
            return String(trimmed[range.lowerBound...])
        }
        return trimmed
    }

    private static func hasEmbeddedZoomPrefix(_ source: String) -> Bool {
        guard let schemeEnd = source.range(of: "://") else { return false }
        let prefix = source[source.startIndex..<schemeEnd.lowerBound]
        return prefix.contains("[") && prefix.contains("]")
    }

    private static func mergeDefaultTileSources(_ settings: AppSettings) {
        let defaults = TileSourcePreset.createDefaults()
        for preset in defaults {
            let presetKey = normalizeSourceForDefaultMatch(preset.source)
            var existing = settings.tileSources.first { normalizeSourceForDefaultMatch($0.source) == presetKey }
            if existing == nil {
                existing = settings.tileSources.first { $0.name == preset.name }
            }
            guard let match = existing else {
                settings.tileSources.append(preset.clone())
                continue
            }
            let oldName = match.name
            let oldSource = match.source
            let sourceMatched = normalizeSourceForDefaultMatch(oldSource) == presetKey
            let legacyKnown = sourceMatched && hasEmbeddedZoomPrefix(oldSource)
            if sourceMatched || legacyKnown {
                match.name = preset.name
                match.source = preset.source
                match.attributionText = preset.attributionText
                match.attributionUrl = preset.attributionUrl
            }
            if settings.activeSourceName == oldName { settings.activeSourceName = match.name }
            match.isKnownSource = match.isKnownSource || preset.isKnownSource
            match.mapMaxZoom = max(match.mapMaxZoom, preset.mapMaxZoom)
            if legacyKnown || ((hasEmbeddedZoomPrefix(oldSource) || match.imageMaxZoom == 22) && preset.imageMaxZoom != 22) {
                match.imageMaxZoom = preset.imageMaxZoom
            }
            if match.noTileEtags.isEmpty { match.noTileEtags = preset.noTileEtags }
            if match.noTileMd5s.isEmpty { match.noTileMd5s = preset.noTileMd5s }
        }
    }

    private static func clamp<T: Comparable>(_ value: T, _ low: T, _ high: T) -> T {
        min(max(value, low), high)
    }
}

/// Parses numeric text fields from the settings UI.
public enum SettingsFieldParser {
    public static func parseInteger(_ text: String, min: Int, max: Int) -> Int? {
        guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), value >= min, value <= max else { return nil }
        return value
    }

    public static func parseDouble(_ text: String, min: Double, max: Double) -> Double? {
        guard let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), value.isFinite, value >= min, value <= max else { return nil }
        return value
    }
}

import Foundation

/// Generates unique tile-source names ("Base", "Base 2", "Base 3", ...), mirroring the original `TileSourceNameService`.
public enum TileSourceNameService {
    public static func createUniqueName(_ sources: [TileSourcePreset], baseName: String, now: Date = Date()) -> String {
        let existing = Set(sources.map { $0.name })
        if !existing.contains(baseName) { return baseName }
        for index in 2..<1000 {
            let candidate = "\(baseName) \(index)"
            if !existing.contains(candidate) { return candidate }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HHmmss"
        return "\(baseName) \(formatter.string(from: now))"
    }
}

public enum TileSourceSafetyWarningKind: Equatable {
    case none
    case google
    case amap
    case baidu
    case gcj02
    case proprietary
}

/// Warns when a user-entered imagery source is known to use non-WGS84 coordinates or to be proprietary.
public enum TileSourceSafetyService {
    public static func getWarningKind(name: String?, source: String?) -> TileSourceSafetyWarningKind {
        let combined = "\(name ?? "") \(source ?? "")".trimmingCharacters(in: .whitespacesAndNewlines)
        let host = tileHost(source)
        if matchesGoogle(combined, host: host) { return .google }
        if matchesAmap(combined, host: host) { return .amap }
        if matchesBaidu(combined, host: host) { return .baidu }
        if matchesGcj02(combined, host: host) { return .gcj02 }
        if matchesProprietary(combined, host: host) { return .proprietary }
        return .none
    }

    public static func getWarningMessage(_ kind: TileSourceSafetyWarningKind) -> String {
        switch kind {
        case .google: return L10n.t("Settings.SourceSafetyGoogle")
        case .amap: return L10n.t("Settings.SourceSafetyAmap")
        case .baidu: return L10n.t("Settings.SourceSafetyBaidu")
        case .gcj02: return L10n.t("Settings.SourceSafetyGcj02")
        case .proprietary: return L10n.t("Settings.SourceSafetyProprietary")
        case .none: return ""
        }
    }

    private static func matchesGoogle(_ text: String, host: String?) -> Bool {
        return containsAny(text, ["google", "谷歌"]) || hostContains(host, ["google", "googleapis", "gstatic"])
    }

    private static func matchesAmap(_ text: String, host: String?) -> Bool {
        return containsAny(text, ["amap", "高德", "autonavi", "gaode"]) || hostContains(host, ["amap", "autonavi"])
    }

    private static func matchesBaidu(_ text: String, host: String?) -> Bool {
        return containsAny(text, ["baidu", "百度", "bdimg"]) || hostContains(host, ["baidu", "bdimg"])
    }

    private static func matchesGcj02(_ text: String, host: String?) -> Bool {
        if containsAny(text, ["tencent maps", "qq maps", "soso maps", "sogou", "go2map", "qihu", "qihoo", "360地图", "腾讯", "搜狗", "搜搜地图"]) {
            return true
        }
        return hostEqualsOrEndsWith(host, ["qq.com", "gtimg.com", "soso.com", "sogou.com", "go2map.com", "map.so.com", "qihucdn.com", "qhimg.com"])
    }

    private static func matchesProprietary(_ text: String, host: String?) -> Bool {
        if containsAny(text, ["apple maps", "apple mapkit", "苹果地图", "here maps", "heremaps", "tomtom", "yandex maps", "yandex map"]) {
            return true
        }
        return hostEqualsOrEndsWith(host, ["maps.apple.com", "apple-mapkit.com", "here.com", "hereapi.com", "tomtom.com", "tomtom.com.cn", "yandex.ru", "yandex.net", "yandex.com"])
    }

    private static func containsAny(_ text: String, _ needles: [String]) -> Bool {
        for needle in needles where text.range(of: needle, options: .caseInsensitive) != nil { return true }
        return false
    }

    private static func hostContains(_ host: String?, _ needles: [String]) -> Bool {
        guard let host = host else { return false }
        for needle in needles where host.range(of: needle, options: .caseInsensitive) != nil { return true }
        return false
    }

    private static func hostEqualsOrEndsWith(_ host: String?, _ domains: [String]) -> Bool {
        guard let host = host else { return false }
        for domain in domains {
            if host.caseInsensitiveCompare(domain) == .orderedSame { return true }
            if host.lowercased().hasSuffix("." + domain.lowercased()) { return true }
        }
        return false
    }

    private static func tileHost(_ source: String?) -> String? {
        guard let source = source?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty else { return nil }
        let lower = source.lowercased()
        let httpIndex = lower.range(of: "http://")?.lowerBound
        let httpsIndex = lower.range(of: "https://")?.lowerBound
        let start: String.Index?
        if let a = httpIndex, let b = httpsIndex {
            start = min(a, b)
        } else {
            start = httpIndex ?? httpsIndex
        }
        guard let index = start else { return nil }
        let candidate = String(source[index...])
        return URL(string: candidate)?.host
    }
}

/// Persists the custom layer list shown in the Layer manager window (`layers.json`, array of `"[TYPE] url"` strings).
public enum LayerService {
    public static func loadLayers() -> [String] {
        do {
            let file = AppPaths.resolveReadPath(current: AppPaths.layersFile, legacy: AppPaths.legacyLayersFile)
            guard FileManager.default.fileExists(atPath: file.path) else { return [] }
            let data = try Data(contentsOf: file)
            return (try? JSONDecoder().decode([String].self, from: data)) ?? []
        } catch {
            Logger.error("Failed to load layers", error)
            return []
        }
    }

    @discardableResult
    public static func saveLayers(_ layers: [String]) -> Bool {
        do {
            let data = try AppSettingsService.encodePretty(layers)
            try AtomicFile.write(data, to: AppPaths.layersFile)
            return true
        } catch {
            Logger.error("Failed to save layers", error)
            return false
        }
    }
}

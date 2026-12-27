import Foundation
import WOSMNative

/// Expands tile URL templates (`{s}`, `{switch:a,b,c}`, `{access_token}`, `{quadkey}`,
/// `{z}`, `{x}`, `{y}`) in the same order as the original application.
public enum TileUrlTemplateExpander {
    public static func expand(_ template: String, z: Int, x: Int, y: Int, accessToken: String?) -> String {
        var result = template
        // 1. {switch:a,b,c} — first occurrence only; fall back to {s}.
        if let regex = try? NSRegularExpression(pattern: "\\{switch:([^}]*)\\}", options: [.caseInsensitive]),
           let match = regex.firstMatch(in: result, options: [], range: NSRange(result.startIndex..<result.endIndex, in: result)),
           let optionRange = Range(match.range(at: 1), in: result) {
            let options = result[optionRange].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !options.isEmpty {
                let pick = options[abs(x + y) % options.count]
                if let full = Range(match.range, in: result) {
                    result.replaceSubrange(full, with: pick)
                }
            }
        } else {
            let subdomains = ["a", "b", "c"]
            let pick = subdomains[abs(x + y) % subdomains.count]
            result = result.replacingOccurrences(of: "{s}", with: pick, options: [.caseInsensitive])
        }
        // 2. access token placeholders (kept literal when no token is configured).
        if let token = accessToken, !token.isEmpty {
            let encoded = percentEncodeRFC3986(token)
            for placeholder in ["{access_token}", "{token}"] {
                result = result.replacingOccurrences(of: placeholder, with: encoded, options: [.caseInsensitive])
            }
        }
        // 3. {quadkey}
        if result.range(of: "{quadkey}", options: [.caseInsensitive]) != nil {
            result = result.replacingOccurrences(of: "{quadkey}", with: quadkey(z: z, x: x, y: y), options: [.caseInsensitive])
        }
        // 4. z/x/y
        result = result.replacingOccurrences(of: "{z}", with: String(z))
        result = result.replacingOccurrences(of: "{x}", with: String(x))
        result = result.replacingOccurrences(of: "{y}", with: String(y))
        return result
    }

    public static func quadkey(z: Int, x: Int, y: Int) -> String {
        var result = ""
        if z <= 0 { return result }
        for i in stride(from: z, through: 1, by: -1) {
            var digit = 0
            let mask = 1 << (i - 1)
            if (x & mask) != 0 { digit += 1 }
            if (y & mask) != 0 { digit += 2 }
            result.append(Character(UnicodeScalar(UInt8(48 + digit))))
        }
        return result
    }

    /// RFC 3986 percent-encoding: unreserved characters stay, everything else is `%XX` (space = %20).
    public static func percentEncodeRFC3986(_ value: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

public enum TileSourceError: LocalizedError {
    case wmsNotSupported
    case invalidBingTemplate
    case retiredBingTiles

    public var errorDescription: String? {
        switch self {
        case .wmsNotSupported: return "WMS tile sources are not supported. Use an XYZ, TMS or WMTS style URL template."
        case .invalidBingTemplate: return "Bing imagery sources must use https://www.bing.com/maps/ as their URL."
        case .retiredBingTiles: return "Direct virtualearth.net tile URLs are no longer supported."
        }
    }
}

/// Parsed `<type>[<zoomRange>]:<url>` source string.
public struct TileSourceDefinition {
    public let type: String
    public let template: String
    public let imageMinZoom: Int
    public let imageMaxZoom: Int
    public let isMaxZoomAuto: Bool
    public let forceTmsYFlip: Bool
    public let isBing: Bool

    public static func parse(_ source: String, layerType: String? = nil) throws -> TileSourceDefinition {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = "^([a-zA-Z][a-zA-Z0-9_-]*)(?:\\[(auto|\\d{1,2}(?:,\\d{1,2})?)\\])?:(https?://.+)$"
        var type = layerType ?? ""
        var template = trimmed
        var minZoom = 0
        var maxZoom = GeoConverter.maxZoom
        var auto = false
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
           let typeRange = Range(match.range(at: 1), in: trimmed),
           let templateRange = Range(match.range(at: 3), in: trimmed) {
            type = String(trimmed[typeRange])
            template = String(trimmed[templateRange])
            if match.range(at: 2).location != NSNotFound, let rangeRange = Range(match.range(at: 2), in: trimmed) {
                let rangeText = trimmed[rangeRange].lowercased()
                if rangeText == "auto" {
                    auto = true
                } else {
                    let parts = rangeText.split(separator: ",").compactMap { Int($0) }
                    if parts.count == 1 {
                        maxZoom = min(max(parts[0], 0), GeoConverter.maxZoom)
                    } else if parts.count >= 2 {
                        minZoom = min(max(parts[0], 0), GeoConverter.maxZoom)
                        maxZoom = min(max(parts[1], minZoom), GeoConverter.maxZoom)
                    }
                }
            }
        }
        let upperType = type.uppercased()
        if upperType == "WMS" { throw TileSourceError.wmsNotSupported }
        if trimmed.lowercased().contains("virtualearth.net/tiles/") { throw TileSourceError.retiredBingTiles }
        if upperType == "BING" {
            guard let url = URL(string: template), url.scheme?.lowercased() == "https",
                  let host = url.host?.lowercased(), host == "bing.com" || host == "www.bing.com",
                  (url.path.lowercased() == "/maps/" || url.path.lowercased() == "/maps"), url.query == nil, url.fragment == nil, url.user == nil, url.port == nil || url.port == 443
            else { throw TileSourceError.invalidBingTemplate }
            return TileSourceDefinition(type: upperType, template: template, imageMinZoom: minZoom, imageMaxZoom: maxZoom, isMaxZoomAuto: auto, forceTmsYFlip: false, isBing: true)
        }
        var forceTms = false
        if upperType == "TMS" && matchRangeIsAbsent(source: trimmed) {
            forceTms = true
            auto = true
        }
        return TileSourceDefinition(type: upperType, template: template, imageMinZoom: minZoom, imageMaxZoom: maxZoom, isMaxZoomAuto: auto, forceTmsYFlip: forceTms, isBing: false)
    }

    private static func matchRangeIsAbsent(source: String) -> Bool {
        guard let bracket = source.firstIndex(of: "["), let colon = source.firstIndex(of: ":") else { return true }
        return bracket > colon
    }
}

/// A ready-to-use tile source: normalized template, zoom limits, no-tile signatures and cache identity.
public final class TileSource {
    public let template: String?
    public let isTms: Bool
    public let isBing: Bool
    public let imageMinZoom: Int
    public let imageMaxZoom: Int
    public let noTileEtags: Set<String>
    public let noTileMd5s: Set<String>
    public let cacheIdentity: String
    public let containsOpenStreetMap: Bool

    public var allowsParentFallback: Bool { !noTileEtags.isEmpty || !noTileMd5s.isEmpty }

    public init(preset: TileSourcePreset) throws {
        let definition = try TileSourceDefinition.parse(preset.source)
        // The preset's configured image zoom caps the template's own range.
        let maxZoom = max(0, min(definition.imageMaxZoom, max(0, min(preset.imageMaxZoom, GeoConverter.maxZoom))))
        let minZoom = min(max(definition.imageMinZoom, 0), maxZoom)
        imageMinZoom = minZoom
        imageMaxZoom = maxZoom
        isBing = definition.isBing
        noTileEtags = Set(TileSource.normalizeSignatures(preset.noTileEtags))
        noTileMd5s = Set(preset.noTileMd5s.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        if definition.isBing {
            template = nil
            isTms = false
            cacheIdentity = "bing:aerial"
            containsOpenStreetMap = false
            return
        }
        var text = definition.template
        var tms = false
        if let yRange = text.range(of: "{-y}", options: [.caseInsensitive]) {
            if let xRange = text.range(of: "{x}", options: [.caseInsensitive]) {
                tms = xRange.lowerBound < yRange.lowerBound
            }
            text = text.replacingOccurrences(of: "{-y}", with: "{y}", options: [.caseInsensitive])
        } else if definition.forceTmsYFlip,
                  let xRange = text.range(of: "{x}", options: .caseInsensitive),
                  let yRange = text.range(of: "{y}", options: .caseInsensitive),
                  xRange.lowerBound < yRange.lowerBound {
            tms = true
        }
        text = text.replacingOccurrences(of: "{zoom}", with: "{z}")
        if text.lowercased().contains("tilematrix") || text.lowercased().contains("tilecol") || text.lowercased().contains("tilerow") {
            for (pattern, replacement) in [("\\{?TileMatrix\\}?", "{z}"), ("\\{?TileCol\\}?", "{x}"), ("\\{?TileRow\\}?", "{y}")] {
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    text = regex.stringByReplacingMatches(in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: replacement)
                }
            }
        }
        template = text
        isTms = tms
        let osm = text.lowercased().contains("tile.openstreetmap.org")
        containsOpenStreetMap = osm
        var key = (tms ? "tms" : "xyz") + "|" + text
        if osm { key += "|ua=WPF-OpenStreetmap-Editor/1.0" }
        cacheIdentity = String(WOSMSHA256Hex(Data(key.utf8)).prefix(16))
    }

    /// Builds the URL for an XYZ tile; nil when the zoom is out of range or y is outside the world.
    public func buildTileUrl(z: Int, x: Int, y: Int, accessToken: String?) -> String? {
        guard let template = template, !template.isEmpty else { return nil }
        if z < imageMinZoom || z > imageMaxZoom { return nil }
        let n = 1 << z
        let xWrapped = ((x % n) + n) % n
        let yUrl = isTms ? (n - 1) - y : y
        if yUrl < 0 || yUrl >= n { return nil }
        return TileUrlTemplateExpander.expand(template, z: z, x: xWrapped, y: yUrl, accessToken: accessToken)
    }

    static func normalizeSignatures(_ values: [String]) -> [String] {
        values.map { value in
            var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("\"") { text.removeFirst() }
            if text.hasSuffix("\"") { text.removeLast() }
            return text.trimmingCharacters(in: .whitespaces).lowercased()
        }.filter { !$0.isEmpty }
    }
}

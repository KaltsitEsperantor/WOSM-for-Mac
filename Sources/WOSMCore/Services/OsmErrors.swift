import Foundation

/// Errors surfaced by the OSM network layer. Messages are user-facing.
public enum OsmApiError: LocalizedError {
    /// Invalid data / validation failure; the message is shown verbatim.
    case invalidData(String)
    /// Non-2xx HTTP response carrying the status code and response body.
    case http(status: Int, body: String)
    /// Transport failure (connection, timeout, …).
    case connection(String)
    /// The operation was cancelled by the user.
    case cancelled
    /// The standard API and the Overpass fallback both failed.
    case downloadFallbackFailed
    /// 413 from both standard and fallback interfaces during a map download.
    case fallbackUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidData(let message): return message
        case .http(let status, let body): return body.isEmpty ? "HTTP \(status)" : "HTTP \(status): \(body)"
        case .connection(let message): return message
        case .cancelled: return L10n.t("Osm.Download.CanceledRetry")
        case .downloadFallbackFailed: return L10n.t("Osm.Download.Error.FallbackFailed")
        case .fallbackUnavailable: return L10n.t("Osm.Download.Error.FallbackFailed")
        }
    }

    public var statusCode: Int? {
        if case .http(let status, _) = self { return status }
        return nil
    }

    public var responseBody: String {
        if case .http(_, let body) = self { return body }
        return ""
    }

    public var isChangesetBoundingBoxLimitExceeded: Bool {
        guard case .http(let status, let body) = self, status == 413 else { return false }
        return body.range(of: "Changeset bounding box size limit exceeded", options: .caseInsensitive) != nil
    }

    public var isInsufficientWritePermission: Bool {
        guard case .http(let status, let body) = self else { return false }
        if status == 403 { return true }
        let lower = body.lowercased()
        if lower.contains("write_api") { return true }
        if lower.contains("write") && (lower.contains("permission") || lower.contains("scope") || lower.contains("access")) { return true }
        if lower.contains("insufficient") && (lower.contains("permission") || lower.contains("scope")) { return true }
        return false
    }

    public var isUnauthorized: Bool {
        if case .http(let status, _) = self { return status == 401 }
        return false
    }
}

/// Maps an error from an OSM download to the localized message shown in the UI.
public enum OsmDownloadErrorFormatter {
    public static func message(for error: Error) -> String {
        if let api = error as? OsmApiError {
            switch api {
            case .invalidData(let message): return message
            case .downloadFallbackFailed, .fallbackUnavailable: return L10n.t("Osm.Download.Error.FallbackFailed")
            case .cancelled: return L10n.t("Osm.Download.CanceledRetry")
            case .http(let status, _):
                switch status {
                case 400: return L10n.t("Osm.Download.Error.BadRequest")
                case 429: return L10n.t("Osm.Download.Error.TooManyRequests")
                default: return OSMMessageFormat.format(L10n.t("Osm.Download.Error.HttpStatus"), [String(status)])
                }
            case .connection(let message):
                return message.isEmpty ? L10n.t("Osm.Download.Error.Connection") : message
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return L10n.t("Osm.Download.Error.Timeout")
            case .cancelled: return L10n.t("Osm.Download.CanceledRetry")
            default: return L10n.t("Osm.Download.Error.Connection")
            }
        }
        return L10n.t("Osm.Download.Error.Generic")
    }
}

/// Replaces `{0}`, `{0:0.####}`, `{1:N0}`, ... placeholders in localized templates.
public enum OSMMessageFormat {
    public static func format(_ template: String, _ args: [String]) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\{(\\d+)(?::[^}]*)?\\}") else { return template }
        let mutable = NSMutableString(string: template)
        let matches = regex.matches(in: template, options: [], range: NSRange(template.startIndex..<template.endIndex, in: template))
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2, let range = Range(match.range(at: 1), in: template), let index = Int(template[range]), index < args.count else { continue }
            mutable.replaceCharacters(in: match.range, with: args[index])
        }
        return mutable as String
    }

    public static func group(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    /// Replaces numeric placeholders with formatted integers (N0) or decimals.
    public static func formatCount(_ template: String, _ args: [Int]) -> String {
        format(template, args.map { group($0) })
    }
}

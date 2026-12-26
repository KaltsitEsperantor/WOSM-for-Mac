import Foundation

/// Thread-safe file logger. API/upload/revert/update/tile messages go to `tile_requests.log`;
/// startup diagnostics go to `startup.log`. Never throws; file errors are swallowed.
public enum Logger {
    private static let lock = NSLock()
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static var currentTimestamp: String {
        timestampFormatter.string(from: Date())
    }

    /// `[ts] {status} {scheme://host[:port]}` — non-absolute URLs are written redacted.
    public static func log(url: String, status: String) {
        let origin: String
        if let parsed = URL(string: url), let scheme = parsed.scheme, let host = parsed.host {
            origin = parsed.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
        } else {
            origin = redactSensitiveData(url)
        }
        append("[\(currentTimestamp)] \(status) \(origin)", to: AppPaths.tileRequestsLogFile)
    }

    public static func info(_ message: String) {
        append("[\(currentTimestamp)] INFO: \(message)", to: AppPaths.tileRequestsLogFile)
    }

    public static func error(_ message: String, _ error: Error? = nil) {
        var line = "[\(currentTimestamp)] ERROR: \(message)"
        if let error = error {
            let typeName = String(describing: type(of: error))
            let description = (error as NSError).localizedDescription
            line += " | \(typeName): \(description)"
        }
        append(line, to: AppPaths.tileRequestsLogFile)
    }

    public static func startup(_ message: String) {
        append("[\(currentTimestamp)] \(message)", to: AppPaths.startupLogFile)
    }

    /// Redacts token-like query values, JSON fields and Authorization headers to `***`.
    public static func redactSensitiveData(_ value: String) -> String {
        var result = value
        let patterns: [(String, String)] = [
            ("(?i)([?&](?:access_token|token|key|api_key|subscription-key)=)[^&#\\s]+", "$1***"),
            ("(?i)(\"(?:accessToken|access_token|token|apiKey|api_key|subscription-key)\"\\s*:\\s*\")[^\"]*(\")", "$1***$2"),
            ("(?i)(\\b(?:authorization|x-api-key)\\s*[:=]\\s*(?:Bearer\\s+)?)[^\\s,;]+", "$1***"),
        ]
        for (pattern, template) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: template)
        }
        return result
    }

    private static func append(_ line: String, to fileURL: URL) {
        lock.lock()
        defer { lock.unlock() }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        let text = line + "\n"
        guard let data = text.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { handle.closeFile() }
                handle.seekToEndOfFile()
                handle.write(data)
            }
        } else {
            try? data.write(to: fileURL, options: [])
        }
    }
}

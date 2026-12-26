import Foundation

/// Crash-safe file replacement: writes a temporary `.<name>.<guid>.tmp` file in the target
/// directory, fsyncs it and atomically renames it over the destination. On failure the original
/// file is left untouched and the temporary file is removed.
public enum AtomicFile {
    public static func writeAllText(_ text: String, to url: URL, permissions: Int? = nil) throws {
        guard let data = text.data(using: .utf8) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteInapplicableStringEncodingError, userInfo: nil)
        }
        try write(data, to: url, permissions: permissions)
    }

    public static func write(_ data: Data, to url: URL, permissions: Int? = nil) throws {
        try write(to: url, permissions: permissions) { tempURL in
            try data.write(to: tempURL, options: [])
        }
    }

    /// Runs `writer` against a temporary file, then atomically replaces `url` with it.
    public static func write(to url: URL, permissions: Int? = nil, writer: (URL) throws -> Void) throws {
        let full = url.standardizedFileURL
        let directory = full.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        let fileName = full.lastPathComponent
        let temp = directory.appendingPathComponent(".\(fileName).\(MapFeature.newId()).tmp")
        defer {
            if FileManager.default.fileExists(atPath: temp.path) {
                try? FileManager.default.removeItem(at: temp)
            }
        }
        try writer(temp)
        if let permissions = permissions {
            try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: temp.path)
        }
        // Ensure the bytes are on disk before the rename makes them visible.
        if let handle = try? FileHandle(forWritingTo: temp) {
            handle.synchronizeFile()
            handle.closeFile()
        }
        guard rename(temp.path, full.path) == 0 else {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: full.path])
        }
    }

    public static func writeAllText(_ text: String, toPath path: String) throws {
        try writeAllText(text, to: URL(fileURLWithPath: path))
    }
}

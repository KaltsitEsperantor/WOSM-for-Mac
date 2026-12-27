import Foundation
import CoreGraphics

/// On-disk tile cache: `<root>/<identity>/<z>/<xWrapped>/<y><ext>` plus `<y>.notile` markers.
public enum TileDiskCache {
    public static let defaultMaxBytes: Int64 = 1_073_741_824
    public static let defaultMaxAge: TimeInterval = 30 * 24 * 3600
    public static let noTileMarkerText = "No tile at this zoom level"
    public static let extensions = [".png", ".jpg", ".jpeg", ".gif", ".bmp"]

    public static func wrappedX(_ x: Int, z: Int) -> Int {
        let n = 1 << z
        return ((x % n) + n) % n
    }

    public static func baseDirectory(root: URL, identity: String, z: Int, x: Int, y: Int) -> URL {
        root.appendingPathComponent(identity, isDirectory: true)
            .appendingPathComponent(String(z), isDirectory: true)
            .appendingPathComponent(String(wrappedX(x, z: z)), isDirectory: true)
    }

    public static func findCachedFile(root: URL, identity: String, z: Int, x: Int, y: Int) -> URL? {
        let base = baseDirectory(root: root, identity: identity, z: z, x: x, y: y)
        for ext in extensions {
            let url = base.appendingPathComponent("\(y)\(ext)")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    public static func findNoTileMarker(root: URL, identity: String, z: Int, x: Int, y: Int) -> URL? {
        let url = baseDirectory(root: root, identity: identity, z: z, x: x, y: y).appendingPathComponent("\(y).notile")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Reads and validates a cached tile; nil when missing, a no-tile marker exists or the data is invalid.
    public static func readCachedTileData(root: URL, identity: String, z: Int, x: Int, y: Int) -> Data? {
        if findNoTileMarker(root: root, identity: identity, z: z, x: x, y: y) != nil { return nil }
        guard let url = findCachedFile(root: root, identity: identity, z: z, x: x, y: y),
              let data = try? Data(contentsOf: url) else { return nil }
        guard TileImageValidator.validateCachedFile(data) != nil else { return nil }
        return data
    }

    public static func writeTile(_ data: Data, ext: String, root: URL, identity: String, z: Int, x: Int, y: Int) throws {
        let base = baseDirectory(root: root, identity: identity, z: z, x: x, y: y)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        try AtomicFile.write(data, to: base.appendingPathComponent("\(y)\(ext)"))
    }

    public static func writeNoTileMarker(root: URL, identity: String, z: Int, x: Int, y: Int) throws {
        let base = baseDirectory(root: root, identity: identity, z: z, x: x, y: y)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        try AtomicFile.write(Data(noTileMarkerText.utf8), to: base.appendingPathComponent("\(y).notile"))
    }

    /// Deletes tiles older than `maxAge`, then the oldest survivors until the cache fits `maxBytes`.
    public static func trim(root: URL, maxBytes: Int64 = defaultMaxBytes, maxAge: TimeInterval = defaultMaxAge, now: Date = Date()) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles]) else { return }
        var files: [(url: URL, size: Int64, modified: Date)] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            files.append((url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast))
        }
        let cutoff = now.addingTimeInterval(-maxAge)
        var survivors: [(url: URL, size: Int64, modified: Date)] = []
        for file in files {
            if file.modified < cutoff {
                try? fm.removeItem(at: file.url)
            } else {
                survivors.append(file)
            }
        }
        var total = survivors.reduce(Int64(0)) { $0 + $1.size }
        if total > maxBytes {
            for file in survivors.sorted(by: { $0.modified < $1.modified }) {
                if total <= maxBytes { break }
                try? fm.removeItem(at: file.url)
                total -= file.size
            }
        }
    }
}

/// Thread-safe LRU cache of decoded tile images with entry and byte budgets.
public final class TileMemoryCache {
    private struct Entry {
        var image: CGImage
        var cost: Int
        var stamp: UInt64
    }

    public let maxEntries: Int
    public let maxBytes: Int
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var counter: UInt64 = 0
    private var currentBytes = 0

    public init(maxEntries: Int, maxBytes: Int) {
        precondition(maxEntries > 0 && maxBytes > 0)
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public var currentByteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return currentBytes
    }

    public func get(_ key: String) -> CGImage? {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[key] else { return nil }
        counter += 1
        entry.stamp = counter
        entries[key] = entry
        return entry.image
    }

    public func set(_ key: String, image: CGImage, cost: Int? = nil) {
        let byteCost = cost ?? max(1, image.width * image.height * 4)
        lock.lock()
        defer { lock.unlock() }
        if let old = entries.removeValue(forKey: key) { currentBytes -= old.cost }
        counter += 1
        entries[key] = Entry(image: image, cost: byteCost, stamp: counter)
        currentBytes += byteCost
        while entries.count > maxEntries || currentBytes > maxBytes {
            guard let oldest = entries.min(by: { $0.value.stamp < $1.value.stamp }) else { break }
            entries.removeValue(forKey: oldest.key)
            currentBytes -= oldest.value.cost
        }
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        currentBytes = 0
        lock.unlock()
    }
}

import Foundation
import CoreGraphics
import WOSMNative

/// Loads tile images for one source: memory cache -> disk cache -> HTTP, with validation,
/// no-tile markers, in-flight de-duplication and optional parent-tile fallback.
public final class TileService {
    public static let defaultUserAgent = "WOSM-macOS/\(AppInfo.version)"
    public static let maxTileBytes = TileImageValidator.maxResponseBytes

    /// Result of one network tile fetch (cache hits and no-tile markers are reported separately).
    public enum TileFetchOutcome {
        case loaded
        case noTile
        case failed(statusCode: Int?)
    }

    /// Optional observer for network fetch outcomes (called on a background queue). Used by the main
    /// window to detect a blocked/unreachable imagery source and fall back to another tile source.
    public var onFetchOutcome: ((TileFetchOutcome) -> Void)?

    public let source: TileSource
    public let cacheRoot: URL
    public let accessToken: String?
    public let userAgent: String
    public let memoryCache: TileMemoryCache

    private let session: URLSession
    private let queue = DispatchQueue(label: "org.wosm.tiles", qos: .utility, attributes: .concurrent)
    private let lock = NSLock()
    private var inFlight: [String: [(CGImage?) -> Void]] = [:]

    public init(source: TileSource, cacheRoot: URL = AppPaths.tileCacheDirectory, accessToken: String? = nil, userAgent: String = TileService.defaultUserAgent, memoryCache: TileMemoryCache? = nil) {
        self.source = source
        self.cacheRoot = cacheRoot
        self.accessToken = accessToken
        self.userAgent = userAgent
        self.memoryCache = memoryCache ?? TileMemoryCache(maxEntries: 1024, maxBytes: 256 * 1024 * 1024)
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = source.containsOpenStreetMap ? 2 : 16
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = ["User-Agent": userAgent]
        session = URLSession(configuration: config)
    }

    /// Cancels outstanding requests and invalidates the URL session (call when a service is discarded).
    public func shutdown() {
        lock.lock()
        inFlight.removeAll()
        lock.unlock()
        session.invalidateAndCancel()
    }

    /// Loads the tile image, falling back to parent tiles when the source defines no-tile
    /// signatures. Completion runs on the main queue; `imageZoom` is the zoom level of the
    /// returned image (equal to `z` for exact tiles, smaller for scaled-up parent tiles).
    public func loadImage(z: Int, x: Int, y: Int, completion: @escaping (CGImage?, Int) -> Void) {
        if let key = memoryKey(z: z, x: x, y: y), let cached = memoryCache.get(key) {
            DispatchQueue.main.async { completion(cached, z) }
            return
        }
        loadExact(z: z, x: x, y: y) { [weak self] image in
            guard let self = self else { return }
            if let image = image {
                DispatchQueue.main.async { completion(image, z) }
                return
            }
            guard self.source.allowsParentFallback else {
                DispatchQueue.main.async { completion(nil, z) }
                return
            }
            self.loadParent(z: z - 1, targetX: x, targetY: y, originalZoom: z) { fallbackImage, fallbackZoom in
                DispatchQueue.main.async { completion(fallbackImage, fallbackZoom) }
            }
        }
    }

    private func loadParent(z: Int, targetX: Int, targetY: Int, originalZoom: Int, completion: @escaping (CGImage?, Int) -> Void) {
        guard z >= source.imageMinZoom, z >= 0 else {
            completion(nil, originalZoom)
            return
        }
        let shift = originalZoom - z
        let px = targetX >> shift
        let py = targetY >> shift
        if let key = memoryKey(z: z, x: px, y: py), let cached = memoryCache.get(key) {
            completion(cached, z)
            return
        }
        loadExact(z: z, x: px, y: py) { [weak self] image in
            guard let self = self else { return }
            if let image = image {
                completion(image, z)
            } else {
                self.loadParent(z: z - 1, targetX: targetX, targetY: targetY, originalZoom: originalZoom, completion: completion)
            }
        }
    }

    private func memoryKey(z: Int, x: Int, y: Int) -> String? {
        guard let template = source.template, !template.isEmpty, z >= source.imageMinZoom, z <= source.imageMaxZoom else { return nil }
        return "\(source.cacheIdentity)|\(z)/\(TileDiskCache.wrappedX(x, z: z))/\(y)"
    }

    /// Fetches bytes (or memory image) for an exact XYZ tile, de-duplicating concurrent requests.
    private func loadExact(z: Int, x: Int, y: Int, completion: @escaping (CGImage?) -> Void) {
        guard let key = memoryKey(z: z, x: x, y: y) else {
            completion(nil)
            return
        }
        lock.lock()
        if var waiters = inFlight[key] {
            waiters.append(completion)
            inFlight[key] = waiters
            lock.unlock()
            return
        }
        inFlight[key] = [completion]
        lock.unlock()

        queue.async { [weak self] in
            guard let self = self else { return }
            self.fetchAndDecode(z: z, x: x, y: y) { image in
                self.lock.lock()
                let waiters = self.inFlight.removeValue(forKey: key) ?? []
                self.lock.unlock()
                if let image = image {
                    self.memoryCache.set(key, image: image)
                }
                for waiter in waiters { waiter(image) }
            }
        }
    }

    private func fetchAndDecode(z: Int, x: Int, y: Int, completion: @escaping (CGImage?) -> Void) {
        if let data = TileDiskCache.readCachedTileData(root: cacheRoot, identity: source.cacheIdentity, z: z, x: x, y: y) {
            completion(decode(data))
            return
        }
        guard let urlString = source.buildTileUrl(z: z, x: x, y: y, accessToken: accessToken), let url = URL(string: urlString) else {
            completion(nil)
            return
        }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        Logger.log(url: urlString, status: "START")
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }
            guard let http = response as? HTTPURLResponse, let data = data, error == nil else {
                if let error = error { Logger.error("Tile request failed: \(url.host ?? "")", error) }
                self.onFetchOutcome?(.failed(statusCode: nil))
                completion(nil)
                return
            }
            Logger.log(url: urlString, status: "\(http.statusCode)")
            guard (200..<300).contains(http.statusCode), !data.isEmpty, data.count <= TileService.maxTileBytes else {
                self.onFetchOutcome?(.failed(statusCode: http.statusCode))
                completion(nil)
                return
            }
            // No-tile signatures (ETag / MD5) mark the tile so parent fallback can take over.
            let etag = TileSource.normalizeSignatures([http.headerValue("ETag") ?? ""]).first
            if let etag = etag, self.source.noTileEtags.contains(etag) {
                try? TileDiskCache.writeNoTileMarker(root: self.cacheRoot, identity: self.source.cacheIdentity, z: z, x: x, y: y)
                self.onFetchOutcome?(.noTile)
                completion(nil)
                return
            }
            if !self.source.noTileMd5s.isEmpty, self.source.noTileMd5s.contains(WOSMMD5Hex(data).lowercased()) {
                try? TileDiskCache.writeNoTileMarker(root: self.cacheRoot, identity: self.source.cacheIdentity, z: z, x: x, y: y)
                self.onFetchOutcome?(.noTile)
                completion(nil)
                return
            }
            guard let ext = TileImageValidator.validate(data, mediaType: http.headerValue("Content-Type")) else {
                Logger.info("Rejected non-tile response from \(url.host ?? "") (\(data.count) bytes)")
                self.onFetchOutcome?(.failed(statusCode: http.statusCode))
                completion(nil)
                return
            }
            do {
                try TileDiskCache.writeTile(data, ext: ext, root: self.cacheRoot, identity: self.source.cacheIdentity, z: z, x: x, y: y)
            } catch {
                Logger.error("Failed to write tile cache", error)
            }
            let image = self.decode(data)
            self.onFetchOutcome?(image == nil ? .failed(statusCode: http.statusCode) : .loaded)
            completion(image)
        }
        task.resume()
    }

    private func decode(_ data: Data) -> CGImage? {
        WOSMCreateImageFromData(data)
    }
}

private extension HTTPURLResponse {
    /// Case-insensitive header lookup that works on macOS 10.13 (value(forHTTPHeaderField:) is 10.15+).
    func headerValue(_ name: String) -> String? {
        for (key, value) in allHeaderFields {
            if let keyString = key as? String, keyString.caseInsensitiveCompare(name) == .orderedSame {
                return (value as? String) ?? "\(value)"
            }
        }
        return nil
    }
}

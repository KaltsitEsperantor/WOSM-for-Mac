import AppKit
import CoreGraphics
import WOSMCore

/// OSM standard-tile preview map for the download dialog: left-drag selects a bounding box,
/// right-drag pans, wheel zooms (anchored at the pointer), selection clears on zoom/pan.
final class OsmDownloadMapView: NSView {
    static let minimumZoom = 1
    static let maximumZoom = 19
    private static let tileBuffer = 1
    private static let workerLimit = 2

    /// Current map center and zoom (zoom 1..19, initial world view at (0,0)).
    private(set) var centerLat: Double = 0
    private(set) var centerLon: Double = 0
    private(set) var zoom: Int = 1

    /// Committed selection in geographic coordinates (nil when nothing selected).
    private(set) var selectedBounds: GeoBounds?

    /// Disabled while a download is running.
    var isInteractionEnabled = true

    var onSelectionChanged: ((GeoBounds?) -> Void)?
    var onZoomChanged: ((Int) -> Void)?
    /// Reports whether any preview tile is currently loaded (drives the "tiles unavailable" status).
    var onTileAvailabilityChanged: ((Bool) -> Void)?

    private let tileService: TileService

    private struct TileKey: Hashable {
        let z: Int
        let x: Int
        let y: Int
    }

    private var tiles: [TileKey: NSImage] = [:]
    private var pending: Set<TileKey> = []
    private var failed: Set<TileKey> = []
    private var selectionStart: CGPoint?
    private var rubberBandRect: NSRect?
    private var panStart: CGPoint?
    private var panAccumulated: CGFloat = 0
    private var scrollAccumulator: CGFloat = 0
    private var trackingArea: NSTrackingArea?

    init() {
        let preset = TileSourcePreset(
            name: "OpenStreetMap",
            source: "xyz:https://tile.openstreetmap.org/{z}/{x}/{y}.png",
            mapMaxZoom: 19,
            imageMaxZoom: 19,
            attributionText: "© OpenStreetMap contributors",
            attributionUrl: "https://www.openstreetmap.org/copyright")
        let source = try! TileSource(preset: preset)
        tileService = TileService(source: source, memoryCache: TileMemoryCache(maxEntries: 256, maxBytes: 64 * 1024 * 1024))
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Cancels pending tile requests and releases the URL session.
    func shutdown() {
        tileService.shutdown()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = trackingArea { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: panStart != nil ? .closedHand : (selectionStart != nil ? .crosshair : .crosshair))
    }

    override func layout() {
        super.layout()
        needsDisplay = true
        // Load preview tiles once the viewport has a real size (and after resizes).
        requestTiles()
    }

    // MARK: - Coordinate math

    private func centerPixel(atZoom z: Int) -> (x: Double, y: Double) {
        let pixel = GeoConverter.latLonToPixelXY(latitude: centerLat, longitude: centerLon, zoom: z)
        return (pixel.pixelX, pixel.pixelY)
    }

    private func worldSize(_ z: Int) -> Double {
        Double(GeoConverter.tileSize) * Double(GeoConverter.tileCount(zoom: z))
    }

    func screenPoint(for geo: GeoPoint, atZoom z: Int? = nil) -> CGPoint {
        let useZoom = z ?? zoom
        let pixel = GeoConverter.latLonToPixelXY(latitude: geo.latitude, longitude: geo.longitude, zoom: useZoom)
        let center = centerPixel(atZoom: useZoom)
        return CGPoint(x: pixel.pixelX - center.x + Double(bounds.width) / 2.0, y: pixel.pixelY - center.y + Double(bounds.height) / 2.0)
    }

    func geoPoint(forScreen point: CGPoint) -> GeoPoint {
        let center = centerPixel(atZoom: zoom)
        let pixelX = Double(point.x) - Double(bounds.width) / 2.0 + center.x
        let pixelY = Double(point.y) - Double(bounds.height) / 2.0 + center.y
        let result = GeoConverter.pixelXYToLatLon(pixelX: pixelX, pixelY: pixelY, zoom: zoom)
        return GeoPoint(longitude: result.longitude, latitude: result.latitude)
    }

    /// Converts a screen-space rectangle to geographic bounds (north-west / south-east corners).
    func bounds(forScreenRect rect: NSRect) -> GeoBounds {
        let nw = geoPoint(forScreen: CGPoint(x: rect.minX, y: rect.minY))
        let se = geoPoint(forScreen: CGPoint(x: rect.maxX, y: rect.maxY))
        return GeoBounds(
            minLongitude: max(min(nw.longitude, se.longitude), -180),
            minLatitude: max(min(nw.latitude, se.latitude), -90),
            maxLongitude: min(max(nw.longitude, se.longitude), 180),
            maxLatitude: min(max(nw.latitude, se.latitude), 90))
    }

    private func screenRect(for bounds: GeoBounds) -> NSRect {
        let nw = screenPoint(for: GeoPoint(longitude: bounds.minLongitude, latitude: bounds.maxLatitude))
        let se = screenPoint(for: GeoPoint(longitude: bounds.maxLongitude, latitude: bounds.minLatitude))
        return NSRect(x: min(nw.x, se.x), y: min(nw.y, se.y), width: abs(se.x - nw.x), height: abs(se.y - nw.y))
    }

    // MARK: - Viewport changes

    /// Moves the center by a screen-pixel delta (drag direction: content follows the pointer).
    private func applyPan(dx: Double, dy: Double) {
        let center = centerPixel(atZoom: zoom)
        let world = worldSize(zoom)
        var newX = center.x - dx
        newX = newX.truncatingRemainder(dividingBy: world)
        if newX < 0 { newX += world }
        let newY = min(max(center.y - dy, 0.0), world - 1e-6)
        let result = GeoConverter.pixelXYToLatLon(pixelX: newX, pixelY: newY, zoom: zoom)
        centerLat = min(max(result.latitude, -GeoConverter.maxLatitude), GeoConverter.maxLatitude)
        centerLon = result.longitude
    }

    /// Changes zoom by `delta` steps keeping `anchor` (screen point) fixed; clears the selection.
    func changeZoom(by delta: Int, anchor: CGPoint?) {
        let newZoom = min(max(zoom + delta, OsmDownloadMapView.minimumZoom), OsmDownloadMapView.maximumZoom)
        guard newZoom != zoom else { return }
        if let anchor = anchor, bounds.width > 0, bounds.height > 0 {
            let anchorGeo = geoPoint(forScreen: anchor)
            zoom = newZoom
            let pixel = GeoConverter.latLonToPixelXY(latitude: anchorGeo.latitude, longitude: anchorGeo.longitude, zoom: zoom)
            let centerX = pixel.pixelX - Double(anchor.x) + Double(bounds.width) / 2.0
            let centerY = pixel.pixelY - Double(anchor.y) + Double(bounds.height) / 2.0
            let world = worldSize(zoom)
            var wrappedX = centerX.truncatingRemainder(dividingBy: world)
            if wrappedX < 0 { wrappedX += world }
            let clampedY = min(max(centerY, 0.0), world - 1e-6)
            let result = GeoConverter.pixelXYToLatLon(pixelX: wrappedX, pixelY: clampedY, zoom: zoom)
            centerLat = min(max(result.latitude, -GeoConverter.maxLatitude), GeoConverter.maxLatitude)
            centerLon = result.longitude
        } else {
            zoom = newZoom
        }
        clearSelection()
        onZoomChanged?(zoom)
        needsDisplay = true
        requestTiles()
    }

    /// Centers the map on a searched place and fits the bounds (or uses zoom 14).
    func focus(on center: GeoPoint, bounds searchBounds: GeoBounds?) {
        centerLat = GeoConverter.clampLatitude(center.latitude)
        centerLon = center.longitude
        if let b = searchBounds, b.isValid, bounds.width > 1, bounds.height > 1 {
            let a = GeoConverter.latLonToPixelXY(latitude: center.latitude, longitude: b.minLongitude, zoom: 0)
            let c = GeoConverter.latLonToPixelXY(latitude: center.latitude, longitude: b.maxLongitude, zoom: 0)
            let d = GeoConverter.latLonToPixelXY(latitude: b.minLatitude, longitude: center.longitude, zoom: 0)
            let e = GeoConverter.latLonToPixelXY(latitude: b.maxLatitude, longitude: center.longitude, zoom: 0)
            let widthAtZero = abs(c.pixelX - a.pixelX)
            let heightAtZero = abs(e.pixelY - d.pixelY)
            let usableWidth = Double(bounds.width) * 0.85
            let usableHeight = Double(bounds.height) * 0.85
            var best = OsmDownloadMapView.minimumZoom
            for z in OsmDownloadMapView.minimumZoom...OsmDownloadMapView.maximumZoom {
                let scale = pow(2.0, Double(z))
                if widthAtZero * scale <= usableWidth && heightAtZero * scale <= usableHeight { best = z }
            }
            zoom = best
        } else {
            zoom = 14
        }
        clearSelection()
        onZoomChanged?(zoom)
        needsDisplay = true
        requestTiles()
    }

    /// Developer/CI hook: selects via a screen-space rectangle (exercises the drag path).
    func debugSetSelection(screenRect rect: NSRect) {
        debugSetSelection(bounds(forScreenRect: rect))
    }

    /// Developer/CI hook: selects the given bounds as if the user dragged a rectangle.
    func debugSetSelection(_ bounds: GeoBounds) {
        selectedBounds = bounds
        rubberBandRect = nil
        selectionStart = nil
        onSelectionChanged?(bounds)
        needsDisplay = true
    }

    private func clearSelection() {
        selectedBounds = nil
        rubberBandRect = nil
        selectionStart = nil
        onSelectionChanged?(nil)
    }

    // MARK: - Tile loading

    private func requestTiles() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let center = centerPixel(atZoom: zoom)
        let range = TileRenderLayout.getVisibleTileRange(
            centerPixelX: center.x, centerPixelY: center.y,
            viewportWidth: Double(bounds.width), viewportHeight: Double(bounds.height),
            zoom: zoom, tileBuffer: OsmDownloadMapView.tileBuffer)
        let requests = TileRenderLayout.enumerateRequestsByDistance(range, centerPixelX: center.x, centerPixelY: center.y)
        var issued = 0
        for request in requests {
            let key = TileKey(z: zoom, x: request.x, y: request.y)
            if tiles[key] != nil || pending.contains(key) || failed.contains(key) { continue }
            if pending.count >= OsmDownloadMapView.workerLimit || issued >= OsmDownloadMapView.workerLimit { break }
            issued += 1
            pending.insert(key)
            let requestedZoom = zoom
            tileService.loadImage(z: zoom, x: request.x, y: request.y) { [weak self] image, imageZoom in
                guard let self = self else { return }
                self.pending.remove(key)
                if let image = image {
                    let shift = max(0, requestedZoom - imageZoom)
                    let actual = TileKey(z: imageZoom, x: request.x >> shift, y: request.y >> shift)
                    self.tiles[actual] = NSImage(cgImage: image, size: NSSize(width: 256, height: 256))
                } else {
                    self.failed.insert(key)
                }
                self.needsDisplay = true
                self.requestTiles()
                self.reportTileAvailability()
            }
        }
        reportTileAvailability()
    }

    private func reportTileAvailability() {
        // Any tile at the current or an ancestor zoom counts as usable preview content.
        let available = tiles.keys.contains { $0.z <= zoom } || !pending.isEmpty
        onTileAvailabilityChanged?(available)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        context.cgContext.clip(to: bounds)
        ThemeUI.mapBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        context.cgContext.interpolationQuality = .none
        let center = centerPixel(atZoom: zoom)
        let w = Double(bounds.width)
        let h = Double(bounds.height)
        let dpr = Double(window?.backingScaleFactor ?? 1)
        // Lower zoom levels first so freshly loaded tiles paint over scaled ancestors.
        for (key, image) in tiles.sorted(by: { $0.key.z < $1.key.z }) {
            let tileScale = pow(2.0, Double(zoom - key.z))
            let tileSize = 256.0 * tileScale
            let rawLeft = Double(key.x) * tileSize - center.x + w / 2.0
            let rawTop = Double(key.y) * tileSize - center.y + h / 2.0
            if rawLeft + tileSize < -0.5 || rawLeft > w + 0.5 || rawTop + tileSize < -0.5 || rawTop > h + 0.5 { continue }
            let left = TileRenderLayout.snapToDevicePixel(rawLeft, dpiScale: dpr)
            let top = TileRenderLayout.snapToDevicePixel(rawTop, dpiScale: dpr)
            let right = TileRenderLayout.snapToDevicePixel(rawLeft + tileSize, dpiScale: dpr)
            let bottom = TileRenderLayout.snapToDevicePixel(rawTop + tileSize, dpiScale: dpr)
            let rect = NSRect(x: left, y: top, width: max(1, right - left + 0.5), height: max(1, bottom - top + 0.5))
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.none.rawValue])
        }
        // Selection rectangle: accent 2 px border + selection brush @0.65.
        var rect: NSRect?
        if let start = selectionStart, let current = currentPointer {
            rect = NSRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(current.x - start.x), height: abs(current.y - start.y))
        } else if let band = rubberBandRect {
            rect = band
        } else if let selected = selectedBounds {
            rect = screenRect(for: selected)
        }
        if let rect = rect, rect.width > 0 || selectionStart != nil {
            ThemeUI.selection.withAlphaComponent(0.65).setFill()
            rect.fill()
            ThemeUI.accent.setStroke()
            let path = NSBezierPath(rect: rect)
            path.lineWidth = 2.0
            path.stroke()
        }
        context.restoreGraphicsState()
    }

    private var currentPointer: CGPoint?

    // MARK: - Mouse / wheel

    override func mouseDown(with event: NSEvent) {
        guard isInteractionEnabled, panStart == nil, selectionStart == nil else { return }
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        currentPointer = p
        selectionStart = p
        rubberBandRect = nil
        selectedBounds = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isInteractionEnabled, selectionStart != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        currentPointer = p
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = selectionStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        currentPointer = p
        selectionStart = nil
        rubberBandRect = nil
        let rect = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
        if rect.width < 4 || rect.height < 4 {
            clearSelection()
        } else {
            let bounds = self.bounds(forScreenRect: rect)
            selectedBounds = bounds
            onSelectionChanged?(bounds)
        }
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        guard isInteractionEnabled, selectionStart == nil, panStart == nil else { return }
        window?.makeFirstResponder(self)
        panStart = convert(event.locationInWindow, from: nil)
        panAccumulated = 0
        NSCursor.closedHand.set()
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard isInteractionEnabled, let last = panStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        let dx = Double(p.x - last.x), dy = Double(p.y - last.y)
        panStart = p
        panAccumulated += CGFloat(abs(dx) + abs(dy))
        applyPan(dx: dx, dy: dy)
        needsDisplay = true
        if panAccumulated >= 160 {
            // Commit-and-re-render during long pans.
            panAccumulated = 0
            requestTiles()
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        panStart = nil
        window?.invalidateCursorRects(for: self)
        clearSelection()
        needsDisplay = true
        requestTiles()
        NSCursor.crosshair.set()
    }

    override func scrollWheel(with event: NSEvent) {
        guard isInteractionEnabled else { return }
        if panStart != nil {
            panStart = nil
            clearSelection()
            requestTiles()
        }
        let p = convert(event.locationInWindow, from: nil)
        let dy = event.scrollingDeltaY
        if dy == 0 { return }
        if event.hasPreciseScrollingDeltas {
            scrollAccumulator += dy
            let threshold: CGFloat = 22
            while scrollAccumulator >= threshold {
                scrollAccumulator -= threshold
                changeZoom(by: 1, anchor: p)
            }
            while scrollAccumulator <= -threshold {
                scrollAccumulator += threshold
                changeZoom(by: -1, anchor: p)
            }
        } else {
            changeZoom(by: dy > 0 ? 1 : -1, anchor: p)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        currentPointer = convert(event.locationInWindow, from: nil)
    }

    override func mouseExited(with event: NSEvent) {
        if selectionStart == nil { currentPointer = nil }
    }
}

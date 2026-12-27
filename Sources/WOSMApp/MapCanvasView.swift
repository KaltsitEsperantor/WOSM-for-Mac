import AppKit
import CoreGraphics
import WOSMCore

enum EditorMode {
    case pan
    case select
    case boxSelect
    case drawLine
    case drawArea
    case addPoint
    case move
    case rotate
}

/// The map viewport: staged raster tile rendering (previous layer kept as scaled fallback until
/// the new set is usable), vector rendering with the original style/label/symbol rules, and all
/// pointer interactions (pan, zoom, select, box select, draw, move, rotate, vertex drag).
final class MapCanvasView: NSView {
    weak var controller: MainWindowController?

    let session: EditorSession

    // Viewport state (geographic center in document coordinates).
    var centerLat: Double = 20.0
    var centerLon: Double = 0.0
    var zoom: Int = 2
    var maxZoom: Int = 22

    var displayTransform: MapDisplayTransform = .identity
    var darkAppearance: Bool = false
    var dataLayerVisible: Bool = true
    var dataLayerOpacity: Double = 1.0
    /// Whether to hatch the area outside the active data layer's `downloadBounds` (View ▸ Draw boundaries of downloaded data).
    var showDownloadedArea: Bool = true

    var mode: EditorMode = .select {
        didSet {
            if mode != .drawLine && mode != .drawArea && mode != .addPoint {
                if session.isDrafting { session.cancelDraft() }
            }
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }

    var onCursorGeo: ((GeoPoint?) -> Void)?

    /// Diagnostics counters (draw calls and tiles actually composited).
    private(set) var drawCallCount = 0
    private(set) var tilesDrawnCount = 0
    private(set) var vectorFeaturesDrawnCount = 0

    // MARK: Tile staging state

    private struct TileKey: Hashable {
        let z: Int
        let x: Int
        let y: Int
    }

    private final class TileLayerState {
        let zoom: Int
        let centerPixelX: Double
        let centerPixelY: Double
        let viewportWidth: Double
        let viewportHeight: Double
        let range: TileRange
        var tiles: [TileKey: NSImage] = [:]
        var requested: Set<TileKey> = []
        var finished: Set<TileKey> = []
        var didPrefetch = false

        init(zoom: Int, centerPixelX: Double, centerPixelY: Double, viewportWidth: Double, viewportHeight: Double, range: TileRange) {
            self.zoom = zoom
            self.centerPixelX = centerPixelX
            self.centerPixelY = centerPixelY
            self.viewportWidth = viewportWidth
            self.viewportHeight = viewportHeight
            self.range = range
        }
    }

    private var activeStates: [String: TileLayerState] = [:]
    private var stagingStates: [String: TileLayerState] = [:]
    private var outstandingPerLayer: [String: Int] = [:]
    private var globalOutstanding = 0
    private var tileServices: [String: TileService] = [:]

    // Interaction state.
    private enum DragState {
        case none
        case pan(lastPoint: CGPoint)
        case vertex(feature: MapFeature, part: Int, index: Int, originalPoint: GeoPoint, baseline: [ObjectIdentifier: [[GeoPoint]]], lastPlan: [FeaturePartsChange])
        case move(startGeo: GeoPoint, baseline: [ObjectIdentifier: [[GeoPoint]]], lastPlan: [FeaturePartsChange])
        case rotate(centerScreen: CGPoint, startAngle: Double, baseline: [ObjectIdentifier: [[GeoPoint]]], lastPlan: [FeaturePartsChange])
        case boxSelect(start: CGPoint, additive: Bool)
    }

    private var dragState: DragState = .none
    private var boxSelectRect: NSRect?
    private var hoverFeature: MapFeature?
    private var hoverVertex: (feature: MapFeature, part: Int, index: Int)?
    private var currentMouse: CGPoint?
    private var draftSnapKind: SnapKind = .none
    private var scrollAccumulator: CGFloat = 0
    private var trackingArea: NSTrackingArea?

    private enum SnapKind: Equatable {
        case none
        case vertex
        case segment
    }

    init(session: EditorSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = trackingArea { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch mode {
        case .pan: cursor = .openHand
        case .drawLine, .drawArea, .addPoint: cursor = .crosshair
        case .move: cursor = .openHand
        case .rotate: cursor = .closedHand
        default: cursor = .arrow
        }
        addCursorRect(bounds, cursor: cursor)
    }

    override func layout() {
        super.layout()
        needsDisplay = true
    }

    // MARK: - Public viewport API

    func setTileService(_ service: TileService?, forLayerId id: String, signature: String) {
        let key = id + "|" + signature
        if tileServices[key] !== service {
            tileServices[key] = service
            activeStates.removeValue(forKey: id)
            stagingStates.removeValue(forKey: id)
            invalidateTiles()
        }
    }

    func tileService(forLayerId id: String, signature: String) -> TileService? {
        tileServices[id + "|" + signature]
    }

    func zoomIn() { setZoom(zoom + 1, anchor: nil) }
    func zoomOut() { setZoom(zoom - 1, anchor: nil) }

    func setZoom(_ newZoom: Int, anchor: CGPoint?) {
        let clamped = min(max(newZoom, 0), maxZoom)
        guard clamped != zoom else { return }
        if let anchor = anchor, bounds.width > 0, bounds.height > 0 {
            let anchorGeo = geoPoint(forScreen: anchor)
            zoom = clamped
            let display = displayTransform.documentToDisplay(anchorGeo)
            let pixel = GeoConverter.latLonToPixelXY(latitude: display.latitude, longitude: display.longitude, zoom: zoom)
            let centerPixelX = pixel.pixelX - Double(anchor.x) + Double(bounds.width) / 2.0
            let centerPixelY = pixel.pixelY - Double(anchor.y) + Double(bounds.height) / 2.0
            let centerDisplay = GeoConverter.pixelXYToLatLon(pixelX: centerPixelX, pixelY: centerPixelY, zoom: zoom)
            let centerGeo = displayTransform.displayToDocument(GeoPoint(longitude: centerDisplay.longitude, latitude: centerDisplay.latitude))
            if centerGeo.isValid {
                centerLat = centerGeo.latitude
                centerLon = centerGeo.longitude
            }
        } else {
            zoom = clamped
        }
        needsDisplay = true
        controller?.canvasViewportDidChange()
    }

    /// Zooms and centers so the geographic bounds fit the viewport.
    func fit(to geoBounds: GeoBounds) {
        guard geoBounds.isValid, bounds.width > 1, bounds.height > 1 else { return }
        let minDisplay = displayTransform.documentToDisplay(GeoPoint(longitude: geoBounds.minLongitude, latitude: geoBounds.minLatitude))
        let maxDisplay = displayTransform.documentToDisplay(GeoPoint(longitude: geoBounds.maxLongitude, latitude: geoBounds.maxLatitude))
        guard minDisplay.isValid, maxDisplay.isValid else { return }
        let centerDisplay = GeoPoint(longitude: (minDisplay.longitude + maxDisplay.longitude) / 2, latitude: (minDisplay.latitude + maxDisplay.latitude) / 2)
        let centerDoc = displayTransform.displayToDocument(centerDisplay)
        let a = GeoConverter.latLonToPixelXY(latitude: centerDisplay.latitude, longitude: minDisplay.longitude, zoom: 0)
        let b = GeoConverter.latLonToPixelXY(latitude: centerDisplay.latitude, longitude: maxDisplay.longitude, zoom: 0)
        let c = GeoConverter.latLonToPixelXY(latitude: minDisplay.latitude, longitude: centerDisplay.longitude, zoom: 0)
        let d = GeoConverter.latLonToPixelXY(latitude: maxDisplay.latitude, longitude: centerDisplay.longitude, zoom: 0)
        let widthAtZero = abs(b.pixelX - a.pixelX)
        let heightAtZero = abs(d.pixelY - c.pixelY)
        let usableWidth = Double(bounds.width) * 0.85
        let usableHeight = Double(bounds.height) * 0.85
        var best = 0
        if widthAtZero < 1e-6 && heightAtZero < 1e-6 {
            best = 16
        } else {
            for z in 0...maxZoom {
                let scale = pow(2.0, Double(z))
                if widthAtZero * scale <= usableWidth && heightAtZero * scale <= usableHeight {
                    best = z
                }
            }
        }
        centerLat = centerDoc.latitude
        centerLon = centerDoc.longitude
        zoom = min(best, maxZoom)
        needsDisplay = true
        controller?.canvasViewportDidChange()
    }

    var visibleGeoBounds: GeoBounds {
        guard bounds.width > 0, bounds.height > 0 else { return .invalid }
        var points: [GeoPoint] = []
        let samples: [(CGFloat, CGFloat)] = [(0, 0), (bounds.width, 0), (0, bounds.height), (bounds.width, bounds.height), (bounds.width / 2, bounds.height / 2)]
        for sample in samples {
            let geo = geoPoint(forScreen: CGPoint(x: sample.0, y: sample.1))
            if geo.isValid { points.append(geo) }
        }
        return GeoBounds.from(points: points)
    }

    /// Drops in-flight bookkeeping and forces a redraw (viewport or layer stack changed).
    func invalidateTiles() {
        outstandingPerLayer.removeAll()
        globalOutstanding = 0
        needsDisplay = true
    }

    func clearTileCaches() {
        activeStates.removeAll()
        stagingStates.removeAll()
        outstandingPerLayer.removeAll()
        globalOutstanding = 0
        needsDisplay = true
    }

    // MARK: - Coordinate conversion

    private func centerPixel(atZoom z: Int) -> (x: Double, y: Double) {
        let display = displayTransform.documentToDisplay(GeoPoint(longitude: centerLon, latitude: centerLat))
        let pixel = GeoConverter.latLonToPixelXY(latitude: display.latitude, longitude: display.longitude, zoom: z)
        return (pixel.pixelX, pixel.pixelY)
    }

    func screenPoint(for geo: GeoPoint) -> CGPoint {
        guard bounds.width > 0 else { return .zero }
        let display = displayTransform.documentToDisplay(geo)
        let pixel = GeoConverter.latLonToPixelXY(latitude: display.latitude, longitude: display.longitude, zoom: zoom)
        let center = centerPixel(atZoom: zoom)
        return CGPoint(x: pixel.pixelX - center.x + Double(bounds.width) / 2.0, y: pixel.pixelY - center.y + Double(bounds.height) / 2.0)
    }

    func geoPoint(forScreen point: CGPoint) -> GeoPoint {
        guard bounds.width > 0 else { return GeoPoint(longitude: .nan, latitude: .nan) }
        let center = centerPixel(atZoom: zoom)
        let pixelX = Double(point.x) - Double(bounds.width) / 2.0 + center.x
        let pixelY = Double(point.y) - Double(bounds.height) / 2.0 + center.y
        let display = GeoConverter.pixelXYToLatLon(pixelX: pixelX, pixelY: pixelY, zoom: zoom)
        return displayTransform.displayToDocument(GeoPoint(longitude: display.longitude, latitude: display.latitude))
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }
        drawCallCount += 1
        context.saveGraphicsState()
        // Clip to our own bounds: the layer-backed dirty rect can cover the whole window.
        context.cgContext.clip(to: bounds)
        ThemeUI.mapBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        drawTiles(in: context)
        drawDownloadedArea(in: context)
        drawVectorFeatures(in: context)
        drawDraft(in: context)
        drawBoxSelect(in: context)
        drawAttribution(in: context)
        context.restoreGraphicsState()
    }

    // MARK: Tile pipeline (staged, dual-buffer)

    private func drawTiles(in context: NSGraphicsContext) {
        guard let controller = controller, bounds.width > 0, bounds.height > 0 else { return }
        // Layer list order is top-to-bottom; draw bottom-to-top.
        let layers = Array(controller.visibleRasterLayers().reversed())
        let w = Double(bounds.width)
        let h = Double(bounds.height)
        let center = centerPixel(atZoom: zoom)
        let dpr = Double(window?.backingScaleFactor ?? 1)
        context.cgContext.interpolationQuality = .none

        for layer in layers where layer.isVisible && layer.opacity > 0 {
            guard let service = controller.tileService(for: layer), service.source.template != nil else { continue }
            let source = service.source
            let tileZoom = min(zoom, source.imageMaxZoom)
            guard tileZoom >= source.imageMinZoom, tileZoom >= 0 else { continue }
            let scaleT = pow(2.0, Double(zoom - tileZoom))
            let sourceCenterX = center.x / scaleT
            let sourceCenterY = center.y / scaleT
            let sourceWidth = w / scaleT
            let sourceHeight = h / scaleT
            let range = TileRenderLayout.getVisibleTileRange(centerPixelX: sourceCenterX, centerPixelY: sourceCenterY, viewportWidth: sourceWidth, viewportHeight: sourceHeight, zoom: tileZoom, tileBuffer: 0)

            let active = activeStates[layer.id]
            let activeMatches = active != nil && active!.zoom == tileZoom
                && abs(active!.centerPixelX - sourceCenterX) < 0.5 && abs(active!.centerPixelY - sourceCenterY) < 0.5
                && abs(active!.viewportWidth - w) < 1.0 && abs(active!.viewportHeight - h) < 1.0

            if !activeMatches {
                // Target viewport differs from the active layer set: stage a fresh set.
                var staging = stagingStates[layer.id]
                if staging == nil || staging!.zoom != tileZoom
                    || abs(staging!.centerPixelX - sourceCenterX) > 0.5 || abs(staging!.centerPixelY - sourceCenterY) > 0.5
                    || abs(staging!.viewportWidth - w) > 1.0 || abs(staging!.viewportHeight - h) > 1.0 {
                    staging = TileLayerState(zoom: tileZoom, centerPixelX: sourceCenterX, centerPixelY: sourceCenterY, viewportWidth: w, viewportHeight: h, range: range)
                    stagingStates[layer.id] = staging
                }
                if let staging = staging {
                    issueRequests(for: staging, layer: layer, service: service)
                    if isUsable(staging, w: w, h: h) {
                        // Promote: the staged set replaces the previous active layer.
                        activeStates[layer.id] = staging
                        stagingStates.removeValue(forKey: layer.id)
                        prefetchIfNeeded(after: staging, layer: layer, service: service)
                    }
                }
            }

            // Draw the active layer set (scaled live while a new zoom level loads). When there
            // is no active set yet (first load), the staging tiles draw progressively.
            if let state = activeStates[layer.id] ?? stagingStates[layer.id] {
                drawTileState(state, opacity: layer.opacity, currentCenter: center, dpr: dpr)
            }
        }
    }

    private func drawTileState(_ state: TileLayerState, opacity: Double, currentCenter: (x: Double, y: Double), dpr: Double) {
        guard !state.tiles.isEmpty else { return }
        let w = Double(bounds.width)
        let h = Double(bounds.height)
        for (key, image) in state.tiles {
            // Tiles from parent-tile fallback carry their own (smaller) zoom level.
            let tileScale = pow(2.0, Double(zoom - key.z))
            let tileSize = 256.0 * tileScale
            let rawLeft = Double(key.x) * tileSize - currentCenter.x + w / 2.0
            let rawTop = Double(key.y) * tileSize - currentCenter.y + h / 2.0
            if rawLeft + tileSize < -0.5 || rawLeft > w + 0.5 || rawTop + tileSize < -0.5 || rawTop > h + 0.5 { continue }
            let left = TileRenderLayout.snapToDevicePixel(rawLeft, dpiScale: dpr)
            let top = TileRenderLayout.snapToDevicePixel(rawTop, dpiScale: dpr)
            let right = TileRenderLayout.snapToDevicePixel(rawLeft + tileSize, dpiScale: dpr)
            let bottom = TileRenderLayout.snapToDevicePixel(rawTop + tileSize, dpiScale: dpr)
            let rect = NSRect(x: left, y: top, width: max(1, right - left + 0.5), height: max(1, bottom - top + 0.45))
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: CGFloat(opacity), respectFlipped: true, hints: [.interpolation: NSImageInterpolation.none.rawValue])
            tilesDrawnCount += 1
        }
    }

    private func isUsable(_ state: TileLayerState, w: Double, h: Double) -> Bool {
        if state.range.startX > state.range.endX || state.range.startY > state.range.endY { return true }
        if state.requested.isEmpty { return false }
        let finishedAll = state.finished.count >= state.requested.count
        let placements = state.tiles.keys.map { key -> TilePlacement in
            TileRenderLayout.getTilePlacement(tileX: key.x, tileY: key.y, tileZoom: key.z, renderZoom: state.zoom,
                                              centerPixelX: state.centerPixelX, centerPixelY: state.centerPixelY,
                                              viewportWidth: state.viewportWidth, viewportHeight: state.viewportHeight)
        }
        let coverage = TileRenderLayout.getViewportCoverage(placements, viewportWidth: state.viewportWidth, viewportHeight: state.viewportHeight)
        if coverage >= 0.98 { return true }
        // Whole world at this zoom fits into the viewport on either axis and every requested tile finished.
        let world = 256.0 * pow(2.0, Double(state.zoom))
        if (world <= w || world <= h) && finishedAll { return true }
        // All requests completed (some tiles may legitimately be missing, e.g. HTTP 4xx): promote
        // so the map never stays frozen on an older layer set.
        if finishedAll { return true }
        return false
    }

    private func issueRequests(for state: TileLayerState, layer: MapImageLayer, service: TileService) {
        guard let controller = controller else { return }
        let workers = controller.tileWorkerCount(for: layer)
        let layerOutstanding = outstandingPerLayer[layer.id] ?? 0
        var layerSlots = max(0, workers - layerOutstanding)
        if layerSlots <= 0 { return }
        let requests = TileRenderLayout.enumerateRequestsByDistance(state.range, centerPixelX: state.centerPixelX, centerPixelY: state.centerPixelY)
        for request in requests {
            if layerSlots <= 0 || globalOutstanding >= 8 { break }
            let key = TileKey(z: state.zoom, x: request.x, y: request.y)
            if state.requested.contains(key) { continue }
            state.requested.insert(key)
            layerSlots -= 1
            globalOutstanding += 1
            outstandingPerLayer[layer.id] = (outstandingPerLayer[layer.id] ?? 0) + 1
            let requestX = request.x
            let requestY = request.y
            service.loadImage(z: state.zoom, x: request.x, y: request.y) { [weak self, weak state] image, imageZoom in
                guard let self = self else { return }
                self.globalOutstanding = max(0, self.globalOutstanding - 1)
                self.outstandingPerLayer[layer.id] = max(0, (self.outstandingPerLayer[layer.id] ?? 1) - 1)
                guard let state = state else {
                    self.needsDisplay = true
                    return
                }
                state.finished.insert(key)
                if let image = image {
                    // Parent-tile fallback returns an image for an ancestor tile: store it under
                    // its own tile coordinates so it is drawn at the correct scaled placement.
                    let shift = max(0, state.zoom - imageZoom)
                    let actual = TileKey(z: imageZoom, x: requestX >> shift, y: requestY >> shift)
                    state.tiles[actual] = NSImage(cgImage: image, size: NSSize(width: 256, height: 256))
                }
                self.needsDisplay = true
            }
        }
    }

    private func prefetchIfNeeded(after state: TileLayerState, layer: MapImageLayer, service: TileService) {
        guard !state.didPrefetch, let controller = controller else { return }
        state.didPrefetch = true
        guard controller.tilePerformanceMode == .responsive, !service.source.containsOpenStreetMap else { return }
        let range = TileRenderLayout.getVisibleTileRange(
            centerPixelX: state.centerPixelX, centerPixelY: state.centerPixelY,
            viewportWidth: state.viewportWidth, viewportHeight: state.viewportHeight,
            zoom: state.zoom, tileBuffer: 1)
        let requests = TileRenderLayout.enumerateRequestsByDistance(range, centerPixelX: state.centerPixelX, centerPixelY: state.centerPixelY)
        var issued = 0
        for request in requests {
            if issued >= 24 { break }
            if TileRenderLayout.contains(state.range, tileX: request.x, tileY: request.y) { continue }
            let key = TileKey(z: state.zoom, x: request.x, y: request.y)
            if state.requested.contains(key) { continue }
            issued += 1
            // Warm the disk + memory cache only; no state bookkeeping.
            service.loadImage(z: state.zoom, x: request.x, y: request.y) { _, _ in }
        }
    }

    private func drawAttribution(in context: NSGraphicsContext) {
        guard let text = controller?.canvasAttributionText(), !text.isEmpty else { return }
        let font = NSFont.systemFont(ofSize: 12)
        let maxWidth = max(140, bounds.width - 40)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ThemeUI.text]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let bounding = attributed.boundingRect(with: NSSize(width: maxWidth - 10, height: 200), options: options)
        let width = ceil(min(maxWidth, bounding.width)) + 10
        let height = ceil(bounding.height) + 4
        let rect = NSRect(x: bounds.width - width - 6, y: bounds.height - height - 6, width: width, height: height)
        ThemeUI.surface.setFill()
        let card = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
        card.fill()
        ThemeUI.border.setStroke()
        card.lineWidth = 1
        card.stroke()
        attributed.draw(with: NSRect(x: rect.minX + 5, y: rect.minY + 2, width: rect.width - 10, height: rect.height - 4), options: options)
    }

    // MARK: Vector rendering

    private func visibleDrawFeatures() -> [MapFeature] {
        guard dataLayerVisible, dataLayerOpacity > 0 else { return [] }
        let viewport = visibleGeoBounds
        guard viewport.isValid else { return [] }
        var features: [MapFeature] = []
        for layer in session.document.dataLayers where layer.isVisible {
            for feature in layer.queryFeatures(viewport) where !feature.isHidden {
                features.append(feature)
            }
        }
        return features
    }

    // MARK: - Downloaded-area overlay

    /// Draws the orange hatch outside the active data layer's download bounds and a 2 px outline of the bounds
    /// (original `Theme.DownloadedAreaBrush` = #F08A24; hatch lines 1 px, spacing 14 px, +45°, 0.45 opacity;
    /// bounds polygon has 24 segments per edge: east along north, south along east, west along south, north along west).
    private func drawDownloadedArea(in context: NSGraphicsContext) {
        guard showDownloadedArea else { return }
        guard let downloadBounds = session.document.downloadBounds, downloadBounds.isValid else { return }
        let polygon = boundsPolygonPath(downloadBounds)
        guard !polygon.isEmpty else { return }

        let cg = context.cgContext
        let brush = VectorRenderPalette.downloadedAreaColor.nsColor(alpha: 1.0)
        let hatchColor = brush.withAlphaComponent(0.45)

        // Clip to (viewport rect) minus (downloaded bounds polygon) using the even-odd rule.
        cg.saveGState()
        let clipPath = CGMutablePath()
        clipPath.addRect(bounds)
        clipPath.addPath(polygon.cgPath)
        cg.addPath(clipPath)
        cg.clip(using: .evenOdd)

        // Diagonal hatch: lines x + y = 14k (top-right to bottom-left in y-down screen space, +45°).
        let spacing: CGFloat = 14.0
        let minSum = bounds.minX + bounds.minY
        let maxSum = bounds.maxX + bounds.maxY
        var k = floor(minSum / spacing)
        let hatch = NSBezierPath()
        while k * spacing <= maxSum + spacing {
            let c = k * spacing
            hatch.move(to: CGPoint(x: c - bounds.minY, y: bounds.minY))
            hatch.line(to: CGPoint(x: c - bounds.maxY, y: bounds.maxY))
            k += 1
        }
        hatchColor.setStroke()
        hatch.lineWidth = 1.0
        hatch.lineCapStyle = .butt
        hatch.stroke()
        cg.restoreGState()

        // Outline of the bounds polygon: 2 px, round joins.
        brush.setStroke()
        polygon.lineWidth = 2.0
        polygon.lineJoinStyle = .round
        polygon.lineCapStyle = .butt
        polygon.stroke()
    }

    private func boundsPolygonPath(_ bounds: GeoBounds) -> NSBezierPath {
        let edgeSegments = 24
        var points: [GeoPoint] = []
        points.reserveCapacity(edgeSegments * 4 + 1)
        for index in 0...edgeSegments {
            let fraction = Double(index) / Double(edgeSegments)
            points.append(GeoPoint(longitude: bounds.minLongitude + (bounds.maxLongitude - bounds.minLongitude) * fraction, latitude: bounds.maxLatitude))
        }
        for index in 1...edgeSegments {
            let fraction = Double(index) / Double(edgeSegments)
            points.append(GeoPoint(longitude: bounds.maxLongitude, latitude: bounds.maxLatitude - (bounds.maxLatitude - bounds.minLatitude) * fraction))
        }
        for index in 1...edgeSegments {
            let fraction = Double(index) / Double(edgeSegments)
            points.append(GeoPoint(longitude: bounds.maxLongitude - (bounds.maxLongitude - bounds.minLongitude) * fraction, latitude: bounds.minLatitude))
        }
        for index in 1..<edgeSegments {
            let fraction = Double(index) / Double(edgeSegments)
            points.append(GeoPoint(longitude: bounds.minLongitude, latitude: bounds.minLatitude + (bounds.maxLatitude - bounds.minLatitude) * fraction))
        }
        let path = NSBezierPath()
        guard let first = points.first else { return path }
        path.move(to: screenPoint(for: first))
        for point in points.dropFirst() { path.line(to: screenPoint(for: point)) }
        path.close()
        return path
    }

    // MARK: Vector rendering

    private struct StyledFeature {
        let feature: MapFeature
        let paint: VectorFeaturePaint
        let index: Int
    }

    private enum LineDepth {
        case tunnel
        case surface
        case bridge
    }


    private func lineDepth(_ modifiers: VectorFeatureModifier) -> LineDepth {
        if modifiers.contains(.bridge) { return .bridge }
        if modifiers.contains(.tunnel) { return .tunnel }
        return .surface
    }

    private func drawVectorFeatures(in context: NSGraphicsContext) {
        if !dataLayerVisible || dataLayerOpacity <= 0 { return }
        let features = visibleDrawFeatures()
        let opacity = CGFloat(dataLayerOpacity)
        var styled: [StyledFeature] = []
        styled.reserveCapacity(features.count)
        for (index, feature) in features.enumerated() {
            styled.append(StyledFeature(feature: feature, paint: VectorFeatureStyler.paint(for: feature, dark: darkAppearance), index: index))
        }
        // Stable sort by LayerOrder.
        styled.sort { left, right in
            if left.paint.layerOrder != right.paint.layerOrder { return left.paint.layerOrder < right.paint.layerOrder }
            return left.index < right.index
        }
        guard !styled.isEmpty || hoverFeature != nil else { return }
        vectorFeaturesDrawnCount += styled.count

        // 1. Areas (order 10..50).
        for entry in styled where entry.paint.renderMode == .area {
            drawArea(entry.feature, paint: entry.paint, opacity: opacity)
        }
        // 2. Line groups in depth order Tunnel → Surface → Bridge.
        for depth in [LineDepth.tunnel, .surface, .bridge] {
            let group = styled.filter { $0.paint.renderMode == .line && lineDepth($0.paint.modifiers) == depth }
            drawLineGroup(group, opacity: opacity)
        }
        // 3. Points with symbols (order 200..220).
        for entry in styled where entry.paint.renderMode == .point {
            drawPointFeature(entry.feature, paint: entry.paint, opacity: opacity)
        }
        // 4. Hovered feature.
        if let hovered = hoverFeature, !hovered.isHidden {
            drawHover(hovered, opacity: opacity)
        }
        // 5. Labels.
        drawLabels(styled, opacity: opacity)
        // 6. Selection overlay + 7. vertex handles.
        drawSelection(styled, opacity: opacity)
    }

    /// Builds a polyline for one part, dropping intermediate vertices within 0.8 px of the last emitted point
    /// (the final vertex is always kept).
    private func partPath(_ part: [GeoPoint], closed: Bool) -> NSBezierPath {
        let path = NSBezierPath()
        guard let first = part.first else { return path }
        var last = screenPoint(for: first)
        path.move(to: last)
        for (offset, point) in part.dropFirst().enumerated() {
            let p = screenPoint(for: point)
            let isLast = offset == part.count - 2
            if !isLast {
                let dx = p.x - last.x, dy = p.y - last.y
                if dx * dx + dy * dy < 0.64 { continue }
            }
            path.line(to: p)
            last = p
        }
        if closed { path.close() }
        return path
    }

    /// Strokes a path with the original pen defaults: flat caps, miter joins (limit 10), optional dash pattern.
    private func strokePath(_ path: NSBezierPath, color: NSColor, width: CGFloat, dash: [CGFloat]?, phase: CGFloat) {
        color.setStroke()
        path.lineWidth = width
        path.lineCapStyle = .butt
        path.lineJoinStyle = .miter
        path.miterLimit = 10
        if let dash = dash, !dash.isEmpty {
            path.setLineDash(dash, count: dash.count, phase: phase)
        } else {
            path.setLineDash(nil, count: 0, phase: 0)
        }
        path.stroke()
    }

    private func drawArea(_ feature: MapFeature, paint: VectorFeaturePaint, opacity: CGFloat) {
        for part in feature.parts where part.count >= 3 {
            let path = partPath(part, closed: true)
            path.windingRule = .evenOdd
            if let fill = paint.fill {
                fill.nsColor(alpha: paint.fillOpacity * Double(opacity)).setFill()
                path.fill()
            }
            if let stroke = paint.stroke, paint.strokeWidth > 0 {
                stroke.nsColor(alpha: 0.72 * Double(opacity)).setStroke()
                path.lineWidth = CGFloat(paint.strokeWidth)
                path.lineCapStyle = .butt
                path.lineJoinStyle = .miter
                path.miterLimit = 10
                path.setLineDash(nil, count: 0, phase: 0)
                path.stroke()
            }
        }
    }

    private func drawLineGroup(_ group: [StyledFeature], opacity: CGFloat) {
        guard !group.isEmpty else { return }

        // a. Structure underlay for bridges (accent @0.9, stroke + 4) and tunnels (building stroke @0.9, stroke + 5).
        for entry in group {
            let modifiers = entry.paint.modifiers
            let isBridge = modifiers.contains(.bridge)
            let isTunnel = modifiers.contains(.tunnel)
            guard isBridge || isTunnel else { continue }
            let color = isBridge
                ? ThemeUI.accent.withAlphaComponent(0.9 * opacity)
                : VectorRenderPalette.buildingStrokeColor(dark: darkAppearance).nsColor(alpha: 0.9 * Double(opacity))
            let width = CGFloat(entry.paint.strokeWidth + (isBridge ? 4.0 : 5.0))
            for part in entry.feature.parts where part.count >= 2 {
                strokePath(partPath(part, closed: false), color: color, width: width, dash: nil, phase: 0)
            }
        }

        // b. Casing pass (only when casing is wider than the stroke; never dashed).
        for entry in group {
            guard let casing = entry.paint.casing, entry.paint.casingWidth > entry.paint.strokeWidth else { continue }
            let color = casing.nsColor(alpha: 0.34 * Double(opacity))
            for part in entry.feature.parts where part.count >= 2 {
                strokePath(partPath(part, closed: false), color: color, width: CGFloat(entry.paint.casingWidth), dash: nil, phase: 0)
            }
        }

        // c. Stroke pass (dash values are multiples of the stroke thickness, like WPF DashStyle).
        for entry in group {
            guard let stroke = entry.paint.stroke, entry.paint.strokeWidth > 0 else { continue }
            let color = stroke.nsColor(alpha: 0.72 * Double(opacity))
            let dash = entry.paint.dash?.map { CGFloat($0 * entry.paint.strokeWidth) }
            for part in entry.feature.parts where part.count >= 2 {
                strokePath(partPath(part, closed: false), color: color, width: CGFloat(entry.paint.strokeWidth), dash: dash, phase: 0)
            }
        }

        // d. Ford overlay: waterway stroke @0.9, 2 px, dashes [9, 9] offset 9 in thickness units.
        for entry in group where entry.paint.modifiers.contains(.ford) {
            let color = VectorRenderPalette.waterwayStrokeColor(dark: darkAppearance).nsColor(alpha: 0.9 * Double(opacity))
            for part in entry.feature.parts where part.count >= 2 {
                strokePath(partPath(part, closed: false), color: color, width: 2.0, dash: [18, 18], phase: 18)
            }
        }

        // e. Terrain marks: perpendicular ticks for embankments (right side) and cuttings (left side).
        for entry in group {
            let modifiers = entry.paint.modifiers
            let embankment = modifiers.contains(.embankment)
            let cutting = modifiers.contains(.cutting)
            guard embankment || cutting else { continue }
            let casingThickness = entry.paint.casingWidth > entry.paint.strokeWidth ? entry.paint.casingWidth : 0
            let edgeOffset = CGFloat(max(entry.paint.strokeWidth, casingThickness)) / 2.0
            let color = ThemeUI.border.withAlphaComponent(0.85 * opacity)
            for part in entry.feature.parts where part.count >= 2 {
                if embankment {
                    strokePath(terrainMarkPath(part, edgeOffset: edgeOffset, side: 1), color: color, width: 1.0, dash: nil, phase: 0)
                }
                if cutting {
                    strokePath(terrainMarkPath(part, edgeOffset: edgeOffset, side: -1), color: color, width: 1.0, dash: nil, phase: 0)
                }
            }
        }
    }

    /// Perpendicular terrain ticks: length 4.5 px, spacing 12 px (first at 6 px, phase carried across segment joins),
    /// starting `edgeOffset` from the centreline on the requested side (`+1` right, `-1` left).
    private func terrainMarkPath(_ part: [GeoPoint], edgeOffset: CGFloat, side: CGFloat) -> NSBezierPath {
        let spacing: CGFloat = 12.0
        let markLength: CGFloat = 4.5
        let path = NSBezierPath()
        var distanceToNextMark = spacing / 2.0
        for i in 1..<part.count {
            let start = screenPoint(for: part[i - 1])
            let end = screenPoint(for: part[i])
            let dx = end.x - start.x, dy = end.y - start.y
            let segmentLength = sqrt(dx * dx + dy * dy)
            if segmentLength <= 0 { continue }
            let tx = dx / segmentLength, ty = dy / segmentLength
            let nx = -ty * side, ny = tx * side
            var distanceOnSegment = distanceToNextMark
            while distanceOnSegment <= segmentLength {
                let cx = start.x + tx * distanceOnSegment
                let cy = start.y + ty * distanceOnSegment
                path.move(to: CGPoint(x: cx + nx * edgeOffset, y: cy + ny * edgeOffset))
                path.line(to: CGPoint(x: cx + nx * (edgeOffset + markLength), y: cy + ny * (edgeOffset + markLength)))
                distanceOnSegment += spacing
            }
            distanceToNextMark = distanceOnSegment - segmentLength
        }
        return path
    }

    private func drawPointFeature(_ feature: MapFeature, paint: VectorFeaturePaint, opacity: CGFloat) {
        let symbol = PointSymbolRenderer.symbol(for: feature) ?? .circle
        for part in feature.parts {
            for point in part {
                drawPointSymbol(symbol, at: screenPoint(for: point), paint: paint, opacity: opacity)
            }
        }
    }

    private func drawPointSymbol(_ symbol: PointSymbolRenderer.Symbol, at center: CGPoint, paint: VectorFeaturePaint, opacity: CGFloat) {
        let radius = CGFloat(max(1.0, paint.radius))
        let circle = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        if let fill = paint.fill {
            fill.nsColor(alpha: Double(opacity)).setFill()
            circle.fill()
        }
        if let stroke = paint.stroke, paint.strokeWidth > 0 {
            stroke.nsColor(alpha: Double(opacity)).setStroke()
            circle.lineWidth = CGFloat(paint.strokeWidth)
            circle.stroke()
        }
        if symbol != .circle, let stroke = paint.stroke {
            let context = NSGraphicsContext.current?.cgContext
            context?.saveGState()
            PointSymbolRenderer.draw(symbol, at: center, radius: radius, color: stroke.nsColor(alpha: Double(opacity)).cgColor, context: context)
            context?.restoreGState()
        }
    }

    private func drawHover(_ feature: MapFeature, opacity: CGFloat) {
        let fill = ThemeUI.selection.withAlphaComponent(0.18 * opacity)
        let pen = ThemeUI.accent.withAlphaComponent(0.95 * opacity)
        let wide = ThemeUI.accent.withAlphaComponent(0.55 * opacity)
        switch feature.geometryType {
        case .point:
            for part in feature.parts {
                for point in part {
                    let c = screenPoint(for: point)
                    let r: CGFloat = 7.0
                    let circle = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                    fill.setFill()
                    circle.fill()
                    pen.setStroke()
                    circle.lineWidth = 2.0
                    circle.stroke()
                }
            }
        case .lineString:
            for part in feature.parts where part.count >= 2 {
                strokePath(partPath(part, closed: false), color: wide, width: 8.0, dash: nil, phase: 0)
            }
        case .polygon:
            for part in feature.parts where part.count >= 3 {
                let path = partPath(part, closed: true)
                path.windingRule = .evenOdd
                strokePath(path, color: wide, width: 8.0, dash: nil, phase: 0)
            }
        }
    }

    // MARK: - Labels (MapFeatureLabeler rules)

    private struct FeatureLabel {
        let text: String
        let isRef: Bool
    }

    /// At most two labels per feature in order: name (plain text), then road ref (shield).
    private func labels(for feature: MapFeature) -> [FeatureLabel] {
        let nameKeys = ["name", "name:zh", "name:zh-Hans", "name:en", "official_name", "short_name", "brand", "operator", "alt_name", "loc_name"]
        var name = firstAttributeValue(feature, keys: nameKeys)
        if name == nil {
            for (key, value) in feature.attributes where key.lowercased().hasPrefix("name:") {
                let suffix = key.dropFirst(5)
                if suffix.count >= 2 && suffix.count <= 12 && suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) {
                    if let value = trimmedLabel(value) { name = value; break }
                }
            }
        }
        var result: [FeatureLabel] = []
        if let name = name {
            result.append(FeatureLabel(text: normalizeLabel(name, isRef: false), isRef: false))
        }
        let isRoad = feature.attributes.keys.contains(where: { $0.caseInsensitiveCompare("highway") == .orderedSame })
        if isRoad {
            let refKeys = ["ref", "int_ref", "nat_ref", "national_ref", "reg_ref", "regional_ref", "prov_ref", "province_ref", "county_ref", "local_ref", "route_ref", "unsigned_ref", "destination:ref", "ref:CN:national", "ref:CN:provincial", "ref:CN:county", "ref:cn:national", "ref:cn:provincial", "ref:cn:county"]
            if let ref = firstAttributeValue(feature, keys: refKeys), ref.lowercased() != (name ?? "").lowercased() {
                result.append(FeatureLabel(text: normalizeLabel(ref, isRef: true), isRef: true))
            }
        }
        return result
    }

    private func firstAttributeValue(_ feature: MapFeature, keys: [String]) -> String? {
        for key in keys {
            if let value = trimmedLabel(feature.attributes[key]) { return value }
            for (candidate, raw) in feature.attributes where candidate.caseInsensitiveCompare(key) == .orderedSame {
                if let value = trimmedLabel(raw) { return value }
            }
        }
        return nil
    }

    private func trimmedLabel(_ value: String?) -> String? {
        guard let value = value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func normalizeLabel(_ text: String, isRef: Bool) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isRef {
            trimmed = trimmed.split(whereSeparator: { $0 == ";" || $0 == "," })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "/")
        }
        if trimmed.count > 48 {
            return String(trimmed.prefix(45)) + "..."
        }
        return trimmed
    }

    private func drawLabels(_ ordered: [StyledFeature], opacity: CGFloat) {
        let nameFont = NSFont.systemFont(ofSize: 12)
        let refFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let textColor = ThemeUI.text.withAlphaComponent(Double(opacity))
        for entry in ordered {
            let feature = entry.feature
            let labels = labels(for: feature)
            guard !labels.isEmpty else { continue }
            switch feature.geometryType {
            case .point: if zoom < 10 { continue }
            case .lineString: if zoom < 11 { continue }
            case .polygon: if zoom < 11 { continue }
            }
            let anchor: CGPoint
            switch feature.geometryType {
            case .point:
                guard let p = feature.points.first else { continue }
                anchor = screenPoint(for: p)
            case .polygon:
                let b = feature.bounds
                guard b.isValid else { continue }
                anchor = screenPoint(for: b.center)
            case .lineString:
                guard let p = screenPointLabelAnchor(feature) else { continue }
                anchor = p
            }
            if anchor.x < -100 || anchor.x > bounds.width + 100 || anchor.y < -60 || anchor.y > bounds.height + 60 { continue }
            if labels.count >= 2 {
                drawLabel(labels[0], anchor: anchor, offset: -12, nameFont: nameFont, refFont: refFont, color: textColor, extraPadding: 1, opacity: opacity)
                drawLabel(labels[1], anchor: anchor, offset: 12, nameFont: nameFont, refFont: refFont, color: textColor, extraPadding: 0, opacity: opacity)
            } else {
                let offset: CGFloat
                switch feature.geometryType {
                case .point: offset = -14
                case .lineString: offset = -10
                case .polygon: offset = -4
                }
                drawLabel(labels[0], anchor: anchor, offset: offset, nameFont: nameFont, refFont: refFont, color: textColor, extraPadding: 0, opacity: opacity)
            }
        }
    }

    private func drawLabel(_ label: FeatureLabel, anchor: CGPoint, offset: CGFloat, nameFont: NSFont, refFont: NSFont, color: NSColor, extraPadding: CGFloat, opacity: CGFloat) {
        guard !label.text.isEmpty else { return }
        if label.isRef {
            drawRefShield(label.text, anchor: anchor, offset: offset, font: refFont, color: color, extraPadding: extraPadding, opacity: opacity)
        } else {
            drawNameLabel(label.text, anchor: anchor, offset: offset, font: nameFont, color: color, extraPadding: extraPadding)
        }
    }

    private func screenPointLabelAnchor(_ feature: MapFeature) -> CGPoint? {
        var best: (length: Double, midpoint: CGPoint)?
        for part in feature.parts where part.count >= 2 {
            let points = part.map { screenPoint(for: $0) }
            guard points.count >= 2 else { continue }
            var total = 0.0
            for i in 1..<points.count {
                let dx = Double(points[i].x - points[i - 1].x), dy = Double(points[i].y - points[i - 1].y)
                total += sqrt(dx * dx + dy * dy)
            }
            if best == nil || total > best!.length {
                var remaining = total / 2
                var midpoint = points[0]
                for i in 1..<points.count {
                    let dx = Double(points[i].x - points[i - 1].x), dy = Double(points[i].y - points[i - 1].y)
                    let seg = sqrt(dx * dx + dy * dy)
                    if seg >= remaining && seg > 0 {
                        let t = remaining / seg
                        midpoint = CGPoint(x: points[i - 1].x + CGFloat(dx) * CGFloat(t), y: points[i - 1].y + CGFloat(dy) * CGFloat(t))
                        break
                    }
                    remaining -= seg
                }
                best = (total, midpoint)
            }
        }
        return best?.midpoint
    }

    private func drawNameLabel(_ text: String, anchor: CGPoint, offset: CGFloat, font: NSFont, color: NSColor, extraPadding: CGFloat) {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let size = string.size()
        let width = ceil(size.width)
        let height = ceil(size.height)
        let rect = NSRect(x: anchor.x - width / 2, y: anchor.y - height / 2 + offset, width: width + extraPadding, height: height)
        string.draw(in: rect)
    }

    private func drawRefShield(_ text: String, anchor: CGPoint, offset: CGFloat, font: NSFont, color: NSColor, extraPadding: CGFloat, opacity: CGFloat) {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let size = string.size()
        let paddingX: CGFloat = 6 + extraPadding
        let paddingY: CGFloat = 2
        let width = ceil(size.width) + paddingX * 2
        let height = ceil(size.height) + paddingY * 2
        let rect = NSRect(x: anchor.x - width / 2, y: anchor.y - height / 2 + offset, width: width, height: height)
        ThemeUI.surface.withAlphaComponent(0.92 * opacity).setFill()
        let shield = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        shield.fill()
        ThemeUI.border.withAlphaComponent(opacity).setStroke()
        shield.lineWidth = 1
        shield.stroke()
        string.draw(at: NSPoint(x: rect.minX + paddingX, y: rect.minY + paddingY))
    }

    // MARK: - Selection / hover handles

    private func drawSelection(_ styled: [StyledFeature], opacity: CGFloat) {
        let selectionFill = ThemeUI.selection.withAlphaComponent(0.35 * opacity)
        let accent = ThemeUI.accent.withAlphaComponent(opacity)
        let hoverFill = ThemeUI.selection.withAlphaComponent(0.18 * opacity)
        let hoverPen = ThemeUI.accent.withAlphaComponent(0.95 * opacity)
        // Selection overlay for selected features in the current plan.
        for entry in styled where entry.feature.isSelected {
            let feature = entry.feature
            switch entry.paint.renderMode {
            case .area:
                for part in feature.parts where part.count >= 3 {
                    let path = partPath(part, closed: true)
                    path.windingRule = .evenOdd
                    selectionFill.setFill()
                    path.fill()
                    accent.setStroke()
                    path.lineWidth = 2.0
                    path.lineCapStyle = .butt
                    path.lineJoinStyle = .miter
                    path.miterLimit = 10
                    path.setLineDash(nil, count: 0, phase: 0)
                    path.stroke()
                }
            case .line:
                let width = CGFloat(max(entry.paint.strokeWidth + 3.0, 4.0))
                for part in feature.parts where part.count >= 2 {
                    strokePath(partPath(part, closed: false), color: accent, width: width, dash: nil, phase: 0)
                }
            case .point:
                for part in feature.parts {
                    for point in part {
                        let c = screenPoint(for: point)
                        let r: CGFloat = 6.0
                        let circle = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                        selectionFill.setFill()
                        circle.fill()
                        accent.setStroke()
                        circle.lineWidth = 2.0
                        circle.stroke()
                    }
                }
            }
        }
        // Vertex handles for selected non-point features only.
        for entry in styled where entry.feature.isSelected && entry.paint.renderMode != .point {
            let feature = entry.feature
            for (partIndex, part) in feature.parts.enumerated() where !part.isEmpty {
                let count = (part.count > 2 && part.first == part.last) ? part.count - 1 : part.count
                for index in 0..<count {
                    let p = screenPoint(for: part[index])
                    if !bounds.insetBy(dx: -10, dy: -10).contains(p) { continue }
                    let isHovered = hoverVertex?.feature === feature && hoverVertex?.part == partIndex && hoverVertex?.index == index
                    let radius: CGFloat = isHovered ? 6.5 : 4.5
                    let circle = NSBezierPath(ovalIn: NSRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
                    if isHovered {
                        hoverFill.setFill()
                        circle.fill()
                        hoverPen.setStroke()
                        circle.lineWidth = 2.0
                    } else {
                        selectionFill.setFill()
                        circle.fill()
                        accent.setStroke()
                        circle.lineWidth = 1.6
                    }
                    circle.stroke()
                }
            }
        }
    }

    private func drawDraft(in context: NSGraphicsContext) {
        guard session.isDrafting else { return }
        let points = session.draftPoints
        let area = mode == .drawArea
        let first = screenPoint(for: points[0])
        // Committed polyline: accent solid 2.0.
        let committed = NSBezierPath()
        committed.move(to: first)
        for p in points.dropFirst() { committed.line(to: screenPoint(for: p)) }
        ThemeUI.accent.setStroke()
        committed.lineWidth = 2.0
        committed.lineJoinStyle = .round
        committed.stroke()
        // Pending segment to the pointer: dashed accent@0.9 1.5 [5,3].
        if let mouse = currentMouse {
            let target = snapPointForScreen(mouse)
            let pending = NSBezierPath()
            let start = points.last.map { screenPoint(for: $0) } ?? first
            pending.move(to: start)
            pending.line(to: target)
            if area && points.count >= 2 { pending.line(to: first) }
            ThemeUI.accent.withAlphaComponent(0.9).setStroke()
            pending.lineWidth = 1.5
            pending.setLineDash([5, 3], count: 2, phase: 0)
            pending.stroke()
            if draftSnapKind == .vertex {
                let r: CGFloat = 8.0
                let ring = NSBezierPath(ovalIn: NSRect(x: target.x - r, y: target.y - r, width: r * 2, height: r * 2))
                ring.lineWidth = 2.0
                ThemeUI.accent.setStroke()
                ring.stroke()
            } else if draftSnapKind == .segment {
                let r: CGFloat = 5.0
                let dot = NSBezierPath(ovalIn: NSRect(x: target.x - r, y: target.y - r, width: r * 2, height: r * 2))
                ThemeUI.accent.withAlphaComponent(0.25).setFill()
                dot.fill()
                ThemeUI.accent.setStroke()
                dot.lineWidth = 2.0
                dot.stroke()
            }
            // Closing anchor hint: hovering the first vertex closes an area.
            if points.count >= 3, let firstGeo = points.first, snappedVertexPoint(mouse) == firstGeo {
                let ring = NSBezierPath(ovalIn: NSRect(x: first.x - 8, y: first.y - 8, width: 16, height: 16))
                ring.lineWidth = 2.0
                ThemeUI.accent.setStroke()
                ring.stroke()
            }
        }
    }

    private func drawBoxSelect(in context: NSGraphicsContext) {
        guard let rect = boxSelectRect else { return }
        ThemeUI.selection.withAlphaComponent(0.25).setFill()
        rect.fill()
        ThemeUI.accent.setStroke()
        let path = NSBezierPath(rect: rect)
        path.lineWidth = 1
        path.stroke()
    }

    // MARK: - Hit testing

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return sqrt(dx * dx + dy * dy)
    }

    private func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        if lengthSquared < 1e-9 { return distance(p, a) }
        var t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared
        t = min(max(t, 0), 1)
        return distance(p, CGPoint(x: a.x + dx * t, y: a.y + dy * t))
    }

    private func nearestSegmentHit(at p: CGPoint, in features: [MapFeature], tolerance: CGFloat) -> (feature: MapFeature, part: Int, segment: Int, t: CGFloat, screenPoint: CGPoint, distance: CGFloat)? {
        var best: (feature: MapFeature, part: Int, segment: Int, t: CGFloat, screenPoint: CGPoint, distance: CGFloat)?
        for feature in features where feature.geometryType != .point {
            for (partIndex, part) in feature.parts.enumerated() where part.count >= 2 {
                for seg in 0..<(part.count - 1) {
                    let a = screenPoint(for: part[seg])
                    let b = screenPoint(for: part[seg + 1])
                    let d = distanceToSegment(p, a, b)
                    // Ties favor later items (<=), like the original.
                    if d <= tolerance, best == nil || d <= best!.distance {
                        let dx = b.x - a.x
                        let dy = b.y - a.y
                        let lengthSquared = dx * dx + dy * dy
                        var t: CGFloat = lengthSquared < 1e-9 ? 0 : ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared
                        t = min(max(t, 0), 1)
                        best = (feature, partIndex, seg, t, CGPoint(x: a.x + dx * t, y: a.y + dy * t), d)
                    }
                }
            }
        }
        return best
    }

    private func pointInPolygon(_ p: CGPoint, feature: MapFeature) -> Bool {
        guard let ring = feature.parts.first else { return false }
        let points = ring.map { screenPoint(for: $0) }
        guard points.count >= 3 else { return false }
        var inside = false
        var j = points.count - 1
        for i in 0..<points.count {
            let a = points[i]
            let b = points[j]
            if ((a.y > p.y) != (b.y > p.y)) && (p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y + 1e-12) + a.x) {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    private func nearestVertex(at p: CGPoint, in features: [MapFeature], tolerance: CGFloat, excluding: (MapFeature, Int, Int)? = nil) -> (feature: MapFeature, part: Int, index: Int, distance: CGFloat)? {
        var best: (feature: MapFeature, part: Int, index: Int, distance: CGFloat)?
        for feature in features {
            for (partIndex, part) in feature.parts.enumerated() {
                for (index, point) in part.enumerated() {
                    if let ex = excluding, ex.0 === feature, ex.1 == partIndex, ex.2 == index { continue }
                    let d = distance(p, screenPoint(for: point))
                    if d <= tolerance, best == nil || d <= best!.distance {
                        best = (feature, partIndex, index, d)
                    }
                }
            }
        }
        return best
    }

    /// Full feature hit test (points, polygon interiors, line proximity). Top-most features win.
    private func hitTestFeature(at p: CGPoint) -> MapFeature? {
        let features = visibleDrawFeatures()
        for feature in session.selectedFeatures.reversed() {
            if nearestVertex(at: p, in: [feature], tolerance: 8) != nil {
                return feature
            }
        }
        for feature in features.reversed() where feature.geometryType == .point {
            guard let point = feature.points.first else { continue }
            if distance(p, screenPoint(for: point)) <= 9 { return feature }
        }
        for feature in features.reversed() where feature.geometryType == .polygon {
            if pointInPolygon(p, feature: feature) { return feature }
        }
        if let seg = nearestSegmentHit(at: p, in: features, tolerance: 10) { return seg.feature }
        return nil
    }

    private func snappedVertexPoint(_ p: CGPoint) -> GeoPoint? {
        let features = visibleDrawFeatures()
        if let v = nearestVertex(at: p, in: features, tolerance: 10), let point = v.feature.parts[safe: v.part]?[safe: v.index] {
            return point
        }
        return nil
    }

    private func snapPointForScreen(_ p: CGPoint) -> CGPoint {
        let features = visibleDrawFeatures()
        if let v = nearestVertex(at: p, in: features, tolerance: 10), let point = v.feature.parts[safe: v.part]?[safe: v.index] {
            return screenPoint(for: point)
        }
        if let seg = nearestSegmentHit(at: p, in: features, tolerance: 8) {
            return seg.screenPoint
        }
        return p
    }

    private func snappedGeoPoint(forScreen p: CGPoint) -> GeoPoint {
        let features = visibleDrawFeatures()
        if let v = nearestVertex(at: p, in: features, tolerance: 10), let point = v.feature.parts[safe: v.part]?[safe: v.index] {
            draftSnapKind = .vertex
            return point
        }
        if let seg = nearestSegmentHit(at: p, in: features, tolerance: 8),
           let a = seg.feature.parts[safe: seg.part]?[safe: seg.segment],
           let b = seg.feature.parts[safe: seg.part]?[safe: seg.segment + 1] {
            draftSnapKind = .segment
            return GeoPoint(longitude: a.longitude + (b.longitude - a.longitude) * Double(seg.t), latitude: a.latitude + (b.latitude - a.latitude) * Double(seg.t))
        }
        draftSnapKind = .none
        return geoPoint(forScreen: p)
    }

    // MARK: - Mouse events

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        currentMouse = p
        if mode == .pan {
            dragState = .pan(lastPoint: p)
            NSCursor.closedHand.set()
            return
        }
        if event.clickCount >= 2 {
            handleDoubleClick(at: p)
            return
        }
        switch mode {
        case .pan:
            break
        case .select, .boxSelect:
            if mode == .boxSelect {
                dragState = .boxSelect(start: p, additive: event.modifierFlags.contains(.shift))
                boxSelectRect = NSRect(origin: p, size: .zero)
                return
            }
            let selected = session.selectedFeatures
            if let v = nearestVertex(at: p, in: selected, tolerance: 8), let point = v.feature.parts[safe: v.part]?[safe: v.index] {
                dragState = .vertex(feature: v.feature, part: v.part, index: v.index, originalPoint: point, baseline: snapshotGeometry(), lastPlan: [])
                return
            }
            if let feature = hitTestFeature(at: p) {
                let additive = event.modifierFlags.contains(.shift)
                if additive {
                    session.select(feature, additive: true)
                } else if !feature.isSelected {
                    session.select(feature, additive: false)
                }
                if feature.isSelected {
                    dragState = .move(startGeo: geoPoint(forScreen: p), baseline: snapshotGeometry(), lastPlan: [])
                }
                return
            }
            if !event.modifierFlags.contains(.shift) { session.clearSelection() }
            dragState = .boxSelect(start: p, additive: event.modifierFlags.contains(.shift))
            boxSelectRect = NSRect(origin: p, size: .zero)
        case .drawLine, .drawArea:
            let point = snappedGeoPoint(forScreen: p)
            if !session.isDrafting {
                session.startDraft(at: point)
            } else if let first = session.draftPoints.first, first == point, session.draftPoints.count >= 3 {
                // Clicking the first vertex closes the draft into an area (DrawLine mode).
                session.finishDraft(area: true)
                controller?.canvasGeometryDidChange()
            } else {
                session.appendDraftPoint(point)
            }
            needsDisplay = true
        case .addPoint:
            let point = snappedGeoPoint(forScreen: p)
            session.addPointFeature(at: point)
        case .move:
            if let feature = hitTestFeature(at: p) {
                if !feature.isSelected { session.select(feature, additive: false) }
                dragState = .move(startGeo: geoPoint(forScreen: p), baseline: snapshotGeometry(), lastPlan: [])
            } else {
                session.clearSelection()
            }
        case .rotate:
            let features = session.selectedFeatures
            if features.isEmpty, let feature = hitTestFeature(at: p) { session.select(feature, additive: false) }
            guard !session.selectedFeatures.isEmpty else { return }
            let center = screenPoint(for: GeoBounds.from(points: session.selectedFeatures.flatMap { $0.points }).center)
            let angle = atan2(p.y - center.y, p.x - center.x)
            dragState = .rotate(centerScreen: center, startAngle: angle, baseline: snapshotGeometry(), lastPlan: [])
        }
    }

    private func handleDoubleClick(at p: CGPoint) {
        switch mode {
        case .drawLine:
            session.finishDraft(area: false)
            controller?.canvasGeometryDidChange()
        case .drawArea:
            session.finishDraft(area: true)
            controller?.canvasGeometryDidChange()
        case .select, .boxSelect:
            let features = visibleDrawFeatures()
            if let seg = nearestSegmentHit(at: p, in: features, tolerance: 10),
               let a = seg.feature.parts[safe: seg.part]?[safe: seg.segment],
               let b = seg.feature.parts[safe: seg.part]?[safe: seg.segment + 1] {
                let point = GeoPoint(longitude: a.longitude + (b.longitude - a.longitude) * Double(seg.t), latitude: a.latitude + (b.latitude - a.latitude) * Double(seg.t))
                session.insertVertex(feature: seg.feature, part: seg.part, segment: seg.segment, at: point)
                session.select(seg.feature, additive: false)
            }
        default:
            break
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        currentMouse = p
        switch dragState {
        case .none:
            handleHover(at: p)
        case .pan(let last):
            pan(to: p, from: last)
        case .boxSelect(let start, _):
            boxSelectRect = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            needsDisplay = true
        case .vertex(let feature, let part, let index, let originalPoint, let baseline, _):
            let newPoint = geoPoint(forScreen: p)
            guard newPoint.isValid else { return }
            var plan: [FeaturePartsChange] = []
            for layer in session.document.dataLayers {
                for candidate in layer.features {
                    guard let before = baseline[ObjectIdentifier(candidate)] else { continue }
                    var changed = false
                    let after = before.map { partPoints in
                        partPoints.map { point -> GeoPoint in
                            if point == originalPoint { changed = true; return newPoint }
                            return point
                        }
                    }
                    if changed { plan.append(FeaturePartsChange(feature: candidate, before: before, after: after)) }
                }
            }
            if !plan.isEmpty {
                session.previewPlan(plan)
                dragState = .vertex(feature: feature, part: part, index: index, originalPoint: originalPoint, baseline: baseline, lastPlan: plan)
            }
            controller?.canvasGeometryDidChange()
            needsDisplay = true
        case .move(let startGeo, let baseline, _):
            restoreBaseline(baseline)
            let current = geoPoint(forScreen: p)
            let plan = session.translationPlan(dLon: current.longitude - startGeo.longitude, dLat: current.latitude - startGeo.latitude)
            session.previewPlan(plan)
            dragState = .move(startGeo: startGeo, baseline: baseline, lastPlan: plan)
            controller?.canvasGeometryDidChange()
            needsDisplay = true
        case .rotate(let centerScreen, let startAngle, let baseline, _):
            restoreBaseline(baseline)
            let angle = atan2(p.y - centerScreen.y, p.x - centerScreen.x)
            let degrees = -Double(angle - startAngle) * 180.0 / Double.pi
            let plan = session.rotationPlan(degrees: degrees)
            session.previewPlan(plan)
            dragState = .rotate(centerScreen: centerScreen, startAngle: startAngle, baseline: baseline, lastPlan: plan)
            controller?.canvasGeometryDidChange()
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        currentMouse = p
        switch dragState {
        case .pan:
            window?.invalidateCursorRects(for: self)
        case .boxSelect(let start, let additive):
            let rect = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            boxSelectRect = nil
            if rect.width > 3 || rect.height > 3 {
                selectFeatures(inScreenRect: rect, additive: additive)
            }
        case .vertex(_, _, _, _, let baseline, let plan):
            if !plan.isEmpty, plan.contains(where: { $0.before != $0.after }) {
                session.applyPlan(plan, title: "Move vertex")
            } else {
                restoreBaseline(baseline)
            }
            controller?.canvasGeometryDidChange()
        case .move(_, let baseline, let plan):
            if !plan.isEmpty, plan.contains(where: { $0.before != $0.after }) {
                session.applyPlan(plan, title: "Move")
            } else {
                restoreBaseline(baseline)
            }
            controller?.canvasGeometryDidChange()
        case .rotate(_, _, let baseline, let plan):
            if !plan.isEmpty, plan.contains(where: { $0.before != $0.after }) {
                session.applyPlan(plan, title: "Rotate")
            } else {
                restoreBaseline(baseline)
            }
            controller?.canvasGeometryDidChange()
        default:
            break
        }
        dragState = .none
        needsDisplay = true
    }

    /// Pan by the pointer delta so the geographic content follows the drag.
    func pan(to p: CGPoint, from last: CGPoint) {
        let dx = Double(p.x - last.x)
        let dy = Double(p.y - last.y)
        let center = centerPixel(atZoom: zoom)
        let display = GeoConverter.pixelXYToLatLon(pixelX: center.x - dx, pixelY: center.y - dy, zoom: zoom)
        let doc = displayTransform.displayToDocument(GeoPoint(longitude: display.longitude, latitude: display.latitude))
        if doc.latitude.isFinite && doc.longitude.isFinite {
            centerLat = GeoConverter.clampLatitude(doc.latitude)
            centerLon = doc.longitude
        }
        dragState = .pan(lastPoint: p)
        needsDisplay = true
        controller?.canvasViewportDidChange()
    }

    private func selectFeatures(inScreenRect rect: NSRect, additive: Bool) {
        let features = visibleDrawFeatures()
        if !additive { session.clearSelectionQuietlyPublic() }
        var hits: [MapFeature] = []
        for feature in features {
            let b = feature.bounds
            guard b.isValid else { continue }
            let p1 = screenPoint(for: GeoPoint(longitude: b.minLongitude, latitude: b.maxLatitude))
            let p2 = screenPoint(for: GeoPoint(longitude: b.maxLongitude, latitude: b.minLatitude))
            let featureRect = NSRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
            if featureRect.intersects(rect) || rect.contains(screenPoint(for: b.center)) {
                hits.append(feature)
            }
        }
        if additive {
            for feature in hits { feature.isSelected = true }
            session.notifySelectionChangedPublic()
        } else {
            session.selectOnly(hits)
        }
        controller?.selectionDidChangeExternally()
    }

    // MARK: - Pan (right / middle mouse)

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragState = .pan(lastPoint: convert(event.locationInWindow, from: nil))
    }

    override func rightMouseDragged(with event: NSEvent) {
        if case .pan(let last) = dragState { pan(to: convert(event.locationInWindow, from: nil), from: last) }
    }

    override func rightMouseUp(with event: NSEvent) {
        dragState = .none
    }

    override func otherMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragState = .pan(lastPoint: convert(event.locationInWindow, from: nil))
    }

    override func otherMouseDragged(with event: NSEvent) {
        if case .pan(let last) = dragState { pan(to: convert(event.locationInWindow, from: nil), from: last) }
    }

    override func otherMouseUp(with event: NSEvent) {
        dragState = .none
    }

    // MARK: - Zoom (scroll wheel)

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let dy = event.scrollingDeltaY
        if dy == 0 { return }
        if event.hasPreciseScrollingDeltas {
            scrollAccumulator += dy
            let threshold: CGFloat = 22
            while scrollAccumulator >= threshold {
                scrollAccumulator -= threshold
                setZoom(zoom + 1, anchor: p)
            }
            while scrollAccumulator <= -threshold {
                scrollAccumulator += threshold
                setZoom(zoom - 1, anchor: p)
            }
        } else {
            setZoom(zoom + (dy > 0 ? 1 : -1), anchor: p)
        }
    }

    // MARK: - Hover / cursor coordinates

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        currentMouse = p
        handleHover(at: p)
        if session.isDrafting {
            _ = snappedGeoPoint(forScreen: p)
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        currentMouse = nil
        hoverFeature = nil
        hoverVertex = nil
        onCursorGeo?(nil)
        needsDisplay = true
    }

    private func handleHover(at p: CGPoint) {
        let vertex = nearestVertex(at: p, in: session.selectedFeatures, tolerance: 8)
        hoverVertex = vertex.map { ($0.feature, $0.part, $0.index) }
        if vertex != nil {
            if hoverFeature !== vertex?.feature { hoverFeature = vertex?.feature; needsDisplay = true }
        } else if let feature = hitTestFeature(at: p) {
            if hoverFeature !== feature { hoverFeature = feature; needsDisplay = true }
        } else if hoverFeature != nil {
            hoverFeature = nil
            needsDisplay = true
        }
        let geo = geoPoint(forScreen: p)
        onCursorGeo?(geo.isValid ? geo : nil)
    }

    // MARK: - Keyboard (plain keys; ⌘ shortcuts are menu key equivalents)

    override func keyDown(with event: NSEvent) {
        if controller?.handleCanvasKey(event, canvas: self) == true { return }
        super.keyDown(with: event)
    }

    /// Deletes the vertex currently under the pointer (if any) and returns true when handled.
    func deleteHoveredVertex() -> Bool {
        guard mode == .select || mode == .boxSelect, let hovered = hoverVertex else { return false }
        session.deleteVertex(feature: hovered.feature, part: hovered.part, index: hovered.index)
        hoverVertex = nil
        needsDisplay = true
        return true
    }

    // MARK: - Snapshots

    private func snapshotGeometry() -> [ObjectIdentifier: [[GeoPoint]]] {
        var snapshot: [ObjectIdentifier: [[GeoPoint]]] = [:]
        for layer in session.document.dataLayers {
            for feature in layer.features {
                snapshot[ObjectIdentifier(feature)] = feature.parts
            }
        }
        return snapshot
    }

    private func restoreBaseline(_ baseline: [ObjectIdentifier: [[GeoPoint]]]) {
        for layer in session.document.dataLayers {
            for feature in layer.features {
                if let parts = baseline[ObjectIdentifier(feature)] {
                    feature.parts = parts
                    feature.invalidateGeometry()
                }
            }
        }
        session.invalidateIndexesPublic()
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

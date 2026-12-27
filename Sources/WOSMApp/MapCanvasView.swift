import AppKit
import CoreGraphics
import WOSMCore

enum EditorMode {
    case select
    case boxSelect
    case drawLine
    case drawArea
    case addPoint
    case move
    case rotate
}

/// The map viewport: raster tiles, vector rendering, selection handles, draw previews and
/// all pointer interactions (pan, zoom, select, box select, draw, move, rotate, vertex drag).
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

    var mode: EditorMode = .select {
        didSet {
            if mode != .drawLine && mode != .drawArea && mode != .addPoint {
                // Leaving a draw tool keeps no half-finished draft.
                if session.isDrafting { session.cancelDraft() }
            }
            needsDisplay = true
        }
    }

    var onCursorGeo: ((GeoPoint?) -> Void)?
    /// Diagnostics counters (draw calls and tiles actually composited).
    private(set) var drawCallCount = 0
    private(set) var tilesDrawnCount = 0
    private(set) var vectorFeaturesDrawnCount = 0

    // Tile caches (decoded images keyed by layer + z/x/y).
    private var tileImages: [String: NSImage] = [:]
    private var pendingTiles: Set<String> = []
    private var failedTiles: [String: Date] = [:]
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
    private var scrollAccumulator: CGFloat = 0
    private var trackingArea: NSTrackingArea?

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

    override func layout() {
        super.layout()
        needsDisplay = true
    }

    // MARK: - Public viewport API

    func setTileService(_ service: TileService?, forLayerId id: String, signature: String) {
        let key = id + "|" + signature
        if tileServices[key] !== service {
            tileServices[key] = service
            // Drop cached images for that layer when the source changed.
            for cacheKey in tileImages.keys where cacheKey.hasPrefix(id + "|") { tileImages.removeValue(forKey: cacheKey) }
            needsDisplay = true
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
        // Convert to display coordinates.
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

    /// Forces a redraw and drops cached tiles when the tile layer stack changes.
    func invalidateTiles() {
        pendingTiles.removeAll()
        failedTiles.removeAll()
        needsDisplay = true
    }

    func clearTileCaches() {
        tileImages.removeAll()
        pendingTiles.removeAll()
        failedTiles.removeAll()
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
        drawVectorFeatures(in: context)
        drawDraft(in: context)
        drawBoxSelect(in: context)
        context.restoreGraphicsState()
    }

    private func drawTiles(in context: NSGraphicsContext) {
        guard let layers = controller?.visibleRasterLayers(), !layers.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
        let w = Double(bounds.width)
        let h = Double(bounds.height)
        let center = centerPixel(atZoom: zoom)
        let now = Date()
        for layer in layers where layer.isVisible && layer.opacity > 0 {
            guard let service = controller?.tileService(for: layer), service.source.template != nil else { continue }
            let tileZoom = min(zoom, service.source.imageMaxZoom)
            guard tileZoom >= service.source.imageMinZoom, tileZoom >= 0 else { continue }
            let scale = pow(2.0, Double(zoom - tileZoom))
            let range = TileRenderLayout.getVisibleTileRange(
                centerPixelX: center.x / scale, centerPixelY: center.y / scale,
                viewportWidth: w / scale, viewportHeight: h / scale,
                zoom: tileZoom, tileBuffer: 0)
            if range.startX > range.endX || range.startY > range.endY { continue }
            let requests = TileRenderLayout.enumerateRequestsByDistance(range, centerPixelX: center.x / scale, centerPixelY: center.y / scale)
            var started = 0
            for request in requests {
                let cacheKey = "\(layer.id)|\(tileZoom)/\(request.x)/\(request.y)"
                if let image = tileImages[cacheKey] {
                    let placement = TileRenderLayout.getTilePlacement(
                        tileX: request.x, tileY: request.y, tileZoom: tileZoom, renderZoom: zoom,
                        centerPixelX: center.x, centerPixelY: center.y, viewportWidth: w, viewportHeight: h)
                    let rect = NSRect(x: placement.left, y: placement.top, width: placement.width, height: placement.height)
                    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: CGFloat(layer.opacity), respectFlipped: true, hints: [.interpolation: NSImageInterpolation.low.rawValue])
                    tilesDrawnCount += 1
                    continue
                }
                if pendingTiles.contains(cacheKey) { continue }
                if let failedAt = failedTiles[cacheKey], now.timeIntervalSince(failedAt) < 10 { continue }
                // Limit simultaneous requests per layer per draw pass.
                if started >= 12 { continue }
                started += 1
                pendingTiles.insert(cacheKey)
                service.loadImage(z: tileZoom, x: request.x, y: request.y) { [weak self] image, _ in
                    guard let self = self else { return }
                    self.pendingTiles.remove(cacheKey)
                    if let image = image {
                        self.tileImages[cacheKey] = NSImage(cgImage: image, size: NSSize(width: 256, height: 256))
                        self.failedTiles.removeValue(forKey: cacheKey)
                        self.evictTileImagesIfNeeded()
                    } else {
                        self.failedTiles[cacheKey] = Date()
                    }
                    self.needsDisplay = true
                }
            }
        }
    }

    private func evictTileImagesIfNeeded() {
        if tileImages.count > 900 {
            // Keep the most recent layer's tiles; simplest bounded reset.
            tileImages.removeAll(keepingCapacity: true)
        }
    }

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

    private func drawVectorFeatures(in context: NSGraphicsContext) {
        if !dataLayerVisible || dataLayerOpacity <= 0 { return }
        let features = visibleDrawFeatures()
        guard !features.isEmpty else {
            drawSelectionHandles(in: context)
            return
        }
        var ordered: [(feature: MapFeature, paint: VectorFeaturePaint)] = []
        ordered.reserveCapacity(features.count)
        for feature in features {
            ordered.append((feature, VectorFeatureStyler.paint(for: feature, dark: darkAppearance)))
        }
        ordered.sort { $0.paint.layerOrder < $1.paint.layerOrder }
        let opacity = CGFloat(dataLayerOpacity)

        vectorFeaturesDrawnCount += ordered.count
        // Areas and lines first (already ordered), then points.
        for entry in ordered {
            drawFeature(entry.feature, paint: entry.paint, opacity: opacity)
        }
        // Labels on top of geometry.
        if ordered.count <= 600 {
            drawLabels(ordered, opacity: opacity)
        }
        // Hover highlight.
        if let hovered = hoverFeature, !hovered.isHidden {
            let paint = VectorFeatureStyler.paint(for: hovered, dark: darkAppearance)
            drawHighlight(feature: hovered, paint: paint, color: ThemeUI.accent.withAlphaComponent(0.55), width: 8.0)
            drawHighlight(feature: hovered, paint: paint, color: ThemeUI.accent.withAlphaComponent(0.95), width: 2.0)
        }
        drawSelectionHandles(in: context)
    }

    private func featurePath(_ feature: MapFeature, closed: Bool) -> NSBezierPath {
        let path = NSBezierPath()
        for part in feature.parts {
            guard let first = part.first else { continue }
            path.move(to: screenPoint(for: first))
            for point in part.dropFirst() {
                path.line(to: screenPoint(for: point))
            }
            if closed { path.close() }
        }
        return path
    }

    private func drawFeature(_ feature: MapFeature, paint: VectorFeaturePaint, opacity: CGFloat) {
        switch feature.geometryType {
        case .point:
            guard let point = feature.points.first else { return }
            let center = screenPoint(for: point)
            let radius = CGFloat(paint.radius)
            let rect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            let circle = NSBezierPath(ovalIn: rect)
            if let fill = paint.fill {
                fill.nsColor(alpha: Double(opacity)).setFill()
                circle.fill()
            }
            if let stroke = paint.stroke, paint.strokeWidth > 0 {
                stroke.nsColor(alpha: 0.9 * Double(opacity)).setStroke()
                circle.lineWidth = CGFloat(paint.strokeWidth)
                circle.stroke()
            }
        case .polygon:
            let path = featurePath(feature, closed: true)
            path.windingRule = .evenOdd
            if let fill = paint.fill {
                fill.nsColor(alpha: paint.fillOpacity * Double(opacity)).setFill()
                path.fill()
            }
            if let stroke = paint.stroke, paint.strokeWidth > 0 {
                stroke.nsColor(alpha: 0.72 * Double(opacity)).setStroke()
                let outline = paint.kind == .building || paint.kind == .builtArea || paint.kind == .genericArea
                path.lineWidth = CGFloat(max(paint.strokeWidth, outline ? 2.4 : 1.3))
                path.stroke()
            }
        case .lineString:
            let path = featurePath(feature, closed: false)
            if let casing = paint.casing, paint.casingWidth > paint.strokeWidth {
                casing.nsColor(alpha: 0.34 * Double(opacity)).setStroke()
                path.lineWidth = CGFloat(paint.casingWidth)
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.setLineDash(nil, count: 0, phase: 0)
                path.stroke()
            }
            if let stroke = paint.stroke, paint.strokeWidth > 0 {
                stroke.nsColor(alpha: 0.72 * Double(opacity)).setStroke()
                path.lineWidth = CGFloat(paint.strokeWidth)
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                if let dash = paint.dash, !dash.isEmpty {
                    // WPF dash lengths are multiples of the pen thickness.
                    let scaled = dash.map { CGFloat($0 * paint.strokeWidth) }
                    path.setLineDash(scaled, count: scaled.count, phase: 0)
                } else {
                    path.setLineDash(nil, count: 0, phase: 0)
                }
                path.stroke()
            }
        }
    }

    private func drawLabels(_ ordered: [(feature: MapFeature, paint: VectorFeaturePaint)], opacity: CGFloat) {
        let font = NSFont.systemFont(ofSize: 11)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: ThemeUI.text.withAlphaComponent(Double(opacity)),
        ]
        var drawn = 0
        for entry in ordered where drawn < 400 {
            guard let text = MapFeatureLabeler.label(for: entry.feature), !text.isEmpty, text.count <= 60 else { continue }
            // Avoid crowding: labels for roads only from zoom 14, area labels from zoom 13.
            if entry.feature.geometryType == .lineString && zoom < 14 { continue }
            if entry.feature.geometryType == .polygon && zoom < 13 { continue }
            var anchor: CGPoint
            switch entry.feature.geometryType {
            case .point:
                guard let p = entry.feature.points.first else { continue }
                anchor = screenPoint(for: p)
                anchor.x += CGFloat(entry.paint.radius) + 3
                anchor.y -= 7
            case .lineString:
                guard let p = entry.feature.points.first else { continue }
                anchor = screenPoint(for: p)
            case .polygon:
                let b = entry.feature.bounds
                guard b.isValid else { continue }
                anchor = screenPoint(for: b.center)
            }
            if !bounds.insetBy(dx: -40, dy: -20).contains(anchor) { continue }
            let string = NSAttributedString(string: text, attributes: attributes)
            let size = string.size()
            let background = NSRect(x: anchor.x - 3, y: anchor.y - 1, width: size.width + 6, height: size.height + 2)
            ThemeUI.surface.withAlphaComponent(0.92).setFill()
            NSBezierPath(roundedRect: background, xRadius: 3, yRadius: 3).fill()
            ThemeUI.border.setStroke()
            let border = NSBezierPath(roundedRect: background, xRadius: 3, yRadius: 3)
            border.lineWidth = 1
            border.stroke()
            string.draw(at: NSPoint(x: anchor.x, y: anchor.y))
            drawn += 1
        }
    }

    private func drawHighlight(feature: MapFeature, paint: VectorFeaturePaint, color: NSColor, width: CGFloat) {
        color.setStroke()
        switch feature.geometryType {
        case .point:
            guard let p = feature.points.first else { return }
            let c = screenPoint(for: p)
            let r = CGFloat(paint.radius) + width / 2
            let path = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            path.lineWidth = width
            path.stroke()
        case .polygon, .lineString:
            let path = featurePath(feature, closed: feature.geometryType == .polygon)
            path.lineWidth = width
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            path.stroke()
        }
    }

    private func drawSelectionHandles(in context: NSGraphicsContext) {
        let selected = session.selectedFeatures
        guard !selected.isEmpty else { return }
        // Selection outline.
        for feature in selected {
            let paint = VectorFeatureStyler.paint(for: feature, dark: darkAppearance)
            drawHighlight(feature: feature, paint: paint, color: ThemeUI.accent, width: 2.0)
        }
        // Vertex handles for selected features (drawn at every zoom; canvas-clamped).
        guard zoom >= 10 || selected.count <= 20 else { return }
        let handleSize: CGFloat = 7
        for feature in selected {
            for (partIndex, part) in feature.parts.enumerated() {
                for (index, point) in part.enumerated() {
                    let p = screenPoint(for: point)
                    if !bounds.insetBy(dx: -10, dy: -10).contains(p) { continue }
                    let rect = NSRect(x: p.x - handleSize / 2, y: p.y - handleSize / 2, width: handleSize, height: handleSize)
                    let isHovered = hoverVertex?.feature === feature && hoverVertex?.part == partIndex && hoverVertex?.index == index
                    (isHovered ? ThemeUI.accent : ThemeUI.surface).setFill()
                    rect.fill()
                    if isHovered {
                        ThemeUI.accentText.setFill()
                        let inner = rect.insetBy(dx: 2, dy: 2)
                        inner.fill()
                    }
                    ThemeUI.accent.setStroke()
                    let path = NSBezierPath(rect: rect)
                    path.lineWidth = 1.6
                    path.stroke()
                }
            }
        }
    }

    private func drawDraft(in context: NSGraphicsContext) {
        guard session.isDrafting else { return }
        let points = session.draftPoints
        let area = mode == .drawArea
        let path = NSBezierPath()
        let first = screenPoint(for: points[0])
        path.move(to: first)
        for p in points.dropFirst() { path.line(to: screenPoint(for: p)) }
        if let mouse = currentMouse {
            path.line(to: snapPointForScreen(mouse))
            if area && points.count >= 2 { path.line(to: first) }
        }
        ThemeUI.accent.withAlphaComponent(0.9).setStroke()
        path.lineWidth = 2.0
        let dash: [CGFloat] = [6, 4]
        path.setLineDash(dash, count: 2, phase: 0)
        path.stroke()
        for p in points {
            let s = screenPoint(for: p)
            let rect = NSRect(x: s.x - 4, y: s.y - 4, width: 8, height: 8)
            ThemeUI.accent.setFill()
            NSBezierPath(ovalIn: rect).fill()
        }
    }

    private func drawBoxSelect(in context: NSGraphicsContext) {
        guard let rect = boxSelectRect else { return }
        ThemeUI.selection.withAlphaComponent(0.25).setFill()
        rect.fill()
        ThemeUI.accent.setStroke()
        let path = NSBezierPath(rect: rect)
        path.lineWidth = 1
        let dash: [CGFloat] = [4, 3]
        path.setLineDash(dash, count: 2, phase: 0)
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
                    if d <= tolerance, best == nil || d < best!.distance {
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
                    if d <= tolerance, best == nil || d < best!.distance {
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
        // Vertices of selected features have priority.
        for feature in session.selectedFeatures.reversed() {
            if let v = nearestVertex(at: p, in: [feature], tolerance: 8), v.distance <= 8 {
                return feature
            }
        }
        // Points first (they are drawn on top).
        for feature in features.reversed() where feature.geometryType == .point {
            guard let point = feature.points.first else { continue }
            if distance(p, screenPoint(for: point)) <= 9 { return feature }
        }
        for feature in features.reversed() where feature.geometryType != .point {
            if feature.geometryType == .polygon && pointInPolygon(p, feature: feature) { return feature }
        }
        if let seg = nearestSegmentHit(at: p, in: features, tolerance: 8) { return seg.feature }
        return nil
    }

    /// Snaps a screen point to existing vertices (10 px) or segments (8 px) while drawing.
    private func snapPointForScreen(_ p: CGPoint) -> CGPoint {
        let features = visibleDrawFeatures()
        if let v = nearestVertex(at: p, in: features, tolerance: 10) {
            for feature in features where feature === v.feature {
                if let point = feature.parts[safe: v.part]?[safe: v.index] { return screenPoint(for: point) }
            }
        }
        if let seg = nearestSegmentHit(at: p, in: features, tolerance: 8) {
            return seg.screenPoint
        }
        return p
    }

    private func snappedGeoPoint(forScreen p: CGPoint) -> GeoPoint {
        let features = visibleDrawFeatures()
        if let v = nearestVertex(at: p, in: features, tolerance: 10),
           let point = v.feature.parts[safe: v.part]?[safe: v.index] {
            return point
        }
        if let seg = nearestSegmentHit(at: p, in: features, tolerance: 8),
           let a = seg.feature.parts[safe: seg.part]?[safe: seg.segment],
           let b = seg.feature.parts[safe: seg.part]?[safe: seg.segment + 1] {
            // Interpolate geographically using the screen projection parameter t.
            return GeoPoint(
                longitude: a.longitude + (b.longitude - a.longitude) * Double(seg.t),
                latitude: a.latitude + (b.latitude - a.latitude) * Double(seg.t))
        }
        return geoPoint(forScreen: p)
    }

    // MARK: - Mouse events

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        currentMouse = p
        if event.clickCount >= 2 {
            handleDoubleClick(at: p)
            return
        }
        switch mode {
        case .select, .boxSelect:
            if mode == .boxSelect {
                dragState = .boxSelect(start: p, additive: event.modifierFlags.contains(.shift))
                boxSelectRect = NSRect(origin: p, size: .zero)
                return
            }
            // Vertex drag on selected features.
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
            } else if mode == .drawArea, session.draftPoints.count >= 3, let first = session.draftPoints.first, first == point {
                session.finishDraft(area: true)
                controller?.canvasStatusChanged()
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
            controller?.canvasStatusChanged()
        case .drawArea:
            session.finishDraft(area: true)
            controller?.canvasStatusChanged()
        case .select, .boxSelect:
            let features = visibleDrawFeatures()
            if let seg = nearestSegmentHit(at: p, in: features, tolerance: 10),
               let a = seg.feature.parts[safe: seg.part]?[safe: seg.segment],
               let b = seg.feature.parts[safe: seg.part]?[safe: seg.segment + 1] {
                let point = GeoPoint(
                    longitude: a.longitude + (b.longitude - a.longitude) * Double(seg.t),
                    latitude: a.latitude + (b.latitude - a.latitude) * Double(seg.t))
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
        case .boxSelect(let start, let additive):
            boxSelectRect = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            _ = additive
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
        default:
            break
        }
        // Move and rotate drags need the original baseline from the state enum.
        switch dragState {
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
        default:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        currentMouse = p
        switch dragState {
        case .boxSelect(let start, let additive):
            let rect = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            boxSelectRect = nil
            if rect.width > 3 || rect.height > 3 {
                selectFeatures(inScreenRect: rect, additive: additive)
            }
        case .vertex(_, _, _, let originalPoint, let baseline, let plan):
            if let last = plan.last, last.after.first?.first != nil, last.after != last.before {
                session.applyPlan(plan, title: "Move vertex")
            } else {
                restoreBaseline(baseline)
            }
            _ = originalPoint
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

    private func selectFeatures(inScreenRect rect: NSRect, additive: Bool) {
        let features = visibleDrawFeatures()
        if !additive { session.clearSelectionQuietlyPublic() }
        var hits: [MapFeature] = []
        for feature in features {
            let b = feature.bounds
            guard b.isValid else { continue }
            // Transform bounding box corners (approx; adequate for selection).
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
        panDrag(to: convert(event.locationInWindow, from: nil))
    }

    override func rightMouseUp(with event: NSEvent) {
        dragState = .none
    }

    override func otherMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragState = .pan(lastPoint: convert(event.locationInWindow, from: nil))
    }

    override func otherMouseDragged(with event: NSEvent) {
        panDrag(to: convert(event.locationInWindow, from: nil))
    }

    override func otherMouseUp(with event: NSEvent) {
        dragState = .none
    }

    private func panDrag(to p: CGPoint) {
        guard case .pan(let last) = dragState else { return }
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

    // MARK: - Zoom (scroll wheel + magnify)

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
        let geo = geoPoint(forScreen: p)
        onCursorGeo?(geo.isValid ? geo : nil)
        if session.isDrafting { needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        currentMouse = nil
        hoverFeature = nil
        hoverVertex = nil
        onCursorGeo?(nil)
        needsDisplay = true
    }

    private func handleHover(at p: CGPoint) {
        let features = visibleDrawFeatures()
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

    // MARK: - Keyboard (canvas-level plain keys; ⌘ shortcuts are menu key equivalents)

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

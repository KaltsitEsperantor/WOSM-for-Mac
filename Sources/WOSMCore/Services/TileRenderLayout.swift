import Foundation

/// Position of a tile in the viewport coordinate space.
public struct TilePlacement: Equatable {
    public var left: Double
    public var top: Double
    public var width: Double
    public var height: Double

    public init(left: Double, top: Double, width: Double, height: Double) {
        self.left = left
        self.top = top
        self.width = width
        self.height = height
    }
}

/// Inclusive tile index range.
public struct TileRange: Equatable {
    public var startX: Int
    public var endX: Int
    public var startY: Int
    public var endY: Int

    public init(startX: Int, endX: Int, startY: Int, endY: Int) {
        self.startX = startX
        self.endX = endX
        self.startY = startY
        self.endY = endY
    }
}

public struct TileRequest: Equatable {
    public var x: Int
    public var y: Int
    public var distance: Double

    public init(x: Int, y: Int, distance: Double) {
        self.x = x
        self.y = y
        self.distance = distance
    }
}

/// Tile layout math: placement, visible range, ordering by distance, pixel snapping, coverage.
public enum TileRenderLayout {
    /// Tiles of the range ordered by squared distance of tile centers from the viewport center
    /// (stable: ties keep row-major order).
    public static func enumerateRequestsByDistance(_ range: TileRange, centerPixelX: Double, centerPixelY: Double) -> [TileRequest] {
        var requests: [TileRequest] = []
        if range.startY > range.endY || range.startX > range.endX { return requests }
        requests.reserveCapacity((range.endY - range.startY + 1) * (range.endX - range.startX + 1))
        var tileY = range.startY
        while tileY <= range.endY {
            var tileX = range.startX
            while tileX <= range.endX {
                let tileCenterX = (Double(tileX) + 0.5) * Double(GeoConverter.tileSize)
                let tileCenterY = (Double(tileY) + 0.5) * Double(GeoConverter.tileSize)
                let dx = tileCenterX - centerPixelX
                let dy = tileCenterY - centerPixelY
                requests.append(TileRequest(x: tileX, y: tileY, distance: dx * dx + dy * dy))
                tileX += 1
            }
            tileY += 1
        }
        return requests.sorted { $0.distance < $1.distance }
    }

    public static func contains(_ range: TileRange, tileX: Int, tileY: Int) -> Bool {
        tileX >= range.startX && tileX <= range.endX && tileY >= range.startY && tileY <= range.endY
    }

    /// Placement relative to the viewport center in world pixels at the tile's own zoom.
    public static func getTilePlacement(
        tileX: Int, tileY: Int,
        centerPixelX: Double, centerPixelY: Double,
        viewportWidth: Double, viewportHeight: Double
    ) -> TilePlacement {
        let size = Double(GeoConverter.tileSize)
        let left = Double(tileX) * size - centerPixelX + viewportWidth / 2.0
        let top = Double(tileY) * size - centerPixelY + viewportHeight / 2.0
        return TilePlacement(left: left, top: top, width: size, height: size)
    }

    /// Placement when the tile's zoom differs from the render zoom (parent tiles are scaled up).
    public static func getTilePlacement(
        tileX: Int, tileY: Int,
        tileZoom: Int, renderZoom: Int,
        centerPixelX: Double, centerPixelY: Double,
        viewportWidth: Double, viewportHeight: Double
    ) -> TilePlacement {
        let zoomDelta = max(0, renderZoom - tileZoom)
        let scale = Double(1 << zoomDelta)
        let tileSize = Double(GeoConverter.tileSize) * scale
        let left = Double(tileX) * tileSize - centerPixelX + viewportWidth / 2.0
        let top = Double(tileY) * tileSize - centerPixelY + viewportHeight / 2.0
        return TilePlacement(left: left, top: top, width: tileSize, height: tileSize)
    }

    public static func getVisibleTileRange(
        centerPixelX: Double, centerPixelY: Double,
        viewportWidth: Double, viewportHeight: Double,
        zoom: Int, tileBuffer: Int
    ) -> TileRange {
        let size = Double(GeoConverter.tileSize)
        let margin = Double(max(0, tileBuffer)) * size
        let maxTile = Double(GeoConverter.tileCount(zoom: zoom) - 1)
        func clampTile(_ value: Double) -> Int {
            Int(min(max(value, 0), maxTile))
        }
        let startX = clampTile(floor((centerPixelX - viewportWidth / 2 - margin) / size))
        let endX = clampTile(floor((centerPixelX + viewportWidth / 2 + margin) / size))
        let startY = clampTile(floor((centerPixelY - viewportHeight / 2 - margin) / size))
        let endY = clampTile(floor((centerPixelY + viewportHeight / 2 + margin) / size))
        return TileRange(startX: startX, endX: endX, startY: startY, endY: endY)
    }

    /// Rounds to device pixels (away from zero), mirroring WPF pixel snapping.
    public static func snapToDevicePixel(_ value: Double, dpiScale: Double) -> Double {
        let scale = dpiScale.isFinite && dpiScale > 0 ? dpiScale : 1.0
        let scaled = value * scale
        let rounded = scaled >= 0 ? floor(scaled + 0.5) : ceil(scaled - 0.5)
        // Guard values like 10.33 * 1.25 = 12.9125 -> 13 -> 10.4 against float noise.
        return (rounded + 0.0) / scale
    }

    /// Fraction of the viewport covered by the union of tile placements, in [0, 1].
    public static func getViewportCoverage(_ placements: [TilePlacement], viewportWidth: Double, viewportHeight: Double) -> Double {
        guard viewportWidth > 0, viewportHeight > 0, viewportWidth.isFinite, viewportHeight.isFinite else { return 0 }
        var rects: [(left: Double, top: Double, right: Double, bottom: Double)] = []
        for placement in placements {
            guard placement.width > 0, placement.height > 0, placement.width.isFinite, placement.height.isFinite,
                  placement.left.isFinite, placement.top.isFinite else { continue }
            let left = max(placement.left, 0)
            let top = max(placement.top, 0)
            let right = min(placement.left + placement.width, viewportWidth)
            let bottom = min(placement.top + placement.height, viewportHeight)
            if right > left && bottom > top {
                rects.append((left: left, top: top, right: right, bottom: bottom))
            }
        }
        guard !rects.isEmpty else { return 0 }
        let xEdges = Array(Set(rects.flatMap { [$0.left, $0.right] })).sorted()
        var coveredArea = 0.0
        if xEdges.count >= 2 {
            for i in 0..<(xEdges.count - 1) {
                let left = xEdges[i]
                let right = xEdges[i + 1]
                let width = right - left
                if width <= 0 { continue }
                var intervals: [(top: Double, bottom: Double)] = []
                for rect in rects where rect.left < right && rect.right > left {
                    intervals.append((top: rect.top, bottom: rect.bottom))
                }
                if intervals.isEmpty { continue }
                intervals.sort { $0.top < $1.top }
                var coveredY = 0.0
                var currentTop = intervals[0].top
                var currentBottom = intervals[0].bottom
                for interval in intervals.dropFirst() {
                    if interval.top <= currentBottom {
                        currentBottom = max(currentBottom, interval.bottom)
                    } else {
                        coveredY += currentBottom - currentTop
                        currentTop = interval.top
                        currentBottom = interval.bottom
                    }
                }
                coveredY += currentBottom - currentTop
                coveredArea += width * coveredY
            }
        }
        return min(max(coveredArea / (viewportWidth * viewportHeight), 0), 1)
    }
}

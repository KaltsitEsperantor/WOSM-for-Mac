import Foundation

/// Uniform grid spatial index over feature bounds in geographic degrees.
///
/// Faithful port of `MapFeatureSpatialIndex`: same cell size heuristics and limits.
/// Queries are safe to call from multiple threads (each query uses its own visited set).
public final class MapFeatureSpatialIndex {
    private static let defaultCellSizeDegrees = 0.05
    private static let minCellSizeDegrees = 0.0025
    private static let maxCellSizeDegrees = 1.0
    private static let targetFeaturesPerCell = 16
    private static let minTargetCellCount = 256
    private static let maxTargetCellCount = 65_536
    private static let maxIndexedCellsPerFeature = 512
    private static let maxQueryCells: Int64 = 65_536

    private struct CellRange {
        var minX: Int
        var minY: Int
        var maxX: Int
        var maxY: Int
    }

    private let features: [MapFeature]
    private let cells: [Int64: [Int]]
    private let largeFeatureIndexes: [Int]
    public let cellSizeDegrees: Double
    public let coordinateCount: Int

    public var featureCount: Int { features.count }
    public var cellCount: Int { cells.count }
    public var largeFeatureCount: Int { largeFeatureIndexes.count }

    private init(features: [MapFeature], cells: [Int64: [Int]], largeFeatureIndexes: [Int], cellSizeDegrees: Double, coordinateCount: Int) {
        self.features = features
        self.cells = cells
        self.largeFeatureIndexes = largeFeatureIndexes
        self.cellSizeDegrees = cellSizeDegrees
        self.coordinateCount = coordinateCount
    }

    public static func build(_ features: [MapFeature]) -> MapFeatureSpatialIndex {
        let snapshot = features
        let (cellSize, coordinateCount) = chooseCellSize(snapshot)
        if snapshot.isEmpty {
            return MapFeatureSpatialIndex(features: snapshot, cells: [:], largeFeatureIndexes: [], cellSizeDegrees: cellSize, coordinateCount: coordinateCount)
        }
        var buckets: [Int64: [Int]] = [:]
        var large: [Int] = []
        for (featureIndex, feature) in snapshot.enumerated() {
            let bounds = feature.bounds
            guard bounds.isValid else {
                large.append(featureIndex)
                continue
            }
            let range = getCellRange(bounds, cellSize)
            let indexedCellCount = getCellCount(range)
            if indexedCellCount <= 0 || indexedCellCount > Int64(maxIndexedCellsPerFeature) {
                large.append(featureIndex)
                continue
            }
            var y = range.minY
            while y <= range.maxY {
                var x = range.minX
                while x <= range.maxX {
                    let key = packCell(x, y)
                    buckets[key, default: []].append(featureIndex)
                    x += 1
                }
                y += 1
            }
        }
        return MapFeatureSpatialIndex(features: snapshot, cells: buckets, largeFeatureIndexes: large, cellSizeDegrees: cellSize, coordinateCount: coordinateCount)
    }

    /// Returns features whose bounds intersect the viewport. An invalid viewport returns everything.
    public func query(_ viewport: GeoBounds) -> [MapFeature] {
        guard viewport.isValid else { return features }
        let range = MapFeatureSpatialIndex.getCellRange(viewport, cellSizeDegrees)
        let queryCellCount = MapFeatureSpatialIndex.getCellCount(range)
        if queryCellCount <= 0 || queryCellCount > MapFeatureSpatialIndex.maxQueryCells {
            return features
        }
        var result: [MapFeature] = []
        var seen = Set<Int>()
        for featureIndex in largeFeatureIndexes {
            let feature = features[featureIndex]
            if seen.insert(featureIndex).inserted && feature.bounds.intersects(viewport) {
                result.append(feature)
            }
        }
        var y = range.minY
        while y <= range.maxY {
            var x = range.minX
            while x <= range.maxX {
                if let bucket = cells[MapFeatureSpatialIndex.packCell(x, y)] {
                    for featureIndex in bucket {
                        let feature = features[featureIndex]
                        if seen.insert(featureIndex).inserted && feature.bounds.intersects(viewport) {
                            result.append(feature)
                        }
                    }
                }
                x += 1
            }
            y += 1
        }
        return result
    }

    private static func chooseCellSize(_ features: [MapFeature]) -> (Double, Int) {
        var coordinateCount = 0
        var validFeatureCount = 0
        var minLon = Double.greatestFiniteMagnitude
        var minLat = Double.greatestFiniteMagnitude
        var maxLon = -Double.greatestFiniteMagnitude
        var maxLat = -Double.greatestFiniteMagnitude
        for feature in features {
            coordinateCount += feature.coordinateCount
            let bounds = feature.bounds
            guard bounds.isValid else { continue }
            validFeatureCount += 1
            minLon = min(minLon, bounds.minLongitude)
            minLat = min(minLat, bounds.minLatitude)
            maxLon = max(maxLon, bounds.maxLongitude)
            maxLat = max(maxLat, bounds.maxLatitude)
        }
        guard validFeatureCount > 0 else { return (defaultCellSizeDegrees, coordinateCount) }
        let longitudeSpan = max(maxLon - minLon, minCellSizeDegrees)
        let latitudeSpan = max(maxLat - minLat, minCellSizeDegrees)
        let targetCellCount = min(max(validFeatureCount / targetFeaturesPerCell, minTargetCellCount), maxTargetCellCount)
        let cellSize = (longitudeSpan * latitudeSpan / Double(targetCellCount)).squareRoot()
        return (min(max(cellSize, minCellSizeDegrees), maxCellSizeDegrees), coordinateCount)
    }

    private static func getCellRange(_ bounds: GeoBounds, _ cellSize: Double) -> CellRange {
        let minLon = clamp(bounds.minLongitude, -180, 180)
        let maxLon = clamp(bounds.maxLongitude, -180, 180)
        let minLat = clamp(bounds.minLatitude, -90, 90)
        let maxLat = clamp(bounds.maxLatitude, -90, 90)
        return CellRange(
            minX: toCell(minLon, cellSize),
            minY: toCell(minLat, cellSize),
            maxX: toCell(maxLon, cellSize),
            maxY: toCell(maxLat, cellSize))
    }

    private static func toCell(_ value: Double, _ cellSize: Double) -> Int {
        Int(floor(value / cellSize))
    }

    private static func getCellCount(_ range: CellRange) -> Int64 {
        Int64(range.maxX - range.minX + 1) * Int64(range.maxY - range.minY + 1)
    }

    private static func packCell(_ x: Int, _ y: Int) -> Int64 {
        (Int64(x) << 32) ^ Int64(UInt32(truncatingIfNeeded: y))
    }

    private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        min(max(value, low), high)
    }
}

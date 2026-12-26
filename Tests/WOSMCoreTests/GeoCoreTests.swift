import XCTest
@testable import WOSMCore

/// Ports of GeoConverterTests, GeoMeasurementTests and model sanity tests.
final class GeoConverterTests: XCTestCase {
    func testClampLatitudeLimitsToWebMercatorBounds() {
        XCTAssertEqual(GeoConverter.clampLatitude(90), GeoConverter.maxLatitude)
        XCTAssertEqual(GeoConverter.clampLatitude(-90), -GeoConverter.maxLatitude)
        XCTAssertEqual(GeoConverter.clampLatitude(12.5), 12.5)
    }

    func testTileCountIsPowerOfTwo() {
        XCTAssertEqual(GeoConverter.tileCount(zoom: 0), 1)
        XCTAssertEqual(GeoConverter.tileCount(zoom: 1), 2)
        XCTAssertEqual(GeoConverter.tileCount(zoom: 4), 16)
    }

    func testLatLonToTileXYAtOriginZoomOne() {
        let tile = GeoConverter.latLonToTileXY(latitude: 0, longitude: 0, zoom: 1)
        XCTAssertEqual(tile.tileX, 1)
        XCTAssertEqual(tile.tileY, 1)
    }

    func testMetersPerPixelMatchesWebMercatorGroundResolution() {
        XCTAssertEqual(GeoConverter.metersPerPixel(latitude: 0, zoom: 0), 156543.03, accuracy: 0.01)
        XCTAssertEqual(GeoConverter.metersPerPixel(latitude: 60, zoom: 0), 156543.03 / 2.0, accuracy: 0.01)
        XCTAssertEqual(GeoConverter.metersPerPixel(latitude: 0, zoom: 18), 156543.03 / pow(2.0, 18), accuracy: 1e-6)
    }

    func testPixelConversionRoundTripsCoordinate() {
        let lat = 1.3521
        let lon = 103.8198
        let zoom = 12
        let pixel = GeoConverter.latLonToPixelXY(latitude: lat, longitude: lon, zoom: zoom)
        let back = GeoConverter.pixelXYToLatLon(pixelX: pixel.pixelX, pixelY: pixel.pixelY, zoom: zoom)
        XCTAssertEqual(back.latitude, lat, accuracy: 1e-10)
        XCTAssertEqual(back.longitude, lon, accuracy: 1e-10)
    }
}

final class GeoMeasurementTests: XCTestCase {
    private let metersPerDegree = GeoMeasurement.earthRadiusMeters * Double.pi / 180.0

    func testDistanceOneDegreeLatitude() {
        let distance = GeoMeasurement.distanceMeters(GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 0, latitude: 1))
        XCTAssertEqual(distance, metersPerDegree, accuracy: 1e-6)
        XCTAssertEqual(distance, 111_195, accuracy: 1.0)
        XCTAssertEqual(distance, GeoMeasurement.distanceMeters(GeoPoint(longitude: 0, latitude: 1), GeoPoint(longitude: 0, latitude: 0)), accuracy: 1e-9)
        XCTAssertEqual(GeoMeasurement.distanceMeters(GeoPoint(longitude: 10, latitude: 50), GeoPoint(longitude: 10, latitude: 50)), 0)
    }

    func testDistanceShrinksWithLatitudeAlongParallels() {
        let equator = GeoMeasurement.distanceMeters(GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 1, latitude: 0))
        let north = GeoMeasurement.distanceMeters(GeoPoint(longitude: 0, latitude: 60), GeoPoint(longitude: 1, latitude: 60))
        XCTAssertEqual(equator / 2, north, accuracy: 100.0)
    }

    func testBearingMeasuresClockwiseFromNorth() {
        let cases: [(Double, Double, Double)] = [(0, 1, 0), (1, 0, 90), (0, -1, 180), (-1, 0, 270)]
        for (lon, lat, expected) in cases {
            let bearing = GeoMeasurement.bearingDegrees(from: GeoPoint(longitude: 0, latitude: 0), to: GeoPoint(longitude: lon, latitude: lat))
            XCTAssertEqual(bearing, expected, accuracy: 1e-9)
        }
    }

    func testLengthSumsSegmentDistances() {
        let points = [GeoPoint(longitude: 10, latitude: 50), GeoPoint(longitude: 10.001, latitude: 50), GeoPoint(longitude: 10.001, latitude: 50.001)]
        let expected = GeoMeasurement.distanceMeters(points[0], points[1]) + GeoMeasurement.distanceMeters(points[1], points[2])
        XCTAssertEqual(GeoMeasurement.lengthMeters(points), expected, accuracy: 1e-9)
        XCTAssertEqual(GeoMeasurement.lengthMeters([points[0]]), 0)
        XCTAssertEqual(GeoMeasurement.lengthMeters([]), 0)
    }

    func testAreaOfHundredMeterSquare() {
        for latitude in [0.0, 50.0] {
            let area = GeoMeasurement.areaSquareMeters(createSquare(center: GeoPoint(longitude: 10, latitude: latitude), sideMeters: 100))
            XCTAssertEqual(area, 10_000, accuracy: 100.0)
        }
    }

    func testAreaIgnoresWindingAndClosure() {
        let closed = createSquare(center: GeoPoint(longitude: 10, latitude: 50), sideMeters: 100)
        let open = Array(closed.prefix(4))
        let reversed = Array(closed.reversed())
        let area = GeoMeasurement.areaSquareMeters(closed)
        XCTAssertEqual(area, GeoMeasurement.areaSquareMeters(open), accuracy: 1e-6)
        XCTAssertEqual(area, GeoMeasurement.areaSquareMeters(reversed), accuracy: 1e-6)
    }

    func testAreaIsZeroWithoutThreeDistinctVertices() {
        let a = GeoPoint(longitude: 10, latitude: 50)
        let b = GeoPoint(longitude: 10.001, latitude: 50.001)
        XCTAssertEqual(GeoMeasurement.areaSquareMeters([a, b]), 0)
        XCTAssertEqual(GeoMeasurement.areaSquareMeters([a, b, a, b]), 0)
        XCTAssertEqual(GeoMeasurement.areaSquareMeters([]), 0)
    }

    func testFormatLengthSwitchesUnitsByMagnitude() {
        let cases: [(Double, String)] = [
            (0.0, "0.0 m"), (12.34, "12.3 m"), (99.96, "100 m"), (123.4, "123 m"),
            (999.6, "1.00 km"), (1234.0, "1.23 km"), (12_345_678.0, "12345.68 km"),
        ]
        for (meters, expected) in cases {
            XCTAssertEqual(GeoMeasurement.formatLength(meters), expected)
        }
    }

    func testFormatAreaSwitchesUnitsByMagnitude() {
        let cases: [(Double, String)] = [
            (0.0, "0 m²"), (123.4, "123 m²"), (9_999.4, "9999 m²"), (12_345.0, "1.23 ha"),
            (999_999.0, "100.00 ha"), (1_234_567.0, "1.23 km²"),
        ]
        for (squareMeters, expected) in cases {
            XCTAssertEqual(GeoMeasurement.formatArea(squareMeters), expected)
        }
    }

    private func createSquare(center: GeoPoint, sideMeters: Double) -> [GeoPoint] {
        let halfLatitude = sideMeters / 2 / metersPerDegree
        let halfLongitude = halfLatitude / cos(center.latitude * Double.pi / 180.0)
        return [
            GeoPoint(longitude: center.longitude - halfLongitude, latitude: center.latitude - halfLatitude),
            GeoPoint(longitude: center.longitude + halfLongitude, latitude: center.latitude - halfLatitude),
            GeoPoint(longitude: center.longitude + halfLongitude, latitude: center.latitude + halfLatitude),
            GeoPoint(longitude: center.longitude - halfLongitude, latitude: center.latitude + halfLatitude),
            GeoPoint(longitude: center.longitude - halfLongitude, latitude: center.latitude - halfLatitude),
        ]
    }
}

final class ModelCoreTests: XCTestCase {
    func testOsmDatasetAllocatesDescendingNegativeIdsAndNormalizes() {
        let dataset = OsmDataset()
        let first = dataset.createNode(point: GeoPoint(longitude: 1, latitude: 2))
        let second = dataset.createNode(point: GeoPoint(longitude: 3, latitude: 4))
        XCTAssertEqual(first, -1)
        XCTAssertEqual(second, -2)
        XCTAssertEqual(dataset.nextNodeId, -3)

        let restored = OsmDataset()
        restored.nodes[-7] = OsmNode(id: -7, point: GeoPoint(longitude: 0, latitude: 0))
        restored.normalizeTemporaryIds()
        XCTAssertEqual(restored.nextNodeId, -8)
        XCTAssertEqual(restored.nextWayId, -1)
    }

    func testDocumentMarkCleanCapturesOsmHistoryAndClearsSelection() {
        let document = MapDocument()
        let feature = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 1, latitude: 2)]])
        feature.osm = OsmFeatureMetadata(primitiveType: .node, id: 7, version: 1)
        feature.isSelected = true
        document.features.append(feature)
        document.isDirty = true
        document.osm = OsmDataset()

        document.markClean()

        XCTAssertFalse(document.isDirty)
        XCTAssertFalse(feature.isSelected)
        XCTAssertNotNil(document.originalFeatures[feature.id])
        XCTAssertNotNil(document.originalOsm)
        XCTAssertFalse(document.originalOsm === document.osm) // full history clones the dataset

        // Compact history aliases the live dataset and stores metadata-only feature snapshots.
        document.markClean(compactOsmHistory: true)
        XCTAssertTrue(document.originalOsm === document.osm)
        XCTAssertTrue(document.originalFeatures[feature.id]?.parts.isEmpty ?? false)
    }

    func testSpatialIndexFindsOnlyIntersectingFeatures() {
        let a = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 0.01, latitude: 0.01)]])
        let b = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 10, latitude: 10)]])
        let index = MapFeatureSpatialIndex.build([a, b])
        let hits = index.query(GeoBounds(minLongitude: 0, minLatitude: 0, maxLongitude: 1, maxLatitude: 1))
        XCTAssertEqual(hits.map { $0.id }, [a.id])
    }

    func testFeatureClonePreservesIdAndCopiesGeometryAndMetadata() {
        let original = MapFeature(
            geometryType: .lineString,
            parts: [[GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 1, latitude: 1)]],
            attributes: ["highway": "primary"],
            osm: OsmFeatureMetadata(primitiveType: .way, id: 42, version: 3, nodeReferences: [OsmNodeReference(id: 1, version: 2, point: GeoPoint(longitude: 0, latitude: 0))]))
        let copy = original.clone()
        XCTAssertEqual(copy.id, original.id)
        XCTAssertFalse(copy === original)
        copy.parts[0].append(GeoPoint(longitude: 2, latitude: 2))
        copy.attributes["name"] = "x"
        copy.osm?.version = 9
        XCTAssertEqual(original.parts[0].count, 2)
        XCTAssertNil(original.attributes["name"])
        XCTAssertEqual(original.osm?.version, 3)
    }
}

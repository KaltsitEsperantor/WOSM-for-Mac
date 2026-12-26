import XCTest
@testable import WOSMCore

/// Ports of the projection / display transform / tile layout assertions in the spec.
final class ProjectionServiceTests: XCTestCase {
    func testCgcs2000MercatorPresetTransformsOrigin() throws {
        let transform = try ProjectionService.createImportTransform(projectionId: ProjectionService.cgcs2000MercatorId)
        let point = try transform(0, 0)
        XCTAssertEqual(point.longitude, 0, accuracy: 1e-10)
        XCTAssertEqual(point.latitude, 0, accuracy: 1e-10)
    }

    func testEtrs89Utm33NTransformsBerlinCoordinate() throws {
        let transform = try ProjectionService.createImportTransform(projectionId: ProjectionService.etrs89Utm33NId)
        let point = try transform(391779.26, 5820072.16)
        XCTAssertEqual(point.longitude, 13.405, accuracy: 1e-3)
        XCTAssertEqual(point.latitude, 52.52, accuracy: 1e-2)
        // Tighter check: the known WGS84 coordinate of that Easting/Northing is ~(13.4054, 52.5200).
        XCTAssertEqual(point.longitude, 13.4054, accuracy: 0.001)
        XCTAssertEqual(point.latitude, 52.5200, accuracy: 0.001)
    }

    func testWebMercatorImportMatchesSphericalFormula() throws {
        let radius = 6378137.0
        let x = radius * 10.0 * Double.pi / 180.0
        let y = radius * log(tan(Double.pi / 4 + 20.0 * Double.pi / 180.0 / 2))
        let transform = try ProjectionService.createImportTransform(projectionId: ProjectionService.webMercatorId)
        let point = try transform(x, y)
        XCTAssertEqual(point.longitude, 10, accuracy: 1e-6)
        XCTAssertEqual(point.latitude, 20, accuracy: 1e-6)
    }

    func testNormalizeProjectionIdFallsBackToWgs84() {
        XCTAssertEqual(ProjectionService.normalizeProjectionId(nil), "epsg:4326")
        XCTAssertEqual(ProjectionService.normalizeProjectionId("  "), "epsg:4326")
        XCTAssertEqual(ProjectionService.normalizeProjectionId("Web Mercator"), "epsg:3857")
        XCTAssertEqual(ProjectionService.normalizeProjectionId("EPSG:25833"), "epsg:25833")
        XCTAssertEqual(ProjectionService.normalizeProjectionId("unknown"), "epsg:4326")
    }

    func testImportTransformRejectsOutOfRangeResult() throws {
        let transform = try ProjectionService.createImportTransform(projectionId: ProjectionService.wgs84Id)
        XCTAssertThrowsError(try transform(200, 10)) { error in
            XCTAssertEqual((error as? ProjectionError)?.errorDescription, "Spatial data contains coordinates outside the valid longitude/latitude range. Select the correct import projection and try again.")
        }
    }

    func testCustomWktRequiresWktAndParsesTransverseMercator() throws {
        XCTAssertThrowsError(try ProjectionService.createImportTransform(projectionId: ProjectionService.customWktId, customWkt: "  ")) { error in
            XCTAssertEqual((error as? ProjectionError)?.errorDescription, "Enter a coordinate system WKT before using the custom projection.")
        }
        XCTAssertThrowsError(try ProjectionService.createImportTransform(projectionId: ProjectionService.customWktId, customWkt: "NOT A WKT[")) { error in
            XCTAssertEqual((error as? ProjectionError)?.errorDescription, "The configured projection WKT could not be parsed.")
        }
        // The same UTM parameters expressed as custom WKT must match the built-in EPSG:25833 definition.
        let wkt = "PROJCS[\"ETRS89 / UTM zone 33N (copy)\",GEOGCS[\"ETRS89\",DATUM[\"ETRS89\",SPHEROID[\"GRS 1980\",6378137,298.257222101]],PRIMEM[\"Greenwich\",0],UNIT[\"degree\",0.0174532925199433]],PROJECTION[\"Transverse_Mercator\"],PARAMETER[\"latitude_of_origin\",0],PARAMETER[\"central_meridian\",15],PARAMETER[\"scale_factor\",0.9996],PARAMETER[\"false_easting\",500000],PARAMETER[\"false_northing\",0],UNIT[\"metre\",1]]"
        let transform = try ProjectionService.createImportTransform(projectionId: ProjectionService.customWktId, customWkt: wkt)
        let toWkt = try ProjectionService.createCoordinateTransform(sourceProjectionId: ProjectionService.wgs84Id, targetProjectionId: ProjectionService.customWktId, targetCustomWkt: wkt)
        let toBuiltin = try ProjectionService.createCoordinateTransform(sourceProjectionId: ProjectionService.wgs84Id, targetProjectionId: ProjectionService.etrs89Utm33NId)
        let a = toWkt(13.405, 52.52)
        let b = toBuiltin(13.405, 52.52)
        XCTAssertEqual(a.x, b.x, accuracy: 1e-6)
        XCTAssertEqual(a.y, b.y, accuracy: 1e-6)
        XCTAssertEqual(a.x, 391779.26, accuracy: 0.5)
        XCTAssertEqual(a.y, 5820072.16, accuracy: 0.5)
        let back = try transform(a.x, a.y)
        XCTAssertEqual(back.longitude, 13.405, accuracy: 1e-7)
        XCTAssertEqual(back.latitude, 52.52, accuracy: 1e-7)
    }

    func testMapDisplayTransformAppliesMetricOffsetReversibly() throws {
        let options = MapDisplayAlignmentOptions(projectionId: ProjectionService.etrs89Utm33NId, offsetX: 25, offsetY: -15)
        let transform = try MapDisplayTransform.create(options)
        let document = GeoPoint(longitude: 13.405, latitude: 52.52)
        let displayed = transform.documentToDisplay(document)
        XCTAssertGreaterThan(abs(displayed.longitude - 13.405), 1e-8)
        let restored = transform.displayToDocument(displayed)
        XCTAssertEqual(restored.longitude, 13.405, accuracy: 1e-6)
        XCTAssertEqual(restored.latitude, 52.52, accuracy: 1e-6)
    }

    func testMapDisplayTransformIdentityFastPath() throws {
        XCTAssertTrue(try MapDisplayTransform.create(nil) === MapDisplayTransform.identity)
        XCTAssertTrue(try MapDisplayTransform.create(MapDisplayAlignmentOptions()) === MapDisplayTransform.identity)
        XCTAssertTrue(try MapDisplayTransform.create(MapDisplayAlignmentOptions(projectionId: "unknown")) === MapDisplayTransform.identity)
    }
}

final class TileRenderLayoutTests: XCTestCase {
    func testEnumerateRequestsByDistanceOrder() {
        let range = TileRange(startX: 0, endX: 2, startY: 0, endY: 0)
        let requests = TileRenderLayout.enumerateRequestsByDistance(range, centerPixelX: 384, centerPixelY: 128)
        XCTAssertEqual(requests.map { $0.x }, [1, 0, 2])
        XCTAssertEqual(requests[0].distance, 0)
    }

    func testContains() {
        let range = TileRange(startX: 2, endX: 5, startY: 3, endY: 6)
        XCTAssertTrue(TileRenderLayout.contains(range, tileX: 2, tileY: 4))
        XCTAssertTrue(TileRenderLayout.contains(range, tileX: 5, tileY: 4))
        XCTAssertFalse(TileRenderLayout.contains(range, tileX: 1, tileY: 4))
        XCTAssertFalse(TileRenderLayout.contains(range, tileX: 2, tileY: 7))
    }

    func testAdjacentTilePlacementsLineUp() {
        let cx = 123.37, cy = 456.61, vw = 1023.5, vh = 767.25
        let first = TileRenderLayout.getTilePlacement(tileX: 3, tileY: 4, centerPixelX: cx, centerPixelY: cy, viewportWidth: vw, viewportHeight: vh)
        let right = TileRenderLayout.getTilePlacement(tileX: 4, tileY: 4, centerPixelX: cx, centerPixelY: cy, viewportWidth: vw, viewportHeight: vh)
        let below = TileRenderLayout.getTilePlacement(tileX: 3, tileY: 5, centerPixelX: cx, centerPixelY: cy, viewportWidth: vw, viewportHeight: vh)
        XCTAssertEqual(first.left + first.width, right.left, accuracy: 1e-10)
        XCTAssertEqual(first.top + first.height, below.top, accuracy: 1e-10)
        let p = TileRenderLayout.getTilePlacement(tileX: 0, tileY: 0, centerPixelX: 0.3, centerPixelY: 0.3, viewportWidth: 512, viewportHeight: 512)
        XCTAssertEqual(p.left, 255.7, accuracy: 1e-10)
        XCTAssertEqual(p.top, 255.7, accuracy: 1e-10)
        XCTAssertEqual(p.width, 256)
    }

    func testZoomScaledPlacement() {
        let p = TileRenderLayout.getTilePlacement(tileX: 1, tileY: 1, tileZoom: 1, renderZoom: 3, centerPixelX: 1024, centerPixelY: 1024, viewportWidth: 512, viewportHeight: 512)
        XCTAssertEqual(p.left, 256)
        XCTAssertEqual(p.top, 256)
        XCTAssertEqual(p.width, 1024)
        XCTAssertEqual(p.height, 1024)
    }

    func testVisibleRangeClampsAtZoomZero() {
        let range = TileRenderLayout.getVisibleTileRange(centerPixelX: 128, centerPixelY: 128, viewportWidth: 1920, viewportHeight: 1080, zoom: 0, tileBuffer: 1)
        XCTAssertEqual(range, TileRange(startX: 0, endX: 0, startY: 0, endY: 0))
    }

    func testSnapToDevicePixel() {
        XCTAssertEqual(TileRenderLayout.snapToDevicePixel(10.33, dpiScale: 1.25), 10.4, accuracy: 1e-10)
        XCTAssertEqual(TileRenderLayout.snapToDevicePixel(10.33, dpiScale: 0), 10.0)
    }

    func testViewportCoverage() {
        let coverage = TileRenderLayout.getViewportCoverage([
            TilePlacement(left: 0, top: 0, width: 100, height: 100),
            TilePlacement(left: 50, top: 0, width: 100, height: 100),
        ], viewportWidth: 200, viewportHeight: 100)
        XCTAssertEqual(coverage, 0.75, accuracy: 1e-10)
        let single = TileRenderLayout.getViewportCoverage([TilePlacement(left: 100, top: 100, width: 256, height: 256)], viewportWidth: 1024, viewportHeight: 768)
        XCTAssertGreaterThan(single, 0.08)
        XCTAssertLessThan(single, 0.09)
        XCTAssertEqual(TileRenderLayout.getViewportCoverage([], viewportWidth: 0, viewportHeight: 0), 0)
    }
}

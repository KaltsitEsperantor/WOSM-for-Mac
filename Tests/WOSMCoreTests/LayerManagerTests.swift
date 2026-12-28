import XCTest
@testable import WOSMCore

final class LayerManagerTests: XCTestCase {
    private var temporaryRoot: URL!

    override func setUp() {
        super.setUp()
        temporaryRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("wosm-layer-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
        AppPaths.rootOverride = temporaryRoot
    }

    override func tearDown() {
        AppPaths.rootOverride = nil
        if let temporaryRoot = temporaryRoot {
            try? FileManager.default.removeItem(at: temporaryRoot)
        }
        super.tearDown()
    }

    private func source(_ name: String) -> TileSourcePreset {
        TileSourcePreset(name: name, source: "xyz:https://example.com/{z}/{x}/{y}.png", mapMaxZoom: 22, imageMaxZoom: 19, isKnownSource: false, attributionText: "", attributionUrl: "", isVisible: true)
    }

    func testUniqueSourceNames() {
        XCTAssertEqual(TileSourceNameService.createUniqueName([], baseName: "自定义图层"), "自定义图层")
        let sources = [source("自定义图层"), source("自定义图层 2")]
        XCTAssertEqual(TileSourceNameService.createUniqueName(sources, baseName: "自定义图层"), "自定义图层 3")
        XCTAssertEqual(TileSourceNameService.createUniqueName([source("Custom source")], baseName: "Custom source"), "Custom source 2")
        XCTAssertEqual(TileSourceNameService.createUniqueName([source("Other")], baseName: "Custom source"), "Custom source")
    }

    func testSourceSafetyDetection() {
        XCTAssertEqual(TileSourceSafetyService.getWarningKind(name: "Google Maps", source: nil), .google)
        XCTAssertEqual(TileSourceSafetyService.getWarningKind(name: "x", source: "xyz:https://maps.googleapis.com/vt?x={x}&y={y}&z={z}"), .google)
        XCTAssertEqual(TileSourceSafetyService.getWarningKind(name: "Amap 高德", source: nil), .amap)
        XCTAssertEqual(TileSourceSafetyService.getWarningKind(name: "x", source: "xyz:https://webrd01.is.autonavi.com/appmaptile?x={x}&y={y}&z={z}"), .amap)
        XCTAssertEqual(TileSourceSafetyService.getWarningKind(name: "Baidu 百度", source: nil), .baidu)
        XCTAssertEqual(TileSourceSafetyService.getWarningKind(name: "x", source: "xyz:https://maponline0.bdimg.com/tile/?x={x}"), .baidu)
        XCTAssertEqual(TileSourceSafetyService.getWarningKind(name: "QQ maps", source: nil), .gcj02)
        XCTAssertEqual(TileSourceSafetyService.getWarningKind(name: "x", source: "xyz:https://rt1.map.gtimg.com/tile?x={x}"), .gcj02)
        XCTAssertEqual(TileSourceSafetyService.getWarningKind(name: "Apple Maps", source: nil), .proprietary)
        XCTAssertEqual(TileSourceSafetyService.getWarningKind(name: "x", source: "xyz:https://maps.apple.com/tile?x={x}"), .proprietary)
        XCTAssertEqual(TileSourceSafetyService.getWarningKind(name: "OpenStreetMap", source: "xyz:https://tile.openstreetmap.org/{z}/{x}/{y}.png"), .none)
        XCTAssertEqual(TileSourceSafetyService.getWarningKind(name: nil, source: nil), .none)
        XCTAssertFalse(TileSourceSafetyService.getWarningMessage(.baidu).isEmpty)
        XCTAssertNotEqual(TileSourceSafetyService.getWarningMessage(.google), "Settings.SourceSafetyGoogle")
        XCTAssertEqual(TileSourceSafetyService.getWarningMessage(.none), "")
    }

    func testLayerServiceRoundTripAndMissingFile() {
        XCTAssertEqual(LayerService.loadLayers(), [])
        let layers = ["[XYZ] https://tile.openstreetmap.org/{z}/{x}/{y}.png", "[TMS] https://example.com/{z}/{x}/{y}.png"]
        XCTAssertTrue(LayerService.saveLayers(layers))
        XCTAssertEqual(LayerService.loadLayers(), layers)
        XCTAssertTrue(FileManager.default.fileExists(atPath: AppPaths.layersFile.path))
    }
}

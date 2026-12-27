import XCTest
@testable import WOSMCore

final class TileSourceTests: XCTestCase {
    func testUrlTemplateExpansionPlaceholders() {
        let url = TileUrlTemplateExpander.expand("https://{switch:a,b,c}.example/{z}/{x}/{y}?s={s}&k={access_token}", z: 2, x: 3, y: 1, accessToken: "abc$& xyz")
        XCTAssertTrue(url.contains("https://b.example/2/3/1"))  // abs(3+1)%3 = 1 -> "b"
        XCTAssertTrue(url.contains("k=abc%24%26%20xyz"))
        // {s} is only used when no {switch:...} is present.
        let sub = TileUrlTemplateExpander.expand("https://{s}.tiles/{z}/{x}/{y}.png", z: 1, x: 1, y: 1, accessToken: nil)
        XCTAssertEqual(sub, "https://c.tiles/1/1/1.png")
        // Token placeholders stay literal without a token.
        let noToken = TileUrlTemplateExpander.expand("https://t/{z}/{x}/{y}?access_token={access_token}", z: 0, x: 0, y: 0, accessToken: "")
        XCTAssertEqual(noToken, "https://t/0/0/0?access_token={access_token}")
    }

    func testQuadkey() {
        XCTAssertEqual(TileUrlTemplateExpander.quadkey(z: 3, x: 3, y: 5), "213")
    }

    func testSourceParsingXyzAndTms() throws {
        var preset = TileSourcePreset(name: "OSM", source: "xyz:https://tile.openstreetmap.org/{z}/{x}/{y}.png", imageMaxZoom: 19)
        let xyz = try TileSource(preset: preset)
        XCTAssertFalse(xyz.isTms)
        XCTAssertEqual(xyz.imageMaxZoom, 19)
        XCTAssertEqual(xyz.buildTileUrl(z: 2, x: -1, y: 1, accessToken: nil), "https://tile.openstreetmap.org/2/3/1.png")
        XCTAssertNil(xyz.buildTileUrl(z: 20, x: 0, y: 0, accessToken: nil))

        preset = TileSourcePreset(name: "TMS", source: "tms:https://example.test/{z}/{x}/{y}.png", imageMaxZoom: 22)
        let tms = try TileSource(preset: preset)
        XCTAssertTrue(tms.isTms)
        XCTAssertEqual(tms.buildTileUrl(z: 2, x: 1, y: 0, accessToken: nil), "https://example.test/2/1/3.png")
        XCTAssertNil(tms.buildTileUrl(z: 2, x: 1, y: 4, accessToken: nil))
    }

    func testArcgisRowColumnOrderIsNotTms() throws {
        let preset = TileSourcePreset(
            name: "Esri 世界影像",
            source: "tms:https://{switch:services,server}.arcgisonline.com/arcgis/rest/services/World_Imagery/MapServer/tile/{zoom}/{y}/{x}",
            imageMaxZoom: 18)
        let source = try TileSource(preset: preset)
        XCTAssertFalse(source.isTms)
        XCTAssertEqual(source.buildTileUrl(z: 2, x: 1, y: 0, accessToken: nil), "https://server.arcgisonline.com/arcgis/rest/services/World_Imagery/MapServer/tile/2/0/1")
        XCTAssertEqual(source.imageMaxZoom, 18)
    }

    func testMinusYTemplateAndWmtsNormalization() throws {
        let minusY = try TileSource(preset: TileSourcePreset(name: "a", source: "https://t/{z}/{x}/{-y}.png"))
        XCTAssertTrue(minusY.isTms)
        XCTAssertEqual(minusY.buildTileUrl(z: 2, x: 1, y: 0, accessToken: nil), "https://t/2/1/3.png")
        let wmts = try TileSource(preset: TileSourcePreset(name: "w", source: "https://w/default/{TileMatrix}/{TileRow}/{TileCol}.png"))
        XCTAssertEqual(wmts.buildTileUrl(z: 3, x: 2, y: 5, accessToken: nil), "https://w/default/3/5/2.png")
    }

    func testWmsAndBingValidation() {
        XCTAssertThrowsError(try TileSource(preset: TileSourcePreset(name: "w", source: "wms:https://example.test/wms")))
        XCTAssertThrowsError(try TileSource(preset: TileSourcePreset(name: "b", source: "bing:https://example.test/maps/")))
        XCTAssertNoThrow(try TileSource(preset: TileSourcePreset(name: "b", source: "bing:https://www.bing.com/maps/")))
    }

    func testTileImageValidatorHeaderScanning() {
        // 1x1 PNG header.
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 0, 1, 0, 0, 0, 1])
        XCTAssertEqual(TileImageValidator.validate(png, mediaType: "image/png"), ".png")
        XCTAssertNil(TileImageValidator.validate(png, mediaType: "image/jpeg"))
        // Oversized 4096x4096 header must be rejected before decode.
        png[16] = 0; png[17] = 0; png[18] = 0x10; png[19] = 0
        XCTAssertNil(TileImageValidator.validate(png, mediaType: "image/png"))
    }
}

final class AppSettingsTests: XCTestCase {
    private var tempRoot: URL!

    override func setUp() {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("wosm-settings-\(UUID().uuidString)")
        AppPaths.rootOverride = tempRoot
    }

    override func tearDown() {
        AppPaths.rootOverride = nil
        try? FileManager.default.removeItem(at: tempRoot)
        LocalizationService.shared.applyLanguage("en")
    }

    func testEnsureDefaultsAddsBuiltInSourcesAndDataLayer() {
        let settings = AppSettings()
        settings.languageId = "zh-CN"
        settings.mapMaxZoom = 99
        settings.tileCacheMaxAgeDays = 0
        AppSettingsService.ensureDefaults(settings)
        XCTAssertEqual(settings.languageId, "zh-Hans")
        XCTAssertEqual(settings.mapMaxZoom, 22)
        XCTAssertEqual(settings.tileCacheMaxAgeDays, 1)
        XCTAssertEqual(settings.tileSources.count, 6)
        XCTAssertEqual(settings.tileSources.first?.name, "Esri 世界影像")
        XCTAssertEqual(settings.imageLayers.count, 1)
        XCTAssertTrue(settings.imageLayers[0].isPrimary)
        XCTAssertEqual(settings.activeLayerId, settings.imageLayers[0].id)
        XCTAssertEqual(settings.activeSourceName, "Esri 世界影像")
    }

    func testSaveLoadRoundTripKeepsFieldsAndDropsAccessToken() throws {
        let settings = AppSettings()
        settings.themeId = "dark"
        settings.languageId = "en"
        settings.tileSources[2].accessToken = "secret-token"
        AppSettingsService.ensureDefaults(settings)
        XCTAssertNil(AppSettingsService.saveReturningError(settings))

        let savedText = try String(contentsOf: AppPaths.settingsFile, encoding: .utf8)
        XCTAssertTrue(savedText.contains("\"ThemeId\" : \"dark\""))
        XCTAssertFalse(savedText.lowercased().contains("accesstoken"))
        XCTAssertFalse(savedText.contains("secret-token"))

        let loaded = AppSettingsService.load()
        XCTAssertEqual(loaded.themeId, "dark")
        XCTAssertEqual(loaded.tileSources.count, 6)
        XCTAssertEqual(loaded.tileSources[2].accessToken, "")
    }

    func testLoadRemovesPersistedAccessTokenFromExistingFile() throws {
        try FileManager.default.createDirectory(at: AppPaths.dataDirectory, withIntermediateDirectories: true)
        let json = "{\"ThemeId\":\"light\",\"TileSources\":[{\"Name\":\"x\",\"Source\":\"xyz:https://a/{z}/{x}/{y}\",\"AccessToken\":\"leak\"}]}"
        try Data(json.utf8).write(to: AppPaths.settingsFile)
        let loaded = AppSettingsService.load()
        XCTAssertEqual(loaded.themeId, "light")
        let rewritten = try String(contentsOf: AppPaths.settingsFile, encoding: .utf8)
        XCTAssertFalse(rewritten.contains("leak"))
        XCTAssertFalse(rewritten.lowercased().contains("accesstoken"))
    }

    func testRotateRasterLayerOrderKeepsDataLayersInPlace() {
        let settings = AppSettings()
        let a = MapImageLayer(name: "a", kind: .raster)
        let data = MapImageLayer(name: "d", kind: .data)
        let b = MapImageLayer(name: "b", kind: .raster)
        let c = MapImageLayer(name: "c", kind: .raster)
        settings.imageLayers = [a, data, b, c]
        XCTAssertTrue(AppSettingsService.rotateRasterLayerOrder(settings))
        XCTAssertEqual(settings.imageLayers.map { $0.name }, ["b", "d", "c", "a"])
        XCTAssertFalse(AppSettingsService.rotateRasterLayerOrder(AppSettings()))
    }
}

final class ThemeServiceTests: XCTestCase {
    func testBuiltInThemesLoadWithPalettes() {
        ThemeService.shared.reloadCatalog()
        let ids = ThemeService.shared.themes.map { $0.id }
        XCTAssertTrue(ids.contains("system"))
        XCTAssertTrue(ids.contains("light"))
        XCTAssertTrue(ids.contains("dark"))
        ThemeService.shared.systemAppearanceProvider = { .dark }
        ThemeService.shared.applyTheme("system")
        XCTAssertEqual(ThemeService.shared.effectiveThemeId, "dark")
        XCTAssertEqual(ThemeService.shared.palette.window, ThemePalette.dark.window)
        ThemeService.shared.applyTheme("light")
        XCTAssertEqual(ThemeService.shared.effectiveThemeId, "light")
        XCTAssertEqual(ThemeService.shared.palette.text, RGBAColor(hex: "#171A1F"))
        ThemeService.shared.systemAppearanceProvider = nil
    }
}

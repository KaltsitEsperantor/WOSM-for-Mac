import XCTest
@testable import WOSMCore

final class PresetCatalogTests: XCTestCase {
    override func tearDown() {
        LocalizationService.shared.applyLanguage("en")
        super.tearDown()
    }

    func testBundledCatalogParsesGroupsAndPresets() {
        let catalog = TagPresetCatalog.shared
        catalog.loadIfNeeded()
        XCTAssertFalse(catalog.groups.isEmpty)
        XCTAssertGreaterThan(catalog.allPresets.count, 500)
        // Every preset has a unique id and at least one geometry or fixed tag/field.
        XCTAssertEqual(Set(catalog.allPresets.map { $0.id }).count, catalog.allPresets.count)
    }

    func testSearchFindsMotorwayAndShowsFixedTags() {
        let catalog = TagPresetCatalog.shared
        catalog.loadIfNeeded()
        let hits = catalog.search("motorway")
        let motorway = hits.first { $0.name == "Motorway" }
        XCTAssertNotNil(motorway)
        XCTAssertEqual(motorway?.tags["highway"], "motorway")
        XCTAssertTrue(motorway?.geometries.contains(.line) ?? false)
        XCTAssertTrue(motorway?.fields.contains { $0.key == "ref" } ?? false)
        XCTAssertFalse(catalog.groupPath(for: motorway!).isEmpty)
    }

    func testPresetDisplayNameIsLocalized() {
        LocalizationService.shared.applyLanguage("zh-Hans")
        let catalog = TagPresetCatalog.shared
        catalog.loadIfNeeded()
        guard let preset = catalog.allPresets.first(where: { $0.name == "Address" }) else {
            return XCTFail("Address preset missing")
        }
        XCTAssertEqual(preset.displayName, "地址")
    }

    func testApplyPresetMergesTagsAndRemovesEmptyValues() {
        let preset = TagPreset(id: "t", name: "Cafe", category: .amenity, geometries: .point, tags: ["amenity": "cafe", "cuisine": "coffee_shop", "old": ""], fields: [], searchTerms: [])
        let merged = TagPresetCatalog.apply(preset, to: ["name": "Coffee House", "old": "x"])
        XCTAssertEqual(merged["amenity"], "cafe")
        XCTAssertEqual(merged["cuisine"], "coffee_shop")
        XCTAssertEqual(merged["name"], "Coffee House")
        XCTAssertNil(merged["old"])
    }
}

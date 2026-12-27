import XCTest
@testable import WOSMCore

final class PresetCatalogTests: XCTestCase {
    override func tearDown() {
        LocalizationService.shared.applyLanguage("en")
        super.tearDown()
    }

    // MARK: Built-in catalog

    func testBuiltInCatalogHasTwentyUniquePresets() {
        let presets = TagPresetCatalog.all
        XCTAssertEqual(presets.count, 20)
        XCTAssertEqual(Set(presets.map { $0.id }).count, 20)
        let residential = presets.first { $0.id == "road.residential" }
        XCTAssertEqual(residential?.tags["highway"], "residential")
        XCTAssertEqual(residential?.geometries, .line)
        XCTAssertTrue(residential?.fields.contains { $0.key == "name" && $0.importance == .recommended } ?? false)
        XCTAssertTrue(residential?.fields.contains { $0.key == "lanes" && $0.kind == .number } ?? false)
        XCTAssertTrue(residential?.fields.contains { $0.key == "layer" && $0.kind == .choice } ?? false)
        let address = presets.first { $0.id == "address" }
        XCTAssertEqual(address?.tags.isEmpty, true)
        XCTAssertEqual(address?.geometries, [.point, .area])
        XCTAssertTrue(address?.fields.first?.importance == .recommended)
        XCTAssertEqual(presets.filter { $0.category == .custom }.count, 0)
    }

    func testBuiltInSearchSemantics() {
        XCTAssertEqual(TagPresetCatalog.search("GROCERY").first?.id, "shop.convenience")
        XCTAssertTrue(TagPresetCatalog.search("GROCERY").contains { $0.id == "shop.supermarket" })
        XCTAssertEqual(TagPresetCatalog.search("highway=residential").first?.id, "road.residential")
        XCTAssertTrue(TagPresetCatalog.search("opening hours").contains { $0.id == "shop.convenience" })
        let polygonTransport = TagPresetCatalog.search("public transport", geometry: .polygon)
        XCTAssertEqual(polygonTransport.map { $0.id }, ["public_transport.platform"])
        XCTAssertEqual(TagPresetCatalog.search(nil).count, 20)
        // All terms must match.
        XCTAssertTrue(TagPresetCatalog.search("grocery minimart").allSatisfy { $0.id == "shop.convenience" })
        // Ordered by category then name.
        let roadQuery = TagPresetCatalog.search("highway")
        XCTAssertEqual(roadQuery.map { $0.category.rawValue }, roadQuery.map { $0.category.rawValue }.sorted())
    }

    func testSupportsGeometry() {
        let building = TagPresetCatalog.all.first { $0.id == "building.generic" }!
        XCTAssertTrue(TagPresetCatalog.supportsGeometry(building, .polygon))
        XCTAssertFalse(TagPresetCatalog.supportsGeometry(building, .point))
        XCTAssertFalse(TagPresetCatalog.supportsGeometry(building, .lineString))
        let platform = TagPresetCatalog.all.first { $0.id == "public_transport.platform" }!
        XCTAssertTrue(TagPresetCatalog.supportsGeometry(platform, .point))
        XCTAssertTrue(TagPresetCatalog.supportsGeometry(platform, .lineString))
        XCTAssertTrue(TagPresetCatalog.supportsGeometry(platform, .polygon))
    }

    func testBuildTagPatchMergesFixedTagsAndFieldValues() {
        let residential = TagPresetCatalog.all.first { $0.id == "road.residential" }!
        let patch = TagPresetApplicationService.buildTagPatch(residential, [
            "name": "  Main Street  ",
            "lanes": "2",
            "surface": "   ",
            "bridge": nil,
            "unknown": "ignored",
        ])
        XCTAssertEqual(patch["highway"], "residential")
        XCTAssertEqual(patch["name"], "Main Street")
        XCTAssertEqual(patch["lanes"], "2")
        XCTAssertNil(patch["surface"])
        XCTAssertNil(patch["bridge"])
        XCTAssertNil(patch["unknown"])
    }

    func testBuildTagPatchPreservesExplicitNoAndOverridesFixedTag() {
        let restaurant = TagPresetCatalog.all.first { $0.id == "amenity.restaurant" }!
        let patch = TagPresetApplicationService.buildTagPatch(restaurant, ["takeaway": "no"])
        XCTAssertEqual(patch["amenity"], "restaurant")
        XCTAssertEqual(patch["takeaway"], "no")
        let address = TagPresetCatalog.all.first { $0.id == "address" }!
        let addressPatch = TagPresetApplicationService.buildTagPatch(address, ["addr:street": "Main", "addr:housenumber": nil])
        XCTAssertEqual(addressPatch["addr:street"], "Main")
        XCTAssertNil(addressPatch["addr:housenumber"])
    }

    func testPresetDisplayNameIsLocalized() {
        LocalizationService.shared.applyLanguage("zh-Hans")
        let service = PresetService.shared
        guard let preset = service.presets.first(where: { $0.id == "xml:Facilities/Addresses/Address" }) ?? service.presets.first(where: { $0.name == "Address" }) else {
            return XCTFail("Address preset missing")
        }
        XCTAssertEqual(preset.displayName, "地址")
    }

    // MARK: JOSM XML parser

    func testXmlParserChunksGeometryFieldsAndIds() throws {
        let xml = """
        <presets xmlns="http://josm.openstreetmap.de/tagging-preset-1.0">
          <chunk id="base_tags"><key key="source" value="survey" /></chunk>
          <group name="Highways" icon="highway.svg">
            <group name="Streets">
              <item name="Motorway" icon="motorway.svg" type="way">
                <reference ref="base_tags" />
                <key key="highway" value="motorway" />
                <combo key="surface" text="Surface" values="asphalt, concrete" display_values="Asphalt, Concrete" />
                <optional><text key="ref" text="Reference" /></optional>
                <check key="bridge" text="Bridge" />
                <text key="maxspeed" text="Speed" />
                <text key="building:levels" text="Levels" />
              </item>
              <item name="Motorway" type="closedway">
                <key key="highway" value="road" />
              </item>
            </group>
          </group>
          <group name="Areas">
            <item name="Region" type="area,relation" />
            <item name="Line" type="way,node" />
            <item name="Missing" />
          </group>
        </presets>
        """
        let set = try TagPresetXmlParser.parse(xml: xml).set
        XCTAssertEqual(set.rootGroups.map { $0.key }, ["Highways", "Areas"])
        XCTAssertEqual(set.presets.count, 5)

        let motorway = try XCTUnwrap(set.presets.first { $0.id == "xml:Highways/Streets/Motorway" })
        XCTAssertEqual(motorway.name, "Motorway")
        XCTAssertEqual(motorway.tags["highway"], "motorway")
        XCTAssertEqual(motorway.tags["source"], "survey")
        XCTAssertEqual(motorway.geometries, .line)
        XCTAssertEqual(motorway.category, .road)
        XCTAssertEqual(motorway.icon, "motorway.svg")
        let surface = try XCTUnwrap(motorway.fields.first { $0.key == "surface" })
        XCTAssertEqual(surface.kind, .choice)
        XCTAssertEqual(surface.choices?.map { $0.value }, ["asphalt", "concrete"])
        XCTAssertEqual(surface.choices?.map { $0.label }, ["Asphalt", "Concrete"])
        let ref = try XCTUnwrap(motorway.fields.first { $0.key == "ref" })
        XCTAssertEqual(ref.kind, .text)
        XCTAssertEqual(ref.importance, .optional)
        let bridge = try XCTUnwrap(motorway.fields.first { $0.key == "bridge" })
        XCTAssertEqual(bridge.kind, .checkbox)
        let speed = try XCTUnwrap(motorway.fields.first { $0.key == "maxspeed" })
        XCTAssertEqual(speed.kind, .number)
        let levels = try XCTUnwrap(motorway.fields.first { $0.key == "building:levels" })
        XCTAssertEqual(levels.kind, .text)
        XCTAssertTrue(motorway.searchTerms.contains("highway=motorway"))

        let duplicate = try XCTUnwrap(set.presets.first { $0.id == "xml:Highways/Streets/Motorway#2" })
        XCTAssertEqual(duplicate.geometries, [.line, .area])
        let region = try XCTUnwrap(set.presets.first { $0.id == "xml:Areas/Region" })
        XCTAssertEqual(region.geometries, .area)
        let combined = try XCTUnwrap(set.presets.first { $0.id == "xml:Areas/Line" })
        XCTAssertEqual(combined.geometries, [.line, .point])
        let missing = try XCTUnwrap(set.presets.first { $0.id == "xml:Areas/Missing" })
        XCTAssertEqual(missing.geometries, .any)
        XCTAssertEqual(missing.name, "Missing")
        // Groups are kept even with items; the parent group key path is parentKey/name.
        XCTAssertEqual(set.rootGroups[0].groups.first?.key, "Highways/Streets")
        XCTAssertEqual(set.rootGroups[0].groups.first?.items.count, 2)
    }

    func testXmlParserRelationOnlyGeometryIsNone() throws {
        let xml = "<presets><group name=\"R\"><item name=\"OnlyRel\" type=\"relation\"><key key=\"a\" value=\"b\"/></item></group></presets>"
        let set = try TagPresetXmlParser.parse(xml: xml).set
        let preset = try XCTUnwrap(set.presets.first)
        XCTAssertEqual(preset.geometries, .none)
        XCTAssertFalse(TagPresetCatalog.supportsGeometry(preset, .point))
    }

    func testBundledXmlSourceParsesCatalog() throws {
        let service = PresetService.shared
        let xmlSource = try XCTUnwrap(service.sources.first { $0.id == "xml" })
        XCTAssertEqual(xmlSource.presets.count, 913)
        XCTAssertEqual(xmlSource.rootGroups.count, 12)
        var totalGroups = 0
        func countGroups(_ group: TagPresetGroup) {
            totalGroups += 1
            for child in group.groups { countGroups(child) }
        }
        for group in xmlSource.rootGroups { countGroups(group) }
        XCTAssertEqual(totalGroups, 73)
        // Root group item/subgroup counts from the original bundled catalog.
        let expectedCounts: [String: (Int, Int)] = [
            "Highways": (110, 6), "Water": (38, 2), "Transport": (89, 8), "Facilities": (159, 13),
            "Sports": (72, 6), "Man Made": (148, 11), "Shops": (117, 8), "Offices": (23, 0),
            "Craft": (25, 0), "Geography": (92, 5), "Annotation": (9, 0), "Relations": (31, 2),
        ]
        func totals(_ group: TagPresetGroup) -> (items: Int, groups: Int) {
            var items = group.items.count
            var groups = group.groups.count
            for child in group.groups {
                let childTotals = totals(child)
                items += childTotals.items
                groups += childTotals.groups
            }
            return (items, groups)
        }
        for group in xmlSource.rootGroups {
            guard let expected = expectedCounts[group.name] else { continue }
            let actual = totals(group)
            XCTAssertEqual(actual.items, expected.0, "items in \(group.name)")
            XCTAssertEqual(actual.groups, expected.1, "subgroups in \(group.name)")
        }
        let motorway = try XCTUnwrap(service.findPreset("xml:Highways/Streets/Motorway"))
        XCTAssertEqual(motorway.tags["highway"], "motorway")
        XCTAssertEqual(motorway.geometries, .line)
        XCTAssertNotNil(service.findGroup("Highways/Streets"))
        XCTAssertNotNil(service.findPreset("road.residential"))
        XCTAssertNotNil(service.findGroup("builtin"))
        XCTAssertNil(service.findPreset("does.not.exist"))
    }

    // MARK: Preset service and toolbar

    func testServiceFlattensItemsAndSources() throws {
        let a = TagPreset(id: "a", name: "A", category: .custom, geometries: .any, tags: [:], fields: [], searchTerms: [])
        let b = TagPreset(id: "b", name: "B", category: .custom, geometries: .any, tags: [:], fields: [], searchTerms: [])
        let child = TagPresetGroup(key: "child", name: "Child", groups: [], items: [b])
        let parent = TagPresetGroup(key: "parent", name: "Parent", groups: [child], items: [a])
        let service = PresetService(sources: [BuiltInPresetSource.shared])
        let combined = PresetService(sources: [BuiltInPresetSource.shared, XmlTagPresetSource.fromSet(TagPresetSet(rootGroups: [parent], presets: [a, b]))])
        XCTAssertEqual(PresetService.flattenItems(parent).map { $0.id }, ["a", "b"])
        XCTAssertNotNil(combined.findGroup("child"))
        XCTAssertNotNil(combined.findPreset("b"))
        XCTAssertEqual(service.rootGroups.first?.key, "builtin")
    }

    func testPresetToolbarResolveAndPrune() {
        let a = TagPreset(id: "a", name: "Alpha", category: .custom, geometries: .any, tags: [:], fields: [], searchTerms: [], icon: "a.svg")
        let b = TagPreset(id: "b", name: "Beta", category: .custom, geometries: .any, tags: [:], fields: [], searchTerms: [])
        let group = TagPresetGroup(key: "grp", name: "Group", icon: "g.svg", groups: [], items: [a, b])
        let source = XmlTagPresetSource.fromSet(TagPresetSet(rootGroups: [group], presets: [a, b]))
        let service = PresetService(sources: [source])

        let single = PresetToolbarButton(id: "1", presetId: "a", groupKey: nil, label: "", icon: nil)
        let groupButton = PresetToolbarButton(id: "2", presetId: nil, groupKey: "grp", label: "", icon: nil)
        let missing = PresetToolbarButton(id: "3", presetId: "missing", groupKey: "grp", label: "X", icon: nil)
        let missingGroup = PresetToolbarButton(id: "4", presetId: nil, groupKey: "nope", label: "Y", icon: nil)
        let actions = PresetToolbarService.resolve([single, groupButton, missing, missingGroup], service)
        XCTAssertEqual(actions.count, 2)
        XCTAssertEqual(actions[0].kind, .single)
        XCTAssertEqual(actions[0].label, "Alpha")
        XCTAssertEqual(actions[0].icon, "a.svg")
        XCTAssertEqual(actions[1].kind, .group)
        XCTAssertEqual(actions[1].label, "Group")
        XCTAssertEqual(actions[1].icon, "g.svg")
        XCTAssertEqual(actions[1].groupPresets.map { $0.id }, ["a", "b"])

        var buttons = [single, groupButton, missing, missingGroup]
        XCTAssertTrue(PresetToolbarService.removeUnresolvable(&buttons, service))
        // A button with a missing PresetId but valid GroupKey is kept, matching the original inconsistency.
        XCTAssertEqual(buttons.map { $0.id }, ["1", "2", "3"])
        XCTAssertFalse(PresetToolbarService.removeUnresolvable(&buttons, service))
    }

    // MARK: Icons and autocomplete

    func testPresetIconCatalogResolution() {
        XCTAssertEqual(PresetIconCatalog.resolve(icon: nil, name: "Soccer"), "Trophy")
        XCTAssertEqual(PresetIconCatalog.resolve(icon: nil, name: "Stadium"), "Trophy")
        XCTAssertEqual(PresetIconCatalog.resolve(icon: "presets/landmark/works.svg", name: "Man Made"), "Factory")
        XCTAssertEqual(PresetIconCatalog.resolve(icon: "presets/landmark/windmill.svg", name: "Windmill"), "Wind")
        XCTAssertEqual(PresetIconCatalog.resolve(icon: "presets/landmark/lighthouse.svg", name: "Lighthouse"), "Lamp")
        XCTAssertEqual(PresetIconCatalog.resolve(icon: "presets/tower/water_tower.svg", name: "Water Tower"), "TowerControl")
        XCTAssertEqual(PresetIconCatalog.resolve(icon: "presets/leisure/playground.svg", name: "Playground"), "Play")
        XCTAssertEqual(PresetIconCatalog.resolve(icon: "presets/emergency/fire_station.svg", name: "Fire Station"), "Siren")
        XCTAssertEqual(PresetIconCatalog.resolve(icon: "presets/power/power.svg", name: "Power"), "Zap")
        XCTAssertEqual(PresetIconCatalog.resolve(icon: "presets/transport/way/way_primary.svg", name: "Primary"), "Route")
        XCTAssertEqual(PresetIconCatalog.resolve(icon: "presets/nautical/ferry.svg", name: "Ferry Terminal"), "Ship")
        XCTAssertEqual(PresetIconCatalog.resolve(icon: "presets/transport/railway/rail.svg", name: "Transport"), "TrainFront")
        XCTAssertEqual(PresetIconCatalog.resolve(icon: nil, name: "Unknown thing"), "Tags")
        XCTAssertNil(PresetIconCatalog.resolve(icon: nil, name: nil))
        XCTAssertEqual(PresetIconCatalog.assetName(forKind: "Building2"), "building-2")
        XCTAssertEqual(PresetIconCatalog.assetName(forKind: "TowerControl"), "tower-control")
        // Every resolved kind has a bundled icon asset.
        let names = ["Ship", "Trophy", "Wind", "Lamp", "TowerControl", "Factory", "Zap", "Siren", "HeartPulse", "Recycle", "Droplets", "Info", "Binoculars", "TentTree", "Armchair", "Play", "Route", "Bike", "Footprints", "Building2", "Mail", "MapPin", "Waves", "TreePine", "ShoppingBag", "Utensils", "GraduationCap", "SquareParking", "TrainFront", "BusFront", "Church", "Building", "Hammer", "Sprout", "CircleDot", "Tags"]
        for name in names {
            let asset = PresetIconCatalog.assetName(forKind: name)
            let url = AppInfo.resourceDirectory("Icons")?.appendingPathComponent("\(asset).svg")
            XCTAssertNotNil(url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }, "Missing icon asset \(asset).svg for \(name)")
        }
    }

    func testAutocompleteServiceRanking() {
        let surface = TagPresetField(key: "surface", label: "Surface", kind: .choice, importance: .optional, choices: [
            TagPresetChoice(value: "asphalt", label: "Asphalt"), TagPresetChoice(value: "gravel", label: "Gravel"),
        ])
        let oneway = TagPresetField(key: "oneway", label: "One-way", kind: .checkbox)
        let name = TagPresetField(key: "name", label: "Name", kind: .text, importance: .recommended)
        let road = TagPreset(id: "p1", name: "Road", category: .road, geometries: .line, tags: ["highway": "residential"], fields: [name, oneway, surface], searchTerms: [])
        let building = TagPreset(id: "p2", name: "Building", category: .building, geometries: .area, tags: ["building": "yes"], fields: [], searchTerms: [])
        let service = TagAutocompleteService(presets: [road, building])
        let f1 = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 0, latitude: 0)]], attributes: ["width": "3", "maxweight": "5"])
        let f2 = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 0, latitude: 0)]], attributes: ["zzz": "1", "highway": "residential"])
        XCTAssertEqual(service.suggestKeys(prefix: "w", documentFeatures: [f1]), ["width", "maxweight", "highway", "oneway"])
        XCTAssertEqual(service.suggestKeys(prefix: "", documentFeatures: [f2]), ["highway", "zzz", "building", "name", "oneway", "surface"])
        XCTAssertEqual(service.suggestKeys(prefix: "HIGH", documentFeatures: [f1, f2]), ["highway"])
        XCTAssertEqual(service.suggestKeys(prefix: "w", documentFeatures: [f1], limit: 2), ["width", "maxweight"])
        XCTAssertEqual(service.suggestKeys(prefix: "w", documentFeatures: [f1, f2], limit: 0), [])
        XCTAssertEqual(service.suggestValues(key: "highway", prefix: "res", documentFeatures: [f1, f2]), ["residential"])
        XCTAssertEqual(service.suggestValues(key: "surface", prefix: "", documentFeatures: []), ["asphalt", "gravel"])
        XCTAssertEqual(service.suggestValues(key: "oneway", prefix: "", documentFeatures: []), ["no", "yes"])
        XCTAssertEqual(service.suggestValues(key: "unknown_key", prefix: "", documentFeatures: []), [])
        XCTAssertEqual(service.suggestValues(key: "", prefix: "", documentFeatures: []), [])
        // The built-in catalog suggests residential for highway and its surface choices.
        let builtIn = TagAutocompleteService(presets: TagPresetCatalog.all)
        XCTAssertEqual(builtIn.suggestValues(key: "highway", prefix: "res", documentFeatures: []), ["residential"])
        XCTAssertEqual(builtIn.suggestValues(key: "surface", prefix: "as", documentFeatures: []), ["asphalt"])
        XCTAssertEqual(builtIn.suggestValues(key: "shelter", prefix: "", documentFeatures: []), ["no", "yes"])
    }

    // MARK: Patch command

    func testPatchFeaturesAttributesCommandAppliesAndUndoes() {
        let document = MapDocument()
        let layer = document.activeDataLayerOrFirst
        let f1 = MapFeature(geometryType: .polygon, parts: [[GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 1, latitude: 0), GeoPoint(longitude: 0, latitude: 1)]], attributes: ["highway": "residential"])
        let f2 = MapFeature(geometryType: .polygon, parts: [[GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 1, latitude: 0), GeoPoint(longitude: 0, latitude: 1)]], attributes: ["building": "yes"])
        layer.features = [f1, f2]
        let stack = EditCommandStack()
        let command = PatchFeaturesAttributesCommand(features: [f1, f2], patch: ["building": "yes", " ": "ignored", "name": "Test"])
        XCTAssertTrue(command.canExecute(in: document))
        XCTAssertTrue(stack.execute(command, in: document))
        XCTAssertEqual(f1.attributes["highway"], "residential")
        XCTAssertEqual(f1.attributes["building"], "yes")
        XCTAssertEqual(f1.attributes["name"], "Test")
        XCTAssertEqual(f2.attributes["building"], "yes")
        XCTAssertEqual(f2.attributes["name"], "Test")
        XCTAssertTrue(layer.isDirty)
        XCTAssertEqual(stack.historyEntries.map { $0.title }, ["Update feature tags"])
        XCTAssertTrue(stack.undo(in: document))
        XCTAssertEqual(f1.attributes, ["highway": "residential"])
        XCTAssertEqual(f2.attributes, ["building": "yes"])
        XCTAssertFalse(layer.isDirty)
    }

    func testPatchCommandDeclinesWhenNothingChanges() {
        let document = MapDocument()
        let layer = document.activeDataLayerOrFirst
        let feature = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 0, latitude: 0)]], attributes: ["amenity": "cafe"])
        layer.features = [feature]
        let stack = EditCommandStack()
        let command = PatchFeaturesAttributesCommand(features: [feature], patch: ["amenity": "cafe"])
        XCTAssertFalse(stack.execute(command, in: document))
        XCTAssertTrue(stack.historyEntries.isEmpty)
        XCTAssertFalse(layer.isDirty)
    }

    func testPatchCommandNilValueRemovesKey() {
        let document = MapDocument()
        let layer = document.activeDataLayerOrFirst
        let feature = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 0, latitude: 0)]], attributes: ["amenity": "cafe", "name": "X"])
        layer.features = [feature]
        let stack = EditCommandStack()
        let command = PatchFeaturesAttributesCommand(features: [feature], patch: ["name": nil, "operator": "Y"])
        XCTAssertTrue(stack.execute(command, in: document))
        XCTAssertNil(feature.attributes["name"])
        XCTAssertEqual(feature.attributes["operator"], "Y")
        XCTAssertTrue(stack.undo(in: document))
        XCTAssertEqual(feature.attributes, ["amenity": "cafe", "name": "X"])
    }
}

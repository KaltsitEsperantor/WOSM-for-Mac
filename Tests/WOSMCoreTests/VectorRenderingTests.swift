import XCTest
@testable import WOSMCore

final class VectorRenderingTests: XCTestCase {
    private func feature(_ geometry: MapGeometryType, _ attributes: [String: String]) -> MapFeature {
        let parts: [[GeoPoint]]
        switch geometry {
        case .point:
            parts = [[GeoPoint(longitude: 0, latitude: 0)]]
        case .lineString:
            parts = [[GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 1, latitude: 1)]]
        case .polygon:
            parts = [[GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 1, latitude: 0), GeoPoint(longitude: 1, latitude: 1), GeoPoint(longitude: 0, latitude: 0)]]
        }
        return MapFeature(geometryType: geometry, parts: parts, attributes: attributes)
    }

    func testLineModifiersFollowOriginalRules() {
        XCTAssertTrue(VectorFeatureStyler.modifiers(for: feature(.lineString, ["highway": "residential", "bridge": "yes"])).contains(.bridge))
        XCTAssertTrue(VectorFeatureStyler.modifiers(for: feature(.lineString, ["highway": "residential", "tunnel": "culvert"])).contains(.tunnel))
        XCTAssertTrue(VectorFeatureStyler.modifiers(for: feature(.lineString, ["highway": "residential", "ford": "yes"])).contains(.ford))
        XCTAssertTrue(VectorFeatureStyler.modifiers(for: feature(.lineString, ["highway": "residential", "embankment": "1"])).contains(.embankment))
        XCTAssertTrue(VectorFeatureStyler.modifiers(for: feature(.lineString, ["highway": "residential", "man_made": "embankment"])).contains(.embankment))
        XCTAssertTrue(VectorFeatureStyler.modifiers(for: feature(.lineString, ["highway": "residential", "cutting": "yes"])).contains(.cutting))
        XCTAssertTrue(VectorFeatureStyler.modifiers(for: feature(.lineString, ["highway": "residential", "man_made": "cutting"])).contains(.cutting))
        XCTAssertTrue(VectorFeatureStyler.modifiers(for: feature(.lineString, ["highway": "residential", "bridge": "no", "tunnel": "false", "ford": "0", "embankment": "  "])).isEmpty)
        XCTAssertTrue(VectorFeatureStyler.modifiers(for: feature(.point, ["bridge": "yes"])).isEmpty)
    }

    func testLineGeometryClassificationOrder() {
        // Polygon with highway and area=yes is a built area; without area=yes it is drawn as a road line.
        let plaza = VectorFeatureStyler.paint(for: feature(.polygon, ["highway": "pedestrian", "area": "yes"]), dark: false)
        XCTAssertEqual(plaza.kind, .builtArea)
        XCTAssertEqual(plaza.renderMode, .area)
        let loop = VectorFeatureStyler.paint(for: feature(.polygon, ["highway": "residential"]), dark: false)
        XCTAssertEqual(loop.kind, .residentialRoad)
        XCTAssertEqual(loop.renderMode, .line)
        // A LineString with area=yes and no highway is not turned into an area.
        let line = VectorFeatureStyler.paint(for: feature(.lineString, ["area": "yes"]), dark: false)
        XCTAssertEqual(line.kind, .genericLine)
        XCTAssertEqual(line.renderMode, .line)
        // Area classifier wins over highway on polygons.
        let park = VectorFeatureStyler.paint(for: feature(.polygon, ["leisure": "park", "highway": "footway"]), dark: false)
        XCTAssertEqual(park.kind, .park)
        // Waterway, active railway, boundary, generic.
        XCTAssertEqual(VectorFeatureStyler.classify(feature(.lineString, ["waterway": "river"])), .waterway)
        XCTAssertEqual(VectorFeatureStyler.classify(feature(.lineString, ["railway": "rail"])), .rail)
        XCTAssertEqual(VectorFeatureStyler.classify(feature(.lineString, ["railway": "abandoned"])), .genericLine)
        XCTAssertEqual(VectorFeatureStyler.classify(feature(.lineString, ["boundary": "administrative"])), .boundary)
        XCTAssertEqual(VectorFeatureStyler.classify(feature(.lineString, ["name": "x"])), .genericLine)
        XCTAssertEqual(VectorFeatureStyler.classify(feature(.polygon, ["name": "x"])), .genericArea)
    }

    func testPointClassificationAndRenderMode() {
        let cases: [([String: String], VectorStyleKind)] = [
            (["place": "village"], .place),
            (["amenity": "restaurant"], .foodPoint),
            (["amenity": "bench"], .poi),
            (["amenity": "library"], .educationPoint),
            (["amenity": "fuel"], .fuelPoint),
            (["amenity": "bank"], .bankPoint),
            (["amenity": "toilets"], .toiletPoint),
            (["amenity": "police"], .safetyPoint),
            (["amenity": "post_box"], .postPoint),
            (["amenity": "unknown"], .poi),
            (["healthcare": "clinic"], .medicalPoint),
            (["emergency": "defibrillator"], .medicalPoint),
            (["emergency": "phone"], .safetyPoint),
            (["shop": "bakery"], .shopPoint),
            (["tourism": "hotel"], .hotelPoint),
            (["tourism": "museum"], .tourismPoint),
            (["highway": "bus_stop"], .transitPoint),
            (["railway": "station"], .transitPoint),
            (["aeroway": "gate"], .transitPoint),
            (["aerialway": "station"], .transitPoint),
            (["leisure": "stadium"], .tourismPoint),
            (["historic": "castle"], .tourismPoint),
            (["office": "government"], .bankPoint),
            (["office": "it"], .poi),
            (["craft": "carpenter"], .poi),
            (["natural": "peak"], .tourismPoint),
            (["waterway": "waterfall"], .tourismPoint),
            (["power": "tower"], .poi),
            (["barrier": "gate"], .poi),
            (["man_made": "tower"], .poi),
            (["building": "yes"], .poi),
            (["military": "bunker"], .safetyPoint),
            (["seamark:type": "buoy"], .tourismPoint),
            (["entrance": "yes"], .poi),
            (["name": "something"], .genericPoint),
        ]
        for (attributes, expected) in cases {
            let paint = VectorFeatureStyler.paint(for: feature(.point, attributes), dark: false)
            XCTAssertEqual(paint.kind, expected, "unexpected kind for \(attributes)")
            XCTAssertEqual(paint.renderMode, .point)
            XCTAssertTrue(paint.modifiers.isEmpty)
        }
    }

    func testPaletteValuesMatchThemeDefaults() {
        let building = VectorRenderPalette.paint(for: .building, dark: false)
        XCTAssertEqual(building.fillOpacity, 0.28)
        XCTAssertEqual(building.strokeWidth, 2.4)
        let water = VectorRenderPalette.paint(for: .water, dark: false)
        XCTAssertEqual(water.fillOpacity, 0.38)
        XCTAssertEqual(water.strokeWidth, 1.3)
        let rail = VectorRenderPalette.paint(for: .rail, dark: false)
        XCTAssertEqual(rail.casingWidth, 3.2)
        XCTAssertEqual(rail.dash, [8, 3])
        let path = VectorRenderPalette.paint(for: .path, dark: true)
        XCTAssertEqual(path.dash, [4, 3])
        let motorway = VectorRenderPalette.paint(for: .motorway, dark: false)
        XCTAssertEqual(motorway.dash, nil)
        XCTAssertGreaterThan(motorway.casingWidth, motorway.strokeWidth)
        XCTAssertEqual(VectorRenderPalette.downloadedAreaColor, RGBAColor(hex: "#F08A24"))
        XCTAssertEqual(VectorRenderPalette.buildingStrokeColor(dark: false), RGBAColor(hex: "#B5A99F"))
        XCTAssertEqual(VectorRenderPalette.buildingStrokeColor(dark: true), RGBAColor(hex: "#B08A62"))
        XCTAssertEqual(VectorRenderPalette.waterwayStrokeColor(dark: false), RGBAColor(hex: "#5BA7C8"))
        XCTAssertEqual(VectorRenderPalette.waterwayStrokeColor(dark: true), RGBAColor(hex: "#66C2FF"))
        XCTAssertEqual(VectorRenderPalette.renderMode(for: .genericArea), .area)
        XCTAssertEqual(VectorRenderPalette.renderMode(for: .motorway), .line)
        XCTAssertEqual(VectorRenderPalette.renderMode(for: .place), .point)
    }
}

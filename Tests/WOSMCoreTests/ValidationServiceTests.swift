import XCTest
@testable import WOSMCore

final class ValidationServiceTests: XCTestCase {
    func testFlagsUntaggedDuplicateUnclosedAndDegenerateFeatures() {
        let document = MapDocument()
        let untagged = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 1, latitude: 2)]])
        let duplicate = MapFeature(geometryType: .lineString, parts: [[GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 1, latitude: 0)]], attributes: ["highway": "path"])
        let unclosed = MapFeature(geometryType: .polygon, parts: [[GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 1, latitude: 0), GeoPoint(longitude: 1, latitude: 1)]], attributes: ["building": "yes"])
        let degenerate = MapFeature(geometryType: .polygon, parts: [[GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 1, latitude: 0), GeoPoint(longitude: 0, latitude: 0)]], attributes: ["building": "yes"])
        let invalid = MapFeature(geometryType: .point, parts: [[GeoPoint(longitude: 200, latitude: 0)]], attributes: ["name": "bad"])
        let empty = MapFeature(geometryType: .lineString, parts: [], attributes: ["name": "empty"])
        document.features = [untagged, duplicate, unclosed, degenerate, invalid, empty]
        let issues = ValidationService.validate(document: document)
        func has(_ rule: String, _ feature: MapFeature) -> Bool {
            issues.contains { $0.ruleId == rule && $0.target.id == feature.id }
        }
        XCTAssertTrue(has(ValidationService.untaggedRuleId, untagged))
        XCTAssertTrue(has(ValidationService.duplicatePointsRuleId, duplicate))
        XCTAssertTrue(has(ValidationService.unclosedPolygonRuleId, unclosed))
        XCTAssertTrue(has(ValidationService.degeneratePolygonRuleId, degenerate))
        XCTAssertTrue(has(ValidationService.invalidCoordinateRuleId, invalid))
        XCTAssertTrue(has(ValidationService.emptyGeometryRuleId, empty))
        // A closed ring with three distinct vertices is valid.
        let good = MapFeature(geometryType: .polygon, parts: [[GeoPoint(longitude: 0, latitude: 0), GeoPoint(longitude: 1, latitude: 0), GeoPoint(longitude: 1, latitude: 1), GeoPoint(longitude: 0, latitude: 0)]], attributes: ["building": "yes"])
        document.features = [good]
        XCTAssertTrue(ValidationService.validate(document: document).isEmpty)
    }
}

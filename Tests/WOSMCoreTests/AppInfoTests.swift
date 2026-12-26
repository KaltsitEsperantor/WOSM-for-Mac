import XCTest
@testable import WOSMCore

final class AppInfoTests: XCTestCase {
    func testResourcesAreBundled() {
        XCTAssertNotNil(AppInfo.resourceDirectory("Assets"))
        XCTAssertNotNil(AppInfo.resourceDirectory("Localization"))
        XCTAssertNotNil(AppInfo.resourceDirectory("Themes"))
    }
}

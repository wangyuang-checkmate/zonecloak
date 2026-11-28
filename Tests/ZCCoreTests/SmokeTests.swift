import XCTest
@testable import ZCCore

final class SmokeTests: XCTestCase {
    func testPackageBuilds() {
        let config = Config(manualZone: "Asia/Tokyo")
        XCTAssertEqual(config.schemaVersion, Config.currentSchema)
    }
}

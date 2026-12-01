import XCTest
@testable import ZCCore

/// The exit state carries a zone; nothing that may reach a log shows it.
final class ExitStateTests: XCTestCase {
    func testAConfirmedExitNeverPrintsItsZone() {
        let state = ExitState.confirmed("Asia/Tokyo")
        XCTAssertEqual(String(describing: state), "confirmed")
        XCTAssertEqual("\(state)", "confirmed")
        var dumped = ""
        dump(state, to: &dumped)
        XCTAssertFalse(dumped.contains("Tokyo"), dumped)
        XCTAssertFalse(String(reflecting: [state]).contains("Tokyo"))
        XCTAssertEqual(ExitState.unconfirmed.description, "unconfirmed")
    }
}

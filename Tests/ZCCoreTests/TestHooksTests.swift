import Foundation
import XCTest
@testable import ZCCore

final class TestHooksTests: XCTestCase {
    private let marker = "/Library/Application Support/dev.lumen.helper.pub/test-hooks"
    private let folder = "/Library/Application Support/dev.lumen.helper.pub"

    private func item(_ type: FileAttributeType, owner: UInt, mode: Int) -> [FileAttributeKey: Any] {
        [.type: type, .ownerAccountID: NSNumber(value: owner), .posixPermissions: NSNumber(value: mode)]
    }

    private func enabled(_ table: [String: [FileAttributeKey: Any]]) -> Bool {
        TestHooks.enabled(marker: marker) { table[$0] }
    }

    func testRootsMarkerInRootsFolderSwitchesTheHooksOn() {
        XCTAssertEqual(TestHooks.marker, marker)
        XCTAssertTrue(enabled([marker: item(.typeRegular, owner: 0, mode: 0o644), folder: item(.typeDirectory, owner: 0, mode: 0o755)]))
    }

    func testAnythingElseLeavesThemOff() {
        let good = item(.typeDirectory, owner: 0, mode: 0o755)
        XCTAssertFalse(enabled([folder: good]), "no marker")
        XCTAssertFalse(enabled([marker: item(.typeRegular, owner: 501, mode: 0o644), folder: good]), "the user's file")
        XCTAssertFalse(enabled([marker: item(.typeSymbolicLink, owner: 0, mode: 0o755), folder: good]), "a link, which anyone can make")
        XCTAssertFalse(enabled([marker: item(.typeDirectory, owner: 0, mode: 0o755), folder: good]), "a folder")
        XCTAssertFalse(enabled([marker: item(.typeRegular, owner: 0, mode: 0o644), folder: item(.typeDirectory, owner: 501, mode: 0o755)]),
                       "a folder the user owns")
        XCTAssertFalse(enabled([marker: item(.typeRegular, owner: 0, mode: 0o644), folder: item(.typeDirectory, owner: 0, mode: 0o777)]),
                       "a folder anyone may write")
        XCTAssertFalse(enabled([marker: item(.typeRegular, owner: 0, mode: 0o644), folder: item(.typeSymbolicLink, owner: 0, mode: 0o755)]),
                       "a folder that is a link")
        XCTAssertFalse(enabled([marker: item(.typeRegular, owner: 0, mode: 0o644)]), "no folder")
    }

    /// On this machine nothing is there: the default reading says off.
    func testTheRealPathIsOffWhereNothingIsInstalled() {
        XCTAssertFalse(TestHooks.enabled(marker: "/nonexistent/zonecloak/test-hooks"))
    }
}

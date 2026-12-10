import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6 §4: what the helper takes back when it stops, so that an older helper (which keeps 0.4.6's
/// record items but never acts on them) does not inherit changes it cannot undo.
final class StopTakeBackTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let digest = String(repeating: "a", count: 64)

    private func marker(_ text: String) throws -> UpdateMarker {
        try XCTUnwrap(UpdateMarker(version: XCTUnwrap(ReleaseVersion(text)), zipSHA256: digest, startedAt: t0))
    }

    func testEveryStopFlushesTheTunnelGuard() throws {
        for willShutdown in [true, false, nil] as [Bool?] {
            for marker in [nil, try marker("0.4.6"), try marker("0.4.5")] {
                XCTAssertTrue(StopTakeBack.items(marker: marker, willShutdown: willShutdown).contains(.tunnelGuard))
            }
        }
    }

    func testAnUpdateToAHelperThatKnowsThemKeepsTheRest() throws {
        for version in ["0.4.6", "0.4.7", "1.0.0"] {
            XCTAssertEqual(StopTakeBack.items(marker: try marker(version), willShutdown: false), [.tunnelGuard], version)
        }
    }

    func testAShutdownKeepsTheRestAndWiFiDoesNotComeBackAtBoot() {
        XCTAssertEqual(StopTakeBack.items(marker: nil, willShutdown: true), [.tunnelGuard])
        XCTAssertFalse(StopTakeBack.items(marker: nil, willShutdown: true).contains(.wifiPower))
    }

    func testABootoutTakesBackThe046OnlyChanges() throws {
        // Round 8: neither the SMB names nor the Chrome country reset (`StopTakeBack`'s header).
        let all: Set<StopTakeBackItem> = [.tunnelGuard, .wifiPower, .browserPolicies]
        XCTAssertEqual(Set(StopTakeBackItem.allCases), all)
        // A downgrade by the old installer, the old uninstaller, a bootout by hand, or a shutdown
        // whose flag read 0 [需核实]: everything a stop takes back.
        XCTAssertEqual(StopTakeBack.items(marker: nil, willShutdown: false), all)
        XCTAssertEqual(StopTakeBack.items(marker: nil, willShutdown: nil), all, "not read: the safe side for an older helper")
        XCTAssertEqual(StopTakeBack.items(marker: try marker("0.4.5"), willShutdown: false), all)
        XCTAssertEqual(StopTakeBack.fix(for: .wifiPower), .wifiOffWhileProtected)
        XCTAssertEqual(StopTakeBack.fix(for: .browserPolicies), .browserWebRTCPolicy)
        XCTAssertEqual(StopTakeBack.fix(for: .tunnelGuard), .tunnelOutsideBlocked)
    }

    func testTheShutdownFlagIsRead() {
        XCTAssertEqual(StopTakeBack.willShutdown(sysctl: "kern.willshutdown: 1\n"), true)
        XCTAssertEqual(StopTakeBack.willShutdown(sysctl: "0"), false)
        XCTAssertNil(StopTakeBack.willShutdown(sysctl: "sysctl: unknown oid 'kern.willshutdown'"))
        XCTAssertNil(StopTakeBack.willShutdown(sysctl: ""))
    }

    func testWhatWasTakenBackOrIsTheUsersLeavesTheRecord() {
        var restore = FixRestore()
        restore.forget = [.wifiPower(interface: "en1")]
        restore.conflicts = [FixConflict(fix: .wifiOffWhileProtected, target: .wifiPower(interface: "en2"), ours: .flag(false),
                                         found: .flag(true))]
        restore.unreadable = [.wifiPower(interface: "en3")]
        // Put back, or changed by the user (theirs now): dropped. Not readable: kept, tried again.
        XCTAssertEqual(StopTakeBack.forgettable(restore), [.wifiPower(interface: "en1"), .wifiPower(interface: "en2")])
    }
}

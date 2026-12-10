import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6, round 8 of the pre-release review: the stop's take-back no longer undoes the Chrome
/// reset or the SMB names (D1, D2), a choice an older helper made since is honoured (D3), Chrome's
/// country entry goes once every key is back whether Chrome runs or not (D4), the stop's wait for
/// the fixes' write lock (D5), and the browser policies the shell cannot write are named (D6).
final class Review046R8Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let digest = String(repeating: "a", count: 64)

    // MARK: D1, D2: what a bootout takes back

    func testABootoutTakesBackWiFiAndTheBrowserPoliciesOnly() throws {
        let bootout = Set(StopTakeBack.items(marker: nil, willShutdown: false).map(\.rawValue))
        XCTAssertEqual(bootout, ["tunnelGuard", "wifiPower", "browserPolicies"])
        XCTAssertEqual(Set(StopTakeBack.items(marker: nil, willShutdown: nil).map(\.rawValue)), bootout)
        let old = try XCTUnwrap(UpdateMarker(version: XCTUnwrap(ReleaseVersion("0.4.5")), zipSHA256: digest, startedAt: t0))
        XCTAssertEqual(Set(StopTakeBack.items(marker: old, willShutdown: false).map(\.rawValue)), bootout)
        // Neither the reset nor the SMB names are an item a stop knows at all.
        XCTAssertEqual(Set(StopTakeBackItem.allCases.map(\.rawValue)), bootout)
    }

    /// L1-1: a reset with Chrome closed, then a stop that is no downgrade (a reinstall, a
    /// kickstart): nothing at a later start would remove the keys again, so the stop leaves them.
    func testAChromeResetSurvivesEveryStop() {
        let found: [String: ChromeCountryValue] = ["variations_country": .code("jp"),
                                                   "variations_permanent_consistency_country": .consistency(version: "131.0.1", code: "jp")]
        var originals = HelperOriginals()
        originals.browserCountry = ChromeCountryReset.entryBeforeRemove(existing: nil, found: found, at: t0)
        for willShutdown in [true, false, nil] as [Bool?] {
            let items = StopTakeBack.items(marker: nil, willShutdown: willShutdown)
            XCTAssertFalse(items.map(\.rawValue).contains("browserCountry"))
        }
        // The entry stays on record for a restore-all or an uninstall of 0.4.6.
        XCTAssertNotNil(originals.browserCountry)
    }

    /// L2-1: with the generic computer name standing (0.4.5 keeps it after a downgrade), the
    /// person's NetBIOS name and description must not come back beside it: no stop takes the SMB
    /// keys back, and their entries stay on record.
    func testNoStopPutsThePersonsSMBNamesBackBesideTheGenericName() {
        var originals = HelperOriginals()
        originals.computerName = .init(value: "John's MacBook Pro", at: t0)
        originals.smbNetBIOSName = .init(value: "JOHNS-MBP", at: t0)
        originals.smbServerDescription = .init(value: "John's MacBook Pro", at: t0)
        for willShutdown in [true, false, nil] as [Bool?] {
            let items = StopTakeBack.items(marker: nil, willShutdown: willShutdown)
            XCTAssertFalse(items.map(\.rawValue).contains("smbNames"))
            XCTAssertFalse(items.compactMap(StopTakeBack.fix(for:)).contains(.genericComputerName))
        }
        XCTAssertNotNil(originals.smbNetBIOSName)
        XCTAssertNotNil(originals.smbServerDescription)
    }

    // MARK: D3: a choice an older helper made since

    /// The file as 0.4.5's `setWanted` writes it back: the fixes it knows as chosen, the names it
    /// does not know and their statuses as read, the fields it does not know verbatim.
    private func through045(_ data: Data, choosing chosen: [String]) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        func known045(_ name: String) -> Bool {
            guard let fix = FixID(rawValue: name) else { return false }
            return FixVersions.firstVersion(fix) <= (0, 4, 5)
        }
        let wanted = try XCTUnwrap(object["wanted"] as? [String])
        let unknown = wanted.filter { !known045($0) }
        let order = FixID.allCases.map(\.rawValue).filter { known045($0) && chosen.contains($0) }
        object["wanted"] = order + unknown
        let status = try XCTUnwrap(object["status"] as? [String: String])
        object["status"] = status.filter { !known045($0.key) || chosen.contains($0.key) }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private var state046: HelperFixState {
        var state = HelperFixState.initial
        state.setWanted(state.wanted + [.tunnelOutsideBlocked, .wifiOffWhileProtected, .browserWebRTCPolicy])
        state.status[.wifiOffWhileProtected] = .applied
        state.status[.browserWebRTCPolicy] = .applied
        state.status[.tunnelOutsideBlocked] = .pending
        state.status[.genericComputerName] = .applied
        return state
    }

    /// L2-2: restore-all in 0.4.5, then an update to 0.4.6 again: nothing of 0.4.6's is wanted.
    func testRestoreAllIn045KeepsNo046FixWanted() throws {
        let written = try JSONEncoder().encode(state046)
        let back = try JSONDecoder().decode(HelperFixState.self, from: through045(written, choosing: []))
        XCTAssertEqual(back.wanted, [], "fixes the user restored in 0.4.5 are wanted again by 0.4.6")
        XCTAssertFalse(back.report.values.contains(.applied), "stale 'applied' statuses survive the restore")
    }

    /// The JSON exactly as the reviewer's 0.4.5 build wrote it (its own fields, then the field of
    /// 0.4.6's it kept).
    func testTheFileAs045WroteItAfterRestoreAll() throws {
        let names = state046.wanted.map(\.rawValue)
        let field = try String(decoding: JSONSerialization.data(withJSONObject: names), as: UTF8.self)
        let text = #"{"cityKeysReturned":false,"locationNeverTook":false,"locationRestartOwed":false,"#
            + #""status":{"browserWebRTCPolicy":"applied","tunnelOutsideBlocked":"pending","wifiOffWhileProtected":"applied"},"#
            + #""wanted":["tunnelOutsideBlocked","wifiOffWhileProtected","browserWebRTCPolicy"],"wantedAsWritten":"# + field + "}"
        let back = try JSONDecoder().decode(HelperFixState.self, from: Data(text.utf8))
        XCTAssertEqual(back.wanted, [])
        XCTAssertTrue(back.report.values.allSatisfy { $0 == .notWanted })
    }

    /// 0.4.5 chose otherwise (one fix turned off): its choice stands, and 0.4.6's own fixes are
    /// not wanted again.
    func testAnyChoiceIn045Drops046sFixes() throws {
        let written = try JSONEncoder().encode(state046)
        let chosen = HelperFixes.defaultFixes.filter { $0 != .ipv6OffOnPhysical }.map(\.rawValue)
        let back = try JSONDecoder().decode(HelperFixState.self, from: through045(written, choosing: chosen))
        XCTAssertEqual(back.wanted.map(\.rawValue), FixID.allCases.map(\.rawValue).filter(chosen.contains))
        XCTAssertEqual(back.status[.genericComputerName], .applied, "a fix 0.4.5 knows keeps its status")
        for fix in [FixID.tunnelOutsideBlocked, .wifiOffWhileProtected, .browserWebRTCPolicy] {
            XCTAssertFalse(back.isWanted(fix))
            XCTAssertNil(back.status[fix])
        }
    }

    /// A plain downgrade stop and 0.4.5 writing the file without a new choice: everything stays
    /// wanted (the documented "the fixes stay wanted").
    func testNoNewChoiceKeepsEverything() throws {
        let state = state046
        let written = try JSONEncoder().encode(state)
        let chosen = state.wanted.map(\.rawValue)
        let back = try JSONDecoder().decode(HelperFixState.self, from: through045(written, choosing: chosen))
        XCTAssertEqual(back.wanted, state.wanted)
        XCTAssertEqual(back.status, state.status)
        // And 0.4.6's own round trip.
        XCTAssertEqual(try JSONDecoder().decode(HelperFixState.self, from: written), state)
    }

    /// A file without the field (0.4.5's own, or written before it): read as before.
    func testAFileWithoutTheFieldIsReadAsBefore() throws {
        let text = #"{"wanted":["genericComputerName","wifiOffWhileProtected"],"status":{"wifiOffWhileProtected":"applied"}}"#
        let back = try JSONDecoder().decode(HelperFixState.self, from: Data(text.utf8))
        XCTAssertEqual(back.wanted, [.genericComputerName, .wifiOffWhileProtected])
        XCTAssertEqual(back.status[.wifiOffWhileProtected], .applied)
        // Not a list of names: as if absent.
        let odd = #"{"wanted":["wifiOffWhileProtected"],"wantedAsWritten":7}"#
        XCTAssertEqual(try JSONDecoder().decode(HelperFixState.self, from: Data(odd.utf8)).wanted, [.wifiOffWhileProtected])
    }

    /// A later helper's file: its own names, which this version does not know, are in the field as
    /// in the list, in any order. Nothing is dropped, and they are written back as read.
    func testALaterHelpersFileIsNoOlderChoice() throws {
        let text = #"{"wanted":["genericComputerName","wifiOffWhileProtected","fixOf047"],"status":{"fixOf047":"applied"},"#
            + #""wantedAsWritten":["fixOf047","wifiOffWhileProtected","genericComputerName"]}"#
        let back = try JSONDecoder().decode(HelperFixState.self, from: Data(text.utf8))
        XCTAssertEqual(back.wanted, [.genericComputerName, .wifiOffWhileProtected])
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(back)) as? [String: Any])
        XCTAssertEqual(again["wanted"] as? [String], ["genericComputerName", "wifiOffWhileProtected", "fixOf047"])
        XCTAssertEqual(Set(try XCTUnwrap(again["wantedAsWritten"] as? [String])), ["genericComputerName", "wifiOffWhileProtected", "fixOf047"])
    }

    /// Verification of round 8: a name this version does not know is newer than 0.4.5 too, so an
    /// older helper's choice since drops it with its status; otherwise the next write makes both
    /// fields agree again and a later version turns it back on with a stale status.
    func testAnOlderChoiceAlsoDropsTheNamesThisVersionDoesNotKnow() throws {
        let text = #"{"wanted":["fixOf047"],"status":{"fixOf047":"applied"},"#
            + #""wantedAsWritten":["genericComputerName","wifiOffWhileProtected","fixOf047"]}"#
        let back = try JSONDecoder().decode(HelperFixState.self, from: Data(text.utf8))
        XCTAssertEqual(back.wanted, [])
        XCTAssertEqual(back.unknownWanted, [])
        XCTAssertEqual(back.unknownStatus, [:])
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(back)) as? [String: Any])
        XCTAssertEqual(again["wanted"] as? [String], [])
        XCTAssertEqual((again["status"] as? [String: Any])?.isEmpty, true)
    }

    // MARK: D4: Chrome's country while Chrome runs

    func testChromesCountryGoesOnceEveryKeyIsBackWhetherChromeRunsOrNot() {
        let entry = BrowserCountryEntry(values: ["variations_country": .code("jp"),
                                                 "variations_permanent_consistency_country": .consistency(version: "1.2", code: "jp")],
                                        at: t0)
        let again: [String: ChromeCountryValue] = ["variations_country": .code("de"),
                                                   "variations_permanent_consistency_country": .consistency(version: "2", code: "de")]
        for running in [true, false, nil] as [Bool?] {
            XCTAssertEqual(ChromeCountryReset.restore(entry: entry, current: again, chromeRunning: running), .nothingLeft)
            XCTAssertEqual(ChromeCountryReset.restore(entry: entry, current: nil, chromeRunning: running), .unreadable)
        }
        // A key to put back needs Chrome seen closed.
        XCTAssertEqual(ChromeCountryReset.restore(entry: entry, current: [:], chromeRunning: true), .chromeRunning)
        XCTAssertEqual(ChromeCountryReset.restore(entry: entry, current: [:], chromeRunning: nil), .chromeRunning)
        XCTAssertEqual(ChromeCountryReset.restore(entry: entry, current: ["variations_country": .code("de")], chromeRunning: false),
                       .putBack(["variations_permanent_consistency_country": .consistency(version: "1.2", code: "jp")]))
    }

    // MARK: D5: the fixes' write lock at the stop

    func testTheStopWaitsLongerThanAWriteUnderTheLockAndWithinItsBudget() {
        // A write under the lock ends, its kill included, before the stop stops waiting for it.
        XCTAssertLessThan(StopTakeBack.lockedWrite + ToolLimit.killGrace, StopTakeBack.stopLockWait)
        XCTAssertLessThan(StopTakeBack.stopLockWait, StopTakeBack.budget)
        XCTAssertGreaterThanOrEqual(StopTakeBack.lockedWrite, 2, "networksetup and defaults need their time")
        // Never past the stop's budget: what is left of it, at most `stopLockWait`.
        XCTAssertEqual(StopTakeBack.lockWait(start: 100, now: 100), StopTakeBack.stopLockWait)
        XCTAssertEqual(StopTakeBack.lockWait(start: 100, now: 100 + StopTakeBack.budget - 2), 2)
        XCTAssertNil(StopTakeBack.lockWait(start: 100, now: 100 + StopTakeBack.budget))
        XCTAssertNil(StopTakeBack.lockWait(start: 100, now: 100 + StopTakeBack.budget + 5))
        XCTAssertNil(StopTakeBack.lockWait(start: .nan, now: 100))
        XCTAssertNil(StopTakeBack.lockWait(start: 100, now: .infinity))
        // A clock set back is no more time than the budget's own wait.
        XCTAssertEqual(StopTakeBack.lockWait(start: 100, now: 50), StopTakeBack.stopLockWait)
    }

    /// L1-3 as ZCCore sees it: an entry is forgotten by a stop only once no write can still land
    /// (the lock taken); without it every entry stays on record.
    func testWithoutTheLockTheStopForgetsNothing() {
        var restore = FixRestore()
        restore.forget = [.wifiPower(interface: "en0")]
        XCTAssertEqual(StopTakeBack.forgettable(restore, locked: true), [.wifiPower(interface: "en0")])
        XCTAssertEqual(StopTakeBack.forgettable(restore, locked: false), [])
    }

    // MARK: D6: the policies the shell cannot write

    func testPoliciesThatAreNoStringsAreNamedForTheShellToReport() throws {
        var originals = HelperOriginals()
        let chrome = BrowserPolicyEntry(domain: "com.google.Chrome", key: "WebRtcIPHandling", original: nil,
                                        ours: .string("disable_non_proxied_udp"), at: t0)
        let fxSwitch = BrowserPolicyEntry(domain: "org.mozilla.firefox", key: "EnterprisePoliciesEnabled", original: nil,
                                          ours: .bool(true), at: t0)
        let pref: PlistValue = .dict(["Value": .bool(true), "Status": .string("locked")])
        let fxPrefs = BrowserPolicyEntry(domain: "org.mozilla.firefox", key: "Preferences", original: nil,
                                         ours: .dict(["media.peerconnection.ice.no_host": pref]), at: t0)
        originals.browserPolicies = [chrome, fxSwitch, fxPrefs]
        let lines = UndoList.lines(originals: originals, generic: nil, owner: 501)
        XCTAssertEqual(lines, [.defaultsUser(uid: 501, domain: "com.google.Chrome", key: "WebRtcIPHandling", original: nil,
                                             ours: ["disable_non_proxied_udp"]),
                               .defaultsUserManual(uid: 501, domain: "org.mozilla.firefox", key: "EnterprisePoliciesEnabled"),
                               .defaultsUserManual(uid: 501, domain: "org.mozilla.firefox", key: "Preferences")])
        let text = UndoList.render(originals: originals, generic: nil, owner: 501)
        func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }
        XCTAssertTrue(text.contains("defaults-user-manual\t501\t\(b64("org.mozilla.firefox"))\t\(b64("EnterprisePoliciesEnabled"))\n"), text)
        XCTAssertTrue(text.contains("defaults-user-manual\t501\t\(b64("org.mozilla.firefox"))\t\(b64("Preferences"))\n"), text)
        XCTAssertEqual(try UndoList.parse(text), UndoList.Parsed(lines: lines, unknown: 0))
        // A string policy whose original is no string: named too, never written.
        originals.browserPolicies = [chrome]
        originals.browserPolicies[0].original = .int(1)
        XCTAssertEqual(UndoList.lines(originals: originals, generic: nil, owner: 501),
                       [.defaultsUserManual(uid: 501, domain: "com.google.Chrome", key: "WebRtcIPHandling")])
        // No owner: nothing for a user's part.
        XCTAssertEqual(UndoList.lines(originals: originals, generic: nil, owner: nil), [])
    }

    func testAManualLineWithAnythingButIdentifiersIsLeftOut() throws {
        for bad in [UndoLine.defaultsUserManual(uid: 501, domain: "org.mozilla.firefox; rm", key: "K"),
                    .defaultsUserManual(uid: 501, domain: "org.mozilla.firefox", key: "K\tL"),
                    .defaultsUserManual(uid: 501, domain: "-x", key: "K"),
                    .defaultsUserManual(uid: 0, domain: "org.mozilla.firefox", key: "K"),
                    .defaultsUserManual(uid: -1, domain: "org.mozilla.firefox", key: "K")] {
            XCTAssertEqual(UndoList.render([bad]), "zonecloak-undo 1\n", "\(bad)")
        }
        let line = UndoLine.defaultsUserManual(uid: 501, domain: "org.mozilla.firefox", key: "Preferences")
        XCTAssertEqual(line.kind, "defaults-user-manual")
        XCTAssertEqual("\(line)", "undo line (defaults-user-manual)")
        // A field that is no base64 of an identifier is not the line.
        let wrong = "zonecloak-undo 1\ndefaults-user-manual\t501\torg.mozilla.firefox\tPreferences\n"
        XCTAssertEqual(try UndoList.parse(wrong), UndoList.Parsed(lines: [], unknown: 1))
    }
}

import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6 §2.1, reviewed: the tunnel guard's confirm-or-revoke insurance and when its rules are
/// taken back. Each test shows one way the guard could stand, or come back, when it must not.
final class TunnelGuardReviewTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let node4 = IPAddress("203.0.113.7")!
    private let token = "1234567890"

    private var entry: TunnelGuardEntry { TunnelGuardEntry(token: token, interfaces: ["en0"], nodes: [node4], at: t0) }

    private func reading(loaded: Bool) -> TunnelGuardReading {
        TunnelGuardReading(pfEnabled: true, loaded: TunnelGuardLoaded(interfaces: loaded ? ["en0"] : [], nodes: loaded ? [node4] : []),
                           tokens: loaded ? [token] : [], mainReachesAnchor: true)
    }

    private func input(tunnel: Bool? = true, loaded: Bool, entry: TunnelGuardEntry?, holding: Bool = false,
                       confirmation: TunnelGuardConfirmation = .notWaiting, laterVersion: Bool = false, stopping: Bool = false,
                       now: Timestamp) -> TunnelGuardInput {
        TunnelGuardInput(now: now, wanted: true, protectionEnabled: true, tunnelCarriesDefault: tunnel, interfaces: ["en0"], nodes: [node4],
                         dnsSafe: true, reading: reading(loaded: loaded), entry: entry, laterVersion: laterVersion, holding: holding, stopping: stopping,
                         confirmation: confirmation)
    }

    /// Spec §2.1: "3 failures → cannotOnThisMac". Once the status says the guard cannot work on
    /// this Mac, the helper must not keep loading the block every `hold` (each time up to
    /// `confirmWindow` of traffic dropped, or the tunnel cut, for nothing).
    func testThreeUnconfirmedAppliesStopTheGuard() {
        var memory = TunnelGuardMemory()
        var now = t0
        for _ in 0..<TunnelGuard.failuresBeforeCannot {
            TunnelGuard.noteApplied(&memory, now: now)
            now += TunnelGuard.confirmWindow
            XCTAssertEqual(TunnelGuard.confirmation(memory, exitConfirmedAt: nil, now: now), .failed)
            TunnelGuard.noteFailed(&memory, now: now)
            now += TunnelGuard.hold
        }
        let dayLater = now + 86_400
        XCTAssertTrue(TunnelGuard.holding(memory, now: dayLater), "held for good once it cannot work here")
        let decision = TunnelGuard.decide(input(loaded: false, entry: nil, holding: TunnelGuard.holding(memory, now: dayLater), now: dayLater))
        XCTAssertEqual(decision, .wait(.holding))
        XCTAssertEqual(TunnelGuard.status(decision, wanted: true, failures: memory.failures), .cannotOnThisMac)
        // Turned off and on again by the user: tried afresh.
        TunnelGuard.noteNotWanted(&memory)
        XCTAssertFalse(TunnelGuard.holding(memory, now: dayLater))
        XCTAssertEqual(memory.failures, 0)
    }

    /// Spec §2.1: one unconfirmed apply is held for `hold` and tried again; only three make it
    /// "cannot on this Mac".
    func testOneUnconfirmedApplyIsHeldNotCannot() {
        var memory = TunnelGuardMemory()
        TunnelGuard.noteApplied(&memory, now: t0)
        TunnelGuard.noteFailed(&memory, now: t0 + TunnelGuard.confirmWindow)
        let now = t0 + TunnelGuard.confirmWindow + 10
        let decision = TunnelGuard.decide(input(loaded: false, entry: nil, holding: TunnelGuard.holding(memory, now: now), now: now))
        XCTAssertEqual(decision, .wait(.holding))
        XCTAssertEqual(TunnelGuard.status(decision, wanted: true, failures: memory.failures), .pending)
        XCTAssertFalse(TunnelGuard.holding(memory, now: t0 + TunnelGuard.confirmWindow + TunnelGuard.hold))
    }

    /// The captive-login flow: the guard is applied, the login page is blocked, the user allows 5
    /// minutes at once (before the agent could confirm anything). When the pause is over the guard
    /// must come back, not be read as an apply that failed its confirmation.
    func testAPauseRightAfterAnApplyIsNoFailedConfirmation() throws {
        var memory = TunnelGuardMemory()
        TunnelGuard.noteApplied(&memory, now: t0)
        // 20 s later: "Allow for 5 Minutes".
        let paused = try XCTUnwrap(TunnelGuard.entryPaused(entry, until: TunnelGuard.pausedUntil(minutes: 5, now: t0 + 20), now: t0 + 20))
        let pausing = TunnelGuard.confirmation(memory, exitConfirmedAt: nil, now: t0 + 20)
        XCTAssertEqual(TunnelGuard.decide(input(loaded: true, entry: paused, confirmation: pausing, now: t0 + 20)), .restore(.paused))
        let kept = TunnelGuard.entryAfterRestore(paused, now: t0 + 20)
        // The pause is over: nothing stands, and the window of an apply that was taken back by the
        // user's own pause has long passed.
        let over = t0 + 20 + 300
        let confirmation = TunnelGuard.confirmation(memory, exitConfirmedAt: nil, now: over)
        let decision = TunnelGuard.decide(input(loaded: false, entry: kept, confirmation: confirmation, now: over))
        XCTAssertEqual(decision, .apply(interfaces: ["en0"], nodes: [node4], enable: true))
        XCTAssertNotEqual(TunnelGuard.status(decision, wanted: true, failures: memory.failures), .cannotOnThisMac)
    }

    /// Insurance 1 exists for a block that cuts the tunnel itself. When it does, the client
    /// often drops the tunnel before `confirmWindow` ends, and insurance 3 revokes the guard at
    /// once: that apply was never confirmed and must count, or the helper loads the block again as
    /// soon as the tunnel is back, cuts it again, and never reaches "cannot".
    func testATunnelLostBeforeTheConfirmationCountsAgainstTheGuard() {
        let waiting = TunnelGuardConfirmation.waiting
        XCTAssertEqual(TunnelGuard.decide(input(tunnel: false, loaded: true, entry: entry, confirmation: waiting, now: t0 + 10)),
                       .restore(.notConfirmed))
        XCTAssertEqual(TunnelGuard.decide(input(tunnel: nil, loaded: true, entry: entry, confirmation: waiting, now: t0 + 10)),
                       .restore(.notConfirmed))
        // Confirmed earlier: a tunnel that goes later is only the tunnel going.
        XCTAssertEqual(TunnelGuard.decide(input(tunnel: false, loaded: true, entry: entry, confirmation: .notWaiting, now: t0 + 10)),
                       .restore(.tunnelDown))
    }

    /// The rules must never outlive a helper's watch. Rules a later version left in the anchor (it
    /// stopped without taking them back, then an older helper was installed) are in ZoneCloak's own
    /// anchor: the older helper leaves the later entry and its token alone, but flushes the rules
    /// when the tunnel is gone or it stops, or the Mac is cut off until a restart.
    func testRulesALaterVersionLeftAreFlushedWhenTheTunnelGoesOrTheHelperStops() {
        XCTAssertEqual(TunnelGuard.decide(input(tunnel: false, loaded: true, entry: nil, laterVersion: true, now: t0)), .restore(.tunnelDown))
        XCTAssertEqual(TunnelGuard.decide(input(loaded: true, entry: nil, laterVersion: true, stopping: true, now: t0)), .restore(.stopping))
        // While they stand on what they need, they are the later version's: not touched.
        XCTAssertEqual(TunnelGuard.decide(input(loaded: true, entry: nil, laterVersion: true, now: t0)), .wait(.laterVersion))
        // Nothing in the anchor: nothing to do.
        XCTAssertEqual(TunnelGuard.decide(input(tunnel: false, loaded: false, entry: nil, laterVersion: true, now: t0)), .wait(.laterVersion))
        // The restore keeps no entry of this version's: the later one stays in `unknownItems`, its
        // token never released by this version.
        XCTAssertNil(TunnelGuard.entryAfterRestore(nil, now: t0))
    }

    /// Spec §0: every item is taken back when protection is turned off. Wi‑Fi off, the DNS follow
    /// and the lease pin are told whether protection is on; the tunnel guard was not, and went on
    /// dropping the local network (printing, casting, DNS outside the tunnel) with protection off.
    func testTheGuardIsTakenBackWhenProtectionIsTurnedOff() {
        func off(loaded: Bool, entry: TunnelGuardEntry?) -> TunnelGuardInput {
            TunnelGuardInput(now: t0, wanted: true, protectionEnabled: false, tunnelCarriesDefault: true, interfaces: ["en0"], nodes: [node4],
                             dnsSafe: true, reading: reading(loaded: loaded), entry: entry)
        }
        let back = TunnelGuard.decide(off(loaded: true, entry: entry))
        XCTAssertEqual(back, .restore(.protectionOff))
        XCTAssertEqual(TunnelGuard.waitReason(back), .protectionOff)
        let waiting = TunnelGuard.decide(off(loaded: false, entry: nil))
        XCTAssertEqual(waiting, .wait(.protectionOff))
        XCTAssertEqual(TunnelGuard.status(waiting, wanted: true, failures: 0), .pending)
        // Taken back even on probation or while held, as every other restore.
        var held = off(loaded: true, entry: entry)
        (held.probation, held.holding) = (true, true)
        XCTAssertEqual(TunnelGuard.decide(held), .restore(.protectionOff))
    }
}

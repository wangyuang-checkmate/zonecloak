import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6, round 5 of the review of the macOS layer.
///
/// R1. The second run on macOS 27 showed netbiosd following the restored names too: once the
/// names are back, the SMB keys may already hold its derivation of the ORIGINAL computer name (or
/// local host name). Such a value is the helper's doing as much as its own write, so the recorded
/// original goes back over it; a value of any other shape is still the person's.
///
/// R2. An apply's gate re-check flushes what its load may have committed, with a fixed time of its
/// own: the load's time leaves room for it, and the locked writes still end before the stop stops
/// waiting for the lock, the load's kill and the flush's included (round 6: `stopLockWait` 7).
///
/// Only `testWhatNetbiosdDerivedFromTheRestoredNamesGetsTheRecordedOriginalsBack` is a regression
/// test that fails on wip046-r4 (the derived value was a conflict there). The other R1 tests are
/// guards that pass there too: the original read again, a third value, names not back, no SMB
/// entry. Round 7 judges the SMB keys by the names at the recording instead of the names read now
/// (`testTheNamesReadNowWidenNothingTheNamesAtTheRecordingDo`). The R2 tests use `TunnelGuard.recheckFlush` / `lockedLoadTime`, new in round 5; their
/// bound with both kills (round 6) fails on wip046-r5.
final class MacFix046R5Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000

    private func mac(netBIOS: String? = "OFFICE-PC", description: String? = "Files") -> FixFacts {
        var facts = FixFacts(uplinkHasIPv4: true,
                             names: FixFacts.Names(computerName: "Anna's MacBook Pro", localHostName: "anna-mbp", hostName: nil),
                             modelFamily: "MacBook Pro")
        facts.smbNames = FixFacts.SMBNames(netBIOSName: netBIOS, serverDescription: description)
        return facts
    }

    /// The Mac after the steps took.
    private func applied(_ facts: FixFacts, _ steps: [FixStep]) -> FixFacts {
        var out = facts
        for step in steps {
            switch (step.target, step.value) {
            case (.computerName, .text(let name)): out.names?.computerName = name
            case (.localHostName, .text(let name)): out.names?.localHostName = name
            case (.hostName, .text(let name)): out.names?.hostName = name
            case (.hostName, .absent): out.names?.hostName = nil
            case (.smbNetBIOSName, .text(let name)): out.smbNames?.netBIOSName = name
            case (.smbNetBIOSName, .absent): out.smbNames?.netBIOSName = nil
            case (.smbServerDescription, .text(let name)): out.smbNames?.serverDescription = name
            case (.smbServerDescription, .absent): out.smbNames?.serverDescription = nil
            default: XCTFail("unexpected step \(step)")
            }
        }
        return out
    }

    private let names: Set<FixTarget> = [.computerName, .localHostName, .hostName]

    /// Protected: the originals on record, the fix's values in place. Then the names go back
    /// (as `takeBack` writes them first).
    private func protectedThenNamesBack(_ before: FixFacts) -> (originals: HelperOriginals, namesBack: FixFacts) {
        let steps = FixPlan.plan(current: before, wanted: [.genericComputerName], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0)
        let now = applied(before, steps)
        let first = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: now), current: now)
        return (originals, applied(now, first.steps.filter { names.contains($0.target) }))
    }

    // MARK: R1. netbiosd following the restored names

    func testWhatNetbiosdDerivedFromTheRestoredNamesGetsTheRecordedOriginalsBack() {
        let before = mac()
        let (originals, namesBack) = protectedThenNamesBack(before)
        XCTAssertEqual(namesBack.names, before.names)
        XCTAssertEqual(originals.smbNetBIOSName?.value, "OFFICE-PC")
        XCTAssertEqual(originals.smbServerDescription?.value, "Files")
        // netbiosd followed the restored names before the reading after the wait.
        let derivations: [(String, String)] = [
            ("ANNAS-MACBOOK-P", "Anna's MacBook Pro"),     // the computer name's forms
            ("Annas-MacBook-P", "Anna's MacBook Pro"),
            ("ANNA-MBP", "anna-mbp"),                      // the local host name's
            ("ANNAS-MACBOOK-P-2", "Anna's MacBook Pro (2)"), // numbered as macOS numbers a name in use
        ]
        for (netBIOS, description) in derivations {
            var now = namesBack
            now.smbNames = FixFacts.SMBNames(netBIOSName: netBIOS, serverDescription: description)
            let record = HelperFixes.fixRecord(originals: originals, current: now)
            let restore = FixPlan.restore(record: record, current: now)
            XCTAssertEqual(restore.conflicts, [], netBIOS)
            XCTAssertEqual(restore.steps.map(\.target), [.smbNetBIOSName, .smbServerDescription], netBIOS)
            let back = applied(now, restore.steps)
            XCTAssertEqual(back.smbNames, before.smbNames, netBIOS)
            var kept = originals
            HelperFixes.forget(restore.forget, remaining: record, in: &kept)
            XCTAssertNil(kept.smbNetBIOSName)
            XCTAssertNil(kept.smbServerDescription)
        }
    }

    /// The original itself, read after the names went back: nothing to write, forgotten.
    func testTheOriginalReadAgainIsForgottenWithoutAWrite() {
        let before = mac(netBIOS: "ANNA-MBP", description: "Anna's MacBook Pro")
        let (originals, namesBack) = protectedThenNamesBack(before)
        var now = namesBack
        now.smbNames = before.smbNames
        let restore = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: now), current: now)
        XCTAssertFalse(restore.steps.contains { $0.target == .smbNetBIOSName || $0.target == .smbServerDescription })
        XCTAssertTrue(restore.forget.contains(.smbNetBIOSName))
        XCTAssertTrue(restore.forget.contains(.smbServerDescription))
        XCTAssertEqual(restore.conflicts, [])
    }

    func testAThirdValueThePersonSetIsLeft() {
        let before = mac()
        let (originals, namesBack) = protectedThenNamesBack(before)
        var now = namesBack
        now.smbNames = FixFacts.SMBNames(netBIOSName: "SHARED-BOX", serverDescription: "Team share")
        let restore = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: now), current: now)
        XCTAssertEqual(Set(restore.conflicts.map(\.target)), [.smbNetBIOSName, .smbServerDescription])
        XCTAssertFalse(restore.steps.contains { $0.target == .smbNetBIOSName || $0.target == .smbServerDescription })
    }

    /// Round 7 changed this: the SMB keys are judged by the names as they read when their
    /// originals were recorded (`HelperOriginals.smbNamesAtRecording`), never by the names read
    /// now, so every pass (the stop reads no names) judges alike. A Mac the person renamed while
    /// protected: the names are theirs (conflicts), while netbiosd's derivation of the name at the
    /// recording is still the helper's doing and gets the recorded originals back. What netbiosd
    /// made of the new name is theirs (`MacFix046R7Tests`).
    func testTheNamesReadNowWidenNothingTheNamesAtTheRecordingDo() {
        let before = mac()
        let steps = FixPlan.plan(current: before, wanted: [.genericComputerName], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0)
        var now = applied(before, steps)
        now.names?.computerName = "Bob's Mac"
        now.names?.localHostName = "Bobs-Mac"
        now.smbNames = FixFacts.SMBNames(netBIOSName: "ANNAS-MACBOOK-P", serverDescription: "Anna's MacBook Pro")
        let restore = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: now), current: now)
        XCTAssertEqual(Set(restore.conflicts.map(\.target)), [.computerName, .localHostName])
        XCTAssertEqual(restore.steps.filter { $0.target == .smbNetBIOSName || $0.target == .smbServerDescription }.map(\.value),
                       [.text("OFFICE-PC"), .text("Files")])
        now.smbNames = FixFacts.SMBNames(netBIOSName: "BOBS-MAC", serverDescription: "Bob's Mac")
        let theirs = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: now), current: now)
        XCTAssertEqual(Set(theirs.conflicts.map(\.target)), [.computerName, .localHostName, .smbNetBIOSName, .smbServerDescription])
    }

    /// No SMB entry (updated from a version that renamed the Mac already): nothing to write back
    /// and nothing to judge, whatever netbiosd made of the restored names.
    func testNoSMBEntryMeansNothing() {
        let before = mac()
        let (all, namesBack) = protectedThenNamesBack(before)
        var originals = all
        originals.smbNetBIOSName = nil
        originals.smbServerDescription = nil
        var now = namesBack
        now.smbNames = FixFacts.SMBNames(netBIOSName: "ANNAS-MACBOOK-P", serverDescription: "Anna's MacBook Pro")
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        XCTAssertFalse(record.entries.contains { $0.target == .smbNetBIOSName || $0.target == .smbServerDescription })
        let restore = FixPlan.restore(record: record, current: now)
        let smb: Set<FixTarget> = [.smbNetBIOSName, .smbServerDescription]
        XCTAssertFalse(restore.steps.contains { smb.contains($0.target) })
        XCTAssertFalse(restore.conflicts.contains { smb.contains($0.target) })
        XCTAssertFalse(restore.forget.contains { smb.contains($0) })
    }

    // MARK: R2. The gate re-check's flush always has its time

    private final class Clock {
        var now: Double = 100
    }

    func testTheRecheckFlushFitsBeforeTheStopStopsWaitingForTheLock() {
        XCTAssertGreaterThan(TunnelGuard.recheckFlush, 0)
        // The load killed at its limit, then the flush killed at its own (round 6).
        XCTAssertLessThan(TunnelGuard.lockedSection + TunnelGuard.recheckFlush + 2 * ToolLimit.killGrace, TunnelGuard.stopLockWait)
        XCTAssertLessThan(TunnelGuard.stopLockWait, StopTakeBack.budget)
        // The load leaves the flush's time free under the section's deadline.
        XCTAssertEqual(TunnelGuard.lockedLoadTime(2) ?? -1, 2 - TunnelGuard.recheckFlush, accuracy: 1e-9)
        XCTAssertNil(TunnelGuard.lockedLoadTime(TunnelGuard.recheckFlush + 0.1), "too little left for a load: none started")
        XCTAssertNil(TunnelGuard.lockedLoadTime(nil))
        XCTAssertNil(TunnelGuard.lockedLoadTime(.nan))
        XCTAssertNil(TunnelGuard.lockedLoadTime(.infinity))
    }

    func testPfctlEnableTheLoadAndTheRecheckFlushEndWithinTheSection() {
        let clock = Clock()
        let start = clock.now
        let limit = TunnelGuard.lockedLimit { clock.now }
        // pfctl -E takes a while, the load hangs to its limit, then the flush with its own fixed time.
        let enable = limit.next()
        XCTAssertNotNil(enable)
        clock.now += min(enable ?? 0, 0.3)
        let load = TunnelGuard.lockedLoadTime(limit.next())
        XCTAssertNotNil(load)
        clock.now += load ?? 0
        XCTAssertLessThanOrEqual(clock.now - start + TunnelGuard.recheckFlush, TunnelGuard.lockedSection + 1e-9)
        // Round 6: the runner kills the load `killGrace` after its limit; only then does the
        // re-check's flush start, and it may be killed too. The stop still waits longer.
        clock.now += ToolLimit.killGrace
        clock.now += TunnelGuard.recheckFlush + ToolLimit.killGrace
        XCTAssertLessThanOrEqual(clock.now - start, TunnelGuard.lockedSection + 2 * ToolLimit.killGrace + 1e-9)
        XCTAssertLessThan(clock.now - start, TunnelGuard.stopLockWait)
    }
}

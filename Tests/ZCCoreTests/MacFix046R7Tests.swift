import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6, round 7 of the review of the macOS layer (z3 on macOS 27, main f4256be5: the uninstall left
/// both SMB keys as netbiosd's derivation of the restored computer name, not the recorded originals).
///
/// S1. The computer name and the local host name as they read when the SMB originals were recorded
/// go on record with them (`HelperOriginals.smbNamesAtRecording`), forgotten with the last SMB
/// entry. Every pass judges an SMB key by them, not by the names on record nor by the names read
/// now: netbiosd's derivation of the recorded name is the helper's doing, and the recorded original
/// goes back over it; any other value is the person's.
/// S2. After the names went back, the SMB keys are judged only once every key has left the generic
/// name's forms and two readings at least `netbiosdSteady` apart agree (`netbiosdSettled`), at most
/// `netbiosdRestoreWait`.
/// S3. After the SMB keys were written back, a key netbiosd wrote over again (`smbRewrite`,
/// `smbRewrites`) is written again, at most `smbRewriteLimit` more times.
/// S4. The conflicts are logged by their targets' labels (`FixTarget.label`), never by value.
///
/// `testAfterTheNamesWentBackAndTheSMBWriteFailedTheStopPutsTheOriginalsBack` fails on wip046-r6 as
/// it runs (the stop judged both keys a conflict: the names were forgotten and not read). The
/// others use what is new in round 7 and do not compile there.
final class MacFix046R7Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let smb: Set<FixTarget> = [.smbNetBIOSName, .smbServerDescription]
    private let names: Set<FixTarget> = [.computerName, .localHostName, .hostName]

    private func mac(netBIOS: String? = "OFFICE-PC", description: String? = "Files") -> FixFacts {
        var facts = FixFacts(uplinkHasIPv4: true,
                             names: FixFacts.Names(computerName: "Anna's MacBook Pro", localHostName: "anna-mbp", hostName: nil),
                             modelFamily: "MacBook Pro")
        facts.smbNames = FixFacts.SMBNames(netBIOSName: netBIOS, serverDescription: description)
        return facts
    }

    /// What the stop reads: the SMB keys only, never the names.
    private func stopShaped(_ facts: FixFacts) -> FixFacts {
        var out = FixFacts(uplinkHasIPv4: false, modelFamily: facts.modelFamily)
        out.smbNames = facts.smbNames
        return out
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

    private func restore(_ originals: HelperOriginals, _ current: FixFacts) -> FixRestore {
        FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: current), current: current,
                        fixes: [.genericComputerName])
    }

    /// Protected from a fresh install: every original on record, the fix's values in place.
    private func protected(_ before: FixFacts) -> (originals: HelperOriginals, now: FixFacts) {
        let steps = FixPlan.plan(current: before, wanted: [.genericComputerName], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0)
        return (originals, applied(before, steps))
    }

    // MARK: S1. The names at the recording judge the SMB keys

    /// The four entries (the names and both SMB keys) through the fix off: the names go back,
    /// netbiosd follows them, the SMB writes fail, the names are forgotten (back as they were).
    /// The stop reads the SMB keys only: what netbiosd made of the recorded name is still the
    /// helper's doing, and the originals go back over it.
    func testAfterTheNamesWentBackAndTheSMBWriteFailedTheStopPutsTheOriginalsBack() {
        let before = mac()
        var (originals, now) = protected(before)
        XCTAssertNotNil(originals.computerName)
        XCTAssertNotNil(originals.localHostName)
        XCTAssertEqual(originals.smbNetBIOSName?.value, "OFFICE-PC")
        XCTAssertEqual(originals.smbServerDescription?.value, "Files")
        // takeBack: the names first.
        now = applied(now, restore(originals, now).steps.filter { names.contains($0.target) })
        XCTAssertEqual(now.names, before.names)
        // netbiosd followed the restored names; the SMB writes failed.
        now.smbNames = FixFacts.SMBNames(netBIOSName: "ANNAS-MACBOOK-P", serverDescription: "Anna's MacBook Pro")
        let second = restore(originals, now)
        XCTAssertEqual(second.conflicts, [])
        XCTAssertEqual(second.steps.map(\.target), [.smbNetBIOSName, .smbServerDescription])
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        HelperFixes.forget(HelperFixes.settled(record: record, current: now), remaining: record, in: &originals)
        XCTAssertNil(originals.computerName, "the names are back: forgotten")
        XCTAssertNil(originals.localHostName)
        XCTAssertNotNil(originals.smbNetBIOSName, "the SMB keys are not back: kept")
        XCTAssertNotNil(originals.smbServerDescription)
        // The stop's take-back: the SMB keys only, the names not read.
        let stop = restore(originals, stopShaped(now))
        XCTAssertEqual(stop.conflicts, [], "netbiosd's derivation of the recorded name is no choice of the person's")
        XCTAssertEqual(stop.steps.map(\.target), [.smbNetBIOSName, .smbServerDescription])
        XCTAssertEqual(stop.steps.map(\.value), [.text("OFFICE-PC"), .text("Files")])
        let back = applied(stopShaped(now), stop.steps)
        XCTAssertEqual(back.smbNames, before.smbNames)
        // The next pass (restore all, the names read) judges the same.
        let again = restore(originals, now)
        XCTAssertEqual(again.conflicts, [])
        XCTAssertEqual(again.steps.map(\.value), [.text("OFFICE-PC"), .text("Files")])
    }

    /// Recorded while the generic names stand (the fix on again after a stop's take-back, z3 on
    /// macOS 27): the names at the recording are the recorded names' originals, never the generic
    /// ones; the uninstall then judges netbiosd's derivation of the restored name as the helper's.
    func testRecordedWhileTheGenericNamesStandTheNamesAtTheRecordingAreTheOriginals() {
        let before = mac()
        var (originals, now) = protected(before)
        XCTAssertEqual(originals.smbNamesAtRecording, SMBRecordingNames(computerName: "Anna's MacBook Pro", localHostName: "anna-mbp"))
        // The stop's take-back: the SMB keys back, their entries forgotten (with the names at the
        // recording); the names stay generic.
        let stop = restore(originals, stopShaped(now))
        now = applied(now, stop.steps)
        let record = HelperFixes.fixRecord(originals: originals, current: stopShaped(now))
        HelperFixes.forget(HelperFixes.settled(record: record, current: stopShaped(now), fixes: [.genericComputerName]),
                           remaining: record, in: &originals)
        XCTAssertNil(originals.smbNetBIOSName)
        XCTAssertNil(originals.smbServerDescription)
        XCTAssertNil(originals.smbNamesAtRecording, "forgotten with the last SMB entry")
        XCTAssertNotNil(originals.computerName)
        // The next start: the keys hold the person's values, the names the generic ones.
        let steps = FixPlan.plan(current: now, wanted: [.genericComputerName], exitCountry: nil)
        XCTAssertEqual(Set(steps.map(\.target)), smb)
        HelperFixes.keepOriginals(of: steps, facts: now, in: &originals, at: t0 + 600)
        XCTAssertEqual(originals.smbNetBIOSName?.value, "OFFICE-PC")
        XCTAssertEqual(originals.smbNamesAtRecording, SMBRecordingNames(computerName: "Anna's MacBook Pro", localHostName: "anna-mbp"),
                       "the generic names are no names of the person's")
        now = applied(now, steps)
        // The uninstall: the names back, netbiosd's derivation of them; a stop-shaped reading too.
        now = applied(now, restore(originals, now).steps.filter { names.contains($0.target) })
        for derived in [("ANNAS-MACBOOK-P", "Anna's MacBook Pro"), ("ANNA-MBP", "anna-mbp"), ("Annas-MacBook-P-2", "Anna's MacBook Pro (2)")] {
            now.smbNames = FixFacts.SMBNames(netBIOSName: derived.0, serverDescription: derived.1)
            for facts in [now, stopShaped(now)] {
                let plan = restore(originals, facts)
                XCTAssertEqual(plan.conflicts, [], derived.0)
                XCTAssertEqual(plan.steps.filter { smb.contains($0.target) }.map(\.value), [.text("OFFICE-PC"), .text("Files")], derived.0)
            }
        }
    }

    /// The original read again: forgotten without a write.
    func testTheOriginalReadAgainIsForgottenWithoutAWrite() {
        let before = mac(netBIOS: "ANNA-MBP", description: "Anna's MacBook Pro")
        let (originals, now) = protected(before)
        var back = stopShaped(now)
        back.smbNames = before.smbNames
        let plan = restore(originals, back)
        XCTAssertFalse(plan.steps.contains { smb.contains($0.target) })
        XCTAssertEqual(Set(plan.forget).intersection(smb), smb)
        XCTAssertEqual(plan.conflicts, [])
    }

    /// A value of any other shape is the person's, whatever the names read.
    func testAThirdValueThePersonSetIsAConflict() {
        let (originals, now) = protected(mac())
        var theirs = now
        theirs.smbNames = FixFacts.SMBNames(netBIOSName: "SHARED-BOX", serverDescription: "Team share")
        for facts in [theirs, stopShaped(theirs)] {
            let plan = restore(originals, facts)
            XCTAssertEqual(Set(plan.conflicts.map(\.target)), smb)
            XCTAssertFalse(plan.steps.contains { smb.contains($0.target) })
        }
    }

    /// The person renamed the Mac while protected: netbiosd's derivation of the new name is theirs
    /// (never overwritten), read with the names or without.
    func testAMacThePersonRenamedKeepsWhatNetbiosdMadeOfTheNewName() {
        var (originals, now) = protected(mac())
        now.names?.computerName = "Bob's Mac"
        now.names?.localHostName = "Bobs-Mac"
        now.smbNames = FixFacts.SMBNames(netBIOSName: "BOBS-MAC", serverDescription: "Bob's Mac")
        let plan = restore(originals, now)
        XCTAssertEqual(Set(plan.conflicts.map(\.target)), [.computerName, .localHostName, .smbNetBIOSName, .smbServerDescription])
        XCTAssertFalse(plan.steps.contains { $0.target == .computerName || $0.target == .localHostName || smb.contains($0.target) })
        let stop = restore(originals, stopShaped(now))
        XCTAssertEqual(Set(stop.conflicts.map(\.target)), smb)
        XCTAssertFalse(stop.steps.contains { smb.contains($0.target) })
        // The names at the recording are never replaced by a later reading.
        HelperFixes.keepOriginals(of: FixPlan.plan(current: now, wanted: [.genericComputerName], exitCountry: nil), facts: now,
                                  in: &originals, at: t0 + 900)
        XCTAssertEqual(originals.smbNamesAtRecording, SMBRecordingNames(computerName: "Anna's MacBook Pro", localHostName: "anna-mbp"))
    }

    /// No SMB entry (a Mac updated with the generic names, keys of theirs): nothing recorded with
    /// them, nothing to write back, nothing to judge.
    func testNoSMBEntryMeansNothing() {
        var originals = HelperOriginals()
        originals.computerName = .init(value: "Anna's MacBook Pro", at: t0)
        originals.localHostName = .init(value: "anna-mbp", at: t0)
        var generic = FixFacts(uplinkHasIPv4: true, names: FixFacts.Names(computerName: "MacBook Pro", localHostName: "MacBook-Pro",
                                                                          hostName: nil), modelFamily: "MacBook Pro")
        generic.smbNames = FixFacts.SMBNames(netBIOSName: "MACBOOK-PRO", serverDescription: "MacBook Pro")
        XCTAssertFalse(HelperFixes.keepSMBOriginalsAfterUpdate(generic, in: &originals, at: t0 + 100))
        XCTAssertNil(originals.smbNamesAtRecording)
        var now = stopShaped(generic)
        now.smbNames = FixFacts.SMBNames(netBIOSName: "ANNAS-MACBOOK-P", serverDescription: "Anna's MacBook Pro")
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        XCTAssertFalse(record.entries.contains { smb.contains($0.target) })
        let plan = FixPlan.restore(record: record, current: now)
        XCTAssertFalse(plan.steps.contains { smb.contains($0.target) })
        XCTAssertFalse(plan.conflicts.contains { smb.contains($0.target) })
        XCTAssertFalse(plan.forget.contains { smb.contains($0) })
    }

    /// The item: written only when present, round-trips, a later version's shape kept unread, and
    /// forgotten only with the last SMB entry.
    func testTheNamesAtTheRecordingAreKeptAndForgottenWithTheSMBEntries() throws {
        let empty = String(decoding: try JSONEncoder().encode(HelperOriginals()), as: UTF8.self)
        XCTAssertFalse(empty.contains("smbNamesAtRecording"))
        let (recorded, _) = protected(mac())
        XCTAssertEqual(recorded.smbNamesAtRecording, SMBRecordingNames(computerName: "Anna's MacBook Pro", localHostName: "anna-mbp"))
        XCTAssertEqual(try JSONDecoder().decode(HelperOriginals.self, from: try JSONEncoder().encode(recorded)), recorded)
        let one = SMBRecordingNames(computerName: "Anna's MacBook Pro", localHostName: nil)
        var single = HelperOriginals()
        single.smbNamesAtRecording = one
        let text = String(decoding: try JSONEncoder().encode(single), as: UTF8.self)
        XCTAssertFalse(text.contains("localHostName"), "a name not read is left out")
        XCTAssertEqual(try JSONDecoder().decode(HelperOriginals.self, from: Data(text.utf8)).smbNamesAtRecording, one)
        let odd = Data(#"{"ipv6Modes":{},"smbNamesAtRecording":[1,2]}"#.utf8)
        let read = try JSONDecoder().decode(HelperOriginals.self, from: odd)
        XCTAssertNil(read.smbNamesAtRecording)
        XCTAssertNotNil(read.unknownItems["smbNamesAtRecording"])
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(read), as: UTF8.self).contains("smbNamesAtRecording"))
        // A later version's item of that name: none of this version's is recorded over it.
        var later = read
        later.computerName = .init(value: "Anna's MacBook Pro", at: t0)
        later.localHostName = .init(value: "anna-mbp", at: t0)
        var custom = FixFacts(uplinkHasIPv4: true, names: FixFacts.Names(computerName: "MacBook Pro", localHostName: "MacBook-Pro",
                                                                         hostName: nil), modelFamily: "MacBook Pro")
        custom.smbNames = FixFacts.SMBNames(netBIOSName: "OFFICE-PC", serverDescription: nil)
        XCTAssertTrue(HelperFixes.keepSMBOriginalsAfterUpdate(custom, in: &later, at: t0 + 100))
        XCTAssertNil(later.smbNamesAtRecording)
        XCTAssertNotNil(later.unknownItems["smbNamesAtRecording"])
        // Forgotten with the last SMB entry, not before.
        var originals = recorded
        HelperFixes.forget([.smbNetBIOSName], remaining: FixRecord(), in: &originals)
        XCTAssertNotNil(originals.smbNamesAtRecording)
        HelperFixes.forget([.computerName], remaining: FixRecord(), in: &originals)
        XCTAssertNotNil(originals.smbNamesAtRecording)
        HelperFixes.forget([.smbServerDescription], remaining: FixRecord(), in: &originals)
        XCTAssertNil(originals.smbNamesAtRecording)
        XCTAssertFalse(String(describing: recorded.smbNamesAtRecording!).contains("Anna"))
        XCTAssertTrue(Mirror(reflecting: recorded.smbNamesAtRecording!).children.isEmpty)
    }

    // MARK: S2. netbiosd settled after the names went back

    private func reading(_ at: Double, _ netBIOS: String?, _ description: String?) -> HelperFixes.NetbiosdReading {
        HelperFixes.NetbiosdReading(at: at, names: FixFacts.SMBNames(netBIOSName: netBIOS, serverDescription: description))
    }

    func testNetbiosdIsSettledOnlyOnceEveryKeyLeftTheGenericFormsAndTwoReadingsApartAgree() {
        let generic = "MacBook Pro"
        let start = 100.0
        func settled(_ readings: [HelperFixes.NetbiosdReading]) -> HelperFixes.NetbiosdWait {
            HelperFixes.netbiosdSettled(readings: readings, generic: generic, start: start)
        }
        XCTAssertEqual(settled([]), .wait)
        // Still the generic name's forms.
        XCTAssertEqual(settled([reading(101, "MACBOOK-PRO", "MacBook Pro"), reading(105, "MACBOOK-PRO", "MacBook Pro")]), .wait)
        // One key followed, the other not yet (round 6 returned here).
        XCTAssertEqual(settled([reading(101, "ANNAS-MACBOOK-P", "MacBook Pro"), reading(105, "ANNAS-MACBOOK-P", "MacBook Pro")]), .wait)
        // Both followed, but not for long enough.
        XCTAssertEqual(settled([reading(101, "MACBOOK-PRO", "MacBook Pro"), reading(102, "ANNAS-MACBOOK-P", "Anna's MacBook Pro"),
                                reading(104, "ANNAS-MACBOOK-P", "Anna's MacBook Pro")]), .wait)
        XCTAssertEqual(settled([reading(101, "MACBOOK-PRO", "MacBook Pro"), reading(102, "ANNAS-MACBOOK-P", "Anna's MacBook Pro"),
                                reading(103, "ANNAS-MACBOOK-P", "Anna's MacBook Pro"), reading(105, "ANNAS-MACBOOK-P", "Anna's MacBook Pro")]),
                       .settled)
        // A change in between: steady only from it on.
        XCTAssertEqual(settled([reading(102, "ANNAS-MACBOOK-P", "MacBook Pro x"), reading(104, "ANNAS-MACBOOK-P", "Anna's MacBook Pro"),
                                reading(106, "ANNAS-MACBOOK-P", "Anna's MacBook Pro")]), .wait)
        XCTAssertEqual(settled([reading(102, "ANNAS-MACBOOK-P", "MacBook Pro x"), reading(104, "ANNAS-MACBOOK-P", "Anna's MacBook Pro"),
                                reading(107, "ANNAS-MACBOOK-P", "Anna's MacBook Pro")]), .settled)
        // A numbered generic form is still the generic name's.
        XCTAssertEqual(settled([reading(101, "MACBOOK-PRO-2", "Anna's MacBook Pro"), reading(110, "MACBOOK-PRO-2", "Anna's MacBook Pro")]),
                       .wait)
        // Keys not set: nothing of the generic name's.
        XCTAssertEqual(settled([reading(101, nil, nil), reading(104, nil, nil)]), .wait, "netbiosd not seen to act yet")
        XCTAssertEqual(settled([reading(101, nil, nil), reading(110, nil, nil)]), .settled)
        // Unreadable: no judgement.
        XCTAssertEqual(settled([HelperFixes.NetbiosdReading(at: 101, names: nil), HelperFixes.NetbiosdReading(at: 104, names: nil)]), .wait)
        // Bounded.
        XCTAssertEqual(HelperFixes.netbiosdRestoreWait, HelperFixes.netbiosdFollow + 5)
        XCTAssertEqual(HelperFixes.netbiosdSteady, 3)
        XCTAssertEqual(settled([reading(101, "MACBOOK-PRO", "MacBook Pro"), reading(start + 15, "MACBOOK-PRO", "MacBook Pro")]), .outOfTime)
        XCTAssertEqual(settled([reading(101, "MACBOOK-PRO", "MacBook Pro"), reading(start + 14.9, "MACBOOK-PRO", "MacBook Pro")]), .wait)
        XCTAssertEqual(settled([reading(110, "ANNAS-MACBOOK-P", "A"), reading(start + 20, "ANNAS-MACBOOK-P", "A")]), .settled,
                       "settled wins at the bound")
    }

    /// Review of round 7: keys that read as non-generic from the first reading on (an original that
    /// held while the names were generic: the fix's SMB write failed, or the stop wrote it back) are
    /// not settled before netbiosd was seen to act or had all of `netbiosdFollow`, as its follow of
    /// the restored names may still write over them.
    func testKeysThatNeverChangedWaitForNetbiosdsWholeFollow() {
        let start = 100.0
        func settled(_ readings: [HelperFixes.NetbiosdReading]) -> HelperFixes.NetbiosdWait {
            HelperFixes.netbiosdSettled(readings: readings, generic: "MacBook Pro", start: start)
        }
        let held = (1...5).map { reading(100 + Double($0), "OFFICE-PC", "Files") }
        XCTAssertEqual(settled(held), .wait, "five seconds of the original: netbiosd may not have followed yet")
        XCTAssertEqual(settled(held + [reading(start + HelperFixes.netbiosdFollow, "OFFICE-PC", "Files")]), .settled)
        XCTAssertEqual(settled(held + [reading(107, "ANNAS-MACBOOK-P", "Files"), reading(110, "ANNAS-MACBOOK-P", "Files")]), .settled,
                       "seen to act, then steady")
    }

    /// The restore waits for netbiosd whenever a name goes back while an SMB key is on record, not
    /// only when the first reading planned an SMB step: a key read as its original before the
    /// names went back is overwritten by netbiosd's follow after it.
    func testTheRestoreWaitsForNetbiosdWheneverANameGoesBackWithAnSMBEntryOnRecord() {
        let (originals, now) = protected(mac())
        var keysBack = now
        keysBack.smbNames = mac().smbNames
        let record = HelperFixes.fixRecord(originals: originals, current: keysBack)
        let steps = FixPlan.restore(record: record, current: keysBack, fixes: [.genericComputerName]).steps
        XCTAssertFalse(steps.contains { smb.contains($0.target) })
        XCTAssertFalse(HelperFixes.waitsForNetbiosd(steps))
        XCTAssertTrue(HelperFixes.restoreWaitsForNetbiosd(steps, record: record))
        // No name to put back: nothing to wait for.
        XCTAssertFalse(HelperFixes.restoreWaitsForNetbiosd(steps.filter { !names.contains($0.target) }, record: record))
        // No SMB entry on record: nothing to judge after the wait.
        var bare = originals
        bare.smbNetBIOSName = nil
        bare.smbServerDescription = nil
        let none = HelperFixes.fixRecord(originals: bare, current: keysBack)
        XCTAssertFalse(HelperFixes.restoreWaitsForNetbiosd(FixPlan.restore(record: none, current: keysBack).steps, record: none))
    }

    // MARK: S3. Written again after netbiosd wrote over the restore

    func testAKeyNetbiosdWroteOverIsWrittenAgain() {
        let generic = "MacBook Pro"
        let names = SMBRecordingNames(computerName: "Anna's MacBook Pro", localHostName: "anna-mbp")
        func again(_ original: String?, _ found: String?, _ recorded: SMBRecordingNames? = names) -> Bool {
            HelperFixes.smbRewrite(original: original, found: found, generic: generic, namesAtRecording: recorded)
        }
        XCTAssertFalse(again("OFFICE-PC", "OFFICE-PC"), "the write took")
        XCTAssertTrue(again("OFFICE-PC", "MACBOOK-PRO"), "the generic name's form")
        XCTAssertTrue(again("OFFICE-PC", "MACBOOK-PRO-2"))
        XCTAssertTrue(again("Files", "MacBook Pro"))
        XCTAssertTrue(again("OFFICE-PC", "ANNAS-MACBOOK-P"), "the recorded name's form")
        XCTAssertTrue(again("Files", "Anna's MacBook Pro"))
        XCTAssertTrue(again("OFFICE-PC", "ANNA-MBP"))
        XCTAssertFalse(again("OFFICE-PC", "ANNAS-MACBOOK-P", nil), "no names at the recording: the generic forms only")
        XCTAssertFalse(again("OFFICE-PC", "SHARED-BOX"), "the person's")
        XCTAssertFalse(again("OFFICE-PC", nil), "removed by somebody: theirs")
        XCTAssertFalse(again(nil, nil), "absent as it was")
        XCTAssertTrue(again(nil, "MACBOOK-PRO"), "removed again")
        XCTAssertTrue(again(nil, "ANNAS-MACBOOK-P"))
        XCTAssertEqual(HelperFixes.smbRewriteLimit, 2)
    }

    /// The steps written again: the restore's SMB steps whose key netbiosd wrote over, each at most
    /// `smbRewriteLimit` more times; nothing from a reading not made.
    func testTheStepsWrittenAgainAreBoundedAndOnlyTheOnesNetbiosdWroteOver() {
        let (originals, fixed) = protected(mac())
        let now = applied(fixed, restore(originals, fixed).steps.filter { names.contains($0.target) })
        let steps = restore(originals, now).steps.filter { smb.contains($0.target) }
        XCTAssertEqual(steps.map(\.value), [.text("OFFICE-PC"), .text("Files")])
        let recorded = originals.smbNamesAtRecording
        func again(_ found: FixFacts.SMBNames?, _ rewritten: [FixTarget: Int] = [:]) -> [FixTarget] {
            HelperFixes.smbRewrites(written: steps, found: found, generic: "MacBook Pro", namesAtRecording: recorded,
                                    rewritten: rewritten).map(\.target)
        }
        XCTAssertEqual(again(FixFacts.SMBNames(netBIOSName: "OFFICE-PC", serverDescription: "Files")), [], "both writes took")
        XCTAssertEqual(again(FixFacts.SMBNames(netBIOSName: "ANNAS-MACBOOK-P", serverDescription: "Files")), [.smbNetBIOSName])
        XCTAssertEqual(again(FixFacts.SMBNames(netBIOSName: "ANNAS-MACBOOK-P", serverDescription: "Anna's MacBook Pro")),
                       [.smbNetBIOSName, .smbServerDescription])
        XCTAssertEqual(again(FixFacts.SMBNames(netBIOSName: "MACBOOK-PRO", serverDescription: "Team share")), [.smbNetBIOSName],
                       "a value of somebody else's is left")
        XCTAssertEqual(again(nil), [], "not read: nothing")
        let both = FixFacts.SMBNames(netBIOSName: "ANNAS-MACBOOK-P", serverDescription: "Anna's MacBook Pro")
        XCTAssertEqual(again(both, [.smbNetBIOSName: 1]), [.smbNetBIOSName, .smbServerDescription])
        XCTAssertEqual(again(both, [.smbNetBIOSName: 2]), [.smbServerDescription], "at most two more times")
        XCTAssertEqual(again(both, [.smbNetBIOSName: 2, .smbServerDescription: 2]), [])
        // A step of another target is never written again here.
        let other = FixStep(fix: .genericComputerName, target: .computerName, original: .text("MacBook Pro"), value: .text("Anna's MacBook Pro"))
        XCTAssertEqual(HelperFixes.smbRewrites(written: [other], found: both, generic: "MacBook Pro", namesAtRecording: recorded,
                                               rewritten: [:]), [])
    }

    // MARK: S4. Conflicts by label

    func testConflictsAreLoggedByLabelNeverByValue() {
        func conflict(_ target: FixTarget) -> FixConflict {
            FixConflict(fix: .genericComputerName, target: target, ours: .text("MacBook Pro"), found: .text("Anna's MacBook Pro"))
        }
        XCTAssertNil(HelperFixes.conflictsLine([]))
        XCTAssertEqual(HelperFixes.conflictsLine([conflict(.smbNetBIOSName), conflict(.hostName)]), "conflicts: smbNetBIOSName, hostName")
        let line = HelperFixes.conflictsLine([conflict(.ipv6(service: "Anna's iPhone")), conflict(.dnsServers(service: "Anna's iPhone")),
                                              conflict(.ipv6(service: "Office LAN")), conflict(.wifiPower(interface: "en1")),
                                              conflict(.browserPolicy(domain: "com.google.Chrome", key: "WebRtcIPHandling")),
                                              conflict(.smbServerDescription)])
        XCTAssertEqual(line, "conflicts: ipv6, dnsServers, wifiPower, browserPolicy, smbServerDescription")
        let all: [FixTarget] = [.locationServices, .automaticZone, .cityKey(FixFacts.CityKey(scope: .anyUser, name: "x")),
                                .ipv6(service: "s"), .computerName, .localHostName, .hostName, .regionFormat, .preferredLanguages,
                                .ipconfigVerbose, .dnsServers(service: "s"), .ipconfigHideWiFiInfo, .timeServer,
                                .wifiPower(interface: "en0"), .smbNetBIOSName, .smbServerDescription,
                                .browserPolicy(domain: "d", key: "k")]
        XCTAssertEqual(Set(all.map(\.label)).count, all.count, "one label each")
        for target in all {
            XCTAssertTrue(target.label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }, target.label)
        }
    }
}

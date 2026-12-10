import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6, after the first z3 run on macOS 27: the SMB server's names have an original on record only
/// where it can be known (`HelperFixes.smbOriginal`): a value that is not the generic name's, or
/// what the keys held before the first name write of a fresh install ("none" included). On a Mac
/// an older version renamed, a value of the generic name's or none is not knowable: nothing is
/// recorded, and no take-back or restore ever removes a key that is there.
///
/// Each test fails on main 4b0bf3cb: the updated-Mac test was run there (its keys recorded as
/// "none", and the restore planned to delete both keys); the others call functions that did not
/// exist there (`HelperFixes.smbOriginal`, `originalsKept(facts:)`). Round 4: the off-and-on test
/// and the rule test fail on wip046-r3 too (run there: a value of the generic name's, read with
/// the names back, was recorded as the user's).
final class SMBOriginals046Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000

    private func facts(computer: String, local: String, netBIOS: String?, description: String?) -> FixFacts {
        var facts = FixFacts(uplinkHasIPv4: true, names: FixFacts.Names(computerName: computer, localHostName: local, hostName: nil),
                             modelFamily: "MacBook Pro")
        facts.smbNames = FixFacts.SMBNames(netBIOSName: netBIOS, serverDescription: description)
        return facts
    }

    private func updated() -> HelperOriginals {
        var originals = HelperOriginals()
        originals.computerName = .init(value: "Anna's MacBook Pro", at: t0)
        originals.localHostName = .init(value: "Annas-MacBook-Pro", at: t0)
        originals.hostName = .init(value: nil, at: t0)
        return originals
    }

    private func smbSteps(_ originals: HelperOriginals, _ current: FixFacts) -> [FixStep] {
        let record = HelperFixes.fixRecord(originals: originals, current: current)
        return FixPlan.restore(record: record, current: current, fixes: [.genericComputerName]).steps
            .filter { [.smbNetBIOSName, .smbServerDescription].contains($0.target) }
    }

    /// z3 on macOS 27: a Mac updated from 0.4.4 with the generic names, netbiosd's names of them in
    /// the keys. On main they were recorded as "none", and every stop's take-back deleted both keys.
    func testAMacUpdatedWithTheGenericNamesRecordsNoSMBOriginalAndTheTakeBackLeavesTheKeys() {
        let generic = facts(computer: "MacBook Pro", local: "MacBook-Pro", netBIOS: "MACBOOK-PRO", description: "MacBook Pro")
        var originals = updated()
        XCTAssertFalse(HelperFixes.keepSMBOriginalsAfterUpdate(generic, in: &originals, at: t0 + 100))
        XCTAssertNil(originals.smbNetBIOSName)
        XCTAssertNil(originals.smbServerDescription)
        XCTAssertEqual(smbSteps(originals, generic), [], "nothing to take back")
        // netbiosd's own spelling of the generic name (neither FixPlan's form nor the name): the
        // same, at every later look.
        let derived = facts(computer: "MacBook Pro", local: "MacBook-Pro", netBIOS: "MACBOOK-PRO-2", description: "MacBook Pro")
        XCTAssertFalse(HelperFixes.keepSMBOriginalsAfterUpdate(derived, in: &originals, at: t0 + 200))
        XCTAssertEqual(smbSteps(originals, derived), [])
        // Keys that are not set on such a Mac: what they were before 0.4.5's names is not known
        // either; nothing recorded, so nothing ever removes one netbiosd sets later.
        let unset = facts(computer: "MacBook Pro", local: "MacBook-Pro", netBIOS: nil, description: nil)
        var bare = updated()
        XCTAssertFalse(HelperFixes.keepSMBOriginalsAfterUpdate(unset, in: &bare, at: t0 + 100))
        XCTAssertNil(bare.smbNetBIOSName)
        XCTAssertNil(bare.smbServerDescription)
        XCTAssertEqual(smbSteps(bare, generic), [], "a key netbiosd set since is left as it is")
        // A value that is not the generic name's is the user's, there too.
        var custom = updated()
        let office = facts(computer: "MacBook Pro", local: "MacBook-Pro", netBIOS: "OFFICE-PC", description: nil)
        XCTAssertTrue(HelperFixes.keepSMBOriginalsAfterUpdate(office, in: &custom, at: t0 + 100))
        XCTAssertEqual(custom.smbNetBIOSName?.value, "OFFICE-PC")
        XCTAssertNil(custom.smbServerDescription)
    }

    func testTheRuleForOneKey() {
        let generic = "MacBook Pro"
        XCTAssertEqual(HelperFixes.smbOriginal("OFFICE-PC", generic: generic, namesOurs: true), .value("OFFICE-PC"))
        XCTAssertEqual(HelperFixes.smbOriginal("MACBOOK-PRO", generic: generic, namesOurs: true), .notKnowable)
        XCTAssertEqual(HelperFixes.smbOriginal(nil, generic: generic, namesOurs: true), .notKnowable)
        XCTAssertEqual(HelperFixes.smbOriginal(nil, generic: generic, namesOurs: nil), .notKnowable, "names unreadable")
        XCTAssertEqual(HelperFixes.smbOriginal(nil, generic: generic, namesOurs: false), .absent)
        // A value of the generic name's is never an original, whatever the names read (round 4):
        // with the names back (the fix off, then on within netbiosd's follow window, or netbiosd
        // never following back) the keys can still hold netbiosd's names of the generic one.
        XCTAssertEqual(HelperFixes.smbOriginal("MACBOOK-PRO", generic: generic, namesOurs: false), .notKnowable)
        XCTAssertEqual(HelperFixes.smbOriginal("MacBook Pro", generic: generic, namesOurs: false), .notKnowable)
        XCTAssertEqual(HelperFixes.smbOriginal("MACBOOK-PRO-2", generic: generic, namesOurs: nil), .notKnowable)
        XCTAssertEqual(HelperFixes.smbOriginal("OFFICE-PC", generic: generic, namesOurs: false), .value("OFFICE-PC"))
        XCTAssertEqual(HelperFixes.smbOriginal("OFFICE-PC", generic: generic, namesOurs: nil), .value("OFFICE-PC"))
    }

    /// Round 4: the fix turned off and on again within netbiosd's follow window (or netbiosd never
    /// following the restored names back): the names are the user's again, the keys still hold
    /// netbiosd's names of the generic one. The re-apply records nothing of them (a later restore
    /// would otherwise "put back" the generic name's forms as the user's), and the names go on.
    func testTheFixOffAndOnBeforeNetbiosdFollowedBackRecordsNoSMBOriginal() {
        // After the restore: the names back, every entry forgotten, the keys still generic.
        let back = facts(computer: "Anna's MacBook Pro", local: "Annas-MacBook-Pro", netBIOS: "MACBOOK-PRO", description: "MacBook Pro")
        XCTAssertEqual(HelperFixes.namesHoldOurs(back), false)
        let steps = FixPlan.plan(current: back, wanted: [.genericComputerName], exitCountry: nil)
        XCTAssertTrue(steps.contains { $0.target == .computerName })
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: back, in: &originals, at: t0 + 300)
        XCTAssertEqual(originals.computerName?.value, "Anna's MacBook Pro")
        XCTAssertNil(originals.smbNetBIOSName, "netbiosd's name of the generic one is no original")
        XCTAssertNil(originals.smbServerDescription, "the generic name is no original")
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: originals, facts: back).map(\.target), steps.map(\.target),
                       "the names go on: there is nothing to record, ever")
        // The names written, netbiosd followed: the next look records nothing either, and the
        // restore leaves both keys as they are.
        let after = facts(computer: "MacBook Pro", local: "MacBook-Pro", netBIOS: "MACBOOK-PRO", description: "MacBook Pro")
        XCTAssertFalse(HelperFixes.keepSMBOriginalsAfterUpdate(after, in: &originals, at: t0 + 360))
        XCTAssertNil(originals.smbNetBIOSName)
        XCTAssertEqual(smbSteps(originals, after), [])
        // Only one key still generic: the other is the user's own and is recorded.
        let mixed = facts(computer: "Anna's MacBook Pro", local: "Annas-MacBook-Pro", netBIOS: "ANNAS-MBP", description: "MacBook Pro")
        var some = HelperOriginals()
        HelperFixes.keepOriginals(of: FixPlan.plan(current: mixed, wanted: [.genericComputerName], exitCountry: nil),
                                  facts: mixed, in: &some, at: t0 + 300)
        XCTAssertEqual(some.smbNetBIOSName?.value, "ANNAS-MBP")
        XCTAssertNil(some.smbServerDescription)
    }

    /// The names go on where the SMB originals cannot be known (an updated Mac whose local host
    /// name somebody changed back): there is nothing to record, ever.
    func testOnAnUpdatedMacTheNamesGoOnWhereTheSMBOriginalsCannotBeKnown() {
        let current = facts(computer: "MacBook Pro", local: "Annas-MBP", netBIOS: "MACBOOK-PRO", description: "MacBook Pro")
        let steps = FixPlan.plan(current: current, wanted: [.genericComputerName], exitCountry: nil)
        XCTAssertTrue(steps.contains { $0.target == .localHostName })
        var originals = updated()
        HelperFixes.keepSMBOriginalsAfterUpdate(current, in: &originals, at: t0 + 100)
        HelperFixes.keepOriginals(of: steps, facts: current, in: &originals, at: t0 + 100)
        XCTAssertNil(originals.smbNetBIOSName)
        XCTAssertTrue(HelperFixes.originalsKept(for: steps, in: originals, facts: current).contains { $0.target == .localHostName })
        // Unreadable SMB keys still hold the names back.
        var unreadable = current
        unreadable.smbNames = nil
        XCTAssertFalse(HelperFixes.originalsKept(for: steps, in: originals, facts: unreadable).contains { $0.target == .localHostName })
    }

    /// A fresh install: the SMB keys as they read before the first name write are the originals,
    /// "none" included (known then: no name of the fix's stood); the later looks, after netbiosd
    /// followed the generic name, change nothing of it; the restore puts the value back and
    /// removes what netbiosd made of the generic name where there was none.
    func testAFreshInstallRecordsTheSMBNamesAsTheyReadBeforeTheFirstNameWrite() {
        for (netBIOS, description) in [("ANNAS-MBP", "Anna's MacBook Pro"), (nil, nil)] as [(String?, String?)] {
            let before = facts(computer: "Anna's MacBook Pro", local: "Annas-MacBook-Pro", netBIOS: netBIOS, description: description)
            let steps = FixPlan.plan(current: before, wanted: [.genericComputerName], exitCountry: nil)
            var originals = HelperOriginals()
            XCTAssertFalse(HelperFixes.keepSMBOriginalsAfterUpdate(before, in: &originals, at: t0), "no name on record yet")
            XCTAssertTrue(HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0))
            XCTAssertNotNil(originals.smbNetBIOSName)
            XCTAssertNotNil(originals.smbServerDescription)
            XCTAssertEqual(originals.smbNetBIOSName?.value, netBIOS)
            XCTAssertEqual(originals.smbServerDescription?.value, description)
            XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: originals, facts: before).map(\.target), steps.map(\.target))
            // The names written; netbiosd followed.
            let after = facts(computer: "MacBook Pro", local: "MacBook-Pro", netBIOS: "MACBOOK-PRO", description: "MacBook Pro")
            let kept = originals
            XCTAssertFalse(HelperFixes.keepSMBOriginalsAfterUpdate(after, in: &originals, at: t0 + 60))
            XCTAssertEqual(originals, kept)
            let back = smbSteps(originals, after)
            XCTAssertEqual(back.map(\.value), netBIOS == nil ? [.absent, .absent] : [.text("ANNAS-MBP"), .text("Anna's MacBook Pro")])
        }
    }
}

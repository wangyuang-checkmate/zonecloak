import XCTest
@testable import ZCCore

/// 0.4.6 (spec §2.4): the generic computer name covers the SMB server's NetBIOS name and its
/// description too. The spike (Q7) found both in /Library/Preferences/SystemConfiguration/
/// com.apple.smb.server.plist, readable by any app; netbiosd sets them after a change of the
/// computer name or the local host name within 10 s by itself, and does not set them back when
/// the name is restored. So their originals are recorded before the first change of a name, and a
/// value netbiosd derived from the generic name counts as the helper's own when it is taken back.
final class SMBNames046Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000

    private func mac(netBIOS: String? = "ANNAS-MBP", description: String? = "Anna's MacBook Pro") -> FixFacts {
        var facts = FixFacts(uplinkHasIPv4: true,
                             names: FixFacts.Names(computerName: "Anna's MacBook Pro", localHostName: "Annas-MacBook-Pro", hostName: nil),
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

    // MARK: - The generic NetBIOS form

    func testTheNetBIOSFormOfAGenericNameIsUpperCaseLettersDigitsAndHyphensOfAtMost15() {
        XCTAssertEqual(FixPlan.netBIOSName(fromGeneric: "MacBook Pro"), "MACBOOK-PRO")
        XCTAssertEqual(FixPlan.netBIOSName(fromGeneric: "Mac"), "MAC")
        XCTAssertEqual(FixPlan.netBIOSName(fromGeneric: "Mac mini"), "MAC-MINI")
        XCTAssertEqual(FixPlan.netBIOSName(fromGeneric: "MacBook Pro Studio Air"), "MACBOOK-PRO-STU")
        // No hyphen at the end after the cut.
        XCTAssertEqual(FixPlan.netBIOSName(fromGeneric: "MacBook Neo Air"), "MACBOOK-NEO-AIR")
        XCTAssertEqual(FixPlan.netBIOSName(fromGeneric: "abcdefghijklmn op"), "ABCDEFGHIJKLMN")
        for name in ["MacBook Pro", "iMac", "Mac Studio", "x y z", "", "张三的 Mac"] {
            let form = FixPlan.netBIOSName(fromGeneric: name)
            XCTAssertLessThanOrEqual(form.count, 15)
            XCTAssertFalse(form.isEmpty)
            XCTAssertTrue(form.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }, form)
            XCTAssertFalse(form.hasPrefix("-") || form.hasSuffix("-"), form)
        }
    }

    /// What netbiosd made of the generic names counts as the helper's own [unverified: the exact
    /// form netbiosd derives; the set covers the plausible spellings].
    func testWhatCountsAsOurs() {
        let ours = FixPlan.smbOurs(generic: "MacBook Pro")
        XCTAssertTrue(ours.contains("MACBOOK-PRO"))
        XCTAssertTrue(ours.contains("MacBook Pro"))
        XCTAssertTrue(ours.contains("MacBook-Pro"))
        XCTAssertFalse(ours.contains("ANNAS-MBP"))
        XCTAssertTrue(FixPlan.isSMBOurs("MACBOOK-PRO-2", generic: "MacBook Pro"), "numbered after another device took the name")
        XCTAssertTrue(FixPlan.isSMBOurs("MacBook Pro (2)", generic: "MacBook Pro"))
        XCTAssertFalse(FixPlan.isSMBOurs("MACBOOK-PRO-02", generic: "MacBook Pro"))
        XCTAssertFalse(FixPlan.isSMBOurs("Anna's MacBook Pro", generic: "MacBook Pro"))
    }

    // MARK: - The plan

    func testThePlanSetsBothAfterTheNames() {
        let steps = FixPlan.plan(current: mac(), wanted: [.genericComputerName], exitCountry: nil)
        XCTAssertEqual(steps.map(\.target), [.computerName, .localHostName, .hostName, .smbNetBIOSName, .smbServerDescription])
        XCTAssertEqual(steps[3], FixStep(fix: .genericComputerName, target: .smbNetBIOSName, original: .text("ANNAS-MBP"), value: .text("MACBOOK-PRO")))
        XCTAssertEqual(steps[4].value, .text("MacBook Pro"))
        XCTAssertTrue(HelperFixes.waitsForNetbiosd(steps))
        XCTAssertFalse(HelperFixes.waitsForNetbiosd(Array(steps.prefix(3))))
        XCTAssertEqual(HelperFixes.netbiosdFollow, 10)
    }

    /// What netbiosd derived from the generic name is left as it is: no churn, no second write.
    func testADerivedGenericValueIsNoStep() {
        var facts = applied(mac(), FixPlan.plan(current: mac(), wanted: [.genericComputerName], exitCountry: nil))
        facts.smbNames = FixFacts.SMBNames(netBIOSName: "MacBook-Pro", serverDescription: "MacBook Pro")
        XCTAssertEqual(FixPlan.plan(current: facts, wanted: [.genericComputerName], exitCountry: nil), [])
    }

    /// A key that is not there is not created: netbiosd derives what it needs from the generic name.
    func testAnAbsentKeyIsNotWritten() {
        let steps = FixPlan.plan(current: mac(netBIOS: nil, description: nil), wanted: [.genericComputerName], exitCountry: nil)
        XCTAssertEqual(steps.map(\.target), [.computerName, .localHostName, .hostName])
    }

    /// Unreadable SMB keys never hold the names back.
    func testUnreadableSMBKeysLeaveTheNamesToGo() {
        var facts = mac()
        facts.smbNames = nil
        let steps = FixPlan.plan(current: facts, wanted: [.genericComputerName], exitCountry: nil)
        XCTAssertEqual(steps.map(\.target), [.computerName, .localHostName, .hostName])
        XCTAssertEqual(FixPlan.blockers(current: facts, wanted: [.genericComputerName], exitCountry: nil), [])
        XCTAssertNil(facts.value(of: .smbNetBIOSName))
        XCTAssertEqual(mac(netBIOS: nil).value(of: .smbNetBIOSName), .absent)
    }

    // MARK: - Record before write

    /// The SMB originals are recorded with the first change of a name, even where no SMB step is
    /// planned yet: netbiosd changes them by itself once the name changed, and what it writes is
    /// no original.
    func testTheOriginalsAreRecordedWithTheFirstNameChange() {
        let facts = mac(netBIOS: nil, description: "Anna's MacBook Pro")
        let steps = FixPlan.plan(current: facts, wanted: [.genericComputerName], exitCountry: nil)
        var originals = HelperOriginals()
        XCTAssertTrue(HelperFixes.keepOriginals(of: Array(steps.prefix(1)), facts: facts, in: &originals, at: t0))
        XCTAssertNotNil(originals.smbNetBIOSName)
        XCTAssertNil(originals.smbNetBIOSName?.value, "the key was not there: restoring removes it")
        XCTAssertEqual(originals.smbServerDescription?.value, "Anna's MacBook Pro")
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: originals).map(\.target), [.computerName, .smbServerDescription])

        // netbiosd followed: a later reading's value is never recorded over them.
        var later = applied(facts, Array(steps.prefix(3)))
        later.smbNames = FixFacts.SMBNames(netBIOSName: "MACBOOK-PRO", serverDescription: "Someone's")
        let again = FixPlan.plan(current: later, wanted: [.genericComputerName], exitCountry: nil)
        XCTAssertEqual(again.map(\.target), [.smbServerDescription])
        XCTAssertFalse(HelperFixes.keepOriginals(of: again, facts: later, in: &originals, at: t0 + 10))
        XCTAssertEqual(originals.smbServerDescription?.value, "Anna's MacBook Pro")
    }

    func testAnSMBStepWithoutItsOriginalIsNotCarriedOut() {
        let steps = FixPlan.plan(current: mac(), wanted: [.genericComputerName], exitCountry: nil)
        var originals = HelperOriginals()
        originals.computerName = .init(value: "x", at: t0)
        XCTAssertFalse(HelperFixes.originalsKept(for: steps, in: originals).contains { $0.target == .smbNetBIOSName })
    }

    // MARK: - Three-way restore

    func testRestoreTakesBackOursAndWhatNetbiosdDerivedAfterTheNames() {
        let before = mac()
        let steps = FixPlan.plan(current: before, wanted: [.genericComputerName], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0)
        var now = applied(before, steps)
        // netbiosd wrote its own form of the generic name over the helper's.
        now.smbNames?.netBIOSName = "MacBook-Pro"
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        let restore = FixPlan.restore(record: record, current: now)
        XCTAssertEqual(restore.steps.map(\.target), [.computerName, .localHostName, .hostName, .smbNetBIOSName, .smbServerDescription],
                       "the names first, then the SMB keys")
        let back = applied(now, restore.steps)
        XCTAssertEqual(back.smbNames, FixFacts.SMBNames(netBIOSName: "ANNAS-MBP", serverDescription: "Anna's MacBook Pro"))
        HelperFixes.forget(restore.forget, remaining: record, in: &originals)
        XCTAssertNil(originals.smbNetBIOSName)
        XCTAssertNil(originals.smbServerDescription)
    }

    func testAValueTheUserSetSinceIsTheirs() {
        let before = mac()
        let steps = FixPlan.plan(current: before, wanted: [.genericComputerName], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0)
        var now = applied(before, steps)
        now.smbNames?.serverDescription = "Office printer share"
        let restore = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: now), current: now)
        XCTAssertEqual(restore.conflicts.map(\.target), [.smbServerDescription])
        XCTAssertTrue(restore.steps.contains { $0.target == .smbNetBIOSName })
    }

    func testAnAbsentOriginalIsRemovedAgain() {
        let before = mac(netBIOS: nil)
        let steps = FixPlan.plan(current: before, wanted: [.genericComputerName], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0)
        var now = applied(before, steps)
        now.smbNames?.netBIOSName = "MACBOOK-PRO"
        let restore = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: now), current: now)
        let step = restore.steps.first { $0.target == .smbNetBIOSName }
        XCTAssertEqual(step?.value, .absent)
        XCTAssertEqual(step.flatMap(HelperFixes.command(for:)),
                       .run(path: "/usr/bin/defaults", arguments: ["delete", "/Library/Preferences/SystemConfiguration/com.apple.smb.server", "NetBIOSName"]))
        // Never touched since the original was recorded: forgotten, nothing written.
        let untouched = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: before), current: before)
        XCTAssertFalse(untouched.steps.contains { $0.target == .smbNetBIOSName })
        XCTAssertTrue(untouched.forget.contains(.smbNetBIOSName))
    }

    func testCommandsWriteThePlistAsRoot() {
        let write = FixStep(fix: .genericComputerName, target: .smbServerDescription, original: .absent, value: .text("MacBook Pro"))
        XCTAssertEqual(HelperFixes.command(for: write),
                       .run(path: "/usr/bin/defaults", arguments: ["write", "/Library/Preferences/SystemConfiguration/com.apple.smb.server",
                                                                    "ServerDescription", "-string", "MacBook Pro"]))
    }

    // MARK: - The record

    /// A record without them is the same bytes as before; one with them round-trips; an older
    /// helper keeps them unread (`unknownItems`), and so does this one with a shape it cannot read.
    func testTheOriginalsRoundTripAndAreLeftOutWhenNone() throws {
        let empty = try JSONEncoder().encode(HelperOriginals())
        XCTAssertFalse(String(decoding: empty, as: UTF8.self).contains("smb"))
        var originals = HelperOriginals()
        originals.smbNetBIOSName = .init(value: nil, at: t0)
        originals.smbServerDescription = .init(value: "Anna's MacBook Pro", at: t0)
        let data = try JSONEncoder().encode(originals)
        XCTAssertEqual(try JSONDecoder().decode(HelperOriginals.self, from: data), originals)
        let odd = Data(#"{"ipv6Modes":{},"smbNetBIOSName":{"value":42,"later":true}}"#.utf8)
        let read = try JSONDecoder().decode(HelperOriginals.self, from: odd)
        XCTAssertNil(read.smbNetBIOSName)
        XCTAssertNotNil(read.unknownItems["smbNetBIOSName"])
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(read), as: UTF8.self).contains("later"))
    }

    func testNoValueInDescriptions() {
        let facts = mac()
        XCTAssertFalse(facts.description.contains("ANNAS"))
        XCTAssertFalse(String(describing: facts.smbNames!).contains("Anna"))
        XCTAssertTrue(Mirror(reflecting: facts.smbNames!).children.isEmpty)
        XCTAssertFalse(FixTarget.smbNetBIOSName.description.contains("ANNAS"))
    }

    /// The window says so in the fix's row.
    func testTheFixRowMentionsTheWindowsNetworkName() {
        XCTAssertTrue(Strings.text(.fdName, .zhHans).contains("NetBIOS"))
        XCTAssertTrue(Strings.text(.fdName, .en).contains("NetBIOS"))
    }
}

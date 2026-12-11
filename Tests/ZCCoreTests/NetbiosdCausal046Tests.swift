import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6, z3 on macOS 27 (main f0a6c8c0): before install netbiosd had set the NetBIOS name for the
/// field's computer name to a value of 15 upper-case characters with hyphens that is no spelling of
/// that name at all (`netBIOSShape` upper-hyphen-notOfName-15), and after the uninstall's restore it
/// set the same value again. No rule of shape can tell it from a person's. What the helper does see
/// is when it changed: in netbiosd's follow of the names the restore itself just wrote back.
///
/// C1. A key whose value changed between the reading before the names were written back and the
/// reading once netbiosd settled (`HelperFixes.netbiosdWrote`) holds netbiosd's doing, and the
/// recorded original goes back over it (`HelperFixes.fixRecord(…, netbiosdWrote:)`). A key that did
/// not change keeps the rule of shape (`smbHeldOurs`).
/// C2. After the original was written back, a value other than the original read within netbiosd's
/// follow is netbiosd's as well (`smbRewrite(…, withinFollow: true)`), written over at most
/// `smbRewriteLimit` more times.
///
/// Fail on f0a6c8c0 (they do not compile there: the parameters are new).
final class NetbiosdCausal046Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let field = "Jane Appleseed's MacBook Pro"
    private let fieldLocal = "Jane-Appleseeds-MacBook-Pro"
    private let written = "JANE-APPLESEEDS"
    private let description = "Jane Appleseed's Files"
    /// Made up, in the shape z3 recorded: no spelling of the name.
    private let netbiosdOwn = "RUNNER-7Q2K9X4W"

    private func setUp(found: String?) -> (HelperOriginals, FixFacts) {
        var originals = HelperOriginals()
        originals.smbNetBIOSName = .init(value: written, at: t0)
        originals.smbServerDescription = .init(value: description, at: t0)
        originals.smbNamesAtRecording = SMBRecordingNames(computerName: field, localHostName: fieldLocal)
        var facts = FixFacts(uplinkHasIPv4: true,
                             names: FixFacts.Names(computerName: field, localHostName: fieldLocal, hostName: nil),
                             modelFamily: "MacBook Pro")
        facts.smbNames = FixFacts.SMBNames(netBIOSName: found, serverDescription: description)
        return (originals, facts)
    }

    func testAKeyNetbiosdChangedAfterTheNamesWentBackGetsItsOriginal() {
        let (originals, facts) = setUp(found: netbiosdOwn)
        let record = HelperFixes.fixRecord(originals: originals, current: facts, netbiosdWrote: [.smbNetBIOSName])
        let plan = FixPlan.restore(record: record, current: facts, fixes: [.genericComputerName])
        XCTAssertEqual(plan.conflicts.map(\.target), [])
        XCTAssertTrue(plan.steps.contains { $0.target == .smbNetBIOSName && $0.value == .text(written) })
    }

    func testAKeyThatDidNotChangeKeepsTheRuleOfShape() {
        let (originals, facts) = setUp(found: netbiosdOwn)
        for wrote in [[], [FixTarget.smbServerDescription]] as [Set<FixTarget>] {
            let record = HelperFixes.fixRecord(originals: originals, current: facts, netbiosdWrote: wrote)
            let plan = FixPlan.restore(record: record, current: facts, fixes: [.genericComputerName])
            XCTAssertEqual(plan.conflicts.map(\.target), [.smbNetBIOSName])
            XCTAssertFalse(plan.steps.contains { $0.target == .smbNetBIOSName })
        }
        // The default is the rule of shape alone, as before.
        let plan = FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: facts), current: facts,
                                   fixes: [.genericComputerName])
        XCTAssertEqual(plan.conflicts.map(\.target), [.smbNetBIOSName])
    }

    func testTheOriginalReadAfterTheFollowIsBackAsItWas() {
        let (originals, facts) = setUp(found: written)
        let record = HelperFixes.fixRecord(originals: originals, current: facts, netbiosdWrote: [.smbNetBIOSName])
        let plan = FixPlan.restore(record: record, current: facts, fixes: [.genericComputerName])
        XCTAssertFalse(plan.steps.contains { $0.target == .smbNetBIOSName })
        XCTAssertEqual(plan.conflicts.map(\.target), [])
    }

    func testWhatNetbiosdWroteIsTheKeysThatChangedAndStillHoldAValue() {
        let before = FixFacts.SMBNames(netBIOSName: "MACBOOK-PRO", serverDescription: "MacBook Pro")
        XCTAssertEqual(HelperFixes.netbiosdWrote(before: before, after: FixFacts.SMBNames(netBIOSName: netbiosdOwn, serverDescription: "MacBook Pro")),
                       [.smbNetBIOSName])
        XCTAssertEqual(HelperFixes.netbiosdWrote(before: before, after: FixFacts.SMBNames(netBIOSName: netbiosdOwn, serverDescription: field)),
                       [.smbNetBIOSName, .smbServerDescription])
        XCTAssertEqual(HelperFixes.netbiosdWrote(before: before, after: before), [])
        // A key gone is nobody's write to take for netbiosd's; nothing read is nothing known.
        XCTAssertEqual(HelperFixes.netbiosdWrote(before: before, after: FixFacts.SMBNames(netBIOSName: nil, serverDescription: "MacBook Pro")), [])
        XCTAssertEqual(HelperFixes.netbiosdWrote(before: nil, after: before), [])
        XCTAssertEqual(HelperFixes.netbiosdWrote(before: before, after: nil), [])
        // Set where it was not: netbiosd's too.
        XCTAssertEqual(HelperFixes.netbiosdWrote(before: FixFacts.SMBNames(netBIOSName: nil, serverDescription: "MacBook Pro"),
                                                 after: FixFacts.SMBNames(netBIOSName: netbiosdOwn, serverDescription: "MacBook Pro")),
                       [.smbNetBIOSName])
    }

    func testAfterTheWriteAnyOtherValueWithinTheFollowIsWrittenOverAgain() {
        XCTAssertTrue(HelperFixes.smbRewrite(original: written, found: netbiosdOwn, generic: "MacBook Pro", namesAtRecording: nil, withinFollow: true))
        XCTAssertFalse(HelperFixes.smbRewrite(original: written, found: netbiosdOwn, generic: "MacBook Pro", namesAtRecording: nil))
        XCTAssertFalse(HelperFixes.smbRewrite(original: written, found: written, generic: "MacBook Pro", namesAtRecording: nil, withinFollow: true))
        XCTAssertFalse(HelperFixes.smbRewrite(original: written, found: nil, generic: "MacBook Pro", namesAtRecording: nil, withinFollow: true))
        let step = FixStep(fix: .genericComputerName, target: .smbNetBIOSName, original: .text("MACBOOK-PRO"), value: .text(written))
        let found = FixFacts.SMBNames(netBIOSName: netbiosdOwn, serverDescription: description)
        XCTAssertEqual(HelperFixes.smbRewrites(written: [step], found: found, generic: "MacBook Pro", namesAtRecording: nil,
                                               rewritten: [:], withinFollow: true), [step])
        XCTAssertEqual(HelperFixes.smbRewrites(written: [step], found: found, generic: "MacBook Pro", namesAtRecording: nil,
                                               rewritten: [.smbNetBIOSName: HelperFixes.smbRewriteLimit], withinFollow: true), [])
    }
}

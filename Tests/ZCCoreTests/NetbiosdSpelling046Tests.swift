import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6, z3 on macOS 27 (main 1c985373): after the uninstall's restore the NetBIOS name read as
/// netbiosd had spelled the restored computer name before install, and the helper logged it as
/// "changed by somebody since". Before install the key had settled on a value that is none of
/// `FixPlan.smbOurs`'s forms of that name: netbiosd's spelling of a name with an apostrophe and
/// more than 15 characters is not the local host name's [需核实: its exact spelling; the CI records
/// only a label of its shape]. A value netbiosd derives of a name is that name's letters and digits
/// in order, from its start, in either case, with whatever separators, cut near NetBIOS's 15
/// characters (`FixPlan.netbiosdDerives`); the recorded original goes back over it.
///
/// `testNetbiosdsSpellingOfTheRecordedNameIsWrittenOver` fails on 1c985373 for every spelling but
/// the local host name's.
final class NetbiosdSpelling046Tests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let field = "Jane Appleseed's MacBook Pro"
    private let fieldLocal = "Jane-Appleseeds-MacBook-Pro"
    private let written = "JANE-APPLESEEDS"
    private let description = "Jane Appleseed's Files"

    /// Protected with the SMB originals recorded under the field's names, the names back since.
    private func namesBack(netBIOS: String?, description found: String?) -> (HelperOriginals, FixFacts) {
        var originals = HelperOriginals()
        originals.smbNetBIOSName = .init(value: written, at: t0)
        originals.smbServerDescription = .init(value: description, at: t0)
        originals.smbNamesAtRecording = SMBRecordingNames(computerName: field, localHostName: fieldLocal)
        var facts = FixFacts(uplinkHasIPv4: true,
                             names: FixFacts.Names(computerName: field, localHostName: fieldLocal, hostName: nil),
                             modelFamily: "MacBook Pro")
        facts.smbNames = FixFacts.SMBNames(netBIOSName: netBIOS, serverDescription: found)
        return (originals, facts)
    }

    private func restore(_ originals: HelperOriginals, _ current: FixFacts) -> FixRestore {
        FixPlan.restore(record: HelperFixes.fixRecord(originals: originals, current: current), current: current,
                        fixes: [.genericComputerName])
    }

    func testNetbiosdsSpellingOfTheRecordedNameIsWrittenOver() {
        for spelling in ["Jane Appleseeds", "Jane Appleseed'", "Jane Appleseed", "JANE APPLESEEDS", "jane appleseeds",
                         "Jane_Appleseeds", "Jane-Appleseeds", "JANE APPLESEE-2"] {
            let (originals, facts) = namesBack(netBIOS: spelling, description: description)
            let plan = restore(originals, facts)
            XCTAssertEqual(plan.conflicts.map(\.target), [], spelling)
            XCTAssertTrue(plan.steps.contains { $0.target == .smbNetBIOSName && $0.value == .text(written) }, spelling)
            // The same with the names unread (a stop): judged by the names at the recording.
            var stop = FixFacts(uplinkHasIPv4: false, modelFamily: "MacBook Pro")
            stop.smbNames = facts.smbNames
            XCTAssertTrue(restore(originals, stop).steps.contains { $0.target == .smbNetBIOSName && $0.value == .text(written) }, spelling)
        }
    }

    func testAValueOfAnotherShapeIsStillThePersons() {
        for theirs in ["JANE", "Jane Apple", "OFFICE-PC", "Jane's Files", "APPLESEEDS", "Jane Appleseeds X"] {
            let (originals, facts) = namesBack(netBIOS: theirs, description: description)
            let plan = restore(originals, facts)
            XCTAssertEqual(plan.conflicts.map(\.target), [.smbNetBIOSName], theirs)
            XCTAssertFalse(plan.steps.contains { $0.target == .smbNetBIOSName }, theirs)
        }
    }

    func testTheGenericNamesSpellingsAreTheHelpers() {
        for spelling in ["MacBook Pro", "MACBOOK PRO", "Macbook-Pro", "MACBOOK_PRO", "MACBOOK-PRO-2", "MacBook Pro (2)"] {
            XCTAssertTrue(FixPlan.isSMBOurs(spelling, generic: "MacBook Pro"), spelling)
        }
        for theirs in ["MACBOOK-PRO-02", "Anna's MacBook Pro", "MACBOOK", "MacBook Pro Max", "MAC"] {
            XCTAssertFalse(FixPlan.isSMBOurs(theirs, generic: "MacBook Pro"), theirs)
        }
        // A value the person set is recorded as theirs.
        XCTAssertEqual(HelperFixes.smbOriginal(written, generic: "MacBook Pro", namesOurs: false), .value(written))
    }

    func testDerivationNeedsTheWholeNameOrNetBIOSsCut() {
        XCTAssertTrue(FixPlan.netbiosdDerives("Mac mini", from: "Mac mini"))
        XCTAssertTrue(FixPlan.netbiosdDerives("MAC-MINI", from: "Mac mini"))
        XCTAssertFalse(FixPlan.netbiosdDerives("MAC", from: "Mac mini"))
        XCTAssertFalse(FixPlan.netbiosdDerives("", from: "Mac mini"))
        XCTAssertFalse(FixPlan.netbiosdDerives("Jane Appleseeds MacBook Pro", from: field), "longer than NetBIOS allows")
        XCTAssertTrue(FixPlan.netbiosdDerives("Jane Appleseed", from: field))
        XCTAssertFalse(FixPlan.netbiosdDerives("Jane Apple", from: field), "cut well before 15")
    }
}

import XCTest
@testable import ZCCore

/// The link to the helper, the helper's self-test verdicts in its status, and the agent's words.
final class AgentLinkAndTextTests: XCTestCase {

    // MARK: - The helper link

    func testOnlyAPinOfFortyHexDigitsGivesARequirement() {
        let pin = String(repeating: "aB3", count: 13) + "c"
        XCTAssertEqual(AgentHelperLink.requirement(pinText: pin + "\n"), "cdhash H\"" + pin.lowercased() + "\"")
        let bad = ["", "abc", String(repeating: "g", count: 40), String(repeating: "a", count: 41),
                   "\"; anchor apple; \"" + String(repeating: "a", count: 22)]
        for text in bad { XCTAssertNil(AgentHelperLink.requirement(pinText: text), text) }
    }

    func testThePinFileIsBelievedOnlyWhenItIsRootsAndNobodyElseCanWriteIt() {
        XCTAssertTrue(AgentHelperLink.pinFileIsTrusted(ownerUID: 0, mode: 0o100644, isRegularFile: true))
        XCTAssertFalse(AgentHelperLink.pinFileIsTrusted(ownerUID: 501, mode: 0o100644, isRegularFile: true))
        XCTAssertFalse(AgentHelperLink.pinFileIsTrusted(ownerUID: 0, mode: 0o100664, isRegularFile: true))
        XCTAssertFalse(AgentHelperLink.pinFileIsTrusted(ownerUID: 0, mode: 0o100646, isRegularFile: true))
        XCTAssertFalse(AgentHelperLink.pinFileIsTrusted(ownerUID: 0, mode: 0o120644, isRegularFile: false))
    }

    func testEveryRequestHasATimeLimitAndTheAdministratorsDialogTheLongest() {
        XCTAssertEqual(AgentHelperLink.timeout(for: .status), 5)
        XCTAssertEqual(AgentHelperLink.timeout(for: .heartbeat(AgentReport(version: "0.3.0", exit: .unconfirmed))), 5)
        XCTAssertEqual(AgentHelperLink.timeout(for: .selfTest), 60)
        // As long as the helper waits for the dialog (field review W6).
        XCTAssertEqual(AgentHelperLink.timeout(for: .setEnabled(false)), 3600)
        XCTAssertEqual(AgentHelperLink.machService, "dev.lumen.helper")
    }

    // MARK: - The self-test's verdicts in the status

    private func status(selfTest: [String: String]?) -> HelperStatus {
        HelperStatus(record: HelperRecord(), lock: LockState(frozen: false, since: 0), exit: .unconfirmed, fixes: [:], cannotHide: [],
                     selfTest: selfTest)
    }

    func testTheSelfTestsVerdictsTravelInTheStatusAndAreOptional() throws {
        let with = status(selfTest: ["systemIntegrity": "pass", "preboot": "attention"])
        let data = try HelperChannel.encode(HelperReply.status(with))
        XCTAssertEqual(try HelperChannel.decodeReply(data), .status(with))
        let without = status(selfTest: nil)
        let plain = try HelperChannel.encode(HelperReply.status(without))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("selfTest"))
        XCTAssertEqual(try HelperChannel.decodeReply(plain), .status(without))
    }

    func testVerdictsThatAreNotWordsAreRefused() throws {
        // Made here: anything but short words is dropped before it can be sent.
        XCTAssertNil(status(selfTest: ["preboot": "Asia/Tokyo"]).selfTest)
        let many = Dictionary(uniqueKeysWithValues: (0..<17).map { ("check" + String(UnicodeScalar(97 + $0)!), "pass") })
        XCTAssertNil(status(selfTest: many).selfTest)
        // Read from the wire: the whole status is refused.
        let good = String(decoding: try HelperChannel.encode(HelperReply.status(status(selfTest: ["preboot": "pass"]))), as: UTF8.self)
        let bad = good.replacingOccurrences(of: "\"pass\"", with: "\"203.0.113.7\"")
        XCTAssertThrowsError(try HelperChannel.decodeReply(Data(bad.utf8)))
    }

    // MARK: - The agent's words

    func testEveryTextHasBothLanguagesWithTheSamePlaceholders() {
        for key in AgentTextKey.allCases {
            let (zh, en) = AgentText.template(key)
            XCTAssertFalse(zh.isEmpty, "\(key)")
            XCTAssertFalse(en.isEmpty, "\(key)")
            XCTAssertEqual(Strings.parameters(of: zh), Strings.parameters(of: en), "\(key)")
        }
        XCTAssertEqual(AgentText.text(.restoreAgentDone, .en, ["count": "2"]), "2 change(s) ZoneCloak made in your own settings undone.")
    }

    func testTheStatusTextSaysWhatHoldsAndWhatToDo() {
        var record = HelperRecord()
        record.acceptedZone = "Asia/Tokyo"
        record.protectedApps = [ProtectedApp(bundleID: "com.google.Chrome", bundlePath: "/Applications/Google Chrome.app")]
        let helper = HelperStatus(record: record, lock: LockState(frozen: true, reasons: [.noTunnel, .exitUnconfirmed], since: 0),
                                  exit: .unconfirmed, fixes: [:], cannotHide: [])
        let snapshot = ProtectionSnapshot(helper: helper, client: nil, exit: .unconfirmed, dnsFakeIP: nil, helperSilentFor: 2)
        for language in Language.allCases {
            let text = AgentStatus.text(snapshot, client: nil, dnsFakeIP: nil, protectedApps: 1, restart: [], silentFor: 2, language: language)
            XCTAssertTrue(text.contains("noTunnel"), "\(language)")
            XCTAssertFalse(text.contains("Tokyo"))
            XCTAssertFalse(text.contains("Chrome"))
        }
        let english = AgentStatus.text(snapshot, client: nil, dnsFakeIP: nil, protectedApps: 1, restart: [], silentFor: 2, language: .en)
        XCTAssertTrue(english.hasPrefix("Frozen"))
        XCTAssertTrue(english.contains("turn on TUN"))
    }
}

import XCTest
@testable import ZCCore

/// Protocol 2 between agent and helper (spec v2 §2.2): the agent's report in the heartbeat, the
/// session requests, an administrator's authorisation on every administrative request, and the
/// status the window is built from. Strict on the wire, every field checked, nothing printed that
/// names a zone, a node, an app or the authorisation.
final class HelperProtocolTests: XCTestCase {
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Asia/Kolkata", "Europe/Berlin"])
    private let userHome = "/Users/alice"
    private let auth = AdminAuthorization(externalForm: Data((0..<32).map { UInt8($0) }))

    private func report(_ exit: ExitState = .confirmed("Asia/Tokyo"), client: ClientSummary? = nil, dnsFakeIP: Bool? = true,
                        pids: [Int32] = [4_321, 4_322], location: Bool? = false, version: String = "0.3.0") -> AgentReport {
        AgentReport(version: version, exit: exit, client: client, dnsFakeIP: dnsFakeIP, launchedPids: pids, locationServicesEnabled: location)
    }

    private let readClient = ClientSummary(status: .read, mode: .global, tunEnabled: true, globalEndsDirect: false, nodeEpoch: 7)

    private func decode(_ text: String) throws -> HelperRequest {
        try HelperChannel.decodeRequest(Data(text.utf8), catalog: catalog, userHome: userHome)
    }

    private func problem(_ request: HelperRequest) -> HelperMessageError? {
        do {
            try request.validate(catalog: catalog, userHome: userHome)
            return nil
        } catch {
            return error as? HelperMessageError
        }
    }

    private func printouts(_ value: Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), String(reflecting: value), "\([value])", "\(Optional(value) as Any)", dumped]
    }

    private func status(lock: LockState? = nil, exit: ExitState = .confirmed("Asia/Tokyo")) -> HelperStatus {
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 1)
        record.acceptedZone = "Asia/Tokyo"
        record.ownerUID = 501
        record.protectedApps = [ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app",
                                             resolvedBundlePath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
                                             resolvedExecutable: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari")]
        return HelperStatus(record: record, lock: lock ?? LockState(frozen: true, reasons: [.dnsUnknown, .locationServicesOn], since: 100),
                            exit: exit, fixes: [.locationServicesOff: .cannotOnThisMac, .cityKeysRemoved: .applied, .automaticZoneOff: .notWanted],
                            cannotHide: [.unifiedLogOffsets, .helperVisible, .prebootStale, .helperVisible])
    }

    // MARK: - The agent's report

    func testTheHeartbeatCarriesTheWholeReportAcrossTheChannel() throws {
        for request in [HelperRequest.heartbeat(report(client: readClient)),
                        .heartbeat(report(.unconfirmed, client: nil, dnsFakeIP: nil, pids: [], location: nil)),
                        .heartbeat(report(.direct, client: ClientSummary(status: .locked, nodeEpoch: 0))),
                        .heartbeat(report(.unstable, client: ClientSummary(status: .read, mode: .rule, tunEnabled: nil, nodeEpoch: 2))),
                        .heartbeat(report(.stoppedFollowing, client: ClientSummary(status: .noInterface, nodeEpoch: 0)))] {
            XCTAssertEqual(try HelperChannel.decodeRequest(try HelperChannel.encode(request), catalog: catalog, userHome: userHome), request)
        }
    }

    func testTheReportsWireFormIsExact() throws {
        let text = String(decoding: try HelperChannel.encode(.heartbeat(report(client: readClient))), as: UTF8.self)
        XCTAssertEqual(text, #"{"report":{"client":{"globalEndsDirect":false,"mode":"global","nodeEpoch":7,"status":"read","tunEnabled":true},"#
                       + #""dnsFakeIP":true,"exit":{"state":"confirmed","zone":"Asia/Tokyo"},"launchedPids":[4321,4322],"#
                       + #""locationServicesEnabled":false,"version":"0.3.0"},"request":"heartbeat"}"#)
        // What the agent does not know is left out.
        let bare = String(decoding: try HelperChannel.encode(.heartbeat(report(.unconfirmed, dnsFakeIP: nil, pids: [], location: nil))),
                          as: UTF8.self)
        XCTAssertEqual(bare, #"{"report":{"exit":{"state":"unconfirmed"},"launchedPids":[],"version":"0.3.0"},"request":"heartbeat"}"#)
        XCTAssertEqual(String(decoding: try HelperChannel.encode(.heartbeat(report(.stoppedFollowing, dnsFakeIP: nil, pids: [], location: nil))),
                              as: UTF8.self),
                       #"{"report":{"exit":{"state":"stoppedFollowing"},"launchedPids":[],"version":"0.3.0"},"request":"heartbeat"}"#)
        // The client's "none" on the wire.
        let none = String(decoding: try HelperChannel.encode(.heartbeat(report(client: ClientSummary(status: .noInterface, nodeEpoch: 1)))),
                          as: UTF8.self)
        XCTAssertTrue(none.contains(#""status":"none""#), none)
    }

    func testAReportOfAnyOtherShapeIsMalformed() {
        let bad = [
            #"{"request":"heartbeat","agentVersion":"0.3.0"}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"unconfirmed"}}}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"unconfirmed"},"launchedPids":[],"extra":1}}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"confirmed"},"launchedPids":[]}}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"unconfirmed","zone":"Asia/Tokyo"},"launchedPids":[]}}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"Confirmed","zone":"Asia/Tokyo"},"launchedPids":[]}}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":"unconfirmed","launchedPids":[]}}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"unconfirmed"},"launchedPids":[1.5]}}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"unconfirmed"},"launchedPids":[9999999999]}}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"unconfirmed"},"launchedPids":[],"dnsFakeIP":"yes"}}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"unconfirmed"},"launchedPids":[],"client":{"status":"read"}}}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"unconfirmed"},"launchedPids":[],"#
                + #""client":{"status":"open","globalEndsDirect":false,"nodeEpoch":1}}}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"unconfirmed"},"launchedPids":[],"#
                + #""client":{"status":"read","mode":"script","globalEndsDirect":false,"nodeEpoch":1}}}"#,
            #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"unconfirmed"},"launchedPids":[],"#
                + #""client":{"status":"read","mode":"global","globalEndsDirect":false,"nodeEpoch":1,"node":"Tokyo 01"}}}"#,
        ]
        for text in bad {
            XCTAssertThrowsError(try decode(text), text) { error in
                XCTAssertEqual(error as? HelperMessageError, .malformed, text)
            }
        }
    }

    func testEveryFieldOfTheReportIsChecked() {
        XCTAssertNil(problem(.heartbeat(report(client: readClient))))
        XCTAssertEqual(problem(.heartbeat(report(version: "0.3.0 beta"))), .version)
        // A confirmed exit names a zone this Mac has.
        XCTAssertEqual(problem(.heartbeat(report(.confirmed("Asia/Atlantis")))), .zone)
        XCTAssertEqual(problem(.heartbeat(report(.confirmed("GMT+8")))), .zone)
        XCTAssertNil(problem(.heartbeat(report(.confirmed("Asia/Calcutta")))), "another name of a zone this Mac has")
        // A client that was not read says no mode, no TUN state and nothing of GLOBAL; one that was
        // read says its mode; the counter never goes below zero.
        let contradictions = [
            ClientSummary(status: .locked, mode: .global, nodeEpoch: 1),
            ClientSummary(status: .noInterface, tunEnabled: true, nodeEpoch: 1),
            ClientSummary(status: .conflicting, globalEndsDirect: true, nodeEpoch: 1),
            ClientSummary(status: .read, mode: nil, tunEnabled: true, nodeEpoch: 1),
            ClientSummary(status: .read, mode: .global, tunEnabled: true, nodeEpoch: -1),
        ]
        for client in contradictions {
            XCTAssertEqual(problem(.heartbeat(report(client: client))), .client, "\(client)")
        }
        // At most 64 processes, each above launchd, each once.
        XCTAssertNil(problem(.heartbeat(report(pids: (2...65).map { Int32($0) }))))
        XCTAssertEqual(problem(.heartbeat(report(pids: (2...66).map { Int32($0) }))), .pids)
        for pids in [[1], [0], [-1], [5, 1], [Int32.min]] as [[Int32]] {
            XCTAssertEqual(problem(.heartbeat(report(pids: pids))), .pids, "\(pids)")
        }
        XCTAssertEqual(problem(.heartbeat(report(pids: [7, 8, 7]))), .duplicate)
    }

    func testTheSummaryOfAnObservationKeepsTheNodeToTheAgent() {
        let state = ClientState(mode: .global, tunEnabled: true, tunDevice: "utun4", globalNode: "Tokyo 01")
        let read = ClientSummary(ClientObservation(running: ["clash-verge-rev"],
                                                   status: .read(state, core: .mihomo, clientID: "clash-verge-rev", source: .socket)),
                                 nodeEpoch: 12)
        XCTAssertEqual(read, ClientSummary(status: .read, mode: .global, tunEnabled: true, globalEndsDirect: false, nodeEpoch: 12))
        XCTAssertTrue(read.isGlobalThroughTUN)
        XCTAssertEqual(ClientSummary(ClientObservation(running: [], status: .locked), nodeEpoch: 3),
                       ClientSummary(status: .locked, nodeEpoch: 3))
        XCTAssertEqual(ClientSummary(ClientObservation(running: [], status: .noInterface), nodeEpoch: 3).status, .noInterface)
        XCTAssertEqual(ClientSummary(ClientObservation(running: [], status: .conflicting), nodeEpoch: 3).status, .conflicting)
        let direct = ClientState(mode: .global, tunEnabled: true, globalNode: nil, globalEndsDirect: true)
        XCTAssertFalse(ClientSummary(ClientObservation(running: [], status: .read(direct, core: .mihomo, clientID: nil, source: .socket)),
                                     nodeEpoch: 1).isGlobalThroughTUN)
    }

    func testAReportPrintsNoZoneAndNoNode() {
        let value = report(.confirmed("Asia/Tokyo"), client: readClient)
        for printed in printouts(value) + printouts(HelperRequest.heartbeat(value)) + printouts(readClient) {
            XCTAssertFalse(printed.contains("Tokyo"), printed)
            XCTAssertFalse(printed.contains("4321"), printed)
        }
        XCTAssertEqual(String(describing: value),
                       "agent report (agent 0.3.0, exit confirmed, client read (global, tun on), fake-IP DNS yes, 2 launched, "
                        + "location services off)")
        XCTAssertEqual(String(describing: HelperRequest.heartbeat(value)), "heartbeat (agent 0.3.0)")
    }

    // MARK: - Session requests and the self-test

    func testTheSessionRequestsAndTheSelfTestNeedNoAdministrator() throws {
        for request in [HelperRequest.sessionEnding, .sessionResumed, .selfTest, .status] {
            XCTAssertFalse(request.needsAdmin)
            XCTAssertNil(problem(request))
            XCTAssertEqual(try decode(String(decoding: try HelperChannel.encode(request), as: UTF8.self)), request)
        }
        XCTAssertEqual(String(describing: HelperRequest.sessionEnding), "session ending")
        XCTAssertEqual(String(describing: HelperRequest.sessionResumed), "session resumed")
        for text in [#"{"request":"sessionEnding","authorization":""}"#, #"{"request":"sessionResumed","now":1}"#,
                     #"{"request":"selfTest","authorization":"AA=="}"#] {
            XCTAssertThrowsError(try decode(text), text)
        }
    }

    // MARK: - The administrator's authorisation

    func testEveryAdministrativeRequestCarriesItsAuthorisation() throws {
        let requests: [AdminRequest] = [.setProtected([ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app")]),
                                        .setEnabled(false), .manualZone("Asia/Tokyo"), .manualZone(nil), .applyFixes([.cityKeysRemoved]),
                                        .restoreAll]
        for admin in requests {
            let request = HelperRequest.admin(admin, authorization: auth)
            XCTAssertTrue(request.needsAdmin)
            XCTAssertNil(problem(request), "\(admin)")
            let data = try HelperChannel.encode(request)
            XCTAssertEqual(try HelperChannel.decodeRequest(data, catalog: catalog, userHome: userHome), request)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(object["authorization"] as? String, auth.externalForm.base64EncodedString())
        }
    }

    func testWithoutAnAuthorisationOfTheRightFormTheAnswerIsNeedsAdmin() throws {
        for bytes in [0, 1, 31, 33, 64] {
            let request = HelperRequest.admin(.setEnabled(false), authorization: AdminAuthorization(externalForm: Data(count: bytes)))
            XCTAssertEqual(problem(request), .authorization, "\(bytes) bytes")
        }
        // Missing on the wire: decoded with none, and answered with needsAdmin, not refused.
        for text in [#"{"request":"setEnabled","enabled":false}"#, #"{"request":"restoreAll"}"#,
                     #"{"request":"manualZone","zone":null}"#, #"{"request":"setEnabled","enabled":false,"authorization":"AAAA"}"#] {
            XCTAssertThrowsError(try decode(text), text) { error in
                XCTAssertEqual(error as? HelperMessageError, .authorization, text)
                XCTAssertEqual((error as? HelperMessageError)?.reply, .needsAdmin)
            }
        }
        // The authorisation is checked before anything else of the request: a bad zone without
        // one is still "needs an administrator", which tells the agent nothing about the zone.
        XCTAssertEqual(problem(.admin(.manualZone("Asia/Atlantis"), authorization: AdminAuthorization(externalForm: Data()))), .authorization)
        XCTAssertEqual(problem(.admin(.manualZone("Asia/Atlantis"), authorization: auth)), .zone)
        // Not base64 at all: no message of the agent's.
        XCTAssertThrowsError(try decode(#"{"request":"restoreAll","authorization":"not base64!"}"#)) { error in
            XCTAssertEqual(error as? HelperMessageError, .malformed)
        }
        XCTAssertThrowsError(try decode(#"{"request":"restoreAll","authorization":7}"#)) { error in
            XCTAssertEqual(error as? HelperMessageError, .malformed)
        }
        // Every other error is refused.
        for error in HelperMessageError.allCases where error != .authorization {
            XCTAssertEqual(error.reply, .refused, error.rawValue)
        }
    }

    func testTheAuthorisationIsNeverPrinted() {
        let secret = auth.externalForm.base64EncodedString()
        let values: [Any] = [auth, HelperRequest.admin(.restoreAll, authorization: auth), AdminRequest.manualZone("Asia/Tokyo"),
                             HelperRequest.admin(.manualZone("Asia/Tokyo"), authorization: auth)]
        for value in values {
            for printed in printouts(value) {
                XCTAssertFalse(printed.contains(secret), printed)
                XCTAssertFalse(printed.contains("Tokyo"), printed)
                XCTAssertFalse(printed.contains("0, 1, 2"), printed)
            }
        }
        XCTAssertEqual(String(describing: HelperRequest.admin(.manualZone("Asia/Tokyo"), authorization: auth)), "set a manual zone")
        XCTAssertEqual(String(describing: auth), "an authorization")
    }

    // MARK: - Resolved paths

    func testTheAgentCannotSendResolvedPaths() {
        let resolved = ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app",
                                    resolvedBundlePath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app")
        XCTAssertEqual(problem(.admin(.setProtected([resolved]), authorization: auth)), .path)
        let executable = ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app", resolvedExecutable: "/bin/sh")
        XCTAssertEqual(problem(.admin(.setProtected([executable]), authorization: auth)), .path)
        XCTAssertNil(problem(.admin(.setProtected([ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app")]),
                                    authorization: auth)))
    }

    // MARK: - The status

    func testTheStatusCarriesTheLockTheExitTheFixesAndWhatCannotBeHidden() throws {
        let value = status()
        XCTAssertEqual(value.protocolVersion, 2)
        XCTAssertEqual(value.cannotHide, [.helperVisible, .prebootStale, .unifiedLogOffsets], "in the order of the cases, each once")
        let data = try HelperChannel.encode(HelperReply.status(value))
        XCTAssertEqual(try HelperChannel.decodeReply(data), .status(value))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let fields = try XCTUnwrap(object["status"] as? [String: Any])
        XCTAssertEqual(fields["exit"] as? [String: String], ["state": "confirmed", "zone": "Asia/Tokyo"], "the window shows the exit's zone")
        XCTAssertEqual(fields["fixes"] as? [String: String],
                       ["locationServicesOff": "cannotOnThisMac", "cityKeysRemoved": "applied", "automaticZoneOff": "notWanted"])
        XCTAssertEqual(fields["cannotHide"] as? [String], ["helperVisible", "prebootStale", "unifiedLogOffsets"])
        let lock = try XCTUnwrap(fields["lock"] as? [String: Any])
        XCTAssertEqual(lock["reasons"] as? [String], ["dnsUnknown", "locationServicesOn"])
        // The resolved paths go to the window with the list.
        let apps = try XCTUnwrap(fields["protectedApps"] as? [[String: Any]])
        XCTAssertNotNil(apps.first?["resolvedBundlePath"])
        // Never the owner, the originals or the real zone.
        let text = String(decoding: data, as: UTF8.self)
        for secret in ["owner", "501", "Shanghai", "zoneinfo"] {
            XCTAssertFalse(text.contains(secret), secret)
        }
        for exit in [ExitState.unconfirmed, .direct, .unstable, .stoppedFollowing] {
            let other = status(exit: exit)
            XCTAssertEqual(try HelperChannel.decodeReply(try HelperChannel.encode(HelperReply.status(other))), .status(other))
        }
    }

    func testAStatusOfAnyOtherShapeIsMalformed() throws {
        let good = try XCTUnwrap(JSONSerialization.jsonObject(with: try HelperChannel.encode(HelperReply.status(status()))) as? [String: Any])
        let fields = try XCTUnwrap(good["status"] as? [String: Any])
        func reply(_ change: (inout [String: Any]) -> Void) throws -> Data {
            var changed = fields
            change(&changed)
            return try JSONSerialization.data(withJSONObject: ["reply": "status", "status": changed])
        }
        let broken: [(inout [String: Any]) -> Void] = [
            { $0["owner"] = 501 },
            { $0["lock"] = nil },
            { $0["exit"] = ["state": "confirmed"] },
            { $0["fixes"] = ["eraseDisk": "applied"] },
            { $0["fixes"] = ["cityKeysRemoved": "maybe"] },
            { $0["cannotHide"] = ["theMoon"] },
            { $0["cannotHide"] = nil },
        ]
        for change in broken {
            XCTAssertThrowsError(try HelperChannel.decodeReply(try reply(change))) { error in
                XCTAssertEqual(error as? HelperMessageError, .malformed)
            }
        }
    }

    func testTheStatusPrintsNoZoneAndNoApp() {
        for printed in printouts(status()) + printouts(HelperReply.status(status())) {
            for secret in ["Tokyo", "Safari", "Shanghai", "Cryptexes"] {
                XCTAssertFalse(printed.contains(secret), "\(secret) in \(printed)")
            }
        }
        XCTAssertTrue(String(describing: status()).contains("frozen (dnsUnknown, locationServicesOn)"), String(describing: status()))
    }
}

import XCTest
@testable import ZCCore

/// Protocol 2 on the wire (spec v2 §2.2), read adversarially: the authorisation's every form, the
/// report's every field at its edges, sizes, and that nothing the helper prints, mirrors or throws
/// carries an authorisation's bytes, a zone, an address or a node.
final class HelperProtocolAdversarialTests: XCTestCase {
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Calcutta", "Europe/Berlin"])
    private let userHome = "/Users/alice"

    /// Thirty-two bytes nobody would print by accident, and their base64.
    private let secret = Data((0..<32).map { UInt8(0xA0 + $0) })
    private var secretText: String { secret.base64EncodedString() }

    private func decode(_ text: String) -> Result<HelperRequest, HelperMessageError> {
        do {
            return .success(try HelperChannel.decodeRequest(Data(text.utf8), catalog: catalog, userHome: userHome))
        } catch let error as HelperMessageError {
            return .failure(error)
        } catch {
            XCTFail("an error the channel does not throw: \(error)")
            return .failure(.malformed)
        }
    }

    private func error(_ text: String) -> HelperMessageError? {
        if case .failure(let error) = decode(text) { return error }
        return nil
    }

    private func setEnabled(authorization: String) -> String {
        #"{"request":"setEnabled","enabled":false,"authorization":"# + authorization + "}"
    }

    // MARK: - The authorisation

    func testOnlyThirtyTwoBytesInPlainBase64AreAnAuthorisation() {
        XCTAssertEqual(try decode(setEnabled(authorization: "\"\(secretText)\"")).get(),
                       .admin(.setEnabled(false), authorization: AdminAuthorization(externalForm: secret)))
        // Text that is no base64 of anything (or is, only with a lenient reading): malformed.
        for text in [secretText + "\n", " " + secretText, String(secretText.dropLast()), secretText.replacingOccurrences(of: "+", with: "-"),
                     secretText.replacingOccurrences(of: "/", with: "_"), "!" + secretText.dropFirst()] where text != secretText {
            XCTAssertNotNil(error(setEnabled(authorization: "\"\(text.replacingOccurrences(of: "\n", with: "\\n"))\"")), text)
            if case .success = decode(setEnabled(authorization: "\"\(text.replacingOccurrences(of: "\n", with: "\\n"))\"")) {
                XCTFail("taken: \(text)")
            }
        }
        // Another JSON type: never an authorisation.
        for value in ["7", "true", "[]", "{}", "null"] {
            XCTAssertNotNil(error(setEnabled(authorization: value)), value)
        }
        // Base64 of the wrong length: needs an administrator.
        for count in [0, 1, 16, 31, 33, 64, 1_024] {
            let text = Data(repeating: 1, count: count).base64EncodedString()
            XCTAssertEqual(error(setEnabled(authorization: "\"\(text)\"")), .authorization, "\(count) bytes")
            XCTAssertEqual(HelperMessageError.authorization.reply, .needsAdmin)
        }
    }

    func testNoRequestButAnAdministrativeOneMayCarryAnAuthorisation() {
        let field = #","authorization":""# + secretText + #"""#
        for text in [#"{"request":"status""# + field + "}", #"{"request":"selfTest""# + field + "}",
                     #"{"request":"sessionEnding""# + field + "}", #"{"request":"sessionResumed""# + field + "}",
                     #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"unconfirmed"},"launchedPids":[]}"# + field + "}",
                     #"{"request":"submitExit","exit":{"ip":"203.0.113.7","zone":"Asia/Tokyo","evidence":"throughNode"}"# + field + "}"] {
            XCTAssertEqual(error(text), .malformed, text)
        }
    }

    /// Every way an authorisation could end up as text: the request, its parts, a dump, the error
    /// a malformed one gives, the reply to it.
    func testAnAuthorisationsBytesAppearInNothingThatIsPrinted() {
        let authorization = AdminAuthorization(externalForm: secret)
        let requests: [HelperRequest] = [.admin(.setEnabled(true), authorization: authorization),
                                         .admin(.manualZone("Asia/Tokyo"), authorization: authorization),
                                         .admin(.restoreAll, authorization: authorization)]
        var texts: [String] = []
        func add(_ value: Any) {
            var dumped = ""
            dump(value, to: &dumped)
            texts += [String(describing: value), String(reflecting: value), dumped]
        }
        for request in requests {
            add(request)
            if case .admin(let admin, let carried) = request {
                add(admin)
                add(carried)
            }
        }
        add(authorization)
        // Malformed messages that carry the bytes: the errors say nothing of them.
        for text in [#"{"request":"setEnabled","enabled":"no","authorization":""# + secretText + #""}"#,
                     #"{"request":"status","authorization":""# + secretText + #""}"#,
                     #"{"request":"setEnabled","enabled":true,"authorization":""# + secretText + #"","extra":1}"#] {
            do {
                _ = try HelperChannel.decodeRequest(Data(text.utf8), catalog: catalog, userHome: userHome)
                XCTFail("taken: \(text)")
            } catch {
                add(error)
                texts.append(error.localizedDescription)
            }
        }
        let hex = secret.map { String(format: "%02x", $0) }.joined()
        let bytesAsList = secret.map(String.init).joined(separator: ", ")
        for text in texts {
            for needle in [secretText, String(secretText.prefix(12)), hex, String(hex.prefix(12)), bytesAsList, "160, 161, 162"] {
                XCTAssertFalse(text.contains(needle), "\(needle) in \(text)")
            }
            XCTAssertFalse(text.contains("Tokyo"), text)
        }
    }

    // MARK: - The report, field by field

    private func heartbeat(version: String = "\"0.3.0\"", exit: String = #"{"state":"unconfirmed"}"#, client: String? = nil,
                           pids: String = "[]", extra: String = "") -> String {
        var fields = [#""version":"# + version, #""exit":"# + exit, #""launchedPids":"# + pids]
        if let client = client { fields.append(#""client":"# + client) }
        return #"{"request":"heartbeat","report":{"# + fields.joined(separator: ",") + extra + "}}"
    }

    func testTheVersionIsAPlainVersionOfAtMostSixtyFourBytes() {
        XCTAssertNil(error(heartbeat(version: "\"" + String(repeating: "1", count: 64) + "\"")))
        for version in ["\"\"", "\"" + String(repeating: "1", count: 65) + "\"", #""0.3.0 beta""#, #""0.3.0\n""#, #""0.3/0""#,
                        #""0.３.0""#, #""0.3.0\u0000""#] {
            XCTAssertEqual(error(heartbeat(version: version)), .version, version)
        }
        XCTAssertEqual(error(heartbeat(version: "3")), .malformed)
        XCTAssertEqual(error(heartbeat(version: "null")), .malformed)
    }

    func testTheExitStateIsExactlyOneOfItsShapes() {
        XCTAssertNil(error(heartbeat(exit: #"{"state":"confirmed","zone":"Asia/Tokyo"}"#)))
        // Under another of its names: the catalog knows it.
        XCTAssertNil(error(heartbeat(exit: #"{"state":"confirmed","zone":"Asia/Kolkata"}"#)))
        XCTAssertEqual(error(heartbeat(exit: #"{"state":"confirmed","zone":"Asia/Atlantis"}"#)), .zone)
        XCTAssertEqual(error(heartbeat(exit: #"{"state":"confirmed","zone":"GMT+8"}"#)), .zone)
        for exit in [#"{"state":"confirmed"}"#, #"{"state":"unconfirmed","zone":"Asia/Tokyo"}"#, #"{"state":"direct","zone":null}"#,
                     #"{"state":"failed"}"#, #"{"state":"Confirmed","zone":"Asia/Tokyo"}"#, #""unconfirmed""#, #"{}"#,
                     #"{"state":"confirmed","zone":7}"#] {
            XCTAssertEqual(error(heartbeat(exit: exit)), .malformed, exit)
        }
    }

    func testAClientSummaryNeverSaysWhatItCannotKnow() {
        let fine = [#"{"status":"read","mode":"global","tunEnabled":true,"globalEndsDirect":false,"nodeEpoch":0}"#,
                    #"{"status":"read","mode":"unknown","globalEndsDirect":true,"nodeEpoch":9223372036854775807}"#,
                    #"{"status":"none","globalEndsDirect":false,"nodeEpoch":4}"#,
                    #"{"status":"locked","globalEndsDirect":false,"nodeEpoch":4}"#,
                    #"{"status":"conflicting","globalEndsDirect":false,"nodeEpoch":4}"#]
        for client in fine { XCTAssertNil(error(heartbeat(client: client)), client) }
        let contradictory = [#"{"status":"read","globalEndsDirect":false,"nodeEpoch":0}"#,
                             #"{"status":"read","tunEnabled":true,"globalEndsDirect":false,"nodeEpoch":0}"#,
                             #"{"status":"none","mode":"global","globalEndsDirect":false,"nodeEpoch":0}"#,
                             #"{"status":"locked","tunEnabled":false,"globalEndsDirect":false,"nodeEpoch":0}"#,
                             #"{"status":"conflicting","globalEndsDirect":true,"nodeEpoch":0}"#,
                             #"{"status":"read","mode":"global","globalEndsDirect":false,"nodeEpoch":-1}"#]
        for client in contradictory { XCTAssertEqual(error(heartbeat(client: client)), .client, client) }
        let malformed = [#"{"status":"noInterface","globalEndsDirect":false,"nodeEpoch":0}"#,
                         #"{"status":"read","mode":"script","globalEndsDirect":false,"nodeEpoch":0}"#,
                         #"{"status":"read","mode":"global","globalEndsDirect":false}"#,
                         #"{"status":"read","mode":"global","nodeEpoch":0}"#,
                         #"{"status":"read","mode":"global","globalEndsDirect":false,"nodeEpoch":0,"node":"Tokyo 01"}"#,
                         #"{"status":"read","mode":"global","globalEndsDirect":false,"nodeEpoch":"3"}"#,
                         #"{"status":"read","mode":"global","globalEndsDirect":false,"nodeEpoch":9223372036854775808}"#]
        for client in malformed { XCTAssertEqual(error(heartbeat(client: client)), .malformed, client) }
    }

    func testTheLaunchedProcessesAreAtMostSixtyFourDistinctPidsAboveLaunchd() {
        XCTAssertNil(error(heartbeat(pids: "[" + (2...65).map(String.init).joined(separator: ",") + "]")))
        XCTAssertEqual(error(heartbeat(pids: "[" + (2...66).map(String.init).joined(separator: ",") + "]")), .pids)
        XCTAssertNil(error(heartbeat(pids: "[2147483647]")))
        for pids in ["[1]", "[0]", "[-1]", "[-2147483648]", "[5,1]"] {
            XCTAssertEqual(error(heartbeat(pids: pids)), .pids, pids)
        }
        XCTAssertEqual(error(heartbeat(pids: "[7,7]")), .duplicate)
        for pids in ["[2147483648]", "[2.5]", #"["7"]"#, "null", "7"] {
            XCTAssertEqual(error(heartbeat(pids: pids)), .malformed, pids)
        }
    }

    func testTheReportHasNoRoomForAnythingElse() {
        for extra in [#","node":"Tokyo 01""#, #","ip":"203.0.113.7""#, #","zone":"Asia/Tokyo""#, #","dnsFakeIP":"yes""#,
                      #","locationServicesEnabled":"on""#] {
            XCTAssertEqual(error(heartbeat(extra: extra)), .malformed, extra)
        }
        XCTAssertNil(error(heartbeat(extra: #","dnsFakeIP":true,"locationServicesEnabled":false"#)))
    }

    // MARK: - Sizes

    /// The largest status the helper can have to send: the longest protected list, each app with
    /// the longest identifier and three of the longest paths it accepts (the bundle as chosen, as
    /// resolved, and its executable), and every fix and every lock reason. It has to fit in one
    /// message, or the agent would take a helper that cannot answer for one that is gone.
    func testTheLargestStatusFitsInOneMessage() throws {
        func path(_ prefix: String, _ tail: String, filler: Character, bytes: Int = HelperChannel.maxPathBytes) -> String {
            prefix + String(repeating: filler, count: bytes - prefix.utf8.count - tail.utf8.count) + tail
        }
        for filler: Character in ["x", "\"", "\\"] {
            var record = HelperRecord()
            record.acceptedZone = "Asia/Tokyo"
            record.followingSince = 1_800_000_000.123_456
            record.protectedApps = (0..<HelperChannel.maxProtectedApps).map { index in
                // The executable has to lie inside the resolved bundle and be no longer than a path may be.
                let executableTail = "/Contents/MacOS/x"
                let resolved = path("/Applications/\(index)", ".app", filler: filler, bytes: HelperChannel.maxPathBytes - executableTail.utf8.count)
                return ProtectedApp(bundleID: "a." + String(repeating: "b", count: 250) + String(format: "%03d", index),
                                    bundlePath: path("/Applications/\(index)", ".app", filler: filler), includeForeignChildren: true,
                                    resolvedBundlePath: resolved, resolvedExecutable: resolved + executableTail)
            }
            for app in record.protectedApps {
                XCTAssertTrue(HelperPolicy.isApplicationPath(app.bundlePath, userHome: userHome))
                XCTAssertNotNil(HelperPolicy.resolved(ProtectedApp(bundleID: app.bundleID, bundlePath: app.bundlePath),
                                                      bundle: app.resolvedBundlePath!, executable: app.resolvedExecutable!, userHome: userHome))
            }
            // Every reason (a clear period runs only without one: LockState does not keep both).
            let status = HelperStatus(record: record, lock: LockState(frozen: true, reasons: LockReason.allCases, since: 1_800_000_000.5),
                                      exit: .confirmed("Asia/Tokyo"), fixes: Dictionary(uniqueKeysWithValues: FixID.allCases.map { ($0, .pending) }),
                                      cannotHide: CannotHide.allCases)
            let data = try HelperChannel.encode(HelperReply.status(status))
            XCTAssertLessThanOrEqual(data.count, HelperChannel.maxMessageBytes, "filled with \(filler)")
            XCTAssertEqual(try HelperChannel.decodeReply(data), .status(status))
        }
    }

    /// The largest request the agent can have to send fits too: the longest protected list it may
    /// send (no resolved paths), with an authorisation.
    func testTheLargestRequestFitsInOneMessage() throws {
        for filler: Character in ["x", "\"", "\\"] {
            let apps = (0..<HelperChannel.maxProtectedApps).map { index in
                ProtectedApp(bundleID: "a." + String(repeating: "b", count: 250) + String(format: "%03d", index),
                             bundlePath: "/Applications/\(index)" + String(repeating: filler, count: 1_000) + ".app", includeForeignChildren: true)
            }
            let request = HelperRequest.admin(.setProtected(apps), authorization: AdminAuthorization(externalForm: secret))
            let data = try HelperChannel.encode(request)
            XCTAssertLessThanOrEqual(data.count, HelperChannel.maxMessageBytes)
            XCTAssertEqual(try HelperChannel.decodeRequest(data, catalog: catalog, userHome: userHome), request)
        }
    }
}

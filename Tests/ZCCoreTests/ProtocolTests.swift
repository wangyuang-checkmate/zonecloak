import XCTest
@testable import ZCCore

final class ProtocolTests: XCTestCase {
    private let id = "0F8FAD5B-D9CB-469F-A165-70867728950E"
    private let now: Timestamp = 1_800_000_000

    private func roundTrip(_ command: CLICommand, file: StaticString = #filePath, line: UInt = #line) throws {
        let request = CLIRequest(id: id, createdAt: now, command: command)
        let data = try CLIProtocol.encode(request)
        XCTAssertLessThanOrEqual(data.count, CLIProtocol.maxRequestBytes, file: file, line: line)
        XCTAssertEqual(try CLIProtocol.decode(data, now: now + 1), request, file: file, line: line)
    }

    private func decode(_ json: String, now: Timestamp? = nil) throws -> CLIRequest {
        try CLIProtocol.decode(Data(json.utf8), now: now ?? self.now)
    }

    func testEveryCommandRoundTrips() throws {
        try roundTrip(.status(json: false))
        try roundTrip(.status(json: true))
        try roundTrip(.doctor(session: false, browsers: false))
        try roundTrip(.doctor(session: true, browsers: true))
        try roundTrip(.environment(json: false))
        try roundTrip(.environment(json: true))
        try roundTrip(.setZone("Asia/Tokyo"))
        try roundTrip(.setRule(app: "com.google.Chrome", mode: "follow", enforce: "ask"))
        try roundTrip(.setRule(app: "com.google.Chrome", mode: "America/Argentina/Buenos_Aires", enforce: "auto"))
        try roundTrip(.removeRule(app: "com.google.Chrome"))
        try roundTrip(.setStartAtLogin(true))
        try roundTrip(.setStartAtLogin(false))
        try roundTrip(.open(app: "com.google.Chrome", urls: ["https://example.com/a?b=c"], restart: true))
        try roundTrip(.open(app: "org.mozilla.firefox", urls: [], restart: false))
        try roundTrip(.cancel(app: "com.google.Chrome"))
        try roundTrip(.resume(app: "com.google.Chrome"))
        try roundTrip(.relaunch(app: "com.apple.Safari"))
        try roundTrip(.relaunchAll)
        try roundTrip(.restore)
        try roundTrip(.setEnabled(true))
        try roundTrip(.setEnabled(false))
        try roundTrip(.quit(handover: true))
        try roundTrip(.quit(handover: false))
        try roundTrip(.version)
        try roundTrip(.debugShowMenu(holdSeconds: 3))
        try roundTrip(.showWindow(page: nil))
        try roundTrip(.showWindow(page: "apps"))
        try roundTrip(.debugWindow(page: nil, sample: nil, language: nil, dark: false, close: false))
        try roundTrip(.debugWindow(page: "zone", sample: "configured", language: "zh", dark: true, close: false))
        try roundTrip(.debugWindow(page: nil, sample: nil, language: nil, dark: false, close: true))
        try roundTrip(.debugDump(page: "check", sample: "checkPassed", language: "en"))
        try roundTrip(.debugDump(page: nil, sample: nil, language: nil))
        try roundTrip(.debugPress(control: "apps.row.com.google.Chrome.action"))
        try roundTrip(.debugSession(ending: true))
        try roundTrip(.debugSession(ending: false))
    }

    /// What the window commands may carry is a closed set too: a page and a sample by name, a
    /// language, and the id of a control. Never a path or free text.
    func testWindowCommandsCarryOnlyKnownNames() {
        func rejected(_ command: CLICommand, _ field: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now, command: command)), file: file, line: line) {
                XCTAssertEqual($0 as? ProtocolError, .invalid(field), file: file, line: line)
            }
        }
        rejected(.showWindow(page: "preferences"), "page")
        rejected(.showWindow(page: "../apps"), "page")
        rejected(.debugWindow(page: "apps", sample: "no-such-sample", language: nil, dark: false, close: false), "sample")
        rejected(.debugWindow(page: nil, sample: nil, language: "fr", dark: false, close: false), "language")
        rejected(.debugDump(page: "nope", sample: nil, language: nil), "page")
        rejected(.debugPress(control: ""), "control")
        rejected(.debugPress(control: "a b"), "control")
        rejected(.debugPress(control: "/Applications/Safari.app"), "control")
        rejected(.debugPress(control: String(repeating: "a", count: 121)), "control")
        for page in WindowPage.allCases {
            XCTAssertNoThrow(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now, command: .showWindow(page: page.rawValue))))
        }
        for sample in WindowSamples.names {
            XCTAssertNoThrow(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now,
                                                             command: .debugDump(page: nil, sample: sample, language: nil))), sample)
        }
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"showWindow","page":"apps","path":"/tmp/x"}"#))
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"debugWindow","dark":"yes","close":false}"#))
    }

    func testUnknownCommandsAndStrayFieldsAreRejected() {
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"writePreference"}"#)) {
            XCTAssertEqual($0 as? ProtocolError, .unknownCommand("writePreference"))
        }
        // No request can carry a domain, a key, an endpoint or a path: such fields make it invalid.
        for stray in ["domain", "key", "path", "endpoint", "environment"] {
            XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"status","json":false,"\#(stray)":"x"}"#), stray) {
                XCTAssertEqual($0 as? ProtocolError, .malformed("unexpected field \(stray)"))
            }
        }
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"relaunch","app":"com.a.b","urls":[]}"#))
    }

    func testFieldTypesAreStrict() {
        // A number is not a boolean, a string is not a number.
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"setEnabled","enabled":1}"#))
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"setEnabled","enabled":"true"}"#))
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":"\#(now)","command":"status","json":false}"#))
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"debugShowMenu","holdSeconds":true}"#))
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"open","app":"com.a.b","urls":"https://x","restart":false}"#))
        // Arguments for the app cannot be smuggled in: the field no longer exists.
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"open","app":"com.a.b","urls":[],"restart":false,"args":["--proxy-server=x"]}"#)) {
            XCTAssertEqual($0 as? ProtocolError, .malformed("unexpected field args"))
        }
        // Missing fields.
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"open","app":"com.a.b"}"#))
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"quit"}"#))
        XCTAssertThrowsError(try decode(#"{"createdAt":\#(now),"command":"status","json":false}"#))
        // Not an object, not JSON.
        XCTAssertThrowsError(try decode("[1,2,3]"))
        XCTAssertThrowsError(try decode("status"))
        XCTAssertThrowsError(try decode(""))
    }

    func testOversizedRequestsAreDroppedUnread() {
        let padding = String(repeating: "a", count: CLIProtocol.maxRequestBytes)
        XCTAssertThrowsError(try decode(#"{"id":"\#(id)","createdAt":\#(now),"command":"status","json":false,"x":"\#(padding)"}"#)) {
            XCTAssertEqual($0 as? ProtocolError, .tooLarge)
        }
        let big = CLICommand.open(app: "com.a.b", urls: (0..<16).map { "https://example.com/" + String(repeating: "p", count: 400) + "\($0)" },
                                  restart: false)
        XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now, command: big))) {
            XCTAssertEqual($0 as? ProtocolError, .tooLarge)
        }
    }

    func testStaleAndFutureRequestsAreDropped() throws {
        let json = #"{"id":"\#(id)","createdAt":\#(now),"command":"status","json":false}"#
        XCTAssertNoThrow(try decode(json, now: now + 59))
        XCTAssertThrowsError(try decode(json, now: now + 61)) { XCTAssertEqual($0 as? ProtocolError, .stale) }
        XCTAssertThrowsError(try decode(json, now: now - 61)) { XCTAssertEqual($0 as? ProtocolError, .stale) }
    }

    func testIdsMustBeUUIDs() {
        for bad in ["", "abc", "../../etc/passwd", "0F8FAD5B-D9CB-469F-A165-70867728950", "0F8FAD5B-D9CB-469F-A165-70867728950Z",
                    "0F8FAD5BD9CB469FA16570867728950E", "0F8FAD5B-D9CB-469F-A165-70867728950E "] {
            XCTAssertThrowsError(try decode(#"{"id":"\#(bad)","createdAt":\#(now),"command":"status","json":false}"#), bad)
        }
    }

    func testBundleIdentifierRules() {
        for good in ["com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac", "app.zonecloak.ZCProbe", "a.b-c.d1"] {
            XCTAssertTrue(CLIProtocol.isBundleIdentifier(good), good)
        }
        for bad in ["", "Chrome", "com/google/Chrome", "/Applications/Safari.app", "com.google.Chrome ", "com..Chrome",
                    ".com.a", "com.a.", "com.a b", "com.a\u{0}b", "com.a;rm", "com.谷歌.Chrome", String(repeating: "a.", count: 200)] {
            XCTAssertFalse(CLIProtocol.isBundleIdentifier(bad), bad.debugDescription)
        }
    }

    func testOnlyWebAddressesAreAllowed() {
        for good in ["https://example.com/", "http://127.0.0.1:8080/x?y=z#f", "HTTPS://Example.com"] {
            XCTAssertTrue(CLIProtocol.isAllowedURL(good), good)
        }
        for bad in ["", "example.com", "file:///etc/passwd", "javascript:alert(1)", "ftp://example.com/", "x-apple.systempreferences:",
                    "https://", "https://exa mple.com/", "https://example.com/\n", "https://" + String(repeating: "a", count: 3000)] {
            XCTAssertFalse(CLIProtocol.isAllowedURL(bad), bad.debugDescription)
        }
    }

    func testLimitsOnUrlsAndArguments() {
        let tooManyURLs = CLICommand.open(app: "com.a.b", urls: (0..<17).map { "https://e.com/\($0)" }, restart: false)
        XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now, command: tooManyURLs)))
        XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now, command: .cancel(app: "../x"))))
        XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now, command: .resume(app: ""))))
        let badApp = CLICommand.relaunch(app: "/Applications/Safari.app")
        XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now, command: badApp)))
        XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now, command: .debugShowMenu(holdSeconds: 600))))
        XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now, command: .debugShowMenu(holdSeconds: -1))))
        for bad in ["GMT+8", "UTC", "../etc/localtime", "Asia/Tokyo\n"] {
            XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now, command: .setZone(bad))), bad)
            XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now,
                                                                   command: .setRule(app: "com.a.b", mode: bad, enforce: "ask"))), bad)
        }
        XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now,
                                                               command: .setRule(app: "com.a.b", mode: "follow", enforce: "always"))))
        XCTAssertThrowsError(try CLIProtocol.encode(CLIRequest(id: id, createdAt: now, command: .removeRule(app: "/Applications/X.app"))))
    }

    func testRequestFileNames() {
        XCTAssertEqual(CLIProtocol.fileName(for: id), id + ".json")
        XCTAssertTrue(CLIProtocol.isRequestFileName(id + ".json"))
        XCTAssertTrue(CLIProtocol.isRequestFileName(id.lowercased() + ".json"))
        for bad in [id, id + ".json.tmp", ".DS_Store", "../" + id + ".json", id + ".JSON", "x.json", ""] {
            XCTAssertFalse(CLIProtocol.isRequestFileName(bad), bad)
        }
    }

    func testResponseIsCodable() throws {
        let response = CLIResponse(id: id, exitCode: CLIExit.refused, output: "an instance is running in the wrong zone")
        let data = try JSONEncoder().encode(response)
        XCTAssertEqual(try JSONDecoder().decode(CLIResponse.self, from: data), response)
    }
}

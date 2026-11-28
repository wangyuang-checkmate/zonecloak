import XCTest
@testable import ZCCore

final class CLIArgumentsTests: XCTestCase {

    private func parse(_ arguments: String..., resolve: (String) -> BundleID? = { _ in nil }) -> Result<CLIArguments.Invocation, CLIArguments.UsageError> {
        CLIArguments.parse(arguments, resolveApp: resolve)
    }

    private func command(_ arguments: String...) -> CLICommand? {
        try? CLIArguments.parse(arguments).get().command
    }

    func testSimpleCommands() {
        XCTAssertEqual(command("status"), .status)
        XCTAssertEqual(command("doctor"), .doctor)
        XCTAssertEqual(command("enable"), .setEnabled(true))
        XCTAssertEqual(command("disable"), .setEnabled(false))
        XCTAssertEqual(command("restore"), .restore)
        XCTAssertEqual(command("restore", "--wait"), .restore)
        XCTAssertEqual(command("quit"), .quit(handover: false))
        XCTAssertEqual(command("quit", "--handover"), .quit(handover: true))
        XCTAssertEqual(command("version"), .version)
        XCTAssertEqual(command("--version"), .version)
    }

    func testStatusJSONFlag() throws {
        XCTAssertFalse(try parse("status").get().json)
        XCTAssertTrue(try parse("status", "--json").get().json)
        XCTAssertNil(command("status", "--yaml"))
    }

    func testRelaunch() {
        XCTAssertEqual(command("relaunch", "chrome"), .relaunch(app: "com.google.Chrome"))
        XCTAssertEqual(command("relaunch", "com.apple.Notes"), .relaunch(app: "com.apple.Notes"))
        XCTAssertEqual(command("relaunch", "--all"), .relaunchAll)
        XCTAssertNil(command("relaunch"))
        XCTAssertNil(command("relaunch", "chrome", "edge"))
    }

    func testOpen() {
        XCTAssertEqual(command("open", "safari"), .open(app: "com.apple.Safari", urls: [], restart: false, args: []))
        XCTAssertEqual(command("open", "Chrome", "https://example.com/", "https://example.org/x"),
                       .open(app: "com.google.Chrome", urls: ["https://example.com/", "https://example.org/x"], restart: false, args: []))
        XCTAssertEqual(command("open", "firefox", "--restart", "https://example.com/"),
                       .open(app: "org.mozilla.firefox", urls: ["https://example.com/"], restart: true, args: []))
        XCTAssertEqual(command("open", "edge", "--", "--inprivate", "--restart"),
                       .open(app: "com.microsoft.edgemac", urls: [], restart: false, args: ["--inprivate", "--restart"]))
    }

    func testOpenRejectsWhatIsNotAWebAddress() {
        XCTAssertNil(command("open", "chrome", "file:///etc/passwd"))
        XCTAssertNil(command("open", "chrome", "example.com"))
        XCTAssertNil(command("open", "chrome", "--unknown-option"))
        XCTAssertNil(command("open"))
        XCTAssertNil(command("open", "no-such-app"))
    }

    func testAppPathsGoThroughTheResolver() {
        let result = parse("open", "/Applications/Slack.app", resolve: { $0 == "/Applications/Slack.app" ? "com.tinyspeck.slackmacgap" : nil })
        XCTAssertEqual(try? result.get().command, .open(app: "com.tinyspeck.slackmacgap", urls: [], restart: false, args: []))
        // A resolver that returns something that is not a bundle identifier is not trusted.
        XCTAssertNil(try? parse("open", "Slack", resolve: { _ in "/tmp/evil" }).get())
    }

    func testDebugCommands() {
        XCTAssertEqual(command("debug", "show-settings"), .debugShowSettings)
        XCTAssertEqual(command("debug", "show-menu"), .debugShowMenu(holdSeconds: 3))
        XCTAssertEqual(command("debug", "show-menu", "--hold", "5"), .debugShowMenu(holdSeconds: 5))
        XCTAssertNil(command("debug", "show-menu", "--hold", "600"))
        XCTAssertNil(command("debug"))
        XCTAssertNil(command("debug", "nope"))
    }

    func testUsageErrors() {
        guard case .failure(let empty) = CLIArguments.parse([]) else { return XCTFail("expected usage") }
        XCTAssertTrue(empty.message.contains("usage: zonecloak"))
        guard case .failure(let unknown) = parse("frobnicate") else { return XCTFail("expected an error") }
        XCTAssertTrue(unknown.message.contains("unknown command 'frobnicate'"))
        XCTAssertNil(command("doctor", "extra"))
        XCTAssertNil(command("help"))
    }

    func testEveryParsedCommandIsAcceptedByTheProtocol() throws {
        let samples: [[String]] = [["status"], ["doctor"], ["open", "chrome", "https://example.com/"], ["relaunch", "safari"],
                                   ["relaunch", "--all"], ["restore"], ["enable"], ["disable"], ["quit"], ["version"],
                                   ["debug", "show-menu"], ["debug", "show-settings"]]
        for arguments in samples {
            let invocation = try CLIArguments.parse(arguments).get()
            let request = CLIRequest(id: "0F8FAD5B-D9CB-469F-A165-70867728950E", createdAt: 1, command: invocation.command)
            XCTAssertNoThrow(try CLIProtocol.encode(request), arguments.joined(separator: " "))
        }
    }
}

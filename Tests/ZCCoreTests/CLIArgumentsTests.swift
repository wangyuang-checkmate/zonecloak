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
        XCTAssertEqual(command("status"), .status(json: false))
        XCTAssertEqual(command("doctor"), .doctor(session: false, browsers: false))
        XCTAssertEqual(command("enable"), .setEnabled(true))
        XCTAssertEqual(command("disable"), .setEnabled(false))
        XCTAssertEqual(command("autostart", "on"), .setStartAtLogin(true))
        XCTAssertEqual(command("autostart", "off"), .setStartAtLogin(false))
        XCTAssertNil(command("autostart"))
        XCTAssertNil(command("autostart", "maybe"))
        XCTAssertEqual(command("restore"), .restore)
        XCTAssertEqual(command("restore", "--wait"), .restore)
        XCTAssertEqual(command("quit"), .quit(handover: false))
        XCTAssertEqual(command("quit", "--handover"), .quit(handover: true))
        XCTAssertEqual(command("version"), .version)
        XCTAssertEqual(command("--version"), .version)
    }

    func testStatusJSONFlag() {
        XCTAssertEqual(command("status", "--json"), .status(json: true))
        XCTAssertNil(command("status", "--yaml"))
    }

    func testDoctorOptions() {
        XCTAssertEqual(command("doctor", "--session"), .doctor(session: true, browsers: false))
        XCTAssertEqual(command("doctor", "--browsers", "--session"), .doctor(session: true, browsers: true))
        XCTAssertNil(command("doctor", "--session", "--session"))
        XCTAssertNil(command("doctor", "--everything"))
        XCTAssertEqual(command("environment"), .environment(json: false))
        XCTAssertEqual(command("environment", "--json"), .environment(json: true))
        XCTAssertNil(command("environment", "--json", "--json"))
        XCTAssertNil(command("environment", "--verbose"))
    }

    func testZone() {
        XCTAssertEqual(command("zone", "Asia/Tokyo"), .setZone("Asia/Tokyo"))
        XCTAssertEqual(command("zone", "America/Argentina/Buenos_Aires"), .setZone("America/Argentina/Buenos_Aires"))
        for bad in ["UTC", "GMT+8", "tokyo", "Asia/Tokyo;rm", ""] {
            XCTAssertNil(command("zone", bad), bad)
        }
        XCTAssertNil(command("zone"))
        XCTAssertNil(command("zone", "Asia/Tokyo", "Asia/Seoul"))
    }

    func testAZoneCanBeGivenByThePlace() {
        let places = ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers)
        func zone(_ words: String...) -> Result<CLIArguments.Invocation, CLIArguments.UsageError> {
            CLIArguments.parse(["zone"] + words, places: places)
        }
        XCTAssertEqual(try? zone("Tokyo").get().command, .setZone("Asia/Tokyo"))
        XCTAssertEqual(try? zone("tokyo").get().command, .setZone("Asia/Tokyo"))
        XCTAssertEqual(try? zone("东京").get().command, .setZone("Asia/Tokyo"))
        XCTAssertEqual(try? zone("上海").get().command, .setZone("Asia/Shanghai"))
        XCTAssertEqual(try? zone("New", "York").get().command, .setZone("America/New_York"), "several words are one name")
        XCTAssertEqual(try? zone("New York").get().command, .setZone("America/New_York"))
        XCTAssertEqual(try? zone("San Francisco").get().command, .setZone("America/Los_Angeles"), "a city that is not a zone")
        XCTAssertEqual(try? zone("Asia/Tokyo").get().command, .setZone("Asia/Tokyo"), "an identifier is taken as it is")

        // Only a whole name decides; a part of one gets a list to choose from.
        guard case .failure(let partial) = zone("San") else { return XCTFail("a prefix must not pick a zone") }
        XCTAssertTrue(partial.message.contains("Close to it"), partial.message)
        XCTAssertTrue(partial.message.contains("America/"), partial.message)
        guard case .failure(let unknown) = zone("Atlantis") else { return XCTFail("no such place") }
        XCTAssertTrue(unknown.message.contains("no zone or place called 'Atlantis'"), unknown.message)
        for bad in ["UTC", "GMT+8", "", String(repeating: "a", count: 200)] {
            guard case .failure = zone(bad) else { return XCTFail("accepted '\(bad)'") }
        }
        // Without the system's list only identifiers are accepted.
        XCTAssertNil(command("zone", "Tokyo"))
    }

    func testARuleCanNameItsZoneByThePlace() {
        let places = ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers)
        XCTAssertEqual(try? CLIArguments.parse(["rule", "set", "chrome", "Berlin", "--auto"], places: places).get().command,
                       .setRule(app: "com.google.Chrome", mode: "Europe/Berlin", enforce: "auto"))
        XCTAssertEqual(try? CLIArguments.parse(["rule", "set", "chrome", "New York"], places: places).get().command,
                       .setRule(app: "com.google.Chrome", mode: "America/New_York", enforce: "ask"))
        guard case .failure = CLIArguments.parse(["rule", "set", "chrome", "Atlantis"], places: places) else {
            return XCTFail("no such place")
        }
        guard case .failure = CLIArguments.parse(["rule", "set", "chrome", "Berlin", "Tokyo"], places: places) else {
            return XCTFail("two zones")
        }
    }

    func testMessagesComeInTheUsersLanguage() {
        func message(_ arguments: String..., in language: Language) -> String {
            let places = ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers)
            guard case .failure(let error) = CLIArguments.parse(arguments, places: places, language: language) else { return "accepted" }
            return error.message
        }
        XCTAssertTrue(message(in: .zhHans).hasPrefix("用法：zonecloak <命令>"))
        XCTAssertTrue(message(in: .en).hasPrefix("usage: zonecloak <command>"))
        XCTAssertTrue(message("frobnicate", in: .zhHans).hasPrefix("不认识的命令“frobnicate”"))
        XCTAssertTrue(message("zone", "Atlantis", in: .zhHans).contains("没有叫“Atlantis”的时区或地名"))
        XCTAssertTrue(message("zone", "San", in: .zhHans).contains("相近的有："))
        XCTAssertEqual(message("status", "--loud", in: .zhHans), "用法：zonecloak status [--json]")
        XCTAssertEqual(message("rule", "set", "nothing-like-an-app", in: .zhHans), "不认识的应用“nothing-like-an-app”")
        XCTAssertEqual(message("open", "chrome", "ftp://example.com/", in: .zhHans), "不是网址：“ftp://example.com/”")
        XCTAssertEqual(message("version", "now", in: .zhHans), "“version”不带参数")
        // Every command of the English overview is in the Chinese one as well: the commands of 0.3.0
        // (the retired ones of 0.2 are named in a sentence, not as commands).
        let commands = ["status", "environment", "doctor", "show", "restore", "autostart off", "quit", "version"]
        for language in Language.allCases {
            let overview = CLIArguments.usage(language)
            for command in commands {
                XCTAssertTrue(overview.contains("\n  " + command), "\(language): \(command)")
            }
            XCTAssertFalse(overview.contains("debug"), "the test commands are not advertised")
            for retired in ["\n  zone", "\n  rule", "\n  open", "\n  relaunch", "\n  enable"] {
                XCTAssertFalse(overview.contains(retired), "\(language): 0.3.0 does not offer\(retired)")
            }
        }
    }

    func testRules() {
        XCTAssertEqual(command("rule", "set", "chrome"), .setRule(app: "com.google.Chrome", mode: "follow", enforce: "ask"))
        XCTAssertEqual(command("rule", "set", "chrome", "real"), .setRule(app: "com.google.Chrome", mode: "real", enforce: "ask"))
        XCTAssertEqual(command("rule", "set", "com.apple.Notes", "Europe/Berlin", "--auto"),
                       .setRule(app: "com.apple.Notes", mode: "Europe/Berlin", enforce: "auto"))
        XCTAssertEqual(command("rule", "set", "firefox", "--ask", "follow"),
                       .setRule(app: "org.mozilla.firefox", mode: "follow", enforce: "ask"))
        XCTAssertEqual(command("rule", "remove", "safari"), .removeRule(app: "com.apple.Safari"))
        XCTAssertNil(command("rule"))
        XCTAssertNil(command("rule", "set"))
        XCTAssertNil(command("rule", "set", "chrome", "GMT+8"))
        XCTAssertNil(command("rule", "set", "chrome", "follow", "real"))
        XCTAssertNil(command("rule", "set", "chrome", "--auto", "--ask"))
        XCTAssertNil(command("rule", "remove", "chrome", "edge"))
        XCTAssertNil(command("rule", "add", "chrome"))
        XCTAssertNil(command("rule", "set", "no-such-app"))
    }

    func testCancelAndResume() {
        XCTAssertEqual(command("cancel", "chrome"), .cancel(app: "com.google.Chrome"))
        XCTAssertEqual(command("resume", "com.apple.Notes"), .resume(app: "com.apple.Notes"))
        XCTAssertNil(command("cancel"))
        XCTAssertNil(command("resume", "a", "b"))
    }

    func testRelaunch() {
        XCTAssertEqual(command("relaunch", "chrome"), .relaunch(app: "com.google.Chrome"))
        XCTAssertEqual(command("relaunch", "com.apple.Notes"), .relaunch(app: "com.apple.Notes"))
        XCTAssertEqual(command("relaunch", "--all"), .relaunchAll)
        XCTAssertNil(command("relaunch"))
        XCTAssertNil(command("relaunch", "chrome", "edge"))
    }

    func testOpen() {
        XCTAssertEqual(command("open", "safari"), .open(app: "com.apple.Safari", urls: [], restart: false))
        XCTAssertEqual(command("open", "Chrome", "https://example.com/", "https://example.org/x"),
                       .open(app: "com.google.Chrome", urls: ["https://example.com/", "https://example.org/x"], restart: false))
        XCTAssertEqual(command("open", "firefox", "--restart", "https://example.com/"),
                       .open(app: "org.mozilla.firefox", urls: ["https://example.com/"], restart: true))
        // Nothing can be passed on to the app: no "--" section, no options the tool does not know.
        XCTAssertNil(command("open", "edge", "--", "--inprivate"))
        XCTAssertNil(command("open", "edge", "--proxy-server=example.com:1"))
        XCTAssertNil(command("open", "edge", "-x"))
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
        XCTAssertEqual(try? result.get().command, .open(app: "com.tinyspeck.slackmacgap", urls: [], restart: false))
        // A resolver that returns something that is not a bundle identifier is not trusted.
        XCTAssertNil(try? parse("open", "Slack", resolve: { _ in "/tmp/evil" }).get())
    }

    func testDebugCommands() {
        XCTAssertEqual(command("debug", "window"), .debugWindow(page: nil, sample: nil, language: nil, dark: false, close: false))
        XCTAssertEqual(command("debug", "window", "--page", "apps", "--sample", "configured", "--lang", "zh", "--dark"),
                       .debugWindow(page: "apps", sample: "configured", language: "zh", dark: true, close: false))
        XCTAssertEqual(command("debug", "window", "--close"), .debugWindow(page: nil, sample: nil, language: nil, dark: false, close: true))
        XCTAssertNil(command("debug", "window", "--page"))
        XCTAssertNil(command("debug", "window", "--page", "nope"))
        XCTAssertNil(command("debug", "window", "--sample", "nope"))
        XCTAssertNil(command("debug", "window", "--lang", "fr"))
        XCTAssertNil(command("debug", "window", "apps"))
        XCTAssertEqual(command("debug", "dump"), .debugDump(page: nil, sample: nil, language: nil))
        XCTAssertEqual(command("debug", "dump", "--page", "zone", "--lang", "en"), .debugDump(page: "zone", sample: nil, language: "en"))
        XCTAssertNil(command("debug", "dump", "--dark"))
        XCTAssertEqual(command("debug", "press", "overview.switch"), .debugPress(control: "overview.switch"))
        XCTAssertNil(command("debug", "press"))
        XCTAssertNil(command("debug", "press", "a", "b"))
        XCTAssertNil(command("debug", "press", "not an id"))
        XCTAssertEqual(command("debug", "session-ending"), .debugSession(ending: true))
        XCTAssertEqual(command("debug", "session-resumed"), .debugSession(ending: false))
        XCTAssertNil(command("debug", "session-ending", "now"))
        XCTAssertNil(command("debug", "show-settings"), "replaced by the window commands")
        XCTAssertEqual(command("debug", "show-menu"), .debugShowMenu(holdSeconds: 3))
        XCTAssertEqual(command("debug", "show-menu", "--hold", "5"), .debugShowMenu(holdSeconds: 5))
        XCTAssertNil(command("debug", "show-menu", "--hold", "600"))
        XCTAssertNil(command("debug"))
        XCTAssertNil(command("debug", "nope"))
    }

    func testShowOpensTheWindow() {
        XCTAssertEqual(command("show"), .showWindow(page: nil))
        for page in WindowPage.allCases {
            XCTAssertEqual(command("show", page.rawValue), .showWindow(page: page.rawValue))
        }
        XCTAssertNil(command("show", "preferences"))
        XCTAssertNil(command("show", "apps", "zone"))
        XCTAssertTrue(CLIArguments.usage(.en).contains("show"), "a public command is in the overview")
        XCTAssertTrue(CLIArguments.usage(.zhHans).contains("show"))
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
                                   ["debug", "show-menu"], ["show"], ["show", "check"], ["debug", "window", "--page", "apps"],
                                   ["debug", "dump", "--sample", "fresh"], ["debug", "press", "settings.quit"]]
        for arguments in samples {
            let invocation = try CLIArguments.parse(arguments).get()
            let request = CLIRequest(id: "0F8FAD5B-D9CB-469F-A165-70867728950E", createdAt: 1, command: invocation.command)
            XCTAssertNoThrow(try CLIProtocol.encode(request), arguments.joined(separator: " "))
        }
    }
}

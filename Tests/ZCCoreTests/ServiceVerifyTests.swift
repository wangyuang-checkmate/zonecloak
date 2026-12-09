import XCTest
@testable import ZCCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// What the check of the review of the service, the store and the command line added: things
/// that review, or the changes made for it, had left open. Every test named after a finding
/// (V1 … V4) failed on the code that had taken the review in.
final class ServiceVerifyTests: XCTestCase {
    private var root: URL!
    private var store: Store!
    private var platform: FakePlatform!
    private var host: FakeHost!
    private var service: Service!
    private var replies: [String: [CLIResponse]] = [:]

    private let chrome = FakePlatform.chrome
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin", "America/New_York"])
    private let tz = OwnedTarget.sessionEnv(name: "TZ")
    private let xpc = OwnedTarget.sessionEnv(name: "__XPC_TZ")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-service-verify-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: root)
        try store.prepare()
        platform = FakePlatform()
        host = FakeHost()
        host.platform = platform
        replies = [:]
    }

    override func tearDownWithError() throws {
        store.releaseLock()
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func boot() -> Service {
        let made = Service(store: store, platform: platform, host: host, catalog: catalog, version: "0.1.0", language: .en)
        platform.driver = made.driver
        service = made
        made.start()
        return made
    }

    private func kill() {
        platform.driver = nil
        service = nil
    }

    @discardableResult
    private func send(_ command: CLICommand) -> String {
        let id = UUID().uuidString
        service.handle(CLIRequest(id: id, createdAt: platform.clock, command: command)) { [weak self] response in
            self?.replies[id, default: []].append(response)
        }
        return id
    }

    private func ask(_ command: CLICommand, file: StaticString = #filePath, line: UInt = #line) -> CLIResponse {
        let id = send(command)
        guard let response = replies[id]?.first else {
            XCTFail("no immediate answer to \(command)", file: file, line: line)
            return CLIResponse(id: id, exitCode: -1, output: "")
        }
        return response
    }

    private func journalOnDisk() -> Manifest {
        if case .value(let manifest) = Store(home: root).loadManifest(now: platform.clock) { return manifest }
        return Manifest()
    }

    private func configOnDisk() -> Config? {
        guard let data = FileManager.default.contents(atPath: store.configURL.path) else { return nil }
        return try? StateCoding.decode(Config.self, from: data)
    }

    // MARK: V1. An "autostart on" that failed kept its journal entry

    /// `autostart on` fails, and the setting is put back to "off". The journal entry made for
    /// the write (nothing before, ours: registered) used to stay; with the setting off it read
    /// "ours, to be taken back", and the next start of the tool removed a login item that
    /// somebody else had put there in the meantime. A start never does that.
    func testV1_aStartTakesNoLoginItemAwayOnTheWordOfAWriteThatFailed() {
        boot()
        host.failingTargets = [.loginItem]              // SMAppService.register() throws and the item is not there
        let answer = ask(.setStartAtLogin(true))
        XCTAssertEqual(answer.exitCode, CLIExit.error, "the user is told that it did not work")
        XCTAssertEqual(configOnDisk()?.startAtLogin, false, "and the setting is back to what it was (the change for Q1)")
        XCTAssertNil(host.external[.loginItem])
        kill()

        // The command had failed, so the user adds ZoneCloak under "Open at Login" by hand.
        host.failingTargets = []
        host.external[.loginItem] = .bool(true)
        let before = host.applied.count

        boot()                                          // the next start of the tool
        let made = Array(host.applied.dropFirst(before))
        XCTAssertEqual(made, [], "the start of the tool changed something outside its files")
        XCTAssertEqual(host.external[.loginItem], .bool(true),
                       "the start of the tool removed a login item it never registered; the last word the user had from it was \"\(answer.output)\"")
    }

    /// The same leftover, seen without anybody else: the journal names a login item that the
    /// tool never registered, so the self-check lists it among the things the tool holds.
    func testV1_aWriteThatFailedLeavesNoEntryForSomethingThatIsNotThere() {
        boot()
        host.failingTargets = [.loginItem]
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, CLIExit.error)
        XCTAssertNil(host.external[.loginItem])
        XCTAssertEqual(service.ownedNames(), [], "the self-check reports as held by the tool something that was never written")
        XCTAssertNil(journalOnDisk().entry(for: .loginItem))
    }

    // MARK: V2. The setting said "on" for an item that is not registered

    /// The user removes the login item in System Settings. A start does not register it again,
    /// and the setting stays "on". The menu's one line about it used to say "start at login: on",
    /// and the click a user makes to get it back switched the setting off instead. The line
    /// shows what the system reports, and the click asks for the opposite of that.
    func testV2_theMenuDoesNotSayOnForALoginItemThatIsNotRegistered() {
        boot()
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, 0)
        kill()
        host.external[.loginItem] = nil                 // removed in System Settings
        boot()
        XCTAssertNil(host.external[.loginItem], "a start registers nothing (Q1)")

        let line = MenuModel.build(service.menuInput(), language: .en).first { $0.command == .toggleStartAtLogin }
        XCTAssertNotEqual(line?.title, "start at login: on", "the menu says that the tool starts at login; the system has no login item")

        service.perform(.toggleStartAtLogin)            // the user clicks the line to get the item back
        XCTAssertEqual(host.external[.loginItem], .bool(true),
                       "one click on that line did not bring the login item back; it switched the setting to \"\(service.driver.config.startAtLogin)\"")
    }

    /// And the self-check does not go on listing the login item among the things the tool holds
    /// outside its files ("External settings currently written by this tool: login item").
    func testV2_theSelfCheckDoesNotListALoginItemThatIsNotRegistered() {
        boot()
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, 0)
        kill()
        host.external[.loginItem] = nil                 // removed in System Settings
        boot()
        XCTAssertEqual(service.ownedNames(), [], "listed as written by the tool; the system has no login item, and a start no longer writes one")
    }

    /// The command line does get it back in one go.
    func testV2_autostartOnRegistersAgainAfterTheItemWasRemoved() {
        boot()
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, 0)
        kill()
        host.external[.loginItem] = nil
        boot()
        XCTAssertTrue(ask(.status(json: false)).output.contains("not protected after login"))
        XCTAssertEqual(ask(.setStartAtLogin(true)).output, "start at login: on")
        XCTAssertEqual(host.external[.loginItem], .bool(true))
    }

    // MARK: V3. The "widest" time stamp was narrower than a real one

    /// The usage check encodes the request with `CLIProtocol.widestTimestamp`. The first choice
    /// for it lay above 2^33, where a Double has fewer decimals than at today's date: it was
    /// written with five decimals (16 characters), a real time of day with six or seven.
    func testV3_theWidestTimeStampIsAsWideAsARealOne() throws {
        func width(_ stamp: Timestamp) throws -> Int {
            try JSONSerialization.data(withJSONObject: ["t": stamp], options: [.sortedKeys]).count - "{\"t\":}".count
        }
        // Seconds since 1970 as `Date().timeIntervalSince1970` gives them on the day of this review.
        let real: [Timestamp] = [1_796_022_507.696_865_6, 1_796_022_507.123_456_7, 1_796_100_000.987_654_3]
        for stamp in real {
            XCTAssertGreaterThanOrEqual(try width(CLIProtocol.widestTimestamp), try width(stamp),
                                        "\(stamp) takes more characters than the stamp the size of a request is checked with")
        }
    }

    /// End to end: addresses the usage check lets through, sent at a real time of day.
    func testV3_whatTheUsageCheckLetsThroughCanBeSentAtARealTimeOfDay() throws {
        func addresses(padding: Int) -> [String] {
            ["https://example.com/1?q=" + String(repeating: "a", count: 1900),
             "https://example.com/2?q=" + String(repeating: "a", count: padding)]
        }
        func passes(_ urls: [String]) -> Bool {
            if case .success = CLIArguments.parse(["open", "chrome"] + urls) { return true }
            return false
        }
        var padding = 1800
        XCTAssertTrue(passes(addresses(padding: padding)), "precondition")
        while passes(addresses(padding: padding + 1)) { padding += 1 }       // the longest the usage check lets through
        let urls = addresses(padding: padding)
        XCTAssertLessThanOrEqual(urls.map(\.count).max() ?? 0, CLIProtocol.maxURLLength)

        let now: Timestamp = 1_796_022_507.696_865_6
        var started = 0
        let result = CLIClient.run(CLIClient.Environment(
            arguments: ["open", "chrome"] + urls, store: store, version: "0.1.0", language: .en,
            now: { now }, sleep: { _ in }, startApp: { started += 1; return false },
            restoreOffline: { _ in CLIResponse(id: "", exitCode: 0, output: "") }))
        XCTAssertNotEqual(result.output, "ZoneCloak isn't responding",
                          "exit \(result.exitCode): the request was never sent (it is too large with the real time stamp), "
                          + "and the command line says that the app did not answer; the app was started \(started) times")
    }

    /// Whatever the usage check goes by: a request that cannot be sent for its size is answered
    /// as the usage error it is, not as an app that does not answer.
    func testV3_aRequestThatIsTooLargeToSendIsAUsageError() throws {
        // Fits the checks on each address and on their number, and not into one request.
        let urls = (0..<3).map { "https://example.com/\($0)?q=" + String(repeating: "a", count: 1900) }
        let request = CLIRequest(id: UUID().uuidString, createdAt: 1_796_022_507.696_865_6,
                                 command: .open(app: chrome, urls: urls, restart: false))
        XCTAssertThrowsError(try store.submit(request)) { XCTAssertEqual($0 as? ProtocolError, .tooLarge) }
    }

    // MARK: V4. The rule about an earlier login held for the start of the app only

    /// The journal entry of an earlier login was acted on by `restore` without the app (and by
    /// the uninstaller, which runs it): that path did not know when the login session began.
    func testV4_restoreWithoutTheAppLeavesAVariableOfALaterLoginAlone() {
        boot()
        XCTAssertEqual(service.beginSessionProbe("Asia/Tokyo"), .started)
        kill()      // the tool dies with its two variables in the session; the journal names them

        // Logout (the variables are gone with the session), and a later login in which the
        // session gets a TZ of the user's own with the same value.
        host.external[tz] = nil
        host.external[xpc] = nil
        platform.sessionZone = nil
        platform.clock += 86_400
        host.external[tz] = .string("Asia/Tokyo")

        let answer = Service.restoreOffline(store: store, host: host, language: .en, now: platform.clock,
                                            loginTime: platform.clock - 600)
        XCTAssertEqual(host.external[tz], .string("Asia/Tokyo"),
                       "restore without the app removed a variable of this login session on the word of a journal entry from an earlier one "
                       + "(exit \(answer.exitCode): \(answer.output.split(separator: "\n").first ?? ""))")
        XCTAssertEqual(answer.exitCode, CLIExit.ok)
        XCTAssertNil(journalOnDisk().entry(for: tz), "the entry of the earlier login is forgotten")
    }

    /// The same login: what a tool that died left is taken back without the app, as before.
    func testV4_restoreWithoutTheAppTakesBackWhatWasLeftInThisLogin() {
        boot()
        XCTAssertEqual(service.beginSessionProbe("Asia/Tokyo"), .started)
        kill()
        platform.clock += 30
        let answer = Service.restoreOffline(store: store, host: host, language: .en, now: platform.clock,
                                            loginTime: platform.clock - 3600)
        XCTAssertEqual(answer.exitCode, CLIExit.ok, answer.output)
        XCTAssertNil(host.external[tz])
        XCTAssertNil(host.external[xpc])
    }

    // MARK: A restart request for an app whose reopen is overdue (older than this review)

    /// `zonecloak relaunch chrome`: Chrome quits, the reopen stalls and the command is answered
    /// "stalled". The user repeats the command. The planner lets a new request take the place
    /// of the overdue promise, and a restart request found nothing to restart: the promise was
    /// gone, nothing was started, and the answer was exit 0, "nothing to restart". If the
    /// stalled launch then never completed, the app the tool quit stayed closed. What the user
    /// is asking for is the app: it is started.
    func testARestartRequestForAnAppWhoseReopenIsOverdueStartsTheApp() {
        boot()
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, 0)
        XCTAssertEqual(ask(.setRule(app: chrome, mode: "follow", enforce: "ask")).exitCode, 0)
        platform.coldStart(chrome)
        platform.holdLaunches = true
        let first = send(.relaunch(app: chrome))
        platform.advance(service.driver.config.timing.quitTimeout + service.driver.config.timing.launchTimeout + 20)
        XCTAssertTrue(platform.instances(chrome).isEmpty, "precondition: Chrome is closed, the tool quit it")
        XCTAssertEqual(platform.launches.count, 1, "precondition: one reopen was handed to the system")
        XCTAssertEqual(replies[first]?.first?.exitCode, CLIExit.error, "precondition: answered as stalled")
        XCTAssertTrue(Planner.hasOverdueReopen(chrome, service.driver.state), "precondition: the promise is kept while the launch is overdue")

        let second = send(.relaunch(app: chrome))
        XCTAssertNil(replies[second]?.first, "not answered \"\(Strings.text(.cliNothingToRestart, .en, ["app": "Chrome"]))\": the app is being started")
        XCTAssertEqual(platform.launches.count, 2, "the app the tool quit is started for the user who asks for it")
        XCTAssertEqual(platform.launches.last?.environment["TZ"], "Asia/Tokyo")
        platform.completeHeldLaunches()
        XCTAssertEqual(platform.instances(chrome).count, 1, "one Chrome")
        XCTAssertEqual(replies[second]?.count, 1)
        XCTAssertEqual(replies[second]?.first?.exitCode, CLIExit.ok)
        XCTAssertEqual(replies[second]?.first?.output, "started Chrome (Asia/Tokyo)")
    }

    // MARK: Two ways of finishing a quit

    /// The first finishing is the hand-over of a tool whose restart is still under way, the
    /// second one is a logout. Each of them, alone, answers everybody once; the pair does too.
    func testTwoWaysOfFinishingAnswerEverybodyOnce() {
        boot()
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, 0)
        XCTAssertEqual(ask(.setRule(app: chrome, mode: "follow", enforce: "ask")).exitCode, 0)
        platform.quitDelay = 20
        platform.coldStart(chrome)
        let restart = send(.relaunch(app: chrome))
        let quit = send(.quit(handover: true))
        XCTAssertEqual(host.terminated, 0)
        service.noteLogoutAnnounced()
        service.quitForLogout()
        XCTAssertEqual(host.terminated, 1)
        XCTAssertEqual(replies[restart]?.count, 1)
        XCTAssertEqual(replies[quit]?.count, 1)
    }
}

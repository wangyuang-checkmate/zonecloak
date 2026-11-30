import XCTest
@testable import ZCCore

/// What the last check before the first prerelease found about a request for an app whose
/// reopen is overdue ("relaunch", "open", the menu's "start"). Each test states what a user
/// would expect by the design's restart rules; the ones named F1 to F4 failed when they were written.
final class ServiceFinalTests: XCTestCase {
    private var root: URL!
    private var store: Store!
    private var platform: FakePlatform!
    private var host: FakeHost!
    private var service: Service!
    private var replies: [String: [CLIResponse]] = [:]

    private let chrome = FakePlatform.chrome
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin", "America/New_York"])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-final-service-\(UUID().uuidString)", isDirectory: true)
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

    /// Chrome is quit by the tool for a restart, the reopen is handed to the system and never
    /// completes; the first command is answered "stalled". Returns the id of that command.
    @discardableResult
    private func stallAReopen(mode: String = "follow", unreadable: Bool = false, file: StaticString = #filePath, line: UInt = #line) -> String {
        boot()
        if unreadable { platform.envUnreadable = [chrome] }
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, 0, file: file, line: line)
        XCTAssertEqual(ask(.setRule(app: chrome, mode: mode, enforce: "ask")).exitCode, 0, file: file, line: line)
        platform.coldStart(chrome)
        platform.holdLaunches = true
        let first = send(.relaunch(app: chrome))
        let timing = service.driver.config.timing
        platform.advance(timing.quitTimeout + timing.launchTimeout + 20)
        XCTAssertTrue(platform.instances(chrome).isEmpty, "precondition: Chrome is closed", file: file, line: line)
        XCTAssertEqual(platform.launches.count, 1, "precondition: one reopen is with the system", file: file, line: line)
        XCTAssertEqual(replies[first]?.first?.exitCode, CLIExit.error, "precondition: answered as stalled", file: file, line: line)
        XCTAssertTrue(Planner.hasOverdueReopen(chrome, service.driver.state), "precondition: overdue", file: file, line: line)
        return first
    }

    // MARK: Phases in which nothing is started in place of the reopen

    /// A reopen that is in flight and not overdue: the second request is refused as busy.
    func testAReopenThatIsOnlyInFlightIsBusy() {
        boot()
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, 0)
        XCTAssertEqual(ask(.setRule(app: chrome, mode: "follow", enforce: "ask")).exitCode, 0)
        platform.coldStart(chrome)
        platform.holdLaunches = true
        send(.relaunch(app: chrome))
        platform.advance(10)        // quit 0.5 s, reopen after 3 s: the launch is with the system, 60 s not over
        XCTAssertEqual(platform.launches.count, 1)
        XCTAssertFalse(Planner.hasOverdueReopen(chrome, service.driver.state))
        let second = ask(.relaunch(app: chrome))
        XCTAssertEqual(second.exitCode, CLIExit.refused, second.output)
        XCTAssertEqual(platform.launches.count, 1)
    }

    /// The overdue launch completes a moment after the second request, zone unchanged: one
    /// app, one answer, and the ledger knows the process with the zone it was started with.
    func testTheOverdueLaunchCompletesAfterTheSecondRequestWithTheSameZone() {
        stallAReopen()
        let second = send(.relaunch(app: chrome))
        XCTAssertEqual(platform.launches.count, 2)
        platform.completeHeldLaunches()
        XCTAssertEqual(platform.instances(chrome).count, 1, "one Chrome")
        XCTAssertEqual(replies[second]?.count, 1)
        XCTAssertEqual(replies[second]?.first?.exitCode, CLIExit.ok, replies[second]?.first?.output ?? "")
        XCTAssertEqual(replies[second]?.first?.output, "started Chrome (Asia/Tokyo)")
        let key = platform.instances(chrome)[0].key
        XCTAssertEqual(service.driver.state.ledger[key]?.tz, "Asia/Tokyo")
        XCTAssertNil(service.driver.state.intents[chrome])
    }

    // MARK: F1. Somebody else's instance is running

    /// The reopen is overdue and the only Chrome that runs is somebody else's (own profile
    /// directory), in the wanted zone. The tool's own reopen would not count that instance as
    /// "the app is back" (it asks for a new instance next to it). The user repeats
    /// "relaunch chrome": the app is started, and the answer is not "does not need a restart"
    /// with the owed reopen struck out.
    func testF1_somebodyElsesInstanceDoesNotStrikeOutTheOwedReopen() {
        stallAReopen()
        platform.foreignStart(chrome, tz: "Asia/Tokyo")
        XCTAssertTrue(Planner.hasOverdueReopen(chrome, service.driver.state), "precondition: still owed with the foreign instance there")
        let rowBefore = service.driver.rows().first { $0.bundleID == chrome }
        XCTAssertNotNil(rowBefore)

        let second = send(.relaunch(app: chrome))
        let answer = replies[second]?.first
        let stillOwed = service.driver.state.intents[chrome] != nil
        XCTAssertFalse(answer?.output == "Chrome does not need a restart" && !stillOwed && platform.launches.count == 1,
                       "exit \(answer?.exitCode ?? -1), \"\(answer?.output ?? "")\": nothing was started "
                       + "(launches: \(platform.launches.count)) and the reopen the tool owed is forgotten")
        XCTAssertEqual(platform.launches.count, 2)
        XCTAssertEqual(platform.launches.last?.newInstance, true, "next to somebody else's instance, not handed to it")
    }

    /// The control: the tool's own reopen does not count somebody else's instance in the wanted
    /// zone as "the app is back" either.
    func testTheToolsOwnReopenDoesNotCountSomebodyElsesInstance() {
        boot()
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, 0)
        XCTAssertEqual(ask(.setRule(app: chrome, mode: "follow", enforce: "ask")).exitCode, 0)
        platform.coldStart(chrome)
        platform.foreignStart(chrome, tz: "Asia/Tokyo")
        let id = send(.relaunch(app: chrome))
        platform.advance(10)
        XCTAssertEqual(platform.launches.count, 1)
        XCTAssertEqual(platform.launches.first?.newInstance, true)
        XCTAssertEqual(replies[id]?.first?.output, "restarted Chrome (Asia/Tokyo)")
        XCTAssertEqual(platform.instances(chrome).count, 2)
    }

    // MARK: F2. The start that stands in for the reopen is not the reopen

    /// The reopen the tool owed carried Chromium's flag that brings the session back. The
    /// start made in its place carries it too, whichever way the user asks for the app.
    func testF2_theStartInPlaceOfTheReopenBringsTheSessionBack() {
        stallAReopen()
        XCTAssertTrue(platform.launches[0].arguments.contains(Planner.restoreSessionFlag), "precondition: the reopen asked for the session")
        send(.relaunch(app: chrome))
        XCTAssertEqual(platform.launches.count, 2)
        XCTAssertTrue(platform.launches[1].arguments.contains(Planner.restoreSessionFlag),
                      "the start made in place of the overdue reopen was issued with arguments \(platform.launches[1].arguments): "
                      + "Chrome comes back without the windows it had when the tool quit it")
    }

    func testF2_theSameThroughOpen() {
        stallAReopen()
        send(.open(app: chrome, urls: [], restart: false))
        XCTAssertEqual(platform.launches.count, 2)
        XCTAssertTrue(platform.launches[1].arguments.contains(Planner.restoreSessionFlag))
    }

    func testF2_theSameThroughTheMenu() {
        stallAReopen()
        XCTAssertEqual(service.driver.rows().first { $0.bundleID == chrome }?.status, .notRunning)
        service.perform(.launch(chrome))
        XCTAssertEqual(platform.launches.count, 2)
        XCTAssertTrue(platform.launches[1].arguments.contains(Planner.restoreSessionFlag))
    }

    /// A start of an app that nothing is owed for stays a plain start.
    func testAPlainStartDoesNotAskForTheSession() {
        boot()
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, 0)
        XCTAssertEqual(ask(.setRule(app: chrome, mode: "follow", enforce: "ask")).exitCode, 0)
        send(.open(app: chrome, urls: [], restart: false))
        XCTAssertEqual(platform.launches.count, 1)
        XCTAssertFalse(platform.launches[0].arguments.contains(Planner.restoreSessionFlag))
    }

    // MARK: F3. The answer names a zone the app was not started with

    /// The zone is changed while the reopen is overdue, then "relaunch chrome". The overdue
    /// launch (old zone) goes through a moment later and the new one is handed to that
    /// instance. The report about the old launch used to be taken for the answer to the new
    /// request: "started Chrome (Europe/Berlin)" for a Chrome started with Asia/Tokyo.
    func testF3_theAnswerDoesNotNameAZoneTheAppWasNotStartedWith() {
        stallAReopen()
        XCTAssertEqual(ask(.setZone("Europe/Berlin")).exitCode, 0)
        let second = send(.relaunch(app: chrome))
        XCTAssertEqual(platform.launches.count, 2)
        XCTAssertEqual(platform.launches[1].environment["TZ"], "Europe/Berlin")
        platform.completeHeldLaunches()
        XCTAssertEqual(platform.instances(chrome).count, 1)
        let p = platform.instances(chrome)[0]
        var shown = "?"
        if case .readable(let tz, _) = p.env { shown = tz ?? "none" }
        let answer = replies[second]?.first
        XCTAssertFalse(answer?.exitCode == CLIExit.ok && (answer?.output.contains("Europe/Berlin") ?? false) && shown != "Europe/Berlin",
                       "exit \(answer?.exitCode ?? -1), \"\(answer?.output ?? "")\", while the one Chrome that runs was started with \(shown)")
        XCTAssertEqual(replies[second]?.count, 1, "and the request is answered, once, by its own completion")
        XCTAssertEqual(service.driver.rows().first { $0.bundleID == chrome }?.status, .needsRelaunch, "the row tells the truth")
    }

    /// The same where the environment cannot be read (a Mac with System Integrity Protection on).
    func testF3_theSameWhereTheEnvironmentCannotBeRead() {
        stallAReopen(unreadable: true)
        XCTAssertEqual(ask(.setZone("Europe/Berlin")).exitCode, 0)
        let second = send(.relaunch(app: chrome))
        XCTAssertEqual(platform.launches.count, 2)
        platform.completeHeldLaunches()
        XCTAssertEqual(platform.instances(chrome).count, 1)
        let answer = replies[second]?.first
        XCTAssertFalse(answer?.exitCode == CLIExit.ok && (answer?.output.contains("Europe/Berlin") ?? false),
                       "exit 0 and the new zone for a process that the old launch started")
    }

    // MARK: F4. The path

    /// The app is at another path now (it was moved while the reopen was stalled). "open"
    /// asks the system where the app is; the start in place of the reopen uses the path
    /// recorded when the app was quit.
    func testF4_theStartInPlaceOfTheReopenGoesToWhereTheAppIsNow() {
        stallAReopen()
        platform.installed[chrome] = "/Applications/Browsers/Chrome.app"
        send(.relaunch(app: chrome))
        XCTAssertEqual(platform.launches.count, 2)
        XCTAssertEqual(platform.launches[1].bundlePath, "/Applications/Browsers/Chrome.app")
    }

    /// The app is not installed any more. "open chrome" says that it was not found.
    func testF4_anAppThatIsGoneIsReportedAsNotFound() {
        stallAReopen()
        platform.installed[chrome] = nil
        platform.nextLaunchError = "The application cannot be found"       // what a start at a path that is gone comes to
        let second = send(.relaunch(app: chrome))
        let answer = replies[second]?.first
        XCTAssertEqual(platform.launches.count, 1, "a launch was issued for an app the system does not know: \(platform.launches.last?.bundlePath ?? "")")
        XCTAssertEqual(answer?.output, "app Chrome was not found", "exit \(answer?.exitCode ?? -1)")
    }

    // MARK: "relaunch --all" and the same promise

    /// The same user, typing "relaunch --all" instead of naming the app.
    func testRelaunchAllDoesNotStrikeOutTheOwedReopenEither() {
        stallAReopen()
        let answer = ask(.relaunchAll)
        let stillOwed = service.driver.state.intents[chrome] != nil
        XCTAssertTrue(platform.launches.count == 2 || stillOwed,
                      "exit \(answer.exitCode), \"\(answer.output)\": launches \(platform.launches.count), the reopen is still owed: \(stillOwed)")
    }

    func testF3_theSameThroughOpen() {
        stallAReopen()
        XCTAssertEqual(ask(.setZone("Europe/Berlin")).exitCode, 0)
        let second = send(.open(app: chrome, urls: [], restart: false))
        platform.completeHeldLaunches()
        let p = platform.instances(chrome)[0]
        var shown = "?"
        if case .readable(let tz, _) = p.env { shown = tz ?? "none" }
        let answer = replies[second]?.first
        XCTAssertFalse(answer?.exitCode == CLIExit.ok && (answer?.output.contains("Europe/Berlin") ?? false) && shown != "Europe/Berlin",
                       "exit \(answer?.exitCode ?? -1), \"\(answer?.output ?? "")\", while the one Chrome that runs was started with \(shown)")
    }
}

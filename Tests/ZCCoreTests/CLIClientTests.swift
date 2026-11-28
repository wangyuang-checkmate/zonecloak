import XCTest
@testable import ZCCore

/// The command line against a real store on disk, with the app's side played by a `Service`
/// that is pumped from the client's own waiting loop.
final class CLIClientTests: XCTestCase {
    private var root: URL!
    private var clientStore: Store!
    private var appStore: Store!
    private var platform: FakePlatform!
    private var host: FakeHost!
    private var service: Service?
    private var clock: Timestamp = 1_000_000
    private var startCalls = 0
    private var restoreCalls = 0

    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin"])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-cli-\(UUID().uuidString)", isDirectory: true)
        clientStore = Store(home: root)
        appStore = Store(home: root)
        platform = FakePlatform()
        host = FakeHost()
        host.platform = platform
        service = nil
        clock = platform.clock
        startCalls = 0
        restoreCalls = 0
    }

    override func tearDownWithError() throws {
        appStore.releaseLock()
        clientStore.releaseLock()
        try? FileManager.default.removeItem(at: root)
    }

    /// The app starts: it takes the lock and serves the inbox.
    private func startApp() throws {
        try appStore.prepare()
        XCTAssertTrue(appStore.acquireLock(role: .app))
        let made = Service(store: appStore, platform: platform, host: host, catalog: catalog, version: "0.1.0", language: .en)
        platform.driver = made.driver
        made.start()
        service = made
    }

    private func run(_ arguments: String..., appAnswers: Bool = true, startSucceeds: Bool = true) -> CLIClient.Result {
        let environment = CLIClient.Environment(
            arguments: arguments, store: clientStore, version: "0.1.0", language: .en,
            now: { [unowned self] in self.clock },
            sleep: { [unowned self] seconds in
                // Time passes for everybody, and the app gets a turn.
                self.clock += seconds
                guard appAnswers, let service = self.service else { return }
                service.pollInbox()
                self.platform.advance(seconds)
                service.tick()
            },
            startApp: { [unowned self] in
                self.startCalls += 1
                let waiting = (try? FileManager.default.contentsOfDirectory(atPath: self.clientStore.inboxURL.path)) ?? []
                XCTAssertEqual(waiting.filter(CLIProtocol.isRequestFileName).count, 1, "the request is in the inbox before the app is started")
                guard startSucceeds else { return false }
                try? self.startApp()
                return true
            },
            restoreOffline: { [unowned self] store in
                self.restoreCalls += 1
                XCTAssertTrue(store.holdsLock, "the command line stands in for the app while it restores")
                return Service.restoreOffline(store: store, host: self.host, language: .en, now: self.clock)
            })
        return CLIClient.run(environment)
    }

    private func inbox() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: clientStore.inboxURL.path)) ?? []).sorted()
    }

    func testVersionAndUsageNeedNoApp() {
        XCTAssertEqual(run("version"), CLIClient.Result(exitCode: 0, output: "0.1.0"))
        let usage = run("frobnicate")
        XCTAssertEqual(usage.exitCode, CLIExit.usage)
        XCTAssertTrue(usage.output.contains("usage: zonecloak <command>"))
        XCTAssertEqual(run("zone", "GMT+8").exitCode, CLIExit.usage)
        XCTAssertEqual(startCalls, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: clientStore.inboxURL.path), "nothing was touched")
    }

    func testQuitWhenNothingRuns() {
        XCTAssertEqual(run("quit"), CLIClient.Result(exitCode: 0, output: "ZoneCloak is not running"))
        XCTAssertEqual(startCalls, 0, "quitting must not start the app")
        XCTAssertEqual(inbox(), [])
    }

    func testACommandStartsTheAppWhenItIsNotRunning() {
        let result = run("zone", "Asia/Tokyo")
        XCTAssertEqual(result, CLIClient.Result(exitCode: 0, output: "zone set to Asia/Tokyo"))
        XCTAssertEqual(startCalls, 1)
        XCTAssertEqual(service?.driver.config.manualZone, "Asia/Tokyo")
        XCTAssertEqual(inbox(), [])
    }

    func testTheRunningAppIsNotStartedAgain() throws {
        try startApp()
        XCTAssertEqual(run("zone", "Europe/Berlin").exitCode, 0)
        XCTAssertEqual(run("status").exitCode, 0)
        XCTAssertEqual(startCalls, 0)
    }

    func testAnAppThatCannotBeStartedIsReportedAtOnce() {
        let result = run("status", startSucceeds: false)
        XCTAssertEqual(result, CLIClient.Result(exitCode: CLIExit.error, output: "ZoneCloak could not be started"))
        XCTAssertEqual(inbox(), [], "the request is taken back")
    }

    func testNoAnswerEndsInATimeoutAndTakesTheRequestBack() throws {
        try startApp()
        let before = clock
        let result = run("status", appAnswers: false)
        XCTAssertEqual(result, CLIClient.Result(exitCode: CLIExit.timeout, output: "ZoneCloak did not answer"))
        XCTAssertGreaterThanOrEqual(clock - before, 30)
        XCTAssertLessThan(clock - before, 31)
        XCTAssertEqual(inbox(), [])
    }

    func testExitCodesTravelThroughTheFiles() throws {
        try startApp()
        XCTAssertEqual(run("zone", "Asia/Tokyo").exitCode, 0)
        XCTAssertEqual(run("rule", "set", "chrome").exitCode, 0)
        platform.coldStart(FakePlatform.chrome)
        let refused = run("open", "chrome", "https://example.com/")
        XCTAssertEqual(refused.exitCode, CLIExit.refused)
        let restarted = run("open", "chrome", "https://example.com/", "--restart")
        XCTAssertEqual(restarted, CLIClient.Result(exitCode: 0, output: "restarted Chrome (Asia/Tokyo)"))
        XCTAssertEqual(platform.launches.last?.urls, ["https://example.com/"])

        platform.install(FakePlatform.word, name: "Word")
        XCTAssertEqual(run("rule", "set", "com.microsoft.Word").exitCode, 0)
        platform.refusesQuit = [FakePlatform.word]
        platform.coldStart(FakePlatform.word)
        XCTAssertEqual(run("relaunch", "com.microsoft.Word").exitCode, CLIExit.didNotQuit)
    }

    func testRestoreWorksWithoutTheApp() throws {
        // A journal left by an earlier run of the app.
        try clientStore.prepare()
        var manifest = Manifest()
        manifest.record([ManifestEntry(target: .loginItem, prior: nil, ours: .bool(true), writtenAt: 1)])
        try clientStore.saveManifest(manifest)
        var config = Config(manualZone: "Asia/Tokyo")
        config.startAtLogin = true
        try clientStore.saveConfig(config)
        host.external[.loginItem] = .bool(true)

        let result = run("restore", "--wait")
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.contains("1 change(s) undone"), result.output)
        XCTAssertEqual(restoreCalls, 1)
        XCTAssertEqual(startCalls, 0, "uninstalling must not start the app")
        XCTAssertNil(host.external[.loginItem])
        XCTAssertFalse(clientStore.isLocked(), "the lock is given back")
        if case .value(let saved) = clientStore.loadConfig(now: clock) {
            XCTAssertFalse(saved.enabled)
            XCTAssertFalse(saved.startAtLogin)
        } else {
            XCTFail("the configuration is still there")
        }
        if case .value(let saved) = clientStore.loadManifest(now: clock) { XCTAssertTrue(saved.entries.isEmpty) }
    }

    func testRestoreWithoutTheAppReportsConflicts() throws {
        try clientStore.prepare()
        var manifest = Manifest()
        manifest.record([ManifestEntry(target: .loginItem, prior: nil, ours: .bool(true), writtenAt: 1)])
        try clientStore.saveManifest(manifest)
        host.external[.loginItem] = .string("something else")
        XCTAssertEqual(run("restore").exitCode, CLIExit.conflicts)
        XCTAssertEqual(host.external[.loginItem], .string("something else"))
    }

    func testRestoreGoesThroughTheAppWhenItRuns() throws {
        try startApp()
        XCTAssertEqual(run("autostart", "on").exitCode, 0)
        XCTAssertEqual(host.external[.loginItem], .bool(true))
        XCTAssertEqual(run("restore").exitCode, 0)
        XCTAssertEqual(restoreCalls, 0)
        XCTAssertNil(host.external[.loginItem])
    }

    func testTimeoutsLeaveRoomForTheAppsOwnDeadlines() {
        let timing = Timing()
        let restart = timing.quitTimeout + timing.reopenDelay + timing.launchTimeout + 10
        XCTAssertLessThan(restart, CLIClient.timeout(for: .relaunch(app: "a.b")))
        XCTAssertLessThan(Service.quitDrain, CLIClient.timeout(for: .quit(handover: true)))
    }
}

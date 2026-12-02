import XCTest
@testable import ZCCore

/// A copy of the app that no installer put in place (opened from the release zip): no system
/// helper, no LaunchAgent. It changes nothing of the user's: it moves none of 0.2's files, switches
/// off none of 0.2's login item, makes none of its fixes (field review INST-1, INST-2). Installed
/// while it runs, it does what waited for the helper.
final class AgentInstallationTests: XCTestCase {
    private var home: URL!
    private var store: Store!
    private var host: FakeAgentHost!
    private var changes = 0

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-install-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: home)
        XCTAssertNoThrow(try store.prepare())
        XCTAssertTrue(store.acquireLock())
        host = FakeAgentHost()
        host.store = store
        changes = 0
    }

    override func tearDown() {
        store.releaseLock()
        try? FileManager.default.removeItem(at: home)
        super.tearDown()
    }

    private func service() -> AgentService {
        let service = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.3.1", language: .en,
                                   startedByLaunchd: false, seed: 3)
        service.onChange = { [unowned self] in self.changes += 1 }
        service.start()
        return service
    }

    /// Lets time pass, waking the agent whenever it asked to be woken. It stops on an agent that
    /// keeps asking to be woken at the same moment.
    private func advance(_ service: AgentService, _ seconds: Double) {
        let end = host.mono + seconds
        var rounds = 0
        while host.mono < end {
            rounds += 1
            precondition(rounds < 100_000, "the agent keeps waking itself up")
            let next = min(end, max(host.wakeAt ?? end, host.mono))
            host.mono = next
            if let wake = host.wakeAt, wake <= host.mono {
                host.wakeAt = nil
                service.wake()
            } else if host.mono >= end {
                break
            }
        }
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(name).path)
    }

    private let storedCity = "com.apple.preferences.timezone.selected_city"

    /// What 0.2.x leaves: its configuration with a rule, its state and its record, a zone it put
    /// into the login session, and its login item.
    private func leave02Behind() throws {
        var config = Config(manualZone: "Europe/Paris")
        config.rules["com.google.Chrome"] = Rule(mode: .follow)
        try store.saveConfig(config)
        try store.saveState(EngineState())
        var manifest = Manifest()
        manifest.record([ManifestEntry(target: .sessionEnv(name: "TZ"), prior: nil, ours: .string("Europe/Paris"), writtenAt: host.wall)])
        try store.saveManifest(manifest)
        host.outside[.sessionEnv(name: "TZ")] = .string("Europe/Paris")
        host.outside[.loginItem] = .bool(true)
        host.installed["com.google.Chrome"] = "/Applications/Google Chrome.app"
    }

    /// No pin file: no helper, and no connection to one either.
    private func uninstall() {
        host.helperIsInstalled = false
        host.helperAnswers = false
    }

    /// What the window, the menu and `zonecloak status` say of such a copy: not installed, and how
    /// to install it; nothing frozen, no Login Items to point to. Installed while it runs, it says
    /// what an installed copy says.
    func testACopyThatWasNeverInstalledSaysSo() throws {
        host.helperIsInstalled = false
        // Asked before its start (the menu is made first): not known yet, which is not "not installed".
        let early = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.3.1", language: .en,
                                 startedByLaunchd: false, seed: 4)
        XCTAssertNil(early.snapshot.helperInstalled)
        XCTAssertFalse(early.snapshot.whatToDo.contains(.install))
        let agent = service()
        advance(agent, 60)
        XCTAssertEqual(agent.snapshot.helperInstalled, false)
        XCTAssertFalse(agent.snapshot.frozen)
        XCTAssertEqual(agent.snapshot.whatToDo, [.install])
        var answer: CLIResponse?
        agent.handle(CLIRequest(id: "00000000-0000-0000-0000-000000000001", createdAt: host.wall, command: .status(json: false))) { answer = $0 }
        let text = try XCTUnwrap(answer?.output)
        XCTAssertTrue(text.hasPrefix("Not installed:"), text)
        agent.handle(CLIRequest(id: "00000000-0000-0000-0000-000000000002", createdAt: host.wall, command: .status(json: true))) { answer = $0 }
        let report = try JSONDecoder().decode(AgentStatusReport.self, from: Data(try XCTUnwrap(answer?.output).utf8))
        XCTAssertEqual(report.helperInstalled, false)
        XCTAssertFalse(report.frozen)
        // Installed now: the next look tells.
        host.helperIsInstalled = true
        advance(agent, 10)
        XCTAssertEqual(agent.snapshot.helperInstalled, true)
        XCTAssertFalse(agent.snapshot.whatToDo.contains(.install))
    }

    func testACopyThatWasNeverInstalledChangesNothingOfTheUsers() throws {
        try leave02Behind()
        uninstall()
        host.userCities = [storedCity: Data([1])]
        let agent = service()
        // Past two rounds of the agent's fix check, which comes every ten minutes.
        advance(agent, 1_300)
        XCTAssertFalse(agent.helperIsInstalled)
        // 0.2's files, its zone in the session and its login item stay, for the installer: it
        // hands 0.2's list to the helper only when it finds them.
        for name in ["config.json", "state.json", "manifest.json"] { XCTAssertTrue(exists(name), name) }
        XCTAssertNil(store.loadMigratedProtected())
        XCTAssertEqual(agent.state.migrationNotes, [])
        XCTAssertEqual(host.outside[.loginItem], .bool(true))
        XCTAssertEqual(host.outside[.sessionEnv(name: "TZ")], .string("Europe/Paris"))
        // No fix: the stored city and the region format are the user's.
        XCTAssertEqual(host.userCities, [storedCity: Data([1])])
        XCTAssertEqual(host.region, "zh-Hans_CN")
        XCTAssertTrue(agent.state.fixes.record.entries.isEmpty)
        XCTAssertTrue(host.lines.contains("the system helper is not installed: nothing of 0.2 is moved and no fix is made until it is"),
                      "\(host.lines)")
    }

    func testOnceTheHelperIsInstalledWhatWaitedForItIsDone() throws {
        try leave02Behind()
        uninstall()
        host.userCities = [storedCity: Data([1])]
        let agent = service()
        advance(agent, 30)
        let before = changes
        // The installer runs while this copy runs.
        host.helperIsInstalled = true
        host.helperAnswers = true
        advance(agent, 6)
        XCTAssertTrue(agent.helperIsInstalled, "looked at again within a heartbeat")
        XCTAssertGreaterThan(changes, before, "the window hears of it")
        XCTAssertTrue(host.lines.contains("the system helper is installed now"))
        // The move from 0.2: the list for the installer, the notes, 0.2's outside changes taken back.
        XCTAssertEqual(store.loadMigratedProtected()?.protectedApps.map(\.bundlePath), ["/Applications/Google Chrome.app"])
        XCTAssertEqual(agent.state.migrationNotes, [.chosenZoneReplaced])
        XCTAssertFalse(exists("config.json"))
        XCTAssertNil(host.outside[.loginItem])
        XCTAssertNil(host.outside[.sessionEnv(name: "TZ")])
        // The fixes: the stored city goes at once; the region format follows the exit once it is confirmed.
        XCTAssertEqual(host.userCities, [:])
        advance(agent, 60)
        XCTAssertEqual(host.region, "zh-Hans_JP")
    }

    func testAnInstalledAgentMovesFrom02AtItsStart() throws {
        // As before: launchd starts the agent once the installer has put the helper in place.
        try leave02Behind()
        let agent = service()
        XCTAssertTrue(agent.helperIsInstalled)
        XCTAssertNotNil(store.loadMigratedProtected())
        XCTAssertFalse(exists("config.json"))
        XCTAssertFalse(host.lines.contains { $0.contains("not installed") })
    }

    func testAHelperThatIsTakenAwayTakesTheFixesWithIt() {
        host.userCities = [storedCity: Data([1])]
        let agent = service()
        advance(agent, 60)
        XCTAssertEqual(host.userCities, [:])
        let before = changes
        // The system helper was uninstalled; this copy of the app was left running.
        uninstall()
        advance(agent, 6)
        XCTAssertFalse(agent.helperIsInstalled)
        XCTAssertGreaterThan(changes, before)
        XCTAssertTrue(host.lines.contains("the system helper is not installed any more: ZoneCloak makes none of its fixes"))
        // The system writes the stored city back (the zone was set by hand): it stays.
        host.userCities = [storedCity: Data([2])]
        advance(agent, 1_300)
        XCTAssertEqual(host.userCities, [storedCity: Data([2])])
    }
}

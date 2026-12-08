import XCTest
@testable import ZCCore

/// The small decisions of the 0.4.0 macOS layer of the agent (`AgentMac040.swift`) and what
/// `AgentService` keeps for it.
final class AgentMac040Tests: XCTestCase {
    // MARK: Only a real click

    func testAClientCommandAndAnUpdateConfirmationNeedARealClick() {
        XCTAssertTrue(WindowModel.needsRealClick(.connectClient("mullvad")))
        XCTAssertTrue(WindowModel.needsRealClick(.confirm, pending: .checkForUpdates))
        XCTAssertTrue(WindowModel.needsRealClick(.confirm, pending: .installUpdate))
        XCTAssertTrue(WindowModel.needsRealClick(.confirm, pending: .connectClient("mullvad")))
    }

    func testEveryAdministratorsControlStillNeedsARealClick() {
        let actions: [WindowAction] = [.setEnabled(false), .setEnabled(true), .protect("com.example.app", path: "/Applications/E.app"),
                                       .unprotect("com.example.app"), .setFreezeChildren("com.example.app", true),
                                       .setManualZone("Europe/Berlin"), .followExit, .applyFix(.locationServicesOff), .protectPicked]
        for action in actions {
            XCTAssertTrue(WindowModel.needsRealClick(action), "\(action)")
            XCTAssertTrue(WindowModel.needsRealClick(.confirm, pending: action), "yes to \(action)")
        }
    }

    func testWhatChangesNoProtectionStaysPressable() {
        let actions: [WindowAction] = [.go(.settings), .checkForUpdates, .installUpdate, .setUpdateMode(.notify), .setNotifications(false),
                                       .setAutoRestart(false), .runSelfTest, .runEnvironmentCheck, .dismissConfirmation, .confirm]
        for action in actions { XCTAssertFalse(WindowModel.needsRealClick(action), "\(action)") }
        XCTAssertFalse(WindowModel.needsRealClick(.confirm, pending: .quit))
    }

    // MARK: Updater notices

    func testUpdaterNoticesBecomeTheirEvents() {
        let version = ReleaseVersion("0.4.1")!
        XCTAssertEqual(NotificationPolicy.event(for: .installed(version)), .updateInstalled(version: "0.4.1"))
        XCTAssertNil(NotificationPolicy.event(for: .available(version)))
        let made = NotificationPolicy.availableNotification(version, repository: "owner/name", language: .en)
        XCTAssertEqual(made.id, NotificationPolicy.availableID)
        XCTAssertTrue(made.title.contains("0.4.1"))
        XCTAssertFalse(made.title.contains("curl"), "a notification never holds a command")
        XCTAssertFalse(NotificationPolicy.ID.all.contains(NotificationPolicy.availableID))
    }

    // MARK: release-manifest

    private let sha = String(repeating: "ab", count: 32)

    func testTheReleaseManifestIsOnlyForTheAppsOwnVersion() {
        let zip = "/tmp/out/ZoneCloak-0.4.0-macos15.zip"
        let made = UpdateMaintenance.releaseManifest(zipPath: zip, zipBytes: 1234, zipSHA256: sha, minimumSystem: "15.0", appVersion: "0.4.0")
        XCTAssertNotNil(made)
        XCTAssertEqual(made.flatMap(UpdateManifest.parse)?.zipName, "ZoneCloak-0.4.0-macos15.zip")
        XCTAssertNil(UpdateMaintenance.releaseManifest(zipPath: zip, zipBytes: 1234, zipSHA256: sha, minimumSystem: "15.0",
                                                       appVersion: "0.4.1"), "another version than the app's")
        XCTAssertNil(UpdateMaintenance.releaseManifest(zipPath: zip, zipBytes: 1234, zipSHA256: sha, minimumSystem: "15.0",
                                                       appVersion: "0.4.0-ci"), "a suffixed app")
        XCTAssertNil(UpdateMaintenance.releaseManifest(zipPath: zip, zipBytes: 1234, zipSHA256: sha, minimumSystem: "15.0",
                                                       appVersion: "garbage"))
        XCTAssertNil(UpdateMaintenance.releaseManifest(zipPath: "/tmp/out/ZoneCloak-0.4.0-ci-macos15.zip", zipBytes: 1234,
                                                       zipSHA256: sha, minimumSystem: "15.0", appVersion: "0.4.0"))
    }

    // MARK: Restart candidates

    func testRestartCandidatesSayWhatIsInFrontAndForHowLongTheRestWereNot() {
        let found = RestartPolicy.candidates(needing: ["com.Example.A", "com.example.b", "com.example.a", "com.example.c"],
                                             frontmost: "COM.EXAMPLE.B", lastLeft: ["com.example.a": 900], since: 500, now: 1000)
        XCTAssertEqual(found.map(\.bundleID), ["com.Example.A", "com.example.b", "com.example.c"], "each app once")
        XCTAssertEqual(found.map(\.frontmost), [false, true, false])
        XCTAssertEqual(found.map(\.inBackgroundFor), [100, 0, 500], "never seen leaving: since the start")
        XCTAssertNil(found[0].unsavedWork)
    }

    func testRestartCandidatesSurviveAClockThatWentBack() {
        let found = RestartPolicy.candidates(needing: ["com.example.a"], frontmost: nil, lastLeft: ["com.example.a": 2000], since: 0,
                                             now: 1000)
        XCTAssertEqual(found.first?.inBackgroundFor, 0)
        let nan = RestartPolicy.candidates(needing: ["com.example.a"], frontmost: nil, lastLeft: [:], since: .nan, now: 1000)
        XCTAssertEqual(nan.first?.inBackgroundFor, 0)
    }

    // MARK: The daemon runs

    func testTheDaemonRunsOnlyAsRootAtItsPath() {
        let client = DaemonVPNClient.mullvad
        func process(_ pid: Int32, uid: UInt32, name: String) -> DiscoveryFacts.Process {
            DiscoveryFacts.Process(pid: pid, uid: uid, name: name, argv: nil)
        }
        XCTAssertTrue(client.isRunning(among: [process(10, uid: 0, name: client.daemonName)], path: { _ in client.daemonPath }))
        XCTAssertTrue(client.isRunning(among: [process(10, uid: 0, name: client.daemonName)], path: { _ in nil }),
                      "a path the kernel does not tell")
        XCTAssertFalse(client.isRunning(among: [process(10, uid: 501, name: client.daemonName)], path: { _ in client.daemonPath }))
        XCTAssertFalse(client.isRunning(among: [process(10, uid: 0, name: client.daemonName)], path: { _ in "/tmp/mullvad-daemon" }))
        XCTAssertFalse(client.isRunning(among: [process(10, uid: 0, name: "other")], path: { _ in client.daemonPath }))
    }
}

/// What `AgentService` keeps for the macOS layer (0.4.0).
final class AgentServiceMac040Tests: XCTestCase {
    private var home: URL!
    private var store: Store!
    private var host: FakeAgentHost!

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-agent040-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: home)
        XCTAssertNoThrow(try store.prepare())
        XCTAssertTrue(store.acquireLock())
        host = FakeAgentHost()
        host.store = store
    }

    override func tearDown() {
        store.releaseLock()
        try? FileManager.default.removeItem(at: home)
        super.tearDown()
    }

    private func service() -> AgentService {
        let service = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.4.0", language: .en,
                                   startedByLaunchd: true, seed: 3)
        service.start()
        return service
    }

    func testTheAutomationSwitchesAreKept() {
        let agent = service()
        var changes = 0
        agent.onChange = { changes += 1 }
        let off = AutomationSettings(notifications: false, restartApps: true)
        agent.setAutomation(off)
        XCTAssertEqual(agent.state.automation, off)
        XCTAssertEqual(store.loadAgentState(now: host.wall).automation, off)
        XCTAssertEqual(changes, 1)
        agent.setAutomation(off)
        XCTAssertEqual(changes, 1, "nothing changed, nothing said")
    }

    func testTheRestartMemoryIsKept() {
        let agent = service()
        var memory = agent.state.restarts
        let plan = RestartPolicy.plan(&memory, candidates: [RestartCandidate(bundleID: "com.example.a", frontmost: false, inBackgroundFor: 600)],
                                      headline: .protected, settings: AutomationSettings(), change: 100, now: 1000)
        XCTAssertEqual(plan.restart, ["com.example.a"])
        XCTAssertNotEqual(memory, agent.state.restarts)
        agent.noteRestarts(memory)
        XCTAssertEqual(agent.state.restarts, memory)
        XCTAssertEqual(store.loadAgentState(now: host.wall).restarts, memory)
    }

    func testTheSelfTestSaysWhenItAnswered() {
        let agent = service()
        XCTAssertNil(agent.selfTestAt)
        var answered: Bool?
        agent.runSelfTest { answered = $0 }
        XCTAssertEqual(answered, true)
        XCTAssertEqual(agent.selfTestAt, host.wall)
        XCTAssertNil(agent.environmentAt, "no environment check ran")
    }
}

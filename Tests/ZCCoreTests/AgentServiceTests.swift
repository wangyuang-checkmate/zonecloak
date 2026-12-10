import XCTest
@testable import ZCCore

/// A Mac for `AgentService`: everything the macOS layer does, in memory, answering at once.
final class FakeAgentHost: AgentHost {
    var mono: Double = 0
    var wall: Timestamp { 1_800_000_000 + mono }
    var wakeAt: Double?
    var lines: [String] = []

    // The helper.
    var helperAnswers = true
    var status: HelperStatus
    var adminReply: HelperReply? = .accepted
    var sent: [HelperRequest] = []
    var adminSent: [AdminRequest] = []

    // The client and the network.
    var observation = ClientObservation(running: ["clash-verge-rev"],
                                        status: .read(ClientState(mode: .global, tunEnabled: true, globalNode: "Tokyo 01"), core: .mihomo,
                                                      clientID: "clash-verge-rev", source: .socket))
    var exitAddress = "203.0.113.7"
    var zone = "Asia/Tokyo"
    var country = "JP"

    // Processes.
    let userID: UInt32 = 501
    /// The processes there are, as the kernel knows them.
    var table: [ProcessEntry] = []
    var stopped: Set<Int32> = []
    /// What a read of the process table gives (review RT-1): the processes there are, no list (the
    /// kernel's could not be had), or an empty one.
    enum TableRead { case actual, unreadable, empty }
    var tableRead = TableRead.actual
    /// How many times the process table was read.
    var tableReads = 0
    /// Pids the kernel tells the agent nothing about at a thaw.
    var unreadablePids: Set<Int32> = []
    /// Pids whose SIGCONT the kernel refuses, with the errno it gives.
    var continueRefusals: [Int32: Int32] = [:]
    var signals: [(pids: [Int32], stop: Bool)] = []
    /// What agent.json held each time a SIGSTOP went out, and each time a SIGCONT did.
    var recordsAtStop: [[FrozenRecord]] = []
    var recordsAtContinue: [[FrozenRecord]] = []
    weak var store: Store?

    // Preferences.
    var region: String? = "zh-Hans_CN"
    var languages: [String]?
    var userCities: [String: Data] = [:]
    var failWrites = false

    // 0.2.x's outside state.
    var outside: [OwnedTarget: PlistValue] = [:]
    var installed: [BundleID: String] = [:]
    var instances: [RunningInstance] = []
    var relaunched: [[BundleID]] = []
    var terminated = 0

    init() {
        var record = HelperRecord()
        record.acceptedZone = "Asia/Tokyo"
        record.protectedApps = [ProtectedApp(bundleID: "com.google.Chrome", bundlePath: "/Applications/Google Chrome.app")]
        status = HelperStatus(record: record, lock: LockState(frozen: false, since: 0), exit: .unconfirmed, fixes: [:], cannotHide: [])
    }

    func now() -> AgentTime { AgentTime(wall: wall, mono: mono) }
    func scheduleWake(atMono: Double) { wakeAt = atMono }
    func log(_ line: String) { lines.append(line) }

    /// How long a read of the client takes on this fake Mac.
    var clientReadTakes: Double = 0
    func readClient(full: Bool, completion: @escaping (ClientObservation) -> Void) {
        mono += clientReadTakes
        completion(observation)
    }

    func send(_ request: HelperRequest, completion: @escaping (HelperReply?) -> Void) {
        sent.append(request)
        guard helperAnswers else { return completion(nil) }
        switch request {
        case .heartbeat(let report):
            if case .confirmed(let reported) = report.exit, let accepted = status.acceptedZone, ZoneCatalog.equivalent(reported, accepted) {
                status.exit = .confirmed(accepted)
            } else {
                status.exit = .unconfirmed
            }
            completion(.status(status))
        case .selfTest where holdSelfTest:
            let reply = HelperReply.status(status)
            held.append { completion(reply) }
        case .status, .selfTest:
            completion(.status(status))
        case .submitExit(let submission):
            status.acceptedZone = submission.zone
            completion(.accepted)
        default:
            completion(.accepted)
        }
    }

    /// Answers the fake Mac keeps back until the test gives them (`answerHeld`): an
    /// administrator's request whose prompt is on the screen, the helper's self-test, apps that
    /// were quit and are not open again yet.
    var holdAdmin = false
    var holdSelfTest = false
    var holdRelaunch = false
    private(set) var held: [() -> Void] = []
    /// Gives every answer kept back, in the order they were asked for.
    func answerHeld() {
        let answers = held
        held = []
        for answer in answers { answer() }
    }

    /// How many times an administrator's request is answered: twice for a host that is wrong.
    var adminAnswers = 1
    func sendAdmin(_ request: AdminRequest, completion: @escaping (HelperReply?) -> Void) {
        adminSent.append(request)
        let reply = adminReply
        let times = adminAnswers
        let answer = { for _ in 0..<times { completion(reply) } }
        if holdAdmin { held.append(answer) } else { answer() }
    }

    /// Requests sent and waited for just before the process ends.
    var sentBeforeExit: [HelperRequest] = []
    func sendBeforeExit(_ request: HelperRequest, limit: Double) -> Bool {
        sentBeforeExit.append(request)
        return helperAnswers
    }

    /// The installer put the system helper in place (its pin file is there and root's).
    var helperIsInstalled = true
    /// What a look at the pin file gives when it is not simply `helperIsInstalled`: a look that
    /// failed, say (`.unknown`).
    var helperLook: HelperInstallation?
    var helperLooks = 0
    func helperInstalled() -> HelperInstallation {
        helperLooks += 1
        return helperLook ?? (helperIsInstalled ? .installed : .notInstalled)
    }

    // launchd's job for the agent (review WINDOW-4).
    var agentJob = AgentJob.notInstalled
    var jobLooks = 0
    /// Kickstarts of the job: how many, whether launchd takes them, and what the Mac does then
    /// (launchd's agent taking the state directory, say).
    var kickstarts = 0
    var launchdRefuses = false
    var onKickstart: (() -> Void)?
    var windowOpen = false
    /// Each time the agent ended its process for launchd's job: whether it had asked for the
    /// window, and whether it still held the state directory at that moment.
    var leftToJob: [(askedForWindow: Bool, heldLock: Bool)] = []

    func readAgentJob(completion: @escaping (AgentJob) -> Void) {
        jobLooks += 1
        completion(agentJob)
    }

    /// Readings at the moment of a click (0.4.2), counted apart from the agent's own looks.
    var jobReadsNow = 0

    func readAgentJobNow() -> AgentJob {
        jobReadsNow += 1
        return agentJob
    }

    func kickstartAgentJob() -> Bool {
        kickstarts += 1
        onKickstart?()
        return !launchdRefuses
    }

    /// Loads of the job (`launchctl bootstrap`, 0.4.1): how many, whether launchd takes them, and
    /// what the Mac does then (the job loaded, and its agent taking the state directory, say).
    var bootstraps = 0
    var launchdRefusesToLoad = false
    var onBootstrap: (() -> Void)?

    func bootstrapAgentJob() -> Bool {
        bootstraps += 1
        onBootstrap?()
        return !launchdRefusesToLoad
    }

    // Putting the job's file back (0.4.2): where this copy runs from, the passwd home, the files
    // written (what, into which home), and the loads of a file by its path.
    var bundlePath = "/Applications/ZoneCloak.app"
    var passwdHome: String? = "/Users/someone"
    var jobFileWrites: [(contents: Data, home: String)] = []
    var jobFileWriteResult: AgentJobFileWriter.Result = .success("/Users/someone/Library/LaunchAgents/dev.lumen.agent.plist")
    var onJobFileWrite: (() -> Void)?
    var pathBootstraps: [String] = []

    func writeAgentJobFile(_ contents: Data, homeDirectory: String) -> AgentJobFileWriter.Result {
        jobFileWrites.append((contents, homeDirectory))
        onJobFileWrite?()
        return jobFileWriteResult
    }

    func bootstrapAgentJob(path: String) -> Bool {
        pathBootstraps.append(path)
        onBootstrap?()
        return !launchdRefusesToLoad
    }

    func windowIsOpen() -> Bool { windowOpen }
    func leaveToJob(askedForWindow: Bool) { leftToJob.append((askedForWindow, store?.holdsLock ?? false)) }

    func fetch(_ request: SyncRequest, completion: @escaping (SyncAnswer) -> Void) {
        guard let endpoint = SyncEndpoint.defaults.first(where: { $0.id == request.endpoint }) else { return completion(.failure(.noRoute)) }
        switch endpoint.decoder.role {
        case .echo:
            completion(.body(Data(ExitFollowSim.echoBody(endpoint.decoder, exitAddress).utf8)))
        case .zone:
            completion(.body(Data(ExitFollowSim.zoneBody(endpoint.decoder, about: ExitFollowSim.subject(of: request, endpoint), zone: zone,
                                                         asn: 64510, country: country).utf8)))
        case .zoneList:
            completion(.failure(.http(500)))
        }
    }

    var testHooks = false
    func testHooksEnabled() -> Bool { testHooks }

    /// How many times the client's connections were asked for.
    var connectionReads = 0
    func readClientConnections(completion: @escaping ([ClientConnection], [String: ClientProxy]) -> Void) { connectionReads += 1 }
    /// For a VPN with its own daemon: the exit address its daemon stands behind, and which client was asked.
    var daemonExit: IPAddress?
    var daemonExitReads: [String] = []
    func readDaemonExit(clientID: String, completion: @escaping (IPAddress?) -> Void) {
        daemonExitReads.append(clientID)
        completion(daemonExit)
    }
    /// What the fake-IP probe gives: the client's fake addresses, under the DNS server on this Mac.
    var dnsReading = DNSProbe.Reading(fakeIP: true, servers: DNSProbe.digest(servers: ["127.0.0.1"]))
    func probeDNS(completion: @escaping (DNSProbe.Reading) -> Void) { completion(dnsReading) }
    func readLocationServices(completion: @escaping (Bool?) -> Void) { completion(false) }

    func ownProcesses() -> (table: [ProcessEntry], stopped: Set<Int32>)? {
        tableReads += 1
        switch tableRead {
        case .actual: return (table, stopped)
        case .unreadable: return nil
        case .empty: return ([], [])
        }
    }

    func freezeExclusions() -> (ownBundle: String?, clientBundles: [String], clientCoalitions: Set<UInt64>) {
        ("/Applications/ZoneCloak.app", [], [])
    }

    func stopOwn(_ pids: [Int32]) {
        signals.append((pids, true))
        stopped.formUnion(pids)
        recordsAtStop.append(store?.loadAgentState(now: wall).ownFreeze.records ?? [])
    }

    /// As the macOS layer continues a record: a look at its pid, as the agent's user may ask, then
    /// the signal, both decided by `AgentFreezer.continueRecord`. No table is read.
    func continueOwn(_ record: FrozenRecord) -> AgentFreezer.ThawResult {
        AgentFreezer.continueRecord(record, ownUID: userID, look: { pid in
            if self.unreadablePids.contains(pid) { return .unreadable }
            // The process holding the pid now is the one that started last. None: "no such process",
            // through the mapping the macOS layer goes through (`AgentProcesses.lookAt`).
            guard let entry = self.table.filter({ $0.pid == pid }).max(by: { $0.startTime < $1.startTime }) else {
                return AgentFreezer.Look.failed(errno: ESRCH)
            }
            // The kernel tells a user about that user's own processes only: EPERM for anyone else's.
            return entry.uid == self.userID ? .running(start: entry.startTime, uid: entry.uid) : AgentFreezer.Look.failed(errno: EPERM)
        }, send: { pid in
            // What kill() says: its errno for a pid the test makes it refuse, and nothing is signalled.
            if let refusal = self.continueRefusals[pid] { return refusal }
            self.signals.append(([pid], false))
            self.stopped.remove(pid)
            self.recordsAtContinue.append(self.store?.loadAgentState(now: self.wall).ownFreeze.records ?? [])
            return nil
        })
    }

    func readAgentFixFacts() -> FixFacts {
        var keys: [FixFacts.CityKey: Data] = [:]
        for (name, value) in userCities { keys[FixFacts.CityKey(scope: .currentUser, name: name)] = value }
        return FixFacts(cityKeys: keys, uplinkHasIPv4: true, regionFormat: region, preferredLanguages: languages)
    }

    func applyAgentFix(_ step: FixStep) -> Bool {
        guard !failWrites else { return false }
        switch (step.target, step.value) {
        case (.regionFormat, .text(let value)): region = value
        case (.preferredLanguages, .list(let value)): languages = value
        case (.cityKey(let key), .absent): userCities[key.name] = nil
        case (.cityKey(let key), .blob(let data)): userCities[key.name] = data
        default: return false
        }
        return true
    }

    func runningInstances(of apps: [ProtectedApp]) -> [RunningInstance] { instances }
    func relaunch(_ apps: [BundleID], completion: @escaping (Bool) -> Void) {
        relaunched.append(apps)
        if holdRelaunch { held.append { completion(true) } } else { completion(true) }
    }

    func read(_ target: OwnedTarget) -> PlistValue? { outside[target] }
    func apply(_ op: ManifestOp) -> Bool {
        switch op {
        case .write(let target, let value): outside[target] = value
        case .restore(let target, let prior): outside[target] = prior
        }
        return true
    }

    func installedPath(of bundleID: BundleID) -> String? { installed[bundleID] }
    func systemZone() -> ZoneID? { "Asia/Tokyo" }
    var userHome: String { "/Users/someone" }

    func environmentFacts(_ completion: @escaping (EnvironmentFacts) -> Void) {}
    /// Every request to show a window (or the About window), in order.
    var windowRequests: [WindowRequest] = []
    func showWindow(_ request: WindowRequest, completion: @escaping (String) -> Void) {
        windowRequests.append(request)
        completion("{}")
    }
    func windowText(_ request: WindowRequest) -> String { "window" }
    func pressControl(_ id: String) -> String? { nil }
    func showMenu(holdSeconds: Double) {}
    func terminate() { terminated += 1 }
}

final class AgentServiceTests: XCTestCase {
    private var home: URL!
    private var store: Store!
    private var host: FakeAgentHost!

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-agent-\(UUID().uuidString)", isDirectory: true)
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

    private func service(language: Language = .en) -> AgentService {
        let service = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.3.0", language: language,
                                   startedByLaunchd: true, seed: 3)
        service.start()
        return service
    }

    private func advance(_ service: AgentService, _ seconds: Double) {
        let end = host.mono + seconds
        var rounds = 0
        while host.mono < end {
            rounds += 1
            precondition(rounds < 100_000)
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

    private func ask(_ service: AgentService, _ command: CLICommand) -> CLIResponse? {
        var answer: CLIResponse?
        service.handle(CLIRequest(id: "00000000-0000-0000-0000-000000000001", createdAt: host.wall, command: command)) { answer = $0 }
        return answer
    }

    // MARK: - Commands

    func testTheCommandsOf02ThatSetZonesAreRetiredAndPointToTheWindow() {
        let agent = service()
        let commands: [CLICommand] = [.setZone("Asia/Tokyo"), .setRule(app: "com.google.Chrome", mode: "follow", enforce: "ask"),
                                      .removeRule(app: "com.google.Chrome"), .open(app: "com.google.Chrome", urls: [], restart: true),
                                      .relaunch(app: "com.google.Chrome"), .relaunchAll, .cancel(app: "com.google.Chrome"),
                                      .resume(app: "com.google.Chrome")]
        for command in commands {
            let answer = ask(agent, command)
            XCTAssertEqual(answer?.exitCode, CLIExit.refused, "\(command)")
            XCTAssertTrue(answer?.output.contains("zonecloak show") ?? false)
        }
        // Switching protection takes an administrator: only a click in the window.
        XCTAssertEqual(ask(agent, .setEnabled(false))?.exitCode, CLIExit.refused)
        XCTAssertTrue(host.adminSent.isEmpty, "no command line brings up the administrator's dialog")
        XCTAssertEqual(ask(agent, .version)?.output, "0.3.0")
    }

    /// The session hooks let the protected apps run: only root can switch them on (review HS-1).
    func testTheSessionHooksWorkOnlyWhileRootHasSwitchedThemOn() {
        let agent = service()
        for ending in [true, false] {
            let answer = ask(agent, .debugSession(ending: ending))
            XCTAssertEqual(answer?.exitCode, CLIExit.refused)
            XCTAssertTrue(answer?.output.contains("test hooks are off") ?? false)
        }
        XCTAssertFalse(host.sent.contains { if case .sessionEnding = $0 { return true }; return false }, "nothing reached the helper")
        host.testHooks = true
        XCTAssertEqual(ask(agent, .debugSession(ending: true))?.exitCode, CLIExit.ok)
        XCTAssertTrue(host.sent.contains { if case .sessionEnding = $0 { return true }; return false })
    }

    func testTheStatusSaysWhatHoldsWithoutAZoneAnAddressOrAnApp() throws {
        let agent = service()
        advance(agent, 30)
        let text = try XCTUnwrap(ask(agent, .status(json: false))?.output)
        let json = try XCTUnwrap(ask(agent, .status(json: true))?.output)
        for output in [text, json] {
            for secret in ["Tokyo", "203.0.113", "Chrome", "JP"] { XCTAssertFalse(output.contains(secret), "\(output) names \(secret)") }
        }
        let report = try JSONDecoder().decode(AgentStatusReport.self, from: Data(json.utf8))
        XCTAssertTrue(report.helperReachable)
        XCTAssertEqual(report.protectedApps, 1)
    }

    func testAutostartOffRemovesTheLoginItemOf02() {
        host.outside[.loginItem] = .bool(true)
        let agent = service()
        // The migration finds no 0.2 files here; the login item is left to the command.
        XCTAssertEqual(ask(agent, .setStartAtLogin(false))?.exitCode, CLIExit.ok)
        XCTAssertNil(host.outside[.loginItem])
        XCTAssertEqual(ask(agent, .setStartAtLogin(true))?.exitCode, CLIExit.refused)
    }

    // MARK: - The move from 0.2.x

    func testTheFirstStartMovesA02DirectoryAndLeavesNoZoneBehind() throws {
        var config = Config(manualZone: "Europe/Paris")
        config.homeZone = "America/Los_Angeles"
        config.rules["com.google.Chrome"] = Rule(mode: .follow)
        config.rules["org.mozilla.firefox"] = Rule(mode: .real)
        try store.saveConfig(config)
        try store.saveState(EngineState())
        var manifest = Manifest()
        manifest.record([ManifestEntry(target: .sessionEnv(name: "TZ"), prior: nil, ours: .string("Europe/Paris"), writtenAt: host.wall)])
        try store.saveManifest(manifest)
        host.outside[.sessionEnv(name: "TZ")] = .string("Europe/Paris")
        host.outside[.loginItem] = .bool(true)
        host.installed["com.google.Chrome"] = "/Applications/Google Chrome.app"
        let log = store.logsURL.appendingPathComponent("2026-11-30.log")
        try Data("2026-11-30T10:00:00Z system zone changed to America/Los_Angeles (exit 203.0.113.7)\n".utf8).write(to: log)
        FileManager.default.createFile(atPath: store.canaryURL.appendingPathComponent("result").path, contents: Data("Asia/Tokyo".utf8))

        let agent = service()

        // The list for the installer.
        let moved = try XCTUnwrap(store.loadMigratedProtected())
        XCTAssertEqual(moved.protectedApps.map(\.bundlePath), ["/Applications/Google Chrome.app"])
        XCTAssertEqual(agent.state.migrationNotes, [.chosenZoneReplaced, .realZoneDropped("org.mozilla.firefox")])
        // What 0.2.x changed outside is taken back.
        XCTAssertNil(host.outside[.sessionEnv(name: "TZ")])
        XCTAssertNil(host.outside[.loginItem])
        // Its files are gone, its log scrubbed, the self-check's results removed.
        for name in ["config.json", "state.json", "manifest.json"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(name).path), name)
        }
        let scrubbed = try String(contentsOf: log, encoding: .utf8)
        XCTAssertFalse(scrubbed.contains("Los_Angeles"))
        XCTAssertFalse(scrubbed.contains("203.0.113"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.canaryURL.path), [])
        // Once: the next start finds nothing to move.
        XCTAssertFalse(AgentMigration.pending(store))
        // The notes go when the user has read them.
        agent.dismissMigrationNotes()
        XCTAssertEqual(store.loadAgentState(now: host.wall).migrationNotes, [])
    }

    // MARK: - Restore

    func testRestoreTakesTheAgentsFixesBackAndSaysTheHelpersAreTheUninstallers() throws {
        var state = AgentState()
        let steps = [FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh-Hans_CN"), value: .text("zh-Hans_JP"))]
        state.fixes.record.record(steps, at: 100)
        try store.saveAgentState(state)
        host.region = "zh-Hans_JP"
        let answer = AgentService.restoreOffline(store: store, host: host, language: .en, now: host.wall)
        XCTAssertEqual(answer.exitCode, CLIExit.ok)
        XCTAssertEqual(host.region, "zh-Hans_CN")
        XCTAssertTrue(answer.output.contains("undone: 1"))
        XCTAssertTrue(answer.output.contains("uninstaller"))
        XCTAssertTrue(store.loadAgentState(now: host.wall).fixes.record.entries.isEmpty)
        // The user changed it since: theirs stays, and the answer says so.
        state.fixes.record.record(steps, at: 100)
        try store.saveAgentState(state)
        host.region = "en_GB"
        let conflict = AgentService.restoreOffline(store: store, host: host, language: .en, now: host.wall)
        XCTAssertEqual(conflict.exitCode, CLIExit.conflicts)
        XCTAssertEqual(host.region, "en_GB")
    }

    func testARestoreInTheRunningAgentIsNotUndoneByItsNextCheck() throws {
        let agent = service()
        advance(agent, 60)
        XCTAssertEqual(host.region, "zh-Hans_JP")
        let answer = ask(agent, .restore)
        XCTAssertEqual(answer?.exitCode, CLIExit.ok)
        XCTAssertEqual(host.region, "zh-Hans_CN")
        XCTAssertTrue(agent.fixesSuspended)
        advance(agent, 1_300)
        XCTAssertEqual(host.region, "zh-Hans_CN", "the uninstaller boots the agent out next")
    }

    func testThePreferredLanguagesFollowTheExitAndTheUninstallersRestorePutsThemBack() {
        host.languages = ["zh-Hans-CN", "en-CN", "en"]
        let agent = service()
        advance(agent, 60)
        XCTAssertEqual(host.region, "zh-Hans_JP")
        XCTAssertEqual(host.languages, ["zh-Hans-JP", "en-JP", "en"])
        XCTAssertEqual(agent.state.fixes.record.entries.map(\.target), [.regionFormat])
        XCTAssertEqual(agent.state.fixes.languages.entry(for: .preferredLanguages)?.original, .list(["zh-Hans-CN", "en-CN", "en"]))
        XCTAssertEqual(store.loadAgentState(now: host.wall).fixes.languages, agent.state.fixes.languages, "on disk before the write")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.agentLanguagesURL.path), "in a file of their own")
        XCTAssertFalse((try? String(contentsOf: store.agentStateURL, encoding: .utf8))?.contains("preferredLanguages") ?? true,
                       "nothing of them in agent.json, which a 0.4.0 agent rewrites")
        XCTAssertEqual(agent.state.fixes.status[.regionFollowsExit], .applied)
        // The uninstaller's restore: both back.
        XCTAssertEqual(ask(agent, .restore)?.exitCode, CLIExit.ok)
        XCTAssertEqual(host.region, "zh-Hans_CN")
        XCTAssertEqual(host.languages, ["zh-Hans-CN", "en-CN", "en"])
        XCTAssertTrue(store.loadAgentState(now: host.wall).fixes.nothingOnRecord)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.agentLanguagesURL.path), "back as they were: the file goes")
    }

    func testPreferredLanguagesTheUserChangedSinceStayAndTheRestoreSaysSo() {
        host.languages = ["en-CN"]
        let agent = service()
        advance(agent, 60)
        XCTAssertEqual(host.languages, ["en-JP"])
        host.languages = ["fr-FR", "en-JP"]
        let answer = ask(agent, .restore)
        XCTAssertEqual(answer?.exitCode, CLIExit.conflicts)
        XCTAssertEqual(host.languages, ["fr-FR", "en-JP"])
        XCTAssertEqual(host.region, "zh-Hans_CN", "the region format comes back all the same")
        XCTAssertEqual(store.loadAgentState(now: host.wall).fixes.languages.entries.map(\.target), [.preferredLanguages],
                       "kept on record")
    }

    // MARK: - The loop, end to end

    func testTheRegionFollowsAnExitTheHelperConfirmedAndItsOriginalIsRecordedFirst() {
        host.userCities = ["com.apple.preferences.timezone.selected_city": Data([1])]
        let agent = service()
        advance(agent, 60)
        XCTAssertEqual(host.region, "zh-Hans_JP")
        XCTAssertTrue(host.userCities.isEmpty)
        let record = agent.state.fixes.record
        XCTAssertEqual(record.entry(for: .regionFormat)?.original, .text("zh-Hans_CN"))
        XCTAssertEqual(agent.state.fixes.status[.regionFollowsExit], .applied)
        XCTAssertEqual(agent.state.fixes.status[.cityKeysRemoved], .applied)
        // The stored city is gone without its original: it names the home, and the state directory
        // is readable by every unsandboxed app of the user (review agent-json-keeps-real-city).
        XCTAssertEqual(record.entries.map(\.target), [.regionFormat])
        let onDisk = try? Data(contentsOf: store.home.appendingPathComponent("agent.json"))
        XCTAssertNotNil(onDisk)
        XCTAssertFalse(String(decoding: onDisk ?? Data(), as: UTF8.self).contains("selected_city"))
        // A heartbeat carried the confirmed exit; the helper took the submission.
        XCTAssertTrue(host.sent.contains { if case .submitExit = $0 { return true } else { return false } })
        // The exit check's conclusions are logged by kind, with no zone in them.
        XCTAssertTrue(host.lines.contains("the exit check: confirmed"), "\(host.lines)")
        XCTAssertFalse(host.lines.contains { $0.contains("Asia/") || $0.contains("Tokyo") })
    }

    func testTheAgentFreezesItsUsersProtectedAppsWhenTheHelperFallsSilentAndLetsThemGoWhenItAnswers() {
        host.table = [ProcessEntry(pid: 400, ppid: 1, uid: 501, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                                   name: "Google Chrome", startTime: 10),
                      ProcessEntry(pid: 401, ppid: 1, uid: 0, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                                   name: "Google Chrome", startTime: 10)]
        let agent = service()
        advance(agent, 6)
        host.helperAnswers = false
        advance(agent, 25)
        XCTAssertEqual(host.signals.first?.pids, [400], "its own user's process only")
        XCTAssertEqual(host.signals.first?.stop, true)
        XCTAssertEqual(host.recordsAtStop.first?.map(\.pid), [400], "recorded before the signal")
        XCTAssertTrue(agent.snapshot.agentFreezes)
        host.helperAnswers = true
        advance(agent, 10)
        XCTAssertEqual(host.signals.last?.pids, [400])
        XCTAssertEqual(host.signals.last?.stop, false)
        XCTAssertTrue(store.loadAgentState(now: host.wall).ownFreeze.records.isEmpty)
    }

    func testQuittingLetsWhatTheAgentFrozeGoOnAndEndsTheProcess() {
        host.table = [ProcessEntry(pid: 400, ppid: 1, uid: 501, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                                   name: "Google Chrome", startTime: 10)]
        let agent = service()
        advance(agent, 6)
        host.helperAnswers = false
        advance(agent, 25)
        let answer = ask(agent, .quit(handover: false))
        XCTAssertEqual(answer?.exitCode, CLIExit.ok)
        XCTAssertEqual(host.signals.last?.stop, false)
        XCTAssertEqual(host.terminated, 1)
        XCTAssertEqual(ask(agent, .version)?.exitCode, CLIExit.error, "nothing new is taken on by an agent that is leaving")
    }

    func testFollowingAgainThatWentThroughIsMeasuredAtOnce() {
        let agent = service()
        advance(agent, 6)
        var reply: HelperReply?
        agent.admin(.manualZone(nil)) { reply = $0 }
        XCTAssertEqual(reply, .accepted)
        XCTAssertEqual(host.adminSent, [.manualZone(nil)])
        XCTAssertTrue(host.sent.contains(.status), "the status is asked for at once")
    }

    func testTheSelfTestIsAskedOfTheHelper() {
        let agent = service()
        let answer = ask(agent, .doctor(session: false, browsers: false))
        XCTAssertEqual(answer?.exitCode, CLIExit.ok)
        XCTAssertTrue(host.sent.contains(.selfTest))
        if case .answered = agent.selfTest {} else { XCTFail("the helper's answer is noted") }
        host.helperAnswers = false
        XCTAssertEqual(ask(agent, .doctor(session: false, browsers: false))?.exitCode, CLIExit.error)
        XCTAssertEqual(agent.selfTest, .failed)
    }

    func testTheAppsToRestartFollowTheFirstSwitch() {
        host.status.acceptedZone = nil
        host.instances = [RunningInstance(bundleID: "com.google.Chrome", pid: 400, startTime: 1_000, hasZoneVariable: false, runtime: nil)]
        let agent = service()
        // Before the first check (the network settles for ten seconds after the start).
        advance(agent, 5)
        XCTAssertEqual(agent.appsToRestart, [], "no zone set yet")
        host.status.acceptedZone = "Asia/Tokyo"
        advance(agent, 15)
        XCTAssertEqual(agent.appsToRestart, ["com.google.Chrome"], "it was running at the first switch")
        XCTAssertNotNil(agent.state.firstSwitchAt)
        XCTAssertNotNil(agent.state.acceptedZoneDigest)
        XCTAssertFalse((try? String(contentsOf: store.agentStateURL, encoding: .utf8))?.contains("Tokyo") ?? true, "only a digest is kept")
    }

    /// 0.4.5: the offer of the new fixes is for a Mac updated from 0.4.4 only. Once the helper's
    /// status has had one of the fixes the offer turns on (a fresh install has them from the start;
    /// an updated Mac once the offer was taken), the offer is settled for good: turning the fix off
    /// later, from its row, by restoring everything or from the command line, never brings it back.
    func testTheNewFixesOfferIsSettledOnceTheHelperHasHadTheFixes() {
        host.status.fixes = [.locationServicesOff: .applied]
        let agent = service()
        advance(agent, 15)
        XCTAssertFalse(agent.state.newFixesDeclined, "an updated Mac is offered the new fixes")
        host.status.fixes[.routerAddressQueriesBlocked] = .pending
        advance(agent, 15)
        XCTAssertTrue(agent.state.newFixesDeclined, "the helper has the new fix: the offer is settled")
        host.status.fixes[.routerAddressQueriesBlocked] = nil
        advance(agent, 15)
        XCTAssertTrue(agent.state.newFixesDeclined)
        XCTAssertTrue((try? String(contentsOf: store.agentStateURL, encoding: .utf8))?.contains("newFixesDeclined") ?? false, "kept across runs")
    }

    /// The opt-in lease pin is not among the fixes the offer turns on: having it settles nothing.
    func testTheLeasePinAloneDoesNotSettleTheOffer() {
        host.status.fixes = [.locationServicesOff: .applied, .localNetworkDetailsHidden: .applied]
        let agent = service()
        advance(agent, 15)
        XCTAssertFalse(agent.state.newFixesDeclined)
    }
}

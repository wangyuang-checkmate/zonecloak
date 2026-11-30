import XCTest
@testable import ZCCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Rules that came out of the review of the store, the driver and the command handling, and
/// of the check of that review: the self-check's variables in the login session are journalled,
/// an instance whose state directory was removed leaves, a quit ends things once and in order,
/// and a restart whose promise cannot be saved is not started.
final class ServiceHardeningTests: XCTestCase {
    private var root: URL!
    private var store: Store!
    private var platform: FakePlatform!
    private var host: FakeHost!
    private var service: Service!
    private var replies: [String: [CLIResponse]] = [:]

    private let chrome = FakePlatform.chrome
    private let word = FakePlatform.word
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Europe/Berlin", "America/New_York"])
    private let tz = OwnedTarget.sessionEnv(name: "TZ")
    private let xpc = OwnedTarget.sessionEnv(name: "__XPC_TZ")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-hardening-\(UUID().uuidString)", isDirectory: true)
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

    private func manage(_ app: BundleID, enforce: String = "ask") {
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, 0)
        XCTAssertEqual(ask(.setRule(app: app, mode: "follow", enforce: enforce)).exitCode, 0)
    }

    private func journalOnDisk() -> Manifest {
        if case .value(let manifest) = Store(home: root).loadManifest(now: platform.clock) { return manifest }
        return Manifest()
    }

    /// Makes every atomic write of that file fail: a directory sits where its temporary file goes.
    private func blockWrites(of url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(getpid()).tmp")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
    }

    private func holdTheLock(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(store.beginAppStart(origin: .plain, now: { [platform] in platform!.clock }), .run, file: file, line: line)
    }

    // MARK: The self-check's variables in the login session

    func testTheSessionProbeIsJournalledAndTakenBack() {
        boot()
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .started)
        XCTAssertEqual(host.external[tz], .string("Europe/Berlin"))
        XCTAssertEqual(host.external[xpc], .string("Europe/Berlin"))
        XCTAssertEqual(platform.sessionZone, "Europe/Berlin", "the engine was told")
        let journal = journalOnDisk()
        XCTAssertEqual(journal.entry(for: tz)?.ours, .string("Europe/Berlin"), "on disk, so that a tool that dies now leaves a record")
        XCTAssertEqual(journal.entry(for: xpc)?.ours, .string("Europe/Berlin"))
        XCTAssertNil(journal.entry(for: tz)?.prior)

        service.endSessionProbe()
        XCTAssertNil(host.external[tz])
        XCTAssertNil(host.external[xpc])
        XCTAssertNil(platform.sessionZone)
        XCTAssertTrue(journalOnDisk().entries.isEmpty)
        service.endSessionProbe()       // safe to call again
        XCTAssertEqual(host.applied.count, 4, "two written, two taken back, nothing more")
    }

    func testTheSessionProbeLeavesAVariableOfSomebodyElseAlone() {
        for occupied in [tz, xpc] {
            host = FakeHost()
            host.platform = platform
            host.external[occupied] = .string("America/New_York")
            boot()
            XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .occupied, "\(occupied)")
            XCTAssertEqual(host.applied, [], "neither variable is written when one of them is somebody else's")
            XCTAssertEqual(host.external[occupied], .string("America/New_York"))
            XCTAssertTrue(service.manifest.entries.isEmpty)
        }
    }

    func testTheSessionProbeSetsNothingWhenItCannotBeJournalled() throws {
        boot()
        try blockWrites(of: store.manifestURL)
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .failed)
        XCTAssertNil(host.external[tz], "no journal, no write")
        XCTAssertNil(host.external[xpc])
        XCTAssertEqual(host.applied.filter { if case .write = $0 { return true } else { return false } }, [])
    }

    func testAHalfSetSessionProbeIsTakenBack() {
        boot()
        host.failingTargets = [xpc]
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .failed)
        XCTAssertNil(host.external[tz], "the one that was set is taken back")
        XCTAssertNil(host.external[xpc])
        XCTAssertTrue(service.manifest.entries.isEmpty)
    }

    func testTheSessionProbeIsNotStartedByAToolThatIsQuitting() {
        boot()
        service.beginQuit(handover: false, completion: {})
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .failed)
        XCTAssertEqual(host.applied, [])
    }

    func testVariablesLeftByARunThatDiedAreTakenBackAtTheNextStart() {
        boot()
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .started)
        // The tool dies here. The variables stay in the session, the journal stays on disk.
        let next = Service(store: Store(home: root), platform: platform, host: host, catalog: catalog, version: "0.1.0", language: .en)
        platform.driver = next.driver
        next.start()
        XCTAssertNil(host.external[tz])
        XCTAssertNil(host.external[xpc])
        XCTAssertNil(platform.sessionZone)
        XCTAssertTrue(journalOnDisk().entries.isEmpty)
    }

    func testVariablesLeftByARunThatDiedAreTakenBackByARestoreWithoutTheApp() {
        boot()
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .started)
        let answer = Service.restoreOffline(store: Store(home: root), host: host, language: .en, now: platform.clock)
        XCTAssertEqual(answer.exitCode, CLIExit.ok, answer.output)
        XCTAssertNil(host.external[tz])
        XCTAssertNil(host.external[xpc])
        XCTAssertTrue(journalOnDisk().entries.isEmpty)
    }

    func testAVariableSomebodyChangedDuringTheProbeIsLeftAndReported() {
        boot()
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .started)
        host.external[tz] = .string("America/New_York")     // somebody else, in those seconds
        let result = service.restore()
        XCTAssertFalse(result.clean)
        XCTAssertEqual(host.external[tz], .string("America/New_York"), "theirs now: left alone")
        XCTAssertNil(host.external[xpc], "ours still: taken back")
    }

    func testARestoreDuringTheProbeTakesTheVariablesBack() {
        boot()
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .started)
        let result = service.restore()
        XCTAssertTrue(result.clean, result.text)
        XCTAssertNil(host.external[tz])
        XCTAssertNil(host.external[xpc])
    }

    func testAQuitDuringTheProbeTakesTheVariablesBack() {
        boot()
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .started)
        service.beginQuit(handover: false, completion: {})
        XCTAssertEqual(host.terminated, 1)
        XCTAssertNil(host.external[tz])
        XCTAssertNil(host.external[xpc])
        XCTAssertTrue(journalOnDisk().entries.isEmpty)
    }

    func testTheProbeDoesNotTouchTheLoginItem() {
        boot()
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, 0)
        XCTAssertEqual(host.external[.loginItem], .bool(true))
        // The user switches the item off in System Settings; the tool is not asked.
        host.external[.loginItem] = nil
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .started)
        service.endSessionProbe()
        XCTAssertNil(host.external[.loginItem], "only the two variables are looked at")
    }

    func testALaunchWhileTheSessionHoldsTheProbesZoneCarriesTheZoneItself() {
        boot()
        manage(chrome)
        // The probe's zone happens to be the zone Chrome is to get.
        XCTAssertEqual(service.beginSessionProbe("Asia/Tokyo"), .started)
        XCTAssertEqual(ask(.open(app: chrome, urls: [], restart: false)).exitCode, 0)
        XCTAssertEqual(platform.launches.last?.environment["TZ"], "Asia/Tokyo",
                       "the variable is gone again in a moment: the app does not depend on having read it")
        XCTAssertEqual(platform.launches.last?.environment["__XPC_TZ"], "Asia/Tokyo")
        service.endSessionProbe()
        platform.advance(10)
        XCTAssertEqual(service.driver.rows().first { $0.bundleID == chrome }?.status, .active(.injected))
    }

    // MARK: A state directory that is removed under the running app

    func testAStoreKnowsWhenItsLockFileIsGone() throws {
        XCTAssertFalse(store.lostTheLockFile, "a store that holds no lock has none to lose")
        holdTheLock()
        XCTAssertTrue(store.holdsLock)
        XCTAssertFalse(store.lostTheLockFile)

        try FileManager.default.removeItem(at: root)
        XCTAssertTrue(store.lostTheLockFile)
        XCTAssertFalse(store.holdsLock)
        XCTAssertThrowsError(try store.saveConfig(Config(manualZone: "Asia/Tokyo")))

        // A command line makes the directory anew, and another instance takes the lock on the new file.
        let other = Store(home: root)
        try other.prepare()
        XCTAssertFalse(other.isLocked(), "to everybody else nothing holds the state directory")
        XCTAssertEqual(other.beginAppStart(origin: .plain, now: { 1_000_000 }), .run)
        XCTAssertTrue(store.lostTheLockFile, "the file at the path is not the one this store holds")
        XCTAssertThrowsError(try store.saveConfig(Config(manualZone: "Asia/Tokyo")))
        XCTAssertThrowsError(try store.saveState(EngineState()))
        XCTAssertThrowsError(try store.saveManifest(Manifest()))
        XCTAssertThrowsError(try store.respond(CLIResponse(id: UUID().uuidString, exitCode: 0, output: "")))
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        XCTAssertEqual(left, ["canary", "inbox", "logs", "outbox", "state.lock"], "the old instance wrote nothing into the new directory")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: other.outboxURL.path), [])
        other.releaseLock()
    }

    func testAnInstanceWhoseStateDirectoryWasRemovedLeaves() throws {
        holdTheLock()
        boot()
        manage(chrome)
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, 0)
        XCTAssertEqual(host.external[.loginItem], .bool(true))

        try FileManager.default.removeItem(at: root)
        service.pollInbox()
        XCTAssertTrue(service.stateDirectoryGone)
        XCTAssertEqual(host.terminated, 1, "it leaves")
        XCTAssertNil(host.external[.loginItem], "what it changed outside is taken back while it still knows what that was")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "and it does not make the directory again")

        service.pollInbox()
        XCTAssertEqual(host.terminated, 1, "once")
    }

    /// The directory has been made anew by the time the old instance notices: a successor is
    /// coming. It starts from nothing and knows of no login item, so the item goes with the
    /// instance that registered it; nothing is written into the successor's directory.
    func testAnInstanceThatLeavesWithASuccessorWritesNothingIntoItsDirectory() throws {
        holdTheLock()
        boot()
        manage(chrome)
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, 0)
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .started)

        try FileManager.default.removeItem(at: root)
        // A command line makes the directory anew and leaves a request for whoever comes next.
        let client = Store(home: root)
        try client.prepare()
        let request = CLIRequest(id: UUID().uuidString, createdAt: platform.clock, command: .status(json: false))
        try client.submit(request)

        service.pollInbox()
        XCTAssertEqual(host.terminated, 1, "it leaves")
        XCTAssertTrue(client.hasRequest(id: request.id), "and does not take what is meant for the next instance")
        XCTAssertNil(client.takeResponse(id: request.id), "it answers nothing into the new directory")
        XCTAssertFalse(FileManager.default.fileExists(atPath: client.configURL.path), "and writes nothing into it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: client.stateURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: client.manifestURL.path))
        XCTAssertNil(host.external[.loginItem], "a successor that starts from nothing is not left an item it knows nothing of")
        XCTAssertNil(host.external[tz], "its own variables in the session it takes back as well")
        XCTAssertNil(host.external[xpc])
    }

    /// The successor has been set up by the time the old instance notices, and its settings ask
    /// for the start at login: the item is the app's, not the instance's, and stays.
    func testAnInstanceThatLeavesKeepsTheLoginItemForASuccessorThatAsksForIt() throws {
        holdTheLock()
        boot()
        manage(chrome)
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, 0)
        XCTAssertEqual(service.beginSessionProbe("Europe/Berlin"), .started)

        try FileManager.default.removeItem(at: root)
        let successor = Store(home: root)
        try successor.prepare()
        var theirs = Config(manualZone: "Asia/Tokyo")
        theirs.startAtLogin = true
        try successor.saveConfig(theirs)

        service.pollInbox()
        XCTAssertEqual(host.terminated, 1, "it leaves")
        XCTAssertEqual(host.external[.loginItem], .bool(true), "the login item is left to the successor that asks for it")
        XCTAssertNil(host.external[tz], "its own variables in the session it does take back")
        XCTAssertNil(host.external[xpc])
    }

    func testAnInstanceThatLeavesFinishesTheRestartThatIsUnderWay() throws {
        holdTheLock()
        boot()
        manage(chrome)
        platform.quitDelay = 2
        platform.coldStart(chrome)
        service.perform(.relaunch(chrome))
        XCTAssertEqual(platform.terminated.count, 1)

        try FileManager.default.removeItem(at: root)
        service.pollInbox()
        XCTAssertEqual(host.terminated, 0, "Chrome was quit for a restart: it comes back first")
        platform.advance(15)
        XCTAssertEqual(platform.instances(chrome).count, 1)
        XCTAssertEqual(platform.launches.last?.environment["TZ"], "Asia/Tokyo")
        XCTAssertEqual(host.terminated, 1)
    }

    func testAnInstanceDoesNotLeaveWhileAClickInTheMenuIsBeingCarriedOut() throws {
        holdTheLock()
        boot()
        try FileManager.default.removeItem(at: root)
        var duringTheMessage = -1
        // The message of "Restore everything" is on the screen; the timer behind the next look
        // at the inbox fires meanwhile.
        service.onMessage = { [weak self] _ in
            guard let self = self else { return }
            self.service.pollInbox()
            duringTheMessage = self.host.terminated
        }
        service.perform(.restoreAll)
        XCTAssertEqual(duringTheMessage, 0, "not under a message that is still on the screen")
        XCTAssertEqual(host.terminated, 1, "but as soon as the click has been carried out")
    }

    func testRestoreIsNotCleanInTheMomentsAfterTheStateDirectoryWasRemoved() throws {
        holdTheLock()
        boot()
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, 0)
        try FileManager.default.removeItem(at: root)
        let result = service.restore()
        XCTAssertFalse(result.clean, "the switched-off configuration could not be saved")
        XCTAssertNil(host.external[.loginItem], "undone all the same")
        XCTAssertFalse(result.text.contains("The master switch is now off"), result.text)
    }

    // MARK: A restart whose promise cannot be saved

    func testARestartWhosePromiseCannotBeSavedIsNotStartedAndSaysWhy() throws {
        boot()
        manage(chrome, enforce: "auto")
        let running = platform.coldStart(chrome, tz: "Asia/Tokyo")     // runs right: nothing to repair
        XCTAssertEqual(ask(.setZone("Europe/Berlin")).exitCode, 0)
        try blockWrites(of: store.stateURL)

        let id = send(.relaunch(app: chrome))
        platform.advance(5)
        XCTAssertEqual(platform.terminated, [], "no quit is sent while the promise to reopen is not on disk")
        XCTAssertEqual(platform.instances(chrome).map(\.key), [running])
        XCTAssertEqual(replies[id]?.first?.exitCode, CLIExit.error)
        XCTAssertEqual(replies[id]?.first?.output, "Chrome was not restarted: its restart could not be saved first")
        XCTAssertNil(service.driver.state.intents[chrome], "nothing was quit, so nothing is owed")
        XCTAssertTrue(service.driver.state.autoDemoted.isEmpty, "a disk that cannot be written says nothing about Chrome")

        // Once the disk can be written again, the same request goes through.
        try FileManager.default.removeItem(at: store.stateURL.deletingLastPathComponent()
            .appendingPathComponent(".state.json.\(getpid()).tmp"))
        let again = send(.relaunch(app: chrome))
        platform.advance(10)
        XCTAssertEqual(replies[again]?.first?.exitCode, CLIExit.ok, replies[again]?.first?.output ?? "")
        XCTAssertEqual(platform.launches.last?.environment["TZ"], "Europe/Berlin")
    }

    /// Planner-level: the FIRST request for a restart is held back, so the app was never asked.
    func testAFirstQuitThatWasNotSentEndsTheRestartWithoutBlame() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        let old = sim.coldStart(Sim.word, startedAgo: 100)
        // The platform's part is played by hand: the quit request is planned and then not sent.
        var actions = Planner.step(&sim.state, config: sim.config, world: sim.world, event: .userRelaunch(bundleID: Sim.word, urls: []))
        XCTAssertTrue(actions.contains(.terminate(old)), "precondition: the first request is planned")
        actions = Planner.step(&sim.state, config: sim.config, world: sim.world, event: .terminateNotSent(old))
        XCTAssertNil(sim.state.intents[Sim.word], "nothing was quit, so nothing is owed")
        XCTAssertTrue(actions.contains(.report(AppReport(Sim.word, .abandoned(.notSaved)))))
        XCTAssertTrue(sim.state.autoDemoted.isEmpty)
        XCTAssertEqual(sim.row(Sim.word).status, .needsRelaunch, "it still runs, and can be asked again")
    }

    /// A REPEAT that is held back is another matter: the app was asked already and may quit any
    /// moment, so the promise to reopen it stands (finding D1 of the review before the release).
    func testARepeatedQuitThatWasNotSentKeepsThePromise() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        let old = sim.coldStart(Sim.word, startedAgo: 100)
        sim.quitDelay = 8
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(4)                  // the first repeat, at three seconds, has gone out
        XCTAssertGreaterThan(sim.state.quitAsks[Sim.word] ?? 1, 1, "precondition: the request was repeated")
        sim.clearActions()
        sim.send(.terminateNotSent(old))
        XCTAssertNotNil(sim.state.intents[Sim.word], "the app was asked to quit: it is still owed its reopen")
        XCTAssertTrue(sim.reports.isEmpty)
        sim.advance(15)
        XCTAssertEqual(sim.instances(Sim.word).count, 1, "it quit for the first request and was reopened")
        XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
    }

    // MARK: Ending

    func testALogoutAnnouncedWhileAQuitWaitsForARestartEndsTheWaitAtOnce() {
        boot()
        manage(chrome)
        platform.quitDelay = 20
        platform.coldStart(chrome)
        let restart = send(.relaunch(app: chrome))
        let quit = send(.quit(handover: false))
        XCTAssertEqual(host.terminated, 0, "the quit waits for the restart that is under way")
        XCTAssertFalse(service.quitFinished)

        service.noteLogoutAnnounced()
        XCTAssertTrue(service.quitFinished)
        XCTAssertEqual(host.terminated, 1, "the session is ending: nothing is waited for")
        XCTAssertEqual(replies[quit]?.count, 1)
        XCTAssertEqual(replies[quit]?.first?.exitCode, CLIExit.ok)
        XCTAssertEqual(replies[restart]?.count, 1, "whoever waited for the restart is answered too")
        XCTAssertTrue(service.driver.state.intents.isEmpty, "a logout drops the promises")
        XCTAssertTrue(service.driver.state.cleanShutdown)
    }

    func testEverythingIsOnDiskBeforeTheAnswerThatEndsTheProcess() {
        boot()
        manage(chrome)
        platform.quitDelay = 20
        platform.coldStart(chrome)
        send(.relaunch(app: chrome))
        send(.quit(handover: false))
        var onDiskWhenEnding: Bool?
        host.onTerminate = { [root, platform] in
            if case .value(let state) = Store(home: root!).loadState(now: platform!.clock) {
                onDiskWhenEnding = state.cleanShutdown && state.intents.isEmpty
            }
        }
        service.quitForLogout()
        XCTAssertEqual(host.terminated, 1)
        XCTAssertEqual(onDiskWhenEnding, true, "the process may be gone the moment the host is told")
    }

    func testTheHostIsToldToEndOnceHoweverOftenAQuitIsAskedFor() {
        boot()
        service.beginQuit(handover: false, completion: {})
        XCTAssertEqual(host.terminated, 1)
        service.quitForLogout()
        service.noteLogoutAnnounced()
        service.beginQuit(handover: true, completion: {})
        XCTAssertEqual(host.terminated, 1)
    }

    /// A second way of quitting after the first has finished changes nothing on disk and tells
    /// the host nothing more. Here a hand-over (the installer replacing the app: promises are
    /// kept for the next version) is followed by a logout (which drops them when it comes
    /// first). What keeps the promise is that the first finishing stopped the engine; the
    /// service's own once-guard is belt and braces, and no test can fail for it alone.
    func testASecondWayOfQuittingChangesNothingOnDiskAndTellsTheHostNothingMore() throws {
        boot()
        manage(chrome)
        platform.quitDelay = 20
        platform.holdLaunches = true
        platform.coldStart(chrome)
        send(.relaunch(app: chrome))
        service.beginQuit(handover: true, completion: {})
        platform.advance(40)            // the drain runs out with the restart still under way
        XCTAssertEqual(host.terminated, 1)
        func promisesOnDisk() -> Int {
            if case .value(let state) = Store(home: root).loadState(now: platform.clock) { return state.intents.count }
            return -1
        }
        XCTAssertEqual(promisesOnDisk(), 1, "precondition: handed over with the promise on disk")
        service.quitForLogout()
        XCTAssertEqual(promisesOnDisk(), 1, "the promise that was handed over is still on disk")
        XCTAssertEqual(host.terminated, 1, "and the host was told to end once")
    }

    // MARK: The system asks whether the process may end (what the app delegate does with the gate)

    /// The app delegate's part, without AppKit: what it answers and what it then asks of the system.
    private final class Delegate {
        var gate = TerminationGate()
        var asked: [TerminationGate.Ending] = []
        let service: Service

        init(_ service: Service, _ host: FakeHost) {
            self.service = service
            host.onTerminate = { [unowned self] in self.asked.append(self.gate.finished()) }
        }

        /// The system's question.
        func shouldTerminate(logout: Bool = false) -> TerminationGate.Answer {
            if gate.mayTerminate { return .now }
            gate.beginDeciding()
            if logout {
                service.quitForLogout()
                return gate.decide(quitFinished: true)
            }
            service.beginQuit(handover: false, completion: {})
            return gate.decide(quitFinished: service.quitFinished)
        }
    }

    func testAskedByTheSystemWithNothingUnderWayTheAnswerIsNowAndNoReplyIsGiven() {
        boot()
        let delegate = Delegate(service, host)
        XCTAssertEqual(delegate.shouldTerminate(), .now)
        XCTAssertEqual(delegate.asked, [.nothing], "no reply, and no request to be ended, while the question was being answered")
        XCTAssertFalse(delegate.gate.replyOwed)
    }

    func testAskedByTheSystemWithARestartUnderWayTheAnswerIsLaterAndTheReplyFollows() {
        boot()
        manage(chrome)
        platform.quitDelay = 2
        platform.coldStart(chrome)
        service.perform(.relaunch(chrome))
        let delegate = Delegate(service, host)
        XCTAssertEqual(delegate.shouldTerminate(), .later)
        XCTAssertEqual(delegate.asked, [])
        platform.advance(15)
        XCTAssertEqual(platform.instances(chrome).count, 1, "the restart was finished first")
        XCTAssertEqual(delegate.asked, [.reply], "exactly one reply, after the answer")
    }

    func testTheToolsOwnQuitAsksToBeEndedAndTheQuestionThenGetsNow() {
        boot()
        let delegate = Delegate(service, host)
        XCTAssertEqual(ask(.quit(handover: false)).exitCode, CLIExit.ok)
        XCTAssertEqual(delegate.asked, [.terminate])
        XCTAssertEqual(delegate.shouldTerminate(), .now)
        XCTAssertEqual(delegate.asked, [.terminate], "nothing is asked twice")
    }

    func testALogoutWhileAQuitWaitsAnswersNowWithoutAskingToBeEndedInTheMiddle() {
        boot()
        manage(chrome)
        platform.quitDelay = 20
        platform.coldStart(chrome)
        send(.relaunch(app: chrome))
        send(.quit(handover: false))
        let delegate = Delegate(service, host)
        XCTAssertEqual(delegate.shouldTerminate(logout: true), .now)
        XCTAssertEqual(delegate.asked, [.nothing], "the quit that was waiting ended inside the question; that is not a second request")
    }

    func testAskedByTheSystemInTheMiddleOfALookAtTheInboxTheAnswerIsNow() throws {
        boot()
        let delegate = Delegate(service, host)
        var answer: TerminationGate.Answer?
        // A request whose handling runs the run loop (here: the menu held open), and the system's
        // question arrives in there.
        host.whileMenuIsShown = { answer = delegate.shouldTerminate() }
        try store.submit(CLIRequest(id: UUID().uuidString, createdAt: platform.clock, command: .debugShowMenu(holdSeconds: 1)))
        service.pollInbox()
        XCTAssertEqual(answer, .now, "the service has finished quitting; \"later\" would wait for a reply that the look underneath owes")
    }

    // MARK: Timings from the file

    func testTimingsFromTheFileAreKeptWithinBounds() {
        XCTAssertEqual(Timing().withinBounds(), Timing(), "the defaults are within their own bounds")
        var short = Timing()        // what the end-to-end tests write
        short.quitTimeout = 6
        short.reopenDelay = 2
        short.observeInterval = 5
        short.launchTimeout = 20
        short.repairWindow = 10
        short.guardWindow = 120
        short.crashIntentGrace = 60
        XCTAssertEqual(short.withinBounds(), short)
        short.reopenDelay = 6
        XCTAssertEqual(short.withinBounds(), short)

        var odd = Timing()
        odd.observeInterval = 0
        odd.quitTimeout = -3
        odd.repairWindow = 1e12
        odd.launchTimeout = .nan
        odd.guardLimit = 0
        let bounded = odd.withinBounds()
        XCTAssertEqual(bounded.observeInterval, 1)
        XCTAssertEqual(bounded.quitTimeout, 1)
        XCTAssertEqual(bounded.repairWindow, 60, "the ten-second limit on automatic repair cannot be written away")
        XCTAssertEqual(bounded.launchTimeout, Timing().launchTimeout)
        XCTAssertEqual(bounded.guardLimit, 2)
    }

    // MARK: A configuration that had to be cleaned

    func testACleanedConfigurationIsSaidOnceAndOneCopyIsKept() throws {
        var written = Config(manualZone: "Asia/Tokyo")
        written.rules[chrome] = Rule(mode: .fixed("Europe/Berlim"), enforce: .auto)
        written.rules[FakePlatform.finder] = Rule(mode: .follow, enforce: .auto)
        try store.saveConfig(written)
        boot()
        XCTAssertEqual(service.notices.count, 1)
        XCTAssertTrue(service.notices[0].contains(chrome) && service.notices[0].contains(FakePlatform.finder), service.notices[0])
        XCTAssertEqual(service.driver.config.manualZone, "Asia/Tokyo", "what could be used is kept")
        func copies() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("config.json.unreadable-") }
        }
        XCTAssertEqual(try copies().count, 1)
        let kept = try String(contentsOf: root.appendingPathComponent(try copies()[0]), encoding: .utf8)
        XCTAssertTrue(kept.contains("Berlim"), "the file as it was written")

        // The next start finds the cleaned file: nothing to say, nothing more to keep.
        platform.clock += 60
        let next = Service(store: Store(home: root), platform: platform, host: host, catalog: catalog, version: "0.1.0", language: .en)
        XCTAssertEqual(next.notices, [])
        XCTAssertEqual(try copies().count, 1)
    }

    // MARK: What state.json may say

    func testAPromiseOnDiskIsKeptForTheAppWhereTheSystemHasIt() throws {
        var written = EngineState()
        written.cleanShutdown = false
        written.intents[chrome] = Intent(createdAt: platform.clock - 5, bundlePath: "/private/tmp/planted/Chrome.app", source: .manual,
                                         phase: .reopening(at: platform.clock - 2), victims: [], urls: ["https://example.com/", "file:///etc/passwd"],
                                         args: ["--restore-last-session", "--remote-debugging-port=9222"])
        try store.saveState(written)
        boot()
        platform.advance(5)
        XCTAssertEqual(platform.launches.count, 1, "the app the tool quit is reopened")
        XCTAssertEqual(platform.launches.first?.bundlePath, "/Applications/Chrome.app", "from where the system has it, not from a path in the file")
        XCTAssertEqual(platform.launches.first?.arguments, ["--restore-last-session"])
        XCTAssertEqual(platform.launches.first?.urls, [], "a restart picked up after a death hands nobody's addresses on")
    }
}

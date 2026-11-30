import XCTest
@testable import ZCCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Review of the service, the store and the command line before the first prerelease. Each
/// test is named after the finding it belongs to (test<id>_…) and failed on the code as it was
/// reviewed; the ones that passed even then pin the other side of a finding.
final class ServiceReviewTests: XCTestCase {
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
        root = FileManager.default.temporaryDirectory.appendingPathComponent("zc-rs-\(UUID().uuidString)", isDirectory: true)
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

    /// Starts the service from what is on disk; calling it again is the tool starting again.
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

    private func manage(_ app: BundleID, enforce: String = "ask") {
        XCTAssertEqual(ask(.setZone("Asia/Tokyo")).exitCode, 0)
        XCTAssertEqual(ask(.setRule(app: app, mode: "follow", enforce: enforce)).exitCode, 0)
    }

    private func journalOnDisk() -> Manifest {
        if case .value(let manifest) = Store(home: root).loadManifest(now: platform.clock) { return manifest }
        return Manifest()
    }

    private func configOnDisk() -> Config? {
        guard let data = FileManager.default.contents(atPath: store.configURL.path) else { return nil }
        return try? StateCoding.decode(Config.self, from: data)
    }

    private func writes(_ ops: [ManifestOp]) -> [ManifestOp] {
        ops.filter { if case .write = $0 { return true } else { return false } }
    }

    // MARK: Q1 — the open question: a login item the user switched off in System Settings

    /// The trace asked for. `host.external[.loginItem] = nil` is what the app sees when
    /// `SMAppService.mainApp.status` is `.notRegistered` (or `.notFound`).
    func testQ1_aLoginItemTheUserRemovedIsNotRegisteredAgainAtTheNextStart() {
        boot()
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, 0)
        XCTAssertEqual(host.external[.loginItem], .bool(true))
        XCTAssertEqual(journalOnDisk().entry(for: .loginItem)?.ours, .bool(true))
        kill()

        // The user removes ZoneCloak from the login items in System Settings. The tool is not asked.
        host.external[.loginItem] = nil
        let before = host.applied.count

        boot()      // the next start of the tool: by hand, by a command, after an update
        let made = Array(host.applied.dropFirst(before))
        XCTAssertEqual(writes(made), [], "the start of the tool registered the login item again: \(made)")
        XCTAssertNil(host.external[.loginItem], "what the user removed in System Settings is back")
    }

    /// The same rule from the other side: an "autostart on" that was answered with a failure is
    /// carried out later, by a start of the tool, without anybody having asked again.
    func testQ1_anAutostartThatWasAnsweredWithAFailureIsNotCarriedOutByALaterStart() {
        boot()
        host.failingTargets = [.loginItem]          // SMAppService.register() throws (not approved, say)
        let answer = ask(.setStartAtLogin(true))
        XCTAssertEqual(answer.exitCode, CLIExit.error, "the user is told that it did not work")
        XCTAssertNil(host.external[.loginItem])
        kill()

        host.failingTargets = []
        boot()                                      // days later
        XCTAssertNil(host.external[.loginItem], "the start of the tool registered a login item; the last word the user had was \"\(answer.output)\"")
    }

    /// The other branch, which is what Apple documents for "the user revokes consent":
    /// the status is `.requiresApproval`, which the app reads as "registered" (LoginItem.isRegistered).
    func testQ1_aLoginItemThatNeedsApprovalIsLeftAsItIsAtTheNextStart() {
        boot()
        XCTAssertEqual(ask(.setStartAtLogin(true)).exitCode, 0)
        kill()
        host.loginItemNeedsApproval = true      // host.read(.loginItem) stays .bool(true)
        let before = host.applied.count
        boot()
        XCTAssertEqual(host.applied.count, before, "nothing is written")
        XCTAssertTrue(ask(.status(json: false)).output.contains("not protected after login"), "and the status says so")
    }

    // MARK: R1 — "restore" in the app is never clean again after the journal was reset once

    func testR1_aSecondRestoreInTheAppIsCleanOnceTheResetJournalHasBeenReported() throws {
        host.external[.loginItem] = .bool(true)
        try Data("{ \"entries\": [ {".utf8).write(to: store.manifestURL)
        boot()
        let first = ask(.restore)
        XCTAssertEqual(first.exitCode, CLIExit.conflicts, "the first one says that the journal was lost")
        XCTAssertNil(host.external[.loginItem])

        // The uninstaller stopped on exit 6 and said "deal with the items above and run this again".
        // Nothing is left to deal with; the user runs it again.
        let second = ask(.restore)
        XCTAssertEqual(second.exitCode, CLIExit.ok, "said again, for as long as this process runs: \(second.output)")
    }

    // MARK: D1 — a repeated quit request that is held back ends a restart whose first request went out

    /// Makes every atomic write of that file fail: a directory sits where its temporary file goes.
    private func blockWrites(of url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(getpid()).tmp")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
    }

    func testD1_anAppThatWasAskedToQuitIsReopenedAlsoWhenALaterSaveFails() throws {
        boot()
        manage(chrome)
        platform.quitDelay = 8                      // a browser with many windows; Firefox took more than six seconds once
        platform.coldStart(chrome)
        let waiting = send(.relaunch(app: chrome))
        XCTAssertEqual(platform.terminated.count, 1, "the promise is on disk and Chrome has been asked to quit")
        XCTAssertNotNil(journalOfState()?.intents[chrome])

        // From now on state.json cannot be written (the disk is full), and the engine notices
        // with the next thing it has to save: here, a change of the system zone.
        platform.advance(1)
        try blockWrites(of: store.stateURL)
        platform.systemZone = "Europe/Berlin"
        platform.advance(1)

        // Three seconds after the first request the same request is repeated. The driver holds
        // it back, because the last save failed, and tells the planner "not sent"; the planner
        // takes that for "Chrome was never asked to quit" and drops the promise.
        platform.advance(20)
        XCTAssertEqual(platform.instances(chrome).count, 1,
                       "Chrome quit because the tool asked it to, and the tool did not reopen it; "
                       + "the command was told: \(replies[waiting]?.first?.output ?? "nothing")")
    }

    /// The same defect under the rule for a state directory that is removed (DESIGN.md: the
    /// instance 做完在途的重开, finishes the restarts that are under way, and leaves).
    func testD1_anInstanceThatLostItsDirectoryFinishesBothRestartsThatAreUnderWay() throws {
        XCTAssertEqual(store.beginAppStart(origin: .plain, now: { [platform] in platform!.clock }), .run)
        boot()
        manage(chrome)
        XCTAssertEqual(ask(.setRule(app: FakePlatform.word, mode: "follow", enforce: "ask")).exitCode, 0)
        platform.coldStart(chrome)
        platform.coldStart(FakePlatform.word)
        platform.quitDelay = 1
        service.perform(.relaunch(chrome))              // quits within a second
        platform.quitDelay = 6
        service.perform(.relaunch(FakePlatform.word))   // takes six: many documents open
        XCTAssertEqual(platform.terminated.count, 2, "both have been asked to quit, both promises are on disk")

        try FileManager.default.removeItem(at: root)
        service.pollInbox()
        XCTAssertTrue(service.stateDirectoryGone)
        platform.advance(30)
        XCTAssertEqual(platform.instances(chrome).count, 1)
        XCTAssertEqual(platform.instances(FakePlatform.word).count, 1,
                       "Word quit because the tool asked it to and was not reopened: the save that failed when Chrome was gone made the "
                       + "repeated quit request to Word count as \"never asked\"")
        XCTAssertEqual(host.terminated, 1)
    }

    private func journalOfState() -> PersistedState? {
        guard let data = FileManager.default.contents(atPath: store.stateURL.path) else { return nil }
        return try? StateCoding.decode(PersistedState.self, from: data)
    }

    // MARK: Q2 — the system's question in the middle of a look at the inbox

    /// The app delegate's part, as in ServiceHardeningTests.
    private final class Delegate {
        var gate = TerminationGate()
        var asked: [TerminationGate.Ending] = []
        let service: Service

        init(_ service: Service, _ host: FakeHost) {
            self.service = service
            host.onTerminate = { [unowned self] in self.asked.append(self.gate.finished()) }
        }

        func shouldTerminate() -> TerminationGate.Answer {
            if gate.mayTerminate { return .now }
            gate.beginDeciding()
            service.beginQuit(handover: false, completion: {})
            return gate.decide(quitFinished: service.quitFinished)
        }
    }

    func testQ2_whenTheQuestionIsAnsweredNowEveryRequestTakenFromTheInboxHasItsAnswer() throws {
        boot()
        let delegate = Delegate(service, host)
        let menu = CLIRequest(id: UUID().uuidString, createdAt: platform.clock, command: .debugShowMenu(holdSeconds: 1))
        let status = CLIRequest(id: UUID().uuidString, createdAt: platform.clock + 0.01, command: .status(json: false))
        try store.submit(menu)
        try store.submit(status)
        var answer: TerminationGate.Answer?
        var answeredWhenTheProcessEnds: Set<String> = []
        // Handling the first request runs the run loop (here the menu held open; in the app also
        // the self-check and every launchctl call, which wait for a helper process), and the
        // system's question arrives in there. "Now" ends the process at once.
        host.whileMenuIsShown = { [store] in
            answer = delegate.shouldTerminate()
            let outbox = (try? FileManager.default.contentsOfDirectory(atPath: store!.outboxURL.path)) ?? []
            answeredWhenTheProcessEnds = Set(outbox.map { String($0.dropLast(5)) })
        }
        service.pollInbox()
        XCTAssertEqual(answer, .now)
        XCTAssertFalse(store.hasRequest(id: status.id), "both were taken from the inbox in the one look")
        XCTAssertTrue(answeredWhenTheProcessEnds.contains(status.id),
                      "the process ends with a request it took from the inbox unanswered: its command line is told \"did not answer\"")
    }

    // MARK: J1 — a journal entry for a session variable outlives the login session it was written in

    /// A platform that knows when the login session began.
    private final class LaterLogin: EnginePlatform {
        let inner: FakePlatform
        var loginTime: Timestamp?
        init(_ inner: FakePlatform) { self.inner = inner }
        func now() -> Timestamp { inner.now() }
        func snapshot(managed: Set<BundleID>) -> PlatformSnapshot {
            var snapshot = inner.snapshot(managed: managed)
            snapshot.loginTime = loginTime
            return snapshot
        }
        func terminate(_ key: ProcKey) -> Bool { inner.terminate(key) }
        func launch(_ request: LaunchRequest, completion: @escaping (LaunchOutcome) -> Void) { inner.launch(request, completion: completion) }
        func scheduleWake(at time: Timestamp) { inner.scheduleWake(at: time) }
        func log(_ line: String) { inner.log(line) }
    }

    func testJ1_aSessionVariableOfALaterLoginIsNotTakenForTheOneTheSelfCheckLeft() {
        boot()
        XCTAssertEqual(service.beginSessionProbe("Asia/Tokyo"), .started)
        kill()      // the tool dies with its two variables in the session; the journal names them

        // The user logs out (the session and its variables are gone) and in again a day later.
        // Before the tool is started, the session gets a TZ of the user's own, and the zone is
        // the one the self-check uses first: `launchctl setenv TZ Asia/Tokyo`.
        host.external[tz] = nil
        host.external[xpc] = nil
        platform.sessionZone = nil
        platform.clock += 86_400
        let later = LaterLogin(platform)
        later.loginTime = platform.clock - 600
        host.external[tz] = .string("Asia/Tokyo")
        platform.sessionZone = "Asia/Tokyo"

        let next = Service(store: store, platform: later, host: host, catalog: catalog, version: "0.1.0", language: .en)
        platform.driver = next.driver
        service = next
        next.start()
        XCTAssertEqual(host.external[tz], .string("Asia/Tokyo"),
                       "the start of the tool removed a variable of this login session on the word of a journal entry from an earlier one")
    }

    /// The same story without the app is clean the second time.
    func testR1_aSecondRestoreWithoutTheAppIsClean() throws {
        host.external[.loginItem] = .bool(true)
        try Data("{ \"entries\": [ {".utf8).write(to: store.manifestURL)
        let first = Service.restoreOffline(store: store, host: host, language: .en, now: platform.clock)
        XCTAssertEqual(first.exitCode, CLIExit.conflicts)
        let second = Service.restoreOffline(store: store, host: host, language: .en, now: platform.clock + 1)
        XCTAssertEqual(second.exitCode, CLIExit.ok, second.output)
    }
}

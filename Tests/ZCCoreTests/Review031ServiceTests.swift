import XCTest
@testable import ZCCore

/// The 0.3.1 review's LOCK-5 and WINDOW-7, through `AgentService` and a fake Mac: the window says
/// that a copy which is not installed "can neither set the time zone nor freeze apps". The signals
/// that go out have to agree with that, not only the snapshot.
final class Review031ServiceTests: XCTestCase {
    private var home: URL!
    private var store: Store!
    private var host: FakeAgentHost!
    private var changes = 0

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-review031-\(UUID().uuidString)", isDirectory: true)
        store = Store(home: home)
        XCTAssertNoThrow(try store.prepare())
        XCTAssertTrue(store.acquireLock())
        host = FakeAgentHost()
        host.store = store
        host.table = [chrome(400)]
        changes = 0
    }

    override func tearDown() {
        store.releaseLock()
        try? FileManager.default.removeItem(at: home)
        super.tearDown()
    }

    private func service(byLaunchd: Bool = true) -> AgentService {
        let service = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.3.1", language: .en,
                                   startedByLaunchd: byLaunchd, seed: 3)
        service.onChange = { [unowned self] in self.changes += 1 }
        service.start()
        return service
    }

    private func advance(_ service: AgentService, _ seconds: Double) {
        let end = host.mono + seconds
        var rounds = 0
        while host.mono < end {
            rounds += 1
            precondition(rounds < 100_000, "the agent keeps waking itself up")
            host.mono = min(end, max(host.wakeAt ?? end, host.mono))
            if let wake = host.wakeAt, wake <= host.mono {
                host.wakeAt = nil
                service.wake()
            } else if host.mono >= end {
                break
            }
        }
    }

    private func chrome(_ pid: Int32, start: Timestamp = 10) -> ProcessEntry {
        ProcessEntry(pid: pid, ppid: 1, uid: 501, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                     name: "Google Chrome", startTime: start)
    }

    private var onDisk: [FrozenRecord] { store.loadAgentState(now: host.wall).ownFreeze.records }
    private var stoppedBySignal: [Int32] { host.signals.filter(\.stop).flatMap(\.pids) }
    private var continued: [Int32] { host.signals.filter { !$0.stop }.flatMap(\.pids) }

    /// The helper and its pin file are gone; the agent's state (the protected list of an earlier
    /// install) and its login item are still there. At login the window says "not installed … can
    /// neither set the time zone nor freeze apps": nothing may stop fifteen seconds later.
    func testACopyThatIsNotInstalledStopsNothingOfAnEarlierInstallsList() throws {
        var state = AgentState()
        state.protection.protectedApps = [ProtectedApp(bundleID: "com.google.Chrome", bundlePath: "/Applications/Google Chrome.app")]
        state.protection.enabled = true
        try store.saveAgentState(state)
        host.helperIsInstalled = false
        host.helperAnswers = false
        let agent = service()
        advance(agent, 120)
        XCTAssertEqual(agent.snapshot.helperInstalled, false)
        XCTAssertEqual(agent.snapshot.whatToDo, [.install])
        XCTAssertFalse(agent.snapshot.frozen)
        XCTAssertEqual(stoppedBySignal, [], "the window says this copy freezes nothing")
        XCTAssertEqual(onDisk, [])
        XCTAssertFalse(host.lines.contains { $0.contains("freezes the protected apps itself") }, "\(host.lines)")
    }

    /// The helper is taken away (uninstall.sh --force, a cleaning tool) while the agent stands in
    /// for a helper that fell silent: what the agent stopped goes on at the look that finds the
    /// helper missing, and the window is told.
    func testAFreezeOfTheAgentsOwnIsLetGoWhenTheHelperIsFoundMissing() {
        let agent = service()
        advance(agent, 6)
        // Silent first (its process was killed), with the pin file still there: the agent stands in.
        host.helperAnswers = false
        // The look for the helper comes every five seconds; the freeze, at fifteen of silence.
        var waited = 0.0
        while stoppedBySignal.isEmpty, waited < 40 {
            advance(agent, 0.5)
            waited += 0.5
        }
        XCTAssertEqual(stoppedBySignal, [400])
        XCTAssertTrue(agent.snapshot.agentFreezes)
        XCTAssertEqual(onDisk.map(\.pid), [400])
        // Now the pin file goes too.
        host.helperIsInstalled = false
        let before = changes
        advance(agent, 6)
        XCTAssertEqual(agent.snapshot.helperInstalled, false)
        XCTAssertEqual(agent.snapshot.whatToDo, [.install], "the step that shows")
        XCTAssertFalse(agent.snapshot.frozen)
        XCTAssertEqual(continued, [400], "what the window says is not frozen runs")
        XCTAssertEqual(onDisk, [])
        XCTAssertGreaterThan(changes, before, "the window and the menu are told")
        // And stays so: no newcomer is stopped either.
        host.table.append(chrome(401, start: host.wall))
        advance(agent, 60)
        XCTAssertEqual(stoppedBySignal, [400])
        // Installed again, the helper still not answering: the agent stands in again.
        host.helperIsInstalled = true
        advance(agent, 8)
        XCTAssertTrue(agent.snapshot.agentFreezes)
        XCTAssertEqual(Set(stoppedBySignal.suffix(2)), [400, 401])
    }

    /// Processes a run before this one stopped (it was killed while it stood in), and no helper
    /// now: they go on at the start, not when a helper that does not exist answers.
    func testProcessesAnEarlierRunStoppedGoOnAtTheStartOfACopyThatIsNotInstalled() throws {
        let first = service()
        advance(first, 6)
        host.helperAnswers = false
        advance(first, 25)
        XCTAssertEqual(stoppedBySignal, [400])
        XCTAssertEqual(onDisk.map(\.pid), [400])
        // Killed: no thaw. The helper was removed meanwhile.
        host.helperIsInstalled = false
        host.signals = []
        let second = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.3.1", language: .en,
                                  startedByLaunchd: true, seed: 5)
        second.start()
        XCTAssertEqual(continued, [400], "at the start")
        XCTAssertEqual(onDisk, [])
        advance(second, 60)
        XCTAssertEqual(stoppedBySignal, [])
        XCTAssertEqual(second.snapshot.whatToDo, [.install])
    }

    /// A read of the client that takes long delays the next one (they go one at a time), and with
    /// it the moment a new node is seen: the log says how long it took, and nothing of what it read.
    func testAReadOfTheClientThatTakesLongIsSaidInTheLog() {
        let agent = service()
        advance(agent, 5)
        XCTAssertFalse(host.lines.contains { $0.contains("the client took") }, "quick reads are not logged")
        // Shorter than the pause between reads: the fake answers within the step that asked.
        host.clientReadTakes = 1.25
        advance(agent, 6)
        let slow = host.lines.filter { $0.contains("the client took") }
        XCTAssertFalse(slow.isEmpty)
        XCTAssertTrue(slow.allSatisfy { $0 == "reading the client took 1.2 s" || $0 == "reading the client took 1.3 s"
                                        || $0 == "discovering the client took 1.2 s" || $0 == "discovering the client took 1.3 s" }, "\(slow)")
        host.clientReadTakes = 0
    }

    /// The agent's steps run one after the other on the main thread: one that takes long is said
    /// in the log by its kind, with nothing of what the event carried (no address, no zone).
    func testAStepThatTakesLongIsSaidInTheLogByItsKind() {
        let agent = service()
        advance(agent, 5)
        XCTAssertFalse(host.lines.contains { $0.hasPrefix("a step took") }, "quick steps are not logged")
        // The fake answers a read within the step that asked for it: that step takes as long.
        host.clientReadTakes = 1.25
        advance(agent, 6)
        host.clientReadTakes = 0
        let slow = host.lines.filter { $0.hasPrefix("a step took") }
        XCTAssertFalse(slow.isEmpty)
        XCTAssertTrue(slow.allSatisfy { $0.range(of: #"^a step took 1\.[23] s \([a-z]+\)$"#, options: .regularExpression) != nil }, "\(slow)")
        let count = slow.count
        advance(agent, 6)
        XCTAssertEqual(host.lines.filter { $0.hasPrefix("a step took") }.count, count)
        // The kind is the event's first word.
        XCTAssertEqual(AgentService.kind(of: .tick), "tick")
        XCTAssertEqual(AgentService.kind(of: .networkChanged), "network")
        XCTAssertEqual(AgentService.kind(of: .dnsProbed(true, under: "0123abcd")), "dns")
        XCTAssertEqual(AgentService.kind(of: .exitAnswer(requestID: 7, result: .failure(.timeout))), "answer")
        XCTAssertEqual(AgentService.kind(of: .appLaunched(4242)), "app")
    }

    /// What follows the machine's own step is measured too: on a Mac that is the part of a step
    /// that reads files (the helper's pin, the job's file, the agent's own pass). A copy launchd
    /// did not start looks at the job's file there.
    func testAStepIsMeasuredToItsEndWithWhatFollowsTheMachine() {
        host.helperIsInstalled = true
        let agent = service(byLaunchd: false)
        var slowLook = 0.0
        agent.jobFileStamp = { [unowned self] in
            self.host.mono += slowLook
            return 1
        }
        advance(agent, 5)
        XCTAssertFalse(host.lines.contains { $0.hasPrefix("a step took") })
        // Past the next look for the helper, without waking the agent: the event's own step makes it.
        host.mono += 6
        let before = host.lines.count
        slowLook = 1.5
        agent.notice(.networkChanged)
        slowLook = 0
        XCTAssertEqual(host.lines[before...].filter { $0.hasPrefix("a step took") }, ["a step took 1.5 s (network)"])
    }
}

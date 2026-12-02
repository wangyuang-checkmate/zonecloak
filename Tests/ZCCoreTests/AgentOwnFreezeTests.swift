import XCTest
@testable import ZCCore

/// The agent's own freeze when the process table cannot be read (field review RT-1): a pass without
/// a table stops nothing and forgets nothing, and the thaw needs no table at all. It continues each
/// record by its pid and start time, as the kernel tells them at the moment of the signal, and keeps
/// on disk, for the next run, what it could not look at.
final class AgentOwnFreezeTests: XCTestCase {
    private var home: URL!
    private var store: Store!
    private var host: FakeAgentHost!

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-agent-own-\(UUID().uuidString)", isDirectory: true)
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
        let service = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.3.0", language: .en,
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

    /// The records agent.json holds now.
    private var onDisk: [FrozenRecord] { store.loadAgentState(now: host.wall).ownFreeze.records }
    private var continued: [Int32] { host.signals.filter { !$0.stop }.flatMap(\.pids) }
    private var stoppedBySignal: [Int32] { host.signals.filter(\.stop).flatMap(\.pids) }

    /// Starts the agent and lets the helper fall silent long enough for the agent to freeze the
    /// table's protected apps itself.
    private func frozenAgent() -> AgentService {
        let agent = service()
        advance(agent, 6)
        host.helperAnswers = false
        advance(agent, 25)
        XCTAssertTrue(agent.snapshot.agentFreezes, "the helper is silent: the agent freezes")
        return agent
    }

    // MARK: - A pass without a table

    func testAPassWithoutAProcessTableStopsNothingAndForgetsNothing() {
        host.table = [chrome(400)]
        let agent = frozenAgent()
        XCTAssertEqual(stoppedBySignal, [400])
        XCTAssertEqual(onDisk.map(\.pid), [400])
        // A second instance opens while the table cannot be read, and then while it comes back empty.
        host.table.append(chrome(410, start: 20))
        for read in [FakeAgentHost.TableRead.unreadable, .empty] {
            host.tableRead = read
            let reads = host.tableReads
            let signals = host.signals.count
            advance(agent, 5)
            XCTAssertGreaterThanOrEqual(host.tableReads, reads + 9, "\(read): a pass every half second, each one trying again")
            XCTAssertEqual(host.signals.count, signals, "\(read): nothing stopped, nothing continued")
            XCTAssertEqual(agent.state.ownFreeze.records.map(\.pid), [400], "\(read): the record is kept")
            XCTAssertEqual(onDisk.map(\.pid), [400], "\(read): and agent.json still holds it")
        }
        XCTAssertEqual(host.lines.filter { $0.contains("process table could not be read") }.count, 1, "said once, not at every pass")
        // The table can be read again: the next pass stops the newcomer, and the first record stays.
        host.tableRead = .actual
        advance(agent, 1)
        XCTAssertEqual(host.signals.last?.pids, [410])
        XCTAssertEqual(host.signals.last?.stop, true)
        XCTAssertEqual(host.recordsAtStop.last?.map(\.pid), [400, 410], "recorded before the signal")
        XCTAssertEqual(onDisk.map(\.pid), [400, 410])
        // A later failure is said again.
        host.tableRead = .unreadable
        advance(agent, 1)
        XCTAssertEqual(host.lines.filter { $0.contains("process table could not be read") }.count, 2)
        XCTAssertEqual(onDisk.map(\.pid), [400, 410])
    }

    func testTheOwnFreezeStartingWithoutATableStopsNothingUntilItCanReadOne() {
        host.table = [chrome(400)]
        host.tableRead = .unreadable
        let agent = frozenAgent()
        XCTAssertEqual(host.signals.count, 0)
        XCTAssertTrue(onDisk.isEmpty)
        host.tableRead = .actual
        advance(agent, 1)
        XCTAssertEqual(stoppedBySignal, [400])
        XCTAssertEqual(host.recordsAtStop.first?.map(\.pid), [400], "recorded before the signal")
    }

    // MARK: - The thaw needs no table

    private func checkTheThawNeedsNoTable(_ read: FakeAgentHost.TableRead) {
        host.table = [chrome(400), chrome(401, start: 11)]
        let agent = frozenAgent()
        XCTAssertEqual(stoppedBySignal, [400, 401])
        host.tableRead = read
        host.helperAnswers = true
        advance(agent, 10)
        XCTAssertEqual(continued, [400, 401], "\(read): every process the agent stopped goes on")
        XCTAssertTrue(host.stopped.isEmpty)
        XCTAssertTrue(onDisk.isEmpty, "\(read): and its record is gone once it went on")
        // Each record left the disk only after its process went on.
        XCTAssertEqual(host.recordsAtContinue.first?.map(\.pid), [400, 401])
        XCTAssertEqual(host.recordsAtContinue.last?.map(\.pid), [400, 401])
        XCTAssertTrue(host.lines.contains("ZoneCloak let 2 processes it had stopped itself go on"), "\(host.lines)")
        XCTAssertFalse(agent.snapshot.agentFreezes)
    }

    func testTheThawNeedsNoTableWhenTheTableCannotBeRead() {
        checkTheThawNeedsNoTable(.unreadable)
    }

    func testTheThawNeedsNoTableWhenTheTableComesBackEmpty() {
        checkTheThawNeedsNoTable(.empty)
    }

    func testEndingAndQuittingLetWhatTheAgentStoppedGoOnWithoutReadingATable() {
        host.table = [chrome(400)]
        let agent = frozenAgent()
        host.tableRead = .unreadable
        let reads = host.tableReads
        agent.endNow()
        XCTAssertEqual(host.tableReads, reads, "no table is read")
        XCTAssertEqual(continued, [400])
        XCTAssertTrue(onDisk.isEmpty)
    }

    func testQuittingWithAnEmptyTableLetsWhatTheAgentStoppedGoOn() {
        host.table = [chrome(400)]
        let agent = frozenAgent()
        host.tableRead = .empty
        var answer: CLIResponse?
        agent.handle(CLIRequest(id: "00000000-0000-0000-0000-000000000002", createdAt: host.wall, command: .quit(handover: false))) { answer = $0 }
        XCTAssertEqual(answer?.exitCode, CLIExit.ok)
        XCTAssertEqual(continued, [400])
        XCTAssertTrue(onDisk.isEmpty)
        XCTAssertEqual(host.terminated, 1)
    }

    // MARK: - What the thaw cannot look at

    func testWhatTheThawCannotLookAtStaysOnDiskForTheNextRun() {
        host.table = [chrome(400), chrome(401, start: 11)]
        let agent = frozenAgent()
        XCTAssertEqual(stoppedBySignal, [400, 401])
        // At the thaw, the kernel tells nothing about 401.
        host.unreadablePids = [401]
        host.helperAnswers = true
        advance(agent, 10)
        XCTAssertEqual(continued, [400])
        XCTAssertTrue(host.stopped.contains(401), "never continued blind")
        XCTAssertEqual(onDisk.map(\.pid), [401], "kept on disk for the next run")
        XCTAssertEqual(onDisk.first?.startTime, 11)
        XCTAssertTrue(host.lines.contains { $0.contains("let 1 processes") && $0.contains("1 could not be looked at") }, "\(host.lines)")
        advance(agent, 60)
        XCTAssertEqual(continued, [400], "nothing is sent to a pid that could not be looked at")
        // Quitting tries again; still unreadable, the record stays for the next run.
        agent.endNow()
        XCTAssertEqual(continued, [400])
        XCTAssertEqual(onDisk.map(\.pid), [401])

        // The next run starts with the freeze held, and lets it go on once the helper answers.
        host.unreadablePids = []
        let next = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.3.0", language: .en,
                                startedByLaunchd: true, seed: 3)
        XCTAssertEqual(next.state.ownFreeze.records.map(\.pid), [401])
        XCTAssertEqual(next.agent.ownFreeze, .frozen)
        next.start()
        advance(next, 10)
        XCTAssertEqual(continued, [400, 401])
        XCTAssertFalse(host.stopped.contains(401))
        XCTAssertTrue(onDisk.isEmpty)
    }

    func testAThawLeavesAPidTakenOverByAnotherProcessAlone() {
        host.table = [chrome(400), chrome(401, start: 11)]
        let agent = frozenAgent()
        XCTAssertEqual(stoppedBySignal, [400, 401])
        // While the table cannot be read, both are killed. Another program of the user takes 400 over
        // (another start time), and a root daemon 401.
        host.tableRead = .unreadable
        advance(agent, 2)
        XCTAssertEqual(onDisk.map(\.pid), [400, 401], "no table: no record is dropped")
        host.table = [ProcessEntry(pid: 400, ppid: 1, uid: 501, executablePath: "/Applications/Other.app/Contents/MacOS/Other", name: "Other",
                                   startTime: 99),
                      ProcessEntry(pid: 401, ppid: 1, uid: 0, executablePath: "/usr/libexec/daemon", name: "daemon", startTime: 98)]
        host.stopped = []
        host.helperAnswers = true
        advance(agent, 10)
        XCTAssertEqual(continued, [], "no SIGCONT to a process the agent did not stop")
        // The process at 400 is known to be another: its record goes. The kernel tells the agent nothing
        // about root's 401, which might still be the process stopped: its record stays for the next run.
        XCTAssertEqual(onDisk.map(\.pid), [401])
        // Once that pid is free again, the record is known to be done.
        host.table.removeAll { $0.pid == 401 }
        let next = service()
        advance(next, 10)
        XCTAssertEqual(continued, [])
        XCTAssertTrue(onDisk.isEmpty)
    }
}

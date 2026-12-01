import XCTest
@testable import ZCCore

/// What the review of the 0.3.0 agent (WP3) found, kept as tests.
final class AgentReviewTests: XCTestCase {
    private var home: URL!
    private var store: Store!
    private var host: FakeAgentHost!

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-agent-review-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - The self-test's verdicts

    /// The helper answers the self-test with its verdicts; the heartbeats' statuses after it need
    /// not carry them. The window's self-test page must not lose its result at the next heartbeat.
    func testTheSelfTestsVerdictsOutliveTheNextHeartbeat() {
        let agent = service()
        advance(agent, 6)
        let verdicts = ["systemIntegrity": "pass", "preboot": "attention", "resolver": "fail"]
        host.status.selfTest = verdicts
        var answered: Bool?
        agent.runSelfTest { answered = $0 }
        XCTAssertEqual(answered, true)
        XCTAssertEqual(agent.selfTestVerdicts, verdicts)
        // The helper's statuses from here on say nothing of the self-test.
        host.status.selfTest = nil
        advance(agent, 12)
        XCTAssertTrue(host.sent.filter { if case .heartbeat = $0 { return true } else { return false } }.count >= 2)
        XCTAssertNil(agent.agent.helper?.selfTest, "the helper's last status no longer carries them")
        XCTAssertEqual(agent.selfTestVerdicts, verdicts, "the result of the self-test stays")
        if case .answered = agent.selfTest {} else { XCTFail("the self-test was answered") }
    }

    func testAStatusWithNewerVerdictsReplacesThemAndASelfTestWithoutAnyClearsThem() {
        let agent = service()
        advance(agent, 6)
        host.status.selfTest = ["systemIntegrity": "pass"]
        agent.runSelfTest { _ in }
        // A later status that carries verdicts has the helper's latest ones.
        host.status.selfTest = ["systemIntegrity": "attention"]
        advance(agent, 6)
        XCTAssertEqual(agent.selfTestVerdicts, ["systemIntegrity": "attention"])
        // A self-test answered without verdicts has no result the agent can read.
        host.status.selfTest = nil
        agent.runSelfTest { _ in }
        XCTAssertEqual(agent.selfTestVerdicts, [:])
    }

    // MARK: - The session ends with the process

    /// Ending with the session: what the agent stopped itself goes on, and the helper is told that
    /// the session ends and heard from before the process goes (the notice sent when the logout
    /// was announced may still be on a queue of this process).
    func testTheEndOfTheSessionIsToldToTheHelperAndHeardBeforeTheProcessEnds() {
        host.table = [ProcessEntry(pid: 400, ppid: 1, uid: 501, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                                   name: "Google Chrome", startTime: 10)]
        let agent = service()
        advance(agent, 6)
        host.helperAnswers = false
        advance(agent, 25)
        XCTAssertEqual(host.signals.last?.stop, true, "the agent froze the app itself")
        host.helperAnswers = true
        agent.endWithSession()
        XCTAssertEqual(host.sentBeforeExit, [.sessionEnding], "sent and waited for, not left on a queue")
        XCTAssertEqual(host.signals.last?.pids, [400])
        XCTAssertEqual(host.signals.last?.stop, false, "what the agent stopped itself goes on")
        XCTAssertTrue(store.loadAgentState(now: host.wall).ownFreeze.records.isEmpty)
        XCTAssertTrue(host.lines.contains("the session ends: the system helper knows"))
        // A plain end (launchd stopping the agent outside a logout) tells the helper nothing.
        host.sentBeforeExit = []
        agent.endNow()
        XCTAssertEqual(host.sentBeforeExit, [])
    }

    // MARK: - The agent's own freeze: record before signal

    /// A pass whose record cannot be written stops nothing, and neither does the next pass: the
    /// record that failed to reach the disk is not taken for one that did.
    func testAnOwnFreezeNeverStopsAProcessWhoseRecordIsNotOnDisk() throws {
        host.table = [ProcessEntry(pid: 400, ppid: 1, uid: 501, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                                   name: "Google Chrome", startTime: 10)]
        let agent = service()
        advance(agent, 6)
        // agent.json cannot be replaced: a directory with something in it stands in its place.
        try? FileManager.default.removeItem(at: store.agentStateURL)
        try FileManager.default.createDirectory(at: store.agentStateURL.appendingPathComponent("blocker", isDirectory: true),
                                                withIntermediateDirectories: true)
        host.helperAnswers = false
        advance(agent, 25)
        XCTAssertTrue(agent.snapshot.agentFreezes, "the helper is silent")
        XCTAssertFalse(host.signals.contains { $0.stop }, "no SIGSTOP without the record on disk")
        // Once the record can be written, the process is stopped, after its record.
        try? FileManager.default.removeItem(at: store.agentStateURL)
        advance(agent, 2)
        XCTAssertEqual(host.signals.first { $0.stop }?.pids, [400])
        XCTAssertEqual(host.recordsAtStop.first?.map(\.pid), [400], "recorded before the signal")
    }
}

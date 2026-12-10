import XCTest
@testable import ZCCore

/// A scripted Mac around `ProtectionAgent`: a fake helper, a scripted VPN client, the recorded
/// echo and geolocation services (ExitFollowSim's bodies), a DNS probe and Location Services, and
/// both clocks. It carries out every action the way the app's glue does, each answer after a short
/// latency, and ticks the agent at the awake time it asked for and at no other.
final class AgentSim {
    static let start: Timestamp = 1_800_000_000

    var agent: ProtectionAgent
    var mono: Double = 0
    var wall: Timestamp { AgentSim.start + mono + wallSkew }
    var wallSkew: Double = 0

    // The helper. It decides as the real one does: `HelperPolicy.consider` on every submission,
    // `LockExit.compose` on every report, from its record and from the last submission and its
    // verdict on it. Those two it holds in memory only (`restartHelper()`). So an exit in the zone
    // it has accepted already comes back "refused" (unchanged), and its status says confirmed
    // afterwards: what the agent has to tell from a refusal. It has no fast thaw, no zone guard
    // and no lock of its own: `status.lock` is what the test sets.
    var helperAnswers = true
    var status: HelperStatus
    /// The Mac's own zone, as the helper recorded it before its first change. An exit located in
    /// it is refused for as long as nobody saw the echo go through a node, and nobody does here:
    /// this sim never lists the client's connections.
    var ownZone = "America/Los_Angeles"
    /// Whether the fake helper composes its exit from the agent's report as a real one does, or
    /// leaves `status.exit` as the test set it.
    var composesExit = true
    /// How long the helper takes to answer a heartbeat.
    var heartbeatLatency = 0.05
    private(set) var helperSubmission: ExitProposalSubmission?
    private(set) var helperVerdict: HelperVerdict?
    private var regionChanges: [Timestamp] = []
    /// The tunnel guard's memory as the real helper keeps it (0.4.6), once a test sets it: every
    /// heartbeat is taken in (`TunnelGuard.noteHeartbeat`) before its answer is composed, every
    /// status sent is the one `TunnelGuard.statusAnswer` makes for its request (only a heartbeat's
    /// names the apply), and every submission is judged (`submissionConfirms`) in the order the
    /// agent sent them, as the helper receives them.
    var guardMemory: TunnelGuardMemory?
    /// For each submission while `guardMemory` is set: whether it confirmed the apply.
    private(set) var guardCounted: [Bool] = []

    // The client: `nil` is a client nobody could read.
    var node: String? = "Tokyo 01"
    var mode: ClientMode = .global
    var tun: Bool? = true
    var clientReadable = true

    // The network.
    var exitAddress = "203.0.113.7"
    /// When not empty: what each echo sees, one after the other and round again (a group that
    /// spreads its connections over several nodes), in place of `exitAddress`.
    var exitAddresses: [String] = []
    private var echoes = 0
    var zone = "Asia/Tokyo"
    var country = "JP"
    var dnsAnswer: Bool? = true
    /// The system's DNS servers while a probe runs; `nil`: the probe cannot tell.
    var dnsServers: [String]? = ["198.18.0.2"]
    var locationServicesOn: Bool? = false

    private(set) var log: [(at: Double, action: ProtectionAgentAction)] = []
    /// What the window drew: the advice of the snapshot at every `.changed` (it is redrawn on
    /// that word alone).
    private(set) var drawn: [(at: Double, advice: [Advice])] = []
    private var deliveries: [(at: Double, order: Int, event: ProtectionAgentEvent)] = []
    private var count = 0
    private var wakeAt: Double?

    /// `configure` runs before the first tick, as a Mac is as it is before the agent starts.
    init(persisted: ProtectionAgentPersisted = ProtectionAgentPersisted(), apps: [ProtectedApp] = [AgentSim.safari], ownFrozen: Bool = false,
         configure: (AgentSim) -> Void = { _ in }) {
        var record = HelperRecord()
        record.protectedApps = apps
        record.acceptedZone = "Asia/Tokyo"
        status = HelperStatus(record: record, lock: LockState(frozen: false, since: 0), exit: .unconfirmed, fixes: [:], cannotHide: [])
        agent = ProtectionAgent(version: "0.3.0", startedByLaunchd: true, persisted: persisted, seed: 7,
                                at: AgentTime(wall: AgentSim.start, mono: 0), catalog: ExitFollowSim.catalog, ownFrozen: ownFrozen)
        configure(self)
        // As the service does at its start.
        send(.tick)
    }

    static let safari = ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app",
                                     resolvedBundlePath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
                                     resolvedExecutable: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari")

    var time: AgentTime { AgentTime(wall: wall, mono: mono) }

    func send(_ event: ProtectionAgentEvent) {
        let actions = agent.handle(event, at: time)
        if actions.contains(.changed) { drawn.append((mono, agent.snapshot(at: time).whatToDo)) }
        for action in actions {
            log.append((mono, action))
            carryOut(action)
        }
    }

    // The helper's part.

    /// The record the helper decides by: what its status says, and what only the record holds.
    private func helperRecord() -> HelperRecord {
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/" + ownZone, at: 0)
        record.enabled = status.enabled
        record.following = status.following
        record.followingSince = status.followingSince
        record.acceptedZone = status.acceptedZone
        record.protectedApps = status.protectedApps
        record.regionChanges = regionChanges
        return record
    }

    private func consider(_ submission: ExitProposalSubmission) -> HelperReply {
        // Not while the session is ending: the real helper refuses without looking, and keeps no
        // verdict (zonecloakd, Requests.swift).
        guard !status.sessionEnding else { return .refused }
        var record = helperRecord()
        let verdict = HelperPolicy.consider(submission, record: &record, now: wall, catalog: ExitFollowSim.catalog)
        status.acceptedZone = record.acceptedZone
        status.following = record.following
        status.followingSince = record.followingSince
        regionChanges = record.regionChanges
        helperSubmission = submission
        helperVerdict = verdict
        return verdict.reply
    }

    /// The helper answers a `.status` request the agent's service sent of its own (after an
    /// administrative request, `AgentService.refreshStatus`), as zonecloakd does
    /// (`TunnelGuard.statusAnswer`: it never names the apply). The helper takes the request now;
    /// its answer reaches the agent `after` seconds later.
    func answerAStatusRequest(after latency: Double = 0.05) {
        schedule(.helperAnswered(.status, .status(statusAnswer(to: .status))), after: latency)
    }

    /// The status the helper sends as the answer to `request` (`TunnelGuard.statusAnswer`), noted
    /// in the guard's memory when a test set one.
    private func statusAnswer(to request: HelperRequest) -> HelperStatus {
        var scratch = TunnelGuardMemory()
        if guardMemory != nil { return TunnelGuard.statusAnswer(status, to: request, &guardMemory!) }
        return TunnelGuard.statusAnswer(status, to: request, &scratch)
    }

    /// A status the agent gets as the answer to `request`, exactly as given (no helper rule
    /// applied): for the agent's half alone.
    func deliverAnswer(_ request: HelperRequest, _ given: HelperStatus, after latency: Double = 0.05) {
        schedule(.helperAnswered(request, .status(given)), after: latency)
    }

    /// The helper takes a submission the agent sent earlier (one still on its way, in the order the
    /// agent sent its requests), as `carryOut` does; its answer is not delivered (the agent had
    /// it settled already). For the interleavings of requests on the wire.
    func helperTakes(_ submission: ExitProposalSubmission) {
        let ending = status.sessionEnding
        _ = consider(submission)
        if let memory = guardMemory {
            guardCounted.append(!ending && helperVerdict.map { TunnelGuard.submissionConfirms(memory, verdict: $0) } == true)
        }
    }

    /// The last submission the helper took.
    var lastSubmissionTaken: ExitProposalSubmission? { helperSubmission }

    /// The helper restarts (an update, a crash, launchd): its record is on disk; the last
    /// submission, its verdict on it and the session's ending were in memory.
    func restartHelper() {
        helperSubmission = nil
        helperVerdict = nil
        status.sessionEnding = false
    }

    private func schedule(_ event: ProtectionAgentEvent, after latency: Double = 0.05) {
        count += 1
        deliveries.append((mono + latency, count, event))
    }

    private func carryOut(_ action: ProtectionAgentAction) {
        switch action {
        case .readClient(let full):
            schedule(.clientRead(observation(), full: full), after: 0.02)
        case .send(let request):
            guard helperAnswers else {
                schedule(.helperFailed(request), after: 3)
                return
            }
            switch request {
            case .heartbeat(let report):
                if guardMemory != nil { TunnelGuard.noteHeartbeat(&guardMemory!) }
                if composesExit {
                    status.exit = LockExit.compose(agent: report, lastSubmission: helperSubmission, lastVerdict: helperVerdict,
                                                   record: helperRecord(), confirmedPair: nil, lastChange: nil, now: wall)
                }
                schedule(.helperAnswered(request, .status(statusAnswer(to: request))), after: heartbeatLatency)
            case .submitExit(let submission):
                // Refused unseen while the session is ending: no verdict, nothing confirmed.
                let ending = status.sessionEnding
                let reply = consider(submission)
                if let memory = guardMemory {
                    guardCounted.append(!ending && helperVerdict.map { TunnelGuard.submissionConfirms(memory, verdict: $0) } == true)
                }
                schedule(.helperAnswered(request, reply))
            case .sessionEnding, .sessionResumed:
                status.sessionEnding = request == .sessionEnding
                schedule(.helperAnswered(request, .accepted))
            default:
                schedule(.helperAnswered(request, .accepted))
            }
        case .exitRequest(let request):
            schedule(.exitAnswer(requestID: request.id, result: answer(request)), after: 0.1)
        case .readClientConnections:
            break
        case .probeDNS:
            schedule(.dnsProbed(dnsAnswer, under: dnsServers.map { DNSProbe.digest(servers: $0) }), after: 0.01)
        case .readLocationServices:
            schedule(.locationServices(locationServicesOn), after: 0.01)
        case .wake(let at):
            wakeAt = at
        case .persist, .freezeOwn, .thawOwn, .releaseOwn, .changed:
            break
        }
    }

    func observation() -> ClientObservation {
        guard clientReadable else { return ClientObservation(running: ["clash-verge-rev"], status: .locked) }
        return ClientObservation(running: ["clash-verge-rev"],
                                 status: .read(ClientState(mode: mode, tunEnabled: tun, globalNode: node), core: .mihomo,
                                               clientID: "clash-verge-rev", source: .socket))
    }

    private func answer(_ request: SyncRequest) -> SyncAnswer {
        guard let endpoint = SyncEndpoint.defaults.first(where: { $0.id == request.endpoint }) else { return .failure(.noRoute) }
        switch endpoint.decoder.role {
        case .echo:
            echoes += 1
            let seen = exitAddresses.isEmpty ? exitAddress : exitAddresses[(echoes - 1) % exitAddresses.count]
            return .body(Data(ExitFollowSim.echoBody(endpoint.decoder, seen).utf8))
        case .zone:
            return .body(Data(ExitFollowSim.zoneBody(endpoint.decoder, about: ExitFollowSim.subject(of: request, endpoint), zone: zone,
                                                     asn: 64510, country: country).utf8))
        case .zoneList:
            return .failure(.http(500))
        }
    }

    /// Moves both clocks forward, delivering answers when due and ticking when asked to.
    func advance(_ seconds: Double) {
        let end = mono + seconds
        var rounds = 0
        while true {
            rounds += 1
            precondition(rounds < 100_000, "the agent keeps asking to be woken at once")
            var next = end
            if let wake = wakeAt, wake < next { next = wake }
            if let first = deliveries.map(\.at).min(), first < next { next = first }
            mono = max(mono, next)
            let due = deliveries.filter { $0.at <= mono }.sorted { ($0.at, $0.order) < ($1.at, $1.order) }
            if !due.isEmpty {
                deliveries.removeAll { $0.at <= mono }
                for item in due { send(item.event) }
                continue
            }
            if let wake = wakeAt, wake <= mono {
                wakeAt = nil
                send(.tick)
                continue
            }
            if mono >= end { break }
        }
    }

    // Reading the log.

    func clear() {
        log = []
        drawn = []
    }
    var actions: [ProtectionAgentAction] { log.map(\.action) }

    var heartbeats: [(at: Double, report: AgentReport)] {
        log.compactMap { if case .send(.heartbeat(let report)) = $0.action { return ($0.at, report) } else { return nil } }
    }

    var submissions: [(at: Double, submission: ExitProposalSubmission)] {
        log.compactMap { if case .send(.submitExit(let submission)) = $0.action { return ($0.at, submission) } else { return nil } }
    }

    var exitRequests: Int { actions.filter { if case .exitRequest = $0 { return true } else { return false } }.count }
    var probes: [Double] { log.filter { $0.action == .probeDNS }.map(\.at) }
    var reads: [(at: Double, full: Bool)] {
        log.compactMap { if case .readClient(let full) = $0.action { return ($0.at, full) } else { return nil } }
    }

    /// The user chooses a node in another region: another exit address, located in London.
    func chooseANodeInLondon() {
        node = "London 01"
        exitAddress = "198.51.100.20"
        zone = "Europe/London"
        country = "GB"
    }

    /// Runs until the helper's status says the exit is confirmed in `zone` (or `limit` seconds pass).
    func runUntilTheHelperConfirms(_ zone: String, limit: Double = 600) {
        var waited = 0.0
        while waited < limit, status.exit != .confirmed(zone) {
            advance(1)
            waited += 1
        }
    }

    /// Runs until the agent confirms an exit (or two minutes pass).
    func runUntilConfirmed() {
        var waited = 0.0
        while waited < 120 {
            if case .confirmed = agent.exit.status { return }
            advance(1)
            waited += 1
        }
    }
}

final class ProtectionAgentTests: XCTestCase {

    // MARK: - The node epoch

    func testTheNodeEpochStartsFromTheStartTimeInMilliseconds() {
        XCTAssertEqual(ProtectionAgent.seedEpoch(wall: 1_800_000_000.25), 1_800_000_000_250)
        // Two runs a millisecond apart never share an epoch.
        XCTAssertNotEqual(ProtectionAgent.seedEpoch(wall: 1_800_000_000.001), ProtectionAgent.seedEpoch(wall: 1_800_000_000.002))
        for broken in [Double.nan, .infinity, -5, 0] { XCTAssertEqual(ProtectionAgent.seedEpoch(wall: broken), 0) }
        let sim = AgentSim()
        XCTAssertEqual(sim.agent.nodeEpoch, 1_800_000_000_000)
    }

    func testTheEpochMovesOnOnlyWhenTheNodeOfAReadChanges() {
        let sim = AgentSim()
        sim.advance(3)
        let first = sim.agent.nodeEpoch
        sim.advance(10)
        XCTAssertEqual(sim.agent.nodeEpoch, first, "the same node is the same epoch")
        // A client that cannot be read says nothing about its node.
        sim.clientReadable = false
        sim.advance(12)
        XCTAssertEqual(sim.agent.nodeEpoch, first)
        // Read again with the same node: no change.
        sim.clientReadable = true
        sim.advance(12)
        XCTAssertEqual(sim.agent.nodeEpoch, first)
        // Another node, and a group that names none: two changes.
        sim.node = "Osaka 02"
        sim.advance(3)
        XCTAssertEqual(sim.agent.nodeEpoch, first + 1)
        sim.node = nil
        sim.advance(3)
        XCTAssertEqual(sim.agent.nodeEpoch, first + 2)
    }

    func testANodeChangeIsReportedAtOnceAsUnconfirmedWithTheNewEpoch() {
        let sim = AgentSim()
        sim.runUntilConfirmed()
        sim.advance(6)
        guard case .confirmed = sim.agent.exit.status else { return XCTFail("the exit was not confirmed") }
        sim.clear()
        let before = sim.agent.nodeEpoch
        sim.node = "Osaka 02"
        // Within the next client read (two seconds), long before the next routine heartbeat.
        sim.advance(2.1)
        guard let report = sim.heartbeats.first?.report else { return XCTFail("no heartbeat after the node changed") }
        XCTAssertEqual(report.client?.nodeEpoch, before + 1)
        // ExitFollow heard of the change before the report was built (WP1 item 1).
        XCTAssertEqual(report.exit, .unconfirmed)
    }

    // MARK: - The heartbeat

    func testAHeartbeatGoesOutEveryFiveSeconds() {
        // Nothing the helper decides by changes: the path is not clear (no measuring), the client
        // and DNS stay as they are.
        let sim = AgentSim { sim in
            sim.composesExit = false
            sim.status.lock = LockState(frozen: true, reasons: [.noTunnel], since: 0)
        }
        sim.advance(2)
        sim.clear()
        sim.advance(30)
        let gaps = zip(sim.heartbeats.dropFirst(), sim.heartbeats).map { $0.at - $1.at }
        XCTAssertFalse(gaps.isEmpty)
        for gap in gaps { XCTAssertEqual(gap, 5, accuracy: 0.2) }
    }

    func testAChangeOfModeOrTUNIsReportedAtOnce() {
        let sim = AgentSim()
        sim.advance(6)
        sim.clear()
        sim.mode = .rule
        sim.advance(2.1)
        XCTAssertEqual(sim.heartbeats.last?.report.client?.mode, .rule)
        sim.clear()
        sim.tun = false
        sim.advance(2.1)
        XCTAssertEqual(sim.heartbeats.last?.report.client?.tunEnabled, false)
    }

    func testAppsThatStartWhileTheLockHoldsAreReportedAtOnce() {
        let sim = AgentSim()
        sim.status.lock = LockState(frozen: true, reasons: [.noTunnel], since: 0)
        sim.composesExit = false
        sim.advance(6)
        sim.clear()
        sim.send(.appLaunched(4242))
        sim.send(.appLaunched(4242))
        sim.send(.appLaunched(1))
        sim.advance(0.2)
        XCTAssertEqual(sim.heartbeats.first?.report.launchedPids, [4242], "once each, never launchd")
        // Reported once: the next heartbeat does not carry it again.
        sim.advance(6)
        XCTAssertEqual(sim.heartbeats.last?.report.launchedPids, [])
    }

    // MARK: - Measuring through the helper's route check

    func testNothingIsAskedWhileTheHelperIsSilentOffOrSeesALeak() {
        // Silent.
        let silent = AgentSim { $0.helperAnswers = false }
        silent.advance(300)
        XCTAssertEqual(silent.exitRequests, 0)
        // Protection off.
        let off = AgentSim { $0.status.enabled = false }
        off.advance(300)
        XCTAssertEqual(off.exitRequests, 0)
        // A leak condition in the helper's lock.
        let leak = AgentSim { $0.status.lock = LockState(frozen: true, reasons: [.dnsUnknown], since: 0) }
        leak.advance(300)
        XCTAssertEqual(leak.exitRequests, 0)
        // The session is ending: the helper's lock is suspended and names no reason, while the VPN
        // client may already be gone (review: agent-gate-open-during-session-ending).
        let ending = AgentSim()
        ending.send(.sessionEnding)
        ending.advance(170)
        XCTAssertEqual(ending.exitRequests, 0)
        // The helper says the session is ending (an agent started again after a logout was called
        // off has not heard it itself), with a lock that names no reason.
        let told = AgentSim { $0.status.sessionEnding = true }
        told.advance(300)
        XCTAssertEqual(told.exitRequests, 0)
        // Clear: the exit is measured and proposed.
        let clear = AgentSim()
        clear.runUntilConfirmed()
        XCTAssertGreaterThan(clear.exitRequests, 0)
        XCTAssertEqual(clear.submissions.count, 1)
        XCTAssertEqual(clear.submissions.first?.submission.zone, "Asia/Tokyo")
    }

    // MARK: - Submitting again

    func testAnExitTheHelperDoesNotKnowIsSubmittedAgainAtMostEveryThirtySeconds() {
        let sim = AgentSim()
        sim.runUntilConfirmed()
        sim.advance(10)
        XCTAssertEqual(sim.submissions.count, 1)
        guard case .confirmed = sim.agent.exit.status else { return XCTFail("not confirmed") }
        // The helper restarted: it has no verdict for the exit and says unconfirmed.
        sim.composesExit = false
        sim.status.exit = .unconfirmed
        sim.clear()
        sim.advance(100)
        let times = sim.submissions.map(\.at)
        XCTAssertGreaterThanOrEqual(times.count, 3)
        for (later, earlier) in zip(times.dropFirst(), times) { XCTAssertGreaterThanOrEqual(later - earlier, 30 - 0.01) }
        // The same submission each time.
        XCTAssertTrue(sim.submissions.allSatisfy { $0.submission == sim.agent.lastSubmission })
    }

    /// What the DNS probe said before a change of the network or a wake says nothing of the DNS
    /// after it: the helper takes a DNS server on this Mac for the client's on the probe's word
    /// alone, so the word is unknown until probed again, and a probe that began before the change
    /// is not taken (fail closed).
    func testTheDNSProbeIsNotCarriedAcrossANetworkChange() {
        let sim = AgentSim()
        sim.advance(5)
        XCTAssertEqual(sim.agent.dnsFakeIP, true)
        // The DNS is another one now, answering for real.
        sim.dnsAnswer = false
        sim.clear()
        sim.send(.networkChanged)
        XCTAssertNil(sim.agent.dnsFakeIP)
        sim.advance(1)
        XCTAssertEqual(sim.agent.dnsFakeIP, false)
        XCTAssertFalse(sim.heartbeats.contains { $0.report.dnsFakeIP == true }, "no report after the change said fake-IP")
        // A probe under way when the network changes again: its answer speaks of the DNS before.
        sim.dnsAnswer = true
        sim.send(.woke)
        XCTAssertNil(sim.agent.dnsFakeIP)
        XCTAssertEqual(sim.actions.filter { $0 == .probeDNS }.count, 2, "probed at once after the wake")
        sim.dnsAnswer = false
        sim.clear()
        sim.send(.networkChanged)
        sim.advance(1)
        XCTAssertEqual(sim.agent.dnsFakeIP, false)
        XCTAssertFalse(sim.heartbeats.contains { $0.report.dnsFakeIP == true }, "the answer of the probe begun before was not taken")
        XCTAssertEqual(sim.actions.filter { $0 == .probeDNS }.count, 1, "the probe owed went out once its predecessor answered")
    }

    /// Submitted again and still not taken: the window has a step for it (field review W3). Taken
    /// at last, the step goes.
    func testAnExitSubmittedAgainAndStillNotTakenIsSaidSo() {
        // The exit is in the Mac's own zone and nobody saw the echo go through a node: the helper
        // refuses it every time.
        let sim = AgentSim { $0.ownZone = "Asia/Tokyo" }
        sim.runUntilConfirmed()
        sim.advance(5)
        XCTAssertEqual(sim.submissions.count, 1)
        XCTAssertEqual(sim.helperVerdict, .refuse(.homeZone))
        XCTAssertFalse(sim.agent.exitNotTaken(at: sim.time), "submitted once: the helper may not have answered yet")
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).whatToDo.contains(.exitNotTaken))
        sim.advance(30)
        XCTAssertGreaterThanOrEqual(sim.submissions.count, 2)
        XCTAssertTrue(sim.agent.exitNotTaken(at: sim.time))
        XCTAssertTrue(sim.agent.snapshot(at: sim.time).whatToDo.contains(.exitNotTaken))
        // Another node, in another region: the step goes at once, and that exit is taken.
        sim.chooseANodeInLondon()
        sim.advance(3)
        XCTAssertFalse(sim.agent.exitNotTaken(at: sim.time))
        XCTAssertFalse(sim.agent.snapshot(at: sim.time).whatToDo.contains(.exitNotTaken))
        sim.runUntilTheHelperConfirms("Europe/London")
        XCTAssertEqual(sim.status.exit, .confirmed("Europe/London"))
        XCTAssertFalse(sim.agent.exitNotTaken(at: sim.time))
    }

    /// With no protected app to freeze, a silent helper does not have the window say apps are
    /// frozen (field review W5); with one, the agent stands in.
    func testASilentHelperMakesTheAgentStandInOnlyWithAppsToFreeze() {
        let empty = AgentSim(apps: [])
        empty.advance(5)
        empty.helperAnswers = false
        empty.advance(40)
        let view = empty.agent.snapshot(at: empty.time)
        XCTAssertTrue(view.helperLongSilent)
        XCTAssertFalse(view.agentFreezes)
        XCTAssertFalse(view.frozen)
        let held = AgentSim()
        held.advance(5)
        held.helperAnswers = false
        held.advance(40)
        XCTAssertTrue(held.agent.snapshot(at: held.time).agentFreezes)
        // Not installed: nothing frozen whatever the agent holds (field review INST-1).
        XCTAssertFalse(held.agent.snapshot(at: held.time, helperInstalled: false).agentFreezes)
        XCTAssertEqual(held.agent.snapshot(at: held.time, helperInstalled: false).whatToDo, [.install])
    }

    func testNothingIsSubmittedAgainWhenTheHelperComposedSomethingElse() {
        for exit in [ExitState.direct, .stoppedFollowing, .confirmed("Asia/Tokyo")] {
            let sim = AgentSim()
            sim.runUntilConfirmed()
            sim.advance(10)
            sim.composesExit = false
            sim.status.exit = exit
            sim.clear()
            sim.advance(120)
            XCTAssertEqual(sim.submissions.count, 0, "\(exit)")
        }
    }

    // MARK: - The agent's own freeze

    func testAHelperSilentForFifteenSecondsHasTheAgentFreezeTheProtectedApps() {
        let sim = AgentSim(persisted: ProtectionAgentPersisted(protectedApps: [AgentSim.safari])) { $0.helperAnswers = false }
        sim.advance(14.9)
        XCTAssertFalse(sim.actions.contains(.freezeOwn([AgentSim.safari])))
        sim.advance(0.2)
        XCTAssertEqual(sim.actions.filter { $0 == .freezeOwn([AgentSim.safari]) }.count, 1, "the list kept on disk, on time")
        XCTAssertTrue(sim.agent.snapshot(at: sim.time).agentFreezes)
    }

    func testTheHelperAnsweringAgainEndsTheAgentsFreeze() {
        // Its lock lets the apps run: they go on.
        let running = AgentSim(persisted: ProtectionAgentPersisted(protectedApps: [AgentSim.safari]))
        running.helperAnswers = false
        running.advance(20)
        running.helperAnswers = true
        running.clear()
        running.advance(10)
        XCTAssertTrue(running.actions.contains(.thawOwn))
        XCTAssertEqual(running.agent.ownFreeze, .none)
        // Its lock holds: they are left stopped, for the helper.
        let frozen = AgentSim(persisted: ProtectionAgentPersisted(protectedApps: [AgentSim.safari]))
        frozen.helperAnswers = false
        frozen.advance(20)
        frozen.helperAnswers = true
        frozen.status.lock = LockState(frozen: true, reasons: [.exitUnconfirmed], since: 0)
        frozen.clear()
        frozen.advance(10)
        XCTAssertTrue(frozen.actions.contains(.releaseOwn))
        XCTAssertFalse(frozen.actions.contains(.thawOwn))
    }

    func testNothingIsFrozenWhileTheSessionEndsAndWhatWasFrozenGoesOn() {
        let sim = AgentSim(persisted: ProtectionAgentPersisted(protectedApps: [AgentSim.safari]))
        sim.helperAnswers = false
        sim.advance(20)
        XCTAssertEqual(sim.agent.ownFreeze, .frozen)
        sim.clear()
        sim.send(.sessionEnding)
        XCTAssertTrue(sim.actions.contains(.thawOwn))
        XCTAssertTrue(sim.actions.contains(.send(.sessionEnding)))
        sim.advance(60)
        XCTAssertFalse(sim.actions.contains { if case .freezeOwn = $0 { return true } else { return false } })
        // The session goes on: the freeze comes back.
        sim.send(.sessionResumed)
        XCTAssertTrue(sim.actions.contains(.send(.sessionResumed)))
        XCTAssertTrue(sim.actions.contains(.freezeOwn([AgentSim.safari])))
    }

    func testASessionThatDoesNotEndWithinThreeMinutesIsProtectedAgain() {
        // A logout that was cancelled says nothing; the agent's own freeze comes back as the
        // helper's lock does (HelperSessionState.limit).
        let sim = AgentSim(persisted: ProtectionAgentPersisted(protectedApps: [AgentSim.safari])) { $0.helperAnswers = false }
        sim.send(.sessionEnding)
        sim.advance(170)
        XCTAssertFalse(sim.actions.contains { if case .freezeOwn = $0 { return true } else { return false } })
        sim.advance(15)
        XCTAssertTrue(sim.actions.contains(.freezeOwn([AgentSim.safari])))
        XCTAssertFalse(sim.agent.sessionEnding(at: sim.time))
    }

    func testProtectionSwitchedOffIsNeverFrozenByTheAgent() {
        let sim = AgentSim()
        sim.status.enabled = false
        sim.advance(5)
        sim.helperAnswers = false
        sim.advance(60)
        XCTAssertFalse(sim.actions.contains { if case .freezeOwn = $0 { return true } else { return false } })
    }

    func testProtectionSwitchedOffIsRememberedAcrossARestartOfTheAgent() {
        // The helper says off, then stops answering; the agent restarts (login, KeepAlive) and the
        // helper is still silent: nothing is frozen (review: protection-off-forgotten-on-restart).
        let first = AgentSim(persisted: ProtectionAgentPersisted(protectedApps: [AgentSim.safari]))
        first.status.enabled = false
        first.advance(5)
        XCTAssertEqual(first.agent.persisted.enabled, false)
        XCTAssertTrue(first.actions.contains(.persist))
        let again = AgentSim(persisted: first.agent.persisted) { $0.helperAnswers = false }
        again.advance(60)
        XCTAssertFalse(again.actions.contains { if case .freezeOwn = $0 { return true } else { return false } })
        XCTAssertFalse(again.agent.snapshot(at: again.time).agentFreezes)
        XCTAssertFalse(again.agent.snapshot(at: again.time).enabled)
        // On again, as the helper said last: the agent's own freeze holds after a restart.
        let on = AgentSim(persisted: ProtectionAgentPersisted(protectedApps: [AgentSim.safari]))
        on.advance(5)
        XCTAssertEqual(on.agent.persisted.enabled, true)
        let restarted = AgentSim(persisted: on.agent.persisted) { $0.helperAnswers = false }
        restarted.advance(16)
        XCTAssertTrue(restarted.actions.contains(.freezeOwn([AgentSim.safari])))
        // A file from before the field existed: taken as on.
        let old = try? JSONDecoder().decode(ProtectionAgentPersisted.self, from: Data(#"{"protectedApps":[]}"#.utf8))
        XCTAssertNotNil(old)
        XCTAssertNil(old?.enabled)
    }

    func testFrozenProcessesOfAnEarlierRunAreTakenUpAgainWhileTheHelperStaysSilent() {
        let sim = AgentSim(persisted: ProtectionAgentPersisted(protectedApps: [AgentSim.safari]), ownFrozen: true) { $0.helperAnswers = false }
        sim.advance(16)
        XCTAssertTrue(sim.actions.contains(.freezeOwn([AgentSim.safari])), "newcomers are stopped again")
    }

    // MARK: - DNS, Location Services, the client reads

    func testTheDNSProbeRunsAtStartEveryMinuteAndAtOnceAfterANetworkChange() {
        let sim = AgentSim()
        sim.advance(130)
        XCTAssertEqual(sim.probes.first ?? -1, 0, accuracy: 0.01)
        XCTAssertEqual(sim.probes.count, 3)
        sim.clear()
        sim.send(.networkChanged)
        XCTAssertEqual(sim.probes.count, 1)
        // Unknown until the probe on the new network answers (not the word from before the change).
        XCTAssertNil(sim.agent.dnsFakeIP)
        sim.advance(1)
        XCTAssertEqual(sim.agent.dnsFakeIP, true)
    }

    /// Right after a change of the network or a wake the system's resolver can still answer from the
    /// configuration before it. The agent probes at once, and once more two seconds after the change:
    /// a word of the first probe that was the old DNS's is put right then, not a minute later
    /// (review LOCK-1).
    func testTheDNSIsProbedOnceMoreTwoSecondsAfterAChange() {
        // Before the helper's thaw delay is over: a lock the change set is not lifted on the first word alone.
        XCTAssertEqual(ProtectionAgentTiming().dnsSettle, 2)
        XCTAssertLessThan(ProtectionAgentTiming().dnsSettle, LockLimits.defaultThawAfter)
        for event in [ProtectionAgentEvent.networkChanged, .woke] {
            let sim = AgentSim()
            sim.advance(5)
            XCTAssertEqual(sim.agent.dnsFakeIP, true)
            sim.clear()
            // The resolver answers the first probe as before the change.
            sim.send(event)
            sim.advance(1)
            XCTAssertEqual(sim.probes.count, 1, "\(event)")
            XCTAssertEqual(sim.agent.dnsFakeIP, true)
            sim.dnsAnswer = false
            sim.advance(1.5)
            XCTAssertEqual(sim.probes.count, 2, "\(event): probed once more")
            XCTAssertEqual(sim.probes.last ?? -1, 7, accuracy: 0.02, "\(event): two seconds after the change")
            XCTAssertEqual(sim.agent.dnsFakeIP, false)
            XCTAssertEqual(sim.heartbeats.last?.report.dnsFakeIP, false, "\(event): and the helper hears it at once")
            // Then every minute again.
            sim.advance(125)
            XCTAssertEqual(sim.probes.count, 4, "\(event)")
        }
    }

    /// Each word goes to the helper with the DNS servers it was probed under (review LOCK-1): the
    /// helper may read a change of the network before the agent's report about it comes, and takes
    /// the word only for the servers it reads itself.
    func testTheReportSaysWhichDNSServersItsWordWasProbedUnder() {
        let sim = AgentSim()
        sim.advance(5)
        let tunnel = DNSProbe.digest(servers: ["198.18.0.2"])
        XCTAssertEqual(sim.agent.dnsProbedUnder, tunnel)
        XCTAssertEqual(sim.heartbeats.last?.report.dnsFakeIP, true)
        XCTAssertEqual(sim.heartbeats.last?.report.dnsServersDigest, tunnel)
        XCTAssertEqual(HelperLoop.probedFakeIP(report: sim.heartbeats.last?.report, dnsServers: ["198.18.0.2"]), true)
        // The system DNS becomes a server on this Mac that answers with fake addresses too. The word
        // is the same; that it is one on the new servers is news for the helper, sent at once.
        sim.dnsServers = ["127.0.0.1"]
        sim.clear()
        sim.send(.networkChanged)
        XCTAssertNil(sim.agent.dnsProbedUnder, "forgotten with the word")
        XCTAssertNil(sim.heartbeats.last?.report.dnsFakeIP)
        XCTAssertNil(sim.heartbeats.last?.report.dnsServersDigest)
        sim.advance(0.5)
        let local = DNSProbe.digest(servers: ["127.0.0.1"])
        XCTAssertEqual(sim.heartbeats.last?.report.dnsFakeIP, true)
        XCTAssertEqual(sim.heartbeats.last?.report.dnsServersDigest, local)
        XCTAssertFalse(sim.heartbeats.contains { $0.report.dnsServersDigest == tunnel }, "no report after the change names the servers before it")
        XCTAssertEqual(HelperLoop.probedFakeIP(report: sim.heartbeats.last?.report, dnsServers: ["127.0.0.1"]), true)
        XCTAssertNil(HelperLoop.probedFakeIP(report: sim.heartbeats.last?.report, dnsServers: ["198.18.0.2"]))
        // The servers change with no notice of it reaching the agent: the next probe's word is one
        // on the new servers, and the helper hears that at once though the word is the same.
        sim.advance(30)
        sim.dnsServers = ["127.0.0.1", "192.0.2.53"]
        sim.clear()
        sim.advance(60)
        guard let first = sim.probes.first else { return XCTFail("no probe in a minute") }
        let told = sim.heartbeats.first { $0.report.dnsServersDigest == DNSProbe.digest(servers: ["127.0.0.1", "192.0.2.53"]) }
        XCTAssertEqual(told?.at ?? -1, first + 0.01, accuracy: 0.001, "sent with the probe's answer, not with the next heartbeat")
    }

    /// A probe that cannot tell which servers it ran under still gives the window its word; the
    /// report carries no servers with it, and the helper takes no word from it.
    func testAWordWithoutItsServersIsNoWordForTheHelper() {
        let sim = AgentSim { $0.dnsServers = nil }
        sim.advance(5)
        XCTAssertEqual(sim.agent.dnsFakeIP, true)
        XCTAssertNil(sim.agent.dnsProbedUnder)
        XCTAssertEqual(sim.heartbeats.last?.report.dnsFakeIP, true)
        XCTAssertNil(sim.heartbeats.last?.report.dnsServersDigest)
        XCTAssertNil(HelperLoop.probedFakeIP(report: sim.heartbeats.last?.report, dnsServers: []))
        // A probe that did not complete leaves neither a word nor servers.
        sim.dnsServers = ["127.0.0.1"]
        sim.dnsAnswer = nil
        sim.send(.networkChanged)
        sim.advance(5)
        XCTAssertNil(sim.agent.dnsFakeIP)
        XCTAssertNil(sim.agent.dnsProbedUnder)
        XCTAssertNil(sim.heartbeats.last?.report.dnsServersDigest)
    }

    /// The answer of a probe that began before a change is not taken, and neither are its servers.
    func testAProbeBegunBeforeAChangeLeavesNeitherWordNorServers() {
        let sim = AgentSim()
        // The first probe was answered at 0.01, the second begins a minute later and takes 0.01 too.
        sim.advance(60.012)
        XCTAssertEqual(sim.probes.count, 2, "the second probe is under way")
        sim.dnsAnswer = false
        sim.dnsServers = ["127.0.0.1"]
        sim.clear()
        sim.send(.networkChanged)
        XCTAssertTrue(sim.probes.isEmpty, "owed, not sent beside the one under way")
        sim.advance(0.01)
        XCTAssertNil(sim.agent.dnsFakeIP)
        XCTAssertNil(sim.agent.dnsProbedUnder)
        XCTAssertEqual(sim.probes.count, 1, "the probe owed went out with the answer of the one before")
        sim.advance(1)
        XCTAssertEqual(sim.agent.dnsFakeIP, false)
        XCTAssertEqual(sim.agent.dnsProbedUnder, DNSProbe.digest(servers: ["127.0.0.1"]))
        sim.advance(2)
        XCTAssertEqual(sim.probes.count, 2, "and the change is still probed once more when it has settled")
    }

    /// A change that follows another within the two seconds moves the second probe on: it is made
    /// two seconds after the last change, once.
    func testTheSecondProbeFollowsTheLastOfSeveralChanges() {
        let sim = AgentSim()
        sim.advance(5)
        sim.clear()
        sim.send(.networkChanged)
        sim.advance(1.5)
        sim.send(.networkChanged)
        sim.advance(10)
        XCTAssertEqual(sim.probes.count, 3, "at once after each change, and once two seconds after the last")
        XCTAssertEqual(sim.probes.last ?? -1, 8.5, accuracy: 0.02)
    }

    func testLocationServicesAreReadAndReported() {
        let sim = AgentSim()
        sim.locationServicesOn = true
        sim.advance(6)
        XCTAssertEqual(sim.heartbeats.last?.report.locationServicesEnabled, true)
    }

    func testTheClientIsDiscoveredFirstThenReadCheaply() {
        let sim = AgentSim()
        sim.advance(70)
        let reads = sim.reads
        XCTAssertEqual(reads.first?.full, true)
        // Every two seconds, a full discovery once a minute.
        XCTAssertEqual(reads.filter(\.full).count, 2)
        XCTAssertGreaterThan(reads.count, 30)
    }

    func testTheReadPlan() {
        let timing = ProtectionAgentTiming()
        XCTAssertEqual(ClientReadPlan.next(at: 5, lastFull: nil, lastRead: false, lastWasCachedFailure: false, timing: timing), .full)
        XCTAssertEqual(ClientReadPlan.next(at: 5, lastFull: 0, lastRead: true, lastWasCachedFailure: false, timing: timing), .cached)
        XCTAssertEqual(ClientReadPlan.next(at: 61, lastFull: 0, lastRead: true, lastWasCachedFailure: false, timing: timing), .full)
        // A cached endpoint that did not answer: discovered again at once.
        XCTAssertEqual(ClientReadPlan.next(at: 5, lastFull: 0, lastRead: false, lastWasCachedFailure: true, timing: timing), .full)
        // Nothing readable: at most every ten seconds.
        XCTAssertEqual(ClientReadPlan.next(at: 5, lastFull: 0, lastRead: false, lastWasCachedFailure: false, timing: timing), .skip)
        XCTAssertEqual(ClientReadPlan.next(at: 10, lastFull: 0, lastRead: false, lastWasCachedFailure: false, timing: timing), .full)
        // A clock that cannot be compared: discover.
        XCTAssertEqual(ClientReadPlan.next(at: .nan, lastFull: 0, lastRead: true, lastWasCachedFailure: false, timing: timing), .full)
    }

    // MARK: - The region's country

    func testTheExitsCountryIsGivenOnlyForAnExitTheHelperConfirmedInThatZone() {
        let sim = AgentSim()
        sim.runUntilConfirmed()
        sim.advance(6)
        XCTAssertEqual(sim.agent.confirmedExitCountry(at: sim.time), "JP")
        // The helper composed something else.
        sim.composesExit = false
        sim.status.exit = .unconfirmed
        sim.advance(6)
        XCTAssertNil(sim.agent.confirmedExitCountry(at: sim.time))
        sim.status.exit = .confirmed("Europe/Paris")
        sim.advance(6)
        XCTAssertNil(sim.agent.confirmedExitCountry(at: sim.time))
        // Silent.
        sim.status.exit = .confirmed("Asia/Tokyo")
        sim.advance(6)
        XCTAssertEqual(sim.agent.confirmedExitCountry(at: sim.time), "JP")
        sim.helperAnswers = false
        sim.advance(20)
        XCTAssertNil(sim.agent.confirmedExitCountry(at: sim.time))
    }

    // MARK: - Privacy

    func testNothingTheAgentPrintsNamesAZoneAnAddressOrANode() {
        let sim = AgentSim()
        sim.runUntilConfirmed()
        sim.advance(30)
        let printed = sim.log.map { "\($0.action)" } + ["\(sim.agent)", "\(sim.agent.report())", String(reflecting: sim.agent)]
        for text in printed {
            for secret in ["Tokyo", "203.0.113", "Osaka", "JP"] { XCTAssertFalse(text.contains(secret), "\(text) names \(secret)") }
        }
    }
}

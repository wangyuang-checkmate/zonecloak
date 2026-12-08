import XCTest
@testable import ZCCore

/// A Mac with a VPN that has its own daemon, the agent and the helper on it, in memory.
///
/// The agent is the real `ProtectionAgent`. The helper decides as the real one does: its lock is
/// `HelperLoop.decide` on what it reads as root (the route, the DNS servers, the sockets on port
/// 53, the process table) and on the agent's reports; a submission goes through
/// `HelperPolicy.consider` with the helper's own word on the daemon. It writes an accepted zone at
/// once (no transition). The client is read as the macOS layer is to read it: the tool's bytes
/// into `DaemonVPNProbe.observe`, then `combine`.
final class DaemonVPNSim {
    static let start: Timestamp = 1_800_000_000
    static let linkPrefix = "/var/db/timezone/zoneinfo/"
    private typealias T = DaemonVPNTests

    var agent: ProtectionAgent
    var mono: Double = 0
    var wall: Timestamp { DaemonVPNSim.start + mono }
    var time: AgentTime { AgentTime(wall: wall, mono: mono) }

    // The VPN, as its tool prints it.
    /// The daemon's state; `nil`: the status cannot be read at all.
    var state: String? = "connected"
    var tunnel: String? = "utun4"
    /// The exit address the daemon measured itself, and whether it calls it one of its own.
    var reportedExit: String? = "203.0.113.9"
    var ownExit = true
    var relay = "xx-yyy-wg-001"
    /// The split-tunnel listing; `nil`: it could not be read.
    var splitTunnel: String? = "Split tunneling state: on\nExcluded applications:\n"
    var lockdown: String? = "Block traffic when the VPN is disconnected: off\n"

    // This Mac.
    var daemonRuns = true
    /// Who installed the VPN's bundle: `false`, a user could have replaced it.
    var rootInstalled = true
    var routeInterface: String? = "utun4"
    var dnsServers = ["127.0.0.1"]
    var listeners = [ResolverListener(pid: 300, uid: 0, address: "127.0.0.1", udp: true, isClientCode: false, isDaemonVPN: true)]
    /// The helper of 0.4.0 looks at the daemon; the one of 0.3.1 did not.
    var helperKnowsDaemonVPNs = true

    // The network beyond the tunnel.
    var exitAddress = "203.0.113.9"
    var zone = "Asia/Tokyo"
    var country = "JP"

    // The helper.
    var record: HelperRecord
    var lock: LockState
    private(set) var composedExit = ExitState.unconfirmed
    /// What the helper's lock last decided on.
    private(set) var lockInputs: LockInputs?
    private var report: AgentReport?
    private var reportAt: Double?
    private var nodeGuard = NodeEpochGuard()
    private(set) var lastSubmission: ExitProposalSubmission?
    private(set) var lastVerdict: HelperVerdict?
    private(set) var verdicts: [HelperVerdict] = []
    private(set) var linkText: String
    private var writtenZone: ZoneID?
    private var power = HelperPower.awake
    static let ownZone = "America/Los_Angeles"

    private(set) var log: [(at: Double, action: ProtectionAgentAction)] = []
    private var deliveries: [(at: Double, order: Int, event: ProtectionAgentEvent)] = []
    private var count = 0
    private var wakeAt: Double?

    init(configure: (DaemonVPNSim) -> Void = { _ in }) {
        var record = HelperRecord()
        record.ownerUID = 501
        record.protectedApps = [AgentSim.safari]
        record.originals.keep(\.zoneLink, DaemonVPNSim.linkPrefix + DaemonVPNSim.ownZone, at: DaemonVPNSim.start - 1000)
        self.record = record
        linkText = DaemonVPNSim.linkPrefix + DaemonVPNSim.ownZone
        lock = LockState.fresh(at: DaemonVPNSim.start)
        agent = ProtectionAgent(version: "0.4.0", startedByLaunchd: true, persisted: ProtectionAgentPersisted(), seed: 7,
                                at: AgentTime(wall: DaemonVPNSim.start, mono: 0), catalog: ExitFollowSim.catalog, ownFrozen: false)
        configure(self)
        reconcile()
        send(.tick)
    }

    // MARK: The VPN

    var statusData: Data? {
        guard let state = state else { return nil }
        guard state == "connected" else {
            // Not connected: the shapes the tool really prints. Disconnected (and on its way), the
            // daemon reports the address and the place this Mac shows without it; in the error
            // state a warning line comes first.
            if state == "error" { return Data(DaemonVPNRealOutputTests.error.utf8) }
            return Data(DaemonVPNRealOutputTests.disconnected.replacingOccurrences(of: #""state":"disconnected""#,
                                                                                    with: #""state":"\#(state)""#).utf8)
        }
        let interface = tunnel.map { #""\#($0)""# } ?? "null"
        let address = reportedExit.map { #""\#($0)""# } ?? "null"
        return Data("""
        {"state":"connected","details":{"endpoint":{"endpoint":{"address":"198.51.100.7:51820","protocol":"udp"},\
        "tunnel_type":"wireguard","tunnel_interface":\(interface)},"location":{"ipv4":\(address),"ipv6":null,\
        "mullvad_exit_ip":\(ownExit),"hostname":"\(relay)"},"feature_indicators":[]}}
        """.utf8)
    }

    var input: DaemonVPNInput {
        DaemonVPNInput(clientID: "mullvad", daemonRunning: daemonRuns, status: statusData, splitTunnel: splitTunnel.map { Data($0.utf8) },
                       lockdown: lockdown.map { Data($0.utf8) }, routeInterface: routeInterface, protectedApps: record.protectedApps)
    }

    var daemon: DaemonVPNObservation { DaemonVPNProbe.observe(input) }

    /// What the agent says of the client: no controller of a Clash-type client answers here.
    var observation: ClientObservation {
        DaemonVPNProbe.combine(clashType: ClientObservation(running: ["mullvad"], status: .noInterface), daemon: daemon)
    }

    /// The user (or lockdown mode) takes the tunnel down: the route leaves by the network's own
    /// interface, and the system's DNS is the network's.
    func disconnect(to state: String = "disconnected") {
        self.state = state
        routeInterface = "en0"
        dnsServers = ["192.0.2.53"]
        listeners = []
    }

    /// The system resolver at the daemon's own address, as in the blocking state (the daemon
    /// answers there while disconnected too).
    func resolverOnDaemon() {
        dnsServers = ["127.0.0.1"]
        listeners = [ResolverListener(pid: 300, uid: 0, address: "127.0.0.1", udp: true, isClientCode: false, isDaemonVPN: true)]
    }

    func connect() {
        state = "connected"
        routeInterface = tunnel
        dnsServers = ["127.0.0.1"]
        listeners = [ResolverListener(pid: 300, uid: 0, address: "127.0.0.1", udp: true, isClientCode: false, isDaemonVPN: true)]
    }

    // MARK: The helper

    private var routeIsTunnel: Bool { routeInterface?.hasPrefix("utun") == true }

    var environment: HelperEnvironment {
        let path: EnvironmentFacts.Path = routeIsTunnel ? .tunnel : .physical
        let dns = dnsServers.map { EnvironmentParse.dnsPath(server: $0, boundInterface: nil) { path } }
        return HelperEnvironment(facts: EnvironmentFacts(automaticZone: false, automaticZoneConfirmed: true, ipv4: path, ipv6: .none,
                                                         dns: dns))
    }

    var helperFacts: DaemonVPNHelperFacts? {
        guard helperKnowsDaemonVPNs else { return nil }
        let table = daemonRuns ? [ProcessEntry(pid: 300, ppid: 1, uid: 0, executablePath: T.daemonPath, name: "mullvad-daemon",
                                               startTime: 100)] : []
        let stat = rootInstalled ? T.stat() : T.stat([T.bundle: FileOwnership(uid: 501, mode: 0o40755, isSymbolicLink: false)])
        // A socket is the daemon's only when its program is root's installation.
        let seen = listeners.map { socket -> ResolverListener in
            var socket = socket
            socket.isDaemonVPN = socket.isDaemonVPN && rootInstalled
            return socket
        }
        return DaemonVPNHelperFacts(table: table, resolvers: dnsServers, listeners: seen, stat: stat)
    }

    func reconcile() {
        for _ in 0 ..< 2 {
            if writtenZone == nil, let accepted = record.acceptedZone, ZoneLinkText.holds(linkText, zone: accepted) { writtenZone = accepted }
            let outcome = HelperLoop.decide(HelperLoopInput(
                record: record, previous: lock, report: report, reportAt: reportAt, nodeGuard: nodeGuard, lastSubmission: lastSubmission,
                lastVerdict: lastVerdict, environment: environment, resolverOwnerIsClient: dnsServers == ["127.0.0.1"] ? false : nil,
                linkText: linkText, locationServicesFile: false, agentRegistered: true, power: power, transition: false,
                session: HelperSessionState(), lastChange: nil, writtenZone: writtenZone, now: wall, mono: mono, dnsServers: dnsServers,
                daemonVPN: helperFacts))
            composedExit = outcome.exit
            lockInputs = outcome.inputs
            record.confirmedPair = outcome.pair
            power = outcome.power
            lock = outcome.lock
            guard let action = outcome.zoneAction else { return }
            linkText = DaemonVPNSim.linkPrefix + action.zone
            writtenZone = action.zone
        }
    }

    var status: HelperStatus { HelperStatus(record: record, lock: lock, exit: composedExit, fixes: [:], cannotHide: []) }

    /// The zone the system is in.
    var systemZone: ZoneID? { ZoneLinkText.zone(of: linkText) }

    private func answer(_ request: HelperRequest) -> HelperReply {
        switch request {
        case .heartbeat(let agentReport):
            report = agentReport
            reportAt = mono
            nodeGuard.observe(agentReport)
            reconcile()
            return .status(status)
        case .submitExit(let submission):
            let vouches = DaemonVPNPolicy.vouchesForExit(helperFacts, environment: environment)
            let verdict = HelperPolicy.consider(submission, record: &record, now: wall, catalog: ExitFollowSim.catalog, daemonVouches: vouches)
            lastSubmission = submission
            lastVerdict = verdict
            verdicts.append(verdict)
            reconcile()
            return verdict.reply
        case .status, .selfTest:
            reconcile()
            return .status(status)
        default:
            return .accepted
        }
    }

    // MARK: The agent's actions

    func send(_ event: ProtectionAgentEvent) {
        for action in agent.handle(event, at: time) {
            log.append((mono, action))
            carryOut(action)
        }
    }

    private func schedule(_ event: ProtectionAgentEvent, after latency: Double = 0.05) {
        count += 1
        deliveries.append((mono + latency, count, event))
    }

    private func carryOut(_ action: ProtectionAgentAction) {
        switch action {
        case .readClient(let full):
            schedule(.clientRead(observation, full: full), after: 0.02)
        case .send(let request):
            schedule(.helperAnswered(request, answer(request)))
        case .exitRequest(let request):
            schedule(.exitAnswer(requestID: request.id, result: fetch(request)), after: 0.1)
        case .readClientConnections:
            // As `AgentService` routes it: a VPN with its own daemon is asked for its own exit.
            if agent.client?.daemonVPN != nil { schedule(.daemonExit(daemon.vouchedExit), after: 0.03) }
        case .probeDNS:
            // The daemon's resolver answers with real addresses, as every real resolver does.
            schedule(.dnsProbed(false, under: DNSProbe.digest(servers: dnsServers)), after: 0.01)
        case .readLocationServices:
            schedule(.locationServices(false), after: 0.01)
        case .wake(let at):
            wakeAt = at
        case .persist, .freezeOwn, .thawOwn, .releaseOwn, .changed:
            break
        }
    }

    private func fetch(_ request: SyncRequest) -> SyncAnswer {
        guard let endpoint = SyncEndpoint.defaults.first(where: { $0.id == request.endpoint }) else { return .failure(.noRoute) }
        switch endpoint.decoder.role {
        case .echo:
            return .body(Data(ExitFollowSim.echoBody(endpoint.decoder, exitAddress).utf8))
        case .zone:
            return .body(Data(ExitFollowSim.zoneBody(endpoint.decoder, about: ExitFollowSim.subject(of: request, endpoint), zone: zone,
                                                     asn: 64510, country: country).utf8))
        case .zoneList:
            return .failure(.http(500))
        }
    }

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

    // MARK: Reading

    func clear() { log = [] }
    var exitRequests: Int { log.filter { if case .exitRequest = $0.action { return true } else { return false } }.count }
    var submissions: [ExitProposalSubmission] {
        log.compactMap { if case .send(.submitExit(let submission)) = $0.action { return submission } else { return nil } }
    }
    var snapshot: ProtectionSnapshot { agent.snapshot(at: time) }
    var reasons: [LockReason] { snapshot.reasons.flatMap(\.reasons) }

    /// The read-only environment check, when the user ran it.
    var environmentCheck = EnvironmentState.never

    /// What the window is given, as the macOS layer puts it together.
    func window(_ language: Language) -> WindowInput03 {
        WindowInput03(protection: snapshot, helper: agent.helper, client: agent.client, dnsFakeIP: agent.dnsFakeIP,
                      exitEvidence: agent.exitEvidence, environment: environmentCheck,
                      installed: [AppCandidate(bundleID: "net.mullvad.vpn", name: "Mullvad VPN", path: "/Applications/Mullvad VPN.app")],
                      zones: ExitFollowSim.catalog, version: "0.4.0", language: language, userHome: "/Users/someone", now: wall)
    }
}

/// A VPN with its own daemon, from the tool's bytes to the lock (0.4.0).
final class DaemonVPNAgentTests: XCTestCase {
    private let never = DaemonVPNProbe.neverForDaemonVPN

    private func assertFollowable(_ sim: DaemonVPNSim, file: StaticString = #filePath, line: UInt = #line) {
        for item in sim.snapshot.whatToDo where never.contains(item) {
            XCTFail("advice that cannot be followed with this client: \(item)", file: file, line: line)
        }
    }

    // MARK: Connected

    func testConnectedTheExitIsMeasuredTheZoneAcceptedAndTheAppsRun() {
        let sim = DaemonVPNSim()
        XCTAssertTrue(sim.lock.frozen, "frozen until an exit is verified")
        sim.advance(60)
        XCTAssertGreaterThan(sim.exitRequests, 0, "the exit was asked for")
        XCTAssertEqual(sim.submissions.first?.zone, "Asia/Tokyo")
        XCTAssertEqual(sim.verdicts.first, .accept("Asia/Tokyo"))
        XCTAssertEqual(sim.record.acceptedZone, "Asia/Tokyo")
        XCTAssertEqual(sim.systemZone, "Asia/Tokyo", "the zone was written")
        XCTAssertEqual(sim.composedExit, .confirmed("Asia/Tokyo"))
        XCTAssertFalse(sim.lock.frozen, "\(sim.lock.reasons)")
        XCTAssertTrue(sim.snapshot.isProtected)
        XCTAssertEqual(sim.snapshot.whatToDo, [])
        // The daemon's own exit address was the one the echo saw.
        XCTAssertEqual(sim.agent.exitEvidence, .daemonExit)
        // The agent reports the client in the lock's terms: nothing the helper has to learn.
        guard case .read(let state, let core, let id, let source)? = sim.agent.client?.status else { return XCTFail("not read") }
        XCTAssertEqual(state.mode, .global)
        XCTAssertEqual(state.tunEnabled, true)
        XCTAssertEqual(core, .daemonVPN)
        XCTAssertEqual(id, "mullvad")
        XCTAssertEqual(source, .daemonTool)
    }

    /// The field report of 0.3.1: the same Mac under a helper that goes by the fake-IP probe alone.
    func testWithoutTheDNSRuleTheSameMacStaysFrozenAndNoExitIsEverAskedFor() {
        let sim = DaemonVPNSim { $0.helperKnowsDaemonVPNs = false }
        sim.advance(600)
        XCTAssertTrue(sim.lock.frozen)
        XCTAssertTrue(sim.lock.reasons.contains(.dnsUnknown))
        XCTAssertEqual(sim.exitRequests, 0, "the exit gate stays shut on a network reason")
        XCTAssertNil(sim.record.acceptedZone)
        // Even so, nothing is asked that this client cannot do.
        assertFollowable(sim)
        XCTAssertTrue(sim.snapshot.whatToDo.contains(.useDaemonVPNDNS))
    }

    func testAnotherProgramBehindPort53KeepsTheAppsFrozenWithAdviceThatCanBeFollowed() {
        let sim = DaemonVPNSim { $0.listeners.append(ResolverListener(pid: 77, uid: 501, address: "0.0.0.0", udp: true, isClientCode: false)) }
        sim.advance(120)
        XCTAssertTrue(sim.lock.reasons.contains(.dnsUnknown))
        XCTAssertEqual(sim.exitRequests, 0)
        XCTAssertEqual(sim.snapshot.whatToDo, [.useDaemonVPNDNS])
        // It quits: the daemon is alone behind port 53.
        sim.listeners.removeLast()
        sim.advance(120)
        XCTAssertFalse(sim.lock.frozen, "\(sim.lock.reasons)")
    }

    func testADaemonAUserCouldHaveReplacedIsNotTakenForTheVPN() {
        let sim = DaemonVPNSim { $0.rootInstalled = false }
        sim.advance(120)
        XCTAssertTrue(sim.lock.reasons.contains(.dnsUnknown))
        XCTAssertEqual(sim.exitRequests, 0)
    }

    // MARK: Not connected

    func testDisconnectedTheAppsAreFrozenAndTheAdviceIsToConnect() {
        let sim = DaemonVPNSim { $0.disconnect() }
        sim.advance(60)
        XCTAssertTrue(sim.lock.frozen)
        XCTAssertTrue(sim.reasons.contains(.noTunnel))
        XCTAssertTrue(sim.reasons.contains(.clientTunOff), "\(sim.reasons)")
        XCTAssertEqual(sim.exitRequests, 0)
        XCTAssertEqual(sim.snapshot.whatToDo, [.connectDaemonVPN])
        // Connected: measured, accepted, running.
        sim.connect()
        sim.advance(60)
        XCTAssertFalse(sim.lock.frozen, "\(sim.lock.reasons)")
        XCTAssertEqual(sim.systemZone, "Asia/Tokyo")
        XCTAssertEqual(sim.snapshot.whatToDo, [])
    }

    func testADisconnectFreezesAtTheNextReport() {
        let sim = DaemonVPNSim()
        sim.advance(60)
        XCTAssertFalse(sim.lock.frozen)
        sim.disconnect()
        sim.advance(10)
        XCTAssertTrue(sim.lock.frozen)
        XCTAssertEqual(sim.snapshot.whatToDo, [.connectDaemonVPN])
    }

    func testOnItsWayToAnotherStateThereIsNothingToPressYet() {
        for state in ["connecting", "disconnecting"] {
            let sim = DaemonVPNSim { $0.disconnect(to: state) }
            sim.advance(25)
            XCTAssertTrue(sim.lock.frozen, state)
            XCTAssertTrue(sim.reasons.contains(.clientTunOff), state)
            XCTAssertEqual(sim.snapshot.whatToDo, [], state)
        }
        // An error is a state to act on: the daemon blocks the network, and the step is in it.
        let sim = DaemonVPNSim { $0.disconnect(to: "error") }
        sim.advance(30)
        XCTAssertEqual(sim.snapshot.whatToDo, [.openDaemonVPN])
    }

    func testConnectedInWordsButTheRouteLeavesByAnotherInterfaceIsNotTheVPNsWord() {
        // The daemon says connected, on utun4; this Mac's traffic leaves by its own interface.
        let sim = DaemonVPNSim { $0.routeInterface = "en0" }
        sim.advance(60)
        XCTAssertTrue(sim.lock.frozen)
        XCTAssertTrue(sim.reasons.contains(.noTunnel))
        XCTAssertEqual(sim.exitRequests, 0)
        XCTAssertEqual(sim.agent.client?.status, .noInterface)
        XCTAssertEqual(sim.snapshot.whatToDo, [.connectDaemonVPN])
    }

    // MARK: An exit in the Mac's own zone

    func testAnExitInTheMacsOwnZoneIsTakenWhenTheDaemonsAddressIsTheOneMeasured() {
        let sim = DaemonVPNSim {
            $0.zone = DaemonVPNSim.ownZone
            $0.country = "US"
        }
        sim.advance(60)
        XCTAssertEqual(sim.submissions.first?.evidence, .daemonExit)
        XCTAssertEqual(sim.verdicts.first, .accept(DaemonVPNSim.ownZone))
        XCTAssertFalse(sim.lock.frozen, "\(sim.lock.reasons)")
        XCTAssertEqual(sim.snapshot.whatToDo, [])
    }

    func testAnExitInTheMacsOwnZoneIsRefusedWhenTheAddressesDiffer() {
        let sim = DaemonVPNSim {
            $0.zone = DaemonVPNSim.ownZone
            $0.country = "US"
            $0.reportedExit = "203.0.113.50"
        }
        sim.advance(120)
        XCTAssertEqual(sim.submissions.first?.evidence, .unverified)
        XCTAssertEqual(sim.verdicts.first, .refuse(.homeZone))
        XCTAssertNil(sim.record.acceptedZone)
        XCTAssertTrue(sim.lock.frozen)
        assertFollowable(sim)
        XCTAssertTrue(sim.snapshot.whatToDo.contains(.exitNotTaken), "\(sim.snapshot.whatToDo)")
        // Reconnected, the daemon's address is the measured one: taken at the next check.
        sim.reportedExit = sim.exitAddress
        sim.send(.manualCheck)
        sim.advance(60)
        XCTAssertEqual(sim.verdicts.last, .accept(DaemonVPNSim.ownZone))
        XCTAssertFalse(sim.lock.frozen, "\(sim.lock.reasons)")
    }

    func testTheDaemonsAddressCountsOnlyWhenItCallsItItsOwnExit() {
        let sim = DaemonVPNSim {
            $0.zone = DaemonVPNSim.ownZone
            $0.ownExit = false
        }
        sim.advance(60)
        XCTAssertEqual(sim.submissions.first?.evidence, .unverified)
        XCTAssertEqual(sim.verdicts.first, .refuse(.homeZone))
    }

    func testTheAgentsWordAloneIsNotEvidence() {
        // The agent's side is in order and says "daemonExit"; the helper, as root, does not see
        // the daemon running from root's installation.
        let sim = DaemonVPNSim {
            $0.zone = DaemonVPNSim.ownZone
            $0.helperKnowsDaemonVPNs = true
            $0.dnsServers = ["10.64.0.1"]
            $0.listeners = []
            $0.rootInstalled = false
        }
        sim.advance(60)
        XCTAssertEqual(sim.submissions.first?.evidence, .daemonExit)
        XCTAssertEqual(sim.verdicts.first, .refuse(.homeZone))
        XCTAssertTrue(sim.lock.frozen)
    }

    // MARK: Split tunnelling

    func testAProtectedAppExcludedFromTheTunnelKeepsTheAppsFrozenAndSaysWhich() {
        let sim = DaemonVPNSim { $0.splitTunnel = "Split tunneling state: on\nExcluded applications:\n/Applications/Safari.app\n/Applications/Other.app\n" }
        sim.advance(60)
        XCTAssertTrue(sim.lock.frozen)
        XCTAssertTrue(sim.reasons.contains(.clientNotGlobal), "\(sim.reasons)")
        XCTAssertEqual(sim.daemon.excludedApps, ["com.apple.Safari"])
        XCTAssertEqual(sim.snapshot.whatToDo, [.includeInTunnel(["com.apple.Safari"])])
        // Taken out of the list.
        sim.splitTunnel = "Split tunneling state: on\nExcluded applications:\n/Applications/Other.app\n"
        sim.advance(60)
        XCTAssertFalse(sim.lock.frozen, "\(sim.lock.reasons)")
        XCTAssertEqual(sim.snapshot.whatToDo, [])
    }

    func testAnUnreadableSplitTunnelListFreezesNothingAndClaimsNothing() {
        for unreadable in [nil, "", "error: no such command\n"] as [String?] {
            let sim = DaemonVPNSim { $0.splitTunnel = unreadable }
            sim.advance(60)
            XCTAssertNil(sim.daemon.excludedApps)
            XCTAssertFalse(sim.lock.frozen, "\(sim.lock.reasons)")
            XCTAssertEqual(sim.snapshot.whatToDo, [])
        }
    }

    // MARK: The status cannot be read

    func testWithAnUnreadableStatusTheDNSRuleStillLetsAnExitInAnotherZoneThrough() {
        let sim = DaemonVPNSim { $0.state = nil }
        sim.advance(60)
        XCTAssertEqual(sim.agent.client?.status, .noInterface)
        XCTAssertEqual(sim.submissions.first?.evidence, .unverified)
        XCTAssertEqual(sim.verdicts.first, .accept("Asia/Tokyo"))
        XCTAssertFalse(sim.lock.frozen, "\(sim.lock.reasons)")
        XCTAssertEqual(sim.snapshot.whatToDo, [])
    }

    func testWithAnUnreadableStatusAnExitInTheMacsOwnZoneIsRefused() {
        let sim = DaemonVPNSim {
            $0.state = nil
            $0.zone = DaemonVPNSim.ownZone
        }
        sim.advance(120)
        XCTAssertEqual(sim.verdicts.first, .refuse(.homeZone))
        XCTAssertTrue(sim.lock.frozen)
        assertFollowable(sim)
    }

    func testGarbageFromTheToolIsAnUnreadableStatusAndNothingWorse() {
        let sim = DaemonVPNSim()
        for bytes in [Data(), Data([0xFF, 0xFE, 0x00]), Data("{".utf8), Data(repeating: 0x20, count: DaemonVPNStatus.maxBytes + 1),
                      Data(#"{"state":"connected","details":{"endpoint":{"tunnel_interface":"utun4; rm"}}}"#.utf8)] {
            var input = sim.input
            input.status = bytes
            let seen = DaemonVPNProbe.observe(input)
            XCTAssertNil(seen.vouchedExit)
            XCTAssertFalse(seen.carriesTraffic)
        }
    }

    // MARK: Another server

    func testAnotherServerIsAnotherNodeAndTheExitIsMeasuredAgain() {
        let sim = DaemonVPNSim()
        sim.advance(60)
        XCTAssertFalse(sim.lock.frozen)
        let epoch = sim.agent.nodeEpoch
        sim.clear()
        sim.relay = "zz-www-wg-002"
        sim.exitAddress = "198.51.100.20"
        sim.reportedExit = "198.51.100.20"
        sim.zone = "Europe/London"
        sim.country = "GB"
        sim.advance(10)
        XCTAssertEqual(sim.agent.nodeEpoch, epoch + 1)
        XCTAssertGreaterThan(sim.exitRequests, 0)
        XCTAssertTrue(sim.lock.frozen, "frozen until the new exit is verified")
        // A region seen once so soon after another is not followed yet (`ExitFollow`): seen again, it is.
        var waited = 0.0
        while waited < 900, sim.composedExit != .confirmed("Europe/London") {
            sim.advance(1)
            waited += 1
        }
        sim.advance(10)
        XCTAssertEqual(sim.record.acceptedZone, "Europe/London")
        XCTAssertEqual(sim.systemZone, "Europe/London")
        XCTAssertFalse(sim.lock.frozen, "\(sim.lock.reasons)")
    }

    // MARK: The mapping, row by row

    private func seen(state: DaemonVPNState?, carries: Bool? = true, excluded: [BundleID]? = [], lockdown: Bool? = nil,
                      running: Bool = true) -> DaemonVPNObservation {
        let reading = state.map {
            DaemonVPNReading.read(DaemonVPNStatus(state: $0, tunnelInterface: "utun4", exitIPv4: IPAddress("203.0.113.9"), isOwnExit: true,
                                                  relay: "xx-yyy-wg-001", lockedDown: nil))
        } ?? .unreadable
        return DaemonVPNObservation(clientID: "mullvad", daemonRunning: running, reading: reading, carriesRoute: carries, lockdown: lockdown,
                                    excludedApps: excluded)
    }

    func testTheReadingInTheLocksTerms() {
        func state(_ observation: DaemonVPNObservation) -> ClientState? {
            if case .read(let state, .daemonVPN, "mullvad"?, .daemonTool) = DaemonVPNProbe.status(of: observation) { return state }
            return nil
        }
        // Connected and carrying: what "global mode, TUN on" says, with the server as the node.
        var read = state(seen(state: .connected))
        XCTAssertEqual(read?.mode, .global)
        XCTAssertEqual(read?.tunEnabled, true)
        XCTAssertEqual(read?.globalNode, "xx-yyy-wg-001")
        // Connected, the interface not named or the route not known: no word on the tunnel.
        read = state(seen(state: .connected, carries: nil))
        XCTAssertEqual(read?.mode, .global)
        XCTAssertNil(read?.tunEnabled)
        // Connected, the route elsewhere: it does not speak for this Mac's traffic.
        XCTAssertEqual(DaemonVPNProbe.status(of: seen(state: .connected, carries: false)), .noInterface)
        XCTAssertEqual(DaemonVPNProbe.status(of: seen(state: nil)), .noInterface)
        for other in [DaemonVPNState.connecting, .disconnecting, .disconnected, .error] {
            read = state(seen(state: other, carries: nil))
            XCTAssertEqual(read?.tunEnabled, false, other.rawValue)
            XCTAssertNil(read?.globalNode, "no node while not connected: \(other.rawValue)")
        }
        // An excluded protected app, whatever the state.
        for any in DaemonVPNState.allCases {
            XCTAssertEqual(state(seen(state: any, excluded: ["com.apple.Safari"]))?.mode, .rule, any.rawValue)
            XCTAssertEqual(state(seen(state: any, excluded: nil))?.mode, .global, "unreadable is not excluded: \(any.rawValue)")
        }
        // The lock reads it as it reads any client.
        func reasons(_ observation: DaemonVPNObservation) -> [LockReason] {
            let client = ClientObservation(running: [], status: DaemonVPNProbe.status(of: observation))
            let inputs = LockInputs(conditions: [], dnsPaths: [.local], localResolverIsClient: true, client: client,
                                    exit: .confirmed("Asia/Tokyo"), systemZone: "Asia/Tokyo", acceptedZone: "Asia/Tokyo",
                                    automaticZone: false, locationServices: false, agentHeartbeatAge: 1, agentRegistered: true,
                                    power: .awake, transition: false, enabled: true, now: 1_800_000_000)
            return LockPolicy.decide(inputs, previous: LockState(frozen: false, since: 0), limits: LockLimits()).reasons
        }
        XCTAssertEqual(reasons(seen(state: .connected)), [])
        XCTAssertEqual(reasons(seen(state: .connected, carries: nil)), [])
        XCTAssertEqual(reasons(seen(state: nil)), [])
        XCTAssertEqual(reasons(seen(state: .disconnected)), [.clientTunOff])
        XCTAssertEqual(reasons(seen(state: .connected, excluded: ["com.apple.Safari"])), [.clientNotGlobal])
    }

    func testTheSummaryOnTheWireCarriesTheSameTerms() {
        // What the helper is told is the summary every client is told in: mode and TUN.
        let sim = DaemonVPNSim { $0.splitTunnel = "Split tunneling state: on\nExcluded applications:\n/Applications/Safari.app\n" }
        sim.advance(20)
        let reports: [AgentReport] = sim.log.compactMap { if case .send(.heartbeat(let report)) = $0.action { return report } else { return nil } }
        XCTAssertEqual(reports.last?.client?.status, .read)
        XCTAssertEqual(reports.last?.client?.mode, .rule)
        XCTAssertEqual(reports.last?.client?.tunEnabled, true)
    }

    func testWhatTheDaemonStandsBehind() {
        XCTAssertEqual(seen(state: .connected).vouchedExit, IPAddress("203.0.113.9"))
        XCTAssertNil(seen(state: .connected, carries: nil).vouchedExit, "the tunnel is not known to carry the route")
        XCTAssertNil(seen(state: .connected, carries: false).vouchedExit)
        XCTAssertNil(seen(state: .connected, running: false).vouchedExit, "no root daemon in the process list")
        XCTAssertNil(seen(state: .disconnected).vouchedExit, "the address a disconnected daemon reports is this Mac's own")
        XCTAssertNil(seen(state: nil).vouchedExit)
        var notOwn = seen(state: .connected)
        notOwn.reading = .read(DaemonVPNStatus(state: .connected, tunnelInterface: "utun4", exitIPv4: IPAddress("203.0.113.9"),
                                               isOwnExit: nil, relay: nil, lockedDown: nil))
        XCTAssertNil(notOwn.vouchedExit)
        XCTAssertTrue(seen(state: .connected, lockdown: false).suggestsLockdown)
        XCTAssertFalse(seen(state: .connected, lockdown: true).suggestsLockdown)
        XCTAssertFalse(seen(state: .connected, lockdown: nil).suggestsLockdown)
        XCTAssertFalse(seen(state: .disconnected, lockdown: false).suggestsLockdown, "connecting comes first")
    }

    func testObservingPutsTheBytesAndTheRouteTogether() {
        let sim = DaemonVPNSim()
        var input = sim.input
        XCTAssertEqual(DaemonVPNProbe.observe(input).carriesRoute, true)
        XCTAssertEqual(DaemonVPNProbe.observe(input).lockdown, false)
        XCTAssertEqual(DaemonVPNProbe.observe(input).excludedApps, [])
        input.routeInterface = "utun7"
        XCTAssertEqual(DaemonVPNProbe.observe(input).carriesRoute, false)
        for unknown in [nil, ""] as [String?] {
            input.routeInterface = unknown
            XCTAssertNil(DaemonVPNProbe.observe(input).carriesRoute)
        }
        // The lockdown command's word goes before the status field; without it the field stands.
        input.lockdown = Data("Block traffic when the VPN is disconnected: on\n".utf8)
        XCTAssertEqual(DaemonVPNProbe.observe(input).lockdown, true)
        input.lockdown = nil
        XCTAssertNil(DaemonVPNProbe.observe(input).lockdown)
        input.status = Data(#"{"state":"disconnected","details":{"locked_down":true}}"#.utf8)
        XCTAssertEqual(DaemonVPNProbe.observe(input).lockdown, true)
        input.status = nil
        XCTAssertEqual(DaemonVPNProbe.observe(input).reading, .unreadable)
        // Nothing of what was read is printed.
        var dumped = ""
        dump(sim.daemon, to: &dumped)
        let text = "\(sim.daemon) \(String(reflecting: sim.daemon)) \(sim.daemon.reading) \(dumped)"
        for secret in ["203.0.113", "xx-yyy", "utun4", "Safari"] { XCTAssertFalse(text.contains(secret), text) }
    }

    func testWhichReadingSpeaksForTheClient() {
        let clash = ClientObservation(running: ["clash-verge-rev", "mullvad"],
                                      status: .read(ClientState(mode: .rule, tunEnabled: true, globalNode: "a"), core: .mihomo,
                                                    clientID: "clash-verge-rev", source: .socket))
        let unread = ClientObservation(running: ["mullvad"], status: .noInterface)
        // No client of this kind: as before.
        XCTAssertEqual(DaemonVPNProbe.combine(clashType: clash, daemon: nil), clash)
        // Its tunnel carries the route: its word, whatever else answers.
        let carrying = seen(state: .connected)
        XCTAssertEqual(DaemonVPNProbe.combine(clashType: clash, daemon: carrying).daemonVPN, carrying)
        XCTAssertEqual(DaemonVPNProbe.combine(clashType: clash, daemon: carrying).running, clash.running)
        // It carries nothing and a controller was read: the controller's word.
        XCTAssertEqual(DaemonVPNProbe.combine(clashType: clash, daemon: seen(state: .disconnected)), clash)
        XCTAssertEqual(DaemonVPNProbe.combine(clashType: clash, daemon: seen(state: nil)), clash)
        // Nothing else was read: its reading, connected or not.
        XCTAssertEqual(DaemonVPNProbe.combine(clashType: unread, daemon: seen(state: .disconnected)).daemonVPN?.state, .disconnected)
        XCTAssertEqual(DaemonVPNProbe.combine(clashType: unread, daemon: seen(state: nil)).status, .noInterface)
        XCTAssertNotNil(DaemonVPNProbe.combine(clashType: unread, daemon: seen(state: nil)).daemonVPN)
        // The one to ask is the first of this kind that discovery recognised.
        XCTAssertNil(DaemonVPNProbe.client(among: ClientCatalog.all.filter { $0.daemon == nil }))
        XCTAssertEqual(DaemonVPNProbe.client(among: ClientCatalog.all)?.id, "mullvad")
        XCTAssertEqual(DaemonVPNProbe.reads, [.status, .splitTunnel, .lockdown], "a read never connects")
    }

    // MARK: Advice

    func testAdviceIsPutIntoThisClientsTerms() {
        let connected = seen(state: .connected)
        let down = seen(state: .disconnected)
        XCTAssertEqual(DaemonVPNProbe.adapt([.connectVPN, .turnOnTUN, .switchClientToGlobal], for: down), [.connectDaemonVPN])
        XCTAssertEqual(DaemonVPNProbe.adapt([.turnOnTUN], for: seen(state: .connecting)), [])
        XCTAssertEqual(DaemonVPNProbe.adapt([.turnOnTUN], for: seen(state: .disconnecting)), [])
        XCTAssertEqual(DaemonVPNProbe.adapt([.turnOnTUN], for: seen(state: .error)), [.openDaemonVPN], "it blocks: open it")
        var stuck = seen(state: .connecting)
        stuck.stuck = true
        XCTAssertEqual(DaemonVPNProbe.adapt([.turnOnTUN], for: stuck), [.openDaemonVPN], "on its way for too long")
        XCTAssertEqual(DaemonVPNProbe.adapt([.connectVPN, .turnOnTUN], for: seen(state: .error)), [.openDaemonVPN], "once")
        XCTAssertEqual(DaemonVPNProbe.adapt([.turnOnTUN], for: seen(state: nil)), [.connectDaemonVPN])
        XCTAssertEqual(DaemonVPNProbe.adapt([.enableFakeIP], for: connected), [.useDaemonVPNDNS])
        XCTAssertEqual(DaemonVPNProbe.adapt([.routeDNSThroughVPN, .enableFakeIP], for: connected), [.useDaemonVPNDNS])
        XCTAssertEqual(DaemonVPNProbe.adapt([.routeIPv6ThroughVPN], for: connected), [.enableDaemonVPNIPv6])
        let excluded = seen(state: .connected, excluded: ["com.apple.Safari"])
        XCTAssertEqual(DaemonVPNProbe.adapt([.switchClientToGlobal], for: excluded), [.includeInTunnel(["com.apple.Safari"])])
        XCTAssertEqual(DaemonVPNProbe.adapt([], for: excluded), [.includeInTunnel(["com.apple.Safari"])], "before the helper's lock says so")
        // The rest is passed on, in its order.
        let rest: [Advice] = [.enableHelperInLoginItems, .pinOneNode, .chooseAnotherNode, .exitNotTaken, .followAgain,
                              .turnOffLocationServices, .stopZoneChanges, .reinstall]
        XCTAssertEqual(DaemonVPNProbe.adapt(rest, for: connected), rest)
    }

    /// Every lock reason, alone and all together, with every reading of the client: nothing the
    /// user is told to do needs a TUN switch, a global mode, fake-IP or a DNS server set by hand.
    func testNoLockReasonGivesAdviceThatCannotBeFollowedWithThisClient() {
        var readings: [DaemonVPNObservation] = [seen(state: nil), seen(state: .connected, carries: nil),
                                                seen(state: .connected, carries: false),
                                                seen(state: .connected, excluded: ["com.apple.Safari"]), seen(state: .connected, excluded: nil)]
        readings += DaemonVPNState.allCases.map { seen(state: $0) }
        var stuck = seen(state: .disconnecting)
        stuck.stuck = true
        readings.append(stuck)
        let exits: [ExitFollowStatus] = [.unconfirmed, .unstable, .stoppedFollowing, .failed(.noAgreement), .failed(.unreachable),
                                         .failed(.exitMoved)]
        var checked = 0
        for reading in readings {
            let client = DaemonVPNProbe.combine(clashType: ClientObservation(running: ["mullvad"], status: .noInterface), daemon: reading)
            for reasons in LockReason.allCases.map({ [$0] }) + [LockReason.allCases] {
                for fakeIP in [nil, false, true] as [Bool?] {
                    for exit in exits {
                        var record = HelperRecord()
                        record.acceptedZone = "Asia/Tokyo"
                        let helper = HelperStatus(record: record, lock: LockState(frozen: true, reasons: reasons, since: 0),
                                                  exit: .unconfirmed, fixes: [:], cannotHide: [])
                        let snapshot = ProtectionSnapshot(helper: helper, client: client, exit: exit, dnsFakeIP: fakeIP, helperSilentFor: nil,
                                                          exitNotTaken: true, exitKeepsMoving: true)
                        for item in snapshot.whatToDo where never.contains(item) {
                            XCTFail("\(reasons.map(\.rawValue)) with \(reading): \(item)")
                        }
                        checked += 1
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 1000)
        // The same reasons with a Clash-type client give what they gave: the terms are this kind's only.
        let clash = ClientObservation(running: ["clash-verge-rev"],
                                      status: .read(ClientState(mode: .rule, tunEnabled: false, globalNode: "a"), core: .mihomo,
                                                    clientID: "clash-verge-rev", source: .socket))
        var record = HelperRecord()
        record.acceptedZone = "Asia/Tokyo"
        let helper = HelperStatus(record: record, lock: LockState(frozen: true, reasons: [.clientNotGlobal, .clientTunOff, .dnsUnknown],
                                                                  since: 0), exit: .unconfirmed, fixes: [:], cannotHide: [])
        let snapshot = ProtectionSnapshot(helper: helper, client: clash, exit: .unconfirmed, dnsFakeIP: false, helperSilentFor: nil)
        XCTAssertEqual(snapshot.whatToDo, [.turnOnTUN, .switchClientToGlobal])
    }

    // MARK: The exit check's evidence

    func testTheDaemonsExitIsEvidenceOnlyWhenItIsTheAddressTheEchoSaw() {
        func evidence(reported: String?) -> ExitProposalSubmission.Evidence? {
            let sim = DaemonVPNSim { $0.reportedExit = reported }
            sim.advance(60)
            return sim.submissions.first?.evidence
        }
        XCTAssertEqual(evidence(reported: "203.0.113.9"), .daemonExit)
        XCTAssertEqual(evidence(reported: "203.0.113.10"), .unverified, "another address is no evidence, and never 'direct'")
        XCTAssertEqual(evidence(reported: nil), .unverified)
        XCTAssertEqual(evidence(reported: "10.64.0.1"), .unverified, "a private address is not an exit")
    }
}

/// `AgentService` with a VPN that has its own daemon: whose word is asked for as evidence.
final class DaemonVPNServiceTests: XCTestCase {
    private var home: URL!
    private var store: Store!
    private var host: FakeAgentHost!

    override func setUp() {
        super.setUp()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-daemon-vpn-\(UUID().uuidString)", isDirectory: true)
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

    private func run(_ seconds: Double) {
        let service = AgentService(store: store, host: host, catalog: ExitFollowSim.catalog, version: "0.4.0", language: .en,
                                   startedByLaunchd: true, seed: 3)
        service.start()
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

    private var submitted: [ExitProposalSubmission] {
        host.sent.compactMap { if case .submitExit(let submission) = $0 { return submission } else { return nil } }
    }

    func testTheDaemonIsAskedForItsExitInPlaceOfAListOfConnections() {
        host.observation = DaemonVPNSim().observation
        host.exitAddress = "203.0.113.9"
        host.daemonExit = IPAddress("203.0.113.9")
        run(60)
        XCTAssertFalse(host.daemonExitReads.isEmpty)
        XCTAssertEqual(Set(host.daemonExitReads), ["mullvad"])
        XCTAssertEqual(host.connectionReads, 0, "this kind lists no connections")
        XCTAssertEqual(submitted.first?.evidence, .daemonExit)
    }

    func testAnotherAddressFromTheDaemonIsNoEvidence() {
        host.observation = DaemonVPNSim().observation
        host.exitAddress = "203.0.113.9"
        host.daemonExit = IPAddress("203.0.113.77")
        run(60)
        XCTAssertFalse(host.daemonExitReads.isEmpty)
        XCTAssertEqual(submitted.first?.evidence, .unverified)
    }

    func testAClashTypeClientIsAskedForItsConnectionsAsBefore() {
        run(60)
        XCTAssertGreaterThan(host.connectionReads, 0)
        XCTAssertEqual(host.daemonExitReads, [])
    }
}

import XCTest
@testable import ZCCore

/// The helper's lock loop (WP2): how the agent's report, the environment as root reads it, power,
/// the session and the zone link come together into one decision.
final class HelperLoopTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let tokyo = "Asia/Tokyo"
    private let tokyoLink = "/var/db/timezone/zoneinfo/Asia/Tokyo"
    private let submission = ExitProposalSubmission(ip: IPAddress("203.0.113.5")!, zone: "Asia/Tokyo", evidence: .throughNode)

    private var record: HelperRecord {
        var record = HelperRecord()
        record.ownerUID = 501
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/America/Los_Angeles", at: t0 - 1000)
        record.acceptedZone = tokyo
        return record
    }

    private var clear: HelperEnvironment {
        HelperEnvironment(conditions: [], dnsPaths: [.tunnel], automaticZone: false, uplinkHasIPv4: true, globalIPv6OutsideTunnel: false)
    }

    /// The system's DNS servers in these tests, as the agent's probe ran under them and as the
    /// helper reads them, unless a test says otherwise.
    private let servers = ["127.0.0.1"]

    private func report(_ exit: ExitState = .confirmed("Asia/Tokyo"), epoch: Int = 7, mode: ClientMode = .global, tun: Bool? = true,
                        fakeIP: Bool? = true, probedUnder: [String]?? = .none, location: Bool? = false) -> AgentReport {
        AgentReport(version: "0.3.0", exit: exit,
                    client: ClientSummary(status: .read, mode: mode, tunEnabled: tun, nodeEpoch: epoch),
                    dnsFakeIP: fakeIP, locationServicesEnabled: location,
                    dnsServersDigest: fakeIP == nil ? nil : (probedUnder ?? servers).map { DNSProbe.digest(servers: $0) })
    }

    /// A Mac where everything is in order: the exit confirmed and accepted, the link holding it.
    private func input(report: AgentReport? = nil, reportAt: Double? = 100, mono: Double = 101, previous: LockState? = nil,
                       environment: HelperEnvironment?? = .none, link: String? = nil, power: HelperPower = .awake,
                       session: HelperSessionState = HelperSessionState(), transition: Bool = false, written: ZoneID? = "Asia/Tokyo",
                       record: HelperRecord? = nil, resolver: Bool? = nil, dnsServers: [String]?? = .none, locationFile: Bool? = nil,
                       lastChange: Timestamp? = nil, now: Timestamp? = nil) -> HelperLoopInput {
        let report = report ?? self.report()
        var guardState = NodeEpochGuard()
        guardState.observe(report)
        return HelperLoopInput(record: record ?? self.record, previous: previous ?? LockState(frozen: false, since: t0 - 100),
                               report: report, reportAt: reportAt, nodeGuard: guardState, lastSubmission: submission,
                               lastVerdict: .accept(tokyo), environment: environment ?? clear, resolverOwnerIsClient: resolver,
                               linkText: link ?? tokyoLink, locationServicesFile: locationFile, agentRegistered: true, power: power,
                               transition: transition, session: session, lastChange: lastChange, writtenZone: written, now: now ?? t0,
                               mono: mono, dnsServers: dnsServers ?? servers)
    }

    func testAConfirmedAcceptedExitWithTheZoneInPlaceIsNotFrozen() {
        let outcome = HelperLoop.decide(input())
        XCTAssertEqual(outcome.exit, .confirmed(tokyo))
        XCTAssertEqual(outcome.basis, .verdict)
        XCTAssertFalse(outcome.lock.frozen)
        XCTAssertNil(outcome.zoneAction)
        XCTAssertEqual(outcome.pair?.nodeEpoch, 7)
    }

    // MARK: The node

    func testANewNodeReportedAsConfirmedIsUnconfirmedUntilTheAgentChecksAgain() {
        var nodes = NodeEpochGuard()
        nodes.observe(report(epoch: 7))
        XCTAssertEqual(nodes.exit(of: report(epoch: 7)), .confirmed(tokyo))
        // The node moved on, and the report still says confirmed: not believed.
        nodes.observe(report(epoch: 8))
        XCTAssertTrue(nodes.awaitingRecheck)
        XCTAssertEqual(nodes.exit(of: report(epoch: 8)), .unconfirmed)
        nodes.observe(report(epoch: 8))
        XCTAssertEqual(nodes.exit(of: report(epoch: 8)), .unconfirmed, "a confirmed report again is still not the agent's fresh word")
        // The agent unconfirms: it has seen the change; what it confirms next counts.
        nodes.observe(report(.unconfirmed, epoch: 8))
        XCTAssertFalse(nodes.awaitingRecheck)
        nodes.observe(report(epoch: 8))
        XCTAssertEqual(nodes.exit(of: report(epoch: 8)), .confirmed(tokyo))
    }

    func testAnAgentThatUnconfirmsWithTheNewNodeIsTakenAsItIs() {
        var nodes = NodeEpochGuard()
        nodes.observe(report(epoch: 7))
        nodes.observe(report(.unconfirmed, epoch: 9))
        XCTAssertFalse(nodes.awaitingRecheck)
        XCTAssertEqual(nodes.exit(of: report(.unconfirmed, epoch: 9)), .unconfirmed)
    }

    func testANodeOfAClientThatWasNotReadMovesNothing() {
        var nodes = NodeEpochGuard()
        nodes.observe(report(epoch: 7))
        nodes.observe(AgentReport(version: "0.3.0", exit: .confirmed(tokyo), client: ClientSummary(status: .locked, nodeEpoch: 99)))
        XCTAssertFalse(nodes.awaitingRecheck)
        XCTAssertEqual(nodes.epoch, 7)
    }

    func testTheLoopFreezesOnANodeChangeTheAgentDidNotNotice() {
        var nodes = NodeEpochGuard()
        nodes.observe(report(epoch: 7))
        let moved = report(epoch: 8)
        nodes.observe(moved)
        var loop = input(report: moved)
        loop.nodeGuard = nodes
        let outcome = HelperLoop.decide(loop)
        XCTAssertEqual(outcome.exit, .unconfirmed)
        XCTAssertTrue(outcome.lock.frozen)
        XCTAssertTrue(outcome.lock.reasons.contains(.exitUnconfirmed))
    }

    // MARK: Wake

    func testAfterAWakeOnlyAReportFromAfterTheWakeEndsIt() {
        // The last report came before the sleep: it says nothing about where the Mac woke up.
        let stale = HelperLoop.decide(input(reportAt: 100, mono: 105, power: .woke(at: 103)))
        XCTAssertEqual(stale.power, .woke(at: 103))
        XCTAssertTrue(stale.lock.frozen)
        XCTAssertTrue(stale.lock.reasons.contains(.wakeUnverified))
        // A confirmed exit from a report sent after the wake ends it.
        let fresh = HelperLoop.decide(input(reportAt: 104, mono: 105, power: .woke(at: 103)))
        XCTAssertEqual(fresh.power, .awake)
        XCTAssertFalse(fresh.lock.reasons.contains(.wakeUnverified))
        // An unconfirmed one does not.
        let checking = HelperLoop.decide(input(report: report(.unconfirmed), reportAt: 104, mono: 105, power: .woke(at: 103)))
        XCTAssertEqual(checking.power, .woke(at: 103))
    }

    func testGoingToSleepFreezes() {
        let outcome = HelperLoop.decide(input(power: .goingToSleep))
        XCTAssertTrue(outcome.lock.frozen)
        XCTAssertEqual(outcome.lock.reasons, [.sleeping])
    }

    // MARK: The session

    func testWhileTheSessionEndsNothingIsFrozenAndSilenceDoesNotCount() {
        var session = HelperSessionState()
        session.ending(at: 100)
        // The agent quit (its last report is old) and the VPN went with it: still not frozen.
        let outcome = HelperLoop.decide(input(reportAt: 50, mono: 160, environment: .some(.unknown), session: session))
        XCTAssertFalse(outcome.lock.frozen)
        XCTAssertNil(outcome.zoneAction)
        // Three minutes on, the lock applies again.
        let later = HelperLoop.decide(input(reportAt: 50, mono: 100 + HelperSessionState.limit, environment: .some(.unknown), session: session))
        XCTAssertTrue(later.lock.frozen)
        XCTAssertTrue(later.lock.reasons.contains(.agentSilent))
    }

    func testTheSessionEndsUntilItResumesOrTheClockGoesBack() {
        var session = HelperSessionState()
        XCTAssertFalse(session.isEnding(at: 10))
        session.ending(at: 100)
        XCTAssertTrue(session.isEnding(at: 100))
        XCTAssertTrue(session.isEnding(at: 279))
        XCTAssertFalse(session.isEnding(at: 280))
        XCTAssertFalse(session.isEnding(at: 99), "a clock that goes back ends it")
        XCTAssertFalse(session.isEnding(at: .nan))
        session.resumed()
        XCTAssertFalse(session.isEnding(at: 150))
    }

    // MARK: Facts

    func testWithoutAnEnvironmentReadingEverythingIsUnknownAndFrozen() {
        let outcome = HelperLoop.decide(input(environment: .some(nil)))
        XCTAssertTrue(outcome.lock.frozen)
        XCTAssertTrue(outcome.lock.reasons.contains(.routeUnknown))
        XCTAssertTrue(outcome.lock.reasons.contains(.dnsUnknown))
        XCTAssertTrue(outcome.lock.reasons.contains(.ipv6Unknown))
    }

    func testTheDNSServerOnThisMacCountsAsTheClientsWhenItGivesFakeIPAnswers() {
        let local = HelperEnvironment(conditions: [.dnsUnknown], dnsPaths: [.local], automaticZone: false, uplinkHasIPv4: true,
                                      globalIPv6OutsideTunnel: false)
        XCTAssertFalse(HelperLoop.decide(input(environment: local, resolver: true)).lock.frozen)
        // Fake-IP answers settle it, whoever listens on port 53: the root core of ClashX Meta in the
        // owner's home folder, or a forwarder in front of the client (field review VC-1, LOCK-1).
        XCTAssertFalse(HelperLoop.decide(input(environment: local, resolver: false)).lock.frozen)
        XCTAssertFalse(HelperLoop.decide(input(environment: local, resolver: nil)).lock.frozen)
        // Real answers: that resolver looks names up itself.
        XCTAssertTrue(HelperLoop.decide(input(report: report(fakeIP: false), environment: local, resolver: true)).lock.frozen)
        // No probe yet: frozen until it answers.
        XCTAssertTrue(HelperLoop.decide(input(report: report(fakeIP: nil), environment: local, resolver: true)).lock.frozen)
        XCTAssertTrue(HelperLoop.decide(input(report: report(fakeIP: nil), environment: local, resolver: false)).lock.frozen)
        XCTAssertEqual(HelperLoop.resolverIsClient(owner: true, fakeIP: true), true)
        XCTAssertEqual(HelperLoop.resolverIsClient(owner: false, fakeIP: true), true)
        XCTAssertEqual(HelperLoop.resolverIsClient(owner: nil, fakeIP: true), true)
        XCTAssertEqual(HelperLoop.resolverIsClient(owner: false, fakeIP: nil), false)
        XCTAssertEqual(HelperLoop.resolverIsClient(owner: nil, fakeIP: false), false)
        XCTAssertEqual(HelperLoop.resolverIsClient(owner: true, fakeIP: false), false)
        XCTAssertNil(HelperLoop.resolverIsClient(owner: true, fakeIP: nil))
        XCTAssertNil(HelperLoop.resolverIsClient(owner: nil, fakeIP: nil))
        // A resolver on this Mac next to one outside the tunnel still leaks, fake answers or not.
        let mixed = HelperEnvironment(conditions: [.dnsUnknown, .dnsOutsideTunnel], dnsPaths: [.local, .physical], automaticZone: false,
                                      uplinkHasIPv4: true, globalIPv6OutsideTunnel: false)
        XCTAssertTrue(HelperLoop.decide(input(environment: mixed, resolver: true)).lock.frozen)
    }

    private var localDNS: HelperEnvironment {
        HelperEnvironment(conditions: [.dnsUnknown], dnsPaths: [.local], automaticZone: false, uplinkHasIPv4: true,
                          globalIPv6OutsideTunnel: false)
    }

    /// The agent's last report can be from before a change of the network the helper has already
    /// read (review LOCK-1): the system DNS was the tunnel's, answered with fake addresses, and is a
    /// plain forwarder on this Mac now. That word is one on the DNS before the change. It must not
    /// make the new server the client's, least of all against root's own "not the client's code".
    func testAFakeIPWordProbedUnderOtherDNSServersIsNoWordOnTheServersNow() {
        let before = report(probedUnder: ["198.18.0.2"])
        for owner in [false, nil, true] as [Bool?] {
            let outcome = HelperLoop.decide(input(report: before, reportAt: 100, mono: 103, environment: localDNS, resolver: owner,
                                                  dnsServers: ["127.0.0.1"], lastChange: t0 - 1))
            XCTAssertTrue(outcome.lock.frozen, "owner \(String(describing: owner)): frozen until the agent has probed the DNS in effect")
            XCTAssertTrue(outcome.lock.reasons.contains(.dnsUnknown))
            XCTAssertNotEqual(outcome.inputs.localResolverIsClient, true)
        }
        // Root's "not the client's code" is a no again once the fake-IP word is not about this DNS.
        XCTAssertEqual(HelperLoop.decide(input(report: before, environment: localDNS, resolver: false)).inputs.localResolverIsClient, false)
        // The agent probed the DNS in effect now: its word counts, whoever listens on port 53.
        let after = report(probedUnder: ["127.0.0.1"])
        for owner in [false, nil, true] as [Bool?] {
            XCTAssertFalse(HelperLoop.decide(input(report: after, environment: localDNS, resolver: owner, dnsServers: ["127.0.0.1"])).lock.frozen)
        }
        // And a "not fake-IP" probed under the servers now is a no.
        XCTAssertEqual(HelperLoop.decide(input(report: report(fakeIP: false), environment: localDNS, resolver: true)).inputs.localResolverIsClient,
                       false)
    }

    func testTheFakeIPWordCountsOnlyWithTheServersItWasProbedUnder() {
        let word = report(probedUnder: ["127.0.0.1", "198.18.0.2"])
        XCTAssertEqual(HelperLoop.probedFakeIP(report: word, dnsServers: ["127.0.0.1", "198.18.0.2"]), true)
        // Other servers, fewer, more, or the same in another order (the order they are asked in).
        for now in [["127.0.0.1"], ["198.18.0.2", "127.0.0.1"], ["127.0.0.1", "198.18.0.2", "192.0.2.53"], ["127.0.0.2", "198.18.0.2"], []] {
            XCTAssertNil(HelperLoop.probedFakeIP(report: word, dnsServers: now), "\(now.count) servers")
        }
        // The helper has not read the servers yet: no word.
        XCTAssertNil(HelperLoop.probedFakeIP(report: word, dnsServers: nil))
        XCTAssertTrue(HelperLoop.decide(input(environment: localDNS, resolver: true, dnsServers: .some(nil))).lock.frozen)
        // A report that does not say what it was probed under (an agent from before 0.3.1): no word.
        let old = report(probedUnder: .some(nil))
        XCTAssertNil(old.dnsServersDigest)
        XCTAssertNil(HelperLoop.probedFakeIP(report: old, dnsServers: ["127.0.0.1"]))
        XCTAssertTrue(HelperLoop.decide(input(report: old, environment: localDNS, resolver: true)).lock.frozen)
        // A "not fake-IP" from other servers is no word either; no probe, no report: none.
        XCTAssertNil(HelperLoop.probedFakeIP(report: report(fakeIP: false, probedUnder: ["198.18.0.2"]), dnsServers: ["127.0.0.1"]))
        XCTAssertEqual(HelperLoop.probedFakeIP(report: report(fakeIP: false), dnsServers: servers), false)
        XCTAssertNil(HelperLoop.probedFakeIP(report: report(fakeIP: nil), dnsServers: servers))
        XCTAssertNil(HelperLoop.probedFakeIP(report: nil, dnsServers: servers))
        // No DNS server at all is a list like any other.
        XCTAssertEqual(HelperLoop.probedFakeIP(report: report(probedUnder: []), dnsServers: []), true)
    }

    /// Where DNS does not go to a server on this Mac, the word is not asked for: a report probed
    /// under other servers freezes nothing by itself.
    func testAStaleFakeIPWordFreezesNothingWhereDNSGoesThroughTheTunnel() {
        let outcome = HelperLoop.decide(input(report: report(probedUnder: ["192.0.2.53"]), dnsServers: ["198.18.0.2"]))
        XCTAssertFalse(outcome.lock.frozen)
    }

    func testLocationServicesAreTakenFromTheAgentsReadingFirst() {
        // The agent reads them off (the effect); the file still says on.
        XCTAssertFalse(HelperLoop.decide(input(report: report(location: false), locationFile: true)).lock.frozen)
        // No reading from the agent: the helper's own read of locationd's preferences.
        let fromFile = HelperLoop.decide(input(report: report(location: nil), locationFile: true))
        XCTAssertTrue(fromFile.lock.reasons.contains(.locationServicesOn))
        let unknown = HelperLoop.decide(input(report: report(location: nil), locationFile: nil))
        XCTAssertTrue(unknown.lock.reasons.contains(.locationServicesUnreadable))
    }

    func testTheClientSummaryGivesTheLockTheSameReasonsAsTheClientsOwnAnswer() {
        let rule = HelperLoop.decide(input(report: report(mode: .rule)))
        XCTAssertTrue(rule.lock.reasons.contains(.clientNotGlobal))
        let tunOff = HelperLoop.decide(input(report: report(tun: false)))
        XCTAssertTrue(tunOff.lock.reasons.contains(.clientTunOff))
        for status in [ClientSummary.Status.noInterface, .locked, .conflicting] {
            let observation = ClientObservation(summary: ClientSummary(status: status, nodeEpoch: 1))
            XCTAssertEqual(LockPolicy.reasons(lockInputs(client: observation), limits: LockLimits()).filter { $0.kind == .client }, [])
        }
        let direct = ClientObservation(summary: ClientSummary(status: .read, mode: .global, tunEnabled: true, globalEndsDirect: true,
                                                              nodeEpoch: 1))
        XCTAssertEqual(LockPolicy.reasons(lockInputs(client: direct), limits: LockLimits()).filter { $0.kind == .client },
                       [.clientNotGlobal])
    }

    private func lockInputs(client: ClientObservation) -> LockInputs {
        LockInputs(conditions: [], dnsPaths: [], localResolverIsClient: nil, client: client, exit: .confirmed(tokyo), systemZone: tokyo,
                   acceptedZone: tokyo, automaticZone: false, locationServices: false, agentHeartbeatAge: 1, agentRegistered: true,
                   power: .awake, transition: false, enabled: true, now: t0)
    }

    func testAnOldReportIsAnAgentThatIsSilent() {
        let outcome = HelperLoop.decide(input(reportAt: 100, mono: 100 + LockLimits.defaultHeartbeat + 1))
        XCTAssertTrue(outcome.lock.reasons.contains(.agentSilent))
        var noReport = input()
        noReport.report = nil
        noReport.reportAt = nil
        let none = HelperLoop.decide(noReport)
        XCTAssertTrue(none.lock.reasons.contains(.agentSilent))
        XCTAssertEqual(none.exit, .unconfirmed)
    }

    // MARK: The zone

    func testTheHelpersOwnChangeIsAPlainWrite() {
        // Accepted and not written since the start: the link still holds another zone.
        let outcome = HelperLoop.decide(input(link: "/var/db/timezone/zoneinfo/America/Los_Angeles", written: nil))
        XCTAssertEqual(outcome.zoneAction, .write(tokyo))
        XCTAssertEqual(outcome.guardDecision, .ok)
        XCTAssertTrue(outcome.lock.reasons.contains(.zoneMismatch))
        // Another zone was written before this one was accepted: also the helper's own change.
        XCTAssertEqual(HelperLoop.decide(input(link: "/var/db/timezone/zoneinfo/Europe/Berlin", written: "Europe/Berlin")).zoneAction,
                       .write(tokyo))
    }

    func testAForeignChangeIsPutBackTwiceThenTheAlarm() {
        let berlin = "/var/db/timezone/zoneinfo/Europe/Berlin"
        var record = self.record
        XCTAssertEqual(HelperLoop.decide(input(link: berlin, record: record)).zoneAction, .guardRewrite(tokyo))
        record.zoneGuardRewrites = ZoneGuard.recordRewrite(at: t0 - 60, history: [])
        XCTAssertEqual(HelperLoop.decide(input(link: berlin, record: record)).zoneAction, .guardRewrite(tokyo))
        record.zoneGuardRewrites = ZoneGuard.recordRewrite(at: t0 - 30, history: record.zoneGuardRewrites)
        let alarm = HelperLoop.decide(input(link: berlin, record: record))
        XCTAssertNil(alarm.zoneAction)
        XCTAssertEqual(alarm.guardDecision, .alarm)
        XCTAssertTrue(alarm.lock.frozen, "the zone is not the accepted one: the apps stay frozen")
    }

    func testNothingIsWrittenWhileOffDuringAWriteWhileTheSessionEndsOrWhenTheLinkHoldsTheZone() {
        let berlin = "/var/db/timezone/zoneinfo/Europe/Berlin"
        var off = record
        off.enabled = false
        XCTAssertNil(HelperLoop.decide(input(link: berlin, written: nil, record: off)).zoneAction)
        XCTAssertNil(HelperLoop.decide(input(link: berlin, transition: true, written: nil)).zoneAction)
        var session = HelperSessionState()
        session.ending(at: 100)
        XCTAssertNil(HelperLoop.decide(input(link: berlin, session: session, written: nil)).zoneAction)
        // The accepted zone under another of its names: no write, which would only give the link a
        // new change time.
        var calcutta = record
        calcutta.acceptedZone = "Asia/Kolkata"
        XCTAssertNil(HelperLoop.decide(input(link: "/var/db/timezone/zoneinfo/Asia/Calcutta", written: nil, record: calcutta)).zoneAction)
        var none = record
        none.acceptedZone = nil
        XCTAssertNil(HelperLoop.decide(input(link: berlin, written: nil, record: none)).zoneAction)
    }

    func testAnUnreadableLinkIsNoLinkToTheZone() {
        var loop = input(written: tokyo)
        loop.linkText = nil
        let outcome = HelperLoop.decide(loop)
        XCTAssertEqual(outcome.zoneAction, .guardRewrite(tokyo))
        XCTAssertTrue(outcome.lock.reasons.contains(.zoneMismatch))
    }

    func testDuringAWriteTheReasonIsTheChange() {
        let outcome = HelperLoop.decide(input(link: "/var/db/timezone/zoneinfo/America/Los_Angeles", transition: true, written: nil))
        XCTAssertTrue(outcome.lock.reasons.contains(.zoneChanging))
        XCTAssertFalse(outcome.lock.reasons.contains(.zoneMismatch))
    }

    func testAThawWaitsForTheDelay() {
        let frozen = LockState(frozen: true, reasons: [.exitUnconfirmed], since: t0 - 10)
        let first = HelperLoop.decide(input(previous: frozen, now: t0))
        XCTAssertTrue(first.lock.frozen)
        XCTAssertEqual(first.lock.clearSince, t0)
        let second = HelperLoop.decide(input(mono: 102, previous: first.lock, now: t0 + LockLimits.defaultThawAfter))
        XCTAssertFalse(second.lock.frozen)
    }

    func testTheOutcomeDescriptionNamesNoZone() {
        let outcome = HelperLoop.decide(input(link: "/var/db/timezone/zoneinfo/America/Los_Angeles", written: nil))
        let text = "\(outcome)" + String(describing: outcome.zoneAction!)
        XCTAssertFalse(text.contains("Tokyo"))
        XCTAssertFalse(text.contains("Los_Angeles"))
    }
}

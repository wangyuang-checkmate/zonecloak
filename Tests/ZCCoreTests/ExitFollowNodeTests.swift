import XCTest
@testable import ZCCore

/// A switch of the client's node (`.nodeChanged`, spec v2 §2.3): the agent reads the client every
/// two seconds and tells exit following when the node at the end of GLOBAL changed. The exit may be
/// another one from that moment: nothing is vouched for until a check has measured it again, and
/// that check starts at once, without the settle delay a change of the network gets, since the
/// local path did not change.
final class ExitFollowNodeTests: XCTestCase {

    private let tokyo = "Asia/Tokyo"
    private let london = "Europe/London"
    private let secondExit = "198.51.100.23"

    /// A machine that has located its first exit (203.0.113.7, Tokyo) and proposed it, twenty
    /// seconds later. The record starts afresh after that.
    private func runningSim() -> ExitFollowSim {
        let sim = ExitFollowSim()
        sim.send(.tick)
        sim.advance(20)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        sim.advance(20)
        sim.clear()
        return sim
    }

    private func move(_ sim: ExitFollowSim, to address: String, zone: String, country: String) {
        sim.exit = address
        for service in sim.zones.keys { sim.zones[service] = zone }
        sim.country = country
    }

    func testANodeChangeUnconfirmsAtOnceAndChecksWithoutTheSettleDelay() {
        let sim = runningSim()
        let changed = sim.now
        sim.send(.nodeChanged)
        // The protected apps freeze now, not when the check has an answer.
        XCTAssertEqual(sim.state.status, .unconfirmed)
        XCTAssertEqual(sim.statuses, [.unconfirmed])
        // The echo goes out in the same step: no ten quiet seconds as after a network change.
        XCTAssertEqual(sim.sent.map(\.at), [changed])
        XCTAssertEqual(sim.asked, ["icanhazip-v4"])
        sim.advance(5)
        // The new node leaves by the same address: the exit located before, confirmed again
        // without anybody being asked where it is.
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        XCTAssertEqual(sim.statuses, [.unconfirmed, .confirmed(tokyo)])
        XCTAssertEqual(sim.asked, ["icanhazip-v4"])
        XCTAssertTrue(sim.proposals.isEmpty)
    }

    func testANodeInTheSameRegionIsLocatedAndProposedSecondsAfterTheSwitch() throws {
        let sim = runningSim()
        let changed = sim.now
        move(sim, to: secondExit, zone: tokyo, country: "JP")
        sim.send(.nodeChanged)
        sim.advance(30)
        XCTAssertEqual(sim.statuses, [.unconfirmed, .confirmed(tokyo)])
        XCTAssertEqual(sim.asked, ["icanhazip-v4", "icanhazip-v4", "geojs", "ipinfo"])
        XCTAssertEqual(try XCTUnwrap(sim.sent.first).at, changed)
        // The helper hears of the new address: only it can tell whether it is the home network.
        XCTAssertEqual(sim.proposals.map(\.ip), [IPAddress(secondExit)])
        // From the switch to the proposal: the echo, the recheck and two lookups, seconds in all.
        let confirmed = try XCTUnwrap(sim.time(of: .confirmed(tokyo)))
        XCTAssertLessThan(confirmed - changed, 4)
    }

    /// The switch is measured at once, but a zone other than the one located minutes before is
    /// unstable until it is seen twice in a row: the node change does not set that rule aside (a
    /// group that picks its node by latency switches nodes too).
    func testANodeInAnotherRegionIsUnstableUntilTheNextCheckSeesItAgain() throws {
        let sim = runningSim()
        let changed = sim.now
        move(sim, to: secondExit, zone: london, country: "GB")
        sim.send(.nodeChanged)
        sim.advance(30)
        XCTAssertEqual(sim.statuses, [.unconfirmed, .unstable])
        XCTAssertEqual(try XCTUnwrap(sim.sent.first).at, changed)
        XCTAssertTrue(sim.proposals.isEmpty)
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .confirmed(london))
        XCTAssertEqual(sim.proposals.map(\.zone), [london])
    }

    func testANodeChangeAbandonsTheCheckUnderWayAndMeasuresAgain() {
        let sim = runningSim()
        move(sim, to: secondExit, zone: tokyo, country: "JP")
        sim.latency["geojs"] = 5
        sim.latency["ipinfo"] = 5
        sim.send(.manualCheck)
        while !sim.asked.contains("geojs") { sim.advance(0.5) }
        let changed = sim.now
        // The node changes while the services are asked about an address the old node gave.
        move(sim, to: "192.0.2.44", zone: tokyo, country: "JP")
        sim.send(.nodeChanged)
        XCTAssertFalse(sim.state.isChecking)
        XCTAssertEqual(sim.state.status, .unconfirmed)
        sim.advance(30)
        // The answers about the abandoned check were not taken: nothing was proposed for the
        // address the old node gave, and the next check (as soon as the five-second gap after
        // the abandoned one allows) measured the new node from the start.
        XCTAssertEqual(sim.proposals.map(\.ip), [IPAddress("192.0.2.44")])
        XCTAssertEqual(sim.checkStarts.last, changed + 5)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    func testANodeChangeRightAfterACheckWaitsOnlyForTheMinimumGap() {
        let sim = runningSim()
        sim.send(.manualCheck)
        sim.advance(1)
        XCTAssertEqual(sim.checkEnds.count, 1)
        let ended = sim.checkEnds[0]
        sim.clear()
        sim.send(.nodeChanged)
        XCTAssertEqual(sim.state.status, .unconfirmed)
        sim.advance(10)
        // Five seconds after the last check at the least, whatever asks for one: a client that
        // flaps between nodes does not make the machine hammer the echo services.
        XCTAssertEqual(sim.checkStarts, [ended + 5])
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    func testANodeChangeWhileTheNetworkSettlesWaitsForTheNetwork() {
        let sim = runningSim()
        let changed = sim.now
        sim.send(.networkChanged)
        sim.advance(2)
        sim.send(.nodeChanged)
        XCTAssertTrue(sim.sent.isEmpty, "what is measured while a tunnel comes up does not last")
        sim.advance(20)
        XCTAssertEqual(sim.checkStarts, [changed + 10])
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    func testANodeChangeWhileRequestsAreStoppedAsksNothing() {
        let sim = runningSim()
        sim.pathClear = false
        sim.send(.tick)
        sim.clear()
        sim.send(.nodeChanged)
        sim.advance(120)
        XCTAssertTrue(sim.sent.isEmpty)
        XCTAssertEqual(sim.state.status, .unconfirmed)
        // The path clears: the usual settle, and the node change is answered by that check.
        sim.pathClear = true
        sim.send(.tick)
        let cleared = sim.now
        sim.advance(30)
        XCTAssertEqual(sim.checkStarts, [cleared + 10])
    }

    func testANodeChangeDoesNotResumeFollowing() {
        let sim = runningSim()
        move(sim, to: secondExit, zone: london, country: "GB")
        sim.runCheck()
        sim.runCheck()
        move(sim, to: "192.0.2.44", zone: "America/New_York", country: "US")
        sim.runCheck()
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .stoppedFollowing)
        sim.clear()
        sim.send(.nodeChanged)
        sim.advance(600)
        // Only the user's manual check resumes following; a switch of node is no pardon.
        XCTAssertEqual(sim.state.status, .stoppedFollowing)
        XCTAssertTrue(sim.sent.isEmpty)
        XCTAssertTrue(sim.statuses.isEmpty)
    }

    func testANodeChangeIsPrintedWithoutTheNode() {
        XCTAssertEqual(String(describing: ExitFollowEvent.nodeChanged), "node changed")
        var dumped = ""
        dump(ExitFollowEvent.nodeChanged, to: &dumped)
        XCTAssertFalse(dumped.contains("Tokyo"))
    }

    /// Random histories with node changes among every other event: nothing is asked while
    /// requests are stopped, a node change always leaves the status unconfirmed (or stopped
    /// following) in its own step, and a check starts within the minimum gap of a node change
    /// unless the network is settling, requests are stopped or following has stopped.
    func testNodeChangesKeepTheGateAndAreAnsweredPromptlyWhateverElseHappens() {
        let clients: [ClientObservation?] = [nil, ExitFollowSim.observed(.global), ExitFollowSim.observed(.rule),
                                             ExitFollowSim.observed(.global, endsDirect: true)]
        var answered = 0
        for seed in ChaosRandom.spaced(20_261_202, 30) {
            var random = ChaosRandom(seed: seed)
            let sim = ExitFollowSim(seed: seed)
            // The last moment the machine was told to let the network settle: a change of the
            // network, a wake, or requests becoming allowed, as they do at the first step.
            func allowed() -> Bool { ExitFollow.requestsAllowed(pathClear: sim.pathClear, client: sim.client) }
            sim.send(.tick)
            var settleFrom = sim.now
            for _ in 0..<250 {
                switch random.below(10) {
                case 0, 1:
                    let before = allowed()
                    if random.chance(0.5) { sim.pathClear.toggle() } else { sim.client = random.pick(clients) }
                    sim.send(.tick)
                    if !before && allowed() { settleFrom = sim.now }
                case 2: sim.send(.networkChanged); settleFrom = sim.now
                case 3: sim.send(.woke); settleFrom = sim.now
                case 4: sim.exit = random.pick(["203.0.113.7", secondExit, "192.0.2.44"])
                case 5, 6:
                    let wasStopped = sim.state.status == .stoppedFollowing
                    let at = sim.now
                    // A check under way is abandoned: the one that answers the change starts after it.
                    let starts = sim.checkStarts.count
                    sim.send(.nodeChanged)
                    XCTAssertEqual(sim.state.status, wasStopped ? .stoppedFollowing : .unconfirmed, "seed \(seed)")
                    sim.advance(6)
                    if allowed(), !wasStopped, at - settleFrom >= 10 {
                        XCTAssertGreaterThan(sim.checkStarts.count, starts, "seed \(seed): no check within the gap of a node change")
                        answered += 1
                    }
                default: sim.advance(Double(random.below(200)))
                }
            }
            for step in sim.steps where !step.allowed {
                XCTAssertFalse(step.actions.contains { if case .request = $0 { return true } else { return false } },
                               "seed \(seed): a request while requests are stopped")
                XCTAssertFalse(step.checking, "seed \(seed)")
            }
        }
        XCTAssertGreaterThan(answered, 50, "the histories do reach prompt checks")
    }
}

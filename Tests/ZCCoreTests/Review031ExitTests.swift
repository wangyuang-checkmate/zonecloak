import XCTest
@testable import ZCCore

/// The 0.3.1 review's findings on exit following (LOCK-3, LOCK-4): the window says "choose
/// another node; Check Now asks them again", and that has to be true while services cool down; an
/// exit that moves at every check is told from one that moved once.
final class Review031ExitTests: XCTestCase {
    private let tokyo = "Asia/Tokyo"
    private let firstExit = "203.0.113.7"
    private let secondExit = "198.51.100.20"
    private let thirdExit = "192.0.2.44"
    private let fourthExit = "198.51.100.77"

    /// A busy, shared node: two of the three location services rate-limit it, so its exit cannot
    /// be located. The refusals are over once the test goes on.
    private func rateLimitedSim() -> ExitFollowSim {
        let sim = ExitFollowSim()
        for service in ["ipinfo", "ipwho"] { sim.replies[service] = .failure(.http(429)) }
        sim.send(.tick)
        sim.advance(60)
        XCTAssertEqual(sim.state.status, .failed(.noAgreement))
        XCTAssertEqual(Set(sim.state.persisted.cooldowns.keys), ["ipinfo", "ipwho"])
        sim.replies = [:]
        sim.clear()
        return sim
    }

    // MARK: - LOCK-3: another node, and Check Now

    /// What the window tells the user to do: another node, then Check Now.
    func testAnotherNodeAndCheckNowLocateTheExit() {
        let sim = rateLimitedSim()
        sim.exit = secondExit
        sim.send(.manualCheck)
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .confirmed(tokyo), "asked: \(sim.lookups)")
        XCTAssertEqual(sim.proposals.count, 1)
    }

    /// Check Now on its own asks the services again, once: "Check Now asks them again".
    func testCheckNowAsksServicesThatCoolDownWhenTheCheckCannotDoWithoutThem() {
        let sim = rateLimitedSim()
        sim.send(.manualCheck)
        sim.runCheck()
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo"])
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    /// Check Now is one attempt: a service that refuses again is left alone again, for the hour,
    /// and the checks the agent makes by itself do not ask it.
    func testCheckNowIsOneAttempt() {
        let sim = rateLimitedSim()
        for service in ["ipinfo", "ipwho"] { sim.replies[service] = .failure(.http(429)) }
        sim.send(.manualCheck)
        sim.runCheck()
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo", "ipwho"], "each asked once more")
        XCTAssertEqual(sim.state.status, .failed(.noAgreement))
        XCTAssertEqual(Set(sim.state.persisted.cooldowns.keys), ["ipinfo", "ipwho"])
        sim.clear()
        sim.advance(1800)
        XCTAssertFalse(sim.checkStarts.isEmpty)
        XCTAssertEqual(sim.lookups, [], "the same exit, nobody asking: the services are left alone")
    }

    /// A manual check asked for while a check is under way is answered by that check, which may
    /// then ask the services that cool down as well.
    func testCheckNowDuringACheckCountsForThatCheck() {
        let sim = rateLimitedSim()
        // The next check the agent makes by itself, up to its echo.
        for _ in 0..<2000 where !sim.state.isChecking { sim.advance(0.1) }
        XCTAssertTrue(sim.state.isChecking)
        sim.send(.manualCheck)
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .confirmed(tokyo), "asked: \(sim.lookups)")
    }

    /// The services refused the old exit, not this Mac: at a new exit address they are asked
    /// again without anybody pressing anything, when the check cannot locate it without them.
    func testANewExitAddressIsLocatedWithoutCheckNow() {
        let sim = rateLimitedSim()
        sim.exit = secondExit
        sim.runCheck()
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo"])
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    /// The same exit, and nobody asked: the services are left alone for the hour, as before.
    func testTheSameExitIsNotLookedUpAgainWhileItsServicesCoolDown() {
        let sim = rateLimitedSim()
        sim.advance(3000)
        XCTAssertGreaterThan(sim.checkStarts.count, 10)
        XCTAssertEqual(sim.lookups, [])
        XCTAssertEqual(sim.state.status, .failed(.noAgreement))
    }

    /// Back at the exit the services refused, they are still left alone.
    func testGoingBackToTheRefusedExitAsksNobody() {
        let sim = rateLimitedSim()
        sim.exit = secondExit
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        sim.clear()
        sim.exit = firstExit
        sim.runCheck()
        XCTAssertEqual(sim.lookups, [], "refused there less than an hour ago")
        XCTAssertEqual(sim.state.status, .failed(.noAgreement))
    }

    /// While two services can be asked, one that cools down is left alone at a new exit too:
    /// asking a service that refused is only for a check that cannot finish otherwise.
    func testAServiceThatCoolsDownIsNotAskedWhileTwoOthersCanBe() {
        let sim = ExitFollowSim()
        sim.replies["geojs"] = .failure(.http(429))
        sim.send(.tick)
        sim.advance(30)
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        sim.replies = [:]
        sim.clear()
        sim.exit = secondExit
        sim.runCheck()
        XCTAssertEqual(sim.lookups, ["ipinfo", "ipwho"])
        // Nor by Check Now.
        sim.clear()
        sim.exit = thirdExit
        sim.send(.manualCheck)
        sim.runCheck()
        XCTAssertEqual(sim.lookups, ["ipinfo", "ipwho"])
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    /// A service that refuses exit after exit refuses this Mac, whatever the exit: after three it
    /// is left alone until its hour is over (or the user asks).
    func testAServiceThatRefusesEveryExitIsLeftAloneAfterThree() {
        let sim = ExitFollowSim()
        for service in ["ipinfo", "ipwho"] { sim.replies[service] = .failure(.http(403)) }
        sim.send(.tick)
        sim.advance(60)
        XCTAssertEqual(sim.lookups, ["geojs", "ipinfo", "ipwho"])
        for (index, exit) in [secondExit, thirdExit].enumerated() {
            sim.clear()
            sim.exit = exit
            sim.runCheck()
            XCTAssertEqual(sim.lookups, ["geojs", "ipinfo", "ipwho"], "exit \(index + 2): asked once from there")
            XCTAssertEqual(sim.state.status, .failed(.noAgreement))
        }
        sim.clear()
        sim.exit = fourthExit
        sim.runCheck()
        XCTAssertEqual(sim.lookups, [], "three exits refused within the hour")
        XCTAssertEqual(sim.state.status, .failed(.noAgreement))
    }

    /// Services found cooling down in the file (an agent that started again) were refused at an
    /// exit nobody remembers, perhaps this one: only Check Now asks them.
    func testCoolDownsFromTheFileAreLiftedOnlyByCheckNow() {
        var persisted = ExitFollowPersisted()
        persisted.cooldowns = ["ipinfo": 1_800_000_000 + 3000, "ipwho": 1_800_000_000 + 3000]
        let sim = ExitFollowSim(persisted: persisted)
        sim.send(.tick)
        sim.advance(300)
        XCTAssertEqual(sim.lookups, [])
        XCTAssertEqual(sim.state.status, .failed(.noAgreement))
        sim.send(.manualCheck)
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    /// Every echo service refuses (a node they block): nothing can be measured through it. Check
    /// Now asks them again; the checks the agent makes by itself do not.
    func testCheckNowAsksEchoServicesThatCoolDown() {
        let sim = ExitFollowSim()
        let echoes = ["icanhazip-v4", "amazon", "akamai", "ipify", "cloudflare-v4-literal", "cloudflare-trace"]
        for service in echoes { sim.replies[service] = .failure(.http(403)) }
        sim.send(.tick)
        sim.advance(60)
        XCTAssertEqual(sim.state.status, .failed(.unreachable))
        sim.replies = [:]
        sim.clear()
        sim.advance(600)
        XCTAssertEqual(sim.asked, [], "left alone")
        XCTAssertEqual(sim.state.status, .failed(.unreachable))
        sim.send(.manualCheck)
        sim.runCheck()
        XCTAssertEqual(sim.asked.first, "icanhazip-v4")
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
    }

    // MARK: - LOCK-4: an exit that keeps moving

    /// A sim whose first echo endpoint sees the two addresses in turn, as under a group that
    /// sends each connection through another of two nodes.
    private func alternatingSim() -> ExitFollowSim {
        let sim = ExitFollowSim()
        sim.queued["icanhazip-v4"] = (0..<400).map { .body(($0 % 2 == 0 ? firstExit : secondExit) + "\n") }
        return sim
    }

    func testAnExitThatMovesCheckAfterCheckKeepsMoving() {
        let sim = alternatingSim()
        sim.send(.tick)
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .failed(.exitMoved))
        XCTAssertFalse(sim.state.keepsMoving, "once: it may have moved just then")
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .failed(.exitMoved))
        XCTAssertTrue(sim.state.keepsMoving)
        sim.advance(1800)
        XCTAssertTrue(sim.state.keepsMoving)
        XCTAssertEqual(sim.lookups, [], "and nobody was ever told an address that would not hold")
        // It holds still at last: located, and the word goes.
        sim.queued = [:]
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .confirmed(tokyo))
        XCTAssertFalse(sim.state.keepsMoving)
        // One move after that is one move.
        sim.queued["icanhazip-v4"] = [.body(thirdExit + "\n")]
        sim.runCheck()
        XCTAssertEqual(sim.state.status, .failed(.exitMoved))
        XCTAssertFalse(sim.state.keepsMoving)
    }

    /// Another node, another network, a wake: what the exit did before says nothing about the
    /// one there is now. The count starts again.
    func testTheMovesAreCountedAnewAfterAChangeOfNodeOrNetwork() {
        for event in [ExitFollowEvent.nodeChanged, .networkChanged, .woke] {
            let sim = alternatingSim()
            sim.send(.tick)
            sim.runCheck()
            sim.runCheck()
            XCTAssertTrue(sim.state.keepsMoving, "\(event)")
            sim.send(event)
            XCTAssertFalse(sim.state.keepsMoving, "\(event)")
            sim.runCheck()
            XCTAssertEqual(sim.state.status, .failed(.exitMoved), "\(event)")
            XCTAssertFalse(sim.state.keepsMoving, "\(event): the first move since")
            sim.runCheck()
            XCTAssertTrue(sim.state.keepsMoving, "\(event)")
        }
    }

    /// The exits the services refused are remembered in memory only: the file holds no address.
    func testNoAddressIsWrittenForTheCoolDowns() throws {
        let sim = rateLimitedSim()
        sim.exit = secondExit
        for service in ["ipinfo", "ipwho"] { sim.replies[service] = .failure(.http(429)) }
        sim.runCheck()
        sim.send(.manualCheck)
        sim.runCheck()
        XCTAssertFalse(sim.state.persisted.cooldowns.isEmpty)
        let json = String(decoding: try JSONEncoder().encode(sim.state.persisted), as: UTF8.self)
        for secret in ["203.0.", "198.51.", "192.0.", "Tokyo", "Asia"] { XCTAssertFalse(json.contains(secret), "\(secret) in \(json)") }
        XCTAssertFalse((sim.state as Any) is Encodable)
        for text in ["\(sim.state)", String(reflecting: sim.state)] {
            for secret in ["203.0.", "198.51."] { XCTAssertFalse(text.contains(secret), text) }
        }
    }
}

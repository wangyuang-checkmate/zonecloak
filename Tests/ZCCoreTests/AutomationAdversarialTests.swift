import XCTest
@testable import ZCCore

/// What an adversarial reading of "less to do by hand" (0.4.0) found, each as the input that
/// showed it.
final class AutomationAdversarialTests: XCTestCase {
    private typealias ID = NotificationPolicy.ID

    private func facts(_ headline: ProtectionHeadline, at now: Timestamp, front: Bool = false, enabled: Bool = true,
                       reasons: [LockReason] = [.noTunnel], advice: [Advice] = [.connectVPN]) -> NotificationFacts {
        NotificationFacts(headline: headline, reasons: reasons, advice: advice, clientName: nil, enabled: enabled, windowFrontmost: front,
                          language: .en, now: now)
    }

    // MARK: - Notifications

    /// A freeze is told while the apps are frozen, with its reason. During the thaw delay nothing
    /// is wrong any more (there is no reason to give), and a helper that is silent with nothing
    /// held says nothing about the apps: the ten seconds running out then is no moment to say
    /// "frozen".
    func testAFreezeIsToldOnlyWhileTheAppsAreFrozen() {
        for other in [ProtectionHeadline.thawing, .connecting, .helperSilent] {
            var state = NotificationState()
            XCTAssertNil(NotificationPolicy.step(&state, facts(.frozen, at: 100)))
            XCTAssertNil(NotificationPolicy.step(&state, facts(other, at: 104, reasons: [], advice: [])))
            XCTAssertNil(NotificationPolicy.step(&state, facts(other, at: 110, reasons: [], advice: [])), "\(other): told as frozen, with no reason")
            XCTAssertNil(NotificationPolicy.step(&state, facts(other, at: 200, reasons: [], advice: [])), "\(other)")
            // Frozen again: stopped since 100 without a break, told at once.
            XCTAssertEqual(NotificationPolicy.step(&state, facts(.frozen, at: 201))?.id, ID.frozen, "\(other)")
        }
        // "Running again" is said when they run, not while nobody knows.
        for other in [ProtectionHeadline.connecting, .helperSilent, .sessionEnding] {
            var held = NotificationState()
            _ = NotificationPolicy.step(&held, facts(.frozen, at: 0))
            _ = NotificationPolicy.step(&held, facts(.frozen, at: 10))
            _ = NotificationPolicy.step(&held, facts(.protected, at: 20))                        // running again: told
            _ = NotificationPolicy.step(&held, facts(.frozen, at: 600))
            XCTAssertEqual(NotificationPolicy.step(&held, facts(.frozen, at: 610))?.id, ID.frozen)
            XCTAssertNil(NotificationPolicy.step(&held, facts(.protected, at: 615)), "running again was told less than ten minutes ago")
            XCTAssertNil(NotificationPolicy.step(&held, facts(other, at: 700)), "\(other): not the moment to say they run")
            XCTAssertEqual(NotificationPolicy.step(&held, facts(.protected, at: 701))?.id, ID.running, "\(other)")
        }
    }

    /// `wake` is when to call `step` again although nothing changed. While what waits is held
    /// back by the facts (the switch, the session ending, a headline that is not the one to tell)
    /// no time lets it go: a wake at "now" would have the caller's timer fire without end.
    func testWakeNamesNoMomentWhileOnlyAChangeOfTheFactsHelps() {
        let held: [(String, (Timestamp) -> NotificationFacts)] = [
            ("switched off", { self.facts(.frozen, at: $0, enabled: false) }),
            ("the session ends", { self.facts(.sessionEnding, at: $0) }),
            ("thawing", { self.facts(.thawing, at: $0, reasons: [], advice: []) }),
            ("the helper is silent", { self.facts(.helperSilent, at: $0) }),
        ]
        for (name, facts) in held {
            var state = NotificationState()
            _ = NotificationPolicy.step(&state, self.facts(.frozen, at: 0))
            for now in [5.0, 10, 20, 21, 5_000] {
                XCTAssertNil(NotificationPolicy.step(&state, facts(now)), "\(name) at \(now)")
                if let wake = NotificationPolicy.wake(state, now: now) {
                    XCTAssertGreaterThan(wake, now, "\(name): a wake at once, after a step that had nothing to say")
                }
            }
        }
        // An event that happens while the window is in front leaves the freeze as it was, and
        // asks for no wake either.
        var state = NotificationState()
        _ = NotificationPolicy.step(&state, facts(.frozen, at: 0))
        XCTAssertNil(NotificationPolicy.step(&state, facts(.frozen, at: 30, front: true), event: .updateFailed))
        XCTAssertNil(NotificationPolicy.wake(state, now: 30))
        // What only time holds back still names its moment.
        var waiting = NotificationState()
        _ = NotificationPolicy.step(&waiting, facts(.frozen, at: 0))
        XCTAssertEqual(NotificationPolicy.wake(waiting, now: 3), 10)
    }

    /// A delivered notification that no longer holds is taken away even when nothing new is
    /// posted in its place: "the apps are frozen" must not stay in Notification Centre once they
    /// run again because the window happened to be in front then, or the switch went off.
    func testADeliveredNotificationThatNoLongerHoldsIsWithdrawn() {
        func told() -> NotificationState {
            var state = NotificationState()
            _ = NotificationPolicy.step(&state, facts(.frozen, at: 0))
            XCTAssertEqual(NotificationPolicy.step(&state, facts(.frozen, at: 10))?.id, ID.frozen)
            XCTAssertEqual(state.withdrawn, [])
            return state
        }
        // Running again, seen in the window: nothing is posted, the old word goes.
        var seen = told()
        XCTAssertNil(NotificationPolicy.step(&seen, facts(.protected, at: 20, front: true)))
        XCTAssertEqual(seen.withdrawn, [ID.frozen])
        XCTAssertNil(NotificationPolicy.step(&seen, facts(.protected, at: 21)))
        XCTAssertEqual(seen.withdrawn, [], "once")
        // Switched off, protection off, an emptied list.
        var off = told()
        XCTAssertNil(NotificationPolicy.step(&off, facts(.protected, at: 20, enabled: false)))
        XCTAssertEqual(off.withdrawn, [ID.frozen])
        for headline in [ProtectionHeadline.off, .nothingProtected, .notInstalled] {
            var state = told()
            XCTAssertNil(NotificationPolicy.step(&state, facts(headline, at: 20)))
            XCTAssertEqual(state.withdrawn, [ID.frozen], "\(headline)")
        }
        // Still frozen as far as anyone knows: it stays.
        for headline in [ProtectionHeadline.frozen, .thawing, .helperSilent, .connecting, .sessionEnding] {
            var state = told()
            XCTAssertNil(NotificationPolicy.step(&state, facts(headline, at: 20)))
            XCTAssertEqual(state.withdrawn, [], "\(headline)")
        }
        // "Running again" does not outlive the next freeze, told or not.
        var again = told()
        XCTAssertEqual(NotificationPolicy.step(&again, facts(.protected, at: 20))?.id, ID.running)
        XCTAssertNil(NotificationPolicy.step(&again, facts(.frozen, at: 30)))
        XCTAssertEqual(again.withdrawn, [ID.running])
    }
}

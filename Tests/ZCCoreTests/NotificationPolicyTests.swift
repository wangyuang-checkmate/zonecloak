import XCTest
@testable import ZCCore

/// What the user is told while the window is closed, and when (0.4.0).
final class NotificationPolicyTests: XCTestCase {
    private typealias ID = NotificationPolicy.ID

    private func facts(_ headline: ProtectionHeadline, at now: Timestamp, front: Bool = false, enabled: Bool = true,
                       reasons: [LockReason] = [.noTunnel], advice: [Advice] = [.connectVPN], language: Language = .en) -> NotificationFacts {
        NotificationFacts(headline: headline, reasons: reasons, advice: advice, clientName: nil, enabled: enabled, windowFrontmost: front,
                          language: language, now: now)
    }

    /// One step of a run: the time, the headline, and what else is the case.
    private struct Step {
        var at: Timestamp
        var headline: ProtectionHeadline
        var front = false
        var enabled = true
        var event: NotificationEvent?
        var posts: String?
        var line: UInt

        init(_ at: Timestamp, _ headline: ProtectionHeadline, front: Bool = false, enabled: Bool = true, event: NotificationEvent? = nil,
             posts: String? = nil, line: UInt = #line) {
            self.at = at
            self.headline = headline
            self.front = front
            self.enabled = enabled
            self.event = event
            self.posts = posts
            self.line = line
        }
    }

    private func run(_ steps: [Step], file: StaticString = #filePath) {
        var state = NotificationState()
        for step in steps {
            let made = NotificationPolicy.step(&state, facts(step.headline, at: step.at, front: step.front, enabled: step.enabled),
                                               event: step.event)
            XCTAssertEqual(made?.id, step.posts, "at \(step.at)", file: file, line: step.line)
        }
    }

    // MARK: - The table

    func testAFreezeIsToldOnceItHasLastedAndRunningAgainOnlyAfterThat() {
        run([
            Step(0, .protected),
            Step(100, .frozen),
            Step(105, .frozen),
            Step(109.9, .frozen),
            Step(110, .frozen, posts: ID.frozen),      // ten seconds without a break
            Step(115, .frozen),                        // once per freeze
            Step(400, .frozen),
            Step(420, .thawing),                       // still stopped: neither news nor the end
            Step(425, .protected, posts: ID.running),
            Step(430, .protected),
        ])
    }

    func testAFreezeThatPassesIsNotNewsAndEndsInSilence() {
        run([
            Step(100, .frozen),
            Step(104, .thawing),
            Step(107, .protected),                     // never told: no "running again"
            Step(200, .frozen),                        // a new freeze starts its own ten seconds
            Step(209, .frozen),
            Step(209.5, .protected),
            Step(300, .frozenByAgent),
            Step(311, .frozenByAgent, posts: ID.frozen),
        ])
    }

    func testTheThawDelayIsPartOfTheFreeze() {
        run([
            Step(100, .frozen),
            Step(104, .thawing),                       // the reason came back before the apps ran
            Step(108, .frozen),
            Step(110, .frozen, posts: ID.frozen),      // stopped since 100, without a break
        ])
    }

    func testNothingWhileTheWindowIsInFront() {
        run([
            Step(100, .frozen, front: true),           // seen there
            Step(120, .frozen, front: true),
            Step(130, .frozen),                        // closed while still frozen: it was seen
            Step(200, .protected),                     // and what was not told is not followed up
            Step(300, .frozen),
            Step(311, .frozen, posts: ID.frozen),
            Step(320, .protected, front: true),        // the window shows that they run again
            Step(330, .protected),
            Step(340, .protected, event: .updateFailed, posts: ID.updateFailed),
            Step(350, .protected, front: true, event: .updateInstalled(version: "0.4.1")),
            Step(360, .protected),                     // an event that was held back is dropped
        ])
    }

    func testNothingWhileTheSessionEndsAndNothingWhileSwitchedOff() {
        run([
            Step(100, .frozen),
            Step(105, .sessionEnding),                 // the lock is suspended: not a freeze, not its end
            Step(120, .sessionEnding, event: .appsRestarted(["Slack"])),
            Step(130, .frozen, posts: ID.frozen),      // the session goes on: stopped since 100
            Step(140, .sessionEnding),
            Step(150, .protected, posts: ID.running),
        ])
        run([
            Step(100, .frozen, enabled: false),
            Step(120, .frozen, enabled: false),
            Step(125, .frozen, enabled: false, event: .updateFailed),
            Step(130, .protected, enabled: false),
            Step(200, .frozen, enabled: false),
            Step(220, .frozen, posts: ID.frozen),      // switched on while still frozen
            Step(230, .protected, enabled: false),     // switched off: nothing more about it
            Step(240, .protected),
        ])
    }

    func testOnlyProtectedEndsAFreezeWithAWord() {
        for silent in [ProtectionHeadline.off, .nothingProtected, .notInstalled] {
            run([Step(100, .frozen), Step(111, .frozen, posts: ID.frozen), Step(120, silent), Step(130, .protected)])
        }
        // A helper that went silent says nothing about the apps: the freeze is still the one told.
        for unknown in [ProtectionHeadline.connecting, .helperSilent] {
            run([Step(100, .frozen), Step(111, .frozen, posts: ID.frozen), Step(120, unknown), Step(130, .frozen),
                 Step(140, .protected, posts: ID.running)])
        }
    }

    func testEventsAreToldWhenTheyHappen() {
        run([
            Step(10, .protected, event: .appsRestarted(["Slack", "Notion"]), posts: ID.restarted),
            Step(20, .protected, event: .appsAwaitRestart(["Slack"]), posts: ID.awaitRestart),
            Step(30, .protected, event: .updateInstalled(version: "0.4.1"), posts: ID.updated),
            Step(40, .frozen, event: .updateFailed, posts: ID.updateFailed),
            Step(50, .protected, event: .appsRestarted([])),            // nothing to say
            Step(60, .protected, event: .appsAwaitRestart(["", " "])),
        ])
    }

    // MARK: - Debounce

    func testTheSameKindAtMostOnceInTenMinutes() {
        run([
            Step(0, .frozen),
            Step(10, .frozen, posts: ID.frozen),
            Step(20, .protected, posts: ID.running),
            Step(30, .frozen),
            Step(45, .frozen),                         // lasted, and told nine minutes ago: held back
            Step(609, .frozen),
            Step(610, .frozen, posts: ID.frozen),      // still frozen when ten minutes are over
            Step(615, .protected),                     // "running again" was said at 20
            Step(619, .protected),
            Step(620, .protected, posts: ID.running),
        ])
        run([
            Step(0, .protected, event: .appsRestarted(["Slack"]), posts: ID.restarted),
            Step(599, .protected, event: .appsRestarted(["Notion"])),   // an event held back is dropped
            Step(600, .protected, event: .appsRestarted(["Linear"]), posts: ID.restarted),
            Step(601, .protected, event: .appsAwaitRestart(["Slack"]), posts: ID.awaitRestart),   // another kind
        ])
    }

    func testAFreezeHeldBackIsNotToldOnceItIsOver() {
        run([
            Step(0, .frozen),
            Step(10, .frozen, posts: ID.frozen),
            Step(20, .protected, posts: ID.running),
            Step(30, .frozen),
            Step(100, .protected),                     // over before it could be told: silence
            Step(700, .protected),
        ])
    }

    func testNeverMoreThanSixInAnHour() {
        var state = NotificationState()
        var posted: [Timestamp] = []
        let kinds: [NotificationEvent] = [.appsRestarted(["A"]), .appsAwaitRestart(["A"]), .updateInstalled(version: "1.2.3"), .updateFailed]
        // Something happens every ten seconds for three hours, and the apps freeze every other minute.
        for tick in 0..<1_080 {
            let now = Timestamp(tick * 10)
            let headline: ProtectionHeadline = (tick / 6) % 2 == 0 ? .frozen : .protected
            if NotificationPolicy.step(&state, facts(headline, at: now), event: kinds[tick % kinds.count]) != nil { posted.append(now) }
            if NotificationPolicy.step(&state, facts(headline, at: now)) != nil { posted.append(now) }
        }
        XCTAssertGreaterThanOrEqual(posted.count, 12, "it does go on telling")
        for (index, time) in posted.enumerated() {
            let within = posted[index...].prefix { $0 - time < NotificationPolicy.rateWindow }.count
            XCTAssertLessThanOrEqual(within, NotificationPolicy.perHour, "from \(time)")
        }
    }

    func testWakeNamesTheMomentAStepIsWorthIt() {
        var state = NotificationState()
        XCTAssertNil(NotificationPolicy.wake(state, now: 0))
        XCTAssertNil(NotificationPolicy.step(&state, facts(.frozen, at: 100)))
        XCTAssertEqual(NotificationPolicy.wake(state, now: 101), 110)
        XCTAssertEqual(NotificationPolicy.step(&state, facts(.frozen, at: 110))?.id, ID.frozen)
        XCTAssertNil(NotificationPolicy.wake(state, now: 111), "told: nothing waits")
        XCTAssertEqual(NotificationPolicy.step(&state, facts(.protected, at: 120))?.id, ID.running)
        XCTAssertNil(NotificationPolicy.step(&state, facts(.frozen, at: 130)))
        XCTAssertEqual(NotificationPolicy.wake(state, now: 131), 710, "held back by the ten minutes since the last one of its kind")
        XCTAssertNil(NotificationPolicy.step(&state, facts(.frozen, at: 709)))
        XCTAssertEqual(NotificationPolicy.step(&state, facts(.frozen, at: 710))?.id, ID.frozen)
        // An event and a freeze due at the same moment: the event first, the freeze at once after.
        var both = NotificationState()
        XCTAssertNil(NotificationPolicy.step(&both, facts(.frozen, at: 0)))
        XCTAssertEqual(NotificationPolicy.step(&both, facts(.frozen, at: 10), event: .updateFailed)?.id, ID.updateFailed)
        XCTAssertEqual(NotificationPolicy.wake(both, now: 10), 10)
        XCTAssertEqual(NotificationPolicy.step(&both, facts(.frozen, at: 10))?.id, ID.frozen)
    }

    func testAClockThatWentBackDoesNotSilenceItForLong() {
        var state = NotificationState()
        XCTAssertNil(NotificationPolicy.step(&state, facts(.frozen, at: 1_000_000)))
        XCTAssertEqual(NotificationPolicy.step(&state, facts(.frozen, at: 1_000_010))?.id, ID.frozen)
        XCTAssertEqual(NotificationPolicy.step(&state, facts(.protected, at: 1_000_020))?.id, ID.running)
        // The clock is a day back: what was posted "tomorrow" does not hold anything back.
        XCTAssertNil(NotificationPolicy.step(&state, facts(.frozen, at: 900_000)))
        XCTAssertNil(NotificationPolicy.step(&state, facts(.frozen, at: 900_009)))
        XCTAssertEqual(NotificationPolicy.step(&state, facts(.frozen, at: 900_010))?.id, ID.frozen)
        XCTAssertNil(NotificationPolicy.step(&state, facts(.frozen, at: .nan), event: .updateFailed))
    }

    // MARK: - What they say

    func testTheFrozenNotificationSaysWhyAndTheOneStep() {
        var state = NotificationState()
        _ = NotificationPolicy.step(&state, facts(.frozen, at: 0, reasons: [.clientTunOff, .exitUnconfirmed],
                                                  advice: [.restartApps(["com.example.app"]), .turnOnTUN, .connectVPN]))
        let made = NotificationPolicy.step(&state, facts(.frozen, at: 10, reasons: [.clientTunOff, .exitUnconfirmed],
                                                         advice: [.restartApps(["com.example.app"]), .turnOnTUN, .connectVPN]))
        XCTAssertEqual(made?.title, Strings.text(.hlFrozenTitle, .en))
        XCTAssertEqual(made?.body, Strings.text(.rClientTunOff, .en) + " What you can do: " + Strings.text(.adTUNTitle, .en) + ".")
        XCTAssertEqual(made?.replaces, [ID.running])

        let zh = NotificationPolicy.frozen(facts(.frozen, at: 0, reasons: [.locationServicesOn], advice: [.turnOffLocationServices], language: .zhHans))
        XCTAssertEqual(zh.title, "受保护的 App 已暂停")
        XCTAssertEqual(zh.body, Strings.text(.rLocationServicesOn, .zhHans) + "可以做的：关闭定位服务。")

        // No step the window offers: the reason, and where to look.
        let bare = NotificationPolicy.frozen(facts(.frozen, at: 0, reasons: [.sleeping], advice: [.restartApps(["a.b"])]))
        XCTAssertEqual(bare.body, Strings.text(.rSleeping, .en) + " Open the ZoneCloak window for details.")
        let none = NotificationPolicy.frozen(facts(.frozen, at: 0, reasons: [], advice: []))
        XCTAssertEqual(none.body, "Open the ZoneCloak window for details.")
        // Frozen by the agent itself: its own headline, and no reason of the helper's.
        let agent = NotificationPolicy.frozen(facts(.frozenByAgent, at: 0, reasons: [], advice: [.reinstall]))
        XCTAssertEqual(agent.title, Strings.text(.hlAgentTitle, .en))
        XCTAssertEqual(agent.body, Strings.text(.ntfFrozenByAgentBody, .en))
    }

    /// The step is the title of the advice exactly as the window shows it for the same state.
    func testTheStepIsTheWindowsOwnAdvice() throws {
        for name in WindowSamples.names {
            guard let sample = WindowSamples.sample(name) else { return XCTFail(name) }
            for language in Language.allCases {
                var input = sample.input
                input.language = language
                var ui = WindowUIState()
                ui.page = .overview
                let content = WindowModel.build(input, ui: ui)
                let made = NotificationFacts(input, windowFrontmost: false, now: 0)
                XCTAssertEqual(made.headline, ProtectionHeadline(input))
                for advice in made.advice {
                    guard let step = NotificationPolicy.stepTitle(advice, clientName: made.clientName, language: language) else { continue }
                    let id = "overview.todo.\(Page.adviceKey(advice))"
                    var shown = content.allRows.compactMap { row -> NoteItem? in
                        if case .note(let note) = row, note.id == id { return note }
                        return nil
                    }.first?.title
                    // 0.4.3: the first advice can be the header itself (Login Items), and the
                    // install advice is the card of a copy that is not installed.
                    if shown == nil, let header = content.header, header.action?.id.hasPrefix(id + ".") == true { shown = header.title }
                    if advice == .install { shown = content.sections.first { $0.id == "overview.install" }?.title }
                    XCTAssertEqual(step, try XCTUnwrap(shown, "\(name): \(id)"), "\(name) \(language): \(advice)")
                }
            }
        }
    }

    func testEventsNameAppsAndAReleaseVersionAndNothingElse() {
        func made(_ event: NotificationEvent, _ language: Language = .en) -> UserNotification? {
            NotificationPolicy.notification(for: event, language: language)
        }
        XCTAssertEqual(made(.appsRestarted(["Slack", "Notion"]))?.title, "Restarted Slack, Notion")
        XCTAssertEqual(made(.appsRestarted(["Slack", "Notion"]))?.replaces, [ID.awaitRestart])
        XCTAssertEqual(made(.appsRestarted(["Slack", "飞书"]), .zhHans)?.title, "已自动重启 Slack、飞书")
        XCTAssertEqual(made(.appsAwaitRestart(["A", "B", "C", "D", "E"]))?.title, "A, B, C and 2 more should be restarted")
        XCTAssertEqual(made(.appsAwaitRestart(["A", "B", "C", "D", "E"]), .zhHans)?.title, "A、B、C 及另外 2 个应用 需要重启")
        XCTAssertEqual(made(.appsAwaitRestart(["A", "A", " A "]))?.title, "A should be restarted", "each once")
        // A name is one line of no more than forty characters.
        let long = String(repeating: "x", count: 100)
        XCTAssertEqual(made(.appsRestarted(["Evil\nName\u{7}\u{2028}!", long]))?.title, "Restarted EvilName!, " + String(repeating: "x", count: 39) + "…")
        // A version is shown only when it is what a release calls itself.
        XCTAssertEqual(made(.updateInstalled(version: "0.4.1"))?.title, "ZoneCloak was updated to 0.4.1")
        for odd in ["", "0.4", "0.4.1-dev", "203.0.113.7", "1.2.3.4", "v1.2.3", "1.2.x", "12345.1.1", "0.4.1\nAsia/Tokyo", "１.２.３"] {
            XCTAssertEqual(made(.updateInstalled(version: odd))?.title, "ZoneCloak was updated", odd)
        }
        XCTAssertEqual(made(.updateFailed)?.id, ID.updateFailed)
        XCTAssertEqual(made(.updateInstalled(version: "0.4.1"))?.replaces, [ID.updateFailed])
    }

    func testTheIdentifiersAreStableAndOnePerKind() {
        XCTAssertEqual(ID.all, ["protection.frozen", "protection.running", "apps.restarted", "apps.awaitRestart", "update.installed",
                                "update.failed"])
        XCTAssertEqual(Set(ID.all).count, ID.all.count)
    }

    // MARK: - Privacy

    /// Everything the policy can say, in both languages, for every reason and every advice and
    /// for every sample of the window: no zone, no city, no node and no address.
    func testNoNotificationNamesAZoneACityANodeOrAnAddress() {
        var texts: [String] = []
        let advices: [Advice] = [.install, .enableHelperInLoginItems, .enableAgentInLoginItems, .agentJobNotRunning, .restoreAgentJob, .reinstall, .connectVPN, .turnOnTUN,
                                 .switchClientToGlobal, .enableFakeIP, .routeDNSThroughVPN, .routeIPv6ThroughVPN, .pinOneNode,
                                 .chooseAnotherNode, .exitNotTaken, .stopZoneChanges, .followAgain, .turnOffLocationServices,
                                 .restartApps(["com.example.app"])]
        let events: [NotificationEvent] = [.appsRestarted(["Slack"]), .appsAwaitRestart(["Slack", "A", "B", "C"]),
                                           .updateInstalled(version: "0.4.1"), .updateInstalled(version: "Asia/Tokyo 203.0.113.7"), .updateFailed]
        for language in Language.allCases {
            for reason in LockReason.allCases {
                for advice in advices {
                    for headline in [ProtectionHeadline.frozen, .frozenByAgent] {
                        let made = NotificationPolicy.frozen(facts(headline, at: 0, reasons: [reason], advice: [advice], language: language))
                        texts += [made.title, made.body]
                    }
                }
            }
            for event in events {
                guard let made = NotificationPolicy.notification(for: event, language: language) else { return XCTFail("\(event)") }
                texts += [made.title, made.body]
            }
            // As the agent would make them: from every made-up state of the window, whose inputs
            // do hold a zone, the real zone and a node named after a place.
            for name in WindowSamples.names {
                guard var input = WindowSamples.sample(name)?.input else { return XCTFail(name) }
                input.language = language
                var state = NotificationState()
                var now: Timestamp = 0
                for _ in 0..<3 {
                    if let made = NotificationPolicy.step(&state, NotificationFacts(input, windowFrontmost: false, now: now)) {
                        texts += [made.title, made.body]
                    }
                    now += 11
                }
                input = WindowSamples.input(WindowSamples.helper())
                input.language = language
                if let made = NotificationPolicy.step(&state, NotificationFacts(input, windowFrontmost: false, now: now)) {
                    texts += [made.title, made.body]
                }
            }
        }
        XCTAssertGreaterThan(texts.count, 1_500)
        let places = ["Asia/", "Europe/", "America/", "Pacific/", "Africa/", "Australia/", "Tokyo", "Shanghai", "Berlin", "Kathmandu", "东京",
                      "上海", "柏林", "utun", "relay", WindowSamples.realZone, WindowSamples.nodeName, "GMT", "UTC"]
        for text in texts {
            for place in places { XCTAssertFalse(text.contains(place), text) }
            XCTAssertNil(text.range(of: #"\d+\.\d+\.\d+\.\d+"#, options: .regularExpression), text)
            XCTAssertNil(text.range(of: #"[0-9a-fA-F]{1,4}:[0-9a-fA-F]{0,4}:[0-9a-fA-F]{1,4}"#, options: .regularExpression), text)
            XCTAssertNil(text.range(of: #"[+-]\d{1,2}:\d{2}"#, options: .regularExpression), text)
            XCTAssertFalse(text.contains("{"), "a placeholder left unfilled: \(text)")
            XCTAssertFalse(text.contains("\n"), text)
        }
        // The frozen samples did produce the frozen notification, with a reason and a step.
        XCTAssertTrue(texts.contains(Strings.text(.hlFrozenTitle, .en)))
        XCTAssertTrue(texts.contains(Strings.text(.ntfRunningTitle, .zhHans)))
    }
}

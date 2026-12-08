import XCTest
@testable import ZCCore

/// Restarting, by itself, the apps that keep the zone they started with (0.4.0).
final class RestartPolicyTests: XCTestCase {
    private let change: Timestamp = 10_000
    private let on = AutomationSettings()

    private func app(_ id: String, front: Bool = false, behind: Double = 600, unsaved: Bool? = nil) -> RestartCandidate {
        RestartCandidate(bundleID: id, frontmost: front, inBackgroundFor: behind, unsavedWork: unsaved)
    }

    private func plan(_ memory: inout RestartMemory, _ apps: [RestartCandidate], headline: ProtectionHeadline = .protected,
                      settings: AutomationSettings? = nil, change: Timestamp? = nil, now: Timestamp = 10_100) -> RestartPlan {
        RestartPolicy.plan(&memory, candidates: apps, headline: headline, settings: settings ?? on, change: change ?? self.change, now: now)
    }

    // MARK: - The table

    func testWhichAppIsRestartedNow() {
        let rows: [(RestartCandidate, ProtectionHeadline, AutomationSettings, Timestamp, restarted: Bool, wake: Timestamp?, line: UInt)] = [
            // In the background for long enough, everything in order: restarted.
            (app("a.b"), .protected, on, 10_100, true, nil, #line),
            (app("a.b", behind: 60), .protected, on, 10_100, true, nil, #line),
            (app("a.b", unsaved: false), .protected, on, 10_100, true, nil, #line),
            // In front, or left a moment ago: it waits (and the plan says when to ask again).
            (app("a.b", front: true), .protected, on, 10_100, false, nil, #line),
            (app("a.b", front: true, behind: 0), .protected, on, 10_100, false, nil, #line),
            (app("a.b", behind: 59), .protected, on, 10_100, false, 10_101, #line),
            (app("a.b", behind: 0), .protected, on, 10_100, false, 10_160, #line),
            (app("a.b", behind: -5), .protected, on, 10_100, false, 10_160, #line),
            (app("a.b", behind: .nan), .protected, on, 10_100, false, 10_160, #line),
            // Unsaved work, where it can be told.
            (app("a.b", unsaved: true), .protected, on, 10_100, false, nil, #line),
            // The change has not settled.
            (app("a.b"), .protected, on, 10_009, false, 10_010, #line),
            (app("a.b"), .protected, on, 10_010, true, nil, #line),
            // The switch is off.
            (app("a.b"), .protected, AutomationSettings(restartApps: false), 10_100, false, nil, #line),
            (app("a.b"), .protected, AutomationSettings(notifications: false), 10_100, true, nil, #line),
        ]
        for row in rows {
            var memory = RestartMemory()
            let made = RestartPolicy.plan(&memory, candidates: [row.0], headline: row.1, settings: row.2, change: change, now: row.3)
            XCTAssertEqual(made.restart, row.restarted ? ["a.b"] : [], line: row.line)
            XCTAssertEqual(made.waiting, row.restarted ? [] : ["a.b"], line: row.line)
            XCTAssertEqual(made.wake, row.wake, line: row.line)
        }
    }

    func testNeverWhileStoppedUnverifiedOrWhileTheSessionEnds() {
        for headline in ProtectionHeadline.allCases where headline != .protected {
            var memory = RestartMemory()
            let made = plan(&memory, [app("a.b"), app("c.d", front: true)], headline: headline)
            XCTAssertEqual(made, RestartPlan(waiting: ["a.b", "c.d"]), "\(headline): nothing done, nothing said")
            XCTAssertEqual(memory, RestartMemory(), "\(headline): and nothing used up")
        }
        // Queued until the thaw: the same apps, once the apps run again.
        var memory = RestartMemory()
        XCTAssertEqual(plan(&memory, [app("a.b")], headline: .frozen).restart, [])
        XCTAssertEqual(plan(&memory, [app("a.b")], headline: .thawing).restart, [])
        XCTAssertEqual(plan(&memory, [app("a.b")], headline: .protected).restart, ["a.b"])
    }

    func testAtMostOnceForEachAppAndEachZoneChange() {
        var memory = RestartMemory()
        XCTAssertEqual(plan(&memory, [app("a.b"), app("C.D")]).restart, ["a.b", "C.D"])
        // Still needing one (it did not quit, or the relauncher failed): it waits for the user.
        let again = plan(&memory, [app("a.b"), app("c.d"), app("e.f")], now: 10_200)
        XCTAssertEqual(again.restart, ["e.f"])
        XCTAssertEqual(again.waiting, ["a.b", "c.d"])
        XCTAssertEqual(again.announce, ["a.b", "c.d"], "and the user is told")
        // Kept on disk: a new run of the agent does not try again.
        let kept = try? JSONDecoder().decode(RestartMemory.self, from: JSONEncoder().encode(memory))
        XCTAssertEqual(kept, memory)
        var reloaded = kept ?? RestartMemory()
        XCTAssertEqual(plan(&reloaded, [app("a.b")], now: 10_300).restart, [])
        // Another zone change: once more.
        XCTAssertEqual(plan(&memory, [app("a.b")], change: 20_000, now: 20_100).restart, ["a.b"])
        XCTAssertEqual(plan(&memory, [app("a.b")], change: 20_000, now: 20_200).restart, [])
        // The same app named twice is one app.
        var fresh = RestartMemory()
        XCTAssertEqual(plan(&fresh, [app("a.b"), app("A.B")]).restart, ["a.b"])
    }

    func testTheWaitingAppsAreAnnouncedOncePerChange() {
        var memory = RestartMemory()
        // Waiting only for a minute to pass is not worth a word.
        XCTAssertEqual(plan(&memory, [app("a.b", behind: 5)]).announce, [])
        // In front: the user is using an app that shows the old zone.
        let first = plan(&memory, [app("a.b", behind: 5), app("c.d", front: true)])
        XCTAssertEqual(first.waiting, ["a.b", "c.d"])
        XCTAssertEqual(first.announce, ["c.d"])
        XCTAssertEqual(plan(&memory, [app("c.d", front: true), app("e.f", unsaved: true)]).announce, [], "once per change")
        XCTAssertEqual(plan(&memory, [app("c.d", front: true)], change: 20_000, now: 20_100).announce, ["c.d"])
        // With the switch off every app that needs a restart is the user's.
        var off = RestartMemory()
        let manual = plan(&off, [app("a.b"), app("c.d", front: true)], settings: AutomationSettings(restartApps: false))
        XCTAssertEqual(manual.restart, [])
        XCTAssertEqual(manual.announce, ["a.b", "c.d"])
        // Not before the change has settled.
        var early = RestartMemory()
        XCTAssertEqual(plan(&early, [app("c.d", front: true)], now: 10_005), RestartPlan(waiting: ["c.d"], wake: 10_010))
    }

    func testTheChangeAnAppIsRestartedFor() {
        XCTAssertEqual(RestartPolicy.change(zoneChangedAt: 500, firstSwitchAt: 100), 500)
        XCTAssertEqual(RestartPolicy.change(zoneChangedAt: nil, firstSwitchAt: 100), 100)
        XCTAssertEqual(RestartPolicy.change(zoneChangedAt: 500, firstSwitchAt: nil), 500)
        XCTAssertEqual(RestartPolicy.change(zoneChangedAt: nil, firstSwitchAt: nil), 0)
        XCTAssertEqual(RestartPolicy.change(zoneChangedAt: .nan, firstSwitchAt: .infinity), 0)
        // A change "after now": the clock went back; it is not waited for.
        var memory = RestartMemory()
        XCTAssertEqual(plan(&memory, [app("a.b")], change: 50_000, now: 10_100).restart, ["a.b"])
        var none = RestartMemory()
        XCTAssertEqual(plan(&none, [], now: 10_100), RestartPlan())
        XCTAssertEqual(plan(&none, [app("a.b")], now: .nan), RestartPlan(waiting: ["a.b"]))
    }

    func testWhatIsSaidAfterwards() {
        XCTAssertEqual(RestartPolicy.finished(restarted: ["Slack", "Notion"]), .appsRestarted(["Slack", "Notion"]))
        XCTAssertNil(RestartPolicy.finished(restarted: []))
    }

    // MARK: - The settings and the memory on disk

    func testTheSwitchesAreOnUnlessSwitchedOffAndSurviveAFileThatIsOdd() throws {
        XCTAssertEqual(AutomationSettings(), AutomationSettings(notifications: true, restartApps: true))
        func read(_ json: String) throws -> AutomationSettings { try JSONDecoder().decode(AutomationSettings.self, from: Data(json.utf8)) }
        XCTAssertEqual(try read("{}"), AutomationSettings())
        XCTAssertEqual(try read(#"{"notifications":false}"#), AutomationSettings(notifications: false))
        // A switch a later version added is kept as read, and means nothing here (0.4.1, U15.1 H).
        let later = try read(#"{"restartApps":false,"more":1}"#)
        XCTAssertEqual([later.notifications, later.restartApps], [true, false])
        XCTAssertEqual(later.unknownFields, ["more": .int(1)])
        XCTAssertEqual(try read(#"{"notifications":"no","restartApps":7}"#), AutomationSettings())

        // The agent's state keeps them, and a state from 0.3.1 reads with both on.
        var state = AgentState()
        XCTAssertEqual(state.automation, AutomationSettings())
        state.automation = AutomationSettings(notifications: false, restartApps: false)
        var memory = RestartMemory()
        _ = plan(&memory, [app("a.b")])
        state.restarts = memory
        let back = try StateCoding.decode(AgentState.self, from: StateCoding.encode(state))
        XCTAssertEqual(back.automation, state.automation)
        XCTAssertEqual(back.restarts, memory)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: StateCoding.encode(state)) as? [String: Any])
        object["automation"] = nil
        object["restarts"] = ["tried": "everything"]
        let old = try StateCoding.decode(AgentState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(old.automation, AutomationSettings())
        XCTAssertEqual(old.restarts, RestartMemory())
    }

    func testAMemoryThatIsTooLongOrOddIsForgotten() throws {
        var many: [String: Double] = [:]
        for index in 0...RestartMemory.maxEntries { many["app.n\(index)"] = 5 }
        let data = try JSONSerialization.data(withJSONObject: ["tried": many, "announced": 5])
        XCTAssertEqual(try JSONDecoder().decode(RestartMemory.self, from: data).tried, [:])
        XCTAssertEqual(try JSONDecoder().decode(RestartMemory.self, from: data).announced, 5)
    }
}

import XCTest
@testable import ZCCore

/// The agent's small judgements: the DNS probe, the runtimes that keep their zone, the restart
/// advice, the own freeze's passes, and the agent's own fixes.
final class AgentPartsTests: XCTestCase {

    // MARK: - The DNS probe

    func testTheProbeNameIsRandomAndUnderNoSpecialUseName() {
        let name = DNSProbe.name(random: Array(0..<22))
        XCTAssertEqual(name, "0001020304050607.08090a0b.mnopqrstuv")
        XCTAssertNil(DNSProbe.name(random: Array(repeating: 1, count: 21)), "too few random bytes is no name")
        XCTAssertFalse(name?.lowercased().contains("zone") ?? true)
        XCTAssertFalse(name?.lowercased().contains("cloak") ?? true)
        // Not under a name the "private" lists of the clients keep out of fake-IP (field review VC-5):
        // the special-use names of RFC 2606 and 6761, and the local ones.
        let reserved = ["example", "invalid", "test", "localhost", "local", "lan", "internal", "home.arpa", "arpa", "onion"]
        for seed in 0..<200 {
            let random = (0..<22).map { UInt8(truncatingIfNeeded: ($0 * 37 + seed * 101) & 0xFF) }
            guard let probe = DNSProbe.name(random: random) else { return XCTFail("no name") }
            let top = probe.split(separator: ".").last.map(String.init) ?? ""
            XCTAssertEqual(top.count, 10, probe)
            XCTAssertTrue(top.unicodeScalars.allSatisfy { $0.value >= 97 && $0.value <= 122 }, probe)
            XCTAssertFalse(reserved.contains { probe.hasSuffix("." + $0) }, probe)
        }
    }

    func testOnlyAnAnswerInTheFakeRangeIsFakeIP() {
        XCTAssertEqual(DNSProbe.fakeIP(.addresses(["198.18.0.7"])), true)
        XCTAssertEqual(DNSProbe.fakeIP(.addresses(["198.19.255.254"])), true)
        XCTAssertEqual(DNSProbe.fakeIP(.addresses(["203.0.113.7", "198.18.3.4"])), true)
        // Real answers, and none: the name went to a server that resolves for real.
        XCTAssertEqual(DNSProbe.fakeIP(.addresses(["198.20.0.1"])), false)
        XCTAssertEqual(DNSProbe.fakeIP(.addresses(["198.17.255.255"])), false)
        XCTAssertEqual(DNSProbe.fakeIP(.addresses([])), false)
        XCTAssertEqual(DNSProbe.fakeIP(.notFound), false)
        // The lookup did not complete: not known.
        XCTAssertNil(DNSProbe.fakeIP(.failed))
        XCTAssertFalse(DNSProbe.isFakeIP("not an address"))
        XCTAssertFalse(DNSProbe.isFakeIP("2001:db8::1"))
    }

    // MARK: - Runtimes that keep the zone they started with

    func testTheRuntimeIsReadFromTheBundle() {
        XCTAssertEqual(ZonePinningRuntime.detect(frameworks: ["Electron Framework.framework", "Squirrel.framework"], contents: [],
                                                 plugIns: [], executableHead: nil), .electron)
        XCTAssertEqual(ZonePinningRuntime.detect(frameworks: [], contents: ["Info.plist", "Java"], plugIns: [], executableHead: nil), .java)
        XCTAssertEqual(ZonePinningRuntime.detect(frameworks: [], contents: [], plugIns: ["jbr.jdk"], executableHead: nil), .java)
        let go = Data([0x00, 0x01]) + Data([0xFF]) + Data(" Go buildinf:".utf8) + Data([0x08, 0x02])
        XCTAssertEqual(ZonePinningRuntime.detect(frameworks: [], contents: [], plugIns: [], executableHead: go), .go)
        // The section name in the Mach-O header, which the first kilobytes of the file hold.
        let header = Data(repeating: 0, count: 64) + Data("__DATA\0\0__go_buildinfo\0\0".utf8)
        XCTAssertEqual(ZonePinningRuntime.detect(frameworks: [], contents: [], plugIns: [], executableHead: header), .go)
        XCTAssertNil(ZonePinningRuntime.detect(frameworks: ["Sparkle.framework"], contents: ["Resources"], plugIns: [],
                                               executableHead: Data("Go buildinf:".utf8)), "the magic starts with 0xFF")
    }

    // MARK: - Restart advice

    private let chrome = ProtectedApp(bundleID: "com.google.Chrome", bundlePath: "/Applications/Google Chrome.app")
    private let slack = ProtectedApp(bundleID: "com.tinyspeck.slackmacgap", bundlePath: "/Applications/Slack.app")

    func testAnAppZeroTwoStartedWithAZoneVariableIsToBeRestarted() {
        let running = [RunningInstance(bundleID: "com.google.Chrome", pid: 400, startTime: 100, hasZoneVariable: true, runtime: nil)]
        XCTAssertEqual(RestartNeeds.apps(running, protected: [chrome], zoneChangedAt: nil, firstSwitchAt: nil), ["com.google.Chrome"])
        XCTAssertTrue(RestartNeeds.holdsZoneVariable(["TZ": "x"]))
        XCTAssertTrue(RestartNeeds.holdsZoneVariable(["__XPC_TZ": "x"]))
        XCTAssertFalse(RestartNeeds.holdsZoneVariable(["TZDIR": "x"]))
    }

    func testAppsRunningAtTheFirstSwitchAreToBeRestartedAndNewOnesAreNot() {
        let old = RunningInstance(bundleID: "com.google.Chrome", pid: 400, startTime: 100, hasZoneVariable: false, runtime: nil)
        let new = RunningInstance(bundleID: "com.google.Chrome", pid: 500, startTime: 300, hasZoneVariable: false, runtime: nil)
        XCTAssertEqual(RestartNeeds.apps([old], protected: [chrome], zoneChangedAt: 200, firstSwitchAt: 200), ["com.google.Chrome"])
        XCTAssertEqual(RestartNeeds.apps([new], protected: [chrome], zoneChangedAt: 200, firstSwitchAt: 200), [])
    }

    func testOnlyRuntimesThatKeepTheirZoneAreToBeRestartedAfterALaterChange() {
        let electron = RunningInstance(bundleID: "com.tinyspeck.slackmacgap", pid: 600, startTime: 300, hasZoneVariable: false, runtime: .electron)
        let native = RunningInstance(bundleID: "com.google.Chrome", pid: 400, startTime: 300, hasZoneVariable: false, runtime: nil)
        XCTAssertEqual(RestartNeeds.apps([electron, native], protected: [chrome, slack], zoneChangedAt: 500, firstSwitchAt: 200),
                       ["com.tinyspeck.slackmacgap"])
        // Started after the change: it has the zone.
        var fresh = electron
        fresh.startTime = 600
        XCTAssertEqual(RestartNeeds.apps([fresh], protected: [slack], zoneChangedAt: 500, firstSwitchAt: 200), [])
        // An app nobody protects is not the agent's to advise about.
        XCTAssertEqual(RestartNeeds.apps([electron], protected: [chrome], zoneChangedAt: 500, firstSwitchAt: 200), [])
    }

    // MARK: - The own freeze

    private let ownUID: UInt32 = 501

    private func process(_ pid: Int32, _ path: String?, uid: UInt32 = 501, ppid: Int32 = 1, start: Double = 10,
                         coalition: UInt64? = nil) -> ProcessEntry {
        ProcessEntry(pid: pid, ppid: ppid, uid: uid, executablePath: path, name: (path as NSString?)?.lastPathComponent ?? "x",
                     startTime: start, coalition: coalition)
    }

    func testTheOwnFreezeStopsTheAppsOfItsOwnUserOnlyAndNeverAClient() {
        let rules = AgentFreezer.rules(apps: [chrome], ownUID: ownUID, ownBundle: "/Applications/ZoneCloak.app",
                                       helperBinary: AgentService.helperBinary, clientBundles: ["/Applications/Clash Verge.app"],
                                       clientCoalitions: [77])
        let table = [
            process(400, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", coalition: 9),
            process(401, "/Applications/Google Chrome.app/Contents/Frameworks/Helper", ppid: 400, coalition: 9),
            process(402, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", uid: 502),
            process(403, "/Applications/ZoneCloak.app/Contents/MacOS/zonecloak", coalition: 9),
            process(404, "/System/Library/Frameworks/WebKit.framework/XPCServices/WebContent", coalition: 77),
        ]
        var freezer = AgentFreezer()
        let stop = freezer.pass(table, stopped: [], rules: rules)
        XCTAssertEqual(stop, [400, 401])
        XCTAssertEqual(freezer.records.map(\.pid), [400, 401])
        // A second pass stops only what is not stopped, and a newcomer.
        let later = table + [process(410, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", start: 20, coalition: 12)]
        XCTAssertEqual(freezer.pass(later, stopped: [400, 401], rules: rules), [410])
        // The thaw continues exactly what was stopped, by pid and start time.
        let reused = later.map { $0.pid == 401 ? process(401, "/usr/bin/other", start: 99) : $0 }
        XCTAssertEqual(freezer.thaw(reused), [400, 410])
        XCTAssertTrue(freezer.records.isEmpty)
    }

    func testReleasingLeavesEverythingStoppedAndForgetsIt() {
        var freezer = AgentFreezer(records: [FrozenRecord(pid: 400, startTime: 10, bundleID: "com.google.Chrome")])
        freezer.release()
        XCTAssertTrue(freezer.records.isEmpty)
    }

    // MARK: - The agent's fixes

    private func facts(region: String? = "zh-Hans_CN", user: [String: Data]? = [:], anyUser: [String: Data] = [:]) -> FixFacts {
        var keys: [FixFacts.CityKey: Data]?
        if let user = user {
            var all: [FixFacts.CityKey: Data] = [:]
            for (name, value) in user { all[FixFacts.CityKey(scope: .currentUser, name: name)] = value }
            for (name, value) in anyUser { all[FixFacts.CityKey(scope: .anyUser, name: name)] = value }
            keys = all
        }
        return FixFacts(cityKeys: keys, uplinkHasIPv4: true, regionFormat: region)
    }

    private let city = "com.apple.preferences.timezone.selected_city"

    func testTheRegionFollowsTheExitsCountryKeepingTheLanguage() {
        let steps = AgentFixes.plan(facts: facts(), state: AgentFixState(), exitCountry: "JP")
        XCTAssertEqual(steps, [FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh-Hans_CN"), value: .text("zh-Hans_JP"))])
    }

    func testTheRegionIsSetOnlyWhenTheCountryChanges() {
        var state = AgentFixState()
        let first = AgentFixes.plan(facts: facts(), state: state, exitCountry: "JP")
        state.record.record(first, at: 100)
        state = AgentFixes.settle(state, steps: first, applied: first, facts: facts(), exitCountry: "JP")
        XCTAssertEqual(state.regionCountry, "JP")
        XCTAssertEqual(state.status[.regionFollowsExit], .applied)
        // The user picks another format by hand: it stays until the country changes.
        XCTAssertEqual(AgentFixes.plan(facts: facts(region: "en_GB"), state: state, exitCountry: "JP"), [])
        XCTAssertEqual(AgentFixes.plan(facts: facts(region: "en_GB"), state: state, exitCountry: "US").map(\.value), [.text("en_US")])
        // No country (no confirmed exit): nothing about the region.
        XCTAssertEqual(AgentFixes.plan(facts: facts(), state: AgentFixState(), exitCountry: nil), [])
        XCTAssertEqual(AgentFixes.settle(AgentFixState(), steps: [], applied: [], facts: facts(), exitCountry: nil).status[.regionFollowsExit],
                       .pending)
    }

    func testOnlyTheUsersOwnStoredCitiesAreTheAgents() {
        let steps = AgentFixes.plan(facts: facts(user: [city: Data([1])], anyUser: [city: Data([2])]), state: AgentFixState(), exitCountry: nil)
        XCTAssertEqual(steps, [FixStep(fix: .cityKeysRemoved, target: .cityKey(FixFacts.CityKey(scope: .currentUser, name: city)),
                                       original: .blob(Data([1])), value: .absent)])
        // Unreadable: cannot on this Mac, and nothing planned.
        XCTAssertEqual(AgentFixes.plan(facts: facts(user: nil), state: AgentFixState(), exitCountry: nil), [])
        XCTAssertEqual(AgentFixes.settle(AgentFixState(), steps: [], applied: [], facts: facts(user: nil), exitCountry: nil)
                        .status[.cityKeysRemoved], .cannotOnThisMac)
    }

    func testAStoredCitysOriginalIsNeverKept() throws {
        // It names the home, and the agent's state directory is readable by every unsandboxed app
        // of the user (review agent-json-keeps-real-city).
        let target = FixTarget.cityKey(FixFacts.CityKey(scope: .currentUser, name: city))
        let steps = AgentFixes.plan(facts: facts(user: [city: Data([1])]), state: AgentFixState(), exitCountry: "JP")
        XCTAssertEqual(steps.filter(AgentFixes.keepsOriginal).map(\.target), [.regionFormat])
        // One an earlier build wrote is dropped when the state is read.
        var old = AgentFixState()
        old.record.record(steps, at: 100)
        XCTAssertNotNil(old.record.entry(for: target))
        let read = try JSONDecoder().decode(AgentFixState.self, from: try JSONEncoder().encode(old))
        XCTAssertNil(read.record.entry(for: target))
        XCTAssertNotNil(read.record.entry(for: .regionFormat))
    }

    func testAWriteThatDidNotTakeIsCannotOnThisMac() {
        let steps = AgentFixes.plan(facts: facts(), state: AgentFixState(), exitCountry: "JP")
        let state = AgentFixes.settle(AgentFixState(), steps: steps, applied: [], facts: facts(), exitCountry: "JP")
        XCTAssertEqual(state.status[.regionFollowsExit], .cannotOnThisMac)
        XCTAssertNil(state.regionCountry, "tried again at the next country")
    }

    func testTheFixesComeBackThreeWay() {
        var state = AgentFixState()
        let steps = AgentFixes.plan(facts: facts(user: [city: Data([1])]), state: state, exitCountry: "JP")
        state.record.record(steps, at: 100)
        // As the agent left it.
        let back = AgentFixes.restore(state, facts: facts(region: "zh-Hans_JP", user: [:]))
        XCTAssertEqual(back.steps.count, 2)
        XCTAssertTrue(back.steps.contains { $0.value == .text("zh-Hans_CN") })
        XCTAssertTrue(back.steps.contains { $0.value == .blob(Data([1])) })
        XCTAssertTrue(back.conflicts.isEmpty)
        // The user changed the region since: theirs stays.
        let theirs = AgentFixes.restore(state, facts: facts(region: "en_GB", user: [:]))
        XCTAssertEqual(theirs.steps.map(\.value), [.blob(Data([1]))])
        XCTAssertEqual(theirs.conflicts.map(\.target), [.regionFormat])
    }

    func testTheFixStateReadsWhatItCanAndPrintsNoValue() throws {
        var state = AgentFixState()
        state.regionCountry = "JP"
        state.status[.regionFollowsExit] = .applied
        let data = try StateCoding.encode(state)
        XCTAssertEqual(try StateCoding.decode(AgentFixState.self, from: data), state)
        let odd = Data(#"{"regionCountry": "Japan", "status": {"regionFollowsExit": "applied", "ipv6OffOnPhysical": "applied", "x": "y"}}"#.utf8)
        let read = try StateCoding.decode(AgentFixState.self, from: odd)
        XCTAssertNil(read.regionCountry)
        XCTAssertEqual(read.status, [.regionFollowsExit: .applied], "only the agent's fixes")
        XCTAssertFalse("\(state)".contains("JP"))
    }
}

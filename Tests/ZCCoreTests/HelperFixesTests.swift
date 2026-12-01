import XCTest
@testable import ZCCore

/// The helper's share of the fixes (WP2): originals kept in the record before anything changes,
/// three-way restore from them, where each fix stands.
final class HelperFixesTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000
    private let cityA = Data("city A".utf8)
    private let cityB = Data("city B".utf8)

    private func key(_ name: String, _ scope: FixFacts.CityKey.Scope = .anyUser) -> FixFacts.CityKey {
        FixFacts.CityKey(scope: scope, name: name)
    }

    /// A Mac before any fix: Location Services on, two stored cities in the any-user domain, Wi-Fi
    /// with automatic IPv6, a personal name, ipconfig verbose on.
    private var mac: FixFacts {
        FixFacts(locationServices: true,
                 cityKeys: [key("com.apple.TimeZonePref.Last_Selected_City"): cityA,
                            key("com.apple.preferences.timezone.selected_city"): cityB],
                 networkServices: [FixFacts.NetworkService(name: "Wi-Fi", physical: true, ipv6: .automatic),
                                   FixFacts.NetworkService(name: "My VPN", physical: false, ipv6: .automatic)],
                 uplinkHasIPv4: true,
                 names: FixFacts.Names(computerName: "Anna's MacBook Pro", localHostName: "Annas-MacBook-Pro", hostName: "anna-mbp"),
                 modelFamily: "MacBook Pro", ipconfigVerbose: true)
    }

    private let all: Set<FixID> = [.locationServicesOff, .cityKeysRemoved, .ipv6OffOnPhysical, .genericComputerName, .ipconfigVerboseOff]

    /// The Mac after the helper's steps took.
    private func applied(_ facts: FixFacts, _ steps: [FixStep]) -> FixFacts {
        var out = facts
        for step in steps {
            switch (step.target, step.value) {
            case (.locationServices, .flag(let on)): out.locationServices = on
            case (.cityKey(let key), .absent): out.cityKeys?[key] = nil
            case (.cityKey(let key), .blob(let data)): out.cityKeys?[key] = data
            case (.ipv6(let service), .ipv6(let mode)):
                out.networkServices = out.networkServices?.map { $0.name == service ? FixFacts.NetworkService(name: $0.name, physical: $0.physical, ipv6: mode) : $0 }
            case (.computerName, .text(let name)): out.names?.computerName = name
            case (.localHostName, .text(let name)): out.names?.localHostName = name
            case (.hostName, .text(let name)): out.names?.hostName = name
            case (.ipconfigVerbose, .flag(let on)): out.ipconfigVerbose = on
            default: XCTFail("unexpected step \(step)")
            }
        }
        return out
    }

    func testOriginalsAreKeptBeforeTheFirstChangeAndNeverOverwritten() {
        let steps = FixPlan.plan(current: mac, wanted: all, exitCountry: nil)
        var originals = HelperOriginals()
        XCTAssertTrue(HelperFixes.keepOriginals(of: steps, facts: mac, in: &originals, at: t0))
        XCTAssertEqual(originals.locationServices?.value, true)
        XCTAssertEqual(originals.ipv6Modes["Wi-Fi"]?.value, "automatic")
        XCTAssertNil(originals.ipv6Modes["My VPN"], "not a physical service")
        XCTAssertEqual(originals.computerName?.value, "Anna's MacBook Pro")
        XCTAssertEqual(originals.localHostName?.value, "Annas-MacBook-Pro")
        XCTAssertEqual(originals.hostName?.value, "anna-mbp")
        XCTAssertEqual(originals.ipconfigVerbose?.value, true)
        let blob = HelperFixes.cityKeys(blob: originals.cityKeys!.value!)
        XCTAssertEqual(blob, ["com.apple.TimeZonePref.Last_Selected_City": cityA, "com.apple.preferences.timezone.selected_city": cityB])
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: originals), steps)

        // A later plan from the helper's own values records nothing over them.
        var later = applied(mac, steps)
        later.cityKeys?[key("com.apple.preferences.timezone.new.selected_city")] = Data("the system's".utf8)
        later.names?.computerName = "Someone Else"
        let again = FixPlan.plan(current: later, wanted: all, exitCountry: nil)
        XCTAssertFalse(HelperFixes.keepOriginals(of: again, facts: later, in: &originals, at: t0 + 10))
        XCTAssertEqual(originals.computerName?.value, "Anna's MacBook Pro")
        XCTAssertEqual(HelperFixes.cityKeys(blob: originals.cityKeys!.value!)?.count, 2)
    }

    func testAStepWhoseOriginalWasNotKeptIsNotCarriedOut() {
        let steps = FixPlan.plan(current: mac, wanted: all, exitCountry: nil)
        let none = HelperOriginals()
        XCTAssertEqual(HelperFixes.originalsKept(for: steps, in: none), [])
        // The user's own stored cities and the region format are the agent's.
        let agents = [FixStep(fix: .cityKeysRemoved, target: .cityKey(key("x", .currentUser)), original: .blob(cityA), value: .absent),
                      FixStep(fix: .regionFollowsExit, target: .regionFormat, original: .text("zh_CN"), value: .text("zh_JP"))]
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: agents, facts: mac, in: &originals, at: t0)
        XCTAssertEqual(HelperFixes.originalsKept(for: agents, in: originals), [])
        XCTAssertNil(HelperFixes.command(for: agents[0]))
        XCTAssertNil(HelperFixes.command(for: agents[1]))
    }

    func testRestoringPutsBackWhatStillHoldsTheHelpersValue() {
        let steps = FixPlan.plan(current: mac, wanted: all, exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: mac, in: &originals, at: t0)
        var now = applied(mac, steps)
        // macOS numbered the generic name; somebody set IPv6 by hand since.
        now.names?.computerName = "MacBook Pro (2)"
        now.networkServices = [FixFacts.NetworkService(name: "Wi-Fi", physical: true, ipv6: .linkLocal)]
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        let restore = FixPlan.restore(record: record, current: now)
        let targets = Set(restore.steps.map(\.target))
        XCTAssertTrue(targets.contains(.locationServices))
        XCTAssertTrue(targets.contains(.computerName), "the numbered generic name is the helper's own")
        XCTAssertTrue(targets.contains(.localHostName))
        XCTAssertTrue(targets.contains(.hostName))
        XCTAssertTrue(targets.contains(.ipconfigVerbose))
        XCTAssertTrue(targets.contains(.cityKey(key("com.apple.TimeZonePref.Last_Selected_City"))))
        XCTAssertEqual(restore.conflicts.map(\.target), [.ipv6(service: "Wi-Fi")], "somebody's own choice is left")
        let back = applied(now, restore.steps)
        XCTAssertEqual(back.locationServices, true)
        XCTAssertEqual(back.names?.computerName, "Anna's MacBook Pro")
        XCTAssertEqual(back.cityKeys?[key("com.apple.preferences.timezone.selected_city")], cityB)
        XCTAssertEqual(back.ipconfigVerbose, true)

        HelperFixes.forget(restore.forget, remaining: record, in: &originals)
        XCTAssertNil(originals.locationServices)
        XCTAssertNil(originals.computerName)
        XCTAssertNil(originals.cityKeys, "every stored city is back")
        XCTAssertNotNil(originals.ipv6Modes["Wi-Fi"], "the conflict stays on record")
    }

    func testOnlyWhatReadsAsItsOriginalIsForgotten() {
        let steps = FixPlan.plan(current: mac, wanted: [.locationServicesOff, .ipconfigVerboseOff], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: mac, in: &originals, at: t0)
        let now = applied(mac, steps)
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        // Read again after the restore: ipconfig is back, Location Services' step did not take.
        var after = now
        after.ipconfigVerbose = true
        XCTAssertEqual(HelperFixes.settled(record: record, current: after), [.ipconfigVerbose])
        XCTAssertTrue(Set(FixPlan.restore(record: record, current: after).forget).contains(.locationServices),
                      "FixPlan lists it for after its step: the helper must not forget it before the step took")
        HelperFixes.forget(HelperFixes.settled(record: record, current: after), remaining: record, in: &originals)
        XCTAssertNil(originals.ipconfigVerbose)
        XCTAssertEqual(originals.locationServices?.value, true)
    }

    func testACityThatWasNotThereBeforeIsNoOriginal() {
        var before = mac
        before.cityKeys = [key("com.apple.TimeZonePref.Last_Selected_City"): cityA]
        let steps = FixPlan.plan(current: before, wanted: [.cityKeysRemoved], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: before, in: &originals, at: t0)
        var now = applied(before, steps)
        // The system wrote the city of the zone it was set to.
        now.cityKeys?[key("com.apple.preferences.timezone.selected_city")] = Data("the disguise's city".utf8)
        let record = HelperFixes.fixRecord(originals: originals, current: now)
        XCTAssertEqual(record.entries.map(\.target), [.cityKey(key("com.apple.TimeZonePref.Last_Selected_City"))])
        let restore = FixPlan.restore(record: record, current: now)
        XCTAssertEqual(restore.steps.map(\.value), [.blob(cityA)])
    }

    func testOnlyTheCitiesStillOnRecordKeepTheBlob() {
        let steps = FixPlan.plan(current: mac, wanted: [.cityKeysRemoved], exitCountry: nil)
        var originals = HelperOriginals()
        HelperFixes.keepOriginals(of: steps, facts: mac, in: &originals, at: t0)
        let record = HelperFixes.fixRecord(originals: originals, current: applied(mac, steps))
        // One of the two put back: the blob stays for the other.
        HelperFixes.forget([.cityKey(key("com.apple.TimeZonePref.Last_Selected_City"))], remaining: record, in: &originals)
        XCTAssertNotNil(originals.cityKeys)
        HelperFixes.forget(record.entries.map(\.target), remaining: record, in: &originals)
        XCTAssertNil(originals.cityKeys)
    }

    func testEachStepBecomesOneCommandWithoutAShell() {
        let steps = FixPlan.plan(current: mac, wanted: all, exitCountry: nil)
        let commands = steps.compactMap(HelperFixes.command(for:))
        XCTAssertEqual(commands.count, steps.count)
        XCTAssertTrue(commands.contains(.locationServices(false)))
        XCTAssertTrue(commands.contains(.cityKey(name: "com.apple.TimeZonePref.Last_Selected_City", value: nil)))
        XCTAssertTrue(commands.contains(.run(path: "/usr/sbin/networksetup", arguments: ["-setv6off", "Wi-Fi"])))
        XCTAssertTrue(commands.contains(.run(path: "/usr/sbin/scutil", arguments: ["--set", "ComputerName", "MacBook Pro"])))
        XCTAssertTrue(commands.contains(.run(path: "/usr/sbin/scutil", arguments: ["--set", "LocalHostName", "MacBook-Pro"])))
        XCTAssertTrue(commands.contains(.run(path: "/usr/sbin/ipconfig", arguments: ["setverbose", "0"])))
        // A name is an argument of its own, whatever it holds.
        let odd = FixStep(fix: .genericComputerName, target: .computerName, original: .text("x"), value: .text("A; rm -rf / #"))
        XCTAssertEqual(HelperFixes.command(for: odd), .run(path: "/usr/sbin/scutil", arguments: ["--set", "ComputerName", "A; rm -rf / #"]))
        // Commands describe themselves without a value.
        XCTAssertFalse(commands.map(\.description).joined().contains("MacBook"))
        XCTAssertFalse(commands.map(\.description).joined().contains("Wi-Fi"))
    }

    // MARK: Where a fix stands

    func testAFixThatTookIsAppliedAndOneThatDidNotCannotOnThisMac() {
        let left = [FixStep(fix: .genericComputerName, target: .computerName, original: .text("a"), value: .text("b"))]
        XCTAssertEqual(HelperFixes.status(of: .genericComputerName, remaining: left, blockers: [], carriedOut: left), .cannotOnThisMac)
        XCTAssertEqual(HelperFixes.status(of: .ipconfigVerboseOff, remaining: left, blockers: [], carriedOut: []), .applied)
        XCTAssertEqual(HelperFixes.status(of: .ipv6OffOnPhysical, remaining: [],
                                          blockers: [FixBlocker(fix: .ipv6OffOnPhysical, reason: .ipv6OnlyNetwork)], carriedOut: []), .pending)
        XCTAssertEqual(HelperFixes.status(of: .cityKeysRemoved, remaining: [],
                                          blockers: [FixBlocker(fix: .cityKeysRemoved, reason: .unreadable)], carriedOut: []), .cannotOnThisMac)
        XCTAssertEqual(HelperFixes.status(of: .automaticZoneOff, remaining: [],
                                          blockers: [FixBlocker(fix: .automaticZoneOff, reason: .retired)], carriedOut: []), .notWanted)
        // Location Services the helper wrote wait for the agent's eyes; already off is applied.
        let written = [FixStep(fix: .locationServicesOff, target: .locationServices, original: .flag(true), value: .flag(false))]
        XCTAssertEqual(HelperFixes.status(of: .locationServicesOff, remaining: [], blockers: [], carriedOut: written), .pending)
        XCTAssertEqual(HelperFixes.status(of: .locationServicesOff, remaining: [], blockers: [], carriedOut: []), .applied)
    }

    func testLocationServicesAreJudgedByTheAgentsReadingWithinTenSeconds() {
        XCTAssertEqual(HelperFixes.locationStatus(writtenAt: t0, agentReading: false, now: t0 + 2), .applied)
        XCTAssertEqual(HelperFixes.locationStatus(writtenAt: t0, agentReading: true, now: t0 + 5), .pending)
        XCTAssertEqual(HelperFixes.locationStatus(writtenAt: t0, agentReading: nil, now: t0 + 10), .pending)
        XCTAssertEqual(HelperFixes.locationStatus(writtenAt: t0, agentReading: true, now: t0 + 10.5), .cannotOnThisMac)
        XCTAssertEqual(HelperFixes.locationStatus(writtenAt: t0, agentReading: nil, now: t0 - 5), .cannotOnThisMac,
                       "a clock set back cannot place the write")
        XCTAssertEqual(HelperFixes.locationStatus(writtenAt: nil, agentReading: true, now: t0), .pending)
    }

    func testAFreshHelperWantsEveryFixOfItsOwn() {
        let state = HelperFixState.initial
        XCTAssertEqual(state.wanted, HelperFixes.helperFixes)
        XCTAssertFalse(state.isWanted(.regionFollowsExit), "the region format is the agent's")
        XCTAssertFalse(state.isWanted(.automaticZoneOff), "retired")
        XCTAssertEqual(Set(state.report.values), [.pending])
    }

    func testLocationServicesOffAsTheAgentReadsThemAreAppliedWhateverWasTriedBefore() {
        XCTAssertEqual(HelperFixes.locationCheck(current: .cannotOnThisMac, writtenAt: nil, agentReading: false, now: t0), .applied,
                       "turned off by hand through the window's one-click way")
        XCTAssertEqual(HelperFixes.locationCheck(current: .pending, writtenAt: t0, agentReading: true, now: t0 + 11), .cannotOnThisMac)
        XCTAssertEqual(HelperFixes.locationCheck(current: .pending, writtenAt: t0, agentReading: true, now: t0 + 3), .pending)
        // Nothing written and on: nothing to say (the lock keeps its reason).
        XCTAssertNil(HelperFixes.locationCheck(current: .cannotOnThisMac, writtenAt: nil, agentReading: true, now: t0))
        XCTAssertNil(HelperFixes.locationCheck(current: .applied, writtenAt: nil, agentReading: nil, now: t0))
    }

    func testACityThatComesBackAfterItWasRemovedIsNoted() {
        let step = FixStep(fix: .cityKeysRemoved, target: .cityKey(key("x")), original: .blob(cityA), value: .absent)
        XCTAssertTrue(HelperFixes.cityKeysReturned(fix: .cityKeysRemoved, before: .applied, steps: [step]))
        // The first removal is no return.
        XCTAssertFalse(HelperFixes.cityKeysReturned(fix: .cityKeysRemoved, before: .pending, steps: [step]))
        XCTAssertFalse(HelperFixes.cityKeysReturned(fix: .cityKeysRemoved, before: nil, steps: [step]))
        XCTAssertFalse(HelperFixes.cityKeysReturned(fix: .cityKeysRemoved, before: .applied, steps: []))
        XCTAssertFalse(HelperFixes.cityKeysReturned(fix: .ipconfigVerboseOff, before: .applied, steps: [step]))
    }

    func testTheStateKeepsOnlyWantedFixesAndReportsTheHelpersOwn() throws {
        var state = HelperFixState()
        state.setWanted([.ipconfigVerboseOff, .locationServicesOff, .ipconfigVerboseOff, .regionFollowsExit])
        XCTAssertEqual(state.wanted, [.locationServicesOff, .regionFollowsExit, .ipconfigVerboseOff])
        state.status[.ipconfigVerboseOff] = .applied
        state.locationWrittenAt = t0
        let report = state.report
        XCTAssertEqual(Set(report.keys), Set(HelperFixes.helperFixes))
        XCTAssertEqual(report[.ipconfigVerboseOff], .applied)
        XCTAssertEqual(report[.locationServicesOff], .pending)
        XCTAssertEqual(report[.genericComputerName], .notWanted)
        XCTAssertNil(report[.regionFollowsExit], "the agent's fix is the agent's to report")

        let decoded = try JSONDecoder().decode(HelperFixState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded, state)
        // What a newer helper wrote and this one does not know is left out.
        let newer = Data(#"{"wanted":["ipconfigVerboseOff","somethingNew"],"status":{"ipconfigVerboseOff":"applied","x":"y","genericComputerName":"applied"}}"#.utf8)
        let read = try JSONDecoder().decode(HelperFixState.self, from: newer)
        XCTAssertEqual(read.wanted, [.ipconfigVerboseOff])
        XCTAssertEqual(read.status, [.ipconfigVerboseOff: .applied])

        state.setWanted([])
        XCTAssertNil(state.locationWrittenAt)
        XCTAssertEqual(state.status, [:])
        XCTAssertFalse("\(state)".contains("ipconfig"))
    }
}

import XCTest
@testable import ZCCore

/// Review of the zone and evidence logic of the engine: zone names, the three carriers and the
/// transitions between them, the epoch log, readable and unreadable environments, the rules in
/// every scope, the labels for apps without a rule, verification and evidence levels, the
/// preconditions of automatic repair, keep-warm gating, and the rows shown to the user.
///
/// Tests named `testZ<n>_...` failed when this review was written; the sentence each one rests on
/// is quoted above it, and each now pins the fix. Every other test pins a rule that had no test of
/// its own.
///
/// What the review found, at the end of the file:
///   Z1  the session variable of an earlier login was taken for this login's
///   Z2  an app was quit, or kept warm, for a zone that cannot be passed to it
///   Z3  an app kept real was called active (even verified) after scope C is entered
///   Z4  a reopen whose completion is overdue still blocked its app
///   Z5  a system zone change made while the tool was not running was never recorded
///   Z13 an address that landed on an external instance in the wrong zone was reported as delivered
///   Z14 UTC and GMT were two zones for the alias table
///   Z15 after a crash a foreign instance was taken for the product of the tool's reopen
///   Z6 to Z12 and Z16 were nits: the documents were silent or ambiguous there.
final class PlannerZonesReviewTests: XCTestCase {

    // MARK: - Helpers

    /// Regular apps nobody has shown to follow a change of the system zone while running.
    private let editor = "com.example.Editor"
    private let viewer = "com.example.Viewer"
    private let keeper = "com.example.Keeper"
    private let fixedApp = "com.example.Fixed"
    private let coldApp = "com.example.Cold"

    /// Arguments the tool would never add: an instance started with them is somebody else's.
    private let foreignArgs = ["--user-data-dir=/tmp/other-profile"]

    private func userLaunch(_ b: BundleID) -> Event {
        .userLaunch(bundleID: b, bundlePath: Sim.path(b), urls: [], args: [])
    }

    /// One planner step whose actions the simulator does not carry out.
    private func step(_ sim: Sim, _ event: Event) -> [Action] {
        Planner.step(&sim.state, config: sim.config, world: sim.world, event: event)
    }

    private func launchRequests(in actions: [Action]) -> [LaunchRequest] {
        actions.compactMap { if case .launch(let request) = $0 { return request } else { return nil } }
    }

    /// Adds an instance with full control over what can be read about it. The caller sends
    /// `.procsChanged` when the planner is meant to notice.
    @discardableResult
    private func add(_ sim: Sim, _ b: BundleID, pid: Int32, start: Timestamp, env: EnvRead,
                     parentIsLaunchd: Bool? = true, extraArgs: [String]? = [], regular: Bool = true) -> ProcKey {
        let key = ProcKey(pid: pid, start: start)
        sim.world.procs.append(Proc(key: key, bundleID: b, bundlePath: Sim.path(b), parentIsLaunchd: parentIsLaunchd,
                                    extraArgs: extraArgs, env: env, isRegularApp: regular))
        return key
    }

    private func verifyKey(_ b: BundleID, _ injection: Injection, version: String = "1.0", build: String = "26A1") -> VerifyKey {
        VerifyKey(bundleID: b, appVersion: version, osBuild: build, injection: injection)
    }

    /// The tool writes TZ and __XPC_TZ into the login session and tells the engine.
    private func writeSessionVariable(_ sim: Sim, _ zone: ZoneID) {
        sim.world.sessionZone = zone
        sim.send(.carrierChanged(.sessionSet(zone)))
    }

    private func revokeSessionVariable(_ sim: Sim) {
        sim.world.sessionZone = nil
        sim.send(.carrierChanged(.sessionUnset))
    }

    /// The user changes the macOS time zone; the driver reports it before anything else.
    private func changeSystemZone(_ sim: Sim, to zone: ZoneID) {
        let from = sim.world.systemZone
        sim.world.systemZone = zone
        sim.send(.carrierChanged(.systemZone(from: from, to: zone)))
    }

    /// Scope C the way the plan enters it: the zone of that moment becomes the home zone, the
    /// user changes the system zone, and only then the carrier is switched.
    private func enterScopeC(_ sim: Sim, zone: ZoneID = "Asia/Tokyo") {
        sim.config.homeZone = sim.world.systemZone
        changeSystemZone(sim, to: zone)
        sim.config.carrier = .system
        sim.send(.configChanged)
    }

    private func actual(_ sim: Sim, _ key: ProcKey) -> ZoneID? {
        guard let p = sim.world.procs.first(where: { $0.key == key }) else { return nil }
        return Planner.actual(p, sim.state, sim.config, sim.world)
    }

    /// A status without its evidence level.
    private func label(_ status: ProcStatus?) -> String {
        switch status {
        case .none: return "gone"
        case .some(.active): return "active"
        case .some(.unmanaged): return "unmanaged"
        case .some(.stale): return "stale"
        case .some(.ineffective): return "ineffective"
        case .some(.external): return "external"
        case .some(.needsRelaunch): return "needsRelaunch"
        }
    }

    private func pendingRelaunch(_ sim: Sim) -> [BundleID] {
        Planner.pendingRelaunch(sim.state, config: sim.config, world: sim.world)
    }

    private func hiddenLaunches(_ sim: Sim) -> [LaunchRequest] { sim.launches.filter(\.hidden) }

    /// What the canary writes about itself: its TZ, the zone Foundation reports with its offset,
    /// and the zone a web view in it reports.
    private func canary(tz: String?, foundation: String, offset: Int, web: String) throws -> CanaryReport {
        func quoted(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
        let json = """
        {"environment": {"TZ": \(quoted(tz)), "__XPC_TZ": \(quoted(tz)), "TZFILE": null},
         "foundation": {"zone": "\(foundation)", "offsetSeconds": \(offset)},
         "libc": {"abbreviation": "ZZZ", "gmtoffSeconds": \(offset)},
         "webkit": {"zone": "\(web)", "offsetMinutes": \(-offset / 60), "error": null},
         "pid": 4321, "parentPid": 1}
        """
        return try XCTUnwrap(CanaryReport.decode(Data(json.utf8)))
    }

    // MARK: - 1. Zone names

    // Plan section 0.3 item 2 and DESIGN section 3, "zone names": a target is always a name this
    // system itself offers; a name given from elsewhere is replaced by the one the system offers.
    func testCanonicalizeOnlyEverAnswersWithANameTheSystemOffersForTheSameZone() {
        let catalog = ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers)
        let tableNames = Set(ZoneLinks.canonical.keys).union(ZoneLinks.canonical.values).union(ZoneLinks.modern.values)
        for name in tableNames.sorted() {
            guard let answer = catalog.canonicalize(name) else { continue }
            XCTAssertEqual(catalog.validate(answer), answer, "\(name) -> \(answer) is not offered by this system")
            XCTAssertTrue(ZoneCatalog.equivalent(answer, name), "\(name) -> \(answer) is another zone")
            XCTAssertEqual(catalog.canonicalize(answer), answer, "\(name) -> \(answer) is not stable")
        }
        for name in catalog.all {
            XCTAssertEqual(catalog.canonicalize(name), name, "a name the system offers is kept as it is")
        }
    }

    // The same rule, for each way a system can offer a zone: several of its names, only an old
    // one, only one that is neither the first of its list nor today's, a name in another region,
    // or none at all.
    func testWhatCanonicalizeAnswersForEachWayASystemCanOfferAZone() {
        // Several names offered: whichever of them was given is kept.
        let several = ZoneCatalog(names: ["Europe/Kyiv", "Europe/Kiev", "Europe/Uzhgorod"])
        for name in ["Europe/Kyiv", "Europe/Kiev", "Europe/Uzhgorod"] {
            XCTAssertEqual(several.canonicalize(name), name)
        }
        // Only a name that is neither the first of its list nor today's.
        let onlyAnOldOne = ZoneCatalog(names: ["Europe/Zaporozhye"])
        XCTAssertEqual(onlyAnOldOne.canonicalize("Europe/Kyiv"), "Europe/Zaporozhye")
        XCTAssertEqual(onlyAnOldOne.canonicalize("Europe/Kiev"), "Europe/Zaporozhye")
        // No "today's name" recorded for the list: its first name comes before its other old names.
        let china = ZoneCatalog(names: ["Asia/Harbin", "Asia/Shanghai"])
        XCTAssertEqual(china.canonicalize("Asia/Chongqing"), "Asia/Shanghai")
        // The name the system offers is in another region.
        XCTAssertEqual(ZoneCatalog(names: ["Asia/Nicosia"]).canonicalize("Europe/Nicosia"), "Asia/Nicosia")
        XCTAssertEqual(ZoneCatalog(names: ["Europe/Istanbul"]).canonicalize("Asia/Istanbul"), "Europe/Istanbul")
        // A legacy name is compared with, never answered with, even when the system lists it.
        XCTAssertNil(ZoneCatalog(names: ["Japan", "PRC", "GMT"]).canonicalize("Asia/Tokyo"))
        // A zone that merely shares its clock is not a substitute.
        XCTAssertNil(ZoneCatalog(names: ["Europe/Berlin"]).canonicalize("Europe/Stockholm"))
        XCTAssertNil(ZoneCatalog(names: ["Asia/Singapore"]).canonicalize("Asia/Kuala_Lumpur"))
        // Nothing of the zone is offered.
        XCTAssertNil(ZoneCatalog(names: ["Asia/Tokyo"]).canonicalize("Europe/Kyiv"))
    }

    // DESIGN section 3: "two names are the same zone exactly when they are in one list". If a list
    // ever joined two zones with different clocks, an app could be called "active" while it shows
    // another time. Checked against the time zone database of the system the tests run on.
    func testNamesInOneListKeepTheSameClockOnThisSystem() {
        let now = Date()
        let moments = [now, now.addingTimeInterval(-182 * 86400), now.addingTimeInterval(182 * 86400)]
        var compared = 0
        for (name, first) in ZoneLinks.canonical.sorted(by: { $0.key < $1.key }) {
            guard let a = TimeZone(identifier: name), let b = TimeZone(identifier: first) else { continue }
            compared += 1
            for moment in moments {
                XCTAssertEqual(a.secondsFromGMT(for: moment), b.secondsFromGMT(for: moment), "\(name) and \(first) at \(moment)")
            }
        }
        XCTAssertGreaterThan(compared, 50, "the system knows too few of the names for this check to mean anything")
    }

    // Plan section 8, verify page, and S2: Chromium reports Europe/Kiev where the target is
    // Europe/Kyiv. The self-check must not call that a failure, nor label it "other".
    func testTheSelfCheckComparesZonesByAliasList() throws {
        let report = try canary(tz: "Europe/Kyiv", foundation: "Europe/Kyiv", offset: 7200, web: "Europe/Kiev")
        let launch = DoctorEvaluator.launchZone(report, target: "Europe/Kiev", targetOffset: 7200, real: "Asia/Calcutta")
        XCTAssertEqual(launch.verdict, .pass)
        XCTAssertEqual(launch.facts, ["env=target", "foundation=target", "libc=target"])
        let web = DoctorEvaluator.webZone(report, control: nil, target: "Europe/Kyiv", targetOffset: 7200, real: "Asia/Calcutta")
        XCTAssertEqual(web.verdict, .pass)
        XCTAssertEqual(web.facts, ["web=target"])
        XCTAssertEqual(DoctorEvaluator.label("Asia/Kolkata", target: "Europe/Kyiv", real: "Asia/Calcutta"), "real")
        XCTAssertEqual(DoctorEvaluator.label("Europe/Stockholm", target: "Europe/Berlin", real: "Asia/Calcutta"), "other")
        let read = DoctorEvaluator.readBack(.readBack, .readable(tz: "Europe/Kiev", hasTZFILE: false),
                                            target: "Europe/Kyiv", real: "Asia/Calcutta", expectTarget: true)
        XCTAssertEqual(read.verdict, .pass)
        XCTAssertNil(DoctorEvaluator.pickTestZone(real: "Japan", offsetSeconds: { _ in 0 }, candidates: ["Asia/Tokyo"]),
                     "another name of the real zone cannot serve as the test zone")
    }

    // MARK: - 2. The rules in every scope

    // Plan section 9: target(b) = nil when the master switch is off or there is no rule; follow ->
    // activeZone; fixed(z) -> z; real -> realZone. launch(): environment = {} when the wanted zone
    // is the carrier zone, otherwise {TZ, __XPC_TZ}. Plan section 5: in scope B "keep real" apps are
    // started with an explicit TZ=<real zone>, in scope C with TZ=<home zone>; in scope C the active
    // zone is the system zone, whatever the manual zone says.
    func testEveryRuleInEveryScopeGetsItsZoneTheWayThePlanSays() throws {
        struct Case {
            let scope: Carrier
            let mode: RuleMode
            let target: ZoneID
            let pinned: ZoneID?
            let evidence: Evidence
        }
        let cases = [
            Case(scope: .none, mode: .follow, target: "Asia/Tokyo", pinned: "Asia/Tokyo", evidence: .injected),
            Case(scope: .none, mode: .fixed("Europe/Kyiv"), target: "Europe/Kyiv", pinned: "Europe/Kyiv", evidence: .injected),
            Case(scope: .none, mode: .real, target: "Asia/Shanghai", pinned: nil, evidence: .native),
            Case(scope: .session, mode: .follow, target: "Asia/Tokyo", pinned: nil, evidence: .injected),
            Case(scope: .session, mode: .fixed("Europe/Kyiv"), target: "Europe/Kyiv", pinned: "Europe/Kyiv", evidence: .injected),
            Case(scope: .session, mode: .real, target: "Asia/Shanghai", pinned: "Asia/Shanghai", evidence: .injected),
            Case(scope: .system, mode: .follow, target: "Asia/Tokyo", pinned: nil, evidence: .presumed),
            Case(scope: .system, mode: .fixed("Europe/Kyiv"), target: "Europe/Kyiv", pinned: "Europe/Kyiv", evidence: .injected),
            Case(scope: .system, mode: .real, target: "Asia/Shanghai", pinned: "Asia/Shanghai", evidence: .injected),
        ]
        for enabled in [true, false] {
            for item in cases {
                let name = "scope \(item.scope.rawValue), rule \(item.mode.text), master switch \(enabled ? "on" : "off")"
                let sim: Sim
                switch item.scope {
                case .none:
                    sim = Sim(manualZone: "Asia/Tokyo", systemZone: "Asia/Shanghai")
                case .session:
                    sim = Sim(manualZone: "Asia/Tokyo", systemZone: "Asia/Shanghai")
                    sim.config.carrier = .session
                case .system:
                    // The manual zone and the last exit-sync result are deliberately something else:
                    // in scope C the active zone is the system zone and nothing but it.
                    sim = Sim(manualZone: "America/Chicago", systemZone: "Asia/Tokyo")
                    sim.config.carrier = .system
                    sim.config.homeZone = "Asia/Shanghai"
                    sim.config.syncEnabled = true
                    sim.state.syncedZone = "Europe/Berlin"
                }
                sim.config.enabled = enabled
                sim.rule(Sim.word, item.mode, enforce: .ask)
                sim.start()
                // With the master switch off the session variable is revoked (plan section 9).
                if item.scope == .session && enabled { writeSessionVariable(sim, "Asia/Tokyo") }

                XCTAssertEqual(sim.row(Sim.word).target, enabled ? item.target : nil, name)
                sim.send(userLaunch(Sim.word))
                let request = try XCTUnwrap(sim.launches.first, name)
                let expected: [String: String] = enabled ? (item.pinned.map { ["TZ": $0, "__XPC_TZ": $0] } ?? [:]) : [:]
                XCTAssertEqual(request.environment, expected, name)
                let key = try XCTUnwrap(sim.instances(Sim.word).first?.key, name)
                XCTAssertEqual(sim.state.ledger[key]?.tz, enabled ? item.pinned : nil, name)
                XCTAssertEqual(sim.status(key), enabled ? .active(item.evidence) : .unmanaged, name)
            }
        }
    }

    // Plan section 9, launch(): "environment = z == carrierZone ? {} : ..."; DESIGN section 3: zones
    // are compared by alias list. When the carrier already gives the wanted zone under another of
    // its names, nothing is injected, and the app is not flagged for it either.
    func testNothingIsInjectedWhenTheCarrierGivesTheWantedZoneUnderAnotherName() throws {
        // Scope A: the system zone itself.
        do {
            let sim = Sim(systemZone: "Asia/Calcutta")
            sim.rule(Sim.word, .fixed("Asia/Kolkata"), enforce: .auto)
            sim.start()
            let cold = sim.coldStart(Sim.word)
            XCTAssertTrue(sim.terminated.isEmpty)
            XCTAssertEqual(sim.status(cold), .active(.native))
        }
        // Scope B: the session variable.
        do {
            let sim = Sim(manualZone: "Asia/Kolkata")
            sim.config.carrier = .session
            sim.rule(Sim.word, .follow, enforce: .ask)
            sim.start()
            writeSessionVariable(sim, "Asia/Calcutta")
            sim.send(userLaunch(Sim.word))
            XCTAssertEqual(sim.launches.first?.environment, [:])
            XCTAssertEqual(sim.row(Sim.word).status, .active(.injected))
        }
        // Scope C: the system zone as the disguise.
        do {
            let sim = Sim(systemZone: "Europe/Kiev")
            sim.config.carrier = .system
            sim.config.homeZone = "Asia/Shanghai"
            sim.rule(Sim.word, .fixed("Europe/Kyiv"), enforce: .ask)
            sim.start()
            sim.send(userLaunch(Sim.word))
            XCTAssertEqual(sim.launches.first?.environment, [:])
            XCTAssertEqual(sim.row(Sim.word).status, .active(.presumed))
            XCTAssertFalse(Planner.warmEligible(Sim.word, sim.state, sim.config, sim.world))
        }
    }

    // Plan section 9, relaunch(): "launch(b, want(b)) ... with the want of that moment; the app is
    // reopened as usual when the rule was deleted or the master switch was turned off: an app this
    // tool quit is always reopened". Master switch off: "intents already made are completed, with
    // the want of the moment of the reopen".
    func testAnAppTheToolQuitComesBackWithTheZoneWantedAtThatMoment() {
        struct Variant {
            let name: String
            let change: (Sim) -> Void
            let pinned: ZoneID?
            let status: String
        }
        let variants = [
            Variant(name: "nothing changes", change: { _ in }, pinned: "Asia/Tokyo", status: "active"),
            Variant(name: "the zone to follow changes", change: { $0.config.manualZone = "Europe/Berlin" },
                    pinned: "Europe/Berlin", status: "active"),
            Variant(name: "the rule becomes 'keep real'", change: { $0.config.rules[Sim.word]?.mode = .real },
                    pinned: nil, status: "active"),
            Variant(name: "the rule is deleted", change: { $0.config.rules[Sim.word] = nil }, pinned: nil, status: "unmanaged"),
            Variant(name: "the master switch is turned off", change: { $0.config.enabled = false }, pinned: nil, status: "unmanaged"),
        ]
        for variant in variants {
            let sim = Sim()
            sim.rule(Sim.word, .follow, enforce: .ask)
            sim.start()
            let old = sim.coldStart(Sim.word)
            sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
            XCTAssertEqual(sim.terminated, [old], variant.name)
            // While the app is still quitting:
            variant.change(sim)
            sim.send(.configChanged)
            sim.advance(10)

            XCTAssertEqual(sim.launches.map(\.environment), [variant.pinned.map { ["TZ": $0, "__XPC_TZ": $0] } ?? [:]], variant.name)
            XCTAssertEqual(sim.instances(Sim.word).count, 1, variant.name)
            XCTAssertEqual(label(sim.instances(Sim.word).first.flatMap { sim.status($0.key) }), variant.status, variant.name)
        }
    }

    // MARK: - 3. The three carriers and the transitions between them

    private struct Zoo {
        let sim: Sim
        /// Short name -> instance.
        let procs: [(name: String, key: ProcKey)]
    }

    /// A browser that follows (started by the tool), an app kept real (started by the tool), an app
    /// with a fixed zone (started by the tool), an app that follows but was started outside the
    /// tool, and two apps without a rule: one nobody has shown to follow a system zone change live
    /// and one of Apple's.
    private func zoo(scope: Carrier, enabled: Bool = true, unreadable: Bool) -> Zoo {
        let sim: Sim
        switch scope {
        case .none, .session: sim = Sim(manualZone: "Asia/Tokyo", systemZone: "Asia/Shanghai")
        case .system: sim = Sim(manualZone: "Asia/Tokyo", systemZone: "Asia/Tokyo")
        }
        if unreadable { sim.envUnreadable = [Sim.chrome, keeper, fixedApp, coldApp, editor, Sim.notes] }
        sim.config.carrier = scope
        if scope == .system { sim.config.homeZone = "Asia/Shanghai" }
        sim.config.enabled = enabled
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.rule(keeper, .real, enforce: .auto)
        sim.rule(fixedApp, .fixed("Europe/Kyiv"), enforce: .auto)
        sim.rule(coldApp, .follow, enforce: .ask)
        sim.start()
        if scope == .session && enabled { writeSessionVariable(sim, "Asia/Tokyo") }
        var procs: [(name: String, key: ProcKey)] = []
        for (name, b) in [("browser", Sim.chrome), ("keeper", keeper), ("fixed", fixedApp)] {
            sim.send(userLaunch(b))
            if let key = sim.instances(b).first?.key { procs.append((name, key)) }
        }
        for (name, b) in [("cold", coldApp), ("editor", editor), ("notes", Sim.notes)] {
            procs.append((name, sim.coldStart(b)))
        }
        sim.advance(100)
        sim.clearActions()
        return Zoo(sim: sim, procs: procs)
    }

    private func orders(_ count: Int) -> [[Int]] {
        if count <= 1 { return [Array(0..<count)] }
        var out: [[Int]] = []
        func extend(_ taken: [Int], _ rest: [Int]) {
            if rest.isEmpty { out.append(taken); return }
            for (index, next) in rest.enumerated() {
                var remaining = rest
                remaining.remove(at: index)
                extend(taken + [next], remaining)
            }
        }
        extend([], Array(0..<count))
        return out
    }

    // Plan section 0.3 item 1: "the result of entering or leaving scope C depended on which of
    // 'configuration changed' and 'system zone changed' arrived first". The same must hold for the
    // session variable and for the master switch: the result is a function of what the processes
    // carry, never of the order of the notifications. Plan section 9, observe(): "zone, rule and
    // scope changes always end in NEEDS_RELAUNCH" - nothing is quit or started because of them.
    //
    // The expected labels come from the formulas of plan section 9 (target, carrierZone, actual).
    // Instances whose zone the plan leaves open after a transition (a process without TZ that was
    // born under another system zone, once scope C is left) are only checked for order independence.
    func testEveryTransitionBetweenCarriersEndsTheSameWhicheverNotificationComesFirst() {
        typealias Notification = (name: String, change: (Sim) -> Void, event: Event)
        struct Transition {
            let name: String
            let from: Carrier
            var enabled = true
            let steps: [Notification]
            let expected: [String: String]
        }
        let setVariable: Notification = ("variable written", { $0.world.sessionZone = "Asia/Tokyo" }, .carrierChanged(.sessionSet("Asia/Tokyo")))
        let dropVariable: Notification = ("variable revoked", { $0.world.sessionZone = nil }, .carrierChanged(.sessionUnset))
        let toTokyo: Notification = ("system zone changed", { $0.world.systemZone = "Asia/Tokyo" },
                                     .carrierChanged(.systemZone(from: "Asia/Shanghai", to: "Asia/Tokyo")))
        let toShanghai: Notification = ("system zone changed back", { $0.world.systemZone = "Asia/Shanghai" },
                                        .carrierChanged(.systemZone(from: "Asia/Tokyo", to: "Asia/Shanghai")))
        func configure(_ name: String, _ change: @escaping (Sim) -> Void) -> Notification { (name, change, .configChanged) }

        let transitions = [
            Transition(name: "A to B", from: .none,
                       steps: [setVariable, configure("scope B configured") { $0.config.carrier = .session }],
                       expected: ["browser": "active", "keeper": "active", "fixed": "active", "cold": "needsRelaunch",
                                  "editor": "stale", "notes": "stale"]),
            Transition(name: "B to A", from: .session,
                       steps: [dropVariable, configure("scope A configured") { $0.config.carrier = .none }],
                       expected: ["browser": "active", "keeper": "active", "fixed": "active", "cold": "active",
                                  "editor": "stale", "notes": "stale"]),
            // The app kept real is left out here: see testZ3.
            Transition(name: "A to C", from: .none,
                       steps: [toTokyo, configure("scope C configured") { $0.config.carrier = .system; $0.config.homeZone = "Asia/Shanghai" }],
                       expected: ["browser": "active", "fixed": "active", "cold": "needsRelaunch", "editor": "stale", "notes": "unmanaged"]),
            Transition(name: "C to A", from: .system,
                       steps: [toShanghai, configure("scope A configured") { $0.config.carrier = .none }],
                       expected: ["browser": "needsRelaunch", "keeper": "active", "fixed": "active", "notes": "unmanaged"]),
            Transition(name: "B to C", from: .session,
                       steps: [dropVariable, toTokyo,
                               configure("scope C configured") { $0.config.carrier = .system; $0.config.homeZone = "Asia/Shanghai" }],
                       expected: ["browser": "active", "keeper": "active", "fixed": "active", "cold": "active",
                                  "editor": "unmanaged", "notes": "unmanaged"]),
            Transition(name: "C to B", from: .system,
                       steps: [toShanghai, setVariable, configure("scope B configured") { $0.config.carrier = .session }],
                       expected: ["browser": "needsRelaunch", "keeper": "active", "fixed": "active", "notes": "stale"]),
            Transition(name: "master switch off in B", from: .session,
                       steps: [dropVariable, configure("switched off") { $0.config.enabled = false }],
                       expected: ["browser": "stale", "keeper": "unmanaged", "fixed": "stale", "cold": "stale",
                                  "editor": "stale", "notes": "stale"]),
            Transition(name: "master switch on in B", from: .session, enabled: false,
                       steps: [setVariable, configure("switched on") { $0.config.enabled = true }],
                       expected: ["browser": "needsRelaunch", "keeper": "active", "fixed": "needsRelaunch", "cold": "needsRelaunch",
                                  "editor": "stale", "notes": "stale"]),
            Transition(name: "master switch off in A", from: .none,
                       steps: [configure("switched off") { $0.config.enabled = false }],
                       expected: ["browser": "stale", "keeper": "unmanaged", "fixed": "stale", "cold": "unmanaged",
                                  "editor": "unmanaged", "notes": "unmanaged"]),
            Transition(name: "master switch off in C", from: .system,
                       steps: [configure("switched off") { $0.config.enabled = false }],
                       expected: ["browser": "unmanaged", "keeper": "stale", "fixed": "stale", "cold": "unmanaged",
                                  "editor": "unmanaged", "notes": "unmanaged"]),
        ]

        for transition in transitions {
            for unreadable in [false, true] {
                var outcomes: [String: [String]] = [:]
                for order in orders(transition.steps.count) {
                    let sequence = order.map { transition.steps[$0].name }.joined(separator: ", then ")
                    let name = "\(transition.name), environment \(unreadable ? "unreadable" : "readable"): \(sequence)"
                    let run = zoo(scope: transition.from, enabled: transition.enabled, unreadable: unreadable)
                    for index in order {
                        run.sim.world.now += 1
                        transition.steps[index].change(run.sim)
                        run.sim.send(transition.steps[index].event)
                    }
                    run.sim.advance(120)

                    XCTAssertTrue(run.sim.terminated.isEmpty, "\(name): a change of scope never quits anything")
                    XCTAssertTrue(run.sim.launches.isEmpty, "\(name): a change of scope never starts anything")
                    for (proc, key) in run.procs {
                        if let expected = transition.expected[proc] {
                            XCTAssertEqual(label(run.sim.status(key)), expected, "\(name): \(proc)")
                        }
                    }
                    // Statuses with their evidence level, and the rows, for the comparison across orders.
                    let statuses = run.procs.map { "\($0.name)=\(String(describing: run.sim.status($0.key)))" }.joined(separator: " ")
                    let rows = Planner.rows(run.sim.state, config: run.sim.config, world: run.sim.world)
                        .map { "\($0.bundleID):\($0.status):\($0.pendingInstances):\($0.externalInstances)" }.joined(separator: " ")
                    outcomes[statuses + " | " + rows, default: []].append(sequence)
                }
                XCTAssertEqual(outcomes.count, 1, "\(transition.name), environment \(unreadable ? "unreadable" : "readable"): "
                               + "the result depends on the order of the notifications: \(outcomes)")
            }
        }
    }

    // Plan section 9: ambient(p) = "the zone in the session variable at the moment p started (from
    // the epoch log, whatever the current scope is)". Between "the variable was written" and "the
    // scope was configured" there is always a moment; a process born in it carries what the session
    // held then, and both orders of the two notifications have to say so.
    func testAProcessBornBetweenTheTwoNotificationsIsJudgedByWhatTheSessionHeldAtItsBirth() {
        for unreadable in [false, true] {
            let name = "environment \(unreadable ? "unreadable" : "readable")"
            func fresh(scope: Carrier) -> Sim {
                let sim = Sim()
                if unreadable { sim.envUnreadable = [editor] }
                sim.config.carrier = scope
                sim.start()
                if scope == .session {
                    writeSessionVariable(sim, "Asia/Tokyo")
                    sim.advance(50)
                }
                return sim
            }
            // Entering scope B, the variable first: the process inherits it.
            do {
                let sim = fresh(scope: .none)
                writeSessionVariable(sim, "Asia/Tokyo")
                sim.advance(2)
                let born = sim.coldStart(editor)
                sim.advance(2)
                sim.config.carrier = .session
                sim.send(.configChanged)
                XCTAssertEqual(sim.status(born), .unmanaged, "\(name): entering, variable first")
            }
            // Entering scope B, the configuration first: there is nothing to inherit yet.
            do {
                let sim = fresh(scope: .none)
                sim.config.carrier = .session
                sim.send(.configChanged)
                sim.advance(2)
                let born = sim.coldStart(editor)
                sim.advance(2)
                writeSessionVariable(sim, "Asia/Tokyo")
                XCTAssertEqual(sim.status(born), .stale, "\(name): entering, configuration first")
            }
            // Leaving scope B, the variable first: the process is born without it.
            do {
                let sim = fresh(scope: .session)
                revokeSessionVariable(sim)
                sim.advance(2)
                let born = sim.coldStart(editor)
                sim.advance(2)
                sim.config.carrier = .none
                sim.send(.configChanged)
                XCTAssertEqual(sim.status(born), .unmanaged, "\(name): leaving, variable first")
            }
            // Leaving scope B, the configuration first: the variable is still there and is inherited.
            do {
                let sim = fresh(scope: .session)
                sim.config.carrier = .none
                sim.send(.configChanged)
                sim.advance(2)
                let born = sim.coldStart(editor)
                sim.advance(2)
                revokeSessionVariable(sim)
                XCTAssertEqual(sim.status(born), .stale, "\(name): leaving, configuration first")
            }
        }
    }

    // MARK: - 4. The epoch log

    // Plan section 9: actual(p) with an unreadable environment = the explicit TZ of the ledger,
    // otherwise ambient(p); ambient(p) = what the session variable held when p started, "whatever
    // the current scope is"; otherwise the system zone.
    func testWithAnUnreadableEnvironmentAProcessIsTakenToHaveWhatTheSessionHeldWhenItWasBorn() {
        let sim = Sim()
        let apps = ["com.example.One", "com.example.Two", "com.example.Three", "com.example.Four"]
        sim.envUnreadable = Set(apps)
        sim.config.carrier = .session
        sim.start()
        let beforeItWasWritten = sim.coldStart(apps[0])
        sim.advance(10)
        writeSessionVariable(sim, "Asia/Tokyo")
        sim.advance(10)
        let whileItWasThere = sim.coldStart(apps[1])
        sim.advance(10)
        revokeSessionVariable(sim)
        sim.advance(10)
        let afterItWasRevoked = sim.coldStart(apps[2])
        sim.advance(10)
        writeSessionVariable(sim, "Europe/Berlin")
        sim.advance(10)
        let afterItWasRewritten = sim.coldStart(apps[3])

        func check(_ scope: String) {
            XCTAssertEqual(actual(sim, beforeItWasWritten), "Asia/Shanghai", scope)
            XCTAssertEqual(actual(sim, whileItWasThere), "Asia/Tokyo", scope)
            XCTAssertEqual(actual(sim, afterItWasRevoked), "Asia/Shanghai", scope)
            XCTAssertEqual(actual(sim, afterItWasRewritten), "Europe/Berlin", scope)
        }
        check("scope B")
        XCTAssertEqual(sim.status(beforeItWasWritten), .stale)
        XCTAssertEqual(sim.status(whileItWasThere), .stale, "it carries the zone of an earlier write")
        XCTAssertEqual(sim.status(afterItWasRewritten), .unmanaged)

        sim.config.carrier = .none
        sim.send(.configChanged)
        check("scope A")
        sim.config.carrier = .system
        sim.config.homeZone = "Asia/Shanghai"
        sim.send(.configChanged)
        check("scope C")
    }

    // Plan section 4: the ledger records "the TZ the tool passed, or 'none passed'". Plan section 9:
    // only an explicit TZ of the ledger counts; an entry without one falls back to ambient(p).
    // Plan section 12: "injected" needs the read-back or the ledger to show the zone; a process the
    // carrier covers is "presumed".
    func testALedgerEntryWithoutAZoneFallsBackToWhatTheCarrierGaveAtBirth() throws {
        let sim = Sim()
        sim.envUnreadable = [Sim.chrome, fixedApp]
        sim.config.carrier = .session
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.rule(fixedApp, .fixed("Europe/Kyiv"), enforce: .ask)
        sim.start()
        writeSessionVariable(sim, "Asia/Tokyo")
        sim.send(userLaunch(Sim.chrome))
        sim.send(userLaunch(fixedApp))
        let inherited = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        let explicit = try XCTUnwrap(sim.instances(fixedApp).first?.key)
        XCTAssertEqual(sim.state.ledger[inherited], LedgerEntry(tz: nil, launchedAt: sim.world.now))
        XCTAssertEqual(sim.state.ledger[explicit]?.tz, "Europe/Kyiv")
        XCTAssertEqual(actual(sim, inherited), "Asia/Tokyo")
        XCTAssertEqual(sim.status(inherited), .active(.presumed), "the ledger shows that no zone was passed")
        XCTAssertEqual(sim.status(explicit), .active(.injected))

        // The variable is rewritten for another zone: the first instance keeps what it inherited.
        sim.advance(10)
        writeSessionVariable(sim, "Europe/Berlin")
        XCTAssertEqual(actual(sim, inherited), "Asia/Tokyo")
        XCTAssertEqual(actual(sim, explicit), "Europe/Kyiv")
    }

    // Plan section 9, scope C: a process not shown to follow the system zone live is taken to have
    // "the system zone of the moment it started". With several changes on record that is the zone
    // the first change after its start replaced. Plan section 0.3 item 1: changes are recorded in
    // every scope, so the history is complete when scope C is entered.
    func testTheZoneAtBirthIsTheOneTheFirstLaterChangeReplaced() {
        let sim = Sim(systemZone: "America/New_York")
        sim.start()
        let first = sim.coldStart(editor)
        sim.advance(100)
        changeSystemZone(sim, to: "Asia/Shanghai")          // scope A: a journey, recorded only
        XCTAssertEqual(actual(sim, first), "Asia/Shanghai", "outside scope C the current zone is taken")
        sim.advance(100)
        let second = sim.coldStart(viewer)
        sim.advance(100)
        enterScopeC(sim, zone: "Asia/Tokyo")
        sim.advance(100)
        let third = sim.coldStart(coldApp)

        XCTAssertEqual(actual(sim, first), "America/New_York")
        XCTAssertEqual(actual(sim, second), "Asia/Shanghai")
        XCTAssertEqual(actual(sim, third), "Asia/Tokyo")
        XCTAssertEqual(sim.status(first), .stale)
        XCTAssertEqual(sim.status(second), .stale)
        XCTAssertEqual(sim.status(third), .unmanaged)
        XCTAssertEqual(sim.state.epochs.count, 2)
    }

    // Plan section 0.2, S10: a process pinned with TZ does not move with the system zone; a process
    // without TZ follows live when it is a native app, Chrome, Firefox or Safari. Plan section 9,
    // scope C: for everything else the zone of its birth is taken, so a managed one shows "needs
    // restart" and one without a rule "still has the old zone". The rule has to give the same answer
    // whether the environment can be read or only the ledger knows what was passed.
    func testALaterChangeOfTheSystemZoneInScopeCByKindOfProcess() throws {
        let pinnedOld = "com.example.PinnedOld"
        for unreadable in [false, true] {
            let name = "environment \(unreadable ? "unreadable" : "readable")"
            let sim = Sim(manualZone: "America/Chicago", systemZone: "Asia/Tokyo")
            if unreadable { sim.envUnreadable = [Sim.chrome, Sim.word, fixedApp, keeper, editor, Sim.notes, viewer] }
            sim.config.carrier = .system
            sim.config.homeZone = "Asia/Shanghai"
            sim.rule(Sim.chrome, .follow, enforce: .auto)
            sim.rule(Sim.word, .follow, enforce: .auto)
            sim.rule(fixedApp, .fixed("Europe/Kyiv"), enforce: .auto)
            sim.rule(keeper, .real, enforce: .auto)
            sim.rule(pinnedOld, .follow, enforce: .auto)
            sim.start()
            var started: [BundleID: ProcKey] = [:]
            for b in [Sim.chrome, Sim.word, fixedApp, keeper] {
                sim.send(userLaunch(b))
                started[b] = try XCTUnwrap(sim.instances(b).first?.key, name)
            }
            // An instance the tool pinned to Tokyo while that was still an explicit zone (scope A).
            let old = add(sim, pinnedOld, pid: 801, start: sim.world.now,
                          env: unreadable ? .unreadable : .readable(tz: "Asia/Tokyo", hasTZFILE: false))
            sim.state.ledger[old] = LedgerEntry(tz: "Asia/Tokyo", launchedAt: sim.world.now)
            sim.send(.procsChanged)
            let plain = sim.coldStart(editor)
            let apple = sim.coldStart(Sim.notes)
            XCTAssertEqual(sim.status(old), .active(.injected), name)
            XCTAssertEqual(sim.status(started[Sim.word]!), .active(.presumed), name)
            sim.advance(100)
            sim.clearActions()

            changeSystemZone(sim, to: "America/New_York")
            sim.advance(100)
            let bornAfter = sim.coldStart(viewer)

            XCTAssertEqual(sim.row(Sim.chrome).target, "America/New_York", "\(name): in scope C the active zone is the system zone")
            XCTAssertEqual(sim.status(started[Sim.chrome]!), .active(.presumed), "\(name): shown to follow live")
            XCTAssertEqual(sim.status(started[Sim.word]!), .needsRelaunch, "\(name): no evidence that it follows")
            XCTAssertEqual(sim.status(started[fixedApp]!), .active(.injected), "\(name): pinned, does not move")
            XCTAssertEqual(sim.status(started[keeper]!), .active(.injected), "\(name): pinned to the home zone")
            XCTAssertEqual(sim.status(old), .needsRelaunch, "\(name): pinned to what is now the wrong zone")
            XCTAssertEqual(sim.status(plain), .stale, name)
            XCTAssertEqual(sim.status(apple), .unmanaged, name)
            XCTAssertEqual(sim.status(bornAfter), .unmanaged, name)
            XCTAssertTrue(sim.terminated.isEmpty, "\(name): a zone change never restarts anything by itself")
        }
    }

    // Plan section 0.3 item 3 and DESIGN section 5, "the rule drawn from S10": native apps, Chrome,
    // Firefox and Safari need no restart after a change of the system zone; Edge counts as Chromium;
    // "for all other apps there is no evidence and a restart is still asked for". The configured
    // set adds to the built-in ones.
    func testWhichAppsCountAsFollowingAChangeOfTheSystemZoneLive() {
        var config = Config(manualZone: "Asia/Tokyo")
        let following = ["com.google.Chrome", "com.google.Chrome.canary", "com.microsoft.edgemac", "org.mozilla.firefox",
                         "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.apple.Notes", "com.apple.mail"]
        let unknown = ["com.microsoft.Word", "com.tinyspeck.slackmacgap", "com.microsoft.VSCode", "app.zonecloak.ZCProbe",
                       "com.applesauce.Editor", "com.google.ChromeRemoteDesktop", "com.example.Editor"]
        for b in following { XCTAssertTrue(Planner.followsLive(b, config), b) }
        for b in unknown { XCTAssertFalse(Planner.followsLive(b, config), b) }
        config.liveFollow = ["com.example.Editor"]
        XCTAssertTrue(Planner.followsLive("com.example.Editor", config))
        XCTAssertFalse(Planner.followsLive("com.example.Editor2", config))
    }

    // MARK: - 5. What can be read about a process

    // Plan section 9, actual(): "when the environment can be read it decides"; the ledger is only
    // the fallback for when it cannot. An entry that says "Tokyo was passed" does not make a
    // process active whose environment shows no TZ.
    func testAReadableEnvironmentOutranksTheLedger() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .auto)
        sim.start()
        let key = add(sim, Sim.word, pid: 811, start: sim.world.now, env: .readable(tz: nil, hasTZFILE: false))
        sim.state.ledger[key] = LedgerEntry(tz: "Asia/Tokyo", launchedAt: sim.world.now)
        sim.send(.procsChanged)
        XCTAssertEqual(actual(sim, key), "Asia/Shanghai")
        XCTAssertEqual(sim.status(key), .needsRelaunch)
        XCTAssertTrue(sim.terminated.isEmpty, "it is in the ledger: flagged, never repaired automatically")
    }

    // Plan section 9: "TZFILE in the environment -> mark the zone as uncertain" (CoreFoundation
    // looks at TZFILE before TZ). A process whose TZ reads right is not called "injected" then.
    // See testZ8 for where the mark used to be lost again.
    func testTZFILETakesTheInjectedLevelAway() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        let plain = add(sim, Sim.chrome, pid: 821, start: sim.world.now, env: .readable(tz: "Asia/Tokyo", hasTZFILE: false))
        sim.send(.procsChanged)
        XCTAssertEqual(sim.status(plain), .active(.injected))
        sim.world.procs = []
        let withFile = add(sim, Sim.chrome, pid: 822, start: sim.world.now, env: .readable(tz: "Asia/Tokyo", hasTZFILE: true))
        sim.send(.procsChanged)
        XCTAssertNotEqual(sim.status(withFile), .active(.injected))
        XCTAssertNotEqual(sim.status(withFile), .active(.verified))
    }

    // MARK: - 6. Apps without a rule

    // Plan section 9, observe(): no target and actual == carrierZone -> UNMANAGED ("not listed, not
    // handled"); otherwise STALE ("still has the old zone", manual restart only). Plan section 9:
    // "STALE lists only regular apps one by one". A restart of such an app starts it with what the
    // carrier gives, that is without any TZ.
    func testAnAppWithoutARuleIsListedOnlyWhileItCarriesAZoneTheCarrierDoesNotGive() {
        let agent = "com.example.Agent"
        let sim = Sim(systemZone: "Asia/Calcutta")
        sim.start()
        let plain = sim.coldStart(editor)
        let sameZoneOtherName = sim.coldStart(coldApp, tz: "Asia/Kolkata")
        let leftOver = sim.coldStart(viewer, tz: "Asia/Tokyo")
        let background = add(sim, agent, pid: 831, start: sim.world.now, env: .readable(tz: "Asia/Tokyo", hasTZFILE: false),
                             regular: false)
        sim.send(.procsChanged)

        XCTAssertEqual(sim.status(plain), .unmanaged)
        XCTAssertEqual(sim.status(sameZoneOtherName), .unmanaged)
        XCTAssertEqual(sim.status(leftOver), .stale)
        XCTAssertEqual(sim.status(background), .stale)
        var rows = Planner.rows(sim.state, config: sim.config, world: sim.world)
        XCTAssertEqual(rows.map(\.bundleID), [viewer], "only the regular app that carries another zone is listed")
        XCTAssertEqual(rows.first?.status, .stale)
        XCTAssertNil(rows.first?.target)
        XCTAssertTrue(pendingRelaunch(sim).isEmpty, "'restart all' is for managed apps")
        sim.advance(120)
        XCTAssertTrue(sim.terminated.isEmpty, "an app without a rule is never restarted automatically")

        sim.send(.userRelaunch(bundleID: viewer, urls: []))
        sim.advance(10)
        XCTAssertEqual(sim.terminated, [leftOver])
        XCTAssertEqual(sim.launches.map(\.environment), [[:]])
        rows = Planner.rows(sim.state, config: sim.config, world: sim.world)
        XCTAssertTrue(rows.isEmpty, "restarted without TZ it reads what every other app reads")
    }

    // MARK: - 7. Verification and evidence

    // Plan section 9, "evidence and verification": results are cached by (bundle id, app version,
    // OS build, injection mode), and "verified" only takes the entry that matches the process.
    // Plan section 12: verified = "the verify page measured the target zone on this app version and
    // this OS build".
    func testVerifiedIsClaimedOnlyForTheSameAppVersionSystemBuildAndInjection() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.rule(Sim.firefox, .follow, enforce: .ask)
        sim.start()
        sim.send(userLaunch(Sim.chrome))
        let key = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        XCTAssertEqual(sim.status(key), .active(.injected))

        let unrelated = [
            verifyKey(Sim.firefox, .explicitEnv),
            verifyKey(Sim.chrome, .explicitEnv, version: "0.9"),
            verifyKey(Sim.chrome, .explicitEnv, build: "26A0"),
            verifyKey(Sim.chrome, .sessionVar),
            verifyKey(Sim.chrome, .systemZone),
            verifyKey(Sim.chrome, .none),
        ]
        for other in unrelated {
            sim.send(.verification(other, .pass))
            XCTAssertEqual(sim.status(key), .active(.injected), "\(other) says nothing about this process")
        }
        sim.send(.verification(verifyKey(Sim.chrome, .explicitEnv), .pass))
        XCTAssertEqual(sim.status(key), .active(.verified))
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.verified))

        sim.world.appVersions[Sim.chrome] = "2.0"
        XCTAssertEqual(sim.status(key), .active(.injected), "the app was updated: nothing has been measured for this version")
        sim.world.appVersions[Sim.chrome] = "1.0"
        sim.world.osBuild = "26B5"
        XCTAssertEqual(sim.status(key), .active(.injected), "the system was updated: nothing has been measured on this build")
    }

    // Plan section 9: "'not effective' and 'verified' only take the entry of the injection mode the
    // process currently has"; INEFFECTIVE "switches automatic repair and keep-warm off".
    func testAFailedVerificationCountsOnlyForTheInjectionItWasMeasuredWith() throws {
        let sim = Sim()
        sim.config.syncEnabled = true
        sim.rule(Sim.chrome, .follow, enforce: .auto, keepWarm: true)
        sim.start()
        sim.advance(5)
        let warm = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        sim.send(.verification(verifyKey(Sim.chrome, .sessionVar), .fail))
        sim.send(.verification(verifyKey(Sim.chrome, .systemZone), .fail))
        sim.send(.verification(verifyKey(Sim.chrome, .explicitEnv, version: "0.9"), .fail))
        XCTAssertEqual(sim.status(warm), .active(.injected), "none of these was measured with an explicit environment on this version")

        sim.send(.verification(verifyKey(Sim.chrome, .explicitEnv), .fail))
        XCTAssertEqual(sim.status(warm), .ineffective)
        XCTAssertEqual(sim.row(Sim.chrome).status, .ineffective)
        XCTAssertTrue(pendingRelaunch(sim).isEmpty, "a restart would use the same injection again")

        // The instance goes away: nothing is kept warm, and a cold start is not repaired.
        sim.advance(600)
        sim.clearActions()
        sim.exit(warm)
        sim.advance(60)
        XCTAssertTrue(sim.exitChecks.isEmpty)
        XCTAssertTrue(sim.launches.isEmpty)
        let cold = sim.coldStart(Sim.chrome)
        sim.advance(30)
        XCTAssertTrue(sim.terminated.isEmpty)
        XCTAssertEqual(sim.status(cold), .ineffective, "what a restart would do is known not to work")
    }

    // Plan section 9: "when nothing is injected (the target is what the process reads anyway) no
    // verification is done". No cached result, good or bad, changes how such a process is shown.
    func testWithNothingToInjectThereIsNothingToVerify() {
        let sim = Sim()
        sim.rule(Sim.word, .real, enforce: .auto)
        sim.start()
        let cold = sim.coldStart(Sim.word)
        XCTAssertEqual(sim.status(cold), .active(.native))
        for result in [VerifyResult.fail, .pass] {
            for injection in [Injection.none, .explicitEnv, .sessionVar, .systemZone] {
                sim.send(.verification(verifyKey(Sim.word, injection), result))
            }
            XCTAssertEqual(sim.status(cold), .active(.native), "after \(result) for every injection mode")
        }
        XCTAssertTrue(sim.terminated.isEmpty)
    }

    // Plan section 12: injected = "the environment read-back or the ledger shows the process was
    // born with the target zone"; presumed = "covered by the carrier of scope B or C, no direct
    // evidence". A verification measured with one injection mode says nothing about a process that
    // got its zone another way. Plan section 9: a failed explicit-environment verification points
    // to scope C, where the app is covered by the system zone and not "not effective".
    func testEvidenceSaysHowTheZoneOfThisProcessIsKnown() throws {
        // Scope B, inherited from the session.
        for unreadable in [false, true] {
            let sim = Sim()
            if unreadable { sim.envUnreadable = [Sim.chrome] }
            sim.config.carrier = .session
            sim.rule(Sim.chrome, .follow, enforce: .ask)
            sim.start()
            writeSessionVariable(sim, "Asia/Tokyo")
            sim.advance(5)
            let cold = sim.coldStart(Sim.chrome)
            let base: Evidence = unreadable ? .presumed : .injected
            XCTAssertEqual(sim.status(cold), .active(base), "unreadable=\(unreadable)")
            sim.send(.verification(verifyKey(Sim.chrome, .explicitEnv), .pass))
            XCTAssertEqual(sim.status(cold), .active(base), "unreadable=\(unreadable): measured with an explicit environment")
            sim.send(.verification(verifyKey(Sim.chrome, .explicitEnv), .fail))
            XCTAssertEqual(sim.status(cold), .active(base), "unreadable=\(unreadable): this process does not depend on an explicit environment")
            sim.send(.verification(verifyKey(Sim.chrome, .sessionVar), .pass))
            XCTAssertEqual(sim.status(cold), .active(.verified), "unreadable=\(unreadable)")
        }
        // Scope C, covered by the system zone.
        do {
            let sim = Sim(systemZone: "Asia/Tokyo")
            sim.config.carrier = .system
            sim.config.homeZone = "Asia/Shanghai"
            sim.rule(Sim.chrome, .follow, enforce: .auto)
            sim.start()
            let cold = sim.coldStart(Sim.chrome)
            XCTAssertEqual(sim.status(cold), .active(.presumed))
            sim.send(.verification(verifyKey(Sim.chrome, .explicitEnv), .fail))
            XCTAssertEqual(sim.status(cold), .active(.presumed), "scope C is the way out when the explicit environment does not work")
            sim.send(.verification(verifyKey(Sim.chrome, .systemZone), .pass))
            XCTAssertEqual(sim.status(cold), .active(.verified))
            XCTAssertTrue(sim.terminated.isEmpty)
        }
        // Scope A, started by the tool without any TZ because the rule wants the system zone: the
        // ledger shows that nothing was passed, even though the environment cannot be read.
        do {
            let sim = Sim()
            sim.envUnreadable = [Sim.word]
            sim.rule(Sim.word, .real, enforce: .ask)
            sim.start()
            sim.send(userLaunch(Sim.word))
            XCTAssertEqual(sim.row(Sim.word).status, .active(.native))
        }
    }

    // MARK: - 8. Automatic repair

    // Plan section 13, "the 27.3 rule": above the highest system CI has tested, automatic repair is
    // enabled for an app only after one restart on this Mac that the user triggered and that went
    // cleanly, and only "for this app x system build".
    func testAboveTheTestedSystemsAutomaticRepairWaitsForOneCleanManualRestartPerBuild() throws {
        let sim = Sim()
        sim.world.autoNeedsLocalProof = true
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.rule(Sim.firefox, .follow, enforce: .auto)
        sim.start()
        let first = sim.coldStart(Sim.chrome)
        sim.advance(30)
        XCTAssertTrue(sim.terminated.isEmpty)
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(10)
        XCTAssertEqual(sim.terminated, [first])
        XCTAssertEqual(sim.state.autoProven, ["\(Sim.chrome)|26A1"])

        // Quit by the user and started from the Dock again: now it is repaired by itself.
        var own = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        sim.exit(own)
        sim.advance(400)
        let second = sim.coldStart(Sim.chrome)
        XCTAssertEqual(sim.terminated, [first, second])
        sim.advance(10)
        // The proof is for that app only.
        let other = sim.coldStart(Sim.firefox)
        sim.advance(30)
        XCTAssertEqual(sim.terminated, [first, second])
        XCTAssertEqual(sim.status(other), .needsRelaunch)

        // After a system update the proof has to be given again.
        sim.world.osBuild = "26B5"
        own = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        sim.exit(own)
        sim.advance(400)
        let third = sim.coldStart(Sim.chrome)
        sim.advance(30)
        XCTAssertEqual(sim.terminated, [first, second])
        XCTAssertEqual(sim.status(third), .needsRelaunch)
    }

    // Plan section 13, "the 27.3 rule": "any real terminate() failure demotes the app to ask" - on a
    // system CI has tested as well - and a clean restart the user triggers gives it back.
    func testARefusedQuitTakesAutomaticRepairAwayUntilACleanManualRestart() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .auto)
        sim.refusesQuit = [Sim.chrome]
        sim.start()
        let first = sim.coldStart(Sim.chrome)
        XCTAssertEqual(sim.terminated, [first])
        sim.send(.terminateRefused(first))
        sim.exit(first)                 // the user quits it by hand; the tool still reopens it
        sim.advance(10)
        XCTAssertEqual(sim.launches.count, 1)
        sim.refusesQuit = []

        var own = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        sim.exit(own)
        sim.advance(400)
        let second = sim.coldStart(Sim.chrome)
        sim.advance(30)
        XCTAssertEqual(sim.terminated, [first], "demoted: only flagged from now on")
        XCTAssertEqual(sim.status(second), .needsRelaunch)

        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(10)
        XCTAssertEqual(sim.terminated, [first, second])
        XCTAssertTrue(sim.state.autoDemoted.isEmpty)
        own = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        sim.exit(own)
        sim.advance(400)
        let third = sim.coldStart(Sim.chrome)
        XCTAssertEqual(sim.terminated, [first, second, third], "a clean restart by the user restores automatic repair")
    }

    // MARK: - 9. Keep-warm

    // Plan section 9, keep-warm: 30 s after the last instance of the app exited, and at tool start,
    // an instance is started hidden - but only after "one echo made now for this hidden launch"
    // found a non-local exit. The launch carries the zone like any other.
    func testKeepWarmWaitsThirtySecondsAndAsksForAFreshExitCheckEveryTime() throws {
        let sim = Sim()
        sim.config.syncEnabled = true
        sim.rule(Sim.chrome, .follow, enforce: .ask, keepWarm: true)
        sim.start()
        XCTAssertEqual(sim.exitChecks, [Sim.chrome], "at tool start an app that is not running is checked at once")
        XCTAssertEqual(sim.launches.count, 1)
        XCTAssertEqual(sim.launches.first?.hidden, true)
        XCTAssertEqual(sim.launches.first?.environment, ["TZ": "Asia/Tokyo", "__XPC_TZ": "Asia/Tokyo"])
        let warm = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        XCTAssertEqual(sim.state.ledger[warm]?.warm, true)
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))

        sim.advance(600)
        sim.clearActions()
        sim.exit(warm)
        sim.advance(29)
        XCTAssertTrue(sim.exitChecks.isEmpty, "not before 30 s have passed")
        XCTAssertTrue(sim.launches.isEmpty)
        sim.advance(2)
        XCTAssertEqual(sim.exitChecks, [Sim.chrome], "a new check for this launch, not the answer of the last one")
        XCTAssertEqual(hiddenLaunches(sim).count, 1)
    }

    // Plan section 9, keep-warm: "off by default, and requires exit sync"; a hidden launch needs
    // all of: enabled for the app, target != nil and != carrierZone, exit confirmed ("cannot be
    // determined or timed out -> no launch"). Plan section 9: master switch off stops keep-warm.
    func testKeepWarmStaysOffUnlessEveryConditionHolds() {
        struct Variant {
            let name: String
            let prepare: (Sim) -> Void
            var exitChecked = false
        }
        let variants = [
            Variant(name: "exit sync is off", prepare: { $0.config.syncEnabled = false }),
            Variant(name: "keep-warm is not enabled for the app", prepare: { $0.config.rules[Sim.chrome]?.keepWarm = false }),
            Variant(name: "the master switch is off", prepare: { $0.config.enabled = false }),
            Variant(name: "the rule wants what every app reads anyway", prepare: { $0.config.rules[Sim.chrome]?.mode = .real }),
            Variant(name: "the exit check does not confirm a non-local exit", prepare: { $0.exitConfirmed = false }, exitChecked: true),
        ]
        for variant in variants {
            let sim = Sim()
            sim.config.syncEnabled = true
            sim.rule(Sim.chrome, .follow, enforce: .ask, keepWarm: true)
            variant.prepare(sim)
            sim.start()
            sim.advance(5)
            // Once more after a quit by the user.
            let own = sim.coldStart(Sim.chrome, tz: "Asia/Tokyo")
            sim.advance(300)
            sim.exit(own)
            sim.advance(120)
            XCTAssertTrue(sim.launches.isEmpty, variant.name)
            XCTAssertEqual(sim.exitChecks.isEmpty, !variant.exitChecked, variant.name)
            XCTAssertTrue(sim.instances(Sim.chrome).isEmpty, variant.name)
        }
        // Scope B: the carrier gives the followed zone to every start, so there is nothing to keep warm.
        let sim = Sim()
        sim.config.syncEnabled = true
        sim.config.carrier = .session
        sim.world.sessionZone = "Asia/Tokyo"
        sim.rule(Sim.chrome, .follow, enforce: .ask, keepWarm: true)
        sim.start()
        sim.advance(120)
        XCTAssertTrue(sim.exitChecks.isEmpty)
        XCTAssertTrue(sim.launches.isEmpty)
    }

    // Plan section 9, keep-warm: paused = "twice in a row you quit it within 2 minutes after it was
    // warmed ... until your next manual start".
    func testTwoQuickQuitsPauseKeepWarmUntilTheUserStartsTheAppThroughTheTool() throws {
        let sim = Sim()
        sim.config.syncEnabled = true
        sim.rule(Sim.chrome, .follow, enforce: .ask, keepWarm: true)
        sim.start()
        sim.advance(5)
        sim.exit(try XCTUnwrap(sim.instances(Sim.chrome).first?.key))       // quick quit number one
        sim.advance(40)
        XCTAssertEqual(hiddenLaunches(sim).count, 2, "one quick quit does not pause anything")
        XCTAssertFalse(sim.row(Sim.chrome).keepWarmPaused)
        sim.exit(try XCTUnwrap(sim.instances(Sim.chrome).first?.key))       // quick quit number two
        sim.advance(600)
        XCTAssertEqual(hiddenLaunches(sim).count, 2)
        XCTAssertTrue(sim.instances(Sim.chrome).isEmpty)
        XCTAssertTrue(sim.row(Sim.chrome).keepWarmPaused)
        XCTAssertEqual(sim.row(Sim.chrome).status, .notRunning)

        sim.send(userLaunch(Sim.chrome))
        XCTAssertFalse(sim.row(Sim.chrome).keepWarmPaused)
        sim.advance(600)
        sim.exit(try XCTUnwrap(sim.instances(Sim.chrome).first?.key))
        sim.advance(40)
        XCTAssertEqual(hiddenLaunches(sim).count, 3, "keep-warm is back")
    }

    // The same sentence, the other way round: a warmed instance the user keeps for longer than two
    // minutes ends the run of quick quits.
    func testAWarmInstanceThatIsKeptResetsTheCountOfQuickQuits() throws {
        let sim = Sim()
        sim.config.syncEnabled = true
        sim.rule(Sim.chrome, .follow, enforce: .ask, keepWarm: true)
        sim.start()
        sim.advance(5)
        sim.exit(try XCTUnwrap(sim.instances(Sim.chrome).first?.key))       // quick
        sim.advance(40)
        sim.advance(400)
        sim.exit(try XCTUnwrap(sim.instances(Sim.chrome).first?.key))       // kept for much longer than two minutes
        sim.advance(40)
        sim.exit(try XCTUnwrap(sim.instances(Sim.chrome).first?.key))       // quick again, but not "twice in a row"
        sim.advance(40)
        XCTAssertFalse(sim.row(Sim.chrome).keepWarmPaused)
        XCTAssertEqual(sim.instances(Sim.chrome).count, 1)
    }

    // Plan section 9, guard: "keep-warm is counted separately". With the default timing the pause
    // after two quick quits always comes first; with a shorter "quick" limit the counter of its own
    // is what stops a loop, and it neither uses nor touches the counter of automatic repair.
    func testKeepWarmHasALoopCounterOfItsOwn() throws {
        let sim = Sim()
        sim.config.syncEnabled = true
        sim.config.timing.keepWarmQuickQuit = 1
        sim.config.timing.keepWarmDelay = 5
        sim.rule(Sim.chrome, .follow, enforce: .auto, keepWarm: true)
        sim.start()
        sim.advance(10)
        sim.exit(try XCTUnwrap(sim.instances(Sim.chrome).first?.key))
        sim.advance(10)
        XCTAssertEqual(hiddenLaunches(sim).count, 2)
        sim.exit(try XCTUnwrap(sim.instances(Sim.chrome).first?.key))
        sim.advance(60)
        XCTAssertEqual(hiddenLaunches(sim).count, 2, "the third warm start inside the window is refused")
        XCTAssertTrue(sim.state.guardState.warmPaused.contains(Sim.chrome))
        XCTAssertTrue(sim.state.guardState.warmQuickQuits.isEmpty, "these were not quick quits")
        XCTAssertTrue(sim.state.guardState.autoStarts.isEmpty)
        XCTAssertFalse(sim.state.guardState.paused.contains(Sim.chrome))

        // Automatic repair still works for the app: its own counter is untouched.
        let cold = sim.coldStart(Sim.chrome)
        XCTAssertEqual(sim.terminated, [cold])
    }

    // Plan section 9: the exit is confirmed by "one echo made now for this hidden launch". An
    // answer that arrives when the app has meanwhile been started by somebody else, or after the
    // tool was asked to quit, starts nothing.
    func testAnExitCheckAnswerIsDroppedWhenTheAppIsRunningOrTheToolIsLeaving() {
        func asked() -> Sim {
            let sim = Sim()
            sim.config.syncEnabled = true
            sim.rule(Sim.chrome, .follow, enforce: .ask, keepWarm: true)
            sim.world.toolStart = sim.world.now
            let produced = step(sim, .toolStarted(afterCrash: false))
            XCTAssertTrue(produced.contains(.requestExitCheck(Sim.chrome)))
            return sim
        }
        // The control: answered at once, the hidden launch is issued.
        do {
            let sim = asked()
            XCTAssertEqual(launchRequests(in: step(sim, .exitChecked(bundleID: Sim.chrome, confirmed: true))).map(\.hidden), [true])
        }
        // The user started the app before the answer came.
        do {
            let sim = asked()
            sim.world.now += 3
            add(sim, Sim.chrome, pid: 841, start: sim.world.now, env: .readable(tz: nil, hasTZFILE: false))
            _ = step(sim, .procsChanged)
            sim.world.now += 1
            XCTAssertTrue(launchRequests(in: step(sim, .exitChecked(bundleID: Sim.chrome, confirmed: true))).isEmpty)
        }
        // The tool was asked to quit before the answer came.
        do {
            let sim = asked()
            _ = step(sim, .beginShutdown)
            XCTAssertTrue(launchRequests(in: step(sim, .exitChecked(bundleID: Sim.chrome, confirmed: true))).isEmpty)
        }
        // An answer nobody asked for.
        do {
            let sim = Sim()
            sim.config.syncEnabled = true
            sim.rule(Sim.chrome, .follow, enforce: .ask, keepWarm: true)
            XCTAssertTrue(launchRequests(in: step(sim, .exitChecked(bundleID: Sim.chrome, confirmed: true))).isEmpty)
        }
    }

    // Plan section 9: the tool being asked to quit "stops keep-warm". DESIGN section 3: a tool that
    // is about to exit starts nothing new.
    func testNothingIsKeptWarmOnceTheToolWasAskedToQuit() throws {
        let sim = Sim()
        sim.config.syncEnabled = true
        sim.rule(Sim.chrome, .follow, enforce: .ask, keepWarm: true)
        sim.start()
        sim.advance(600)
        let warm = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        sim.clearActions()
        sim.send(.beginShutdown)
        sim.exit(warm)
        sim.advance(120)
        XCTAssertTrue(sim.exitChecks.isEmpty)
        XCTAssertTrue(sim.launches.isEmpty)
    }

    // MARK: - 10. Rows

    // Plan section 12: "with several instances of one app the row shows the state of the main
    // instance and notes 'N more instances pending' or 'external instance'". Plan section 9,
    // observe(): an instance that is not in the ledger and not an ordinary start is EXTERNAL only
    // while the app has another instance. Every combination of up to two instances of each kind.
    func testRowCountsForEveryCombinationOfInstanceKinds() {
        var pid: Int32 = 900
        for ownRight in 0...2 {
            for coldWrong in 0...2 {
                for foreignWrong in 0...2 {
                    for foreignRight in 0...2 {
                        let sim = Sim()
                        sim.rule(Sim.chrome, .follow, enforce: .ask)
                        let t = sim.world.now
                        func next() -> Int32 { pid += 1; return pid }
                        // The foreign instances come first, so that the row cannot owe its status to list order.
                        for _ in 0..<foreignWrong {
                            add(sim, Sim.chrome, pid: next(), start: t, env: .readable(tz: nil, hasTZFILE: false),
                                parentIsLaunchd: false, extraArgs: foreignArgs)
                        }
                        for _ in 0..<coldWrong {
                            add(sim, Sim.chrome, pid: next(), start: t, env: .readable(tz: nil, hasTZFILE: false))
                        }
                        for _ in 0..<foreignRight {
                            add(sim, Sim.chrome, pid: next(), start: t, env: .readable(tz: "Asia/Tokyo", hasTZFILE: false),
                                parentIsLaunchd: false, extraArgs: foreignArgs)
                        }
                        for _ in 0..<ownRight {
                            let key = add(sim, Sim.chrome, pid: next(), start: t, env: .readable(tz: "Asia/Tokyo", hasTZFILE: false))
                            sim.state.ledger[key] = LedgerEntry(tz: "Asia/Tokyo", launchedAt: t)
                        }
                        let total = ownRight + coldWrong + foreignWrong + foreignRight
                        let name = "own \(ownRight), cold \(coldWrong), foreign wrong \(foreignWrong), foreign right \(foreignRight)"
                        let row = sim.row(Sim.chrome)

                        // A foreign instance in the wrong zone is external unless it is the only instance.
                        let external = total > 1 ? foreignWrong : 0
                        let toRestart = coldWrong + (total == 1 ? foreignWrong : 0)
                        XCTAssertEqual(row.externalInstances, external, name)
                        if total == 0 {
                            XCTAssertEqual(row.status, .notRunning, name)
                            XCTAssertEqual(row.pendingInstances, 0, name)
                        } else if ownRight + foreignRight > 0 {
                            XCTAssertEqual(row.status, .active(.injected), name)
                            XCTAssertEqual(row.pendingInstances, toRestart, name)
                        } else if toRestart > 0 {
                            XCTAssertEqual(row.status, .needsRelaunch, name)
                            XCTAssertEqual(row.pendingInstances, toRestart - 1, name)
                        } else {
                            // Only external instances: what the row calls the app then is not specified.
                            XCTAssertEqual(row.pendingInstances, 0, name)
                        }
                        // The restart button is there whenever an instance the tool would quit is in the
                        // wrong zone: the only kind left, or next to instances that are right.
                        XCTAssertEqual(pendingRelaunch(sim) == [Sim.chrome], toRestart > 0, name)
                    }
                }
            }
        }
    }

    // MARK: - 11. The driver

    // DESIGN section 3 and plan section 0.3 item 1: a change of the system zone is recorded in every
    // scope, before anything is judged against the new zone. The driver notices it by itself.
    func testTheDriverRecordsAChangeOfTheSystemZoneBeforeAnythingIsJudgedAgainstIt() {
        for scope in [Carrier.none, .system] {
            let platform = ReviewPlatform(systemZone: "Asia/Tokyo")
            var config = Config(manualZone: "Asia/Tokyo")
            config.carrier = scope
            config.homeZone = scope == .system ? "Asia/Shanghai" : nil
            config.rules[Sim.word] = Rule(mode: .follow)
            platform.snap.procs = [platform.plainProcess(Sim.word, startedAgo: 500)]
            let driver = EngineDriver(platform: platform, config: config, state: EngineState(), save: { _ in })
            driver.start()
            XCTAssertTrue(driver.state.epochs.isEmpty)

            platform.clock += 100
            platform.snap.systemZone = "America/New_York"
            driver.refresh()
            XCTAssertEqual(driver.state.epochs.map(\.event), [.systemZone(from: "Asia/Tokyo", to: "America/New_York")], scope.rawValue)
            XCTAssertEqual(driver.state.epochs.first?.time, platform.clock, scope.rawValue)
            // In scope C the app has not been shown to follow the change; in scope A its rule now asks for another zone.
            XCTAssertEqual(driver.rows().map(\.status), [.needsRelaunch], scope.rawValue)
        }
    }

    // MARK: - Defects found by the review, fixed since

    // Z1. Plan section 4: "epoch log: the time and zone of every write or revoke of the session
    // variable in scope B; cleared at login". Plan section 9, scope B: "at every login the tool
    // writes it again first ...; apps started before that are listed as STALE", and tool start:
    // the relaxed age limit exists to repair "apps the system restored at login".
    //
    // Nothing clears the log, and a logout does not revoke the variable through the tool, so the
    // last entry of the previous login still says "set". An app the system restored at login,
    // before the tool wrote the variable again, has no TZ; when its environment cannot be read it
    // is taken to carry the old session's zone: not listed, not repaired, shown as "active".
    func testZ1_theSessionVariableOfAnEarlierLoginIsNotTakenForThisLogin() {
        for unreadable in [false, true] {
            let name = "environment \(unreadable ? "unreadable" : "readable")"
            let sim = Sim()
            sim.config.carrier = .session
            sim.rule(Sim.word, .follow, enforce: .ask)
            let t = sim.world.now
            // What the previous login session left on disk: written, never revoked.
            sim.state.epochs = [EpochEntry(time: t - 50_000, event: .sessionSet("Asia/Tokyo"))]
            // This login began a minute ago. The system restored two apps before the tool was running.
            sim.world.loginTime = t - 60
            sim.world.sessionZone = nil
            let env: EnvRead = unreadable ? .unreadable : .readable(tz: nil, hasTZFILE: false)
            let restoredWithRule = add(sim, Sim.word, pid: 501, start: t - 40, env: env)
            let restoredWithoutRule = add(sim, editor, pid: 502, start: t - 40, env: env)
            sim.start()
            writeSessionVariable(sim, "Asia/Tokyo")         // the tool writes the variable for this login

            XCTAssertEqual(sim.status(restoredWithRule), .needsRelaunch, "\(name): it was born before the variable existed in this session")
            XCTAssertEqual(sim.status(restoredWithoutRule), .stale, "\(name): plan section 9, scope B")
        }
    }

    // Z1, the worst case of it: with a session-variable verification on record the same app is
    // shown as "active - verified", although nothing at all reached it.
    func testZ1_anAppRestoredAtLoginIsNeverShownAsVerified() {
        let sim = Sim()
        sim.envUnreadable = [Sim.chrome]
        sim.config.carrier = .session
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        let t = sim.world.now
        sim.state.epochs = [EpochEntry(time: t - 50_000, event: .sessionSet("Asia/Tokyo"))]
        sim.state.verify[verifyKey(Sim.chrome, .sessionVar)] = .pass
        sim.world.loginTime = t - 60
        sim.world.sessionZone = nil
        let restored = add(sim, Sim.chrome, pid: 503, start: t - 40, env: .unreadable)
        sim.start()
        writeSessionVariable(sim, "Asia/Tokyo")
        XCTAssertNotEqual(sim.status(restored), .active(.verified))
        XCTAssertNotEqual(sim.row(Sim.chrome).status, .active(.verified))
    }

    // Z1, and what it does rather than says: an app kept real that the system restored at login has
    // no TZ and is exactly as its rule wants it. Taken to carry the old session's zone it "needs a
    // restart", and because the tool started with the login the age limit is relaxed for it: it is
    // quit and reopened for nothing.
    func testZ1_anAppKeptRealIsNotQuitAtLoginForAVariableItNeverHad() {
        let sim = Sim()
        sim.envUnreadable = [Sim.word]
        sim.config.carrier = .session
        sim.rule(Sim.word, .real, enforce: .auto)
        let t = sim.world.now
        sim.state.epochs = [EpochEntry(time: t - 50_000, event: .sessionSet("Asia/Tokyo"))]
        sim.world.loginTime = t - 60
        sim.world.sessionZone = nil
        let restored = add(sim, Sim.word, pid: 504, start: t - 40, env: .unreadable)
        sim.start()
        writeSessionVariable(sim, "Asia/Tokyo")
        sim.advance(30)
        XCTAssertTrue(sim.terminated.isEmpty, "it was born without the variable, which is what 'keep real' asks for")
        XCTAssertEqual(sim.instances(Sim.word).map(\.key), [restored])
    }

    // Z2. DESIGN section 3: "only a Region/City name can be put into an app's environment" - the
    // launch drops anything else and starts the app without a zone. The rest of the engine does not
    // know that: it still calls the app "needs restart", still repairs it automatically, and still
    // keeps it warm. Each of these quits or starts the app for a zone it then does not get.
    //
    // This needs no hand-edited file: macOS accepts GMT as the system zone (DESIGN section 5, S2c),
    // the plan records the system zone of the moment as the home zone when scope C is entered
    // (section 9), and "keep real" apps are pinned to it (section 5).
    func testZ2_anAppIsNotQuitForAZoneThatCannotBePassedToIt() {
        struct Variant {
            let name: String
            let make: () -> Sim
        }
        let variants = [
            Variant(name: "scope C, home zone GMT, app kept real", make: {
                let sim = Sim(systemZone: "Asia/Tokyo")
                sim.config.carrier = .system
                sim.config.homeZone = "GMT"
                sim.rule(Sim.word, .real, enforce: .auto)
                return sim
            }),
            Variant(name: "scope B, system zone GMT, app kept real", make: {
                let sim = Sim(systemZone: "GMT")
                sim.config.carrier = .session
                sim.world.sessionZone = "Asia/Tokyo"
                sim.state.epochs = [EpochEntry(time: sim.world.now - 100, event: .sessionSet("Asia/Tokyo"))]
                sim.rule(Sim.word, .real, enforce: .auto)
                return sim
            }),
            Variant(name: "scope A, a rule edited by hand to GMT+8", make: {
                let sim = Sim()
                sim.rule(Sim.word, .fixed("GMT+8"), enforce: .auto)
                return sim
            }),
        ]
        for variant in variants {
            let sim = variant.make()
            sim.start()
            let cold = sim.coldStart(Sim.word)
            sim.advance(30)
            // Either the app is left alone, or it comes back with the zone it was quit for.
            XCTAssertFalse(sim.launches.contains { $0.environment.isEmpty },
                           "\(variant.name): quit and reopened exactly as it was (\(sim.terminated.count) quit)")
            if sim.launches.isEmpty {
                XCTAssertEqual(sim.instances(Sim.word).map(\.key), [cold], variant.name)
            }
            XCTAssertFalse(pendingRelaunch(sim).contains(Sim.word),
                           "\(variant.name): a restart that changes nothing is still offered")
        }
    }

    // Z2, keep-warm: plan section 4, "keep-warm ... so that later links and Dock clicks land on an
    // instance in the right zone". With a zone that cannot be passed the hidden instance is started
    // in the wrong one, and the links land there.
    func testZ2_nothingIsKeptWarmInTheWrongZone() {
        let sim = Sim(systemZone: "Asia/Tokyo")
        sim.config.carrier = .system
        sim.config.homeZone = "GMT"
        sim.config.syncEnabled = true
        sim.rule(Sim.word, .real, enforce: .ask, keepWarm: true)
        sim.start()
        sim.advance(5)
        XCTAssertFalse(sim.launches.contains { $0.hidden && $0.environment.isEmpty },
                       "a hidden instance was started without the zone the rule asks for")
    }

    // Z3. Plan section 9, scope C: for a process without explicit TZ that has not been shown to
    // follow the system zone live, "a managed one shows 'needs restart' and one without a rule
    // shows 'still has the old zone'". The formula behind it (take the zone of its birth) gives
    // the opposite for an app kept real: its birth zone is the home zone, so it is called
    // "active", and a restart is refused as unnecessary. S10 found that a plain process does follow
    // the change, so the app most likely shows the disguise; in any case nothing pins it.
    func testZ3_anAppKeptRealIsNotCalledActiveAfterScopeCIsEntered() {
        let sim = Sim()
        sim.rule(Sim.word, .real, enforce: .ask)
        sim.start()
        let word = sim.coldStart(Sim.word)              // no TZ: in scope A that is what "keep real" means
        XCTAssertEqual(sim.status(word), .active(.native))
        sim.advance(100)
        enterScopeC(sim, zone: "Asia/Tokyo")

        XCTAssertEqual(sim.status(word), .needsRelaunch, "nothing pins it to the home zone, and nobody knows whether it follows the change")
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(10)
        XCTAssertEqual(sim.launches.first?.environment["TZ"], "Asia/Shanghai", "the restart that pins it must be possible")
    }

    // Z3, evidence: plan section 12, verified = "the verify page measured the target zone". For the
    // same process a verification of the system-zone carrier (measured when the app followed) turns
    // the label into "active - verified", although the app's target is now the home zone and
    // nothing delivers that zone to it.
    func testZ3_anAppKeptRealIsNotVerifiedByAMeasurementOfTheSystemZone() {
        let sim = Sim()
        sim.rule(Sim.word, .real, enforce: .ask)
        sim.start()
        let word = sim.coldStart(Sim.word)
        sim.advance(100)
        enterScopeC(sim, zone: "Asia/Tokyo")
        sim.send(.verification(verifyKey(Sim.word, .systemZone), .pass))
        XCTAssertNotEqual(sim.status(word), .active(.verified), "nothing was measured for an app that is meant to keep the home zone")
    }

    // Z4. DESIGN section 3: "when the launch completion has not come after 60 seconds it no longer
    // blocks the app". That holds for a plain start. For the reopen of a restart the promise stays
    // in the 'launching' phase for ten minutes: the row says "not running" and offers "start with
    // this zone", isBusy() says no, and both the start and the restart are answered with "busy".
    func testZ4_anOverdueReopenNoLongerBlocksTheApp() {
        let sim = Sim()
        sim.rule(Sim.word, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.word)
        sim.holdLaunches = true                         // the reopen is stuck behind a system dialog
        sim.send(.userRelaunch(bundleID: Sim.word, urls: []))
        sim.advance(5)
        sim.advance(sim.config.timing.launchTimeout + 5)
        XCTAssertEqual(sim.row(Sim.word).status, .notRunning)
        XCTAssertFalse(Planner.isBusy(Sim.word, sim.state))

        sim.clearActions()
        sim.send(userLaunch(Sim.word))
        XCTAssertFalse(sim.reports.contains(AppReport(Sim.word, .launchIgnored(.busy))),
                       "the row offers the start, and the engine refuses it as busy")
        XCTAssertEqual(sim.launches.count, 1)
    }

    // Z5. Plan section 9, scope C: "every later change of the system zone is recorded in the epoch
    // log"; plan section 5: scope C "works while the tool is not running". The driver only notices
    // a change between two of its own snapshots. A change made while the tool was not running is
    // never recorded, so after the next start an app that has not been shown to follow the change
    // is called "active", where the very same change with the tool running gives "needs restart".
    func testZ5_aChangeOfTheSystemZoneWhileTheToolWasNotRunningIsNoticedAtTheNextStart() {
        let platform = ReviewPlatform(systemZone: "Asia/Tokyo")
        var config = Config(manualZone: "Asia/Tokyo")
        config.carrier = .system
        config.homeZone = "Asia/Shanghai"
        config.rules[Sim.word] = Rule(mode: .follow)
        platform.snap.procs = [platform.plainProcess(Sim.word, startedAgo: 500)]

        var onDisk = EngineState().persisted
        let firstRun = EngineDriver(platform: platform, config: config, state: EngineState(), save: { onDisk = $0.persisted })
        firstRun.start()
        XCTAssertEqual(firstRun.rows().map(\.status), [.active(.presumed)])

        // The tool is not running; the user moves the system zone on; the tool starts again.
        platform.clock += 100
        platform.snap.systemZone = "America/New_York"
        let secondRun = EngineDriver(platform: platform, config: config, state: EngineState(persisted: onDisk) ?? EngineState(),
                                     save: { _ in })
        secondRun.start()
        XCTAssertEqual(secondRun.rows().map(\.status), [.needsRelaunch],
                       "the process is older than the change and has not been shown to follow it")
    }

    // Z6 (nit: the documents do not say what happens without a home zone). Plan section 9:
    // realZone = homeZone in scope C. When no home zone is on record the engine silently takes the
    // system zone, which in scope C is the disguise: an app kept real is given the disguise as its
    // target and reported as "active".
    func testZ6_withoutAHomeZoneAnAppKeptRealIsNotReportedActiveInScopeC() {
        let sim = Sim(systemZone: "Asia/Tokyo")
        sim.config.carrier = .system
        sim.config.homeZone = nil
        sim.rule(Sim.word, .real, enforce: .ask)
        sim.start()
        let cold = sim.coldStart(Sim.word)
        XCTAssertNotEqual(sim.row(Sim.word).target, "Asia/Tokyo", "the disguise is not the real zone")
        XCTAssertNotEqual(label(sim.status(cold)), "active")
    }

    // Z7 (nit: plan section 9 defines carrierZone by the configured scope alone). While the session
    // variable is in the session, every start without TZ inherits it, whatever the configured scope
    // says. Between "the variable was written" and "scope B was configured" (the canary runs in
    // between), and between "scope A was configured" and "the variable was revoked", the engine
    // takes the system zone for what an app reads and starts an app kept real without TZ.
    func testZ7_aStartWhileTheSessionVariableExistsIsPinnedWhateverTheConfiguredScope() {
        let sim = Sim()
        sim.rule(Sim.word, .real, enforce: .ask)
        sim.start()
        writeSessionVariable(sim, "Asia/Tokyo")         // scope B is not configured yet
        sim.send(userLaunch(Sim.word))
        XCTAssertEqual(sim.launches.first?.environment["TZ"], "Asia/Shanghai",
                       "started without TZ it inherits the session variable: the app kept real runs in the disguise")
    }

    // Z8 (nit: there is no "uncertain" state in the model). Plan section 9: "TZFILE in the
    // environment -> mark the zone as uncertain". The mark exists only as the step from "injected"
    // down to "presumed"; a cached verification puts "verified" back, and a process whose only
    // override is TZFILE is reported as "nothing to inject".
    func testZ8_aProcessWithTZFILEIsNeverReportedAsVerifiedOrAsNeedingNothing() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.rule(Sim.word, .real, enforce: .ask)
        sim.start()
        let withBoth = add(sim, Sim.chrome, pid: 601, start: sim.world.now, env: .readable(tz: "Asia/Tokyo", hasTZFILE: true))
        let onlyTheFile = add(sim, Sim.word, pid: 602, start: sim.world.now, env: .readable(tz: nil, hasTZFILE: true))
        sim.send(.procsChanged)
        sim.send(.verification(verifyKey(Sim.chrome, .explicitEnv), .pass))
        XCTAssertNotEqual(sim.status(withBoth), .active(.verified), "measured on a process without TZFILE")
        XCTAssertNotEqual(sim.status(onlyTheFile), .active(.native), "TZFILE may point anywhere")
    }

    // Z9 (nit: "nothing to inject" is a fourth level the documents do not define). Plan section 9:
    // "unreadable must not be taken for 'has no TZ'". For a process that is not in the ledger and
    // whose environment cannot be read, "it reads the system zone" is the guess of ambient(p); the
    // row states it as a fact ("active - nothing to inject") instead of as "presumed". The tool's
    // own start without TZ is different: there the ledger shows that nothing was passed (pinned in
    // testEvidenceSaysHowTheZoneOfThisProcessIsKnown).
    func testZ9_aGuessAboutAnUnreadableEnvironmentIsNotShownAsAFact() {
        let sim = Sim()
        sim.envUnreadable = [Sim.word]
        sim.rule(Sim.word, .real, enforce: .ask)
        sim.start()
        let cold = sim.coldStart(Sim.word)
        XCTAssertNotEqual(sim.status(cold), .active(.native), "'nothing to inject' is not known here, it is assumed")
    }

    // Z10 (nit: plan section 12 says the row shows "the main instance" without saying which one
    // that is). The evidence level of the row is that of whichever active instance the platform
    // happens to list first, so the same set of processes gives "injected" or "presumed".
    func testZ10_theRowDoesNotDependOnTheOrderInWhichProcessesAreListed() {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        add(sim, Sim.chrome, pid: 611, start: sim.world.now, env: .readable(tz: "Asia/Tokyo", hasTZFILE: false))
        add(sim, Sim.chrome, pid: 612, start: sim.world.now + 1, env: .readable(tz: "Asia/Tokyo", hasTZFILE: true))
        sim.send(.procsChanged)
        let listed = sim.row(Sim.chrome)
        sim.world.procs.reverse()
        XCTAssertEqual(sim.row(Sim.chrome), listed)
    }

    // Z11 (nit). Plan section 9, relaunch(): external instances are never touched; since the last
    // fix that also holds with the master switch off. But the label "external" is only given to
    // apps with a target, so with the switch off such an instance counts as an ordinary stale one:
    // the row keeps saying "still has the old zone" with a restart button, and the restart answers
    // "nothing to restart".
    func testZ11_aRowDoesNotOfferARestartTheEngineRefuses() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        sim.send(userLaunch(Sim.chrome))
        let main = try XCTUnwrap(sim.instances(Sim.chrome).first?.key)
        // A second profile started from a shell that has TZ set: somebody else's instance.
        sim.coldStart(Sim.chrome, tz: "Asia/Tokyo", parentIsLaunchd: false, extraArgs: foreignArgs)
        sim.config.enabled = false
        sim.send(.configChanged)
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(10)
        XCTAssertEqual(sim.terminated, [main], "the tool's own instance is restarted, the other one is left alone")

        let row = sim.row(Sim.chrome)
        sim.clearActions()
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        let refused = sim.reports.contains(AppReport(Sim.chrome, .nothingToRestart))
        XCTAssertFalse(row.status == .stale && refused, "the row offers 'Restart', the engine answers 'nothing to restart'")
    }

    // Z12 (nit). Plan section 9, keep-warm: paused = "twice in a row YOU quit it within 2 minutes
    // after it was warmed". A restart the user asks the tool for (the followed zone changed) is
    // counted as such a quit, so one real quick quit afterwards pauses keep-warm.
    func testZ12_aRestartByTheToolIsNotCountedAsTheUserSendingTheWarmInstanceAway() {
        let sim = Sim()
        sim.config.syncEnabled = true
        sim.rule(Sim.chrome, .follow, enforce: .ask, keepWarm: true)
        sim.start()
        sim.advance(5)
        XCTAssertEqual(hiddenLaunches(sim).count, 1)
        sim.send(.syncCommitted("Europe/Berlin"))       // the exit moved: the warm instance is in the wrong zone now
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(10)
        XCTAssertEqual(sim.row(Sim.chrome).status, .active(.injected))
        XCTAssertNil(sim.state.guardState.warmQuickQuits[Sim.chrome])
    }

    // Z13. Plan section 9, `zonecloak open`: "while the target app runs in the wrong zone the
    // address is not delivered; an error is reported (exit code not 0)". An external instance in
    // the wrong zone does not hold a start back, and no new instance is asked for while the tool's
    // own instance runs next to it. Which of the two LaunchServices hands the address to is not up
    // to the tool (plan section 13, S6). When it is the external one, the engine reports the plain
    // "delivered" it reports for its own instance, and the caller answers "done".
    func testZ13_anAddressThatLandedOnAnInstanceInTheWrongZoneIsNotReportedAsDelivered() throws {
        let sim = Sim()
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        sim.send(userLaunch(Sim.chrome))                // the tool's own instance, in the right zone
        let external = sim.coldStart(Sim.chrome, parentIsLaunchd: false, extraArgs: foreignArgs)
        XCTAssertEqual(sim.status(external), .external)

        let issued = step(sim, .userLaunch(bundleID: Sim.chrome, bundlePath: Sim.path(Sim.chrome),
                                           urls: ["https://example.com/"], args: []))
        let request = try XCTUnwrap(launchRequests(in: issued).first)
        XCTAssertFalse(request.newInstance)
        sim.world.now += 0.2
        let completed = step(sim, .launchCompleted(bundleID: Sim.chrome, opID: request.opID, outcome: LaunchOutcome(key: external)))
        XCTAssertFalse(completed.contains(.report(AppReport(Sim.chrome, .delivered))),
                       "the address went to an instance that runs in the wrong zone")
    }

    // Z14. DESIGN section 3: zones are compared by the lists of the CLDR table, and "two names are
    // the same zone exactly when they are in one list". The table keeps the UTC names (UTC,
    // Etc/UTC, Zulu ...) and the GMT names (GMT, Etc/GMT, Greenwich ...) in two lists. For every
    // consumer the tool deals with they are one zone: Foundation answers "GMT" for the identifier
    // "UTC", macOS itself only accepts GMT as the name of that zone (DESIGN section 5, S2c), and a
    // web page reports "UTC" for either. So on a Mac whose /etc/localtime points at UTC (the state
    // the hosted runners start in, plan appendix A.5) the self-check does not recognise the real
    // zone: the control start is "inconclusive" and the session check fails on "clean after".
    func testZ14_utcAndGmtAreOneZone() throws {
        XCTAssertTrue(ZoneCatalog.equivalent("UTC", "GMT"))
        let foundationName = try XCTUnwrap(TimeZone(identifier: "UTC")).identifier
        XCTAssertTrue(ZoneCatalog.equivalent(foundationName, "UTC"), "Foundation calls the zone UTC \(foundationName)")

        // The self-check on such a Mac. A start without TZ: Foundation reports GMT, a web view UTC.
        let plain = try canary(tz: nil, foundation: "GMT", offset: 0, web: "UTC")
        let control = DoctorEvaluator.launchControl(plain, target: "Asia/Tokyo", real: "UTC")
        XCTAssertEqual(control.verdict, .pass)
        XCTAssertEqual(control.facts, ["env=none", "foundation=real"])
        XCTAssertEqual(DoctorEvaluator.label("UTC", target: "Asia/Tokyo", real: "GMT"), "real", "what a web page reports for a GMT system")
        // The session check with everything in order: inherited, the explicit zone wins, clean afterwards.
        let session = DoctorEvaluator.session(
            setSucceeded: true,
            inherited: try canary(tz: "Asia/Tokyo", foundation: "Asia/Tokyo", offset: 32400, web: "Asia/Tokyo"),
            explicit: try canary(tz: "Europe/Berlin", foundation: "Europe/Berlin", offset: 3600, web: "Europe/Berlin"),
            after: plain, target: "Asia/Tokyo", other: "Europe/Berlin", real: "UTC")
        XCTAssertEqual(session.verdict, .pass, "\(session.facts)")
    }

    // Z15. Plan section 4: "in the ledger = started by this tool"; plan section 9, launch(): only
    // the process the completion returns is recorded. DESIGN section 3: when the tool died between
    // handing a reopen to the system and its completion, "the new instance, if it is running, is
    // recorded in the ledger; if it is not, the reopen is carried out". The tool that comes back
    // takes ANY instance that is not in the ledger and started after the reopen was issued for
    // that new instance - also one that cannot be its product, because it was not started the way
    // the tool starts apps. That instance is then "started by the tool, with the zone" (shown as
    // "active - injected" when its environment cannot be read), it is no longer external, and
    // the app the tool had quit is not reopened.
    func testZ15_aForeignInstanceIsNotTakenForTheProductOfAReopenAfterACrash() {
        let sim = Sim()
        sim.envUnreadable = [Sim.chrome]
        sim.rule(Sim.chrome, .follow, enforce: .ask)
        sim.start()
        sim.coldStart(Sim.chrome)
        sim.holdLaunches = true                         // the reopen is handed to the system and never happens
        sim.send(.userRelaunch(bundleID: Sim.chrome, urls: []))
        sim.advance(5)
        guard case .launching? = sim.state.intents[Sim.chrome]?.phase else { return XCTFail("expected a reopen in flight") }
        // A test driver starts a Chrome of its own, with its own profile, as its own child.
        sim.advance(2)
        let driven = sim.coldStart(Sim.chrome, parentIsLaunchd: false, extraArgs: foreignArgs, notify: false)
        sim.clearActions()
        sim.holdLaunches = false
        sim.crashAndRestart()
        sim.advance(10)

        XCTAssertNil(sim.state.ledger[driven], "the tool did not start this process")
        XCTAssertNotEqual(sim.status(driven), .active(.injected))
        XCTAssertEqual(sim.launches.count, 1, "the app the tool quit is still owed its reopen")
    }

    // Z16 (nit). DESIGN section 3: a reopen that failed "is said out loud and turns into a question
    // ...; pressing 'Restart' or starting the app yourself counts as the answer". Rows are built
    // from the rules and from running stale processes only. An app without a rule that the user
    // restarted through its "still has the old zone" row, and that could not be reopened, has
    // neither: the app is closed, the tool owes it a reopen, and no row carries the button.
    func testZ16_anAppTheToolOwesAReopenHasARowEvenWithoutARule() {
        let sim = Sim()
        sim.start()
        sim.coldStart(viewer, tz: "Asia/Tokyo")         // no rule, still carrying a zone: listed as stale
        XCTAssertEqual(Planner.rows(sim.state, config: sim.config, world: sim.world).map(\.bundleID), [viewer])
        sim.nextLaunchError = "the application cannot be opened"
        sim.send(.userRelaunch(bundleID: viewer, urls: []))
        sim.advance(10)
        XCTAssertTrue(sim.instances(viewer).isEmpty)
        XCTAssertEqual(sim.state.intents[viewer]?.phase, .awaitingUser)
        XCTAssertEqual(Planner.rows(sim.state, config: sim.config, world: sim.world).map(\.bundleID), [viewer],
                       "the question is open and nothing shows it")
    }
}

/// A platform that reports what it is told and carries nothing out.
private final class ReviewPlatform: EnginePlatform {
    var clock: Timestamp = 1_000_000
    var snap: PlatformSnapshot

    init(systemZone: ZoneID) {
        snap = PlatformSnapshot(systemZone: systemZone, osBuild: "26A1")
    }

    /// A regular app started the ordinary way, without TZ, whose environment can be read.
    func plainProcess(_ b: BundleID, startedAgo: Double) -> Proc {
        Proc(key: ProcKey(pid: 77, start: clock - startedAgo), bundleID: b, bundlePath: Sim.path(b), parentIsLaunchd: true,
             extraArgs: [], env: .readable(tz: nil, hasTZFILE: false))
    }

    func now() -> Timestamp { clock }
    func snapshot(managed: Set<BundleID>) -> PlatformSnapshot { snap }
    func terminate(_ key: ProcKey) -> Bool { true }
    func launch(_ request: LaunchRequest, completion: @escaping (LaunchOutcome) -> Void) {}
    func scheduleWake(at time: Timestamp) {}
    func log(_ line: String) {}
}

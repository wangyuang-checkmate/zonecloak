import XCTest
@testable import ZCCore

/// The rest of WP1 (spec v2 §1, §2.3, §2.7, §2.8, §4), read adversarially: the zone guard and the
/// names a zone goes by, records older helpers wrote, the policy's edges, the automatic-zone rule,
/// a node that keeps switching, the IPv6 decision, what the window derives, and what is printed.
final class WP1AdversarialTests: XCTestCase {
    private let t0: Timestamp = 1_800_000_000

    // MARK: - Zone guard: old and new names of one zone

    func testTheGuardTakesEveryNameOfTheAcceptedZoneForIt() {
        for (link, accepted) in [("Asia/Calcutta", "Asia/Kolkata"), ("Asia/Kolkata", "Asia/Calcutta"), ("Europe/Kiev", "Europe/Kyiv"),
                                 ("Asia/Saigon", "Asia/Ho_Chi_Minh"), ("Asia/Rangoon", "Asia/Yangon"),
                                 ("America/Buenos_Aires", "America/Argentina/Buenos_Aires")] {
            XCTAssertEqual(ZoneGuard.decide(linkZone: link, acceptedZone: accepted, inTransition: false, history: [t0, t0 + 1], now: t0 + 2),
                           .ok, "\(link) for \(accepted)")
        }
        // Zones that only share a clock are different zones: a page sees the name.
        XCTAssertEqual(ZoneGuard.decide(linkZone: "Europe/Stockholm", acceptedZone: "Europe/Berlin", inTransition: false, history: [],
                                        now: t0), .rewrite)
        XCTAssertEqual(ZoneGuard.decide(linkZone: "Etc/UTC", acceptedZone: "Europe/London", inTransition: false, history: [], now: t0),
                       .rewrite)
        XCTAssertEqual(ZoneGuard.decide(linkZone: "UTC", acceptedZone: "Europe/London", inTransition: false, history: [], now: t0), .rewrite)
    }

    /// The alarm stands through the agent's re-submission of the zone in effect ("unchanged" is no
    /// new accepted zone), and ends with an administrator's zone even when it is the same one.
    func testOnlyANewAcceptedZoneOrAnAdministratorEndsTheAlarm() {
        let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Europe/Berlin"])
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 1)
        record.acceptedZone = "Asia/Tokyo"
        record.zoneGuardRewrites = [t0, t0 + 30]
        let tokyo = ExitProposalSubmission(ip: IPAddress("203.0.113.9")!, zone: "Asia/Tokyo", evidence: .throughNode)
        for _ in 0..<3 {
            XCTAssertEqual(HelperPolicy.consider(tokyo, record: &record, now: t0 + 600, catalog: catalog), .refuse(.unchanged))
        }
        XCTAssertEqual(ZoneGuard.decide(linkZone: "Europe/Berlin", acceptedZone: record.acceptedZone, inTransition: false,
                                        history: record.zoneGuardRewrites, now: t0 + 400), .alarm)
        XCTAssertEqual(HelperPolicy.manual("Asia/Tokyo", record: &record, now: t0 + 450, catalog: catalog), .fixed("Asia/Tokyo"))
        XCTAssertEqual(ZoneGuard.decide(linkZone: "Europe/Berlin", acceptedZone: record.acceptedZone, inTransition: false,
                                        history: record.zoneGuardRewrites, now: t0 + 500), .rewrite)
    }

    // MARK: - Records older helpers wrote

    /// A record exactly as the helper of schema 1 wrote it (every field it had): everything reads,
    /// what schema 2 adds reads as nothing recorded, and written back it is schema 2 with nothing
    /// of the old content lost.
    func testARecordOfSchemaOneWithEveryFieldReadsWhole() throws {
        let salt = "fixed-salt-for-tests-0001"
        var home = HomeFingerprint03(salt: salt)!
        home.learn(IPAddress("198.51.100.23")!)
        let digest = home.ipv4[0]
        let text = """
            {
              "acceptedZone" : "Asia/Tokyo",
              "enabled" : false,
              "following" : "manual",
              "followingSince" : 1500.25,
              "home" : { "ipv4" : [ "\(digest)" ], "ipv6" : [ ], "salt" : "\(salt)", "scheme" : 1 },
              "originals" : {
                "cityKeys" : { "at" : 100, "value" : "Y2l0eQ==" },
                "ipv6Modes" : { "Wi-Fi" : { "at" : 100, "value" : "Automatic" } },
                "zoneLink" : { "at" : 100, "value" : "/var/db/timezone/zoneinfo/Asia/Shanghai" }
              },
              "protectedApps" : [
                { "bundleID" : "org.mozilla.firefox", "bundlePath" : "/Applications/Firefox.app" },
                { "bundleID" : "com.googlecode.iterm2", "bundlePath" : "/Applications/iTerm.app", "includeForeignChildren" : true }
              ],
              "regionChanges" : [ 1400 ],
              "schemaVersion" : 1
            }
            """
        let record = try HelperRecord.decode(Data(text.utf8))
        XCTAssertEqual(record.schemaVersion, 2)
        XCTAssertEqual(record.acceptedZone, "Asia/Tokyo")
        XCTAssertFalse(record.enabled)
        XCTAssertEqual(record.following, .manual)
        XCTAssertEqual(record.followingSince, 1500.25)
        XCTAssertEqual(record.home, home)
        XCTAssertEqual(record.originals.zone, "Asia/Shanghai")
        XCTAssertEqual(record.originals.cityKeys?.value, Data("city".utf8))
        XCTAssertEqual(record.originals.ipv6Modes["Wi-Fi"]?.value, "Automatic")
        XCTAssertEqual(record.protectedApps, [ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app"),
                                              ProtectedApp(bundleID: "com.googlecode.iterm2", bundlePath: "/Applications/iTerm.app",
                                                           includeForeignChildren: true)])
        XCTAssertNil(record.protectedApps[0].resolvedBundlePath)
        XCTAssertEqual(record.regionChanges, [1400])
        XCTAssertNil(record.ownerUID)
        XCTAssertNil(record.prebootOriginal)
        XCTAssertEqual(record.zoneGuardRewrites, [])
        XCTAssertEqual(record.frozen, [])
        XCTAssertNil(record.confirmedPair)
        let again = try HelperRecord.decode(try record.encoded())
        XCTAssertEqual(again, record)
    }

    /// A record without a schema at all (the first drafts) is read as the current one; one whose
    /// new fields are of another type is not guessed at, except the pair, which is no pair.
    func testFieldsOfTheWrongTypeAreNotGuessedAt() {
        XCTAssertNoThrow(try HelperRecord.decode(Data(#"{"acceptedZone": "Asia/Tokyo"}"#.utf8)))
        for field in [#""ownerUID": -1"#, #""ownerUID": "501""#, #""zoneGuardRewrites": "none""#, #""frozen": {}"#,
                      #""frozen": [{"pid": 7}]"#, #""prebootOriginal": "/var/db/timezone/zoneinfo/Asia/Shanghai""#] {
            XCTAssertThrowsError(try HelperRecord.decode(Data(("{\"schemaVersion\": 2, " + field + "}").utf8)), field)
        }
    }

    // MARK: - The policy's edges

    func testTheAppsThatRunTheSessionAreRefusedWhateverTheirCase() {
        for id in ["com.apple.Finder", "COM.APPLE.DOCK", "com.apple.SystemPreferences", "Com.Apple.LoginWindow", "com.apple.SystemUIServer",
                   "app.zonecloak.agent"] {
            XCTAssertFalse(HelperPolicy.isProtectable(id), id)
        }
        XCTAssertTrue(HelperPolicy.isProtectable("com.apple.Safari"))
        XCTAssertTrue(HelperPolicy.isProtectable("com.apple.mail"))
    }

    func testAResolvedExecutableMustLieInsideItsOwnBundle() {
        let app = ProtectedApp(bundleID: "com.example.app", bundlePath: "/Applications/Foo.app")
        let home = "/Users/alice"
        for executable in ["/Applications/Foo.app/Contents/", "/Applications/Foo.app/Contents", "/Applications/Foo.app2/Contents/MacOS/x",
                           "/Applications/Foo.app/Contents/../../Bar.app/Contents/MacOS/x", "/Applications/Foo.app/Contents//MacOS/x",
                           "Applications/Foo.app/Contents/MacOS/x", "/Applications/Foo.app/contents/MacOS/x"] {
            XCTAssertNil(HelperPolicy.resolved(app, bundle: "/Applications/Foo.app", executable: executable, userHome: home), executable)
        }
        for bundle in ["/System/Applications/../Library/CoreServices/Finder.app", "/System/Library/CoreServices/Finder.app",
                       "/System/Volumes/Preboot/Cryptexes/App/System/Applications", "/Users/bob/Applications/Foo.app", "/private/tmp/Foo.app"] {
            XCTAssertNil(HelperPolicy.resolved(app, bundle: bundle, executable: bundle + "/Contents/MacOS/x", userHome: home), bundle)
        }
        let resolved = HelperPolicy.resolved(app, bundle: "/Users/alice/Applications/Foo.app",
                                             executable: "/Users/alice/Applications/Foo.app/Contents/MacOS/Foo", userHome: home)
        XCTAssertEqual(resolved?.resolvedBundlePath, "/Users/alice/Applications/Foo.app")
        XCTAssertEqual(resolved?.bundlePath, "/Applications/Foo.app", "the bundle as the user chose it stays")
    }

    // MARK: - The automatic zone (spec v2 §1)

    func testTheAutomaticZoneCountsExactlyWhileLocationServicesAreNotReadAsOff() {
        for location in [Bool?.none, true, false] {
            for automatic in [Bool?.none, true, false] {
                var inputs = LockInputs(conditions: [], dnsPaths: [], localResolverIsClient: nil, client: nil, exit: .confirmed("Asia/Tokyo"),
                                        systemZone: "Asia/Tokyo", acceptedZone: "Asia/Tokyo", automaticZone: automatic,
                                        locationServices: location, agentHeartbeatAge: 1, agentRegistered: true, power: .awake,
                                        transition: false, enabled: true, now: t0)
                inputs.exit = .confirmed("Asia/Tokyo")
                let state = LockPolicy.decide(inputs, previous: LockState(frozen: false, since: 0), limits: LockLimits())
                var expected: Set<LockReason> = []
                if location == true { expected.insert(.locationServicesOn) }
                if location == nil { expected.insert(.locationServicesUnreadable) }
                if location != false, automatic == true { expected.insert(.automaticZoneOn) }
                if location != false, automatic == nil { expected.insert(.automaticZoneUnreadable) }
                XCTAssertEqual(Set(state.reasons), expected, "location \(String(describing: location)), automatic \(String(describing: automatic))")
                XCTAssertEqual(state.frozen, !expected.isEmpty)
            }
        }
    }

    // MARK: - A node that keeps switching (spec v2 §2.3)

    /// A group that keeps switching nodes every two seconds, an echo service that takes three
    /// seconds: no confirmation is ever carried across a switch (each confirmation comes from a
    /// check that started after the latest switch), and the echo is never asked more often than
    /// the minimum gap allows.
    func testAConfirmationNeverSpansASwitchOfNode() {
        let sim = ExitFollowSim()
        sim.send(.tick)
        sim.advance(20)
        XCTAssertEqual(sim.state.status, .confirmed("Asia/Tokyo"))
        sim.clear()
        sim.latency["icanhazip-v4"] = 3
        var switches: [Timestamp] = []
        for round in 0..<90 {
            if round % 3 != 2 {
                switches.append(sim.now)
                sim.send(.nodeChanged)
                XCTAssertNotEqual(sim.state.exitState, .confirmed("Asia/Tokyo"), "confirmed right after a switch")
            }
            sim.advance(2)
        }
        sim.advance(60)
        for (at, action) in sim.timeline {
            guard case .status(.confirmed) = action else { continue }
            let latest = switches.last { $0 <= at } ?? -.infinity
            XCTAssertTrue(sim.checkStarts.contains { $0 >= latest && $0 <= at }, "confirmed at \(at) without a check since the switch at \(latest)")
        }
        let echoes = sim.sent.filter { $0.request.endpoint.hasPrefix("icanhazip") }.map(\.at)
        for (earlier, later) in zip(echoes, echoes.dropFirst()) {
            XCTAssertGreaterThanOrEqual(later - earlier, 2.5 - 1e-9, "echoes \(later - earlier) s apart")
        }
        XCTAssertEqual(sim.state.status, .confirmed("Asia/Tokyo"), "once the node stays, the exit is confirmed again")
    }

    // MARK: - The IPv6 decision (spec v2 §1)

    func testTheIPv6DecisionOverEveryCase() {
        let table: [(global: Bool, ipv4: Bool, applied: Bool, decision: FixPlan.IPv6Decision)] = [
            (false, false, false, .leave), (false, true, false, .leave), (true, false, false, .leave), (true, true, false, .apply),
            // Applied, with a global address seen: on a service that came since (review HR-3).
            (false, false, true, .restore), (true, false, true, .restore), (false, true, true, .leave), (true, true, true, .apply),
        ]
        for row in table {
            XCTAssertEqual(FixPlan.ipv6Decision(hasGlobalIPv6: row.global, raPresent: false, uplinkHasIPv4: row.ipv4, applied: row.applied), row.decision,
                           "\(row)")
        }
    }

    // MARK: - What the window derives (spec v2 §4)

    private func status(frozen: Bool, reasons: [LockReason] = [], enabled: Bool = true) -> HelperStatus {
        var record = HelperRecord()
        record.enabled = enabled
        record.acceptedZone = "Asia/Tokyo"
        return HelperStatus(record: record, lock: LockState(frozen: frozen, reasons: reasons, since: 1), exit: .confirmed("Asia/Tokyo"),
                            fixes: [:], cannotHide: [])
    }

    private func snapshot(_ helper: HelperStatus?, silent: Double?) -> ProtectionSnapshot {
        ProtectionSnapshot(helper: helper, client: nil, exit: .confirmed("Asia/Tokyo"), dnsFakeIP: true, helperSilentFor: silent,
                           agentJob: .isTheJob)
    }

    func testTheHelperIsTakenForGoneFromFifteenSecondsOfSilenceOn() {
        for silent in [15, 15.000_001, 3_600, .infinity, .nan] as [Double] {
            let gone = snapshot(status(frozen: false), silent: silent)
            XCTAssertFalse(gone.helperReachable, "\(silent)")
            XCTAssertTrue(gone.agentFreezes, "\(silent)")
            XCTAssertTrue(gone.frozen, "\(silent)")
            XCTAssertFalse(gone.isProtected, "\(silent)")
            XCTAssertNil(gone.helperExit, "\(silent)")
            XCTAssertEqual(gone.reasons, [], "the last decision is no longer the helper's word")
            XCTAssertEqual(gone.whatToDo.first, .enableHelperInLoginItems)
        }
        for silent in [0, 14.999_999, -5] as [Double] {
            let answering = snapshot(status(frozen: false), silent: silent)
            XCTAssertTrue(answering.helperReachable, "\(silent)")
            XCTAssertTrue(answering.isProtected, "\(silent)")
            XCTAssertFalse(answering.agentFreezes, "\(silent)")
        }
        // Never answered, and the agent has not been asking long: nothing to go by yet, nothing claimed.
        let starting = snapshot(nil, silent: 3)
        XCTAssertFalse(starting.isProtected)
        XCTAssertFalse(starting.agentFreezes)
    }

    /// An automatic zone that cannot be read counts only while Location Services may be on
    /// (LockPolicy); while they are read as on, turning them off is the advice, once, and it makes
    /// both reasons go.
    func testWithLocationServicesOnAnUnreadableAutomaticZoneIsAnsweredOnce() {
        let frozen = snapshot(status(frozen: true, reasons: [.automaticZoneUnreadable, .locationServicesOn]), silent: 1)
        XCTAssertEqual(frozen.whatToDo, [.turnOffLocationServices])
        XCTAssertEqual(frozen.reasons, [ProtectionSnapshot.ReasonGroup(kind: .systemSetting,
                                                                       reasons: [.automaticZoneUnreadable, .locationServicesOn])])
    }

    // MARK: - Privacy

    /// Everything WP1 added that could end up in a log, with a zone, an address, a node, an app
    /// and a path in it: none of them is printed, interpolated or dumped.
    func testNothingWP1AddedPrintsAZoneAnAddressANodeAnAppOrAPath() {
        let secretApp = ProtectedApp(bundleID: "com.example.secretapp", bundlePath: "/Applications/Secretapp.app",
                                     resolvedBundlePath: "/Applications/Secretapp.app",
                                     resolvedExecutable: "/Applications/Secretapp.app/Contents/MacOS/Secretapp")
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 1)
        record.acceptedZone = "Asia/Tokyo"
        record.protectedApps = [secretApp]
        record.ownerUID = 501
        record.prebootOriginal = HelperOriginals.Entry(value: "/var/db/timezone/zoneinfo/America/Los_Angeles", at: 2)
        record.zoneGuardRewrites = [t0]
        record.frozen = [FrozenRecord(pid: 4_242, startTime: t0, bundleID: "com.example.secretapp")]
        record.confirmedPair = ConfirmedPair(nodeEpoch: 9, zone: "Asia/Tokyo", at: t0)
        let report = AgentReport(version: "0.3.0", exit: .confirmed("Asia/Tokyo"),
                                 client: ClientSummary(status: .read, mode: .global, tunEnabled: true, nodeEpoch: 9), dnsFakeIP: true,
                                 launchedPids: [4_242], locationServicesEnabled: false)
        let status = HelperStatus(record: record, lock: LockState(frozen: true, reasons: [.exitUnconfirmed], since: t0),
                                  exit: .confirmed("Asia/Tokyo"), fixes: [.locationServicesOff: .applied], cannotHide: [.prebootStale])
        let observation = ClientObservation(running: ["clash-verge-rev"],
                                            status: .read(ClientState(mode: .global, tunEnabled: true, globalNode: "Tokyo 01"), core: .mihomo,
                                                          clientID: "clash-verge-rev", source: .socket))
        let snapshot = ProtectionSnapshot(helper: status, client: observation, exit: .confirmed("Asia/Tokyo"), dnsFakeIP: true,
                                          helperSilentFor: 1, appsToRestart: ["com.example.secretapp"])
        let outcome = LockExit.evaluate(agent: report, lastSubmission: ExitProposalSubmission(ip: IPAddress("203.0.113.7")!,
                                                                                              zone: "Asia/Tokyo", evidence: .throughNode),
                                        lastVerdict: .accept("Asia/Tokyo"), record: record, confirmedPair: record.confirmedPair,
                                        lastChange: t0, now: t0 + 1)
        let values: [Any] = [record, report, report.client as Any, status, HelperReply.status(status), snapshot, snapshot.whatToDo,
                             snapshot.reasons, Advice.restartApps(["com.example.secretapp"]), outcome, outcome.pair as Any,
                             HelperRequest.heartbeat(report), secretApp, record.frozen, ExitFollowEvent.nodeChanged,
                             ZoneGuardDecision.alarm, FixPlan.IPv6Decision.apply, CannotHide.allCases]
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            for text in [String(describing: value), String(reflecting: value), dumped] {
                for secret in ["Tokyo", "Shanghai", "Los_Angeles", "203.0.113", "Tokyo 01", "secretapp", "Secretapp", "/Applications"] {
                    XCTAssertFalse(text.contains(secret), "\(secret) in \(text)")
                }
            }
        }
    }
}

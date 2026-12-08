import XCTest
@testable import ZCCore

/// The updater's decisions (0.4.0): `UpdatePolicy.next` as a table of its rules, the schedule, what
/// a manifest means for this Mac, the transitions of what is kept, and the file it is kept in.
final class UpdatePolicyTests: XCTestCase {
    static let digest = UpdateChannelTests.digest
    static let otherDigest = String(repeating: "cd", count: 32)
    static let now: Timestamp = 1_800_000_000

    static func manifest(_ version: String = "0.4.1", digest: String = digest, system: String = "15.0") -> UpdateManifest {
        UpdateChannelTests.manifest(version, digest: digest, system: system)
    }

    static func facts(now: Timestamp = now, startedAt: Timestamp = now - 86_400, jitter: Double = 0.5, checked: Bool = true,
                      installed: String = "0.4.0", system: String? = "15.5", tunnel: Bool = true, dns: Bool = true, idle: Double? = 5,
                      appRunning: Bool = true, ending: Bool = false, request: UpdateRequest? = nil) -> UpdateFacts {
        UpdateFacts(now: now, startedAt: startedAt, jitter: jitter, checkedSinceStart: checked, installedVersion: installed,
                    systemVersion: system, tunnelIsDefaultRoute: tunnel, dnsThroughTunnel: dns, secondsSinceInput: idle,
                    protectedAppRunning: appRunning, sessionEnding: ending, request: request)
    }

    /// Checked a moment ago (no check is due), and the channel named this manifest.
    static func state(_ manifest: UpdateManifest? = manifest(), downloaded: Bool = false) -> UpdateState {
        var state = UpdateState()
        state.lastCheck = UpdateState.Check(at: now - 100, outcome: .read)
        state.available = manifest
        if downloaded { state.downloadedSHA256 = manifest?.zipSHA256 }
        return state
    }

    private func next(_ mode: UpdateMode = .automatic, _ state: UpdateState, _ facts: UpdateFacts) -> UpdateStep {
        UpdatePolicy.next(settings: UpdateSettings(mode: mode), state: state, facts: facts)
    }

    private typealias Me = UpdatePolicyTests

    // MARK: DNS through the tunnel (0.4.1)

    /// The route goes into the tunnel, but the system's DNS is bound to Wi-Fi: the name of the
    /// update host would be looked up by the network's DNS, outside the VPN, once a day.
    func testNothingGoesOutByItselfWhileDNSIsAnsweredOutsideTheVPN() {
        let start = Me.now - 86_400
        for mode in [UpdateMode.automatic, .notify] {
            // The check that is due is not made, and nothing is scheduled: a change wakes the updater.
            let due = Me.facts(now: start + 5000, startedAt: start, checked: false, dns: false)
            XCTAssertEqual(next(mode, UpdateState(), due), .idle(until: nil), "\(mode)")
            XCTAssertEqual(next(mode, UpdateState(), Me.facts(now: start + 5000, startedAt: start, checked: false, dns: true)), .check,
                           "\(mode): both through the tunnel")
            XCTAssertEqual(next(mode, UpdateState(), Me.facts(now: start + 5000, startedAt: start, checked: false, tunnel: false, dns: true)),
                           .idle(until: nil), "\(mode): the route alone is not enough either way")
        }
        // No download by itself either; what is here already is installed (it asks nothing of the network).
        XCTAssertEqual(next(.automatic, Me.state(), Me.facts(dns: false)), .idle(until: nil))
        XCTAssertEqual(next(.automatic, Me.state(downloaded: true), Me.facts(dns: false, idle: 900)), .install(Me.manifest()))
    }

    func testWhatTheUserAsksForWhileDNSIsOutsideTheVPNIsAskedFirst() {
        for mode in UpdateMode.allCases {
            let outside = Me.facts(dns: false, request: .check(offTunnelConfirmed: false))
            XCTAssertEqual(next(mode, Me.state(), outside), .ask(.check(offTunnelConfirmed: true)), "\(mode)")
            XCTAssertEqual(next(mode, Me.state(), Me.facts(dns: false, request: .check(offTunnelConfirmed: true))), .check, "\(mode)")
            XCTAssertEqual(next(mode, Me.state(), Me.facts(dns: false, request: .install(offTunnelConfirmed: false))),
                           .ask(.install(offTunnelConfirmed: true)), "\(mode)")
            XCTAssertEqual(next(mode, Me.state(), Me.facts(dns: false, request: .install(offTunnelConfirmed: true))),
                           .download(Me.manifest()), "\(mode)")
            XCTAssertEqual(next(mode, Me.state(), Me.facts(request: .check(offTunnelConfirmed: false))), .check, "\(mode): both fine")
        }
    }

    func testDNSThatIsNotKnownToGoThroughTheTunnelCountsAsOutside() {
        let facts = UpdateFacts(now: Me.now, startedAt: Me.now - 86_400, jitter: 0.5, checkedSinceStart: true, installedVersion: "0.4.0",
                                systemVersion: "15.5", tunnelIsDefaultRoute: true, secondsSinceInput: 5, protectedAppRunning: true,
                                sessionEnding: false)
        XCTAssertFalse(facts.dnsThroughTunnel)
        XCTAssertFalse(facts.throughVPN)
        let system = UpdateSystemFacts(now: Me.now, installedVersion: "0.4.0", systemVersion: "15.5", tunnelIsDefaultRoute: true,
                                       secondsSinceInput: 5, protectedAppRunning: true, sessionEnding: false)
        XCTAssertFalse(system.dnsThroughTunnel)
    }

    /// The macOS layer's reading of "DNS goes through the tunnel", from the environment check's
    /// per-server classification and the helper's word on a server on this Mac.
    func testDNSCountsAsThroughTheTunnelOnlyWhenEveryServerIsAndNothingBindsItOutside() {
        func helper(enabled: Bool = true, reasons: [LockReason] = [], ending: Bool = false) -> HelperStatus {
            var record = HelperRecord()
            record.enabled = enabled
            return HelperStatus(record: record, lock: LockState(frozen: !reasons.isEmpty, reasons: reasons, since: 0),
                                exit: .unconfirmed, fixes: [:], cannotHide: [], sessionEnding: ending)
        }
        func gate(_ servers: [String], bound: EnvironmentFacts.Path? = nil, routes: [String: EnvironmentFacts.Path],
                  helper status: HelperStatus? = helper(), reachable: Bool = true) -> Bool {
            UpdateDNSGate.throughTunnel(servers: servers, bound: bound, route: { routes[$0] ?? .unknown },
                                        helper: status, helperReachable: reachable)
        }
        // Every server through the tunnel, nothing bound.
        XCTAssertTrue(gate(["198.18.0.2"], routes: ["198.18.0.2": .tunnel]))
        XCTAssertTrue(gate(["198.18.0.2", "203.0.113.53"], routes: ["198.18.0.2": .tunnel, "203.0.113.53": .tunnel]))
        // The resolver bound to Wi-Fi: its queries leave there, whatever the routes say.
        XCTAssertFalse(gate(["198.18.0.2"], bound: .physical, routes: ["198.18.0.2": .tunnel]))
        XCTAssertFalse(gate(["198.18.0.2"], bound: .unknown, routes: ["198.18.0.2": .tunnel]))
        XCTAssertTrue(gate(["198.18.0.2"], bound: .tunnel, routes: ["198.18.0.2": .physical]), "bound to the tunnel")
        // One server outside, or one whose route is not known: not through the tunnel.
        XCTAssertFalse(gate(["198.18.0.2", "192.0.2.53"], routes: ["198.18.0.2": .tunnel, "192.0.2.53": .physical]))
        XCTAssertFalse(gate(["2001:db8::53"], routes: [:]))
        XCTAssertFalse(gate(["192.0.2.53"], routes: ["192.0.2.53": .none]))
        // No servers: nothing is known.
        XCTAssertFalse(gate([], routes: [:]))
        // A server on this Mac counts only on the helper's word that DNS is not outside the tunnel.
        XCTAssertTrue(gate(["127.0.0.1"], routes: [:]))
        XCTAssertTrue(gate(["127.0.0.1", "198.18.0.2"], routes: ["198.18.0.2": .tunnel]))
        XCTAssertFalse(gate(["127.0.0.1"], routes: [:], helper: helper(reasons: [.dnsUnknown])))
        XCTAssertFalse(gate(["127.0.0.1"], routes: [:], helper: helper(reasons: [.dnsOutsideTunnel, .noTunnel])))
        XCTAssertTrue(gate(["127.0.0.1"], routes: [:], helper: helper(reasons: [.exitUnconfirmed])), "another reason says nothing of DNS")
        XCTAssertFalse(gate(["127.0.0.1"], routes: [:], helper: nil), "no word from the helper")
        XCTAssertFalse(gate(["127.0.0.1"], routes: [:], reachable: false), "the helper is silent")
        XCTAssertFalse(gate(["127.0.0.1"], routes: [:], helper: helper(enabled: false)), "protection off: the lock names no reason")
        XCTAssertFalse(gate(["127.0.0.1"], routes: [:], helper: helper(ending: true)), "a session that ends: the lock names no reason")
        // A server on this Mac is the helper's to judge whatever interface the resolver is bound to
        // (`EnvironmentParse.dnsPath`, the 0.3.1 field fix); a server elsewhere behind that binding is not.
        XCTAssertTrue(gate(["127.0.0.1"], bound: .physical, routes: [:]))
        XCTAssertTrue(gate(["::1"], bound: .unknown, routes: [:]))
        XCTAssertFalse(gate(["127.0.0.1"], bound: .physical, routes: [:], helper: helper(reasons: [.dnsUnknown])))
        XCTAssertFalse(gate(["127.0.0.1", "198.18.0.2"], bound: .physical, routes: ["198.18.0.2": .tunnel]))
    }

    // MARK: The schedule

    func testTheFirstCheckOfARunComesOneToTenMinutesAfterTheStart() {
        let start = Me.now
        func step(_ after: Double, jitter: Double, tunnel: Bool = true, mode: UpdateMode = .automatic) -> UpdateStep {
            next(mode, UpdateState(), Me.facts(now: start + after, startedAt: start, jitter: jitter, checked: false, tunnel: tunnel))
        }
        XCTAssertEqual(step(0, jitter: 0), .idle(until: start + 60))
        XCTAssertEqual(step(59, jitter: 0), .idle(until: start + 60))
        XCTAssertEqual(step(60, jitter: 0), .check)
        XCTAssertEqual(step(60, jitter: 0.5), .idle(until: start + 330))
        XCTAssertEqual(step(330, jitter: 0.5), .check)
        XCTAssertEqual(step(599, jitter: 1), .idle(until: start + 600))
        XCTAssertEqual(step(600, jitter: 1), .check)
        // A jitter that is no number in 0...1 is held to that range.
        XCTAssertEqual(step(0, jitter: -3), .idle(until: start + 60))
        XCTAssertEqual(step(0, jitter: 7), .idle(until: start + 600))
        XCTAssertEqual(step(0, jitter: .nan), .idle(until: start + 60))
        // Never without a tunnel: nothing is scheduled, a change of the route wakes the updater.
        XCTAssertEqual(step(5000, jitter: 0, tunnel: false), .idle(until: nil))
        // And never when the user chose "do not check".
        XCTAssertEqual(step(5000, jitter: 0, mode: .off), .idle(until: nil))
        // Being told is still checking.
        XCTAssertEqual(step(60, jitter: 0, mode: .notify), .check)
    }

    func testAfterACheckTheNextComesADayLaterGiveOrTakeAnHour() {
        var state = UpdateState()
        state.lastCheck = UpdateState.Check(at: Me.now, outcome: .read)
        func due(_ jitter: Double) -> Timestamp { UpdatePolicy.nextCheck(state: state, facts: Me.facts(jitter: jitter)) }
        XCTAssertEqual(due(0), Me.now + 23 * 3600)
        XCTAssertEqual(due(0.5), Me.now + 24 * 3600)
        XCTAssertEqual(due(1), Me.now + 25 * 3600)
        XCTAssertEqual(next(.automatic, state, Me.facts(now: Me.now + 24 * 3600 - 1)), .idle(until: Me.now + 24 * 3600))
        XCTAssertEqual(next(.automatic, state, Me.facts(now: Me.now + 24 * 3600)), .check)
        // One that did not reach the channel, or read something else, is tried again after an hour.
        for outcome in [UpdateState.CheckOutcome.unreachable, .unreadable] {
            state.lastCheck = UpdateState.Check(at: Me.now, outcome: outcome)
            XCTAssertEqual(due(0), Me.now + 3600, "\(outcome)")
            XCTAssertEqual(due(1), Me.now + 3600, "\(outcome)")
        }
    }

    func testAnAgentThatIsRestartedOftenDoesNotAskOften() {
        var state = UpdateState()
        state.lastCheck = UpdateState.Check(at: Me.now, outcome: .read)
        func due(startedAfter: Double) -> Timestamp {
            UpdatePolicy.nextCheck(state: state, facts: Me.facts(startedAt: Me.now + startedAfter, jitter: 0, checked: false))
        }
        // Started a minute after the last check: not before an hour has passed since it.
        XCTAssertEqual(due(startedAfter: 60), Me.now + 3600)
        // Started two hours after it: the start's own delay.
        XCTAssertEqual(due(startedAfter: 7200), Me.now + 7200 + 60)
        // Started days after it: still the start's delay, not at once.
        XCTAssertEqual(due(startedAfter: 3 * 86_400), Me.now + 3 * 86_400 + 60)
    }

    func testALastCheckFromAfterNowSaysNothing() {
        var state = UpdateState()
        state.lastCheck = UpdateState.Check(at: Me.now + 5 * 86_400, outcome: .read)
        let facts = Me.facts(startedAt: Me.now - 1000, jitter: 0, checked: true)
        XCTAssertEqual(UpdatePolicy.nextCheck(state: state, facts: facts), Me.now - 1000 + 60, "the clock was set back: the run's first check")
        XCTAssertEqual(next(.automatic, state, facts), .check)
    }

    // MARK: What the user asks for

    func testACheckByHandIsMadeInEveryModeAndAskedBackWithoutTheVPN() {
        for mode in UpdateMode.allCases {
            let through = Me.facts(request: .check(offTunnelConfirmed: false))
            XCTAssertEqual(next(mode, Me.state(nil), through), .check, "\(mode)")
            let outside = Me.facts(tunnel: false, request: .check(offTunnelConfirmed: false))
            XCTAssertEqual(next(mode, Me.state(nil), outside), .ask(.check(offTunnelConfirmed: true)), "\(mode)")
            let confirmed = Me.facts(tunnel: false, request: .check(offTunnelConfirmed: true))
            XCTAssertEqual(next(mode, Me.state(nil), confirmed), .check, "\(mode)")
        }
    }

    func testAnInstallByHandDownloadsThenInstallsAndAsksOnlyForWhatLeavesTheMac() {
        let manifest = Me.manifest()
        for mode in UpdateMode.allCases {
            func step(downloaded: Bool, tunnel: Bool = true, confirmed: Bool = false, ending: Bool = false, idle: Double? = 0) -> UpdateStep {
                next(mode, Me.state(manifest, downloaded: downloaded),
                     Me.facts(tunnel: tunnel, idle: idle, ending: ending, request: .install(offTunnelConfirmed: confirmed)))
            }
            XCTAssertEqual(step(downloaded: false), .download(manifest), "\(mode)")
            XCTAssertEqual(step(downloaded: false, tunnel: false), .ask(.install(offTunnelConfirmed: true)), "\(mode)")
            XCTAssertEqual(step(downloaded: false, tunnel: false, confirmed: true), .download(manifest), "\(mode)")
            // What is here already is installed without a word: nothing leaves the Mac for it, and
            // the user's click is the quiet moment.
            XCTAssertEqual(step(downloaded: true), .install(manifest), "\(mode)")
            XCTAssertEqual(step(downloaded: true, tunnel: false), .install(manifest), "\(mode)")
            XCTAssertEqual(step(downloaded: true, ending: true), .waitForQuiet(manifest, until: nil), "\(mode)")
            // Nothing to install: not newer, or nothing named at all.
            let same = Me.facts(installed: "0.4.1", request: .install(offTunnelConfirmed: true))
            XCTAssertEqual(next(mode, Me.state(manifest, downloaded: true), same), .idle(until: nil), "\(mode)")
            XCTAssertEqual(next(mode, Me.state(nil), Me.facts(request: .install(offTunnelConfirmed: true))), .idle(until: nil), "\(mode)")
        }
    }

    // MARK: By itself

    func testAutomaticDownloadsThroughTheTunnelOnly() {
        let manifest = Me.manifest()
        XCTAssertEqual(next(.automatic, Me.state(manifest), Me.facts()), .download(manifest))
        XCTAssertEqual(next(.automatic, Me.state(manifest), Me.facts(tunnel: false)), .idle(until: nil))
    }

    func testAutomaticInstallsAtAQuietMomentAndNeverWhileTheSessionEnds() {
        let manifest = Me.manifest()
        let here = Me.state(manifest, downloaded: true)
        // In use: asked again when the two minutes could be over.
        XCTAssertEqual(next(.automatic, here, Me.facts(idle: 5)), .waitForQuiet(manifest, until: Me.now + 115))
        XCTAssertEqual(next(.automatic, here, Me.facts(idle: 119.5)), .waitForQuiet(manifest, until: Me.now + 1))
        XCTAssertEqual(next(.automatic, here, Me.facts(idle: 120)), .install(manifest))
        // How long ago the last input was is not known: not a quiet moment.
        XCTAssertEqual(next(.automatic, here, Me.facts(idle: nil)), .waitForQuiet(manifest, until: Me.now + 120))
        // No protected app runs: nothing would be seen to pause.
        XCTAssertEqual(next(.automatic, here, Me.facts(idle: 0, appRunning: false)), .install(manifest))
        // The session is ending: not now, however quiet.
        XCTAssertEqual(next(.automatic, here, Me.facts(idle: 900, ending: true)), .waitForQuiet(manifest, until: nil))
        XCTAssertEqual(next(.automatic, here, Me.facts(idle: 0, appRunning: false, ending: true)), .waitForQuiet(manifest, until: nil))
        // Installing what is here needs no tunnel.
        XCTAssertEqual(next(.automatic, here, Me.facts(tunnel: false, idle: 300)), .install(manifest))
    }

    func testNotifyTellsOncePerArchiveAndFetchesNothingByItself() {
        let manifest = Me.manifest()
        var state = Me.state(manifest)
        XCTAssertEqual(next(.notify, state, Me.facts(idle: 900)), .notify(manifest))
        state.notifiedSHA256 = manifest.zipSHA256
        let due = UpdatePolicy.nextCheck(state: state, facts: Me.facts())
        XCTAssertEqual(next(.notify, state, Me.facts(idle: 900)), .idle(until: due))
        // Another archive under the same version is told again.
        let other = Me.manifest(digest: Me.otherDigest)
        state.available = other
        XCTAssertEqual(next(.notify, state, Me.facts()), .notify(other))
        // What is here is not installed without the user's word.
        state = Me.state(manifest, downloaded: true)
        state.notifiedSHA256 = manifest.zipSHA256
        XCTAssertEqual(next(.notify, state, Me.facts(idle: 900, appRunning: false)), .idle(until: due))
    }

    func testOffDoesNothingByItself() {
        let manifest = Me.manifest()
        XCTAssertEqual(next(.off, Me.state(manifest), Me.facts(now: Me.now + 30 * 86_400)), .idle(until: nil))
        XCTAssertEqual(next(.off, Me.state(manifest, downloaded: true), Me.facts(idle: 900)), .idle(until: nil))
        XCTAssertEqual(next(.off, UpdateState(), Me.facts(now: Me.now + 30 * 86_400, checked: false)), .idle(until: nil))
    }

    func testACheckThatIsDueComesBeforeWhatWaitsHere() {
        let manifest = Me.manifest()
        var state = Me.state(manifest, downloaded: true)
        state.lastCheck = UpdateState.Check(at: Me.now - 2 * 86_400, outcome: .read)
        XCTAssertEqual(next(.automatic, state, Me.facts(idle: 900)), .check, "a newer version may be named")
        XCTAssertEqual(next(.automatic, state, Me.facts(tunnel: false, idle: 900)), .install(manifest), "no check without the tunnel")
    }

    func testAfterADownloadThatBrokeItIsNotTriedAgainAtOnce() {
        let manifest = Me.manifest()
        var state = Me.state(manifest)
        XCTAssertFalse(state.downloaded(manifest, zip: .failure(.network), now: Me.now))
        XCTAssertEqual(state.retryAfter, Me.now + 3600)
        XCTAssertEqual(next(.automatic, state, Me.facts()), .idle(until: Me.now + 3600))
        XCTAssertEqual(next(.automatic, state, Me.facts(now: Me.now + 3599)), .idle(until: Me.now + 3600))
        XCTAssertEqual(next(.automatic, state, Me.facts(now: Me.now + 3600)), .download(manifest))
        // The user's own word does not wait.
        XCTAssertEqual(next(.automatic, state, Me.facts(request: .install(offTunnelConfirmed: false))), .download(manifest))
        // A pause that lies further away than a pause is long (the clock was set back) holds nothing.
        state.retryAfter = Me.now + 30 * 86_400
        XCTAssertEqual(next(.automatic, state, Me.facts()), .download(manifest))
    }

    func testAHelperThatIsBusyOrSilentIsNotAskedAgainAtOnce() {
        let manifest = Me.manifest()
        for reply in [UpdateReply.refused(.busy), nil] {
            var state = Me.state(manifest, downloaded: true)
            state.submitted(manifest, now: Me.now)
            XCTAssertNil(state.answered(reply, now: Me.now))
            XCTAssertNil(state.installing)
            XCTAssertTrue(state.failures.isEmpty, "nothing is known against the archive")
            XCTAssertEqual(state.downloadedSHA256, manifest.zipSHA256, "it stays here")
            XCTAssertEqual(next(.automatic, state, Me.facts(idle: 900)), .idle(until: Me.now + 3600))
            XCTAssertEqual(next(.automatic, state, Me.facts(now: Me.now + 3600, idle: 900)), .install(manifest))
        }
    }

    // MARK: An install in flight

    func testNothingElseIsStartedWhileAnInstallIsInFlight() {
        let manifest = Me.manifest()
        var state = Me.state(manifest, downloaded: true)
        state.submitted(manifest, now: Me.now)
        let flight = UpdateState.InFlight(zipSHA256: manifest.zipSHA256, since: Me.now)
        XCTAssertEqual(state.installing, flight)
        for mode in UpdateMode.allCases {
            for request in [UpdateRequest.check(offTunnelConfirmed: true), .install(offTunnelConfirmed: true), nil] {
                XCTAssertEqual(next(mode, state, Me.facts(now: Me.now + 30, request: request)), .idle(until: Me.now + 600))
                XCTAssertEqual(next(mode, state, Me.facts(now: Me.now + 599, request: request)), .idle(until: Me.now + 600))
                XCTAssertEqual(next(mode, state, Me.facts(now: Me.now + 600, request: request)), .expire(flight), "ten minutes")
                XCTAssertEqual(next(mode, state, Me.facts(now: Me.now - 5, request: request)), .expire(flight), "the clock was set back")
            }
        }
    }

    // MARK: What a manifest means

    func testAManifestIsSomethingToDoOnlyWhenItIsNewerAReleaseAndForThisSystem() {
        let state = UpdateState()
        func assess(_ version: String, installed: String, system: String? = "15.5", needs: String = "15.0") -> UpdateAssessment {
            UpdatePolicy.assess(Me.manifest(version, system: needs), state: state, facts: Me.facts(installed: installed, system: system))
        }
        XCTAssertEqual(assess("0.4.1", installed: "0.4.0"), .applicable)
        XCTAssertEqual(assess("0.4.1", installed: "0.4.1"), .notNewer)
        XCTAssertEqual(assess("0.4.1", installed: "0.5.0"), .notNewer, "never a step back")
        XCTAssertEqual(assess("0.4.1", installed: "0.4.1-dev"), .applicable, "a build with a suffix comes before its release")
        XCTAssertEqual(assess("0.4.1", installed: "0.4.2-dev"), .notNewer)
        XCTAssertEqual(assess("0.10.0", installed: "0.9.9"), .applicable, "numbers, not text")
        XCTAssertEqual(assess("0.4.1", installed: "0.4.0", system: "14.7.1", needs: "15.0"), .systemTooOld)
        XCTAssertEqual(assess("0.4.1", installed: "0.4.0", system: "15.0", needs: "15.0"), .applicable)
        XCTAssertEqual(assess("0.4.1", installed: "0.4.0", system: "26.1", needs: "15.0"), .applicable)
        // What cannot be read holds nothing back: the helper judges both again from its own facts.
        XCTAssertEqual(assess("0.4.1", installed: "unknown"), .applicable)
        XCTAssertEqual(assess("0.4.1", installed: "0.4.0", system: nil), .applicable)
        XCTAssertEqual(assess("0.4.1", installed: "0.4.0", system: "fifteen"), .applicable)
    }

    func testAManifestThatNamesNoReleaseIsNothingToDo() throws {
        let version = try XCTUnwrap(ReleaseVersion("0.5.0-dev"))
        let manifest = try XCTUnwrap(UpdateManifest(version: version, zipName: "ZoneCloak-0.5.0-dev-macos15.zip", zipSHA256: Me.digest,
                                                    zipBytes: 1000, minimumSystem: try XCTUnwrap(SystemVersion("15.0"))))
        XCTAssertEqual(UpdatePolicy.assess(manifest, state: UpdateState(), facts: Me.facts()), .notRelease)
        for mode in UpdateMode.allCases {
            XCTAssertTrue(next(mode, Me.state(manifest), Me.facts(idle: 900)).isIdle, "\(mode)")
            XCTAssertEqual(next(mode, Me.state(manifest, downloaded: true), Me.facts(request: .install(offTunnelConfirmed: true))),
                           .idle(until: nil), "\(mode)")
        }
        XCTAssertEqual(UpdatePolicy.status(settings: UpdateSettings(), state: Me.state(manifest), activity: .idle, facts: Me.facts(),
                                           hasChannel: true), .upToDate(checkedAt: Me.now - 100))
    }

    func testAFailureIsRememberedByTheArchiveNotByTheVersion() {
        let failed = Me.manifest("0.4.1", digest: Me.digest)
        var state = Me.state(failed)
        let failure = UpdateState.Failure(zipSHA256: Me.digest, kind: .refused(.provenance), at: Me.now)
        state.failures = [failure]
        XCTAssertEqual(UpdatePolicy.assess(failed, state: state, facts: Me.facts()), .failedBefore(failure))
        XCTAssertEqual(next(.automatic, state, Me.facts()), .idle(until: UpdatePolicy.nextCheck(state: state, facts: Me.facts())))
        XCTAssertEqual(next(.automatic, state, Me.facts(request: .install(offTunnelConfirmed: true))), .idle(until: nil),
                       "nor by the user's word")
        // The same version with another archive is another update: a forged manifest that named
        // a genuine version cannot have put that version on the list.
        let genuine = Me.manifest("0.4.1", digest: Me.otherDigest)
        XCTAssertEqual(UpdatePolicy.assess(genuine, state: state, facts: Me.facts()), .applicable)
        state.available = genuine
        XCTAssertEqual(next(.automatic, state, Me.facts()), .download(genuine))
        // The same archive under another version is the archive that failed.
        XCTAssertEqual(UpdatePolicy.assess(Me.manifest("0.4.2", digest: Me.digest), state: state, facts: Me.facts()), .failedBefore(failure))
    }

    func testAFailureIsLeftAloneForSevenDays() {
        let manifest = Me.manifest()
        var state = Me.state(manifest)
        let failure = UpdateState.Failure(zipSHA256: Me.digest, kind: .swap(.helperNotStarted), at: Me.now, provenVersion: manifest.version)
        state.failures = [failure]
        let week: Double = 7 * 86_400
        XCTAssertEqual(UpdatePolicy.assess(manifest, state: state, facts: Me.facts(now: Me.now + week - 1)), .failedBefore(failure))
        XCTAssertEqual(UpdatePolicy.assess(manifest, state: state, facts: Me.facts(now: Me.now + week)), .applicable)
        XCTAssertEqual(UpdatePolicy.assess(manifest, state: state, facts: Me.facts(now: Me.now - 30 * 86_400)), .failedBefore(failure),
                       "the clock was set back: not older than seven days")
        // The newest failure of the archive is the one that counts.
        let later = UpdateState.Failure(zipSHA256: Me.digest, kind: .refused(.signature), at: Me.now + week - 10)
        state.failures.append(later)
        XCTAssertEqual(UpdatePolicy.assess(manifest, state: state, facts: Me.facts(now: Me.now + week)), .failedBefore(later))
    }

    // MARK: Transitions

    func testWhatACheckReadReplacesWhatWasKnown() {
        var state = UpdateState()
        state.checked(.failure(.network), now: Me.now)
        XCTAssertEqual(state.lastCheck, UpdateState.Check(at: Me.now, outcome: .unreachable))
        XCTAssertNil(state.available)
        state.checked(.success(Data("<html>".utf8)), now: Me.now + 1)
        XCTAssertEqual(state.lastCheck, UpdateState.Check(at: Me.now + 1, outcome: .unreadable))
        XCTAssertNil(state.available)

        let first = Me.manifest()
        state.checked(.success(first.encoded()), now: Me.now + 2)
        XCTAssertEqual(state.lastCheck, UpdateState.Check(at: Me.now + 2, outcome: .read))
        XCTAssertEqual(state.available, first)
        state.downloadedSHA256 = first.zipSHA256
        state.retryAfter = Me.now + 500
        // The same again changes nothing that is kept.
        state.checked(.success(first.encoded()), now: Me.now + 3)
        XCTAssertEqual(state.downloadedSHA256, first.zipSHA256)
        XCTAssertEqual(state.retryAfter, Me.now + 500)
        // A check that fails keeps what was named before.
        state.checked(.failure(.status), now: Me.now + 4)
        XCTAssertEqual(state.available, first)
        XCTAssertEqual(state.downloadedSHA256, first.zipSHA256)
        // Another archive: what lies in the folder is not it.
        let second = Me.manifest("0.4.2", digest: Me.otherDigest)
        state.checked(.success(second.encoded()), now: Me.now + 5)
        XCTAssertEqual(state.available, second)
        XCTAssertNil(state.downloadedSHA256)
        XCTAssertNil(state.retryAfter)
    }

    func testADownloadCountsOnlyWhenItIsExactlyWhatTheManifestNamed() {
        let manifest = Me.manifest()
        func downloaded(_ zip: Result<UpdateFetched, UpdateFetchError>) -> Bool {
            var state = Me.state(manifest)
            let here = state.downloaded(manifest, zip: zip, now: Me.now)
            XCTAssertEqual(state.downloadedSHA256, here ? manifest.zipSHA256 : nil)
            XCTAssertEqual(state.retryAfter, here ? nil : Me.now + 3600)
            XCTAssertTrue(state.failures.isEmpty, "a download that broke says nothing against the published build")
            return here
        }
        XCTAssertTrue(downloaded(.success(.file(name: manifest.zipName, bytes: manifest.zipBytes, sha256: manifest.zipSHA256))))
        XCTAssertFalse(downloaded(.success(.file(name: manifest.zipName, bytes: manifest.zipBytes, sha256: Me.otherDigest))))
        XCTAssertFalse(downloaded(.success(.file(name: manifest.zipName, bytes: manifest.zipBytes - 1, sha256: manifest.zipSHA256))))
        XCTAssertFalse(downloaded(.success(.file(name: "ZoneCloak-0.4.2-macos15.zip", bytes: manifest.zipBytes, sha256: manifest.zipSHA256))))
        XCTAssertFalse(downloaded(.success(.bytes(Data()))))
        for error in UpdateFetchError.allCases { XCTAssertFalse(downloaded(.failure(error)), "\(error)") }
    }

    func testTheHelpersAnswerSettlesASubmission() {
        let manifest = Me.manifest()
        let proven = ReleaseVersion("0.4.1")!
        var state = Me.state(manifest, downloaded: true)
        XCTAssertNil(state.answered(.accepted(version: proven), now: Me.now), "nothing was submitted")
        XCTAssertNil(state.installing)

        state.submitted(manifest, now: Me.now)
        XCTAssertNil(state.answered(.accepted(version: proven), now: Me.now + 20))
        XCTAssertEqual(state.installing, UpdateState.InFlight(zipSHA256: manifest.zipSHA256, acceptedVersion: proven, since: Me.now),
                       "accepted: the result is waited for")

        for refusal in UpdateRefusal.allCases where refusal != .busy {
            var state = Me.state(manifest, downloaded: true)
            state.submitted(manifest, now: Me.now)
            let failure = state.answered(.refused(refusal), now: Me.now + 20)
            XCTAssertEqual(failure, UpdateState.Failure(zipSHA256: manifest.zipSHA256, kind: .refused(refusal), at: Me.now + 20), "\(refusal)")
            XCTAssertNil(failure?.provenVersion, "\(refusal): a refusal proves no version")
            XCTAssertEqual(state.failures, failure.map { [$0] } ?? [])
            XCTAssertNil(state.installing)
            XCTAssertEqual(next(.automatic, state, Me.facts(now: Me.now + 30, idle: 900)).isIdle, true, "\(refusal): not tried again")
        }
    }

    func testTheResultFileSettlesTheInstallItIsAbout() {
        let manifest = Me.manifest()
        let proven = ReleaseVersion("0.4.1")!
        func flying() -> UpdateState {
            var state = Me.state(manifest, downloaded: true)
            state.submitted(manifest, now: Me.now)
            state.answered(.accepted(version: proven), now: Me.now + 1)
            return state
        }
        // Another archive's result (an older update's, still in the helper's folder) is no news.
        var state = flying()
        let old = UpdateResult(version: ReleaseVersion("0.4.0")!, zipSHA256: Me.otherDigest, outcome: .installed, at: Me.now - 86_400)!
        XCTAssertNil(state.settled(old, now: Me.now + 30))
        XCTAssertNotNil(state.installing)
        // Nor is any result while nothing is in flight.
        var idle = Me.state(manifest)
        XCTAssertNil(idle.settled(UpdateResult(version: proven, zipSHA256: Me.digest, outcome: .installed, at: Me.now)!, now: Me.now))
        XCTAssertNil(idle.lastInstalled)

        let installed = UpdateResult(version: proven, zipSHA256: Me.digest, outcome: .installed, at: Me.now + 25)!
        XCTAssertEqual(state.settled(installed, now: Me.now + 30), .installed(proven))
        XCTAssertNil(state.installing)
        XCTAssertNil(state.available)
        XCTAssertNil(state.downloadedSHA256)
        XCTAssertEqual(state.lastInstalled, UpdateState.Installed(version: proven, at: Me.now + 30))
        XCTAssertTrue(state.failures.isEmpty)

        for outcome in [UpdateResult.Outcome.rolledBack(.helperNotStarted), .failed(.rollbackIncomplete), .failed(.notPrepared)] {
            var state = flying()
            let result = UpdateResult(version: proven, zipSHA256: Me.digest, outcome: outcome, at: Me.now + 25)!
            guard case .failed(let failure)? = state.settled(result, now: Me.now + 30) else { return XCTFail("\(outcome)") }
            XCTAssertTrue(failure.kind.provenSwapFailure, "\(outcome)")
            XCTAssertEqual(failure.provenVersion, proven, "the version of the helper's result, not the manifest's")
            XCTAssertEqual(failure.zipSHA256, Me.digest)
            XCTAssertEqual(state.failures, [failure])
            XCTAssertNil(state.installing)
            XCTAssertNil(state.downloadedSHA256)
            XCTAssertEqual(state.available, manifest, "still named, and left alone: it failed here")
            XCTAssertEqual(UpdatePolicy.assess(manifest, state: state, facts: Me.facts(now: Me.now + 60)), .failedBefore(failure))
        }
    }

    func testAnInstallWithoutAResultEndsAfterTenMinutes() {
        let manifest = Me.manifest()
        let proven = ReleaseVersion("0.4.1")!
        func flying(accepted: Bool) -> UpdateState {
            var state = Me.state(manifest, downloaded: true)
            state.submitted(manifest, now: Me.now)
            if accepted { state.answered(.accepted(version: proven), now: Me.now + 1) }
            return state
        }
        // Accepted, and the old version still runs: the swap failed without a word.
        var state = flying(accepted: true)
        guard case .failed(let silent)? = state.expired(installedVersion: "0.4.0", now: Me.now + 600) else { return XCTFail("no failure") }
        XCTAssertEqual(silent, UpdateState.Failure(zipSHA256: Me.digest, kind: .noResult, at: Me.now + 600, provenVersion: proven))
        XCTAssertNil(state.installing)
        XCTAssertNil(state.downloadedSHA256)
        // Accepted, and the new version runs: only the result is missing.
        state = flying(accepted: true)
        XCTAssertEqual(state.expired(installedVersion: "0.4.1", now: Me.now + 600), .installed(proven))
        XCTAssertTrue(state.failures.isEmpty)
        XCTAssertNil(state.available)
        // Replaced before the helper's answer came: the running version says it happened.
        state = flying(accepted: false)
        XCTAssertEqual(state.expired(installedVersion: "0.4.1", now: Me.now + 600), .installed(proven))
        XCTAssertTrue(state.failures.isEmpty)
        // Never answered, and the old version runs: whether it was proven is not known.
        state = flying(accepted: false)
        guard case .failed(let unknown)? = state.expired(installedVersion: "0.4.0", now: Me.now + 600) else { return XCTFail("no failure") }
        XCTAssertEqual(unknown, UpdateState.Failure(zipSHA256: Me.digest, kind: .unsettled, at: Me.now + 600))
        XCTAssertFalse(unknown.kind.provenSwapFailure)
        XCTAssertNil(unknown.provenVersion)
        // Nothing in flight: nothing to end.
        var idle = Me.state(manifest)
        XCTAssertNil(idle.expired(installedVersion: "0.4.0", now: Me.now))
    }

    func testOnlySoManyFailuresAreKept() {
        var state = UpdateState()
        for index in 0..<40 {
            state.remember(UpdateState.Failure(zipSHA256: Me.digest, kind: .noResult, at: Me.now + Double(index)))
        }
        XCTAssertEqual(state.failures.count, UpdatePolicy.maxFailures)
        XCTAssertEqual(state.failures.last?.at, Me.now + 39, "the newest stay")
        XCTAssertEqual(state.failures.first?.at, Me.now + 24)
    }

    func testOnlyAProvenSwapFailureIsOne() {
        for refusal in UpdateRefusal.allCases { XCTAssertFalse(UpdateFailureKind.refused(refusal).provenSwapFailure, "\(refusal)") }
        for word in UpdateFailureWord.allCases { XCTAssertTrue(UpdateFailureKind.swap(word).provenSwapFailure, "\(word)") }
        XCTAssertTrue(UpdateFailureKind.noResult.provenSwapFailure)
        XCTAssertFalse(UpdateFailureKind.unsettled.provenSwapFailure)
    }

    // MARK: The file

    private func temporaryStore() throws -> Store {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("zc-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return Store(home: home)
    }

    func testWhatIsKeptComesBackAsItWasWritten() throws {
        let store = try temporaryStore()
        XCTAssertEqual(store.loadUpdate(), UpdatePersisted(), "no file: a fresh one")
        let manifest = Me.manifest()
        var state = Me.state(manifest, downloaded: true)
        state.installing = UpdateState.InFlight(zipSHA256: Me.digest, acceptedVersion: ReleaseVersion("0.4.1"), since: Me.now)
        state.failures = [UpdateState.Failure(zipSHA256: Me.otherDigest, kind: .refused(.provenance), at: Me.now - 50),
                          UpdateState.Failure(zipSHA256: Me.otherDigest, kind: .swap(.agentNotStarted), at: Me.now - 40,
                                              provenVersion: ReleaseVersion("0.4.0")),
                          UpdateState.Failure(zipSHA256: Me.otherDigest, kind: .noResult, at: Me.now - 30),
                          UpdateState.Failure(zipSHA256: Me.otherDigest, kind: .unsettled, at: Me.now - 20)]
        state.notifiedSHA256 = Me.digest
        state.lastInstalled = UpdateState.Installed(version: ReleaseVersion("0.4.0")!, at: Me.now - 86_400)
        state.retryAfter = Me.now + 100
        for mode in UpdateMode.allCases {
            let kept = UpdatePersisted(settings: UpdateSettings(mode: mode), state: state)
            try store.saveUpdate(kept)
            XCTAssertEqual(store.loadUpdate(), kept, "\(mode)")
        }
        // No address and no path is in the file.
        let text = try String(contentsOf: store.updateURL, encoding: .utf8)
        for absent in ["http", "github", "/Users", "/home", "Library"] { XCTAssertFalse(text.contains(absent), absent) }
        let attributes = try FileManager.default.attributesOfItem(atPath: store.updateURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testAFileThatCannotBeReadStopsNothing() throws {
        let store = try temporaryStore()
        func loaded(_ text: String) throws -> UpdatePersisted {
            try Data(text.utf8).write(to: store.updateURL)
            return store.loadUpdate()
        }
        for garbage in ["", "{", "[]", "null", "\"automatic\"", String(repeating: "x", count: 5000)] {
            XCTAssertEqual(try loaded(garbage), UpdatePersisted(), garbage.prefix(12).description)
        }
        // A mode this version does not know is the default; what else can be read is kept.
        let odd = try loaded(#"{"schemaVersion":1,"settings":{"mode":"hourly"},"state":{"notifiedSHA256":"\#(Me.digest)"}}"#)
        XCTAssertEqual(odd.settings.mode, .automatic)
        XCTAssertEqual(odd.state.notifiedSHA256, Me.digest)
        // Each part by itself: one that is wrong starts afresh, the others stay.
        let parts = try loaded(#"""
        {"schemaVersion":1,"settings":{"mode":"notify"},"state":{
          "lastCheck":{"at":5,"outcome":"read"},
          "available":{"schema":1,"version":"0.4.1","zip":"ZoneCloak-0.4.2-macos15.zip","sha256":"\#(Me.digest)","size":1,"minimumSystem":"15.0"},
          "downloadedSHA256":"../../x","installing":{"zipSHA256":"nope","since":1},
          "failures":[{"zipSHA256":"\#(Me.digest)","kind":{"kind":"refused","word":"provenance"},"at":9},
                      {"zipSHA256":"short","kind":{"kind":"noResult"},"at":9}],
          "notifiedSHA256":7,"lastInstalled":{"version":"v1","at":3},"retryAfter":"soon"}}
        """#)
        XCTAssertEqual(parts.settings.mode, .notify)
        XCTAssertEqual(parts.state.lastCheck, UpdateState.Check(at: 5, outcome: .read))
        XCTAssertNil(parts.state.available, "a manifest in the file is held to the manifest's rules")
        XCTAssertNil(parts.state.downloadedSHA256)
        XCTAssertNil(parts.state.installing)
        XCTAssertEqual(parts.state.failures, [UpdateState.Failure(zipSHA256: Me.digest, kind: .refused(.provenance), at: 9)])
        XCTAssertNil(parts.state.notifiedSHA256)
        XCTAssertNil(parts.state.lastInstalled)
        XCTAssertNil(parts.state.retryAfter)
        // A file a newer version wrote is not guessed at.
        XCTAssertEqual(try loaded(#"{"schemaVersion":2,"settings":{"mode":"off"},"state":{}}"#), UpdatePersisted())
        // More failures than are kept: the newest.
        let many = (0..<40).map { #"{"zipSHA256":"\#(Me.digest)","kind":{"kind":"unsettled"},"at":\#($0)}"# }.joined(separator: ",")
        let capped = try loaded(#"{"schemaVersion":1,"state":{"failures":[\#(many)]}}"#)
        XCTAssertEqual(capped.state.failures.count, UpdatePolicy.maxFailures)
        XCTAssertEqual(capped.state.failures.last?.at, 39)
    }

    // MARK: The status line

    func testTheStatusSaysWhatIsUnderWayThenWhatWaitsThenTheLatestNews() {
        let manifest = Me.manifest()
        let version = manifest.version
        func status(_ mode: UpdateMode = .automatic, _ state: UpdateState, activity: UpdateActivity = .idle, facts: UpdateFacts = Me.facts(),
                    channel: Bool = true) -> UpdateStatus {
            UpdatePolicy.status(settings: UpdateSettings(mode: mode), state: state, activity: activity, facts: facts, hasChannel: channel)
        }
        XCTAssertEqual(status(.automatic, Me.state(manifest), channel: false), .unavailable)
        XCTAssertEqual(status(.automatic, UpdateState()), .neverChecked)
        XCTAssertEqual(status(.automatic, UpdateState(), activity: .checking), .checking)
        XCTAssertEqual(status(.automatic, Me.state(nil)), .upToDate(checkedAt: Me.now - 100))
        XCTAssertEqual(status(.automatic, Me.state(manifest), facts: Me.facts(installed: "0.4.1")), .upToDate(checkedAt: Me.now - 100))
        var unreachable = UpdateState()
        unreachable.lastCheck = UpdateState.Check(at: Me.now - 7, outcome: .unreachable)
        XCTAssertEqual(status(.automatic, unreachable), .checkFailed(at: Me.now - 7))

        XCTAssertEqual(status(.automatic, Me.state(manifest)), .available(version))
        XCTAssertEqual(status(.notify, Me.state(manifest)), .available(version))
        XCTAssertEqual(status(.automatic, Me.state(manifest), activity: .downloading(manifest)), .downloading(version))
        XCTAssertEqual(status(.automatic, Me.state(manifest, downloaded: true)), .waitingForQuiet(version))
        XCTAssertEqual(status(.notify, Me.state(manifest, downloaded: true)), .available(version), "waits for the user, not for quiet")
        XCTAssertEqual(status(.automatic, Me.state(manifest, downloaded: true), activity: .submitting(manifest)), .installing(version))
        XCTAssertEqual(status(.automatic, Me.state(manifest), facts: Me.facts(system: "14.6")), .needsNewerSystem(version))

        var broken = Me.state(manifest)
        broken.downloaded(manifest, zip: .failure(.network), now: Me.now)
        XCTAssertEqual(status(.automatic, broken), .downloadFailed(version))
        XCTAssertEqual(status(.automatic, broken, facts: Me.facts(now: Me.now + 3600)), .available(version))

        var flying = Me.state(manifest, downloaded: true)
        flying.submitted(manifest, now: Me.now)
        XCTAssertEqual(status(.automatic, flying), .installing(version), "the manifest's version until the helper names one")
        let proven = ReleaseVersion("0.4.2")!
        flying.answered(.accepted(version: proven), now: Me.now)
        XCTAssertEqual(status(.automatic, flying), .installing(proven), "then the helper's")

        var done = flying
        XCTAssertNotNil(done.settled(UpdateResult(version: proven, zipSHA256: Me.digest, outcome: .installed, at: Me.now)!, now: Me.now))
        XCTAssertEqual(status(.automatic, done, facts: Me.facts(installed: "0.4.2")), .installed(proven))
        // A later check is the later news.
        done.checked(.success(Me.manifest("0.4.2").encoded()), now: Me.now + 86_400)
        XCTAssertEqual(status(.automatic, done, facts: Me.facts(now: Me.now + 86_400, installed: "0.4.2")), .upToDate(checkedAt: Me.now + 86_400))

        var refused = Me.state(manifest, downloaded: true)
        refused.submitted(manifest, now: Me.now)
        let failure = refused.answered(.refused(.provenance), now: Me.now)!
        XCTAssertEqual(status(.automatic, refused), .failed(failure))
        XCTAssertEqual(status(.notify, refused), .failed(failure))
        XCTAssertEqual(status(.automatic, refused, facts: Me.facts(now: Me.now + 8 * 86_400)), .available(version), "after seven days")
    }
}

private extension UpdateStep {
    var isIdle: Bool {
        if case .idle = self { return true }
        return false
    }
}

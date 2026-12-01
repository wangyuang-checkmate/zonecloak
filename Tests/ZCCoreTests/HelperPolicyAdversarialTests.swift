import XCTest
@testable import ZCCore

/// The edges of the helper's policy, record and channel: what the agent can learn from the
/// replies by trying one value after another, a clock stepped back, a record file written by
/// hand, hostile messages, and the bounds of every check.
final class HelperPolicyAdversarialTests: XCTestCase {

    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Asia/Kolkata", "Europe/Berlin", "America/New_York",
                                              "America/Los_Angeles"])
    private let salt = "fixed-salt-for-tests-0001"
    /// The home network's public address, as its router reports it.
    private let homeV4 = "198.51.100.23"
    /// An address of a physical interface at home.
    private let homeV6 = "2001:db8:1234:5600::1"
    /// A VPN exit.
    private let exitV4 = "203.0.113.7"
    private let ownLink = "/var/db/timezone/zoneinfo/Asia/Shanghai"
    private let userHome = "/Users/alice"

    // MARK: Helpers

    private func ip(_ text: String) -> IPAddress {
        IPAddress(text)!
    }

    private func fingerprint(_ addresses: [String]) -> HomeFingerprint03 {
        var home = HomeFingerprint03(salt: salt)!
        for text in addresses { home.learn(ip(text)) }
        return home
    }

    private func startedRecord(link: String? = nil) -> HelperRecord {
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, link ?? ownLink, at: 100)
        record.home = fingerprint([homeV4, homeV6])
        return record
    }

    private func proposal(_ address: String? = nil, zone: String = "Asia/Tokyo",
                          evidence: ExitProposalSubmission.Evidence = .throughNode) -> ExitProposalSubmission {
        ExitProposalSubmission(ip: ip(address ?? exitV4), zone: zone, evidence: evidence)
    }

    private func consider(_ proposal: ExitProposalSubmission, _ record: inout HelperRecord, at now: Timestamp = 1_000) -> HelperVerdict {
        HelperPolicy.consider(proposal, record: &record, now: now, catalog: catalog)
    }

    /// What the agent sees of one submission: the bytes of the reply, and the status after it.
    private func observed(_ proposal: ExitProposalSubmission, on record: HelperRecord, at now: Timestamp) throws -> (Data, Data) {
        var copy = record
        let verdict = consider(proposal, &copy, at: now)
        return (try HelperChannel.encode(verdict.reply), try HelperChannel.encode(HelperReply.status(HelperStatus(record: copy))))
    }

    private func printouts(_ value: Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), String(reflecting: value), "\([value])", "\(Optional(value) as Any)", dumped]
    }

    private func decodeError(_ text: String) -> HelperMessageError? {
        do {
            _ = try HelperChannel.decodeRequest(Data(text.utf8), catalog: catalog, userHome: userHome)
            return nil
        } catch {
            return error as? HelperMessageError
        }
    }

    // MARK: - What the replies give away

    /// Whatever the state, a submission whose address is home and one whose address is not must
    /// look the same to the agent unless the zone really changes (which is rate-limited and seen
    /// by every app anyway). Otherwise the agent, or whatever speaks for it, could test address
    /// after address against the root-only fingerprint for free: submit the zone in effect with
    /// a candidate address and read the reply.
    func testTheRepliesCannotTellAHomeAddressFromAnyOtherInTheZoneInEffect() throws {
        var following = startedRecord()
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &following, at: 1_000), .accept("Asia/Tokyo"))
        var manual = startedRecord()
        XCTAssertEqual(HelperPolicy.manual("Europe/Berlin", record: &manual, now: 1_000, catalog: catalog), .fixed("Europe/Berlin"))
        var stopped = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &stopped, at: 0)
        _ = consider(proposal(zone: "Europe/Berlin"), &stopped, at: 10)
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &stopped, at: 20), .refuse(.tooManyRegionChanges))

        let pairs = [(homeV4, "198.51.100.24"), ("::ffff:198.51.100.23", "203.0.113.99"),
                     ("2001:db8:1234:56aa::7", "2001:db8:1234:5700::7")]
        for (record, zone) in [(following, "Asia/Tokyo"), (manual, "Europe/Berlin"), (stopped, "Europe/Berlin")] {
            for (home, other) in pairs {
                XCTAssertTrue(record.home?.matches(ip: ip(home)) == true && record.home?.matches(ip: ip(other)) == false)
                for evidence in [ExitProposalSubmission.Evidence.throughNode, .unverified] {
                    let atHome = try observed(proposal(home, zone: zone, evidence: evidence), on: record, at: 1_100)
                    let elsewhere = try observed(proposal(other, zone: zone, evidence: evidence), on: record, at: 1_100)
                    XCTAssertEqual(atHome.0, elsewhere.0, "the reply tells \(record.following) home from not home")
                    XCTAssertEqual(atHome.1, elsewhere.1)
                }
            }
        }
    }

    func testTheReplyToARefusalIsRefusedWhateverTheReason() {
        for reason in RefusalReason.allCases {
            XCTAssertEqual(HelperVerdict.refuse(reason).reply, .refused, reason.rawValue)
        }
        XCTAssertEqual(HelperVerdict.accept("Asia/Tokyo").reply, .accepted)
    }

    // MARK: - Region changes and the clock

    func testAClockSteppedBackALittleStillCountsTheChangeJustMade() {
        var changed = startedRecord()
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &changed, at: 10_000), .accept("Asia/Tokyo"))
        XCTAssertEqual(consider(proposal(zone: "Europe/Berlin"), &changed, at: 10_100), .accept("Europe/Berlin"))
        // The clock is stepped back a minute (a time server after a wake): the change of a moment
        // ago is still within the hour, and a second one now is the second within an hour.
        var record = changed
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &record, at: 10_040), .refuse(.tooManyRegionChanges))
        XCTAssertTrue(record.stoppedFollowing)
        XCTAssertEqual(record.acceptedZone, "Europe/Berlin")

        // Once the clock as it now runs has passed the hour after that change, a change is allowed.
        var early = changed
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &early, at: 13_699), .refuse(.tooManyRegionChanges))
        var later = changed
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &later, at: 13_700), .accept("America/New_York"))
    }

    /// Random runs of submissions: zones that flap (under several names, and some not zones at
    /// all), home and other addresses in both families and spellings, every kind of evidence, a
    /// clock now and then stepped back (by less than an hour in all), and an administrator who
    /// now and then resets a stop. Whatever the order, no two region changes are less than an
    /// hour apart in real time, nothing but an acceptance or a stop changes the record, and the
    /// reply says "accepted" only for an acceptance.
    func testNoRunOfSubmissionsChangesRegionTwiceWithinAnHour() {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        let zones = ["Asia/Tokyo", "Asia/Shanghai", "Asia/Chongqing", "Asia/Calcutta", "Asia/Kolkata", "Europe/Berlin",
                     "America/New_York", "Europe/Atlantis"]
        let addresses = [exitV4, "203.0.113.99", homeV4, "::ffff:198.51.100.23", "2001:db8:1234:56aa::7", "2001:db8:ffff::1",
                         "192.168.1.9"]
        var accepted = 0
        var stops = 0
        for run in 0..<300 {
            var record = startedRecord()
            if run % 3 == 1 { record.home = fingerprint([homeV6]) }
            if run % 3 == 2 { record.home = nil }
            var real: Double = 0
            var steppedBack: Double = 0
            var changes: [Double] = []
            for _ in 0..<60 {
                real += Double(next(1_200))
                if next(6) == 0, steppedBack < 3_000 { steppedBack += Double(next(600)) }
                let now = real - steppedBack
                let before = record
                let submission = ExitProposalSubmission(ip: ip(addresses[next(addresses.count)]), zone: zones[next(zones.count)],
                                                        evidence: ExitProposalSubmission.Evidence.allCases[next(3)])
                let verdict = consider(submission, &record, at: now)
                switch verdict {
                case .accept(let zone):
                    accepted += 1
                    XCTAssertEqual(verdict.reply, .accepted)
                    XCTAssertTrue(before.enabled && before.following == .following)
                    XCTAssertNotEqual(before.home?.matches(ip: submission.ip), true)
                    XCTAssertNotEqual(submission.evidence, .direct)
                    XCTAssertEqual(catalog.validate(zone), zone)
                    if ZoneCatalog.equivalent(zone, "Asia/Shanghai") {
                        // Spec v2 §2.8: only with the client's word that the echo went through a node,
                        // or a fingerprint that knows home addresses of the family.
                        XCTAssertTrue(submission.evidence == .throughNode || before.home?.knows(submission.ip.family) == true,
                                      "the Mac's own zone from an unknown network")
                    }
                    if before.acceptedZone != nil {
                        if let last = changes.last {
                            XCTAssertGreaterThanOrEqual(real - last, HelperPolicy.regionChangeWindow, "run \(run)")
                        }
                        changes.append(real)
                    }
                case .refuse(let reason):
                    XCTAssertEqual(verdict.reply, .refused)
                    if reason == .tooManyRegionChanges {
                        stops += 1
                        XCTAssertTrue(record.stoppedFollowing)
                        XCTAssertEqual(record.acceptedZone, before.acceptedZone)
                    } else {
                        XCTAssertEqual(record, before, reason.rawValue)
                    }
                }
                if before.stoppedFollowing { XCTAssertTrue(record.stoppedFollowing) }
                if record.stoppedFollowing, next(5) == 0 {
                    XCTAssertEqual(HelperPolicy.manual(nil, record: &record, now: now, catalog: catalog), .following)
                    changes = []
                }
            }
        }
        // The runs did reach the states they are about.
        XCTAssertGreaterThan(accepted, 300)
        XCTAssertGreaterThan(stops, 30)
    }

    func testTheHourEndsAnHourAfterTheChangeAndNotBefore() {
        var record = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &record, at: 0)
        _ = consider(proposal(zone: "Europe/Berlin"), &record, at: 100)
        var early = record
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &early, at: 3_699.999), .refuse(.tooManyRegionChanges))
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &record, at: 3_700), .accept("America/New_York"))
    }

    func testARefusedSubmissionIsNoRegionChange() {
        var record = startedRecord()
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &record, at: 0), .accept("Asia/Tokyo"))
        // None of these moves the zone, so none of them may use up the hour's one change.
        XCTAssertEqual(consider(proposal(homeV4, zone: "Europe/Berlin"), &record, at: 10), .refuse(.homeNetwork))
        XCTAssertEqual(consider(proposal(zone: "Europe/Berlin", evidence: .direct), &record, at: 20), .refuse(.evidenceDirect))
        XCTAssertEqual(consider(proposal(zone: "Europe/Atlantis"), &record, at: 30), .refuse(.invalidZone))
        XCTAssertEqual(consider(proposal(zone: "Asia/Shanghai", evidence: .unverified), &record, at: 35), .accept("Asia/Shanghai"))
        XCTAssertEqual(record.regionChanges, [35])
        XCTAssertEqual(consider(proposal(zone: "Europe/Berlin"), &record, at: 40), .refuse(.tooManyRegionChanges))
    }

    func testAStopSurvivesARestartOfTheHelper() throws {
        var record = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &record, at: 0)
        _ = consider(proposal(zone: "Europe/Berlin"), &record, at: 10)
        _ = consider(proposal(zone: "America/New_York"), &record, at: 20)
        var restarted = try HelperRecord.decode(try record.encoded())
        XCTAssertEqual(restarted, record)
        XCTAssertTrue(restarted.stoppedFollowing)
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &restarted, at: 100_000), .refuse(.followingStopped))
    }

    func testTheZoneInEffectDoesNotResumeFollowingAfterAStop() {
        var record = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &record, at: 0)
        _ = consider(proposal(zone: "Europe/Berlin"), &record, at: 10)
        _ = consider(proposal(zone: "America/New_York"), &record, at: 20)
        let stopped = record
        XCTAssertEqual(consider(proposal(zone: "Europe/Berlin"), &record, at: 30), .refuse(.unchanged))
        XCTAssertEqual(record, stopped)
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &record, at: 100_000), .refuse(.followingStopped))
    }

    func testAnAdministratorsZoneEndsAStopAndClearingItResumesFollowing() {
        var record = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &record, at: 0)
        _ = consider(proposal(zone: "Europe/Berlin"), &record, at: 10)
        _ = consider(proposal(zone: "America/New_York"), &record, at: 20)
        XCTAssertEqual(HelperPolicy.manual("Asia/Kolkata", record: &record, now: 30, catalog: catalog), .fixed("Asia/Kolkata"))
        XCTAssertEqual(record.following, .manual)
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &record, at: 40), .refuse(.manualZone))
        XCTAssertEqual(HelperPolicy.manual(nil, record: &record, now: 50, catalog: catalog), .following)
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &record, at: 60), .accept("America/New_York"))
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &record, at: 70), .refuse(.tooManyRegionChanges))
    }

    func testWhileProtectionIsOffEvenTheZoneInEffectIsRefused() {
        var record = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &record, at: 0)
        record.enabled = false
        let before = record
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &record, at: 10), .refuse(.disabled))
        XCTAssertEqual(record, before)
    }

    func testTheSameSubmissionOnTheSameRecordGetsTheSameVerdict() {
        for zone in ["Asia/Tokyo", "Asia/Shanghai", "Asia/Calcutta", "Europe/Atlantis"] {
            for evidence in ExitProposalSubmission.Evidence.allCases {
                var first = startedRecord()
                var second = startedRecord()
                XCTAssertEqual(consider(proposal(zone: zone, evidence: evidence), &first, at: 500),
                               consider(proposal(zone: zone, evidence: evidence), &second, at: 500))
                XCTAssertEqual(first, second)
            }
        }
    }

    // MARK: - The Mac's own zone

    func testTheMacsOwnZoneUnderAnOldNameIsStillItsOwnZone() {
        for (link, zone) in [("/var/db/timezone/zoneinfo/PRC", "Asia/Shanghai"),
                             ("/usr/share/zoneinfo/US/Pacific", "America/Los_Angeles"),
                             ("/var/db/timezone/zoneinfo/Asia/Chongqing", "Asia/Shanghai")] {
            var record = startedRecord(link: link)
            record.home = fingerprint([homeV6])
            XCTAssertEqual(consider(proposal(zone: zone, evidence: .unverified), &record), .refuse(.homeZone), link)
        }
    }

    func testAFingerprintWithEntriesNoAddressCanMatchKnowsNoHomeNetwork() throws {
        // A record edited by hand, or damaged: entries that are no digest of this scheme match no
        // address, so they must not make the family look known (and an exit in the Mac's own zone
        // look like another network).
        for entries in [[""], ["not a digest"], [String(repeating: "A", count: 64)], [String(repeating: "0", count: 63)]] {
            let json = try JSONSerialization.data(withJSONObject: ["scheme": 1, "salt": salt, "ipv4": entries, "ipv6": entries])
            let home = try StateCoding.decode(HomeFingerprint03.self, from: json)
            XCTAssertFalse(home.knows(.ipv4), "\(entries)")
            XCTAssertFalse(home.knows(.ipv6), "\(entries)")
            var record = startedRecord()
            record.home = home
            XCTAssertFalse(HelperStatus(record: record).homeKnown)
            XCTAssertEqual(consider(proposal(zone: "Asia/Shanghai", evidence: .unverified), &record), .refuse(.homeZone), "\(entries)")
        }
        // A real digest among them still counts.
        let digest = fingerprint([homeV4]).ipv4[0]
        let json = try JSONSerialization.data(withJSONObject: ["scheme": 1, "salt": salt, "ipv4": ["junk", digest]])
        let home = try StateCoding.decode(HomeFingerprint03.self, from: json)
        XCTAssertTrue(home.knows(.ipv4))
        XCTAssertTrue(home.matches(ip: ip(homeV4)))
    }

    // MARK: - The fingerprint

    func testAnAddressOfOneFamilyNeverMatchesANetworkOfTheOther() {
        // 32.1.13.184 has the same four bytes as the start of 2001:db8::/32.
        let v6Home = fingerprint([homeV6])
        XCTAssertFalse(v6Home.matches(ip: ip("32.1.13.184")))
        let v4Home = fingerprint(["32.1.13.184"])
        XCTAssertFalse(v4Home.matches(ip: ip("2001:db8:1234:5600::1")))
        XCTAssertFalse(v4Home.matches(ip: ip("2001:db8::")))
        XCTAssertTrue(v4Home.matches(ip: ip("::ffff:32.1.13.184")))
    }

    func testEveryByteOfAnIPv4AddressCounts() {
        let home = fingerprint([homeV4])
        for neighbour in ["199.51.100.23", "198.50.100.23", "198.51.99.23", "198.51.100.22", "198.51.100.151"] {
            XCTAssertFalse(home.matches(ip: ip(neighbour)), neighbour)
        }
    }

    func testOnlyTheFirstFiftySixBitsOfAnIPv6AddressCount() {
        let home = fingerprint([homeV6])
        for inside in ["2001:db8:1234:5600::", "2001:db8:1234:56ff:ffff:ffff:ffff:ffff", "2001:db8:1234:5680::1"] {
            XCTAssertTrue(home.matches(ip: ip(inside)), inside)
        }
        // A difference in any of the first seven bytes, down to the 56th bit, is another network.
        for outside in ["2001:db8:1234:5700::", "2001:db8:1234:5500::", "2001:db8:1235:5600::", "2001:db9:1234:5600::",
                        "3001:db8:1234:5600::", "2001:db8:1234:d600::"] {
            XCTAssertFalse(home.matches(ip: ip(outside)), outside)
        }
        // Every address of one /56 is one network.
        var many = fingerprint([homeV6])
        many.learn(ip("2001:db8:1234:56ff::9"))
        many.learn(ip("2001:db8:1234:5642:abcd::1"))
        XCTAssertEqual(many.ipv6.count, 1)
    }

    func testAnAddressInItsMappedSpellingIsLearnedAsItself() {
        let home = fingerprint(["::ffff:198.51.100.23"])
        XCTAssertEqual(home.ipv4.count, 1)
        XCTAssertEqual(home.ipv6, [])
        XCTAssertTrue(home.matches(ip: ip(homeV4)))
    }

    func testASaltIsMeasuredInBytes() {
        // Five characters of three bytes each are fifteen bytes; six are eighteen.
        XCTAssertNil(HomeFingerprint03(salt: String(repeating: "盐", count: 5)))
        XCTAssertNotNil(HomeFingerprint03(salt: String(repeating: "盐", count: 6)))
    }

    func testEachFamilyKeepsItsOwnMostRecentNetworks() {
        var home = HomeFingerprint03(salt: salt)!
        let limit = HomeFingerprint03.maxPerFamily
        for n in 1...limit { home.learn(ip("198.51.100.\(n)")) }
        for n in 1...(limit + 1) { home.learn(ip("2001:db8:\(n)::1")) }
        XCTAssertEqual(home.ipv4.count, limit)
        XCTAssertEqual(home.ipv6.count, limit)
        XCTAssertTrue(home.matches(ip: ip("198.51.100.1")), "IPv6 networks do not push out IPv4 ones")
        XCTAssertFalse(home.matches(ip: ip("2001:db8:1::1")))
        XCTAssertTrue(home.matches(ip: ip("2001:db8:\(limit + 1)::1")))
    }

    // MARK: - The record

    func testARecordedOriginalPrintsTheSameWhetherOrNotThereWasOne() {
        // No link on record is a Mac in universal time: "none" in a log line names the real zone.
        let none = HelperOriginals.Entry<String>(value: nil, at: 5)
        let link = HelperOriginals.Entry<String>(value: ownLink, at: 5)
        XCTAssertEqual(printouts(none), printouts(link))
        var originals = HelperOriginals()
        originals.keep(\.zoneLink, nil, at: 5)
        var linked = HelperOriginals()
        linked.keep(\.zoneLink, ownLink, at: 5)
        XCTAssertEqual(printouts(originals), printouts(linked))
        XCTAssertEqual(printouts(originals.zoneLink as Any), printouts(linked.zoneLink as Any))
    }

    func testAFollowingStateThatIsNotOneOfTheThreeCountsAsStopped() throws {
        for value in ["7", "null", #""""#, #""Following""#, #"["following"]"#, #"{"state":"following"}"#] {
            let record = try HelperRecord.decode(Data(#"{"schemaVersion": 1, "following": \#(value)}"#.utf8))
            XCTAssertEqual(record.following, .stopped, value)
        }
    }

    func testARecordWhoseSchemaCannotBeReadIsNotInterpreted() {
        for value in [#""1""#, "1.5", "true", "99999999999999999999"] {
            XCTAssertThrowsError(try HelperRecord.decode(Data(#"{"schemaVersion": \#(value)}"#.utf8)), value)
        }
    }

    // MARK: - The channel

    func testAMessageNestedDeeperThanAnyRealOneIsMalformedNotAFault() {
        let depth = HelperChannel.maxMessageBytes / 2 - 2
        let arrays = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        XCTAssertEqual(decodeError(arrays), .malformed)
        let objects = #"{"request":"status","x":"# + String(repeating: #"{"a":"#, count: 10_000) + "1"
            + String(repeating: "}", count: 10_001)
        XCTAssertEqual(decodeError(objects), .malformed)
    }

    func testNamesOnTheWireAreMatchedExactly() {
        for text in [#"{"request":"Status"}"#, #"{"request":"status "}"#, #"{"Request":"status"}"#,
                     #"{"request":"submitExit","exit":{"ip":"203.0.113.7","zone":"Asia/Tokyo","evidence":"ThroughNode"}}"#,
                     #"{"request":"submitExit","exit":{"ip":" 203.0.113.7","zone":"Asia/Tokyo","evidence":"throughNode"}}"#,
                     #"{"request":"submitExit","exit":{"ip":"203.0.113.7","zone":"Asia/Tokyo","evidence":null}}"#,
                     #"{"request":"submitExit","exit":null}"#,
                     #"{"request":"applyFixes","fixes":["LocationServicesOff"]}"#,
                     #"{"request":"applyFixes","fixes":"locationServicesOff"}"#,
                     #"{"request":"manualZone","zone":["Asia/Tokyo"]}"#,
                     #"{"request":"heartbeat","agentVersion":null}"#,
                     #"{"request":"setProtected","apps":null}"#] {
            XCTAssertEqual(decodeError(text), .malformed, text)
        }
    }

    func testTheLargestRequestFitsEvenWhenEveryCharacterOfItsPathsIsEscaped() throws {
        // A quotation mark or a backslash takes two bytes in JSON.
        let apps = (0..<HelperChannel.maxProtectedApps).map { n in
            ProtectedApp(bundleID: "com.example.\(n)." + String(repeating: "a", count: 230),
                         bundlePath: "/Applications/" + String(repeating: n % 2 == 0 ? "\"" : "\\", count: HelperChannel.maxPathBytes - 22)
                            + "\(n).app")
        }
        let request = HelperRequest.setProtected(apps)
        XCTAssertNoThrow(try request.validate(catalog: catalog, userHome: userHome))
        let data = try HelperChannel.encode(request)
        XCTAssertEqual(try HelperChannel.decodeRequest(data, catalog: catalog, userHome: userHome), request)
        // The status that lists them must fit too.
        var record = startedRecord()
        record.protectedApps = apps
        let status = HelperReply.status(HelperStatus(record: record))
        XCTAssertEqual(try HelperChannel.decodeReply(try HelperChannel.encode(status)), status)
    }

    func testAPathThatOnlyLooksLikeAnApplicationsFolderIsRefused() {
        func check(_ path: String) -> HelperMessageError? {
            do {
                try HelperRequest.setProtected([ProtectedApp(bundleID: "com.example.app", bundlePath: path)])
                    .validate(catalog: catalog, userHome: userHome)
                return nil
            } catch {
                return error as? HelperMessageError
            }
        }
        for path in ["/Applications /Firefox.app", "/applications/Firefox.app", "/Applications\u{2215}Firefox.app",
                     "/Applications/Firefox.app/..", "/Applications/Firefox.app/.", "/Applications/Fire\u{7F}fox.app",
                     "/Applications/Firefox.app\u{0}", "/Applications/Firefox.app/Contents", "/Applications/Firefox.APP",
                     "/Users/alice/Applications", "/Users/alice/Applications/", "/Users/alice/Applications/.app",
                     "/./Applications/Firefox.app", "/Users/alice/../alice/Applications/Firefox.app"] {
            XCTAssertEqual(check(path), .path, path)
        }
    }

    func testEachBoundOfTheChannelHoldsToTheByte() {
        // A path of exactly the limit is a path; one byte more is not.
        let name = String(repeating: "a", count: HelperChannel.maxPathBytes - "/Applications/".utf8.count - ".app".utf8.count)
        let longest = "/Applications/" + name + ".app"
        XCTAssertEqual(longest.utf8.count, HelperChannel.maxPathBytes)
        XCTAssertTrue(HelperPolicy.isApplicationPath(longest, userHome: userHome))
        XCTAssertFalse(HelperPolicy.isApplicationPath("/Applications/" + name + "a.app", userHome: userHome))
        // In bytes, not characters: "é" takes two.
        XCTAssertFalse(HelperPolicy.isApplicationPath("/Applications/" + String(name.dropLast()) + "é.app", userHome: userHome))

        // A message of exactly the limit is read (and then refused for what it says); one byte
        // more is not read at all.
        let head = #"{"request":"heartbeat","report":{"exit":{"state":"unconfirmed"},"launchedPids":[],"version":""#
        let tail = #""}}"#
        let exact = head + String(repeating: "1", count: HelperChannel.maxMessageBytes - head.utf8.count - tail.utf8.count) + tail
        XCTAssertEqual(exact.utf8.count, HelperChannel.maxMessageBytes)
        XCTAssertEqual(decodeError(exact), .version)
        XCTAssertEqual(decodeError(" " + exact), .tooLarge)
    }

    func testAnErrorFromTheChannelNamesNoValue() {
        let authorization = #""authorization":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc=","#
        let texts = [#"{"# + authorization + #""request":"manualZone","zone":"Asia/Shanghai-Atlantis"}"#,
                     #"{"request":"submitExit","exit":{"ip":"192.168.7.7","zone":"Asia/Shanghai","evidence":"throughNode"}}"#,
                     #"{"# + authorization
                        + #""request":"setProtected","apps":[{"bundleID":"com.example.app","bundlePath":"/Users/alice/Secret/Shanghai.app"}]}"#,
                     #"{"request":"heartbeat","report":{"version":"0.3.0","exit":{"state":"confirmed","zone":"Asia/Shanghai-Atlantis"},"#
                        + #""launchedPids":[]}}"#]
        for text in texts {
            do {
                _ = try HelperChannel.decodeRequest(Data(text.utf8), catalog: catalog, userHome: userHome)
                XCTFail(text)
            } catch {
                for printed in printouts(error) + [error.localizedDescription] {
                    for secret in ["Shanghai", "192.168", "alice", "Secret"] {
                        XCTAssertFalse(printed.contains(secret), "\(secret) in: \(printed)")
                    }
                }
            }
        }
    }
}

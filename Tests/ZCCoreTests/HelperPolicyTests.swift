import XCTest
@testable import ZCCore

final class HelperPolicyTests: XCTestCase {

    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Asia/Kolkata", "Europe/Berlin", "America/New_York"])
    private let salt = "fixed-salt-for-tests-0001"
    /// The home network's public address, as its router reports it.
    private let homeV4 = "198.51.100.23"
    /// An address of a physical interface at home.
    private let homeV6 = "2001:db8:1234:5600::1"
    /// A VPN exit.
    private let exitV4 = "203.0.113.7"
    /// Where /etc/localtime pointed before the helper changed anything.
    private let ownLink = "/var/db/timezone/zoneinfo/Asia/Shanghai"
    private let userHome = "/Users/alice"
    private let cityBlob = Data(#"{"TimeZoneName":"Asia/Shanghai","Name":"Shanghai","Latitude":31.23,"Longitude":121.47}"#.utf8)

    // MARK: Helpers

    private func ip(_ text: String) -> IPAddress {
        IPAddress(text)!
    }

    private func fingerprint(_ addresses: [String]) -> HomeFingerprint03 {
        var home = HomeFingerprint03(salt: salt)!
        for text in addresses { home.learn(ip(text)) }
        return home
    }

    /// The record after the helper's first start: the Mac's own zone on record, the home network learned.
    private func startedRecord() -> HelperRecord {
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, ownLink, at: 100)
        record.home = fingerprint([homeV4, homeV6])
        return record
    }

    /// A record with every kind of thing in it that must never leave the helper.
    private func populatedRecord() -> HelperRecord {
        var record = startedRecord()
        record.originals.keep(\.automaticZone, true, at: 100)
        record.originals.keep(\.cityKeys, cityBlob, at: 100)
        record.originals.keep(\.locationServices, true, at: 100)
        record.originals.keepIPv6Mode("Automatic", service: "Wi-Fi", at: 100)
        record.originals.keep(\.computerName, "Alice's MacBook Pro", at: 100)
        record.originals.keep(\.localHostName, "Alices-MacBook-Pro", at: 100)
        record.originals.keep(\.hostName, "alice-home.lan", at: 100)
        record.originals.keep(\.regionFormat, "zh_CN", at: 100)
        record.originals.keep(\.ipconfigVerbose, false, at: 100)
        record.protectedApps = [ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app"),
                                ProtectedApp(bundleID: "org.telegram.desktop", bundlePath: "/Applications/Telegram.app")]
        record.acceptedZone = "Asia/Tokyo"
        record.following = .manual
        record.followingSince = 1_500
        record.regionChanges = [1_400]
        return record
    }

    private func proposal(_ address: String? = nil, zone: String = "Asia/Tokyo",
                          evidence: ExitProposalSubmission.Evidence = .throughNode) -> ExitProposalSubmission {
        ExitProposalSubmission(ip: ip(address ?? exitV4), zone: zone, evidence: evidence)
    }

    private func consider(_ proposal: ExitProposalSubmission, _ record: inout HelperRecord, at now: Timestamp = 1_000) -> HelperVerdict {
        HelperPolicy.consider(proposal, record: &record, now: now, catalog: catalog)
    }

    private func problem(_ request: HelperRequest, userHome: String? = nil) -> HelperMessageError? {
        do {
            try request.validate(catalog: catalog, userHome: userHome ?? self.userHome)
            return nil
        } catch {
            return error as? HelperMessageError
        }
    }

    /// Every way a value ends up as text: printed, interpolated, inside a collection, dumped.
    private func printouts(_ value: Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), String(reflecting: value), "\([value])", "\(Optional(value) as Any)", dumped]
    }

    // MARK: - Home fingerprint

    func testTheHomeIPv4AddressMatchesOnlyItself() {
        let home = fingerprint([homeV4])
        XCTAssertTrue(home.matches(ip: ip(homeV4)))
        // The same address in its IPv4-mapped IPv6 spelling is the same exit.
        XCTAssertTrue(home.matches(ip: ip("::ffff:198.51.100.23")))
        // A neighbour in the same /24 is somebody else: the router reports the one address it has.
        XCTAssertFalse(home.matches(ip: ip("198.51.100.24")))
        XCTAssertFalse(home.matches(ip: ip("198.51.101.23")))
        XCTAssertFalse(home.matches(ip: ip(homeV6)))
    }

    func testAnIPv6AddressMatchesByItsSlash56() {
        let home = fingerprint([homeV6])
        // A provider delegates at least a /56 to a household: every address of the home network is in it.
        XCTAssertTrue(home.matches(ip: ip("2001:db8:1234:56ff:abcd::9")))
        XCTAssertTrue(home.matches(ip: ip("2001:db8:1234:5601::1")))
        // The next /56 of the same /48 is another household.
        XCTAssertFalse(home.matches(ip: ip("2001:db8:1234:5700::1")))
        XCTAssertFalse(home.matches(ip: ip(homeV4)))
    }

    func testTheDigestsAreSaltedSHA256OfALabelledValue() {
        let home = fingerprint([exitV4, homeV6])
        // Computed independently: SHA-256 of the salt, a zero byte, the label, a zero byte and the
        // address bytes (all four of an IPv4 address, the first seven of an IPv6 address).
        XCTAssertEqual(home.ipv4, ["89e7cb19678a494a05c305e82332d5da1e8561de587ce7dd88822f2d7a2d89fe"])
        XCTAssertEqual(home.ipv6, ["55742bdef916c52c28def63fcc6d870b282a220bf116d010a79a62ce2bb7d99e"])
        XCTAssertEqual(home.salt, salt)
        XCTAssertEqual(home.scheme, HomeFingerprint03.currentScheme)
    }

    func testAnotherSaltGivesOtherDigests() {
        var other = HomeFingerprint03(salt: "another-salt-for-tests-02")!
        other.learn(ip(exitV4))
        XCTAssertEqual(other.ipv4, ["d17306f9d03ea83ce26e1a5a436dd4395f6948eba17d583cf61623d90b715d51"])
        XCTAssertNotEqual(other.ipv4, fingerprint([exitV4]).ipv4)
        XCTAssertTrue(other.matches(ip: ip(exitV4)))
    }

    func testASaltTooShortToDoASaltsWorkIsRefused() {
        XCTAssertNil(HomeFingerprint03(salt: ""))
        XCTAssertNil(HomeFingerprint03(salt: String(repeating: "s", count: HomeFingerprint03.minSaltBytes - 1)))
        XCTAssertNotNil(HomeFingerprint03(salt: String(repeating: "s", count: HomeFingerprint03.minSaltBytes)))
    }

    func testOnlyAddressesAnInternetServiceCanSeeAreLearned() {
        // A router behind another router, or a provider's shared address space, reports an address
        // no exit can have: learning it would make an empty fingerprint look like it knew home.
        let local = ["192.168.1.1", "10.0.0.1", "172.16.5.4", "172.31.255.1", "100.64.0.1", "100.127.0.1", "127.0.0.1",
                     "169.254.1.1", "0.0.0.0", "192.0.0.9", "198.18.0.1", "198.19.1.1", "224.0.0.1", "240.0.0.1",
                     "255.255.255.255", "fe80::1", "fd12:3456::1", "fc00::1", "ff02::1", "::1", "::", "64:ff9b::1"]
        let home = fingerprint(local)
        XCTAssertEqual(home.ipv4, [])
        XCTAssertEqual(home.ipv6, [])
        XCTAssertFalse(home.knows(.ipv4))
        XCTAssertFalse(home.knows(.ipv6))
        for text in local {
            XCTAssertFalse(HelperPolicy.isInternetAddress(ip(text)), text)
        }
        // The neighbours of those ranges are ordinary addresses.
        for text in ["100.63.255.1", "100.128.0.1", "172.15.0.1", "172.32.0.1", "192.167.1.1", "192.0.1.1", "198.17.0.1",
                     "198.20.0.1", "223.255.255.1", homeV4, exitV4, homeV6, "2a00:1450:4001::1"] {
            XCTAssertTrue(HelperPolicy.isInternetAddress(ip(text)), text)
        }
    }

    func testEachNetworkIsKeptOnceAndOnlyTheMostRecentOnes() {
        var home = fingerprint(["198.51.100.1", "198.51.100.1"])
        XCTAssertEqual(home.ipv4.count, 1)
        let limit = HomeFingerprint03.maxPerFamily
        for n in 2...limit { home.learn(ip("198.51.100.\(n)")) }
        XCTAssertEqual(home.ipv4.count, limit)
        // Seen again, the first becomes the most recent; the next new one pushes out the oldest.
        home.learn(ip("198.51.100.1"))
        home.learn(ip("198.51.100.\(limit + 1)"))
        XCTAssertEqual(home.ipv4.count, limit)
        XCTAssertTrue(home.matches(ip: ip("198.51.100.1")))
        XCTAssertFalse(home.matches(ip: ip("198.51.100.2")))
        XCTAssertTrue(home.matches(ip: ip("198.51.100.\(limit + 1)")))
    }

    func testAFingerprintThisVersionCannotReadMatchesNothing() throws {
        let digest = fingerprint([homeV4]).ipv4[0]
        let otherScheme = try StateCoding.decode(HomeFingerprint03.self, from: Data(
            #"{"scheme": 2, "salt": "\#(salt)", "ipv4": ["\#(digest)"], "ipv6": []}"#.utf8))
        let shortSalt = try StateCoding.decode(HomeFingerprint03.self, from: Data(
            #"{"scheme": 1, "salt": "short", "ipv4": ["\#(digest)"]}"#.utf8))
        for home in [otherScheme, shortSalt] {
            XCTAssertFalse(home.isUsable)
            XCTAssertFalse(home.matches(ip: ip(homeV4)))
            XCTAssertFalse(home.knows(.ipv4))
            var learning = home
            learning.learn(ip(exitV4))
            XCTAssertEqual(learning, home, "a fingerprint it cannot read is not added to")
        }
        // The same digest under the scheme of this version is recognised.
        let readable = try StateCoding.decode(HomeFingerprint03.self, from: Data(
            #"{"scheme": 1, "salt": "\#(salt)", "ipv4": ["\#(digest)"]}"#.utf8))
        XCTAssertTrue(readable.matches(ip: ip(homeV4)))
    }

    func testTheFingerprintKeepsNoAddress() throws {
        let home = fingerprint([homeV4, homeV6])
        let text = String(decoding: try StateCoding.encode(home), as: UTF8.self)
        for address in [homeV4, "198.51", "2001:db8"] {
            XCTAssertFalse(text.contains(address), address)
        }
        XCTAssertEqual(try StateCoding.decode(HomeFingerprint03.self, from: Data(text.utf8)), home)
    }

    // MARK: - Accepting an exit

    func testAnExitInAnotherZoneIsAccepted() throws {
        var record = startedRecord()
        let verdict = consider(proposal(zone: "Asia/Tokyo"), &record)
        XCTAssertEqual(verdict, .accept("Asia/Tokyo"))
        XCTAssertEqual(verdict.reply, .accepted)
        XCTAssertEqual(record.acceptedZone, "Asia/Tokyo")
        XCTAssertEqual(record.following, .following)
        // The exit address is compared, never kept.
        XCTAssertFalse(String(decoding: try record.encoded(), as: UTF8.self).contains(exitV4))
    }

    func testAnExitWithoutWordFromTheClientIsJudgedOnTheHelpersOwnChecks() {
        // No readable control interface: the address and the zone decide.
        var record = startedRecord()
        XCTAssertEqual(consider(proposal(evidence: .unverified), &record), .accept("Asia/Tokyo"))
    }

    func testTheZoneIsAcceptedUnderTheNameThisMacUses() {
        var record = startedRecord()
        XCTAssertEqual(consider(proposal(zone: "Asia/Calcutta"), &record), .accept("Asia/Kolkata"))
        XCTAssertEqual(record.acceptedZone, "Asia/Kolkata")
    }

    // MARK: - Refusals

    func testTheHomeNetworksAddressIsRefused() {
        for address in [homeV4, "2001:db8:1234:56aa::7"] {
            var record = startedRecord()
            let before = record
            let verdict = consider(proposal(address, zone: "Asia/Tokyo"), &record)
            XCTAssertEqual(verdict, .refuse(.homeNetwork), address)
            XCTAssertEqual(verdict.reply, .refused)
            XCTAssertEqual(record, before, address)
        }
    }

    func testAnEchoTheClientSawGoOutDirectlyIsRefused() {
        var record = startedRecord()
        let before = record
        XCTAssertEqual(consider(proposal(evidence: .direct), &record), .refuse(.evidenceDirect))
        XCTAssertEqual(record, before)
    }

    func testAZoneThisMacDoesNotHaveIsRefused() {
        for zone in ["Asia/Atlantis", "EST", "Etc/GMT+8", "UTC", "GMT+8", "", "Asia/Tokyo/../Shanghai", "Asia/Tokyo "] {
            var record = startedRecord()
            let before = record
            XCTAssertEqual(consider(proposal(zone: zone), &record), .refuse(.invalidZone), zone)
            XCTAssertEqual(record, before, zone)
        }
    }

    func testAnAddressNoInternetServiceCanHaveSeenIsRefused() {
        for address in ["192.168.1.20", "10.1.2.3", "100.64.3.4", "127.0.0.1", "198.18.0.7", "fe80::1", "fd00::1", "::1"] {
            var record = startedRecord()
            let before = record
            XCTAssertEqual(consider(proposal(address), &record), .refuse(.invalidAddress), address)
            XCTAssertEqual(record, before, address)
        }
    }

    func testWhileProtectionIsOffNoExitIsAccepted() {
        var record = startedRecord()
        record.enabled = false
        let before = record
        XCTAssertEqual(consider(proposal(), &record), .refuse(.disabled))
        XCTAssertEqual(record, before)
        record.enabled = true
        XCTAssertEqual(consider(proposal(), &record), .accept("Asia/Tokyo"))
    }

    func testNoZoneIsAcceptedBeforeTheMacsOwnZoneIsOnRecord() {
        var record = HelperRecord()
        record.home = fingerprint([homeV4])
        XCTAssertEqual(consider(proposal(), &record), .refuse(.originalNotRecorded))
        XCTAssertNil(record.acceptedZone)
        // A Mac without the link has that on record too: there is nothing to put back.
        record.originals.keep(\.zoneLink, nil, at: 100)
        XCTAssertEqual(consider(proposal(), &record), .accept("Asia/Tokyo"))

        // The zone in effect changes nothing, so nothing has to be on record to undo it.
        var lost = HelperRecord()
        lost.acceptedZone = "Asia/Tokyo"
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &lost), .refuse(.unchanged))
        XCTAssertEqual(consider(proposal(zone: "Europe/Berlin"), &lost), .refuse(.originalNotRecorded))
    }

    /// The echo's evidence is `.unverified` here (no client could say which way it went); spec v2
    /// §2.8 also takes the exit when the client saw it go through a node (HelperPolicyV2Tests).
    func testAnExitInTheMacsOwnZoneIsHomeUnlessTheFingerprintShowsAnotherNetwork() {
        // Home addresses of the exit's family are known and this is none of them: another network
        // in the same zone (an exit in the user's own city).
        var known = startedRecord()
        XCTAssertEqual(consider(proposal(zone: "Asia/Shanghai", evidence: .unverified), &known), .accept("Asia/Shanghai"))

        // No IPv4 home address known (the router did not say): an IPv4 exit there cannot be told from home...
        var onlyV6 = startedRecord()
        onlyV6.home = fingerprint([homeV6])
        let before = onlyV6
        XCTAssertEqual(consider(proposal(zone: "Asia/Shanghai", evidence: .unverified), &onlyV6), .refuse(.homeZone))
        XCTAssertEqual(onlyV6, before)
        // ...while an IPv6 exit there can.
        XCTAssertEqual(consider(proposal("2001:db8:ffff::1", zone: "Asia/Shanghai", evidence: .unverified), &onlyV6), .accept("Asia/Shanghai"))
        // Exits in other zones are not concerned.
        var elsewhere = startedRecord()
        elsewhere.home = fingerprint([homeV6])
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo", evidence: .unverified), &elsewhere), .accept("Asia/Tokyo"))

        // Nothing known about the home network at all.
        var unknown = startedRecord()
        unknown.home = nil
        XCTAssertEqual(consider(proposal(zone: "Asia/Shanghai", evidence: .unverified), &unknown), .refuse(.homeZone))

        // The Mac's zone under another of its names is the same zone.
        var oldName = HelperRecord()
        oldName.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Calcutta", at: 100)
        XCTAssertEqual(consider(proposal(zone: "Asia/Kolkata", evidence: .unverified), &oldName), .refuse(.homeZone))
    }

    func testAnExitInTheZoneInEffectIsAgreementAlsoWhenThatIsTheMacsOwnZone() {
        // An administrator chose the Mac's own zone where the router never told the home address.
        // An exit there changes nothing (the system shows that zone already), so it cannot move
        // the zone towards the real one: agreement, not "home". Otherwise the protected apps could
        // never be thawed on such a Mac.
        var record = startedRecord()
        record.home = fingerprint([homeV6])
        XCTAssertEqual(HelperPolicy.manual("Asia/Shanghai", record: &record, now: 1_000, catalog: catalog), .fixed("Asia/Shanghai"))
        let before = record
        let verdict = consider(proposal(zone: "Asia/Shanghai"), &record, at: 1_100)
        XCTAssertEqual(verdict, .refuse(.unchanged))
        // Agreement is the helper's own judgement; the agent is not told why.
        XCTAssertEqual(verdict.reply, .refused)
        XCTAssertEqual(record, before)
        // A known home address is refused there as anywhere.
        XCTAssertEqual(consider(proposal("2001:db8:1234:5600::9", zone: "Asia/Shanghai"), &record, at: 1_100), .refuse(.homeNetwork))
    }

    func testAHomeOrDirectExitIsRefusedEvenInTheAcceptedZone() {
        var record = startedRecord()
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &record), .accept("Asia/Tokyo"))
        // "Same zone as before" must not stand for "fine": the exit is home, or went out directly.
        XCTAssertEqual(consider(proposal(homeV4, zone: "Asia/Tokyo"), &record), .refuse(.homeNetwork))
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo", evidence: .direct), &record), .refuse(.evidenceDirect))
    }

    func testTheAcceptedZoneAgainChangesNothing() {
        var record = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &record, at: 1_000)
        let before = record
        // Another exit address of the same zone, under another of the zone's names.
        let again = consider(proposal("203.0.113.99", zone: "Asia/Tokyo"), &record, at: 1_100)
        XCTAssertEqual(again, .refuse(.unchanged))
        // Refused like any reason: the agent reads the zone in effect from the status.
        XCTAssertEqual(again.reply, .refused)
        XCTAssertEqual(record, before)

        var kolkata = startedRecord()
        _ = consider(proposal(zone: "Asia/Kolkata"), &kolkata)
        XCTAssertEqual(consider(proposal(zone: "Asia/Calcutta"), &kolkata), .refuse(.unchanged))
    }

    // MARK: - Region changes

    func testTheFirstZoneAcceptedIsNotARegionChange() {
        var record = startedRecord()
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &record, at: 1_000), .accept("Asia/Tokyo"))
        XCTAssertEqual(record.regionChanges, [])
        // So the first change of exit region after it, within the hour, is still allowed.
        XCTAssertEqual(consider(proposal(zone: "Europe/Berlin"), &record, at: 1_010), .accept("Europe/Berlin"))
        XCTAssertEqual(record.regionChanges, [1_010])
    }

    func testASecondRegionChangeWithinAnHourStopsFollowing() {
        var record = startedRecord()
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &record, at: 1_000), .accept("Asia/Tokyo"))
        XCTAssertEqual(consider(proposal(zone: "Europe/Berlin"), &record, at: 1_600), .accept("Europe/Berlin"))
        XCTAssertFalse(record.stoppedFollowing)

        let refused = consider(proposal(zone: "America/New_York"), &record, at: 2_200)
        XCTAssertEqual(refused, .refuse(.tooManyRegionChanges))
        XCTAssertEqual(refused.reply, .refused)
        XCTAssertEqual(record.following, .stopped)
        XCTAssertTrue(record.stoppedFollowing)
        XCTAssertEqual(record.followingSince, 2_200)
        XCTAssertEqual(record.acceptedZone, "Europe/Berlin", "the zone stays where it was")

        // Stopped stays stopped, however much later, until an administrator resets it.
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &record, at: 100_000), .refuse(.followingStopped))
        XCTAssertEqual(record.following, .stopped)
        // An exit back in the zone in effect agrees with the system again.
        XCTAssertEqual(consider(proposal(zone: "Europe/Berlin"), &record, at: 100_000), .refuse(.unchanged))
        // Going back to an earlier region is a change like any other.
        var back = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &back, at: 0)
        _ = consider(proposal(zone: "Europe/Berlin"), &back, at: 10)
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &back, at: 20), .refuse(.tooManyRegionChanges))
    }

    func testARegionChangeAnHourAfterTheLastOneIsAllowed() {
        var record = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &record, at: 0)
        _ = consider(proposal(zone: "Europe/Berlin"), &record, at: 100)
        var early = record
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &early, at: 3_699), .refuse(.tooManyRegionChanges))
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &record, at: 3_700), .accept("America/New_York"))
        XCTAssertEqual(record.following, .following)
        // Only what can still count is kept.
        XCTAssertEqual(record.regionChanges, [3_700])
    }

    func testAClockSetBackDoesNotHoldFollowingBack() {
        var record = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &record, at: 10_000)
        _ = consider(proposal(zone: "Europe/Berlin"), &record, at: 10_100)
        // The clock goes back two hours. A change "later than now" cannot be placed, and counting it
        // would refuse every change until the clock caught up with it.
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &record, at: 3_000), .accept("America/New_York"))
        XCTAssertEqual(record.regionChanges, [3_000])
    }

    // MARK: - Manual zone

    func testAManualZoneSuspendsFollowingUntilCleared() {
        var record = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &record, at: 1_000)
        XCTAssertEqual(HelperPolicy.manual("Europe/Berlin", record: &record, now: 1_100, catalog: catalog), .fixed("Europe/Berlin"))
        XCTAssertEqual(record.acceptedZone, "Europe/Berlin")
        XCTAssertEqual(record.following, .manual)
        XCTAssertEqual(record.followingSince, 1_100)
        // An administrator's choice is not a change of exit region.
        XCTAssertEqual(record.regionChanges, [])

        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &record, at: 1_200), .refuse(.manualZone))
        XCTAssertEqual(record.acceptedZone, "Europe/Berlin")
        XCTAssertEqual(consider(proposal(zone: "Europe/Berlin"), &record, at: 1_200), .refuse(.unchanged))

        XCTAssertEqual(HelperPolicy.manual(nil, record: &record, now: 1_300, catalog: catalog), .following)
        XCTAssertEqual(record.following, .following)
        XCTAssertEqual(record.followingSince, 1_300)
        XCTAssertEqual(record.acceptedZone, "Europe/Berlin", "the zone stays until an exit is accepted")
        XCTAssertEqual(consider(proposal(zone: "Asia/Tokyo"), &record, at: 1_400), .accept("Asia/Tokyo"))
    }

    func testClearingTheManualZoneIsTheResetAfterFollowingStopped() {
        var record = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &record, at: 0)
        _ = consider(proposal(zone: "Europe/Berlin"), &record, at: 100)
        _ = consider(proposal(zone: "America/New_York"), &record, at: 200)
        XCTAssertEqual(record.following, .stopped)

        XCTAssertEqual(HelperPolicy.manual(nil, record: &record, now: 300, catalog: catalog), .following)
        XCTAssertEqual(record.following, .following)
        XCTAssertFalse(record.stoppedFollowing)
        XCTAssertEqual(record.followingSince, 300)
        // The changes that led to the stop are forgiven: otherwise the next change would stop it again.
        XCTAssertEqual(record.regionChanges, [])
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &record, at: 400), .accept("America/New_York"))
    }

    func testAManualZoneMustBeOneThisMacHas() {
        var record = startedRecord()
        let before = record
        for zone in ["Asia/Atlantis", "UTC", "EST", "Etc/GMT-9", ""] {
            XCTAssertEqual(HelperPolicy.manual(zone, record: &record, now: 1_000, catalog: catalog), .refused(.invalidZone), zone)
        }
        XCTAssertEqual(record, before)
        XCTAssertEqual(HelperPolicy.manual("Asia/Calcutta", record: &record, now: 1_000, catalog: catalog), .fixed("Asia/Kolkata"))
        XCTAssertEqual(record.acceptedZone, "Asia/Kolkata")
    }

    func testAManualZoneNeedsTheMacsOwnZoneOnRecord() {
        var record = HelperRecord()
        XCTAssertEqual(HelperPolicy.manual("Asia/Tokyo", record: &record, now: 1_000, catalog: catalog), .refused(.originalNotRecorded))
        XCTAssertEqual(record, HelperRecord())
    }

    func testClearingWhileFollowingChangesNothing() {
        var record = startedRecord()
        _ = consider(proposal(zone: "Asia/Tokyo"), &record, at: 0)
        _ = consider(proposal(zone: "Europe/Berlin"), &record, at: 100)
        let before = record
        XCTAssertEqual(HelperPolicy.manual(nil, record: &record, now: 200, catalog: catalog), .following)
        // Nothing to reset: the change of this hour still counts.
        XCTAssertEqual(record, before)
        XCTAssertEqual(consider(proposal(zone: "America/New_York"), &record, at: 300), .refuse(.tooManyRegionChanges))
    }

    // MARK: - What the agent is told

    func testTheReplyToASubmissionNeverSaysWhy() throws {
        // "Unchanged" too: it is decided after the home check, so its reply would tell home apart.
        for reason in RefusalReason.allCases {
            let reply = HelperVerdict.refuse(reason).reply
            XCTAssertEqual(reply, .refused, reason.rawValue)
            XCTAssertEqual(String(decoding: try HelperChannel.encode(reply), as: UTF8.self), #"{"reply":"refused"}"#)
        }
        // Only a zone taken now is "accepted"; the zone in effect is in the status.
        XCTAssertEqual(HelperVerdict.accept("Asia/Tokyo").reply, .accepted)
        XCTAssertEqual(String(decoding: try HelperChannel.encode(HelperVerdict.accept("Asia/Tokyo").reply), as: UTF8.self),
                       #"{"reply":"accepted"}"#)
    }

    // MARK: - The record

    func testAnOriginalIsKeptFromTheFirstRecordOnly() {
        var originals = HelperOriginals()
        XCTAssertTrue(originals.keep(\.computerName, "Alice's MacBook Pro", at: 10))
        // Read again once the helper has renamed the Mac, the value is the helper's own: keeping it
        // would make a restore put the disguise back.
        XCTAssertFalse(originals.keep(\.computerName, "MacBook Pro", at: 20))
        XCTAssertEqual(originals.computerName?.value, "Alice's MacBook Pro")
        XCTAssertEqual(originals.computerName?.at, 10)

        // "There was none" is an original as well.
        XCTAssertTrue(originals.keep(\.regionFormat, nil, at: 30))
        XCTAssertFalse(originals.keep(\.regionFormat, "ja_JP", at: 40))
        XCTAssertNotNil(originals.regionFormat)
        XCTAssertNil(originals.regionFormat?.value)

        // IPv6, per network service.
        XCTAssertTrue(originals.keepIPv6Mode("Automatic", service: "Wi-Fi", at: 50))
        XCTAssertFalse(originals.keepIPv6Mode("LinkLocal", service: "Wi-Fi", at: 60))
        XCTAssertTrue(originals.keepIPv6Mode("Automatic", service: "Ethernet", at: 60))
        XCTAssertEqual(originals.ipv6Modes["Wi-Fi"]?.value, "Automatic")

        // Once put back, the next change records the Mac as it is then.
        originals.forget(\.computerName)
        originals.forgetIPv6Mode(service: "Wi-Fi")
        XCTAssertTrue(originals.keep(\.computerName, "Studio", at: 70))
        XCTAssertTrue(originals.keepIPv6Mode("Manual", service: "Wi-Fi", at: 70))
        XCTAssertEqual(originals.ipv6Modes["Ethernet"]?.value, "Automatic")
    }

    func testTheMacsOwnZoneIsReadFromTheRecordedLink() {
        func zone(_ link: String?) -> ZoneID? {
            var originals = HelperOriginals()
            originals.keep(\.zoneLink, link, at: 0)
            return originals.zone
        }
        XCTAssertEqual(zone("/var/db/timezone/zoneinfo/Asia/Shanghai"), "Asia/Shanghai")
        XCTAssertEqual(zone("/usr/share/zoneinfo/America/Argentina/Salta"), "America/Argentina/Salta")
        XCTAssertNil(zone("/var/db/timezone/zoneinfo/"))
        XCTAssertNil(zone("/etc/somewhere-else"))
        XCTAssertNil(zone(nil))
        XCTAssertNil(HelperOriginals().zone)
    }

    func testTheRecordSurvivesItsFile() throws {
        let record = populatedRecord()
        let data = try record.encoded()
        XCTAssertEqual(try HelperRecord.decode(data), record)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        // The fields of schema 2 that have nothing to say are left out (ownerUID,
        // prebootOriginal, confirmedPair); the lists are written empty.
        XCTAssertEqual(object.keys.sorted(), ["acceptedZone", "enabled", "following", "followingSince", "frozen", "home", "originals",
                                              "protectedApps", "regionChanges", "schemaVersion", "zoneGuardRewrites"])
        // No address in any form: the home network is there as digests only.
        let text = String(decoding: data, as: UTF8.self)
        for address in [homeV4, "198.51", "2001:db8", exitV4] {
            XCTAssertFalse(text.contains(address), address)
        }
    }

    func testARecordWithoutSomeFieldsGetsTheirDefaults() throws {
        XCTAssertEqual(try HelperRecord.decode(Data(#"{"schemaVersion": 1}"#.utf8)), HelperRecord())
        let partial = try HelperRecord.decode(Data(#"""
            {"originals": {"zoneLink": {"value": "/var/db/timezone/zoneinfo/Asia/Shanghai", "at": 5}}, "acceptedZone": "Asia/Tokyo"}
            """#.utf8))
        XCTAssertEqual(partial.originals.zone, "Asia/Shanghai")
        XCTAssertEqual(partial.acceptedZone, "Asia/Tokyo")
        XCTAssertTrue(partial.enabled)
        XCTAssertEqual(partial.following, .following)
        XCTAssertEqual(partial.protectedApps, [])
    }

    func testARecordFromANewerHelperIsNotInterpreted() {
        // What a newer helper recorded may mean something this one does not know; read as a fresh
        // record, the originals in it would be lost at its first write.
        XCTAssertThrowsError(try HelperRecord.decode(Data(#"{"schemaVersion": 3}"#.utf8))) { error in
            XCTAssertEqual(error as? HelperRecordError, .newerSchema(3))
        }
    }

    func testAnUnreadableFollowingStateCountsAsStopped() throws {
        let record = try HelperRecord.decode(Data(#"{"schemaVersion": 1, "following": "sideways"}"#.utf8))
        XCTAssertEqual(record.following, .stopped)
    }

    func testNothingPrintsAnAddressAZoneACityANameOrTheFingerprint() throws {
        let record = populatedRecord()
        let home = try XCTUnwrap(record.home)
        let submission = proposal(zone: "Asia/Tokyo")
        let status = HelperStatus(record: record)
        let secrets = [exitV4, "203.0", ".x.x", homeV4, "198.51", "2001:db8", "Shanghai", "Tokyo", "Alice", "alice-home",
                       "31.23", "zh_CN", salt, cityBlob.base64EncodedString()]
            + (home.ipv4 + home.ipv6).map { String($0.prefix(16)) }
        let values: [Any] = [record, record.originals, try XCTUnwrap(record.originals.computerName),
                             try XCTUnwrap(record.originals.cityKeys), home, submission,
                             HelperRequest.submitExit(submission), HelperRequest.manualZone("Asia/Tokyo"),
                             HelperVerdict.accept("Asia/Tokyo"), HelperVerdict.refuse(.homeZone),
                             HelperPolicy.ManualOutcome.fixed("Asia/Tokyo"), status, HelperReply.status(status)]
        for value in values {
            for printed in printouts(value) {
                for secret in secrets {
                    XCTAssertFalse(printed.contains(secret), "\(secret) in: \(printed)")
                }
            }
        }
        // What is printed still says something.
        XCTAssertEqual(String(describing: submission), "exit proposal (evidence: throughNode)")
        XCTAssertEqual(String(describing: HelperVerdict.refuse(.homeZone)), "refused: homeZone")
        XCTAssertTrue(String(describing: record).contains("2 protected apps"), String(describing: record))
    }

    // MARK: - Messages

    private func requestsOfEveryKind() -> [HelperRequest] {
        [.status, .heartbeat(agentVersion: "0.3.0"), .submitExit(proposal()),
         .setProtected([ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app"),
                        ProtectedApp(bundleID: "org.telegram.desktop", bundlePath: "/Users/alice/Applications/Telegram.app")]),
         .setEnabled(false), .manualZone("Asia/Tokyo"), .manualZone(nil),
         .applyFixes([.locationServicesOff, .ipconfigVerboseOff]), .restoreAll, .selfTest, .sessionEnding, .sessionResumed]
    }

    func testEveryRequestSurvivesTheChannel() throws {
        for request in requestsOfEveryKind() {
            let data = try HelperChannel.encode(request)
            XCTAssertEqual(try HelperChannel.decodeRequest(data, catalog: catalog, userHome: userHome), request, "\(request)")
        }
    }

    func testTheWireFormatIsExact() throws {
        func wire(_ request: HelperRequest) throws -> String {
            String(decoding: try HelperChannel.encode(request), as: UTF8.self)
        }
        // Protocol 2: the heartbeat carries the agent's report, an administrative request its
        // authorisation (base64 of the 32 bytes).
        let authorization = #""authorization":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc=""#
        XCTAssertEqual(try wire(.status), #"{"request":"status"}"#)
        XCTAssertEqual(try wire(.heartbeat(agentVersion: "0.3.0")),
                       #"{"report":{"exit":{"state":"unconfirmed"},"launchedPids":[],"version":"0.3.0"},"request":"heartbeat"}"#)
        XCTAssertEqual(try wire(.submitExit(proposal())),
                       #"{"exit":{"evidence":"throughNode","ip":"203.0.113.7","zone":"Asia/Tokyo"},"request":"submitExit"}"#)
        XCTAssertEqual(try wire(.setProtected([ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app")])),
                       #"{"apps":[{"bundleID":"org.mozilla.firefox","bundlePath":"/Applications/Firefox.app"}],"# + authorization
                        + #","request":"setProtected"}"#)
        XCTAssertEqual(try wire(.setEnabled(true)), "{" + authorization + #","enabled":true,"request":"setEnabled"}"#)
        XCTAssertEqual(try wire(.manualZone("Asia/Tokyo")), "{" + authorization + #","request":"manualZone","zone":"Asia/Tokyo"}"#)
        XCTAssertEqual(try wire(.manualZone(nil)), "{" + authorization + #","request":"manualZone","zone":null}"#)
        XCTAssertEqual(try wire(.applyFixes([.cityKeysRemoved])), "{" + authorization + #","fixes":["cityKeysRemoved"],"request":"applyFixes"}"#)
        XCTAssertEqual(try wire(.restoreAll), "{" + authorization + #","request":"restoreAll"}"#)
        XCTAssertEqual(try wire(.selfTest), #"{"request":"selfTest"}"#)
        XCTAssertEqual(try wire(.sessionEnding), #"{"request":"sessionEnding"}"#)
        XCTAssertEqual(try wire(.sessionResumed), #"{"request":"sessionResumed"}"#)
    }

    func testOnlyTheAdministrativeRequestsNeedAnAdministrator() {
        for request in [HelperRequest.status, .heartbeat(agentVersion: "0.3.0"), .submitExit(proposal()), .selfTest, .sessionEnding,
                        .sessionResumed] {
            XCTAssertFalse(request.needsAdmin, "\(request)")
        }
        for request in [HelperRequest.setProtected([]), .setEnabled(true), .setEnabled(false), .manualZone("Asia/Tokyo"),
                        .manualZone(nil), .applyFixes([]), .restoreAll] {
            XCTAssertTrue(request.needsAdmin, "\(request)")
        }
    }

    func testAnythingButAKnownRequestOfExactlyItsShapeIsMalformed() {
        let bad = [
            #"{"request":"reboot"}"#,
            #"{"request":"status","zone":"Asia/Tokyo"}"#,
            #"{"request":"heartbeat"}"#,
            #"{"request":"setEnabled","enabled":1}"#,
            #"{"request":"setEnabled","enabled":"true"}"#,
            #"{"request":"manualZone"}"#,
            #"{"request":"submitExit","exit":{"ip":"203.0.113.7","zone":"Asia/Tokyo"}}"#,
            #"{"request":"submitExit","exit":{"ip":"203.0.113.7","zone":"Asia/Tokyo","evidence":"probably"}}"#,
            #"{"request":"submitExit","exit":{"ip":"203.0.113.7/24","zone":"Asia/Tokyo","evidence":"throughNode"}}"#,
            #"{"request":"submitExit","exit":{"ip":"203.0.113.7","zone":"Asia/Tokyo","evidence":"throughNode","asn":64500}}"#,
            #"{"request":"setProtected","apps":[{"bundleID":"org.mozilla.firefox"}]}"#,
            #"{"request":"setProtected","apps":[{"bundleID":"org.mozilla.firefox","bundlePath":"/Applications/Firefox.app","pid":1}]}"#,
            #"{"request":"applyFixes","fixes":["eraseDisk"]}"#,
            #"{"request":7}"#, #"{}"#, #"[]"#, #"null"#, #""status""#, "", "{",
        ]
        for text in bad {
            XCTAssertThrowsError(try HelperChannel.decodeRequest(Data(text.utf8), catalog: catalog, userHome: userHome), text) { error in
                XCTAssertEqual(error as? HelperMessageError, .malformed, text)
            }
        }
    }

    func testAMessageLargerThanAnyRealOneIsNotRead() {
        let padding = String(repeating: "1", count: HelperChannel.maxMessageBytes)
        let text = #"{"request":"heartbeat","agentVersion":""# + padding + #""}"#
        XCTAssertThrowsError(try HelperChannel.decodeRequest(Data(text.utf8), catalog: catalog, userHome: userHome)) { error in
            XCTAssertEqual(error as? HelperMessageError, .tooLarge)
        }
        XCTAssertThrowsError(try HelperChannel.decodeReply(Data(text.utf8))) { error in
            XCTAssertEqual(error as? HelperMessageError, .tooLarge)
        }
        XCTAssertThrowsError(try HelperChannel.encode(HelperRequest.heartbeat(agentVersion: padding))) { error in
            XCTAssertEqual(error as? HelperMessageError, .tooLarge)
        }
    }

    func testTheLargestRequestThereCanBeFits() throws {
        let apps = (0..<HelperChannel.maxProtectedApps).map { n in
            ProtectedApp(bundleID: "com.example.\(n)." + String(repeating: "a", count: 230),
                         bundlePath: "/Applications/" + String(repeating: "a", count: HelperChannel.maxPathBytes - 22) + "\(n).app")
        }
        let request = HelperRequest.setProtected(apps)
        XCTAssertNil(problem(request))
        XCTAssertEqual(try HelperChannel.decodeRequest(try HelperChannel.encode(request), catalog: catalog, userHome: userHome), request)
    }

    func testAProtectedAppIsABundleInAnApplicationsFolder() {
        func check(_ path: String, home: String? = nil) -> HelperMessageError? {
            problem(.setProtected([ProtectedApp(bundleID: "com.example.app", bundlePath: path)]), userHome: home)
        }
        // Apple's own app folders too (spec v2 §2.6): the helper resolves and checks them when it
        // protects the app.
        for path in ["/Applications/Firefox.app", "/Applications/Utilities/Terminal.app", "/Users/alice/Applications/Telegram.app",
                     "/Applications/Google Chrome.app", "/Applications/微信.app", "/System/Applications/Mail.app",
                     "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"] {
            XCTAssertNil(check(path), path)
        }
        for path in [
            "Applications/Firefox.app",                 // not absolute
            "/Applications2/Firefox.app",               // a folder whose name only begins the same
            "/Applications/../usr/local/Evil.app",      // climbs out
            "/Applications/./Firefox.app",
            "/Applications//Firefox.app",
            "/Applications/Firefox.app/",               // not in its plain form
            "/Applications/Firefox",                    // not an application bundle
            "/Applications/.app",
            "/Applications",
            "/System/Library/CoreServices/Finder.app",  // the system's own, outside its app folders
            "/System/Applications2/Mail.app",
            "/Users/bob/Applications/Telegram.app",     // another user's
            "/Users/alice/Applications2/Telegram.app",
            "/Users/alice/Downloads/Telegram.app",      // outside both folders
            "/Users/alice/Applications/../../bob/Applications/Telegram.app",
            "/Applications/Fire\nfox.app",              // a control character
            "/Applications/" + String(repeating: "a", count: HelperChannel.maxPathBytes) + ".app",
            "",
        ] {
            XCTAssertEqual(check(path), .path, path)
        }
        // A home that is not a plain absolute path makes no folder a plain path can be in.
        XCTAssertEqual(check("/Users/alice/Applications/Telegram.app", home: "Users/alice"), .path)
        XCTAssertEqual(check("//Applications/Telegram.app", home: "/"), .path)
        XCTAssertEqual(check("/Users/alice/Applications/Telegram.app", home: "/Users/alice/"), .path)
        XCTAssertEqual(check("/Users/alice/Applications/Telegram.app", home: "/Users/../alice"), .path)
        XCTAssertNil(check("/Applications/Firefox.app", home: "Users/alice"))
    }

    func testZoneCloakAndTheVPNClientsCannotBeProtected() {
        func check(_ bundleID: String) -> HelperMessageError? {
            problem(.setProtected([ProtectedApp(bundleID: bundleID, bundlePath: "/Applications/Some.app")]))
        }
        XCTAssertEqual(check("app.zonecloak.ZoneCloak"), .notProtectable)
        XCTAssertEqual(check("app.zonecloak.ZCProbe"), .notProtectable)
        for client in ClientCatalog.all {
            for bundleID in client.bundleIDs {
                XCTAssertEqual(check(bundleID), .notProtectable, bundleID)
            }
        }
        // Bundle identifiers are not case-sensitive.
        XCTAssertEqual(check("COM.NSSURGE.SURGE-MAC"), .notProtectable)
        XCTAssertEqual(check("App.ZoneCloak.ZoneCloak"), .notProtectable)
        XCTAssertNil(check("org.mozilla.firefox"))
    }

    func testTheProtectedListIsBoundedAndNamesEachAppOnce() {
        func app(_ n: Int) -> ProtectedApp {
            ProtectedApp(bundleID: "com.example.app\(n)", bundlePath: "/Applications/App\(n).app")
        }
        XCTAssertNil(problem(.setProtected([])))
        XCTAssertNil(problem(.setProtected((0..<HelperChannel.maxProtectedApps).map(app))))
        XCTAssertEqual(problem(.setProtected((0...HelperChannel.maxProtectedApps).map(app))), .tooMany)
        XCTAssertEqual(problem(.setProtected([app(1), ProtectedApp(bundleID: "COM.EXAMPLE.APP1", bundlePath: "/Applications/Other.app")])),
                       .duplicate)
        XCTAssertEqual(problem(.setProtected([app(1), ProtectedApp(bundleID: "com.example.other", bundlePath: "/Applications/App1.app")])),
                       .duplicate)
    }

    func testABundleIdentifierIsCheckedAsEverywhereElse() {
        for bundleID in ["", "firefox", ".org.mozilla", "org..mozilla", "org/mozilla.firefox", "org.mozilla.firefox ",
                         "org.mozilla.fire\u{0}fox", String(repeating: "a.", count: 200) + "b"] {
            XCTAssertEqual(problem(.setProtected([ProtectedApp(bundleID: bundleID, bundlePath: "/Applications/Some.app")])), .bundleID,
                           bundleID)
        }
    }

    func testZonesAndAddressesAreCheckedBeforeAnythingIsDone() {
        XCTAssertNil(problem(.manualZone("Asia/Tokyo")))
        XCTAssertNil(problem(.manualZone("Asia/Calcutta")), "another name of a zone this Mac has")
        XCTAssertNil(problem(.manualZone(nil)))
        for zone in ["Asia/Atlantis", "UTC", "EST5EDT", "Etc/GMT-9", ""] {
            XCTAssertEqual(problem(.manualZone(zone)), .zone, zone)
            XCTAssertEqual(problem(.submitExit(proposal(zone: zone))), .zone, zone)
        }
        XCTAssertEqual(problem(.submitExit(proposal("192.168.1.20"))), .address)
        XCTAssertEqual(problem(.submitExit(proposal("fe80::1"))), .address)
        // Well formed, and for the policy to refuse with a reason in the helper's own log.
        XCTAssertNil(problem(.submitExit(proposal(evidence: .direct))))
        XCTAssertNil(problem(.submitExit(proposal(homeV4))))
        // The channel refuses what does not validate, not only what does not parse.
        let data = try? HelperChannel.encode(.manualZone("Asia/Atlantis"))
        XCTAssertThrowsError(try HelperChannel.decodeRequest(data ?? Data(), catalog: catalog, userHome: userHome)) { error in
            XCTAssertEqual(error as? HelperMessageError, .zone)
        }
    }

    func testAHeartbeatCarriesAPlainVersion() {
        for version in ["0.3.0", "0.3.0-dev", "0.3.0+5ef18cb", "1", String(repeating: "1", count: HelperChannel.maxVersionBytes)] {
            XCTAssertNil(problem(.heartbeat(agentVersion: version)), version)
        }
        for version in ["", "0.3.0 beta", "0.3.0\n", "版本", "0.3.0/../x", String(repeating: "1", count: HelperChannel.maxVersionBytes + 1)] {
            XCTAssertEqual(problem(.heartbeat(agentVersion: version)), .version, version)
        }
    }

    func testEachFixIsNamedOnce() {
        XCTAssertNil(problem(.applyFixes(FixID.allCases)))
        XCTAssertNil(problem(.applyFixes([])))
        XCTAssertEqual(problem(.applyFixes([.automaticZoneOff, .locationServicesOff, .automaticZoneOff])), .duplicate)
    }

    // MARK: - Status

    func testTheStatusCarriesNoRealZoneFingerprintOrOriginal() throws {
        let record = populatedRecord()
        let home = try XCTUnwrap(record.home)
        let status = HelperStatus(record: record)
        let data = try HelperChannel.encode(HelperReply.status(status))
        let text = String(decoding: data, as: UTF8.self)
        for secret in ["Shanghai", "zoneinfo", "Alice", "alice-home", "zh_CN", "Wi-Fi", "31.23", salt, cityBlob.base64EncodedString()]
                        + home.ipv4 + home.ipv6 {
            XCTAssertFalse(text.contains(secret), secret)
        }
        // What it does carry: what the agent shows, and what the system shows anyway.
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object.keys.sorted(), ["reply", "status"])
        let fields = try XCTUnwrap(object["status"] as? [String: Any])
        XCTAssertEqual(fields.keys.sorted(), ["acceptedZone", "cannotHide", "enabled", "exit", "fixes", "following", "followingSince",
                                              "homeKnown", "lock", "protectedApps", "protocolVersion"])
        XCTAssertEqual(status.acceptedZone, "Asia/Tokyo")
        XCTAssertEqual(status.following, .manual)
        XCTAssertEqual(status.protectedApps, record.protectedApps)
        XCTAssertEqual(status.protocolVersion, HelperChannel.protocolVersion)
        XCTAssertEqual(try HelperChannel.decodeReply(data), .status(status))
    }

    func testTheStatusSaysWhetherAHomeNetworkIsKnownAndNothingMore() {
        var record = startedRecord()
        XCTAssertTrue(HelperStatus(record: record).homeKnown)
        record.home = HomeFingerprint03(salt: salt)
        XCTAssertFalse(HelperStatus(record: record).homeKnown)
        record.home = nil
        XCTAssertFalse(HelperStatus(record: record).homeKnown)
    }

    func testEveryReplySurvivesTheChannel() throws {
        var ending = HelperStatus(record: populatedRecord())
        ending.sessionEnding = true
        ending.zoneGuardAlarm = true
        for reply in [HelperReply.accepted, .refused, .needsAdmin, .status(HelperStatus(record: populatedRecord())),
                      .status(HelperStatus(record: HelperRecord())), .status(ending)] {
            XCTAssertEqual(try HelperChannel.decodeReply(try HelperChannel.encode(reply)), reply, "\(reply)")
        }
        // On the wire only when true.
        let quiet = String(decoding: try HelperChannel.encode(HelperReply.status(HelperStatus(record: HelperRecord()))), as: UTF8.self)
        XCTAssertFalse(quiet.contains("sessionEnding"))
        XCTAssertTrue(String(decoding: try HelperChannel.encode(HelperReply.status(ending)), as: UTF8.self)
            .contains(#""sessionEnding":true"#))
        for text in [#"{"reply":"maybe"}"#, #"{"reply":"status"}"#, #"{"reply":"accepted","why":"home"}"#, "{"] {
            XCTAssertThrowsError(try HelperChannel.decodeReply(Data(text.utf8)), text) { error in
                XCTAssertEqual(error as? HelperMessageError, .malformed, text)
            }
        }
    }
}

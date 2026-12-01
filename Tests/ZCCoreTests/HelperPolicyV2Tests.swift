import XCTest
@testable import ZCCore

/// What spec v2 §2.6 and §2.8 change in the helper's policy: an exit in the Mac's own zone, what
/// `restoreAll` does to the record, the paths the helper resolves when it protects an app, and the
/// apps that are never protected.
final class HelperPolicyV2Tests: XCTestCase {
    private let catalog = ZoneCatalog(names: ["Asia/Tokyo", "Asia/Shanghai", "Asia/Kolkata", "Europe/Berlin"])
    private let salt = "fixed-salt-for-tests-0001"
    private let homeV4 = "198.51.100.23"
    private let homeV6 = "2001:db8:1234:5600::1"
    private let userHome = "/Users/alice"

    private func ip(_ text: String) -> IPAddress { IPAddress(text)! }

    private func record(home: [String]? = nil) -> HelperRecord {
        var record = HelperRecord()
        record.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 100)
        if let home = home {
            var fingerprint = HomeFingerprint03(salt: salt)!
            for address in home { fingerprint.learn(ip(address)) }
            record.home = fingerprint
        }
        return record
    }

    private func consider(_ address: String = "203.0.113.7", zone: String = "Asia/Shanghai",
                          evidence: ExitProposalSubmission.Evidence, _ record: inout HelperRecord) -> HelperVerdict {
        HelperPolicy.consider(ExitProposalSubmission(ip: ip(address), zone: zone, evidence: evidence), record: &record, now: 1_000,
                              catalog: catalog)
    }

    // MARK: - An exit in the Mac's own zone

    /// The client listed the echo as going through a node: the exit is another network, even in
    /// the user's own city, and with no home address known at all.
    func testTheClientsWordThatTheEchoWentThroughANodeIsEnough() {
        for home in [nil, [], [homeV6], [homeV4, homeV6]] as [[String]?] {
            var mac = record(home: home)
            XCTAssertEqual(consider(evidence: .throughNode, &mac), .accept("Asia/Shanghai"), "\(String(describing: home))")
            XCTAssertEqual(mac.acceptedZone, "Asia/Shanghai")
        }
        // Under another of its names.
        var calcutta = HelperRecord()
        calcutta.originals.keep(\.zoneLink, "/var/db/timezone/zoneinfo/Asia/Calcutta", at: 100)
        XCTAssertEqual(consider(zone: "Asia/Kolkata", evidence: .throughNode, &calcutta), .accept("Asia/Kolkata"))
    }

    func testWithoutItTheFingerprintMustKnowHomeAddressesOfTheExitsFamily() {
        // Knows IPv4 homes, and this IPv4 exit is none of them.
        var v4 = record(home: [homeV4])
        XCTAssertEqual(consider(evidence: .unverified, &v4), .accept("Asia/Shanghai"))
        // Knows only IPv6 homes: an IPv4 exit cannot be told from home.
        var v6 = record(home: [homeV6])
        let before = v6
        XCTAssertEqual(consider(evidence: .unverified, &v6), .refuse(.homeZone))
        XCTAssertEqual(v6, before)
        // IPv4 digests say nothing about an IPv6 address.
        var v4only = record(home: [homeV4])
        XCTAssertEqual(consider("2001:db8:ffff::1", evidence: .unverified, &v4only), .refuse(.homeZone))
        // Nothing known.
        var none = record()
        XCTAssertEqual(consider(evidence: .unverified, &none), .refuse(.homeZone))
        var empty = record(home: [])
        XCTAssertEqual(consider(evidence: .unverified, &empty), .refuse(.homeZone))
    }

    func testTheHomeAndDirectChecksStillComeFirst() {
        // A node at home is still home: the address matches.
        var mac = record(home: [homeV4])
        XCTAssertEqual(consider(homeV4, evidence: .throughNode, &mac), .refuse(.homeNetwork))
        XCTAssertEqual(consider(evidence: .direct, &mac), .refuse(.evidenceDirect))
        // Other zones are not concerned by the rule at all.
        var other = record()
        XCTAssertEqual(consider(zone: "Asia/Tokyo", evidence: .unverified, &other), .accept("Asia/Tokyo"))
    }

    // MARK: - Restoring everything

    func testRestoreAllClearsWhatFollowedTheExitAndLeavesTheOriginalsToTheExecutor() {
        var record = record(home: [homeV4])
        record.originals.keep(\.cityKeys, Data("city".utf8), at: 100)
        record.prebootOriginal = HelperOriginals.Entry(value: "/var/db/timezone/zoneinfo/Asia/Shanghai", at: 100)
        record.acceptedZone = "Asia/Tokyo"
        record.following = .stopped
        record.followingSince = 500
        record.regionChanges = [400, 450]
        record.confirmedPair = ConfirmedPair(nodeEpoch: 2, zone: "Asia/Tokyo", at: 300)
        record.zoneGuardRewrites = [600, 650]
        record.frozen = [FrozenRecord(pid: 900, startTime: 1, bundleID: "org.mozilla.firefox")]
        record.ownerUID = 501
        record.enabled = false
        record.protectedApps = [ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app")]
        let before = record

        HelperPolicy.restoreAll(record: &record, now: 1_000)
        XCTAssertNil(record.acceptedZone)
        XCTAssertEqual(record.regionChanges, [])
        XCTAssertEqual(record.following, .following)
        XCTAssertEqual(record.followingSince, 1_000)
        XCTAssertNil(record.confirmedPair)
        XCTAssertEqual(record.zoneGuardRewrites, [])
        // The originals are forgotten one by one as the executor puts each back; the Preboot copy
        // is never put back and stays for the report.
        XCTAssertEqual(record.originals, before.originals)
        XCTAssertEqual(record.prebootOriginal, before.prebootOriginal)
        // Neither the switch, the owner, the list, the fingerprint nor the stopped processes (the
        // executor continues those as part of the restore).
        XCTAssertEqual(record.enabled, false)
        XCTAssertEqual(record.ownerUID, 501)
        XCTAssertEqual(record.protectedApps, before.protectedApps)
        XCTAssertEqual(record.home, before.home)
        XCTAssertEqual(record.frozen, before.frozen)

        // Following already: when it began stays.
        var following = self.record()
        following.followingSince = 77
        HelperPolicy.restoreAll(record: &following, now: 1_000)
        XCTAssertEqual(following.followingSince, 77)
        // After a restore, the next exit is taken from scratch: the first zone accepted is no
        // region change, and the originals the executor forgot are recorded anew before it.
        XCTAssertEqual(consider(zone: "Europe/Berlin", evidence: .throughNode, &record), .refuse(.disabled))
        record.enabled = true
        XCTAssertEqual(consider(zone: "Europe/Berlin", evidence: .throughNode, &record), .accept("Europe/Berlin"))
        XCTAssertEqual(record.regionChanges, [])
    }

    func testANewAcceptedZoneDropsThePairOfTheOldOne() {
        var mac = record(home: [homeV4])
        mac.acceptedZone = "Asia/Tokyo"
        mac.confirmedPair = ConfirmedPair(nodeEpoch: 2, zone: "Asia/Tokyo", at: 300)
        XCTAssertEqual(consider(zone: "Europe/Berlin", evidence: .throughNode, &mac), .accept("Europe/Berlin"))
        XCTAssertNil(mac.confirmedPair)
        // An administrator's zone: the pair goes unless it names that zone.
        var manual = record()
        manual.confirmedPair = ConfirmedPair(nodeEpoch: 2, zone: "Asia/Tokyo", at: 300)
        XCTAssertEqual(HelperPolicy.manual("Asia/Tokyo", record: &manual, now: 1_000, catalog: catalog), .fixed("Asia/Tokyo"))
        XCTAssertNotNil(manual.confirmedPair)
        XCTAssertEqual(HelperPolicy.manual("Europe/Berlin", record: &manual, now: 1_000, catalog: catalog), .fixed("Europe/Berlin"))
        XCTAssertNil(manual.confirmedPair)
    }

    // MARK: - Where an app may be, and what the helper resolves

    func testAppleAppFoldersArePlacesAnAppMayBe() {
        for path in ["/System/Applications/Mail.app", "/System/Applications/Utilities/Terminal.app",
                     "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"] {
            XCTAssertTrue(HelperPolicy.isApplicationPath(path, userHome: userHome), path)
        }
        for path in ["/System/Applications", "/System/Applications/", "/System/Library/CoreServices/Finder.app",
                     "/System/Applications/../Library/CoreServices/Finder.app", "/System/Volumes/Preboot/Cryptexes/App/System/Safari.app",
                     "/System/ApplicationsX/Mail.app", "/system/applications/Mail.app"] {
            XCTAssertFalse(HelperPolicy.isApplicationPath(path, userHome: userHome), path)
        }
    }

    func testTheResolvedPathsMustBeAnAppAndItsOwnExecutable() throws {
        let safari = ProtectedApp(bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app")
        let cryptex = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
        let resolved = try XCTUnwrap(HelperPolicy.resolved(safari, bundle: cryptex, executable: cryptex + "/Contents/MacOS/Safari",
                                                           userHome: userHome))
        XCTAssertEqual(resolved.resolvedBundlePath, cryptex)
        XCTAssertEqual(resolved.resolvedExecutable, cryptex + "/Contents/MacOS/Safari")
        XCTAssertEqual(resolved.bundlePath, "/Applications/Safari.app", "the path the user chose stays")
        // Not where an app may be, or an executable outside the bundle (a link to a program in
        // /usr/local would point the freeze at whatever runs it).
        let refused: [(String, String)] = [
            ("/System/Library/CoreServices/Finder.app", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"),
            (cryptex, "/usr/local/bin/tool"),
            (cryptex, cryptex + "/Contents/"),
            (cryptex, cryptex + "2/Contents/MacOS/Safari"),
            (cryptex, cryptex + "/Contents/../../Other.app/Contents/MacOS/x"),
            (cryptex, "Contents/MacOS/Safari"),
            (cryptex, cryptex + "/MacOS/Safari"),
            ("/Applications/Safari.app/", "/Applications/Safari.app//Contents/MacOS/Safari"),
        ]
        for (bundle, executable) in refused {
            XCTAssertNil(HelperPolicy.resolved(safari, bundle: bundle, executable: executable, userHome: userHome), "\(bundle) \(executable)")
        }
        // An app in the user's own folder resolves there.
        let telegram = ProtectedApp(bundleID: "org.telegram.desktop", bundlePath: "/Users/alice/Applications/Telegram.app")
        XCTAssertNotNil(HelperPolicy.resolved(telegram, bundle: "/Users/alice/Applications/Telegram.app",
                                              executable: "/Users/alice/Applications/Telegram.app/Contents/MacOS/Telegram", userHome: userHome))
        XCTAssertNil(HelperPolicy.resolved(telegram, bundle: "/Users/bob/Applications/Telegram.app",
                                           executable: "/Users/bob/Applications/Telegram.app/Contents/MacOS/Telegram", userHome: userHome))
    }

    /// Finder, the Dock, the login window and the menu bar run the session; System Settings is where
    /// the user clears what only they can clear. None is ever frozen.
    func testTheAppsThatRunTheSessionOrClearTheLockAreNeverProtected() {
        let auth = AdminAuthorization(externalForm: Data(count: 32))
        for bundleID in ["com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver",
                         "com.apple.systempreferences", "COM.APPLE.SYSTEMPREFERENCES"] {
            XCTAssertFalse(HelperPolicy.isProtectable(bundleID), bundleID)
            let request = HelperRequest.admin(.setProtected([ProtectedApp(bundleID: bundleID, bundlePath: "/System/Applications/X.app")]),
                                              authorization: auth)
            XCTAssertThrowsError(try request.validate(catalog: catalog, userHome: userHome)) { error in
                XCTAssertEqual(error as? HelperMessageError, .notProtectable)
            }
        }
        XCTAssertTrue(HelperPolicy.isProtectable("com.apple.mail"))
        XCTAssertTrue(HelperPolicy.isProtectable("com.apple.Safari"))
    }
}

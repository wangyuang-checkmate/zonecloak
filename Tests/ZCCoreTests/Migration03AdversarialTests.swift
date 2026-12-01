import XCTest
@testable import ZCCore

/// The edges of the migration and of the scrub: one app under two spellings, the helper's limits
/// at their boundary, and traces glued to what stands before them.
final class Migration03AdversarialTests: XCTestCase {
    private let home = "/Users/someone"

    private func config(_ rules: [BundleID: RuleMode]) -> Config {
        var config = Config(manualZone: "Asia/Tokyo")
        config.zoneChosen = false
        for (bundleID, mode) in rules { config.rules[bundleID] = Rule(mode: mode) }
        return config
    }

    private func migrate(_ rules: [BundleID: RuleMode], followed: ZoneID? = "Asia/Tokyo") -> MigrationResult {
        Migration03.migrate(config(rules), followedZone: followed, userHome: home) { _ in "/Applications/Google Chrome.app" }
    }

    // MARK: - One app under two spellings

    func testAnAppIsProtectedWhenAnySpellingOfItsBundleIDWantedADisguise() {
        // 0.2.x applied the rule whose key matched the app's bundle id exactly, and which spelling
        // that was cannot be told from the configuration. Protecting is the safe side; a "follow"
        // rule must never vanish without the app being protected or a note saying why.
        for rules: [BundleID: RuleMode] in [
            ["com.google.Chrome": .real, "com.google.chrome": .follow],
            ["com.google.Chrome": .follow, "com.google.chrome": .real],
            ["com.google.CHROME": .real, "com.google.Chrome": .real, "com.google.chrome": .fixed("Asia/Tokyo")],
        ] {
            let result = migrate(rules)
            // Listed once, under the spelling that sorts first, so that the list stays sorted.
            XCTAssertEqual(result.settings.protectedApps,
                           [ProtectedApp(bundleID: rules.keys.sorted()[0], bundlePath: "/Applications/Google Chrome.app")], "\(rules)")
            XCTAssertEqual(result.notes, [], "\(rules)")
        }
        // Kept real under every spelling: dropped, and said once.
        XCTAssertEqual(migrate(["com.google.Chrome": .real, "com.google.chrome": .real]).notes, [.realZoneDropped("com.google.Chrome")])
    }

    func testAFixedZoneUnderAnySpellingOfTheBundleIDIsReported() {
        let result = migrate(["com.google.Chrome": .follow, "com.google.chrome": .fixed("Europe/Paris")])
        XCTAssertEqual(result.settings.protectedApps.map(\.bundleID), ["com.google.Chrome"])
        XCTAssertEqual(result.notes, [.ownZoneDropped("com.google.Chrome")])
        // One spelling fixed elsewhere is enough to report; fixed to the zone followed, nothing is.
        XCTAssertEqual(migrate(["com.google.Chrome": .fixed("Europe/Paris"), "com.google.chrome": .fixed("Asia/Tokyo")]).notes,
                       [.ownZoneDropped("com.google.Chrome")])
        XCTAssertEqual(migrate(["com.google.Chrome": .follow, "com.google.chrome": .fixed("Asia/Tokyo")]).notes, [])
    }

    func testTheResultDoesNotDependOnTheOrderTheRulesWereWrittenIn() {
        let ids = (0..<40).map { "com.example.App\($0)" } + (0..<40).map { "com.example.app\($0)" }
        var forward = config([:])
        var backward = config([:])
        for (index, id) in ids.enumerated() { forward.rules[id] = Rule(mode: index % 3 == 0 ? .real : .follow) }
        for (index, id) in ids.enumerated().reversed() { backward.rules[id] = Rule(mode: index % 3 == 0 ? .real : .follow) }
        let resolve: (BundleID) -> String? = { "/Applications/\($0.lowercased()).app" }
        let one = Migration03.migrate(forward, followedZone: nil, userHome: home, resolvePath: resolve)
        XCTAssertEqual(Migration03.migrate(backward, followedZone: nil, userHome: home, resolvePath: resolve), one)
        XCTAssertEqual(one.settings.protectedApps.map(\.bundleID), one.settings.protectedApps.map(\.bundleID).sorted())
    }

    // MARK: - The helper's limits, at the boundary

    func testExactlyAsManyAppsAsTheHelperTakesAreAllListedAndOneMoreIsNot() {
        for count in [Migration03.maxProtectedApps, Migration03.maxProtectedApps + 1] {
            var rules: [BundleID: RuleMode] = [:]
            for number in 0..<count { rules["com.example.app" + (number < 10 ? "0" : "") + "\(number)"] = .follow }
            let result = Migration03.migrate(config(rules), followedZone: nil, userHome: home) { "/Applications/\($0).app" }
            XCTAssertEqual(result.settings.protectedApps.count, Migration03.maxProtectedApps, "\(count)")
            XCTAssertEqual(result.notes, count > Migration03.maxProtectedApps ? [.notProtected("com.example.app32", .listFull)] : [])
        }
    }

    func testAnApplicationPathMayBeExactlyAsLongAsTheHelperTakesInBytes() {
        let prefix = "/Applications/"
        let longest = prefix + String(repeating: "a", count: Migration03.maxPathBytes - prefix.utf8.count - 4) + ".app"
        XCTAssertEqual(longest.utf8.count, Migration03.maxPathBytes)
        XCTAssertTrue(Migration03.isApplicationPath(longest, userHome: home))
        // Counted in bytes, as the helper counts them: one character of two bytes is one too many.
        let over = prefix + String(repeating: "a", count: Migration03.maxPathBytes - prefix.utf8.count - 5) + "é.app"
        XCTAssertEqual(over.count, Migration03.maxPathBytes)
        XCTAssertFalse(Migration03.isApplicationPath(over, userHome: home))
    }

    func testZoneCloakItselfIsNeverListedWhateverTheCaseOfItsBundleID() {
        let result = migrate(["APP.ZONECLOAK.ZoneCloak": .follow, "app.zonecloak.zcprobe": .fixed("Europe/Paris")])
        XCTAssertEqual(result.settings.protectedApps, [])
        XCTAssertEqual(result.notes, [.unusableRulesDropped(count: 2)])
    }

    // MARK: - Scrubbing: traces glued to what stands before them

    private let scrubber = TraceScrubber(catalog: ZoneCatalog(names: ["Asia/Tokyo", "Europe/Paris", "America/New_York"]))

    func testAnAddressWrittenRightAfterALabelOrATimeIsScrubbed() {
        let lines = [
            ("exit:203.0.113.7", "exit:an address"),
            ("ip6:2001:db8::1", "ip6:an address"),
            ("nonce:203.0.113.7.", "nonce:an address."),
            ("deadbeef:203.0.113.7:443", "deadbeef:an address:443"),
            ("12:00:203.0.113.7", "12:00:an address"),
            ("seen:203.0.x.x and ip:2001:db8:x:x:x:x:x:x", "seen:an address and ip:an address"),
        ]
        for (line, expected) in lines { XCTAssertEqual(scrubber.scrub(line), expected, line) }
        // What only looks like an address after a colon stays as it is.
        for line in ["the MAC a4:83:e7:12:34:56", "at 12:34:56.789", "John 3:16", "std::vector", "id:face", "v1.2.3.4", "ratio 16:9:"] {
            XCTAssertEqual(scrubber.scrub(line), line)
        }
    }

    func testATraceWrittenRightAfterAURLEncodedSlashIsScrubbed() {
        // "%2F" separates the parts of a zone name for the scrub; like "/", it also ends what was
        // written before it, although its "F" is a letter.
        XCTAssertEqual(scrubber.scrub("path=%2Fvar%2Fdb%2Ftimezone%2Fzoneinfo%2FAsia%2FTokyo"),
                       "path=%2Fvar%2Fdb%2Ftimezone%2Fzoneinfo%2Fa zone")
        XCTAssertEqual(scrubber.scrub("zoneinfo%2fAmerica%2fNew_York now"), "zoneinfo%2fa zone now")
        XCTAssertEqual(scrubber.scrub("city=zoneinfo%2FTokyo"), "city=zoneinfo%2Fa place")
        XCTAssertEqual(scrubber.scrub("url=http%3A%2F%2F203.0.113.7%2Fcheck and %2F2001:db8::1"),
                       "url=http%3A%2F%2Fan address%2Fcheck and %2Fan address")
        for line in ["timezone%2Fzoneinfo%2Fdb", "100%2Fast", "%2F12:34:56", "%2Fv1.2.3.4"] {
            XCTAssertEqual(scrubber.scrub(line), line)
        }
    }

    func testALongRowOfDotsOrColonsIsScrubbedInTimeThatGrowsWithTheTextAlone() {
        // Each dot or colon at the end of a run was tried away one at a time, each time with the
        // run copied anew: twenty thousand of them took half a minute.
        let text = String(repeating: ".", count: 12_000) + " " + String(repeating: ":", count: 12_000) + " exit 203.0.113.7" + String(repeating: ".", count: 12_000)
        let start = Date()
        let scrubbed = scrubber.scrub(text)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertFalse(scrubbed.contains("203.0"))
        XCTAssertTrue(scrubbed.hasPrefix(String(repeating: ".", count: 12_000) + " "))
        XCTAssertEqual(scrubber.scrub(scrubbed), scrubbed)
    }

    func testRandomLinesOfTracesLeaveNothingBehindAndScrubOnce() {
        // A fixed seed: the same lines on every run.
        var random = SplitMix64(seed: 0x5EED_0E03)
        let zones = ["Asia/Tokyo", "Asia/Shanghai", "Asia/Ho_Chi_Minh", "America/New_York", "America/Argentina/Buenos_Aires",
                     "America/Port-au-Prince", "Europe/Paris", "Pacific/Auckland", "Asia/Kolkata", "Asia/Calcutta", "US/Pacific", "Etc/GMT-8"]
        let scrubber = TraceScrubber(catalog: ZoneCatalog(names: zones))
        var traces: [String] = []
        for zone in zones {
            traces += [zone, zone.replacingOccurrences(of: "/", with: "\\/"), zone.replacingOccurrences(of: "/", with: "%2F")]
        }
        traces += ["Tokyo", "New York", "New_York", "Buenos Aires", "Port-au-Prince", "Ho Chi Minh", "Calcutta", "Kolkata", "Saigon",
                   "东京", "上海", "香港", "203.0.113.7", "203.0.x.x", "198.51.100.23:8443", "2001:db8::1", "2001:db8:x:x:x:x:x:x",
                   "2001:0db8:85a3:0000:0000:8a2e:0370:7334", "::ffff:203.0.113.7", "UTC+9", "GMT+08:00", "UTC-3:30", "GMT-0800"]
        // A label is written after a space: glued to the end of an address, "12:00:" would make
        // another number of it ("203.0.113.712"), which no scrub can tell apart.
        let glue = [" ", ", ", " (", ") ", "\"", "=", ": ", "[", "] ", "\n", "\t", "，", "：", ". ", "; ", " -> ", "'", "|", "{", "}",
                    " exit:", " 12:00:", " zoneinfo/", " zoneinfo%2F"]
        let noise = ["sync", "committed", "exit", "zone", "system zone changed to", "ZoneCloak 0.2.1", "12:34:56", "v1.2.3", "x", "a",
                     "the", "城市", "时区", "......", "::"]
        let kept = ["Tokyo", "Shanghai", "York", "Buenos", "Prince", "Minh", "Calcutta", "Kolkata", "Saigon", "Paris", "Auckland", "东京",
                    "上海", "香港", "203.0", "198.51", "2001:", "db8", "UTC+", "GMT+", "UTC-", "GMT-", "Pacific", "Asia", "America", "Europe"]
        func pick(_ list: [String]) -> String { list[Int(random.next() % UInt64(list.count))] }
        for _ in 0..<3_000 {
            var line = ""
            for _ in 0..<(1 + Int(random.next() % 6)) {
                line += pick(glue) + (random.next() % 2 == 0 ? pick(traces) : pick(noise))
            }
            line += pick(glue)
            let once = scrubber.scrub(line)
            XCTAssertEqual(scrubber.scrub(once), once, line)
            for word in kept where once.contains(word) { XCTFail("\(word) kept: \(line.debugDescription) -> \(once.debugDescription)") }
        }
    }
}

/// A small generator with a seed, so that a test made of random cases is the same on every run.
struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

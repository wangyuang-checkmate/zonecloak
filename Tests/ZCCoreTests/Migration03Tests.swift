import XCTest
@testable import ZCCore

final class Migration03Tests: XCTestCase {
    private let home = "/Users/someone"

    /// Where the caller finds each app; anything else is not installed.
    private let installed: [BundleID: String] = [
        "com.google.Chrome": "/Applications/Google Chrome.app",
        "org.mozilla.firefox": "/Applications/Firefox.app",
        "com.tinyspeck.slackmacgap": "/Applications/Slack.app",
        "com.example.mine": "/Users/someone/Applications/Mine.app",
        "com.example.desktop": "/Users/someone/Desktop/Elsewhere.app",
        "com.apple.mail": "/System/Applications/Mail.app",
        "com.metacubex.ClashX.meta": "/Applications/ClashX Meta.app",
    ]

    /// A 0.2.x configuration with these rules. No zone was chosen unless said, so that the note
    /// about the chosen zone only appears where a test is about it.
    private func config(_ rules: [BundleID: RuleMode], chosen: Bool = false) -> Config {
        var config = Config(manualZone: "Asia/Tokyo")
        config.zoneChosen = chosen
        for (bundleID, mode) in rules { config.rules[bundleID] = Rule(mode: mode) }
        return config
    }

    private func migrate(_ config: Config, followed: ZoneID? = "Asia/Tokyo") -> MigrationResult {
        Migration03.migrate(config, followedZone: followed, userHome: home) { self.installed[$0] }
    }

    private func ids(_ result: MigrationResult) -> [BundleID] {
        result.settings.protectedApps.map(\.bundleID)
    }

    private func appNotes(_ result: MigrationResult) -> [MigrationNote] {
        result.notes.filter { $0.bundleID != nil }
    }

    // MARK: - Rules

    func testFollowAndFixedRulesBecomeProtectedAppsAtThePathTheCallerResolves() {
        let result = migrate(config(["com.google.Chrome": .follow, "org.mozilla.firefox": .fixed("Asia/Tokyo")]))
        XCTAssertEqual(result.settings.protectedApps, [
            ProtectedApp(bundleID: "com.google.Chrome", bundlePath: "/Applications/Google Chrome.app"),
            ProtectedApp(bundleID: "org.mozilla.firefox", bundlePath: "/Applications/Firefox.app"),
        ])
        XCTAssertEqual(result.settings.schemaVersion, Settings03.currentSchema)
        XCTAssertEqual(result.notes, [])
    }

    func testARuleThatKeptTheRealZoneIsDroppedAndSaidSo() {
        let result = migrate(config(["com.google.Chrome": .real, "org.mozilla.firefox": .follow]))
        XCTAssertEqual(ids(result), ["org.mozilla.firefox"])
        XCTAssertEqual(result.notes, [.realZoneDropped("com.google.Chrome")])
    }

    func testAFixedZoneOtherThanTheOneFollowedIsReported() {
        let result = migrate(config(["com.google.Chrome": .fixed("Europe/Paris"), "org.mozilla.firefox": .fixed("Asia/Tokyo")]),
                             followed: "Asia/Tokyo")
        // Still protected: the app keeps its protection and loses only its own zone.
        XCTAssertEqual(ids(result), ["com.google.Chrome", "org.mozilla.firefox"])
        XCTAssertEqual(result.notes, [.ownZoneDropped("com.google.Chrome")])
    }

    func testAFixedZoneThatIsTheFollowedOneUnderAnotherNameIsNotReported() {
        let result = migrate(config(["com.google.Chrome": .fixed("Asia/Calcutta")]), followed: "Asia/Kolkata")
        XCTAssertEqual(ids(result), ["com.google.Chrome"])
        XCTAssertEqual(result.notes, [])
    }

    func testAFixedZoneIsReportedWhenTheFollowedZoneIsNotKnown() {
        let result = migrate(config(["com.google.Chrome": .fixed("Asia/Tokyo"), "org.mozilla.firefox": .follow]), followed: nil)
        XCTAssertEqual(ids(result), ["com.google.Chrome", "org.mozilla.firefox"])
        XCTAssertEqual(result.notes, [.ownZoneDropped("com.google.Chrome")])
    }

    func testTheSessionAndSystemScopesAreDroppedAndSaidSo() {
        var session = config(["com.google.Chrome": .follow])
        session.carrier = .session
        var system = config(["com.google.Chrome": .follow])
        system.carrier = .system
        system.homeZone = "Asia/Shanghai"
        XCTAssertEqual(migrate(session).notes, [.scopeDropped(.session)])
        XCTAssertEqual(migrate(system).notes, [.scopeDropped(.system)])
        XCTAssertEqual(migrate(config(["com.google.Chrome": .follow])).notes, [])
        // The scope never decided which apps are protected.
        XCTAssertEqual(ids(migrate(session)), ["com.google.Chrome"])
        XCTAssertEqual(ids(migrate(system)), ["com.google.Chrome"])
    }

    func testAZoneChosenByHandIsSaidToGiveWayToTheExit() {
        XCTAssertEqual(migrate(config([:], chosen: true)).notes, [.chosenZoneReplaced])
        XCTAssertEqual(migrate(config([:], chosen: false)).notes, [])
        // In scope C the chosen zone was the system zone, set by hand: the note on the scope says it.
        var system = config([:], chosen: true)
        system.carrier = .system
        XCTAssertEqual(migrate(system).notes, [.scopeDropped(.system)])
    }

    func testA02ThatWasSwitchedOffIsSaidAndItsAppsAreProtectedAllTheSame() {
        var off = config(["com.google.Chrome": .follow])
        off.enabled = false
        let result = migrate(off)
        XCTAssertEqual(ids(result), ["com.google.Chrome"])
        XCTAssertEqual(result.notes, [.wasSwitchedOff])
    }

    func testAnAppThatCannotBeFoundIsNotProtectedAndSaidSo() {
        let result = migrate(config(["com.example.gone": .fixed("Europe/Paris"), "com.google.Chrome": .fixed("Europe/Paris")]))
        XCTAssertEqual(ids(result), ["com.google.Chrome"])
        // One note per app, in the order of the bundle ids: an app that is not protected loses no
        // zone of its own, it is not protected at all.
        XCTAssertEqual(appNotes(result), [.notProtected("com.example.gone", .notInstalled), .ownZoneDropped("com.google.Chrome")])
    }

    func testOnlyAppsInAnApplicationsFolderOrOneOfApplesAreProtected() {
        // The helper's own rule (HelperPolicy.isApplicationPath): Apple's app folders count, so
        // that the list the installer hands over is never refused for a path (WP1 item 4).
        let result = migrate(config(["com.example.mine": .follow, "com.example.desktop": .follow, "com.apple.mail": .follow]))
        XCTAssertEqual(ids(result), ["com.apple.mail", "com.example.mine"])
        XCTAssertEqual(result.notes, [.notProtected("com.example.desktop", .outsideApplications)])
    }

    func testAnAppTheHelperNeverFreezesIsNotProtectedSoThatTheListIsNotRefused() {
        let result = Migration03.migrate(config(["com.apple.systempreferences": .follow, "com.google.Chrome": .follow]),
                                         followedZone: "Asia/Tokyo", userHome: home) { bundleID in
            bundleID == "com.apple.systempreferences" ? "/System/Applications/System Settings.app" : self.installed[bundleID]
        }
        XCTAssertEqual(ids(result), ["com.google.Chrome"])
        XCTAssertEqual(result.notes, [.notProtected("com.apple.systempreferences", .outsideApplications)])
        // What the migration lists, the helper takes.
        XCTAssertNoThrow(try AdminRequest.setProtected(result.settings.protectedApps).validate(catalog: ZoneCatalog(names: []), userHome: home))
    }

    func testAnApplicationsFolderIsMatchedByWholePathComponents() {
        let accepted = ["/Applications/Foo.app", "/Applications/Utilities/Foo.app", "/Users/someone/Applications/Foo.app",
                        "/System/Applications/Mail.app", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"]
        let refused = [
            "/Applications2/Foo.app", "/Users/someone2/Applications/Foo.app", "/Users/other/Applications/Foo.app",
            "/Applications/../tmp/Foo.app", "/Applications//Foo.app", "/Applications/./Foo.app", "/Applications/Foo.app/",
            "Applications/Foo.app", "/Applications/Foo", "/Applications/.app", "/Applications/Foo.app\n", "/Applications",
            "/Applications/Notes.txt", "/Applications/Utilities/Terminal", "/System/Library/CoreServices/Finder.app",
            "/System/ApplicationsX/Foo.app",
            "/Applications/" + String(repeating: "a", count: 1100) + ".app",
        ]
        for path in accepted { XCTAssertTrue(Migration03.isApplicationPath(path, userHome: home), path) }
        for path in refused { XCTAssertFalse(Migration03.isApplicationPath(path, userHome: home), path) }
    }

    func testAVPNClientIsNeverProtectedWhateverTheCaseOfItsBundleID() {
        for spelling in ["com.metacubex.ClashX.meta", "com.metacubex.clashx.META"] {
            let result = Migration03.migrate(config([spelling: .follow]), followedZone: "Asia/Tokyo", userHome: home) { _ in
                "/Applications/ClashX Meta.app"
            }
            XCTAssertEqual(ids(result), [], spelling)
            XCTAssertEqual(result.notes, [.notProtected(spelling, .vpnClient)], spelling)
        }
    }

    func testRulesForNoBundleOrForZoneCloakItselfAreCountedAndNeverEchoed() {
        let result = migrate(config(["Asia/Tokyo": .follow, "app.zonecloak.ZoneCloak": .follow, ".bad": .real,
                                     "com.google.Chrome": .follow]))
        XCTAssertEqual(ids(result), ["com.google.Chrome"])
        XCTAssertEqual(result.notes, [.unusableRulesDropped(count: 3)])
    }

    func testOneBundleIDInTwoSpellingsIsProtectedOnceWhateverItsPaths() {
        // The helper refuses a list with one bundle id twice, in any case.
        let paths = ["com.google.Chrome": "/Applications/Google Chrome.app", "com.google.chrome": "/Applications/Chrome Copy.app"]
        let result = Migration03.migrate(config(["com.google.Chrome": .follow, "com.google.chrome": .follow]),
                                         followedZone: "Asia/Tokyo", userHome: home) { paths[$0] }
        XCTAssertEqual(result.settings.protectedApps, [ProtectedApp(bundleID: "com.google.Chrome", bundlePath: "/Applications/Google Chrome.app")])
        XCTAssertEqual(result.notes, [])
    }

    func testTwoRulesThatNameOneBundleProtectItOnce() {
        let result = Migration03.migrate(config(["com.example.one": .follow, "com.example.two": .follow]),
                                         followedZone: "Asia/Tokyo", userHome: home) { _ in "/Applications/Same.app" }
        XCTAssertEqual(result.settings.protectedApps, [ProtectedApp(bundleID: "com.example.one", bundlePath: "/Applications/Same.app")])
        XCTAssertEqual(result.notes, [])
    }

    func testNoMoreAppsAreListedThanTheHelperTakesInOneList() {
        var rules: [BundleID: RuleMode] = [:]
        for number in 0..<40 { rules["com.example.app\(number < 10 ? "0" : "")\(number)"] = .follow }
        let result = Migration03.migrate(config(rules), followedZone: "Asia/Tokyo", userHome: home) { "/Applications/\($0).app" }
        XCTAssertEqual(result.settings.protectedApps.count, Migration03.maxProtectedApps)
        XCTAssertEqual(result.settings.protectedApps.last?.bundleID, "com.example.app31")
        XCTAssertEqual(result.notes, (32..<40).map { MigrationNote.notProtected("com.example.app\($0)", .listFull) })
    }

    func testTheResultIsSortedAndTheGeneralNotesComeFirst() {
        var full = config(["org.mozilla.firefox": .real, "com.tinyspeck.slackmacgap": .fixed("Europe/Paris"),
                           "com.google.Chrome": .follow, "com.example.gone": .follow, "x": .follow], chosen: true)
        full.carrier = .session
        full.enabled = false
        let result = migrate(full)
        XCTAssertEqual(ids(result), ["com.google.Chrome", "com.tinyspeck.slackmacgap"])
        XCTAssertEqual(result.notes, [
            .scopeDropped(.session), .wasSwitchedOff, .chosenZoneReplaced, .unusableRulesDropped(count: 1),
            .notProtected("com.example.gone", .notInstalled), .ownZoneDropped("com.tinyspeck.slackmacgap"),
            .realZoneDropped("org.mozilla.firefox"),
        ])
        // Migrating the same configuration again gives the same result.
        XCTAssertEqual(migrate(full), result)
    }

    func testNoZoneNameLeavesTheMigration() throws {
        var source = config(["com.google.Chrome": .fixed("Europe/Paris"), "org.mozilla.firefox": .real,
                             "com.tinyspeck.slackmacgap": .follow, "com.example.gone": .fixed("America/New_York")], chosen: true)
        source.carrier = .system
        source.homeZone = "Asia/Shanghai"
        let result = migrate(source, followed: "Asia/Tokyo")
        XCTAssertFalse(result.notes.isEmpty)
        let written = String(decoding: try StateCoding.encode(result.settings), as: UTF8.self)
            + String(decoding: try StateCoding.encode(result.notes), as: UTF8.self)
        let printed = "\(result) \(result.notes) \(result.settings) " + result.notes.map(\.description).joined()
        for text in [written, printed] {
            for word in ["Asia", "Europe", "America", "Tokyo", "Paris", "Shanghai", "New_York"] {
                XCTAssertFalse(text.contains(word), "\(word) in: \(text)")
            }
        }
    }

    func testTheSettingsSurviveEncoding() throws {
        let result = migrate(config(["com.google.Chrome": .follow, "com.example.mine": .fixed("Europe/Paris")]))
        let decoded = try StateCoding.decode(Settings03.self, from: try StateCoding.encode(result.settings))
        XCTAssertEqual(decoded, result.settings)
        let notes = try StateCoding.decode([MigrationNote].self, from: try StateCoding.encode(result.notes))
        XCTAssertEqual(notes, result.notes)
    }

    // MARK: - Scrubbing what 0.2.x wrote

    private let scrubber = TraceScrubber(catalog: ZoneCatalog(names: [
        "Asia/Tokyo", "Asia/Shanghai", "Asia/Kolkata", "Asia/Ho_Chi_Minh", "America/New_York",
        "America/Argentina/Buenos_Aires", "America/Port-au-Prince", "Europe/Paris", "Europe/Berlin", "Pacific/Auckland",
    ]))

    func testTheScrubTakesZoneNamesOutOfTheLinesThe02EngineWrote() {
        let lines = [
            ("2026-11-30T08:00:00Z sync: committed Asia/Tokyo (exit 203.0.x.x)",
             "2026-11-30T08:00:00Z sync: committed a zone (exit an address)"),
            ("2026-11-30T08:00:01Z system zone changed to Asia/Shanghai", "2026-11-30T08:00:01Z system zone changed to a zone"),
            ("system zone changed from Asia/Shanghai to America/Argentina/Buenos_Aires", "system zone changed from a zone to a zone"),
            ("launched with TZ=Europe/Paris", "launched with TZ=a zone"),
            ("/etc/localtime -> /var/db/timezone/zoneinfo/Asia/Tokyo", "/etc/localtime -> /var/db/timezone/zoneinfo/a zone"),
            ("legacy names US/Pacific and Etc/GMT-8", "legacy names a zone and a zone"),
            ("a zone this Mac does not list: Antarctica/Troll", "a zone this Mac does not list: a zone"),
        ]
        for (line, expected) in lines { XCTAssertEqual(scrubber.scrub(line), expected) }
        XCTAssertEqual(Migration03.scrub(lines[0].0, catalog: ZoneCatalog(names: ["Asia/Tokyo"])), lines[0].1)
    }

    func testTheScrubTakesZoneNamesOutOfJSONThatEscapesItsSlashes() throws {
        XCTAssertEqual(scrubber.scrub(#"{"lastSystemZone" : "Asia\/Shanghai", "tz" : "Asia%2FTokyo"}"#),
                       #"{"lastSystemZone" : "a zone", "tz" : "a zone"}"#)

        // A 0.2.x configuration, written as 0.2.x wrote it, still reads as one afterwards.
        var config = Config(manualZone: "Asia/Tokyo")
        config.carrier = .system
        config.homeZone = "Asia/Shanghai"
        config.rules["com.google.Chrome"] = Rule(mode: .fixed("Europe/Paris"))
        let text = String(decoding: try StateCoding.encode(config), as: UTF8.self)
        XCTAssertTrue(text.contains(#"Asia\/Tokyo"#), "the files of 0.2.x escape their slashes")
        let scrubbed = scrubber.scrub(text)
        let back = try StateCoding.decode(Config.self, from: Data(scrubbed.utf8))
        XCTAssertEqual(back.manualZone, "a zone")
        XCTAssertEqual(back.homeZone, "a zone")
        XCTAssertEqual(back.rules["com.google.Chrome"]?.mode, .fixed("a zone"))

        // So does its state, with the system zone recorded at each change and the zone of each launch.
        var state = EngineState()
        state.epochs = [EpochEntry(time: 1, event: .systemZone(from: "Asia/Shanghai", to: "Asia/Tokyo"))]
        state.syncedZone = "Asia/Tokyo"
        state.lastSystemZone = "Asia/Tokyo"
        state.ledger[ProcKey(pid: 42, start: 2)] = LedgerEntry(tz: "Europe/Paris", launchedAt: 3)
        let stateText = scrubber.scrub(String(decoding: try StateCoding.encode(state.persisted), as: UTF8.self))
        let persisted = try StateCoding.decode(PersistedState.self, from: Data(stateText.utf8))
        XCTAssertEqual(persisted.epochs.first?.event, .systemZone(from: "a zone", to: "a zone"))
        XCTAssertEqual(persisted.syncedZone, "a zone")
        XCTAssertEqual(persisted.ledger.first?.entry.tz, "a zone")
        for scrubbedText in [scrubbed, stateText] {
            for word in ["Asia", "Europe", "Tokyo", "Shanghai", "Paris"] {
                XCTAssertFalse(scrubbedText.contains(word), "\(word) in: \(scrubbedText)")
            }
        }
    }

    func testTheScrubTakesAddressesOutWholeOrTruncated() {
        let lines = [
            ("exit 203.0.113.7", "exit an address"),
            ("exit 203.0.113.7.", "exit an address."),
            ("seen at 203.0.113.7:443", "seen at an address:443"),
            ("proxy [2001:db8::1]:443", "proxy [an address]:443"),
            ("link fe80::1%en0", "link an address%en0"),
            ("mapped ::ffff:203.0.113.7", "mapped an address"),
            ("home 192.168.1.0/24", "home an address/24"),
            ("sync: home network (exit 2001:db8:x:x:x:x:x:x)", "sync: home network (exit an address)"),
            ("truncated 203.0.113.x and 203.0.*.*", "truncated an address and an address"),
            ("ipv6 2001:0db8:85a3:0000:0000:8a2e:0370:7334 done", "ipv6 an address done"),
            ("addresses: 2001:db8::7: and 198.51.100.2", "addresses: an address: and an address"),
            ("地址203.0.113.7", "地址an address"),
        ]
        for (line, expected) in lines { XCTAssertEqual(scrubber.scrub(line), expected) }
    }

    func testTheScrubTakesPlaceNamesOutInEnglishAndChinese() {
        let lines = [
            ("selected city: Tokyo", "selected city: a place"),
            ("New York, New_York and New-York", "a place, a place and a place"),
            ("Port-au-Prince and Buenos Aires", "a place and a place"),
            ("Calcutta is the old name", "a place is the old name"),      // another name of a zone of the catalog
            ("Beijing and Saigon", "a place and a place"),                // the search table, and an old name
            ("Abu Dhabi, Abu_Dhabi", "a place, a place"),                 // the table's names are words too
            ("城市：东京，香港", "城市：a place，a place"),
            ("Tokyoite and Beijinger stay words of their own", "Tokyoite and Beijinger stay words of their own"),
            // A longer name goes as a whole, not only the shorter name it begins with.
            ("Knox_IN and Knox", "a place and a place"),
        ]
        for (line, expected) in lines { XCTAssertEqual(scrubber.scrub(line), expected) }
    }

    func testTheScrubTakesUTCOffsetsOut() {
        XCTAssertEqual(scrubber.scrub("UTC+9, UTC+5:30, UTC-3:30, GMT+08:00, GMT-0800 and UTC\u{2212}3"),
                       "a zone, a zone, a zone, a zone, a zone and a zone")
    }

    func testTheScrubLeavesTextWithoutTracesAsItIs() {
        let lines = [
            "2026-11-30T08:00:00Z ZoneCloak 0.2.1 on macOS 27.3.0 (26C5047e), process 4242",
            "launch of com.google.Chrome has not completed after 60 s",
            "asking Google Chrome to quit (it has finished starting)",
            "sync: icanhazip-v4 failed (http 429)",
            "mihomo v1.19.34 at 12:34:56, id 123e4567-e89b-12d3-a456-426614174000",
            // Four numbers glued to letters are a version, not an address.
            "versions v10.15.7.1 and 2.0.0.1rc",
            // A region or a place at the end of a longer word is part of that word.
            "STATUS/OK from com.example.VisitTokyo",
            "/etc/localtime and the exit of the deadbeef face",
            "the MAC a4:83:e7:12:34:56 is no address of the internet",
            "UTC and GMT alone are no place",
            "{\"enabled\" : true, \"carrier\" : \"none\", \"timing\" : {\"quitTimeout\" : 20}}",
        ]
        for line in lines { XCTAssertEqual(scrubber.scrub(line), line) }
    }

    func testScrubbingTwiceChangesNothingMore() {
        let text = [
            "sync: committed Asia/Tokyo (exit 203.0.x.x)", #"{"tz" : "Europe\/Paris"}"#, "exit 2001:db8::1 at UTC+9",
            "selected city: New York, 东京", "nothing here",
        ].joined(separator: "\n")
        let once = scrubber.scrub(text)
        XCTAssertNotEqual(once, text)
        XCTAssertEqual(scrubber.scrub(once), once)
    }

    func testEveryZoneThisSystemOffersIsScrubbedAsAZoneAndItsCityAsAPlace() {
        let catalog = ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers)
        XCTAssertFalse(catalog.all.isEmpty)
        let scrubber = TraceScrubber(catalog: catalog)
        for zone in catalog.all {
            XCTAssertEqual(scrubber.scrub("in \(zone) now"), "in a zone now", zone)
            let city = String(zone.split(separator: "/").last!).replacingOccurrences(of: "_", with: " ")
            XCTAssertEqual(scrubber.scrub("in \(city) now"), "in a place now", zone)
        }
    }
}

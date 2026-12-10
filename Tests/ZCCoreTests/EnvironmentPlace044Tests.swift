import XCTest
@testable import ZCCore

/// "Where your Mac really is" (0.4.4): what an ordinary app can read that points at the real
/// country, compared with the VPN location's country. Each reading is optional: `nil` means it
/// could not be read here, and its line is left out. None of them is a leak condition.
final class EnvironmentPlace044Tests: XCTestCase {
    private typealias S = WindowSamples

    /// A Mac with nothing read of the new kind, to add one reading at a time.
    private let bare = S.environmentClean.withoutPlaceReadings

    private func line(_ id: String, _ facts: EnvironmentFacts, exit: String? = "JP", language: Language = .en) -> EnvironmentLine? {
        EnvironmentCheck.assess(facts, target: "Asia/Tokyo", exitCountry: exit, language: language).first { $0.id == id }
    }

    private func expect(_ id: String, _ facts: EnvironmentFacts, exit: String? = "JP", _ verdict: EnvironmentVerdict, _ text: StringKey,
                        advice: StringKey? = nil, file: StaticString = #filePath, line number: UInt = #line) {
        guard let found = line(id, facts, exit: exit) else { return XCTFail("no line \(id)", file: file, line: number) }
        XCTAssertEqual(found.verdict, verdict, "\(id): \(found.text)", file: file, line: number)
        XCTAssertEqual(found.text, Strings.text(text, .en), file: file, line: number)
        XCTAssertEqual(found.advice, advice.map { Strings.text($0, .en) }, "\(id): advice", file: file, line: number)
        XCTAssertNotNil(found.title, "a short title for the window", file: file, line: number)
    }

    private func with(_ change: (inout EnvironmentFacts) -> Void) -> EnvironmentFacts {
        var facts = bare
        change(&facts)
        return facts
    }

    // MARK: Order

    func testTheNewLinesComeAfterTheOldOnesInTheirOwnOrder() {
        XCTAssertEqual(Array(EnvironmentCheck.ids.prefix(10)),
                       ["vpn", "ipv6", "ipv6Address", "dns", "zone", "city", "location", "automaticZone", "computerName", "sip"])
        XCTAssertEqual(Array(EnvironmentCheck.ids.dropFirst(10)), EnvironmentCheck.placeIDs)
        // 0.4.5: the Wi‑Fi address and the router's answer, before Find My (`LAN045Tests`).
        XCTAssertEqual(EnvironmentCheck.placeIDs, ["wifiCountry", "estimatedCountry", "deviceRegion", "routerMAC", "dhcp", "savedWiFi",
                                                   "wifiAddress", "routerPublic",
                                                   // 0.4.6 (`Detection046Tests`).
                                                   "raDNS", "captive", "names", "printers", "userRoots", "bonjour", "browserCountry",
                                                   "findMy"])
    }

    func testAReadingThatCouldNotBeTakenLeavesItsLineOutAndFindMyIsAlwaysThere() {
        let lines = EnvironmentCheck.assess(bare, target: "Asia/Tokyo", exitCountry: "JP", language: .en)
        XCTAssertEqual(lines.map(\.id), Array(EnvironmentCheck.ids.prefix(10)) + ["findMy"])
        let all = EnvironmentCheck.assess(S.environmentFound, target: "Asia/Tokyo", exitCountry: "JP", language: .en)
        XCTAssertEqual(all.map(\.id), EnvironmentCheck.ids)
    }

    // MARK: Wi-Fi country (802.11d)

    func testTheWiFiCountryIsComparedWithTheVPNLocationsCountry() {
        expect("wifiCountry", with { $0.wifiCountryCode = "CN" }, .attention, .envWiFiCountryOther, advice: .envAdviceWiFiCountry)
        expect("wifiCountry", with { $0.wifiCountryCode = "JP" }, .good, .envWiFiCountrySame)
        expect("wifiCountry", with { $0.wifiCountryCode = "jp" }, .good, .envWiFiCountrySame)
        expect("wifiCountry", with { $0.wifiCountryCode = "" }, .good, .envWiFiCountryOff)
        expect("wifiCountry", with { $0.wifiCountryCode = "" }, exit: nil, .good, .envWiFiCountryOff)
        // No verified VPN location: a difference cannot be judged.
        expect("wifiCountry", with { $0.wifiCountryCode = "CN" }, exit: nil, .info, .envWiFiCountryNoExit, advice: .envAdviceWiFiCountry)
        expect("wifiCountry", with { $0.wifiCountryCode = "CN" }, exit: "EU", .info, .envWiFiCountryNoExit, advice: .envAdviceWiFiCountry)
        // Not read, or a code that names no country (a radio in world mode): no line.
        for code in [nil, "X0", "ZZ", "CHN", "C"] as [String?] {
            XCTAssertNil(line("wifiCountry", with { $0.wifiCountryCode = code }), "\(String(describing: code))")
        }
    }

    // MARK: The region the Mac was made for

    func testTheRegionTheMacWasMadeForIsComparedThroughASmallTable() {
        XCTAssertEqual(EnvironmentParse.country(ofRegionInfo: "CH/A"), "CN")
        XCTAssertEqual(EnvironmentParse.country(ofRegionInfo: "LL/A"), "US")
        XCTAssertEqual(EnvironmentParse.country(ofRegionInfo: "J/A"), "JP")
        XCTAssertEqual(EnvironmentParse.country(ofRegionInfo: "B/A"), "GB")
        XCTAssertEqual(EnvironmentParse.country(ofRegionInfo: "ZP/A"), "HK")
        XCTAssertEqual(EnvironmentParse.country(ofRegionInfo: " ll/a "), "US", "as the registry may pad or case it")
        for unknown in ["QQ/A", "", "LL", "/A", "LLL/A/B", "CH-A"] {
            XCTAssertNil(EnvironmentParse.country(ofRegionInfo: unknown), unknown)
        }
        expect("deviceRegion", with { $0.deviceRegion = "CH/A" }, .info, .envDeviceRegionOther, advice: .envAdviceDeviceRegion)
        expect("deviceRegion", with { $0.deviceRegion = "J/A" }, .good, .envDeviceRegionSame)
        expect("deviceRegion", with { $0.deviceRegion = "CH/A" }, exit: nil, .info, .envDeviceRegionNoExit, advice: .envAdviceDeviceRegion)
        XCTAssertNil(line("deviceRegion", with { $0.deviceRegion = nil }))
        XCTAssertNil(line("deviceRegion", with { $0.deviceRegion = "QQ/A" }), "a code the table doesn't know is left out")
    }

    // MARK: The App Store storefront is not checked (0.4.5)

    func testTheAppStoreCountryIsNotPartOfTheLeakTest() {
        XCTAssertFalse(EnvironmentCheck.ids.contains("storefront"))
        for language in Language.allCases {
            for facts in [S.environmentFound, S.environmentClean] {
                let lines = EnvironmentCheck.assess(facts, target: "Asia/Tokyo", exitCountry: "JP", language: language)
                XCTAssertFalse(lines.contains { $0.text.contains("App Store") }, "no line names the App Store")
            }
        }
    }

    // MARK: What any app reads of the network

    func testTheRoutersAddressTheNetworksNamesAndTheSavedNetworksAreInfoWhenReadable() {
        expect("routerMAC", with { $0.routerMACReadable = true }, .info, .envRouterMACReadable, advice: .envAdviceRouterMAC)
        expect("routerMAC", with { $0.routerMACReadable = false }, .good, .envRouterMACHidden)
        XCTAssertNil(line("routerMAC", bare))
        expect("dhcp", with { $0.dhcpNamesISP = true }, .info, .envDHCPNamesNetwork, advice: .envAdviceDHCP)
        expect("dhcp", with { $0.dhcpNamesISP = false }, .good, .envDHCPClean)
        XCTAssertNil(line("dhcp", bare))
        expect("savedWiFi", with { $0.savedWiFiNetworks = 12 }, .info, .envSavedWiFiSome, advice: .envAdviceSavedWiFi)
        expect("savedWiFi", with { $0.savedWiFiNetworks = 1 }, .info, .envSavedWiFiSome, advice: .envAdviceSavedWiFi)
        expect("savedWiFi", with { $0.savedWiFiNetworks = 0 }, .good, .envSavedWiFiNone)
        expect("savedWiFi", with { $0.savedWiFiNetworks = -3 }, .good, .envSavedWiFiNone)
        XCTAssertNil(line("savedWiFi", bare))
        // The same whatever the VPN location.
        XCTAssertEqual(line("routerMAC", with { $0.routerMACReadable = true }, exit: nil)?.verdict, .info)
    }

    func testFindMyIsAlwaysAdviceAndComesLast() {
        for facts in [bare, S.environmentFound, S.environmentClean, EnvironmentFacts()] {
            for exit in ["JP", nil] as [String?] {
                let lines = EnvironmentCheck.assess(facts, target: nil, exitCountry: exit, language: .en)
                XCTAssertEqual(lines.last?.id, "findMy")
                XCTAssertEqual(lines.last?.verdict, .info)
            }
        }
        expect("findMy", bare, .info, .envFindMy, advice: .envAdviceFindMy)
    }

    func testNoneOfThemIsALeakConditionOrPausesApps() {
        var facts = S.environmentClean
        let before = EnvironmentCheck.conditions(facts)
        facts.wifiCountryCode = "CN"
        facts.deviceRegion = "CH/A"
        facts.routerMACReadable = true
        facts.dhcpNamesISP = true
        facts.savedWiFiNetworks = 40
        XCTAssertEqual(EnvironmentCheck.conditions(facts), before)
        let lines = EnvironmentCheck.assess(facts, target: "Asia/Tokyo", exitCountry: "JP", language: .en)
        XCTAssertFalse(lines.filter { EnvironmentCheck.placeIDs.contains($0.id) }.contains { $0.verdict == .problem }, "never an Issue")
    }

    // MARK: The window

    private func checkPage(_ name: String, exit: String? = "JP", language: Language = .en) throws -> WindowContent {
        var input = try XCTUnwrap(S.sample(name)?.input)
        input.language = language
        input.exitCountry = exit
        var ui = WindowUIState()
        ui.page = .check
        return WindowModel.build(input, ui: ui)
    }

    func testTheWindowShowsThemInAGroupAfterTheLeakTestAndCountsThemInItsSummary() throws {
        let made = try checkPage("environmentFound")
        let ids = made.sections.map(\.id)
        XCTAssertEqual(Array(ids.prefix(2)), ["check.env", "check.env.place"])
        let place = try XCTUnwrap(made.sections.first { $0.id == "check.env.place" })
        XCTAssertEqual(place.title, "Where Your Mac Really Is")
        let shown = place.rows.compactMap { row -> CheckLine? in
            if case .check(let line) = row { return line }
            return nil
        }
        // 0.4.5: what the network hands out, the Wi‑Fi address and the router's answer are warnings.
        // 0.4.6: the router's advertised DNS, names, printers, an added root and the browser's
        // country warn; the captive probe and Bonjour are worth knowing.
        XCTAssertEqual(shown.map(\.id), ["check.env.wifiCountry", "check.env.estimatedCountry", "check.env.dhcp", "check.env.wifiAddress",
                                         "check.env.routerPublic", "check.env.raDNS", "check.env.names", "check.env.printers",
                                         "check.env.userRoots", "check.env.browserCountry",
                                         "check.env.deviceRegion", "check.env.routerMAC", "check.env.savedWiFi", "check.env.captive",
                                         "check.env.bonjour", "check.env.findMy"],
                       "warnings first, then what is worth knowing, Find My last")
        XCTAssertEqual(shown.map(\.markText), Array(repeating: "Warning", count: 10) + Array(repeating: "Info", count: 6))
        // None of the old section's lines moved.
        let leak = try XCTUnwrap(made.sections.first { $0.id == "check.env" })
        XCTAssertFalse(leak.allRows.contains { EnvironmentCheck.placeIDs.map { "check.env." + $0 }.contains($0.id) })
        guard case .note(let summary)? = leak.rows.first else { return XCTFail("no summary") }
        XCTAssertEqual(summary.text, "4 issues, 14 warnings", "the ten warnings of the group count")

        // What passed in the group is folded under its own row.
        let clean = try checkPage("environmentClean")
        let cleanPlace = try XCTUnwrap(clean.sections.first { $0.id == "check.env.place" })
        guard case .summary(let passed)? = cleanPlace.rows.last else { return XCTFail("no passed row") }
        XCTAssertEqual(passed.id, "check.env.place.passed")
        XCTAssertEqual(passed.label, "11 checks passed")
    }

    func testWithoutAVerifiedVPNLocationNothingOfTheGroupIsAWarning() throws {
        let made = try checkPage("environmentFound", exit: nil)
        let place = try XCTUnwrap(made.sections.first { $0.id == "check.env.place" })
        // 0.4.5's lines compare nothing with the VPN location: they warn all the same. So do 0.4.6's
        // advertised DNS, names, printers and added roots.
        let absolute = Set((EnvironmentCheck.lanIDs + ["dhcp", "raDNS", "names", "printers", "userRoots"]).map { "check.env." + $0 })
        XCTAssertFalse(place.allRows.contains { row in
            if case .check(let line) = row, !absolute.contains(line.id) { return line.mark == .attention || line.mark == .fail }
            return false
        })
    }

    func testNoGroupBeforeTheCheckHasRun() throws {
        for name in ["configured", "environmentRunning"] {
            XCTAssertNil(try checkPage(name).sections.first { $0.id == "check.env.place" }, name)
        }
    }

    func testTheCopiedReportHasTheNewLinesAfterTheOldOnes() throws {
        var input = try XCTUnwrap(S.sample("environmentFound")?.input)
        input.exitCountry = "JP"
        var ui = WindowUIState()
        ui.page = .check
        guard case .copyTransient(let report)? = WindowModel.reduce(&ui, .copyEnvironmentReport, input: input).first else {
            return XCTFail("no report")
        }
        let sip = try XCTUnwrap(report.range(of: Strings.text(.envSIPOn, .en)))
        let wifi = try XCTUnwrap(report.range(of: "[Warning] " + Strings.text(.envWiFiCountryOther, .en)))
        XCTAssertLessThan(sip.lowerBound, wifi.lowerBound)
        XCTAssertTrue(report.contains("[Info] " + Strings.text(.envFindMy, .en)))
    }

    // MARK: Privacy

    /// The conclusions only: never a country code, the Mac's region code or the
    /// number of saved networks, in the window, the report or its JSON, in either language.
    func testNoTextCarriesACountryCodeTheRegionInfoOrTheNumberOfSavedNetworks() throws {
        var facts = S.environmentFound
        facts.wifiCountryCode = "KR"
        facts.deviceRegion = "KH/A"
        facts.savedWiFiNetworks = 37
        let forbidden = ["KR", "KH/A", "KH", "JP", "37", "Korea", "Japan", "韩国", "日本"]
        func check(_ text: String, _ what: String) {
            for word in forbidden {
                let pattern = "(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: word) + "(?![A-Za-z0-9])"
                XCTAssertNil(text.range(of: pattern, options: .regularExpression), "\(word) in \(what):\n\(text)")
            }
        }
        for language in Language.allCases {
            for exit in ["JP", nil] as [String?] {
                let lines = EnvironmentCheck.assess(facts, target: "Asia/Tokyo", exitCountry: exit, language: language)
                check(EnvironmentCheck.render(lines, version: "0.4.4", os: facts.os, language: language), "the report")
                check(EnvironmentCheck.json(lines, version: "0.4.4", os: facts.os), "the JSON")
                var input = try XCTUnwrap(S.sample("environmentFound")?.input)
                input.environment = .finished(facts)
                input.exitCountry = exit
                input.language = language
                var ui = WindowUIState()
                ui.page = .check
                let page = WindowModel.build(input, ui: ui)
                let shown = WindowContent(page: .check, navigation: [], heading: "",
                                          sections: page.sections.filter { $0.id.hasPrefix("check.env") }).render().joined(separator: "\n")
                check(shown, "the window")
            }
        }
    }

    // MARK: Strings

    func testEveryNewLineHasBothLanguagesAShortTitleAndChinesePunctuation() {
        let keys: [StringKey] = [.envWiFiCountryOther, .envWiFiCountrySame, .envWiFiCountryOff, .envWiFiCountryNoExit,
                                 .envDeviceRegionOther, .envDeviceRegionSame, .envDeviceRegionNoExit,
                                 .envRouterMACReadable, .envRouterMACHidden, .envDHCPNamesNetwork, .envDHCPClean,
                                 .envSavedWiFiSome, .envSavedWiFiNone, .envFindMy]
        for key in keys {
            XCTAssertNotNil(EnvironmentCheck.titleKey(key), key.rawValue)
            for language in Language.allCases {
                let text = Strings.text(key, language)
                XCTAssertNotEqual(text, key.rawValue, "\(key.rawValue) has no text")
                XCTAssertTrue(text.contains(language == .en ? ": " : "："), "\(key.rawValue): the subject first: \(text)")
            }
        }
        XCTAssertEqual(Strings.text(.ltFindMy, .zhHans), "“查找”里的位置可能来自 iPhone")
        XCTAssertEqual(Strings.text(.ltFindMy, .en), "Find My may show the location your iPhone shares")
        XCTAssertTrue(Strings.text(.envWiFiCountryOther, .zhHans).contains("附近无线局域网广播的国家与 VPN 出口不同"))
        XCTAssertTrue(Strings.text(.envWiFiCountryOther, .en).contains("Nearby Wi‑Fi networks announce a country other than your VPN location's"))
    }
}

extension EnvironmentFacts {
    /// The same facts with none of the 0.4.4 readings.
    var withoutPlaceReadings: EnvironmentFacts {
        var facts = self
        facts.wifiCountryCode = nil
        facts.deviceRegion = nil
        facts.estimatedCountry = nil
        facts.routerMACReadable = nil
        facts.dhcpNamesISP = nil
        facts.savedWiFiNetworks = nil
        // 0.4.5 (`LAN045Tests`).
        facts.dhcpExposure = nil
        facts.localDetailsHidden = nil
        facts.pinnedDNSFromNetwork = nil
        facts.wifiHardwareAddress = nil
        facts.routerAnswersPublicAddress = nil
        facts.routerQueriesBlocked = nil
        // 0.4.6 (`Detection046Tests`).
        facts.ipv6RouterAdvertised = nil
        facts.ipv6OffApplied = nil
        facts.wifiOn = nil
        facts.namesPlaceOrPerson = nil
        facts.printers = nil
        facts.printersPlaceOrPerson = nil
        facts.userAddedRoots = nil
        facts.bonjourBrowsable = nil
        facts.chromeCountry = nil
        facts.firefoxSearchRegion = nil
        return facts
    }
}

// MARK: - The DHCP advice names the option of 0.4.4

extension EnvironmentPlace044Tests {
    func testTheDHCPAdviceNamesTheOption() {
        let en = Strings.text(.envAdviceDHCP, .en)
        let zh = Strings.text(.envAdviceDHCP, .zhHans)
        XCTAssertTrue(en.contains("System DNS follows the VPN"), en)
        XCTAssertTrue(zh.contains("系统 DNS 跟随 VPN"), zh)
        XCTAssertFalse(en.contains("coming version"), en)
        XCTAssertFalse(zh.contains("之后的版本"), zh)
    }
}

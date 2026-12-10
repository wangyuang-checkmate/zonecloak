import XCTest
@testable import ZCCore

/// 0.4.6 (spec §3, workstream B): the Leak Test's new lines of what any app reads without asking:
/// the DNS a router advertises, the captive probe, names that look like a place or a person,
/// printers, root certificates the user added, Bonjour, the country a browser remembers. Each is
/// a conclusion of facts as booleans or counts (the browsers' codes stay in memory, as the Wi‑Fi
/// country does); a fact not read (`nil`) leaves its line out.
final class Detection046Tests: XCTestCase {
    private typealias S = WindowSamples

    private var bare: EnvironmentFacts { S.environmentClean.withoutPlaceReadings }

    private func with(_ change: (inout EnvironmentFacts) -> Void) -> EnvironmentFacts {
        var facts = bare
        change(&facts)
        return facts
    }

    private func line(_ id: String, _ facts: EnvironmentFacts, exit: String? = "JP", language: Language = .en) -> EnvironmentLine? {
        EnvironmentCheck.assess(facts, target: "Asia/Tokyo", exitCountry: exit, language: language).first { $0.id == id }
    }

    private func expect(_ id: String, _ facts: EnvironmentFacts, exit: String? = "JP", _ verdict: EnvironmentVerdict, _ text: StringKey,
                        advice: StringKey? = nil, file: StaticString = #filePath, line number: UInt = #line) {
        for language in [Language.en, .zhHans] {
            guard let found = line(id, facts, exit: exit, language: language) else { return XCTFail("no line \(id)", file: file, line: number) }
            XCTAssertEqual(found.verdict, verdict, "\(id)", file: file, line: number)
            XCTAssertEqual(found.text, Strings.text(text, language), file: file, line: number)
            XCTAssertEqual(found.advice, advice.map { Strings.text($0, language) }, "\(id): advice", file: file, line: number)
            XCTAssertNotNil(found.title, "a short title for the window", file: file, line: number)
        }
    }

    private func absent(_ id: String, _ facts: EnvironmentFacts, exit: String? = "JP", file: StaticString = #filePath, line number: UInt = #line) {
        XCTAssertNil(line(id, facts, exit: exit), "\(id) is left out", file: file, line: number)
    }

    // MARK: - Order

    func testTheNewLinesComeAfterThoseOfZeroFourFiveAndFindMyStaysLast() {
        XCTAssertEqual(EnvironmentCheck.placeIDs, ["wifiCountry", "estimatedCountry", "deviceRegion", "routerMAC", "dhcp", "savedWiFi",
                                                   "wifiAddress", "routerPublic",
                                                   "raDNS", "captive", "names", "printers", "userRoots", "bonjour", "browserCountry",
                                                   "findMy"])
        XCTAssertEqual(EnvironmentCheck.ids.last, "findMy")
        // Nothing of the new kind read: none of their lines.
        let ids = EnvironmentCheck.assess(bare, target: "Asia/Tokyo", exitCountry: "JP", language: .en).map(\.id)
        XCTAssertTrue(Set(ids).isDisjoint(with: EnvironmentCheck.names046IDs))
    }

    // MARK: - raDNS (spec §2.3)

    func testTheRouterAdvertisementsDNS() {
        expect("raDNS", with { $0.ipv6RouterAdvertised = true }, .attention, .envRADNSReadable, advice: .envAdviceRADNS)
        expect("raDNS", with { $0.ipv6RouterAdvertised = true; $0.ipv6OffApplied = false }, .attention, .envRADNSReadable,
               advice: .envAdviceRADNS)
        // The IPv6 fix turned it off: then nothing is read of it any more.
        expect("raDNS", with { $0.ipv6RouterAdvertised = false; $0.ipv6OffApplied = true }, .good, .envRADNSOff)
        // Seen on a service with IPv6 on while the fix is applied (one that came since): readable (review).
        expect("raDNS", with { $0.ipv6RouterAdvertised = true; $0.ipv6OffApplied = true }, .attention, .envRADNSReadable,
               advice: .envAdviceRADNS)
        // Nothing advertised, or not read.
        absent("raDNS", with { $0.ipv6RouterAdvertised = false })
        absent("raDNS", with { $0.ipv6RouterAdvertised = false; $0.ipv6OffApplied = false })
        absent("raDNS", with { $0.ipv6OffApplied = true })
        absent("raDNS", bare)
    }

    func testTheHelpersIPv6FixGoesIntoTheFacts() {
        func status(_ fix: FixStatus?) -> HelperStatus {
            var made = S.helper()
            made.fixes[.ipv6OffOnPhysical] = fix
            return made
        }
        XCTAssertEqual(EnvironmentCheck.addHelper(status(.applied), to: bare).ipv6OffApplied, true)
        XCTAssertEqual(EnvironmentCheck.addHelper(status(.pending), to: bare).ipv6OffApplied, false)
        XCTAssertEqual(EnvironmentCheck.addHelper(status(nil), to: bare).ipv6OffApplied, false)
        XCTAssertNil(EnvironmentCheck.addHelper(nil, to: bare).ipv6OffApplied)
    }

    // MARK: - captive (spike Q1: not carried out, advice only)

    func testTheCaptiveProbeIsAdviceWhileWiFiIsOn() {
        expect("captive", with { $0.wifiOn = true }, .info, .envCaptiveProbe, advice: .envAdviceCaptive)
        absent("captive", with { $0.wifiOn = false })
        absent("captive", bare)
        XCTAssertTrue(Strings.text(.envCaptiveProbe, .zhHans).contains("captive.apple.com"))
        XCTAssertTrue(Strings.text(.envAdviceCaptive, .zhHans).contains("保护开启时关闭无线局域网"))
    }

    // MARK: - names (spike Q10)

    func testNamesThatLookLikeAPlaceOrAPerson() {
        expect("names", with { $0.namesPlaceOrPerson = 2 }, .attention, .envNamesTelling, advice: .envAdviceNames)
        expect("names", with { $0.namesPlaceOrPerson = 0 }, .good, .envNamesNeutral)
        absent("names", bare)
        XCTAssertTrue(Strings.text(.envNamesTelling, .zhHans).contains("网络位置、VPN 配置或代理自动配置地址里有像地名或人名的名字"))
    }

    private let places = NameLooks.places(zones: ["Asia/Tokyo", "Europe/Paris", "America/New_York", "America/North_Dakota/Center",
                                                  "Atlantic/Canary"])

    func testTheJudgeOfAName() {
        let hints = NameLooks.personHints(fullName: "Anna Lindqvist", shortName: "anna")
        func judge(_ name: String) -> NameLooks.Look { NameLooks.judge(name, places: places, personHints: hints) }
        // A place: a city of a zone, a place of the catalog (Chinese too), a country by name.
        XCTAssertEqual(judge("Tokyo Office"), .place)
        XCTAssertEqual(judge("new york lab"), .place)
        XCTAssertEqual(judge("上海家里"), .place)
        XCTAssertEqual(judge("Germany VPN"), .place)
        XCTAssertEqual(judge("德国线路"), .place)
        // A person: a possessive, or a part of the account's names.
        XCTAssertEqual(judge("Bob's Printer"), .person)
        XCTAssertEqual(judge("Bob’s Printer"), .person)
        XCTAssertEqual(judge("小王的打印机"), .person)
        XCTAssertEqual(judge("lindqvist-vpn"), .person)
        XCTAssertEqual(judge("ANNA home"), .person)
        // Neither: whole words only, and the generic words some zones are named after.
        XCTAssertEqual(judge("Automatic"), .neutral)
        XCTAssertEqual(judge("Parisian Café"), .neutral)
        XCTAssertEqual(judge("Media Center"), .neutral)
        XCTAssertEqual(judge("Canary build"), .neutral)
        XCTAssertEqual(judge("Office VPN"), .neutral)
        XCTAssertEqual(judge(""), .neutral)
    }

    func testPersonHintsAreTheNamesPartsOfThreeCharactersOrMore() {
        XCTAssertEqual(NameLooks.personHints(fullName: "Li Bo", shortName: "lb"), [])
        XCTAssertEqual(NameLooks.personHints(fullName: "Anna-Maria O'Neil", shortName: "amo"), ["anna", "maria", "neil", "amo"])
        XCTAssertEqual(NameLooks.personHints(fullName: "王宇昂", shortName: nil), ["王宇昂"])
        XCTAssertEqual(NameLooks.personHints(fullName: nil, shortName: nil), [])
        XCTAssertEqual(NameLooks.count(["Tokyo", "Office", "Anna's"], places: places, personHints: []), 2)
    }

    // MARK: - printers (spike Q11)

    func testPrinters() {
        expect("printers", with { $0.printers = 2; $0.printersPlaceOrPerson = 1 }, .attention, .envPrintersTelling, advice: .envAdvicePrinters)
        expect("printers", with { $0.printers = 1; $0.printersPlaceOrPerson = 0 }, .info, .envPrintersReadable, advice: .envAdvicePrinters)
        expect("printers", with { $0.printers = 1 }, .info, .envPrintersReadable, advice: .envAdvicePrinters)
        absent("printers", with { $0.printers = 0; $0.printersPlaceOrPerson = 0 })
        absent("printers", bare)
        XCTAssertTrue(Strings.text(.envPrintersReadable, .zhHans).contains("任何 App 都能读到打印机的名字和位置说明"))
    }

    // MARK: - userRoots (spike Q12)

    func testRootCertificatesTheUserAdded() {
        expect("userRoots", with { $0.userAddedRoots = 1 }, .attention, .envUserRoots, advice: .envAdviceUserRoots)
        absent("userRoots", with { $0.userAddedRoots = 0 })
        absent("userRoots", bare)
        XCTAssertTrue(Strings.text(.envUserRoots, .zhHans).contains("它能看到经过它的加密流量，也可能透露公司或地区"))
    }

    // MARK: - bonjour (spike Q13)

    func testBonjourIsAdvice() {
        expect("bonjour", with { $0.bonjourBrowsable = true }, .info, .envBonjour, advice: .envAdviceBonjour)
        absent("bonjour", with { $0.bonjourBrowsable = false })
        absent("bonjour", bare)
        XCTAssertTrue(Strings.text(.envBonjour, .zhHans).contains("Bonjour"))
        XCTAssertTrue(Strings.text(.envAdviceBonjour, .zhHans).contains("本地网络"))
    }

    func testEachProtectedAppsInfoSaysSoToo() throws {
        for language in [Language.en, .zhHans] {
            let made = try XCTUnwrap(WindowSamples.content("configured", page: .apps, language: language))
            let listed = made.sections.first { $0.id == "apps.protected" }?.rows ?? []
            var seen = 0
            for case .app(let app) in listed {
                XCTAssertTrue(app.info?.hasSuffix(Strings.text(.appsBonjourInfo, language)) == true, "\(language) \(app.id)")
                seen += 1
            }
            XCTAssertGreaterThan(seen, 0)
        }
        XCTAssertTrue(Strings.text(.appsBonjourInfo, .zhHans).contains("Bonjour"))
    }

    // MARK: - browserCountry (spec §2.5 c)

    func testTheCountryABrowserRemembers() {
        expect("browserCountry", with { $0.chromeCountry = "JP" }, .good, .envBrowserCountrySame)
        expect("browserCountry", with { $0.chromeCountry = "jp"; $0.firefoxSearchRegion = "JP" }, .good, .envBrowserCountrySame)
        expect("browserCountry", with { $0.chromeCountry = "US" }, .attention, .envBrowserCountryOther, advice: .envAdviceBrowserCountry)
        expect("browserCountry", with { $0.chromeCountry = "JP"; $0.firefoxSearchRegion = "US" }, .attention, .envBrowserCountryOther,
               advice: .envAdviceBrowserCountry)
        expect("browserCountry", with { $0.firefoxSearchRegion = "DE" }, .attention, .envBrowserCountryOther, advice: .envAdviceBrowserCountry)
        expect("browserCountry", with { $0.chromeCountry = "US" }, exit: nil, .info, .envBrowserCountryNoExit, advice: .envAdviceBrowserCountry)
        // Nothing remembered, or nothing that is a country code.
        absent("browserCountry", with { $0.chromeCountry = "" })
        absent("browserCountry", with { $0.chromeCountry = "xyz"; $0.firefoxSearchRegion = "1" })
        absent("browserCountry", bare)
        XCTAssertTrue(Strings.text(.ltBrowserCountrySame, .zhHans).contains("与 VPN 出口一致"))
        XCTAssertTrue(Strings.text(.ltBrowserCountryOther, .zhHans).contains("浏览器记着另一个国家"))
    }

    func testWhatChromeAndFirefoxRemember() throws {
        let state = Array(#"{"variations_permanent_consistency_country":["139.0.1","us"],"variations_country":"de","x":1}"#.utf8)
        let values = try XCTUnwrap(BrowserPrefs.chromeCountry(localState: state))
        XCTAssertEqual(BrowserPrefs.rememberedCountry(values), "DE", "variations_country first")
        let older = Array(#"{"variations_permanent_consistency_country":["139.0.1","us"]}"#.utf8)
        XCTAssertEqual(BrowserPrefs.rememberedCountry(try XCTUnwrap(BrowserPrefs.chromeCountry(localState: older))), "US")
        XCTAssertNil(BrowserPrefs.rememberedCountry([:]))

        let prefs = """
            // Mozilla User Preferences
            user_pref("browser.search.region", "US");
            user_pref("browser.search.regionX", "FR");
            """
        XCTAssertEqual(BrowserPrefs.firefoxSearchRegion(prefsJS: Array(prefs.utf8)), "US")
        XCTAssertNil(BrowserPrefs.firefoxSearchRegion(prefsJS: Array(#"user_pref("browser.search.order.1", "x");"#.utf8)))
        XCTAssertNil(BrowserPrefs.firefoxSearchRegion(prefsJS: Array(#"user_pref("browser.search.region", "USA");"#.utf8)))
        XCTAssertNil(BrowserPrefs.firefoxSearchRegion(prefsJS: Array(repeating: UInt8(ascii: " "), count: BrowserPrefs.maxPrefsBytes + 1)))
    }

    // MARK: - Texts changed (routerMAC, wifiCountry)

    func testTheRouterAddressSaysWhatCanBeDone() {
        XCTAssertTrue(Strings.text(.envRouterMACReadable, .zhHans).contains("任何 App 都能读到路由器的硬件地址，它可能被公开的无线局域网定位库查到"))
        XCTAssertTrue(Strings.text(.envAdviceRouterMAC, .zhHans).contains("改不了；办法是网络结构上的：前面再加一台旅行路由器，或把 VPN 放在路由器上。"))
        XCTAssertTrue(Strings.text(.envAdviceRouterMAC, .en).contains("travel router"))
    }

    func testTheWiFiCountrysAdviceNamesTheWiFiFix() {
        let zh = Strings.text(.envAdviceWiFiCountry, .zhHans)
        XCTAssertTrue(zh.contains("改不了：开启“保护开启时关闭无线局域网”（需要有线网络）"))
        XCTAssertTrue(zh.contains("只能在你的 Mac 上确认"))
        XCTAssertTrue(Strings.text(.envAdviceWiFiCountry, .en).contains("wired"))
    }

    // MARK: - What ZoneCloak can't hide (the window's own lines)

    func testTheCannotHideListNamesWhatNoFixCovers() throws {
        var ui = WindowUIState()
        ui.page = .check
        let content = WindowModel.build(try XCTUnwrap(S.sample("configured")).input, ui: ui)
        let section = try XCTUnwrap(content.sections.first { $0.id == "check.cannothide" })
        guard case .summary(let item)? = section.rows.first else { return XCTFail("no folded row") }
        let ids = item.rows.compactMap { row -> String? in
            if case .check(let line) = row { return line.id }
            return nil
        }
        XCTAssertEqual(Array(ids.suffix(3)), ["check.cannothide.captiveProbe", "check.cannothide.wifiCountry", "check.cannothide.systemTraits"])
        XCTAssertTrue(Strings.text(.chSystemTraits, .zhHans).contains("输入法"))
        XCTAssertTrue(Strings.text(.chSystemTraits, .en).contains("crash reports"))
    }

    // MARK: - No values

    func testNoTextHoldsAValueAndEveryOneIsInBothLanguages() {
        let keys: [StringKey] = [.envRADNSReadable, .envRADNSOff, .envAdviceRADNS, .envCaptiveProbe, .envAdviceCaptive, .envNamesTelling,
                                 .envNamesNeutral, .envAdviceNames, .envPrintersTelling, .envPrintersReadable, .envAdvicePrinters,
                                 .envUserRoots, .envAdviceUserRoots, .envBonjour, .envAdviceBonjour, .envBrowserCountrySame,
                                 .envBrowserCountryOther, .envBrowserCountryNoExit, .envAdviceBrowserCountry, .appsBonjourInfo,
                                 .chCaptiveProbe, .chWiFiCountry, .chSystemTraits]
        for key in keys {
            let zh = Strings.text(key, .zhHans)
            let en = Strings.text(key, .en)
            XCTAssertFalse(zh.isEmpty || en.isEmpty, "\(key)")
            XCTAssertNotEqual(zh, en, "\(key)")
            XCTAssertFalse(zh.contains("Wi-Fi") || zh.contains("Wi‑Fi"), "\(key): the Chinese texts say 无线局域网")
            XCTAssertFalse(zh.contains("'"), "\(key): Chinese quotes")
        }
        var facts = S.environmentFound
        facts.chromeCountry = "US"
        facts.firefoxSearchRegion = "DE"
        for language in [Language.en, .zhHans] {
            for line in EnvironmentCheck.assess(facts, target: "Asia/Tokyo", exitCountry: "JP", language: language) {
                XCTAssertFalse((line.text + (line.advice ?? "")).contains(" US"), line.id)
                XCTAssertFalse((line.text + (line.advice ?? "")).contains("DE"), line.id)
            }
        }
    }
}

import XCTest
@testable import ZCCore

/// The window's row for "System DNS follows the VPN" (0.4.4): off, waiting for the VPN, in effect,
/// put back because the VPN dropped, or impossible on this Mac; turning it on and off, each with an
/// administrator; and what the Check page says while it is in effect.
final class DNSFollowWindowTests: XCTestCase {
    private typealias S = WindowSamples
    private let dns = FixID.systemDNSFollowsVPN
    private let rowID = "overview.fixes.systemDNSFollowsVPN"

    private func input(_ status: FixStatus?, dropped: Bool = false, knows: Bool = true, language: Language = .en) -> WindowInput03 {
        var fixes = S.usualFixes
        fixes[dns] = status
        var made = S.input(S.helper(fixes: fixes))
        made.dnsFollowDropped = dropped
        made.helperKnowsDNSFollow = knows
        made.language = language
        return made
    }

    private func t(_ key: StringKey, _ language: Language = .en) -> String { Strings.text(key, language) }

    private func summary(_ input: WindowInput03) -> SummaryItem? {
        var ui = WindowUIState()
        ui.page = .overview
        let content = WindowModel.build(input, ui: ui)
        guard let section = content.sections.first(where: { $0.id == "overview.fixes" }),
              case .summary(let item)? = section.rows.first else { return nil }
        return item
    }

    private func row(_ input: WindowInput03) -> CheckLine? {
        summary(input)?.rows.compactMap { row -> CheckLine? in
            if case .check(let line) = row, line.id == rowID { return line }
            return nil
        }.first
    }

    func testTheRowIsOffWhenTheHelperDoesNotReportTheFix() throws {
        let line = try XCTUnwrap(row(input(nil)))
        XCTAssertEqual(line.mark, .skipped)
        XCTAssertEqual(line.markText, t(.fsDNSOff))
        XCTAssertEqual(line.text, t(.fxDNSFollow))
        XCTAssertEqual(line.detail, t(.fnDNSFollowOff))
        XCTAssertEqual(line.action?.id, rowID + ".apply")
        XCTAssertEqual(line.action?.title, t(.btnTurnOnFix))
        XCTAssertEqual(line.action?.action, .applyFix(dns))
        XCTAssertEqual(line.action?.enabled, true)
        // Listed after ipconfig's verbose mode, as the order of the fixes says.
        let ids = summary(input(nil))?.rows.compactMap { row -> String? in
            if case .check(let line) = row { return line.id }
            return nil
        } ?? []
        let index = try XCTUnwrap(ids.firstIndex(of: rowID))
        XCTAssertEqual(ids[index - 1], "overview.fixes.ipconfigVerboseOff")
        // No helper, no row.
        var none = S.input(nil, installed: false)
        none.helperKnowsDNSFollow = true
        XCTAssertNil(row(none))
    }

    func testNoRowWhenTheHelperIsTooOldForTheFix() {
        XCTAssertNil(row(input(nil, knows: false)))
        // A helper that reports it knows it, whatever the agent thought.
        XCTAssertNotNil(row(input(.pending, knows: false)))
    }

    func testEachStateOfTheRowSaysWhatItIs() throws {
        let waiting = try XCTUnwrap(row(input(.pending)))
        XCTAssertEqual(waiting.mark, .todo)
        XCTAssertEqual(waiting.markText, t(.fsDNSWaiting))
        XCTAssertEqual(waiting.detail, t(.fpDNSFollow))
        let restored = try XCTUnwrap(row(input(.pending, dropped: true)))
        XCTAssertEqual(restored.mark, .todo)
        XCTAssertEqual(restored.markText, t(.fsDNSRestored))
        XCTAssertEqual(restored.detail, t(.fnDNSFollowRestored))
        let inEffect = try XCTUnwrap(row(input(.applied)))
        XCTAssertEqual(inEffect.mark, .done)
        XCTAssertEqual(inEffect.markText, t(.fsDNSInEffect))
        XCTAssertEqual(inEffect.detail, t(.fdDNSFollow))
        let cannot = try XCTUnwrap(row(input(.cannotOnThisMac)))
        XCTAssertEqual(cannot.mark, .attention)
        XCTAssertEqual(cannot.markText, t(.fsCannot))
        XCTAssertEqual(cannot.detail, t(.fhDNSFollow))
        for line in [waiting, restored, inEffect, cannot] {
            XCTAssertEqual(line.action?.id, rowID + ".unapply")
            XCTAssertEqual(line.action?.title, t(.btnTurnOffFix))
            XCTAssertEqual(line.action?.action, .unapplyFix(dns))
        }
        // While a request is out, the button waits.
        var ui = WindowUIState()
        ui.awaitingAdministrator = true
        let content = WindowModel.build(input(.applied), ui: ui)
        XCTAssertEqual(content.controls.first { $0.id == rowID + ".unapply" }?.enabled, false)
    }

    func testTheOtherFixesRowsAreAsBefore() throws {
        let before = try XCTUnwrap(summary(S.input(S.helper())))
        let lines = before.rows.compactMap { row -> CheckLine? in
            if case .check(let line) = row, line.id != rowID, line.id != "overview.fixes.deviceRegionFollowsExit" { return line }
            return nil
        }
        XCTAssertEqual(lines.map(\.id), ["overview.fixes.locationServicesOff", "overview.fixes.cityKeysRemoved",
                                         "overview.fixes.genericComputerName", "overview.fixes.ipv6OffOnPhysical",
                                         "overview.fixes.regionFollowsExit", "overview.fixes.ipconfigVerboseOff",
                                         // 0.4.5 (`LAN045Tests`).
                                         "overview.fixes.localNetworkDetailsHidden", "overview.fixes.routerAddressQueriesBlocked",
                                         "overview.fixes.neutralTimeServer",
                                         // 0.4.6 (`Window046Tests`).
                                         "overview.fixes.tunnelOutsideBlocked", "overview.fixes.wifiOffWhileProtected"])
    }

    func testTurningOnKeepsEveryOtherWantedFix() {
        var ui = WindowUIState()
        let made = input(nil)
        let effects = WindowModel.reduce(&ui, .applyFix(dns), input: made)
        guard case .adminRequest(.applyFixes(let fixes))? = effects.first else { return XCTFail("\(effects)") }
        XCTAssertEqual(Set(fixes), Set(HelperFixes.defaultFixes + [dns]))
        XCTAssertTrue(WindowModel.needsAdministrator(.applyFix(dns)))
        XCTAssertFalse(WindowModel.expectsNoPassword(.applyFixes(fixes), input: made))
    }

    func testTurningOffSendsTheSetWithoutTheFixAndNeedsAPassword() {
        for status in [FixStatus.pending, .applied, .cannotOnThisMac] {
            var ui = WindowUIState()
            let made = input(status)
            let effects = WindowModel.reduce(&ui, .unapplyFix(dns), input: made)
            guard case .adminRequest(.applyFixes(let fixes))? = effects.first else { return XCTFail("\(effects)") }
            XCTAssertEqual(Set(fixes), Set(HelperFixes.defaultFixes), status.rawValue)
            XCTAssertFalse(WindowModel.expectsNoPassword(.applyFixes(fixes), input: made))
            XCTAssertEqual(HelperPolicy.classify(.applyFixes(fixes), record: HelperRecord(), wantedFixes: HelperFixes.defaultFixes + [dns]),
                           .administrator)
        }
        XCTAssertTrue(WindowModel.needsAdministrator(.unapplyFix(dns)))
        // Only an opt-in fix is turned off from here.
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .unapplyFix(.locationServicesOff), input: input(.applied)), [])
    }

    func testTurningOffSaysTheHelperIsTurningItOff() {
        var ui = WindowUIState()
        let effects = WindowModel.reduce(&ui, .unapplyFix(dns), input: input(.applied))
        let effect = try? XCTUnwrap(effects.first)
        XCTAssertTrue(ui.fixTurningOff)
        WindowModel.received(&ui, .done, for: effect!, language: .en)
        XCTAssertEqual(ui.message?.text, t(.msgFixTurnedOff))
        XCTAssertFalse(ui.fixTurningOff)
        // Turning one on still says it is being applied.
        var on = WindowUIState()
        let applied = WindowModel.reduce(&on, .applyFix(dns), input: input(nil))
        WindowModel.received(&on, .done, for: applied[0], language: .en)
        XCTAssertEqual(on.message?.text, t(.msgFixApplied))
    }

    func testAnOffOptInFixDoesNotCountInTheSummary() throws {
        let off = try XCTUnwrap(summary(input(nil)))
        let usual = try XCTUnwrap(summary(input(nil, knows: false)))
        XCTAssertEqual(off.value, usual.value, "the summary is as before")
        XCTAssertEqual(off.rows.count, usual.rows.count + 1, "the row is listed")
        // On, it counts: done when in effect, open when cannot.
        let on = try XCTUnwrap(summary(input(.applied)))
        XCTAssertNotEqual(on.value, usual.value)
        let cannot = try XCTUnwrap(summary(input(.cannotOnThisMac)))
        XCTAssertEqual(cannot.tone, .attention)
        XCTAssertTrue(cannot.expanded)
    }

    func testTheCannotHideSectionExplainsTheDHCPPacketOnlyWhileInEffect() {
        func lines(_ status: FixStatus?) -> [String] {
            var ui = WindowUIState()
            ui.page = .check
            let content = WindowModel.build(input(status), ui: ui)
            guard let section = content.sections.first(where: { $0.id == "check.cannothide" }),
                  case .summary(let item)? = section.rows.first else { return [] }
            return item.rows.compactMap { row -> String? in
                if case .check(let line) = row { return line.id }
                return nil
            }
        }
        XCTAssertTrue(lines(.applied).contains("check.cannothide.dhcpPacket"))
        for status in [nil, FixStatus.pending, .cannotOnThisMac] {
            XCTAssertFalse(lines(status).contains("check.cannothide.dhcpPacket"), "\(String(describing: status))")
        }
        XCTAssertEqual(lines(.applied).count, lines(.pending).count + 1)
        // The helper's wire is unchanged: no new case of what cannot be hidden.
        XCTAssertEqual(CannotHide.allCases.count, 7)
    }

    func testEveryNewStringHasBothLanguagesAndFullWidthChinesePunctuation() {
        let keys: [StringKey] = [.fxDNSFollow, .fsDNSOff, .fsDNSWaiting, .fsDNSInEffect, .fsDNSRestored, .fnDNSFollowOff, .fpDNSFollow,
                                 .fdDNSFollow, .fnDNSFollowRestored, .fhDNSFollow, .btnTurnOnFix, .btnTurnOffFix, .msgFixTurnedOff,
                                 .chDHCPPacket, .envAdviceDHCP]
        for key in keys {
            let zh = Strings.text(key, .zhHans)
            let en = Strings.text(key, .en)
            XCTAssertNotEqual(zh, key.rawValue)
            XCTAssertNotEqual(en, key.rawValue)
            XCTAssertNotEqual(zh, en, key.rawValue)
            XCTAssertNil(zh.range(of: #"[,;:()!?]"#, options: .regularExpression), "\(key.rawValue): \(zh)")
            for text in [zh, en] {
                XCTAssertNil(text.range(of: #"\d+\.\d+\.\d+\.\d+"#, options: .regularExpression), text)
                XCTAssertFalse(text.contains("Wi‑Fi") && text == zh, text)
            }
        }
        // House terms.
        XCTAssertTrue(Strings.text(.fdDNSFollow, .zhHans).contains("助手"))
        XCTAssertTrue(Strings.text(.fdDNSFollow, .en).contains("the helper"))
    }

    func testTheDHCPAdviceSaysWhereTheOptionIsAndCallsItByTheRowsName() {
        let en = Strings.text(.envAdviceDHCP, .en)
        let zh = Strings.text(.envAdviceDHCP, .zhHans)
        XCTAssertTrue(en.contains(Strings.text(.fxDNSFollow, .en)), en)
        XCTAssertTrue(zh.contains(Strings.text(.fxDNSFollow, .zhHans)), zh)
        XCTAssertTrue(en.contains(Strings.text(.fixesTitle, .en)), en)
        XCTAssertTrue(zh.contains(Strings.text(.fixesTitle, .zhHans)), zh)
        XCTAssertEqual(Strings.text(.fxDNSFollow, .en), "System DNS follows the VPN")
        XCTAssertEqual(Strings.text(.fxDNSFollow, .zhHans), "系统 DNS 跟随 VPN")
    }

    func testTheSamplesShowEachStateOfTheRow() throws {
        for name in ["dnsFollowWaiting", "dnsFollowInEffect", "dnsFollowRestored"] {
            XCTAssertTrue(S.names.contains(name), name)
            XCTAssertNotNil(S.sample(name), name)
        }
        XCTAssertEqual(try XCTUnwrap(row(try XCTUnwrap(S.sample("dnsFollowWaiting")).input)).markText, t(.fsDNSWaiting))
        XCTAssertEqual(try XCTUnwrap(row(try XCTUnwrap(S.sample("dnsFollowInEffect")).input)).markText, t(.fsDNSInEffect))
        XCTAssertEqual(try XCTUnwrap(row(try XCTUnwrap(S.sample("dnsFollowRestored")).input)).markText, t(.fsDNSRestored))
    }
}

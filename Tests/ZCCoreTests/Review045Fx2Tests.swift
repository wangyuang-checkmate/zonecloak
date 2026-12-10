import Foundation
import XCTest
@testable import ZCCore

/// 0.4.5's first review, fixed: the offer of the new fixes and a fix turned off from its row
/// (WINDOW-1), the probe of what 0.4.4's agent decodes (COMPAT-3), the router block while pf's
/// main ruleset no longer reaches com.apple/* (SAFETY-6) and what the router block says it costs
/// (SAFETY-7).
final class Review045Fx2Tests: XCTestCase {
    private typealias S = WindowSamples
    private let t0: Timestamp = 1_800_000_000

    private func input(_ fixes: [FixID: FixStatus], declined: Bool = false) -> WindowInput03 {
        var made = S.input(S.helper(fixes: fixes))
        made.newFixesDeclined = declined
        return made
    }

    private func offer(_ input: WindowInput03) -> NoteItem? {
        var ui = WindowUIState()
        ui.page = .overview
        for section in WindowModel.build(input, ui: ui).sections {
            for case .note(let note) in section.rows where note.id == "overview.todo.newFixes" { return note }
        }
        return nil
    }

    // MARK: WINDOW-1

    /// A fresh install has the router block and the time server on. Turned off from its row, the
    /// fix is gone from the status, which the window cannot tell from one never turned on: the
    /// turning off puts the offer away, so it never offers back what the user turned off.
    func testTurningARecommendedFixOffFromItsRowPutsTheOfferAway() throws {
        for fix in [FixID.routerAddressQueriesBlocked, .neutralTimeServer] {
            var ui = WindowUIState()
            let effects = WindowModel.reduce(&ui, .unapplyFix(fix), input: input(S.usualFixes))
            guard case .adminRequest(.applyFixes(let wanted))? = effects.first else { return XCTFail("a request for \(fix)") }
            XCTAssertFalse(wanted.contains(fix))
            XCTAssertEqual(Array(effects.dropFirst()), [.declineNewFixes], "\(fix)")
            // Once put away, not put away again.
            ui = WindowUIState()
            XCTAssertEqual(WindowModel.reduce(&ui, .unapplyFix(fix), input: input(S.usualFixes, declined: true)).count, 1)
            // The agent keeps it (AgentService.declineNewFixes): the to-do does not come back.
            var after = S.usualFixes
            after[fix] = nil
            XCTAssertNil(offer(input(after, declined: true)))
        }
        // While the administrator is still being asked, nothing is sent and nothing is put away.
        var busy = WindowUIState()
        busy.awaitingAdministrator = true
        XCTAssertEqual(WindowModel.reduce(&busy, .unapplyFix(.routerAddressQueriesBlocked), input: input(S.usualFixes)), [])
        // The opt-in lease pin is never offered: turning it off puts nothing away.
        var on = S.usualFixes
        on[.localNetworkDetailsHidden] = .applied
        var ui = WindowUIState()
        let effects = WindowModel.reduce(&ui, .unapplyFix(.localNetworkDetailsHidden), input: input(on))
        XCTAssertEqual(effects.count, 1)
        XCTAssertFalse(effects.contains(.declineNewFixes))
        // A fix of 0.4.4 turned off from its row (the system DNS) is no answer to the offer either.
        var dns = S.usualFixes
        dns[.systemDNSFollowsVPN] = .applied
        ui = WindowUIState()
        XCTAssertFalse(WindowModel.reduce(&ui, .unapplyFix(.systemDNSFollowsVPN), input: input(dns)).contains(.declineNewFixes))
    }

    /// The offer's one click turns on the recommended fixes that are on by default; the opt-in
    /// lease pin stays a row of its own, turned on deliberately. Its rows stay.
    func testTheOfferNeverTurnsOnTheOptInLeasePin() throws {
        let updated = input([.locationServicesOff: .applied, .cityKeysRemoved: .applied, .ipconfigVerboseOff: .applied])
        let note = try XCTUnwrap(offer(updated))
        var ui = WindowUIState()
        guard case .adminRequest(.applyFixes(let fixes))? = WindowModel.reduce(&ui, .applyRecommendedFixes, input: updated).first else {
            return XCTFail("one request")
        }
        XCTAssertEqual(Set(fixes), [.locationServicesOff, .cityKeysRemoved, .ipconfigVerboseOff, .routerAddressQueriesBlocked,
                                    .neutralTimeServer])
        XCTAssertFalse(fixes.contains(.localNetworkDetailsHidden))
        // What it says it turns on is what it turns on.
        XCTAssertEqual(note.text, Strings.text(.todoNewFixesText, .en))
        for language in [Language.en, .zhHans] {
            let text = Strings.text(.todoNewFixesText, language)
            XCTAssertFalse(text.contains(Strings.text(.fxLeasePin, language).lowercased()), "\(language)")
        }
        XCTAssertFalse(Strings.text(.todoNewFixesText, .en).lowercased().contains("hands out"))
        XCTAssertFalse(Strings.text(.todoNewFixesText, .zhHans).contains("下发"))
        // The lease pin keeps its row, and HelperFixes.recommendedNew still names it.
        XCTAssertTrue(HelperFixes.recommendedNew.contains(.localNetworkDetailsHidden))
        var made = UIStateRows(input: updated)
        XCTAssertEqual(made.row("overview.fixes.localNetworkDetailsHidden")?.action?.action, .applyFix(.localNetworkDetailsHidden))
        // Only the lease pin off: nothing to offer.
        var all = S.usualFixes
        all[.localNetworkDetailsHidden] = nil
        XCTAssertNil(offer(input(all)))
        made = UIStateRows(input: input(all))
        XCTAssertNotNil(made.row("overview.fixes.localNetworkDetailsHidden"))
    }

    // MARK: COMPAT-3

    /// 0.4.4's agent knows exactly the fixes of 0.4.4 and before: a status naming any later one is
    /// refused, and what the helper sends a 0.4.4 agent is read.
    func testTheDecodes044ProbeAcceptsExactly044sFixes() throws {
        for fix in FixID.allCases {
            let status = S.helper(fixes: [.locationServicesOff: .applied].merging([fix: .pending]) { $1 })
            let decodes = HelperStatus.decodes044(try JSONEncoder().encode(status))
            XCTAssertEqual(decodes, FixVersions.firstVersion(fix) <= (0, 4, 4), "\(fix)")
        }
        XCTAssertFalse(HelperStatus.decodes044(try JSONEncoder().encode(S.helper())), "the usual fixes name the LAN fixes")
        let sent = FixVersions.status(S.helper(), routerAnswers: true, agentVersion: "0.4.4", forAgent: true)
        XCTAssertTrue(HelperStatus.decodes044(try JSONEncoder().encode(sent)))
    }

    // MARK: SAFETY-6

    /// Applied, and then another tool reloads pf's main ruleset without `anchor "com.apple/*"`:
    /// our anchor still holds its rules, but nothing evaluates them. Not in effect: pending, and
    /// after `failuresBeforeCannot` such looks, not possible on this Mac.
    func testTheBlockIsNotInEffectWhileTheMainRulesetMissesTheAnchor() {
        let entry = RouterBlockEntry(token: "1234567890", interfaces: ["en0"], at: t0)
        let missed = RouterBlockReading(pfEnabled: true, anchorInterfaces: ["en0"], tokens: ["1234567890"], mainReachesAnchor: false)
        let decision = RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: missed, entry: entry, laterVersion: false,
                                          holding: false)
        XCTAssertEqual(decision, .wait(.mainRulesMissAnchor))
        XCTAssertNotEqual(decision, .inEffect)
        XCTAssertEqual(RouterBlock.status(decision, wanted: true, failures: 0), .pending)
        XCTAssertEqual(RouterBlock.status(decision, wanted: true, failures: RouterBlock.failuresBeforeCannot), .cannotOnThisMac)
        XCTAssertEqual(RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: missed, entry: entry, laterVersion: false,
                                          holding: true), .wait(.holding))
        // Before anything is applied: loading rules nobody evaluates is not applying them.
        let fresh = RouterBlockReading(pfEnabled: false, anchorInterfaces: [], tokens: [], mainReachesAnchor: false)
        XCTAssertEqual(RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: fresh, entry: nil, laterVersion: false, holding: false),
                       .wait(.mainRulesMissAnchor))
        // Not wanted: taken back all the same.
        XCTAssertEqual(RouterBlock.decide(wanted: false, interfaces: ["en0"], reading: missed, entry: entry, laterVersion: false,
                                          holding: false), .restore)
        // The main ruleset reaches it again (or it could not be read, as before): in effect, and
        // said so whatever failed meanwhile.
        for reaches in [true, nil] as [Bool?] {
            let back = RouterBlockReading(pfEnabled: true, anchorInterfaces: ["en0"], tokens: ["1234567890"], mainReachesAnchor: reaches)
            let effect = RouterBlock.decide(wanted: true, interfaces: ["en0"], reading: back, entry: entry, laterVersion: false, holding: false)
            XCTAssertEqual(effect, .inEffect)
            XCTAssertEqual(RouterBlock.status(effect, wanted: true, failures: RouterBlock.failuresBeforeCannot + 1), .applied)
        }
        XCTAssertEqual("\(RouterBlockDecision.wait(.mainRulesMissAnchor))", "wait (mainRulesMissAnchor)")
    }

    // MARK: SAFETY-7

    /// SSDP stays blocked (it is how an app finds the router's UPnP control point), and the row
    /// says what that costs: UPnP discovery of TVs, speakers, media servers and some printers.
    func testTheRouterBlockSaysUPnPDiscoveryStops() {
        XCTAssertTrue(RouterBlock.ports.contains(1900))
        for key in [StringKey.fdRouterBlock, .fnRouterBlockOff] {
            let en = Strings.text(key, .en)
            for word in ["UPnP", "TVs", "speakers", "media servers", "printers"] { XCTAssertTrue(en.contains(word), "\(key) en: \(word)") }
            let zh = Strings.text(key, .zhHans)
            for word in ["UPnP", "电视", "音箱", "媒体服务器", "打印机"] { XCTAssertTrue(zh.contains(word), "\(key) zh: \(word)") }
        }
    }
}

/// The Privacy Fixes summary's rows of an overview, by id.
private struct UIStateRows {
    let lines: [CheckLine]

    init(input: WindowInput03) {
        var ui = WindowUIState()
        ui.page = .overview
        let content = WindowModel.build(input, ui: ui)
        guard let section = content.sections.first(where: { $0.id == "overview.fixes" }),
              case .summary(let item)? = section.rows.first else {
            lines = []
            return
        }
        lines = item.rows.compactMap { row -> CheckLine? in
            if case .check(let line) = row { return line }
            return nil
        }
    }

    func row(_ id: String) -> CheckLine? { lines.first { $0.id == id } }
}

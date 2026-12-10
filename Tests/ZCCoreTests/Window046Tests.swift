import Foundation
import XCTest
@testable import ZCCore

/// 0.4.6: what the helper tells the window about the tunnel guard and Wi‑Fi (only an agent that
/// reads it gets it), and their rows in Privacy Fixes: the cost while off, what each waits for, the
/// captive-login pause, and the Wi‑Fi row that cannot be turned on without a wired network.
final class Window046Tests: XCTestCase {
    private typealias S = WindowSamples

    // MARK: The status

    private func status046() -> HelperStatus {
        var fixes = S.usualFixes
        fixes[.tunnelOutsideBlocked] = .pending
        fixes[.wifiOffWhileProtected] = .pending
        var status = S.helper(fixes: fixes)
        status.regionKext = .loaded
        status.tunnelGuard = .noNode
        status.wifiPower = .noWiredNetwork
        status.wiredNetwork = false
        return status
    }

    func testTheNewStatusFieldsRoundTripAndAreNot045s() throws {
        let status = status046()
        let data = try JSONEncoder().encode(status)
        XCTAssertEqual(try JSONDecoder().decode(HelperStatus.self, from: data), status)
        XCTAssertFalse(HelperStatus.decodes045(data))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["tunnelGuard"] as? String, "noNode")
        XCTAssertEqual(object["wifiPower"] as? String, "noWiredNetwork")
        XCTAssertEqual(object["wiredNetwork"] as? Bool, false)
        // Left out when there is nothing to say.
        let quiet = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(S.helper())) as? [String: Any])
        XCTAssertNil(quiet["tunnelGuard"])
        XCTAssertNil(quiet["wifiPower"])
        XCTAssertNil(quiet["wiredNetwork"])
        // A word outside the closed set: the status is unreadable, as every unknown word is.
        var text = String(decoding: data, as: UTF8.self)
        text = text.replacingOccurrences(of: "\"noNode\"", with: "\"elsewhere\"")
        XCTAssertThrowsError(try JSONDecoder().decode(HelperStatus.self, from: Data(text.utf8)))
        XCTAssertFalse("\(status)".contains("noNode"), "the description says words of its own")
    }

    func testOnlyAnAgentThatReadsThemGetsThem() throws {
        let status = status046()
        for version in [nil, "0.4.4", "0.4.5", "0.4.5-dev", "nonsense"] as [String?] {
            let sent = FixVersions.status(status, routerAnswers: nil, agentVersion: version, forAgent: true)
            XCTAssertNil(sent.tunnelGuard)
            XCTAssertNil(sent.wifiPower)
            XCTAssertNil(sent.wiredNetwork)
            XCTAssertNil(sent.fixes[.tunnelOutsideBlocked])
            XCTAssertTrue(HelperStatus.decodes045(try JSONEncoder().encode(sent)), "\(version ?? "none")")
        }
        let sent = FixVersions.status(status, routerAnswers: nil, agentVersion: "0.4.6-dev", forAgent: true)
        XCTAssertEqual(sent.tunnelGuard, .noNode)
        XCTAssertEqual(sent.wifiPower, .noWiredNetwork)
        XCTAssertEqual(sent.wiredNetwork, false)
        let admin = FixVersions.status(status, routerAnswers: nil, agentVersion: nil, forAgent: false)
        XCTAssertEqual(admin.tunnelGuard, .noNode)
        for field in [StatusField.tunnelGuard, .wifiPower, .wiredNetwork] {
            XCTAssertTrue(FixVersions.firstVersion(field) == (0, 4, 6))
        }
    }

    // MARK: The rows

    private func rows(_ input: WindowInput03) -> [WindowRow] {
        var ui = WindowUIState()
        ui.page = .overview
        guard let section = WindowModel.build(input, ui: ui).sections.first(where: { $0.id == "overview.fixes" }),
              case .summary(let item)? = section.rows.first else { return [] }
        return item.rows
    }

    private func line(_ input: WindowInput03, _ fix: FixID) -> CheckLine? {
        for case .check(let line) in rows(input) where line.id == "overview.fixes.\(fix.rawValue)" { return line }
        return nil
    }

    private func pauseButton(_ input: WindowInput03) -> ActionItem? {
        for case .actions(let id, let items) in rows(input) where id == "overview.fixes.tunnelOutsideBlocked.pause" { return items.first }
        return nil
    }

    private func input(_ extra: [FixID: FixStatus], helperVersion: String? = nil, client: ClientObservation? = S.client(),
                       change: (inout HelperStatus) -> Void = { _ in }) -> WindowInput03 {
        var fixes = S.usualFixes
        for (fix, status) in extra { fixes[fix] = status }
        var helper = S.helper(fixes: fixes)
        change(&helper)
        var made = S.input(helper, client: client)
        made.helperVersion = helperVersion
        return made
    }

    private func summaryValue(_ input: WindowInput03) -> String? {
        var ui = WindowUIState()
        ui.page = .overview
        guard let section = WindowModel.build(input, ui: ui).sections.first(where: { $0.id == "overview.fixes" }),
              case .summary(let item)? = section.rows.first else { return nil }
        return item.value
    }

    private func en(_ key: StringKey) -> String { Strings.text(key, .en) }

    func testBothRowsOfferTurnOnWithTheirCost() throws {
        let made = input([:]) { $0.wiredNetwork = true }
        let guardLine = try XCTUnwrap(line(made, .tunnelOutsideBlocked))
        XCTAssertEqual(guardLine.mark, .skipped)
        XCTAssertEqual(guardLine.text, en(.fxTunnelGuard))
        XCTAssertEqual(guardLine.detail, en(.fnTunnelGuardOff))
        XCTAssertEqual(guardLine.action?.action, .applyFix(.tunnelOutsideBlocked))
        XCTAssertEqual(guardLine.action?.enabled, true)
        let wifi = try XCTUnwrap(line(made, .wifiOffWhileProtected))
        XCTAssertEqual(wifi.detail, en(.fnWiFiOffOff))
        XCTAssertEqual(wifi.action?.action, .applyFix(.wifiOffWhileProtected))
        XCTAssertEqual(wifi.action?.enabled, true)
        XCTAssertNil(pauseButton(made), "nothing to pause while off")
        // Opt-in and off: not counted as work left (the count is the one without their rows).
        XCTAssertEqual(summaryValue(made), summaryValue(input([:], helperVersion: "0.4.5")))
        // The browser policy has no row here (workstream B's).
        XCTAssertNil(line(made, .browserWebRTCPolicy))
        // A helper too old for them: no rows, nothing sent.
        let old = input([:], helperVersion: "0.4.5")
        XCTAssertNil(line(old, .tunnelOutsideBlocked))
        XCTAssertNil(line(old, .wifiOffWhileProtected))
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .applyFix(.tunnelOutsideBlocked), input: old), [])
    }

    func testTheWiFiRowCannotBeTurnedOnWithoutAWiredNetwork() throws {
        let unwired = input([:]) { $0.wiredNetwork = false }
        let wifi = try XCTUnwrap(line(unwired, .wifiOffWhileProtected))
        XCTAssertEqual(wifi.action?.enabled, false)
        XCTAssertEqual(wifi.detail, en(.fnWiFiOffOff) + "\n" + en(.fwWiFiNoWired))
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .applyFix(.wifiOffWhileProtected), input: unwired), [], "the helper would refuse it anyway")
        // Not known (an older status, or not read yet): offered; the helper checks again.
        let unknown = input([:])
        XCTAssertEqual(line(unknown, .wifiOffWhileProtected)?.action?.enabled, true)
        ui = WindowUIState()
        guard case .adminRequest(.applyFixes(let fixes))? = WindowModel.reduce(&ui, .applyFix(.wifiOffWhileProtected), input: unknown).first else {
            return XCTFail("a request")
        }
        XCTAssertTrue(fixes.contains(.wifiOffWhileProtected) && fixes.contains(.locationServicesOff))
    }

    func testEachRowSaysWhatItWaitsFor() throws {
        let guardWaits: [(TunnelGuardWait?, StringKey)] = [
            (nil, .fpTunnelGuard), (.noTunnel, .fpTunnelGuard), (.noNode, .fwTunnelNoNode), (.dnsOnPhysical, .fwTunnelDNSOnPhysical),
            (.mainRulesMissAnchor, .fwTunnelMainRules), (.paused, .fwTunnelPaused), (.probation, .fwTunnelConfirming),
            (.unreadable, .fpTunnelGuard), (.noInterface, .fpTunnelGuard), (.laterVersion, .fpTunnelGuard),
            (.agentCannotConfirm, .fpTunnelGuard),
        ]
        for (wait, key) in guardWaits {
            let made = input([.tunnelOutsideBlocked: .pending]) { $0.tunnelGuard = wait }
            let row = try XCTUnwrap(line(made, .tunnelOutsideBlocked))
            XCTAssertEqual(row.mark, .todo, "\(String(describing: wait))")
            XCTAssertEqual(row.detail, en(key), "\(String(describing: wait))")
            XCTAssertEqual(row.action?.action, .unapplyFix(.tunnelOutsideBlocked))
        }
        // Mullvad's lockdown replaced pf's main rules: said so by name.
        let mullvad = ClientObservation(running: ["mullvad-daemon"], status: .noInterface,
                                        daemonVPN: DaemonVPNObservation(clientID: "mullvad", daemonRunning: true, reading: .unreadable))
        let locked = input([.tunnelOutsideBlocked: .cannotOnThisMac], client: mullvad) { $0.tunnelGuard = .mainRulesMissAnchor }
        XCTAssertEqual(line(locked, .tunnelOutsideBlocked)?.detail, en(.fwTunnelMullvad))
        XCTAssertEqual(line(locked, .tunnelOutsideBlocked)?.mark, .attention)
        // Held after its confirmations failed: can't on this Mac.
        let held = input([.tunnelOutsideBlocked: .cannotOnThisMac]) { $0.tunnelGuard = .holding }
        XCTAssertEqual(line(held, .tunnelOutsideBlocked)?.detail, en(.fhTunnelGuard))
        let applied = input([.tunnelOutsideBlocked: .applied])
        XCTAssertEqual(line(applied, .tunnelOutsideBlocked)?.detail, en(.fdTunnelGuard))
        XCTAssertEqual(line(applied, .tunnelOutsideBlocked)?.markText, en(.fsDNSInEffect))

        let wifiWaits: [(WiFiPowerWait?, StringKey)] = [
            (nil, .fpWiFiOff), (.protectionOff, .fpWiFiOff), (.noWiredNetwork, .fwWiFiNoWired), (.wiredLost, .fwWiFiWiredLost),
            (.noWiFi, .fwWiFiNone), (.unreadable, .fpWiFiOff), (.probation, .fpWiFiOff), (.laterVersion, .fpWiFiOff),
        ]
        for (wait, key) in wifiWaits {
            let made = input([.wifiOffWhileProtected: .pending]) { $0.wifiPower = wait }
            let row = try XCTUnwrap(line(made, .wifiOffWhileProtected))
            XCTAssertEqual(row.detail, en(key), "\(String(describing: wait))")
            XCTAssertEqual(row.action?.action, .unapplyFix(.wifiOffWhileProtected))
        }
        let wifiOff = input([.wifiOffWhileProtected: .applied])
        XCTAssertEqual(line(wifiOff, .wifiOffWhileProtected)?.detail, en(.fdWiFiOff))
        XCTAssertEqual(line(input([.wifiOffWhileProtected: .cannotOnThisMac]), .wifiOffWhileProtected)?.detail, en(.fhWiFiOff))
    }

    /// Review: the tunnel guard waits for protection to be on (it is taken back when protection is
    /// turned off), and the row says so.
    func testTheGuardSaysItWaitsForProtection() throws {
        let made = input([.tunnelOutsideBlocked: .pending]) { $0.tunnelGuard = .protectionOff }
        let row = try XCTUnwrap(line(made, .tunnelOutsideBlocked))
        XCTAssertEqual(row.mark, .todo)
        XCTAssertEqual(row.detail, en(.fwTunnelProtectionOff))
        XCTAssertNotEqual(Strings.text(.fwTunnelProtectionOff, .zhHans), en(.fwTunnelProtectionOff))
    }

    func testThePauseIsOfferedWhileInEffectAndEndedWhilePaused() throws {
        let applied = input([.tunnelOutsideBlocked: .applied])
        let pause = try XCTUnwrap(pauseButton(applied))
        XCTAssertEqual(pause.title, en(.btnPauseTunnelGuard))
        XCTAssertEqual(pause.action, .pauseTunnelGuard(minutes: TunnelGuard.pauseMinutes))
        XCTAssertTrue(pause.enabled)
        var ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, pause.action, input: applied), [.adminRequest(.pauseTunnelGuard(minutes: 5))])
        XCTAssertTrue(ui.awaitingAdministrator)
        XCTAssertFalse(ui.awaitingWithoutPassword)
        // Answered: said done, nothing else changes.
        WindowModel.received(&ui, .done, for: .adminRequest(.pauseTunnelGuard(minutes: 5)), language: .en)
        XCTAssertEqual(ui.message?.text, en(.msgDone))

        let paused = input([.tunnelOutsideBlocked: .pending]) { $0.tunnelGuard = .paused }
        let resume = try XCTUnwrap(pauseButton(paused))
        XCTAssertEqual(resume.title, en(.btnResumeTunnelGuard))
        XCTAssertEqual(resume.action, .pauseTunnelGuard(minutes: 0))
        // Waiting for anything else: nothing to pause.
        XCTAssertNil(pauseButton(input([.tunnelOutsideBlocked: .pending]) { $0.tunnelGuard = .noNode }))
        // A helper that does not know the request (a 0.4.6 fix on record, then rolled back to an
        // older helper cannot happen; a "-dev" helper before the request did): nothing is sent.
        ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .pauseTunnelGuard(minutes: 5), input: input([:], helperVersion: "0.4.5")), [])
        // Out of range: never sent.
        ui = WindowUIState()
        XCTAssertEqual(WindowModel.reduce(&ui, .pauseTunnelGuard(minutes: 60), input: applied), [])
    }

    func testTurningAFixOnOrOffKeepsTheOthersOfAllThree() throws {
        let made = input([.browserWebRTCPolicy: .applied, .tunnelOutsideBlocked: .pending])
        var ui = WindowUIState()
        guard case .adminRequest(.applyFixes(let on))? = WindowModel.reduce(&ui, .applyFix(.localNetworkDetailsHidden), input: made).first else {
            return XCTFail("a request")
        }
        XCTAssertTrue(on.contains(.browserWebRTCPolicy), "a fix without a row here is still not dropped")
        XCTAssertTrue(on.contains(.tunnelOutsideBlocked))
        ui = WindowUIState()
        guard case .adminRequest(.applyFixes(let off))? = WindowModel.reduce(&ui, .unapplyFix(.tunnelOutsideBlocked), input: made).first else {
            return XCTFail("a request")
        }
        XCTAssertFalse(off.contains(.tunnelOutsideBlocked))
        XCTAssertTrue(off.contains(.browserWebRTCPolicy))
        // The same set again: no password expected.
        XCTAssertTrue(WindowModel.expectsNoPassword(.applyFixes(Page.helperFixes.filter { made.protection.fixes[$0].map { $0 != .notWanted } == true }),
                                                    input: made))
    }

    func testEveryNewTextHasBothLanguagesAndNamesNothing() {
        // The WebRTC policy's texts are workstream B's (`Strings.names046`, BrowserPolicy046Tests).
        let keys: [StringKey] = [.fxTunnelGuard, .fxWiFiOff, .fnTunnelGuardOff, .fnWiFiOffOff,
                                 .fdTunnelGuard, .fdWiFiOff, .fhTunnelGuard, .fhWiFiOff, .fpTunnelGuard,
                                 .fwTunnelNoNode, .fwTunnelDNSOnPhysical, .fwTunnelMainRules, .fwTunnelMullvad, .fwTunnelPaused,
                                 .fwTunnelConfirming, .btnPauseTunnelGuard, .btnResumeTunnelGuard, .fpWiFiOff, .fwWiFiNoWired,
                                 .fwWiFiWiredLost, .fwWiFiNone]
        for key in keys {
            let pair = Strings.guard046(key)
            XCTAssertNotNil(pair, key.rawValue)
            XCTAssertNotEqual(pair?.zh, pair?.en)
            XCTAssertNotEqual(Strings.text(key, .en), key.rawValue)
            XCTAssertNotEqual(Strings.text(key, .zhHans), key.rawValue)
        }
        XCTAssertNil(Strings.guard046(.enabled))
        XCTAssertTrue(Strings.text(.fnTunnelGuardOff, .zhHans).contains("暂时放行 5 分钟"))
        XCTAssertEqual(Strings.text(.btnPauseTunnelGuard, .zhHans), "暂时放行 5 分钟")
    }
}

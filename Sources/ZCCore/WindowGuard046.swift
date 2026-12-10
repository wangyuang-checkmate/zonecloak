import Foundation

// The window's part of 0.4.6's helper-side fixes (workstream A): the rows of "Block traffic outside
// the tunnel" (`FixID.tunnelOutsideBlocked`, `TunnelGuard`) and "Turn off Wi‑Fi while protected"
// (`FixID.wifiOffWhileProtected`, `WiFiPower`) in Privacy Fixes.
//
// Both are opt-in: off, the row says what the fix costs and offers Turn On…; on, it says whether it
// is in effect or what it waits for, from the helper's own word (`HelperStatus.tunnelGuard`,
// `HelperStatus.wifiPower`), and offers Turn Off…. Each is turned on and off with an
// administrator, like the fixes of 0.4.5. Two things of their own:
//
// - the tunnel guard's captive-login pause: "Allow for 5 Minutes" while the guard is in effect,
//   "Block Again" while it is paused, both with an administrator (`AdminRequest.pauseTunnelGuard`);
// - the Wi‑Fi fix cannot be turned on while the helper says there is no wired network
//   (`HelperStatus.wiredNetwork` false): it would cut the Mac off, and the helper would refuse it.
//   Not known (an older helper, not read yet): offered, and the helper checks again.
//
// The browsers' WebRTC policy (`FixID.browserWebRTCPolicy`) is workstream B's row. It is among
// `Page.helperFixes` all the same, so that a request made from another row keeps it wanted.

extension Page {
    /// The tunnel guard's row, and its pause button while there is something to pause or end.
    func tunnelGuardRows() -> [WindowRow] {
        let fix = FixID.tunnelOutsideBlocked
        let id = "overview.fixes.\(fix.rawValue)"
        guard input.fixes[fix] != nil || (helperKnows(fix) && !input.protection.fixes.isEmpty) else { return [] }
        let title = t(.fxTunnelGuard)
        let wait = input.helper?.tunnelGuard
        let (mark, word, detail): (CheckLine.Mark, StringKey, StringKey)
        switch input.fixes[fix] ?? .notWanted {
        case .notWanted:
            let action = ActionItem(id: id + ".apply", title: t(.btnTurnOnFix), action: .applyFix(fix), enabled: canAsk)
            return [.check(CheckLine(id: id, mark: .skipped, markText: t(.fsDNSOff), text: title, detail: t(.fnTunnelGuardOff),
                                     action: action))]
        case .pending: (mark, word, detail) = (.todo, .fsPending, tunnelGuardWaitKey(wait))
        case .applied: (mark, word, detail) = (.done, .fsDNSInEffect, .fdTunnelGuard)
        case .cannotOnThisMac:
            // Held after its confirmations failed, or another tool's pf rules leave it no effect.
            let key = wait == .mainRulesMissAnchor ? tunnelGuardWaitKey(wait) : .fhTunnelGuard
            (mark, word, detail) = (.attention, .fsCannot, key)
        }
        let action = ActionItem(id: id + ".unapply", title: t(.btnTurnOffFix), action: .unapplyFix(fix), enabled: canAsk)
        var rows: [WindowRow] = [.check(CheckLine(id: id, mark: mark, markText: t(word), text: title, detail: t(detail), action: action))]
        if let pause = tunnelGuardPause() { rows.append(.actions(id: id + ".pause", [pause])) }
        return rows
    }

    /// "Allow for 5 Minutes" while the guard is in effect, "Block Again" while it is paused; `nil`
    /// otherwise, or when the helper does not know the request.
    func tunnelGuardPause() -> ActionItem? {
        let id = "overview.fixes.\(FixID.tunnelOutsideBlocked.rawValue).pause"
        let minutes: Int
        let title: StringKey
        switch (input.fixes[.tunnelOutsideBlocked], input.helper?.tunnelGuard) {
        case (.applied?, _): (minutes, title) = (TunnelGuard.pauseMinutes, .btnPauseTunnelGuard)
        case (.pending?, .paused?): (minutes, title) = (0, .btnResumeTunnelGuard)
        default: return nil
        }
        let action = WindowAction.pauseTunnelGuard(minutes: minutes)
        guard FixVersions.helperKnowsRequest(.pauseTunnelGuard(minutes: minutes), version: input.helperVersion) else { return nil }
        return ActionItem(id: id + (minutes == 0 ? ".end" : ".start"), title: t(title), action: action, enabled: canAsk)
    }

    /// What the guard waits for, in words. Mullvad's lockdown is named: it is the usual reason
    /// pf's main rules miss the anchor, and it already blocks what the guard would.
    func tunnelGuardWaitKey(_ wait: TunnelGuardWait?) -> StringKey {
        switch wait {
        case .noNode?: return .fwTunnelNoNode
        case .dnsOnPhysical?: return .fwTunnelDNSOnPhysical
        case .mainRulesMissAnchor?:
            return input.client?.daemonVPN?.clientID == Page.mullvadID ? .fwTunnelMullvad : .fwTunnelMainRules
        case .paused?: return .fwTunnelPaused
        case .protectionOff?: return .fwTunnelProtectionOff
        case .probation?: return .fwTunnelConfirming
        case .holding?: return .fhTunnelGuard
        case .noTunnel?, .noInterface?, .unreadable?, .laterVersion?, .notWanted?, .agentCannotConfirm?, nil: return .fpTunnelGuard
        }
    }

    /// The Mullvad client's id in the catalog (`ClientCatalog`).
    static let mullvadID = "mullvad"

    /// The Wi‑Fi fix's row: Turn On… only while a wired network is (or may be) up.
    func wifiOffLine() -> WindowRow? {
        let fix = FixID.wifiOffWhileProtected
        let id = "overview.fixes.\(fix.rawValue)"
        guard input.fixes[fix] != nil || (helperKnows(fix) && !input.protection.fixes.isEmpty) else { return nil }
        let title = t(.fxWiFiOff)
        let (mark, word, detail): (CheckLine.Mark, StringKey, StringKey)
        switch input.fixes[fix] ?? .notWanted {
        case .notWanted:
            let unwired = !wiredNetworkMayBeUp
            let text = unwired ? t(.fnWiFiOffOff) + "\n" + t(.fwWiFiNoWired) : t(.fnWiFiOffOff)
            let action = ActionItem(id: id + ".apply", title: t(.btnTurnOnFix), action: .applyFix(fix), enabled: canAsk && !unwired)
            return .check(CheckLine(id: id, mark: .skipped, markText: t(.fsDNSOff), text: title, detail: text, action: action))
        case .pending: (mark, word, detail) = (.todo, .fsPending, wifiWaitKey(input.helper?.wifiPower))
        case .applied: (mark, word, detail) = (.done, .fsDNSInEffect, .fdWiFiOff)
        case .cannotOnThisMac: (mark, word, detail) = (.attention, .fsCannot, .fhWiFiOff)
        }
        let action = ActionItem(id: id + ".unapply", title: t(.btnTurnOffFix), action: .unapplyFix(fix), enabled: canAsk)
        return .check(CheckLine(id: id, mark: mark, markText: t(word), text: title, detail: t(detail), action: action))
    }

    /// Unless the helper said there is no wired network now.
    var wiredNetworkMayBeUp: Bool { input.helper?.wiredNetwork != false }

    func wifiWaitKey(_ wait: WiFiPowerWait?) -> StringKey {
        switch wait {
        case .noWiredNetwork?: return .fwWiFiNoWired
        case .wiredLost?: return .fwWiFiWiredLost
        case .noWiFi?: return .fwWiFiNone
        case .protectionOff?, .unreadable?, .probation?, .laterVersion?, .notWanted?, nil: return .fpWiFiOff
        }
    }
}

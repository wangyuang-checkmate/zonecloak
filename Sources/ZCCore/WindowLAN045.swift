import Foundation

// The window's part of 0.4.5's local-network fixes (workstream B): their rows in Privacy Fixes,
// and the overview's offer to turn the recommended new ones on with one administrator.
//
// A fix newer than 0.4.4 (`HelperFixes.onWireOnlyWhenWanted`) is reported by the helper only
// while it is wanted, so a helper that reports its fixes and knows it (`FixVersions.helperKnows`
// with `WindowInput03.helperVersion`) has it off. It is offered then, turned on and off from its
// row, each with an administrator, like the system DNS fix of 0.4.4.

extension Page {
    /// Whether the helper knows `fix`, as far as the agent can tell (`WindowInput03.helperVersion`).
    func helperKnows(_ fix: FixID) -> Bool {
        fix == .systemDNSFollowsVPN ? input.helperKnowsDNSFollow : FixVersions.helperKnows(fix, version: input.helperVersion)
    }

    /// The row of a fix of 0.4.5 (`HelperFixes.recommendedNew`): off with Turn On…, or its state
    /// with Turn Off….
    func newFixLine(_ fix: FixID) -> WindowRow? {
        let id = "overview.fixes.\(fix.rawValue)"
        let reported = input.fixes[fix]
        guard reported != nil || (helperKnows(fix) && !input.protection.fixes.isEmpty) else { return nil }
        let title = t(Page.fixTitleKey(fix))
        let mark: CheckLine.Mark
        let word: StringKey
        let detail: StringKey
        switch reported ?? .notWanted {
        case .notWanted:
            let action = ActionItem(id: id + ".apply", title: t(.btnTurnOnFix), action: .applyFix(fix), enabled: canAsk)
            return .check(CheckLine(id: id, mark: .skipped, markText: t(.fsDNSOff), text: title, detail: t(Page.fixOffKey(fix)),
                                    action: action))
        case .pending: (mark, word, detail) = (.todo, .fsPending, Page.fixPendingKey(fix))
        case .applied: (mark, word, detail) = (.done, HelperFixes.liveFixes.contains(fix) ? .fsDNSInEffect : .fsApplied, Page.fixDoneKey(fix))
        case .cannotOnThisMac: (mark, word, detail) = (.attention, .fsCannot, Page.fixByHandKey(fix))
        }
        let action = ActionItem(id: id + ".unapply", title: t(.btnTurnOffFix), action: .unapplyFix(fix), enabled: canAsk)
        return .check(CheckLine(id: id, mark: mark, markText: t(word), text: title, detail: t(detail), action: action))
    }

    /// What a new fix that is off says it would do.
    static func fixOffKey(_ fix: FixID) -> StringKey {
        switch fix {
        case .routerAddressQueriesBlocked: return .fnRouterBlockOff
        case .neutralTimeServer: return .fnTimeServerOff
        case .localNetworkDetailsHidden: return .fnLeasePinOff
        case .systemDNSFollowsVPN: return .fnDNSFollowOff
        case .tunnelOutsideBlocked: return .fnTunnelGuardOff
        case .wifiOffWhileProtected: return .fnWiFiOffOff
        case .browserWebRTCPolicy: return .fnBrowserWebRTCOff
        case .locationServicesOff, .automaticZoneOff, .cityKeysRemoved, .ipv6OffOnPhysical, .genericComputerName, .regionFollowsExit,
             .ipconfigVerboseOff, .deviceRegionFollowsExit:
            return .fnNotWanted
        }
    }

    /// The recommended new fixes that are off and that the helper knows (`HelperFixes.recommendedNew`).
    /// Empty while the helper does not report its fixes: nothing is known to be off.
    var newFixesOff: [FixID] {
        guard input.helperAnswers, !input.protection.fixes.isEmpty else { return [] }
        return HelperFixes.recommendedNew.filter { input.protection.fixes[$0] == nil && helperKnows($0) }
    }

    /// The recommended new fixes the offer turns on: those on by default for a fresh install. The
    /// opt-in lease pin (`HelperFixes.optInFixes`) is never among them: it is a row of its own,
    /// turned on deliberately.
    static let offeredFixes: [FixID] = HelperFixes.recommendedNew.filter(HelperFixes.defaultFixes.contains)

    /// The overview's offer (0.4.5): on a Mac updated from 0.4.4 nothing new turns on by itself;
    /// this asks once. `AgentState.newFixesDeclined` settles it for good: "Not Now", or the agent
    /// seeing one of `offeredFixes` in the helper's status (`AgentService.settleNewFixesOffer`): a
    /// Mac installed afresh has them from the start, so it is never offered them, even after one
    /// is turned off; it turns the opt-in lease pin on from its row.
    func newFixesOffer() -> NoteItem? {
        guard !input.newFixesDeclined, input.protection.enabled else { return nil }
        guard newFixesOff.contains(where: Page.offeredFixes.contains) else { return nil }
        return NoteItem(id: "overview.todo.newFixes", tone: .neutral, title: t(.todoNewFixesTitle), text: t(.todoNewFixesText), actions: [
            ActionItem(id: "overview.todo.newFixes.on", title: t(.btnTurnOnNewFixes), action: .applyRecommendedFixes, enabled: canAsk),
            ActionItem(id: "overview.todo.newFixes.later", title: t(.btnNotNow), action: .declineNewFixes, style: .borderless),
        ])
    }

    /// The fixes a request turning the recommended new ones on names: every fix wanted so far, and
    /// those of `offeredFixes` the helper knows (never the opt-in lease pin). `nil` when there is
    /// nothing to turn on.
    func recommendedRequest() -> [FixID]? {
        let adding = Set(newFixesOff.filter(Page.offeredFixes.contains))
        guard !adding.isEmpty else { return nil }
        let kept: Set<FixStatus> = [.applied, .pending, .cannotOnThisMac]
        return Page.helperFixes.filter { adding.contains($0) || input.protection.fixes[$0].map(kept.contains) == true }
    }
}

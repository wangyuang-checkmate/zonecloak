import Foundation

// The window's part of 0.4.5's region fix and saved Wi‑Fi networks.
//
// - "Mac's region follows the VPN" (`FixID.deviceRegionFollowsExit`): a row in Privacy Fixes, like
//   the system DNS fix's, turned on and off with an administrator. While it waits for the user (the
//   kernel extension needs approving, a restart, or Startup Security Utility), the row says exactly
//   what to do, from `HelperStatus.regionKext`. The leak test's "made for another region" line
//   offers the same "Turn On…".
// - Saved Wi‑Fi networks: "Forget Networks…" on the leak test's line opens a list the helper reads
//   (`HelperRequest.listSavedWiFi`). The names are shown there and nowhere else: the toggles' ids
//   and actions name a place in the list, and the text form prints "Network 1" for a name
//   (`ToggleItem.dumpTitle`).

/// The window's list of saved networks (0.4.5).
public enum SavedWiFiListState: Equatable, Sendable {
    /// The helper was asked.
    case loading
    case loaded([SavedWiFiNetwork])
    /// The helper did not answer with a list.
    case failed
}

extension Page {
    /// The id of the sheet with the list of saved networks.
    static let savedWiFiSheet = "check.savedwifi"

    /// The region fix is offered: the helper reports it (wanted), or reports its fixes and knows it.
    var offersRegionFix: Bool {
        input.fixes[.deviceRegionFollowsExit] != nil || (input.helperKnows(.deviceRegionFollowsExit) && !input.protection.fixes.isEmpty)
    }

    /// What to do about the kernel extension, for the row and the leak test's line; `nil` when
    /// there is nothing for the user to do.
    func regionKextSteps(_ state: KextState?) -> StringKey? {
        switch state {
        case .needsApproval?: return .fkNeedsApproval
        case .needsRestart?: return .fkNeedsRestart
        case .policyForbids?: return .fkPolicyForbids
        case .notBundled?: return .fkNotBundled
        case .failed?: return .fkFailed
        case .notInstalled?, .installed?: return .fkInstalling
        case .loaded?, nil: return nil
        }
    }

    /// The row of the region fix (0.4.5), in Privacy Fixes.
    func regionFollowLine() -> WindowRow? {
        let fix = FixID.deviceRegionFollowsExit
        let id = "overview.fixes.\(fix.rawValue)"
        guard offersRegionFix else { return nil }
        let kext = input.helper?.regionKext
        let (mark, word, detail): (CheckLine.Mark, StringKey, StringKey)
        switch input.fixes[fix] ?? .notWanted {
        case .notWanted:
            let action = ActionItem(id: id + ".apply", title: t(.btnTurnOnFix), action: .applyFix(fix), enabled: canAsk)
            return .check(CheckLine(id: id, mark: .skipped, markText: t(.fsDNSOff), text: t(.fxDeviceRegion), detail: t(.fnDeviceRegionOff),
                                    action: action))
        case .pending where kext?.needsUser == true:
            (mark, word, detail) = (.attention, .fsRegionNeedsYou, regionKextSteps(kext) ?? .fpDeviceRegion)
        case .pending:
            (mark, word, detail) = (.todo, .fsPending, regionKextSteps(kext) ?? .fpDeviceRegion)
        case .applied:
            (mark, word, detail) = (.done, .fsDNSInEffect, .fdDeviceRegion)
        case .cannotOnThisMac:
            let steps = kext == .policyForbids || kext == .notBundled ? regionKextSteps(kext) : nil
            (mark, word, detail) = (.attention, .fsCannot, steps ?? .fhDeviceRegion)
        }
        let action = ActionItem(id: id + ".unapply", title: t(.btnTurnOffFix), action: .unapplyFix(fix), enabled: canAsk)
        return .check(CheckLine(id: id, mark: mark, markText: t(word), text: t(.fxDeviceRegion), detail: t(detail), action: action))
    }

    /// The leak test's line of the region the Mac reports: the fix's button while it is off, and
    /// the steps while it waits for the user.
    func regionLeakAction(_ line: EnvironmentLine) -> (action: ActionItem?, steps: String?) {
        guard line.id == "deviceRegion", line.verdict != .good, offersRegionFix else { return (nil, nil) }
        let fix = FixID.deviceRegionFollowsExit
        switch input.fixes[fix] ?? .notWanted {
        case .notWanted:
            return (ActionItem(id: "check.env.deviceRegion.apply", title: t(.btnTurnOnFix), action: .applyFix(fix), enabled: canAsk),
                    t(.fnDeviceRegionOff))
        case .pending, .cannotOnThisMac:
            return (nil, regionKextSteps(input.helper?.regionKext).map { t($0) })
        case .applied:
            return (nil, nil)
        }
    }

    /// The leak test's line of saved networks: "Forget Networks…", where the helper can list them.
    func savedWiFiLeakAction(_ line: EnvironmentLine) -> ActionItem? {
        guard line.id == "savedWiFi", line.verdict != .good, input.helperKnows(.listSavedWiFi), input.helperKnows(.forgetWiFiNetworks),
              !notInstalled else { return nil }
        return ActionItem(id: "check.env.savedWiFi.forget", title: t(.btnForgetNetworks), action: .openSavedWiFi, enabled: canAsk)
    }

    /// The sheet with the list of saved networks, while it is open.
    func savedWiFiSection() -> WindowSection? {
        guard let state = ui.savedWiFi else { return nil }
        let id = Page.savedWiFiSheet
        let cancel = ActionItem(id: id + ".cancel", title: t(.actionCancel), action: .showSheet(nil))
        var rows: [WindowRow] = []
        switch state {
        case .loading:
            rows.append(.note(NoteItem(id: id + ".loading", tone: .busy, text: t(.wfLoading))))
            rows.append(.actions(id: id + ".buttons", [cancel]))
        case .failed:
            rows.append(.note(NoteItem(id: id + ".failed", tone: .problem, text: t(.wfFailed))))
            rows.append(.actions(id: id + ".buttons", [cancel]))
        case .loaded(let networks) where networks.isEmpty:
            rows.append(.note(NoteItem(id: id + ".none", tone: .good, text: t(.wfNone))))
            rows.append(.actions(id: id + ".buttons", [cancel]))
        case .loaded(let networks):
            rows.append(.note(NoteItem(id: id + ".about", text: t(.wfAbout))))
            for (index, network) in networks.enumerated() {
                let on = ui.savedWiFiPicked.contains(network.name)
                rows.append(.toggle(ToggleItem(id: "\(id).network.\(index)", title: network.name, isOn: on, enabled: canAsk,
                                               turnOn: .pickSavedWiFi(index, true), turnOff: .pickSavedWiFi(index, false),
                                               placement: .checkbox, dumpTitle: t(.wfNetwork, ["number": String(index + 1)]))))
            }
            let picked = networks.filter { ui.savedWiFiPicked.contains($0.name) }.count
            let forget = ActionItem(id: id + ".forget", title: t(.btnForgetSelected), action: .forgetSavedWiFi, style: .destructive,
                                    enabled: canAsk && picked > 0)
            rows.append(.actions(id: id + ".buttons", [cancel, forget]))
        }
        return WindowSection(id: id, title: t(.wfTitle), rows: rows, sheet: true)
    }

    /// The names ticked, in the order of the list.
    static func savedWiFiPicked(_ ui: WindowUIState) -> [String] {
        guard case .loaded(let networks) = ui.savedWiFi else { return [] }
        return networks.map(\.name).filter(ui.savedWiFiPicked.contains)
    }
}

extension WindowModel {
    /// What the saved-network controls do (0.4.5): effects, or the administrator's request to send.
    static func performSavedWiFi(_ ui: inout WindowUIState, _ action: WindowAction,
                                 input: WindowInput03) -> (effects: [WindowEffect], request: AdminRequest?) {
        switch action {
        case .openSavedWiFi:
            guard input.helperKnows(.listSavedWiFi), input.helperKnows(.forgetWiFiNetworks) else { return ([], nil) }
            guard input.helperAnswers else {
                ui.message = WindowUIState.Message(text: Strings.text(.msgHelperSilent, input.language), tone: .problem)
                return ([], nil)
            }
            ui.page = .check
            ui.sheet = Page.savedWiFiSheet
            ui.savedWiFi = .loading
            ui.savedWiFiPicked = []
            return ([.listSavedWiFi], nil)
        case .pickSavedWiFi(let index, let on):
            guard case .loaded(let networks) = ui.savedWiFi, networks.indices.contains(index) else { return ([], nil) }
            if on { ui.savedWiFiPicked.insert(networks[index].name) } else { ui.savedWiFiPicked.remove(networks[index].name) }
            return ([], nil)
        case .forgetSavedWiFi:
            let names = Page.savedWiFiPicked(ui)
            guard !names.isEmpty, (try? SavedWiFi.validate(names)) != nil else { return ([], nil) }
            return ([], .forgetWiFiNetworks(names))
        default:
            return ([], nil)
        }
    }

    /// The answer to the list, or to forgetting (0.4.5).
    static func receivedSavedWiFi(_ ui: inout WindowUIState, _ answer: WindowAnswer, language: Language) {
        switch answer {
        case .savedWiFi(let networks):
            guard ui.savedWiFi == .loading else { return }
            let list = SavedWiFi.ordered(networks)
            ui.savedWiFi = .loaded(list)
            ui.savedWiFiPicked = SavedWiFi.preselected(list)
        default:
            if ui.savedWiFi == .loading { ui.savedWiFi = .failed }
        }
    }
}

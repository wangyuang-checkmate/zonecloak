import Foundation

// Updates in the window (0.4.0): the "Updates" section of the settings page and the card on the
// overview. Both are built from `WindowInput03.update` alone, which the agent fills from
// `UpdateCoordinator.view()`.
//
// A hard rule, kept in one place (`UpdateText.failure`) and held to here: only an update the
// helper PROVED and then could not put in place is followed by the Terminal install command. An
// update refused as not the published build says so and offers nothing: no command, no address,
// no button that leads to a download. Whoever replaced a release asset can make that refusal
// happen at will, and must not get to choose what the user runs next.

extension Page {
    /// The failure the status line is about, when it is one.
    var updateFailure: UpdateState.Failure? {
        if case .failed(let failure) = input.update.status { return failure }
        return nil
    }

    /// An update was refused as not the published build, and that is what the window says now.
    /// While it is, the window leads to no download at all.
    var updateRefusedOnProvenance: Bool {
        guard let failure = updateFailure, case .refused(let refusal) = failure.kind else { return false }
        return refusal.refusalClass == .provenance
    }

    /// The rows that tell of a failure: what happened, and, for a proven update that could not
    /// be put in place, the command and a button that copies it.
    private func updateFailureRows(_ failure: UpdateState.Failure, prefix: String, title: String?) -> [WindowRow] {
        let told = UpdateText.failure(failure, repository: input.repository, language: language)
        var rows: [WindowRow] = [.note(NoteItem(id: "\(prefix).failure", tone: updateRefusedOnProvenance ? .problem : .attention,
                                                 title: title, text: told.text))]
        if let command = told.command {
            rows.append(.text(TextItem(id: "\(prefix).command", text: command)))
            rows.append(.actions(id: "\(prefix).command.buttons", [
                ActionItem(id: "\(prefix).copy", title: t(.btnCopyCommand), action: .copy(command)),
            ]))
        }
        return rows
    }

    /// The "Updates" section of the settings page.
    func updateSection() -> WindowSection {
        let view = input.update
        let now = UpdateText.status(view, now: input.now, repository: input.repository, language: language)
        // A build that does not say where it was published has no channel: there is nothing to choose.
        if view.status == .unavailable {
            return WindowSection(id: "settings.update", title: t(.updSection), rows: [
                .note(NoteItem(id: "settings.update.about", text: now)),
            ])
        }

        // The pop-up first; where updates come from and how they are checked behind its ⓘ (0.4.3).
        var rows: [WindowRow] = []
        let modes: [(mode: UpdateMode, title: StringKey)] = [(.automatic, .updModeAutomatic), (.notify, .updModeNotify), (.off, .updModeOff)]
        rows.append(.choice(ChoiceItem(id: "settings.update.mode", title: t(.updModeTitle), options: modes.map { item in
            ChoiceOption(id: "settings.update.mode.\(item.mode.rawValue)", title: t(item.title), action: .setUpdateMode(item.mode))
        }, selected: "settings.update.mode.\(view.mode.rawValue)", info: t(.updAbout))))

        switch view.status {
        case .failed(let failure):
            rows.append(contentsOf: updateFailureRows(failure, prefix: "settings.update", title: nil))
        case .checking, .downloading, .installing:
            rows.append(.progress(id: "settings.update.status", text: now))
        default:
            rows.append(.value(ValueItem(id: "settings.update.status", label: t(.updStatusLabel), value: now)))
        }
        // Said only where it explains why nothing happens by itself: no route through the VPN,
        // or DNS answered outside it.
        if let wait = view.waitNote {
            rows.append(.note(NoteItem(id: "settings.update.novpn", text: t(wait))))
        }

        var buttons = [ActionItem(id: "settings.update.check", title: t(.updCheckNow), action: .checkForUpdates, enabled: view.canCheck)]
        if view.canInstall {
            buttons.append(ActionItem(id: "settings.update.install", title: t(.updInstall), action: .installUpdate, style: .prominent))
        }
        rows.append(.actions(id: "settings.update.buttons", buttons))
        return WindowSection(id: "settings.update", title: t(.updSection), rows: rows)
    }

    /// The card on the overview: a new version the user is to decide about (every mode but the
    /// automatic one, which installs it without a word), or an update that was not installed.
    func updateCard() -> WindowSection? {
        guard !notInstalled else { return nil }
        switch input.update.status {
        case .available(let version) where input.update.mode != .automatic:
            let install = ActionItem(id: "overview.update.install", title: t(.updInstall), action: .installUpdate, style: .prominent)
            return WindowSection(id: "overview.update", rows: [
                .note(NoteItem(id: "overview.update.available", title: t(.updCardAvailableTitle, ["version": version.description]),
                               text: t(.updCardAvailableText), actions: [install])),
            ])
        case .failed(let failure):
            return WindowSection(id: "overview.update", rows: updateFailureRows(failure, prefix: "overview.update", title: t(.updCardFailedTitle)))
        default:
            return nil
        }
    }
}

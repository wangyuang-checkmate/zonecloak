import Foundation

// The Overview (0.4.3, the System Settings-style redesign). Each fact is said once:
// - the status header: how the protection stands, in one title and one line, with the one thing
//   to do now when there is one (and the clock of the VPN location while it is protected);
// - Issues: one list, each row the fix as its title, one line of why, and its button. A reason
//   the lock holds that a fix already speaks for is not listed again; one no fix speaks for is
//   said in the header (paused) or as a row of its own;
// - the update card, while there is an update;
// - Connection: the VPN location, the VPN client and how the time zone is set, with everything
//   else (state, how it was verified, the client's mode, DNS mode, the zone's identifier) in a
//   Details group that is closed until opened;
// - Privacy Fixes, as one summary row, opened only when a fix could not be applied.

extension Page {
    /// What the Overview is made of: the header, the banners above it, and its sections.
    struct OverviewParts {
        var header: StatusHeader
        var banners: [NoteItem]
        var sections: [WindowSection]
    }

    /// The lock's reasons a piece of advice speaks for, the one its "why" is taken from first.
    /// Following `ProtectionSnapshot`'s derivation of the advice: when the tunnel is missing, DNS
    /// and IPv6 outside it have no advice of their own; connecting it is the fix for them too.
    static func covers(_ advice: Advice) -> [LockReason] {
        let leaks: [LockReason] = [.dnsOutsideTunnel, .dnsUnknown, .ipv6OutsideTunnel, .ipv6Unknown]
        switch advice {
        case .turnOnTUN, .openDaemonVPN:
            return [.clientTunOff, .noTunnel, .proxyOnly, .automaticProxy, .routeUnknown] + leaks
        case .connectVPN:
            return [.exitDirect, .proxyNotListening] + leaks
        case .connectDaemonVPN:
            return [.clientTunOff, .exitDirect, .noTunnel, .proxyOnly, .proxyNotListening, .automaticProxy, .routeUnknown] + leaks
        case .switchClientToGlobal, .includeInTunnel: return [.clientNotGlobal]
        case .routeDNSThroughVPN, .useDaemonVPNDNS: return [.dnsOutsideTunnel, .dnsUnknown]
        case .enableFakeIP: return [.dnsUnknown, .dnsOutsideTunnel]
        case .routeIPv6ThroughVPN, .enableDaemonVPNIPv6: return [.ipv6OutsideTunnel, .ipv6Unknown]
        case .pinOneNode: return [.exitUnstable]
        case .chooseAnotherNode, .exitNotTaken: return [.exitUnconfirmed]
        case .followAgain: return [.exitStoppedFollowing]
        case .stopZoneChanges: return [.zoneMismatch, .zoneChanging]
        case .turnOffLocationServices:
            return [.locationServicesOn, .automaticZoneOn, .locationServicesUnreadable, .automaticZoneUnreadable]
        case .enableAgentInLoginItems: return [.agentSilent]
        case .reinstall: return [.agentNotRegistered]
        case .install, .enableHelperInLoginItems, .agentJobNotRunning, .restoreAgentJob, .restartApps: return []
        }
    }

    /// The reasons the lock holds, in its order.
    var holdingReasons: [LockReason] {
        let protection = input.protection
        guard protection.helperReachable && protection.enabled else { return [] }
        return protection.reasons.flatMap(\.reasons)
    }

    /// One line of why for a piece of advice: the first reason it speaks for that the lock holds,
    /// in the words for this client; else what the advice is for, said in one line.
    func why(_ item: Advice) -> String {
        let holding = holdingReasons
        if let reason = Page.covers(item).first(where: holding.contains) { return reasonText(reason) }
        switch item {
        case .install: return t(installCommand == nil ? .installCardTextNoCommand : .installCardText)
        case .enableHelperInLoginItems: return t(.whyHelperSilent)
        case .enableAgentInLoginItems: return t(.whyAgentLogin)
        case .agentJobNotRunning: return t(.whyJobNotRunning)
        case .restoreAgentJob: return t(.adJobMissingText)
        case .reinstall: return reasonText(.agentNotRegistered)
        case .chooseAnotherNode: return t(.whyAnotherNode)
        case .exitNotTaken: return t(.whyNotTaken)
        case .stopZoneChanges: return t(.whyZoneGuard)
        case .connectDaemonVPN: return t(.whyDaemonConnect, ["client": daemonVPNName])
        case .restartApps(let apps): return t(apps.count == 1 ? .adRestartText_one : .adRestartText_other, ["apps": list(apps.map(name))])
        case .turnOnTUN, .openDaemonVPN: return reasonText(.clientTunOff)
        case .connectVPN: return reasonText(.exitDirect)
        case .switchClientToGlobal, .includeInTunnel: return reasonText(.clientNotGlobal)
        case .routeDNSThroughVPN, .useDaemonVPNDNS, .enableFakeIP: return reasonText(.dnsOutsideTunnel)
        case .routeIPv6ThroughVPN, .enableDaemonVPNIPv6: return reasonText(.ipv6OutsideTunnel)
        case .pinOneNode: return reasonText(.exitUnstable)
        case .followAgain: return reasonText(.exitStoppedFollowing)
        case .turnOffLocationServices: return reasonText(.locationServicesOn)
        }
    }

    /// The reasons the lock holds that no advice given speaks for, by kind.
    var uncoveredReasons: [ProtectionSnapshot.ReasonGroup] {
        guard input.protection.helperReachable && input.protection.enabled else { return [] }
        let covered = Set(input.protection.whatToDo.flatMap(Page.covers))
        return input.protection.reasons.compactMap { group in
            let left = group.reasons.filter { !covered.contains($0) }
            return left.isEmpty ? nil : ProtectionSnapshot.ReasonGroup(kind: group.kind, reasons: left)
        }
    }

    /// "GMT+9": the offset as the clock on the menu bar writes it.
    func gmt(_ zone: ZoneID) -> String {
        let label = offset(zone)
        return label.hasPrefix("UTC") ? "GMT" + label.dropFirst(3) : label
    }

    /// "Tokyo · GMT+9"
    func cityLine(_ zone: ZoneID) -> String {
        let city = ZoneCatalog.label(for: zone, language: language)
        let label = gmt(zone)
        return label.isEmpty ? city : "\(city) · \(label)"
    }

    // MARK: The page

    func overviewParts() -> OverviewParts {
        var banners: [NoteItem] = []
        if !input.migrationNotes.isEmpty { banners.append(migrationBanner()) }
        if headline == .notInstalled { return notInstalledOverview(banners: banners) }

        var issues: [NoteItem] = input.protection.whatToDo.map(advice)
        // 0.4.5: the offer of the new fixes, last of the Issues (never the header's).
        let newFixes = newFixesOffer()
        var header = baseHeader()
        let paused = headline == .frozen || headline == .frozenByAgent
        let uncovered = uncoveredReasons
        let join = language == .zhHans ? "" : " "

        // Where the header is the first advice, or lifts the first fix's button.
        func lift(_ note: inout NoteItem) -> ActionItem? {
            guard !note.actions.isEmpty else { return nil }
            var action = note.actions.removeFirst()
            action.style = .prominent
            return action
        }
        let loginItems: Set<String> = ["overview.todo.helper", "overview.todo.agent"]
        switch headline {
        case .helperSilent, .protected:
            if var first = issues.first, loginItems.contains(first.id) {
                // The header is the advice: allow ZoneCloak in Login Items (with the path in System
                // Settings behind its ⓘ).
                issues.removeFirst()
                let subtitle = headline == .helperSilent ? t(.hlHelperSilentSub) : first.text
                header = StatusHeader(kind: headline == .helperSilent ? .problem : .attention, title: first.title ?? header.title,
                                      subtitle: subtitle, action: lift(&first), info: first.info)
            } else if headline == .protected, !issues.isEmpty {
                let count = Strings.count(.issueCount_one, .issueCount_other, input.protection.whatToDo.count, language)
                header = StatusHeader(kind: .attention, title: t(.hlProtectedTitle) + " · " + count,
                                      subtitle: issues[0].title ?? issues[0].text, action: lift(&issues[0]))
            }
        case .frozen:
            if !uncovered.isEmpty {
                // What the lock holds that no fix speaks for ("Your VPN location hasn't been
                // verified"), then that the apps go on by themselves.
                // "The issues below" only when an Issue is listed below.
                header.subtitle = uncovered.flatMap(\.reasons).map(reasonText).joined(separator: join) + join
                    + t(issues.isEmpty ? .hlFrozenSelf : .hlFrozenText)
            } else if !issues.isEmpty {
                header.subtitle = issues[0].title ?? issues[0].text
                header.action = lift(&issues[0])
            } else {
                header.subtitle = t(.hlFrozenSelf)
            }
        default:
            break
        }
        // The clock of the VPN location, while protected on a verified one and nothing is asked
        // of the user: the header has room for the clock or for a button, and a button lifted
        // from an Issue is no longer in its row.
        if headline == .protected, header.action == nil, case .confirmed(let zone) = exitShown {
            header.clock = StatusHeader.Clock(zone: zone, city: ZoneCatalog.label(for: zone, language: language))
        }

        // One prominent button on the page: the header's, else the first Issue's.
        var prominent = header.action == nil
        for index in issues.indices {
            for button in issues[index].actions.indices {
                issues[index].actions[button].style = prominent ? .prominent : (issues[index].actions[button].style == .borderless ? .borderless : .normal)
                prominent = false
            }
        }

        var sections: [WindowSection] = []
        if headline == .nothingProtected {
            let suggest = suggestionRows()
            if suggest.isEmpty {
                header.action = ActionItem(id: "overview.status.apps", title: t(.wAddApps), action: .go(.apps), style: .prominent)
            } else {
                sections.append(WindowSection(id: "overview.suggest", rows: suggest))
            }
        } else {
            var rows: [WindowRow] = issues.map { .note($0) }
            if let offer = newFixes { rows.append(.note(offer)) }
            // A reason no fix speaks for, when the header does not say it: a row of its own.
            if !(headline == .frozen) {
                rows += uncovered.map { group in
                    .note(NoteItem(id: "overview.reasons.\(group.kind.rawValue)", tone: .attention, title: t(Page.kindKey(group.kind)),
                                   text: group.reasons.map(reasonText).joined(separator: join)))
                }
            }
            // The way out while the apps are paused, whatever is wrong: switching protection off
            // (an administrator approves it). Last, and quiet.
            if paused && input.helperAnswers {
                rows.append(.actions(id: "overview.issues.off", [
                    ActionItem(id: "overview.status.off", title: t(.btnSwitchOffEllipsis), action: .setEnabled(false), style: .borderless,
                               enabled: canAsk),
                ]))
            }
            if !rows.isEmpty { sections.append(WindowSection(id: "overview.issues", title: t(.todoTitle), rows: rows)) }
        }
        if let card = updateCard() { sections.append(card) }
        // Whether the location waits for something the page shows above it: an Issue, or a
        // header that names a problem.
        let somethingAbove = sections.contains { $0.id == "overview.issues" } || [.paused, .problem, .attention].contains(header.kind)
        sections.append(connection(somethingAbove: somethingAbove))
        if let fixes = fixesSummary() { sections.append(fixes) }
        return OverviewParts(header: header, banners: banners, sections: sections)
    }

    /// The header for each state, before the Issues are known.
    func baseHeader() -> StatusHeader {
        switch headline {
        case .connecting:
            return StatusHeader(kind: .connecting, title: t(.hlConnectingTitle), subtitle: t(.hlConnectingText))
        case .off:
            // Turning it on asks for no password: no ellipsis.
            return StatusHeader(kind: .off, title: t(.hlOffTitle), subtitle: t(.hlOffTextFree),
                                action: ActionItem(id: "overview.status.on", title: t(.btnTurnOn), action: .setEnabled(true),
                                                   style: .prominent, enabled: canAsk))
        case .notInstalled:
            return StatusHeader(kind: .problem, title: t(.hlNotInstalledTitle),
                                subtitle: t(installCommand == nil ? .hlNotInstalledTextNoCommand : .hlNotInstalledText))
        case .helperSilent:
            return StatusHeader(kind: .problem, title: t(.hlHelperSilentTitle), subtitle: t(.hlHelperSilentText))
        case .sessionEnding:
            return StatusHeader(kind: .attention, title: t(.hlSessionEndingTitle), subtitle: t(.hlSessionEndingText))
        case .frozenByAgent:
            return StatusHeader(kind: .paused, title: t(.hlAgentTitle), subtitle: t(.hlAgentText))
        case .nothingProtected:
            return StatusHeader(kind: .attention, title: t(.hlChooseAppsTitle), subtitle: t(.hlNothingText))
        case .frozen:
            return StatusHeader(kind: .paused, title: t(.hlFrozenTitle), subtitle: t(.hlFrozenText))
        case .thawing:
            return StatusHeader(kind: .connecting, title: t(.hlThawingTitle), subtitle: t(.hlThawingText))
        case .protected:
            return StatusHeader(kind: .protected, title: t(.hlProtectedTitle), subtitle: t(.hlProtectedText))
        }
    }

    /// A copy that was never installed: one card, the way to install it. Nothing else on the page
    /// could be true of it.
    func notInstalledOverview(banners: [NoteItem]) -> OverviewParts {
        let base = "overview.todo.install"
        // One line to read; what happens after it (this copy quits, the installed one opens) behind the ⓘ.
        let noCommand = installCommand == nil
        var rows: [WindowRow] = [.note(NoteItem(id: base, text: t(noCommand ? .installCardTextNoCommand : .installCardText),
                                                info: t(noCommand ? .adInstallTextNoCommand : .adInstallText)))]
        if let command = installCommand { rows.append(.text(TextItem(id: "overview.status.command", text: command))) }
        let actions = installActions(base)
        if !actions.isEmpty { rows.append(.actions(id: base + ".buttons", actions)) }
        return OverviewParts(header: baseHeader(), banners: banners,
                             sections: [WindowSection(id: "overview.install", title: t(.adInstallTitle), rows: rows)])
    }

    // MARK: Connection

    /// A check of the VPN location by hand can run now: the agent may measure, following has not
    /// stopped, and protection is on in an installed copy. Otherwise Check Now is not offered.
    var menuCanCheck: Bool {
        var following = input.helper.map { $0.following != .stopped } ?? true
        if exitShown == .stoppedFollowing { following = false }
        return following && exitCheckRuns && headline != .off && headline != .notInstalled
    }

    /// What the window says of the VPN location as it is shown (the state's words), and whether
    /// that is a measured exit (the evidence is then worth a line).
    func exitState(_ shown: ExitShown, somethingAbove: Bool = true) -> (key: StringKey, measured: Bool) {
        switch shown {
        case .confirmed: return (.exConfirmed, true)
        case .manual: return (.exManual, false)
        case .checking: return (.exChecking, false)
        case .notChecked: return (headline == .connecting ? .exWaitingHelper : (somethingAbove ? .exNotChecked : .exNotYetChecked), false)
        case .failed(.unreachable): return (.exUnreachable, false)
        case .failed(.noAgreement): return (.exNoAgreement, false)
        case .failed(.exitMoved): return (.exMoved, false)
        case .notAccepted: return (.exNotAccepted, true)
        case .direct: return (.exDirect, true)
        case .unstable: return (.exUnstable, false)
        case .stoppedFollowing: return (.exStopped, false)
        case .measuredHelperSilent: return (.exHelperSilent, true)
        }
    }

    /// What the answer to a check by hand says (0.4.4), as the VPN location is shown now: verified
    /// when the helper confirmed it; otherwise why not, in the window's own short words. A check
    /// that could not finish because requests stopped says why they did, whatever the helper's
    /// last word on the exit (it may not have heard of the change yet).
    var manualVerdict: ManualCheckVerdict {
        if let stopped = input.protection.manualCheck.cutShortBecause { return .notVerified(stopped.reasonKey) }
        let shown = exitShown
        switch shown {
        case .confirmed: return .verified
        case .checking, .notChecked:
            return .notVerified(CheckNowBlock.of(input.protection, client: input.client)?.reasonKey ?? .exUnreachable)
        default:
            return .notVerified(exitState(shown).key)
        }
    }

    /// A check by hand runs now (0.4.4): from the click until its answer.
    var manualCheckRunning: Bool { input.protection.manualCheck.running }

    func connection(somethingAbove: Bool = true) -> WindowSection {
        let shown = exitShown
        let (state, measured) = exitState(shown, somethingAbove: somethingAbove)
        var zone: ZoneID?
        switch shown {
        case .confirmed(let confirmed): zone = confirmed
        case .manual(let manual): zone = manual
        default: break
        }
        // A check by hand while the agent may measure, and not after following stopped (that is
        // for an administrator to say); hidden whenever it could not run. With a zone set by hand
        // too: the apps still run only on a measured exit (field review LOCK-3). While one runs
        // (0.4.4) the row says so and the button waits, in its place.
        let running = manualCheckRunning
        let check = menuCanCheck ? ActionItem(id: "overview.exit.check", title: t(.btnCheckNow), action: .checkExitNow, style: .borderless,
                                              enabled: !running) : nil
        var location = t(state)
        var cityZone: ZoneID?
        if case .confirmed(let confirmed) = shown { (location, cityZone) = (cityLine(confirmed), confirmed) }
        if running { (location, cityZone) = (t(.exCheckingNow), nil) }
        var rows: [WindowRow] = [
            .value(ValueItem(id: "overview.exit.location", label: t(.exitZoneLabel), value: location, action: check, zone: cityZone)),
        ]

        // The client, by name.
        let daemon = daemonVPN
        var name = daemon != nil ? daemonVPNName : clientName
        if daemon == nil, name == nil, let observation = input.client, case .read(_, let core, _, _) = observation.status {
            switch core {
            case .mihomo: name = "mihomo"
            case .singbox: name = "sing-box"
            case .surge: name = "Surge"
            case .otherClash: name = t(.clOtherClash)
            case .daemonVPN: name = nil
            }
        }
        rows.append(.value(ValueItem(id: "overview.client.name", label: t(.clientNameLabel), value: name ?? t(.clNone))))

        // How the time zone is set: following the VPN location, or by hand.
        if let helper = input.helper {
            let mode: String
            switch helper.following {
            case .manual:
                let city = helper.acceptedZone.map { ZoneCatalog.label(for: $0, language: language) } ?? "—"
                mode = t(.ovZoneManual, ["city": city])
            case .stopped: mode = t(.ovZoneStopped)
            default: mode = t(.ovZoneFollows)
            }
            rows.append(.value(ValueItem(id: "overview.zone.mode", label: t(.ovZoneLabel), value: mode)))
        }

        // The rest, folded away.
        var details: [WindowRow] = [.value(ValueItem(id: "overview.exit.state", label: t(.exitStateLabel), value: t(state)))]
        if let evidence = input.exitEvidence, measured {
            let key: StringKey
            switch evidence {
            case .throughNode: key = .evThroughNode
            case .unverified: key = .evUnverified
            case .direct: key = .evDirect
            case .daemonExit: key = .dvEvDaemonExit
            }
            details.append(.value(ValueItem(id: "overview.exit.evidence", label: t(.exitEvidenceLabel), value: t(key))))
        }
        if let daemon = daemon {
            details += daemonDetailRows(daemon)
        } else {
            details += clientDetailRows()
        }
        if let zone = zone {
            let label = gmt(zone)
            details.append(.value(ValueItem(id: "overview.exit.zone", label: t(.ovZoneIDLabel),
                                            value: label.isEmpty || label == zone ? zone : "\(zone) · \(label)", zone: zone)))
        }
        rows.append(.disclosure(DisclosureItem(id: "overview.details", title: t(.detailsTitle), rows: details)))
        return WindowSection(id: "overview.connection", title: t(.connectionTitle), rows: rows)
    }

    /// What the client says about its mode, its TUN and its DNS, for the Details.
    func clientDetailRows() -> [WindowRow] {
        let interface: String
        switch input.client?.status {
        case nil: interface = t(.clNotRead)
        case .noInterface?: interface = t(.clNoInterface)
        case .locked?: interface = t(.clLocked)
        case .conflicting?: interface = t(.clConflicting)
        case .read(let state, _, _, _)?:
            // What the client says about its mode and TUN. Never the node: its name is the user's,
            // and often names a place.
            let mode: StringKey
            switch state.mode {
            case .global: mode = state.globalEndsDirect ? .modeGlobalDirect : .modeGlobal
            case .rule: mode = .modeRule
            case .direct: mode = .modeDirect
            case .unknown: mode = .modeUnknown
            }
            let tun: StringKey = state.tunEnabled.map { $0 ? .tunOn : .tunOff } ?? .tunUnsaid
            interface = t(.clRead, ["mode": t(mode), "tun": t(tun)])
        }
        let fake: StringKey = input.dnsFakeIP.map { $0 ? .fakeYes : .fakeNo } ?? .fakeUnknown
        return [
            .value(ValueItem(id: "overview.client.interface", label: t(.clientInterfaceLabel), value: interface)),
            .value(ValueItem(id: "overview.client.fakeip", label: t(.clientFakeIPLabel), value: t(fake))),
        ]
    }

    // MARK: Privacy Fixes

    /// "Privacy Fixes · 5 of 6 applied": the fixes behind one row, open when one could not be
    /// applied here (it then says how to do it by hand).
    func fixesSummary() -> WindowSection? {
        let lines = fixLines()
        guard !lines.isEmpty else { return nil }
        var done = 0
        var total = 0
        var failed = false
        let notNeeded = t(.fsNotNeeded)
        for case .check(let line) in lines {
            // A fix with nothing to do (no public IPv6 address) is neither applied nor work left.
            if line.markText == notNeeded { continue }
            // An opt-in fix that is off is offered, not left to do (0.4.4).
            let optIn = HelperFixes.optInFixes.map { "overview.fixes.\($0.rawValue)" }
            if optIn.contains(line.id) && line.mark == .skipped { continue }
            // Nor one of 0.4.5's that can be turned off (`HelperFixes.recommendedNew`).
            if line.mark == .skipped && HelperFixes.recommendedNew.contains(where: { line.id == "overview.fixes.\($0.rawValue)" }) { continue }
            total += 1
            if line.mark == .done { done += 1 }
            if line.mark == .attention { failed = true }
        }
        let summary = SummaryItem(id: "overview.fixes.summary", label: t(.fixesTitle),
                                  value: total == 0 ? notNeeded : t(.fixesSummary, ["done": String(done), "total": String(total)]),
                                  tone: failed ? .attention : .neutral, rows: lines, expanded: failed)
        return WindowSection(id: "overview.fixes", rows: [.summary(summary)])
    }

    // MARK: After the move from 0.2

    /// One line at the top, its notes in a sheet behind "Review…", read and put away with Done.
    func migrationBanner() -> NoteItem {
        var rows: [WindowRow] = input.migrationNotes.enumerated().map { index, note in
            .note(NoteItem(id: "overview.migration.\(index)", text: migrationText(note)))
        }
        rows.append(.actions(id: "overview.migration.buttons", [
            ActionItem(id: "overview.migration.dismiss", title: t(.btnDone), action: .dismissMigrationNotes, style: .prominent),
        ]))
        return NoteItem(id: "overview.migration", tone: .attention, text: t(.migBanner),
                        details: DisclosureItem(id: "overview.migration.review", title: t(.btnReview), rows: rows))
    }
}

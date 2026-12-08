import Foundation

// The window's words for a VPN with its own daemon (0.4.0). Everything `WindowModel` says about
// the VPN client was written for the Clash-type clients: TUN, global mode, nodes, fake-IP. Where
// the agent read a client of this kind (`ClientObservation.daemonVPN`), these take their place:
// the reasons in its words, advice that can be followed in it, a Connect button, and its own
// section of the Overview with what was read of it.

extension Page {
    /// What was read of a VPN with its own daemon, when that is the client the window speaks of.
    var daemonVPN: DaemonVPNObservation? { input.client?.daemonVPN }

    /// Its name from the catalogue.
    var daemonVPNName: String {
        ClientCatalog.daemonVPN(id: daemonVPN?.clientID)?.name ?? clientName ?? t(.adYourClient)
    }

    /// A reason in words. For a client of this kind, what the lock calls "TUN off" is "not
    /// connected" (or on its way), and "not global" is a protected app excluded from the tunnel.
    func reasonText(_ reason: LockReason) -> String {
        guard let daemon = daemonVPN else { return t(Page.reasonKey(reason)) }
        let client = ["client": daemonVPNName]
        switch reason {
        case .clientTunOff:
            if daemon.state == .error { return t(.dvRBlocking, client) }
            if daemon.stuck { return t(.dvRStuck, client) }
            return t(daemon.state?.isTransition == true ? .dvRChanging : .dvRNotConnected, client)
        case .clientNotGlobal: return t(.dvRExcluded, client)
        default: return t(Page.reasonKey(reason))
        }
    }

    /// The advice only this kind is given, and the advice whose words differ for it. `nil` for
    /// everything else: `advice(_:)` words it as for any client.
    func daemonAdvice(_ item: Advice, base: String) -> NoteItem? {
        let name = daemonVPNName
        func note(_ title: StringKey, _ text: StringKey, _ actions: [ActionItem], _ parameters: [String: String] = [:]) -> NoteItem {
            let all = parameters.merging(["client": name]) { first, _ in first }
            return NoteItem(id: base, tone: .attention, title: t(title, all), text: t(text, all), actions: actions)
        }
        var open: [ActionItem] = []
        if let app = clientApp {
            open = [ActionItem(id: base + ".client", title: t(.btnOpenApp, ["app": app.name]), action: .openApp(path: app.path))]
        }
        let check = ActionItem(id: base + ".check", title: t(.btnCheckNow), action: .checkExitNow, enabled: exitCheckRuns)
        switch item {
        case .connectDaemonVPN:
            var actions = open
            if let id = daemonVPN?.clientID ?? clientIDs.first(where: { ClientCatalog.daemonVPN(id: $0) != nil }) {
                actions.insert(ActionItem(id: base + ".connect", title: t(.dvBtnConnect), action: .connectClient(id), style: .prominent), at: 0)
            }
            return note(.dvConnectTitle, .dvConnectText, actions)
        case .openDaemonVPN:
            // No Connect button: connecting is what put it in the error state, and a daemon on its
            // way is already connecting or disconnecting.
            if daemonVPN?.state == .error { return note(.dvBlockingTitle, .dvBlockingText, open) }
            return note(.dvStuckTitle, .dvStuckText, open)
        case .includeInTunnel(let apps):
            return note(.dvExcludedTitle, .dvExcludedText, open, ["apps": list(apps.map(self.name))])
        case .useDaemonVPNDNS:
            return note(.dvDNSTitle, .dvDNSText, open)
        case .enableDaemonVPNIPv6:
            return note(.dvIPv6Title, .dvIPv6Text, open)
        case .pinOneNode where daemonVPN != nil:
            return note(.dvNodeTitle, .dvNodeText, open)
        case .chooseAnotherNode where daemonVPN != nil:
            return note(.dvAnotherTitle, .dvAnotherText, open + [check])
        case .exitNotTaken where daemonVPN != nil:
            return note(.dvNotTakenTitle, .dvNotTakenText, open + [check])
        default:
            return nil
        }
    }

    /// The Overview's section about the client, for a client of this kind: its state, where DNS
    /// goes, split tunnelling and lockdown mode. No address, no server and no path.
    func daemonClientSection(_ daemon: DaemonVPNObservation) -> WindowSection {
        let name = daemonVPNName
        let client = ["client": name]
        var rows: [WindowRow] = [.value(ValueItem(id: "overview.client.name", label: t(.clientNameLabel), value: name))]

        let state: StringKey
        switch daemon.state {
        case nil: state = .dvStUnreadable
        case .connected?:
            switch daemon.carriesRoute {
            case true?: state = .dvStCarrying
            case false?: state = .dvStOtherRoute
            case nil: state = .dvStNoInterface
            }
        case .connecting?: state = .dvStConnecting
        case .disconnecting?: state = .dvStDisconnecting
        case .disconnected?: state = .dvStDisconnected
        case .error?: state = .dvStError
        }
        rows.append(.value(ValueItem(id: "overview.client.state", label: t(.dvStateLabel), value: t(state))))

        // The helper is the one that sees who answers DNS: its lock names a DNS reason, or none.
        let holding = input.protection.reasons.flatMap(\.reasons)
        let dnsDoubt = holding.contains(.dnsUnknown) || holding.contains(.dnsOutsideTunnel)
        if input.protection.helperReachable, input.protection.enabled, daemon.carriesTraffic {
            rows.append(.value(ValueItem(id: "overview.client.dns", label: t(.dvDNSLabel),
                                         value: t(dnsDoubt ? .dvDNSNotConfirmed : .dvDNSForwarded, client))))
        }

        let split: String
        switch daemon.excludedApps {
        case nil: split = t(.dvSplitUnverified)
        case let apps? where apps.isEmpty: split = t(.dvSplitNone)
        case let apps?: split = t(.dvSplitExcluded, ["apps": list(apps.map(self.name))])
        }
        rows.append(.value(ValueItem(id: "overview.client.split", label: t(.dvSplitLabel), value: split)))

        let lockdown: StringKey = daemon.lockdown.map { $0 ? .dvLockdownOn : .dvLockdownOff } ?? .dvLockdownUnknown
        rows.append(.value(ValueItem(id: "overview.client.lockdown", label: t(.dvLockdownLabel), value: t(lockdown))))
        if daemon.suggestsLockdown {
            // A suggestion, in the plain tone: nothing waits on it, and it is no item of "to do".
            var actions: [ActionItem] = []
            if let app = clientApp {
                actions = [ActionItem(id: "overview.client.lockdown.open", title: t(.btnOpenApp, ["app": app.name]), action: .openApp(path: app.path))]
            }
            rows.append(.note(NoteItem(id: "overview.client.lockdown.suggestion", tone: .neutral, text: t(.dvLockdownSuggestion, client),
                                       actions: actions)))
        }
        return WindowSection(id: "overview.client", title: t(.clientTitle), rows: rows)
    }

    /// What the Apps page says of one protected app, when the client excludes it from its tunnel.
    func daemonAppStatus(_ app: BundleID) -> String? {
        guard let excluded = daemonVPN?.excludedApps, excluded.contains(where: { $0.lowercased() == app.lowercased() }) else { return nil }
        return t(.dvAppExcluded, ["client": daemonVPNName])
    }

    /// The Apps page's note while the split-tunnel list could not be read: nothing is frozen for
    /// that alone, and nothing is claimed either.
    func daemonAppsUnverified(id: String) -> NoteItem? {
        guard let daemon = daemonVPN, daemon.excludedApps == nil, !input.protectedApps.isEmpty else { return nil }
        return NoteItem(id: id, tone: .attention, text: t(.dvAppsUnverified, ["client": daemonVPNName]))
    }
}

// MARK: - The check page and the report

extension Page {
    /// Whether DNS is the daemon's, as far as the helper's lock says: it is the one that sees who
    /// holds port 53 (`DaemonVPNPolicy`), and its lock names a DNS reason or none. `nil` while the
    /// helper has no word on it: it does not answer, protection is off, or the daemon's tunnel
    /// does not carry the traffic.
    var daemonDNSOwned: Bool? {
        guard let daemon = daemonVPN, input.protection.helperReachable, input.protection.enabled, daemon.carriesTraffic else { return nil }
        let holding = input.protection.reasons.flatMap(\.reasons)
        return !(holding.contains(.dnsUnknown) || holding.contains(.dnsOutsideTunnel))
    }

    /// The block of the self-test page and of the copied report, when the client is of this kind.
    var daemonDiagnostics: DaemonVPNDiagnostics? {
        daemonVPN.map { DaemonVPNDiagnostics($0, dnsOwnedByDaemon: daemonDNSOwned, exitEvidence: input.exitEvidence) }
    }

    /// The block as a section of the check page: the heading names the kind, the rest are words.
    func daemonDiagnosticsSection() -> WindowSection? {
        guard let lines = daemonDiagnostics?.lines(language: language) else { return nil }
        return WindowSection(id: "check.daemonvpn", title: t(.dvDiagSection), rows: [
            .text(TextItem(id: "check.daemonvpn.lines", text: lines.joined(separator: "\n"))),
        ])
    }

    /// The environment check's conclusions, for a client of this kind. The check of 0.2.1 words
    /// its advice for the Clash-type clients (turn on TUN, global mode, fake-IP, a DNS server
    /// entered by hand); here the same findings point to what this client has. A DNS server on
    /// this Mac that the helper found to be the daemon's is in order, and says so.
    func daemonEnvironment(_ lines: [EnvironmentLine]) -> [EnvironmentLine] {
        guard daemonVPN != nil else { return lines }
        let client = ["client": daemonVPNName]
        return lines.map { line in
            var line = line
            switch line.id {
            case "vpn":
                if line.text == t(.envVPNTunnel) { line.text = t(.dvEnvTunnel) }
                if line.advice == t(.envAdviceUseTUN) { line.advice = t(.dvEnvConnect, client) }
            case "dns":
                if line.advice == t(.envAdviceUseTUN) {
                    line.advice = t(.dvEnvConnect, client)
                } else if line.text == t(.envDNSLocal), daemonDNSOwned == true {
                    line = EnvironmentLine(id: line.id, verdict: .good, text: t(.dvEnvDNSOwned, client))
                } else if line.advice == t(.envAdviceDNSLocal) || line.advice == t(.envAdviceDNS) {
                    line.advice = t(.dvEnvDNS, client)
                }
            default:
                break
            }
            return line
        }
    }

    /// What "copy report" adds for a client of this kind: the block, after an empty line.
    func daemonReport(_ report: String) -> String {
        guard let lines = daemonDiagnostics?.lines(language: language) else { return report }
        return report + "\n\n" + lines.joined(separator: "\n")
    }
}

extension WindowAction {
    /// Whether the action has a program outside ZoneCloak do something: the VPN's own tool is run
    /// to connect. The macOS layer takes such an action from a click in the window only, never
    /// from `debug press` or any other word of the command line.
    public var runsClientCommand: Bool {
        if case .connectClient = self { return true }
        return false
    }
}

extension AgentHost {
    /// A host that knows no VPN with its own daemon hands back nothing: the exit check goes on
    /// without that evidence after its wait.
    public func readDaemonExit(clientID: String, completion: @escaping (IPAddress?) -> Void) {}
}

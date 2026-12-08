import Foundation

// A VPN with its own daemon, on the agent's side (0.4.0): what the agent read of it, and how that
// reading is put into the terms the lock, the exit check and the window already go by.
//
// The macOS layer runs the client's tool (`DaemonVPNCommand.invocation`) and hands the bytes in;
// everything that decides is here. The mapping onto `ClientObservation`, and why:
// - connected, and the tunnel the daemon names is the interface the default route leaves by: what
//   a Clash-type client says with "global mode, TUN on". The lock adds no client reason, the exit
//   is measured, and the fast thaw works as it does for any client that was read.
// - connected, tunnel not named (or the route not known): global mode with a TUN that is "not
//   said". No client reason and the exit is measured, but nothing that needs the client's word
//   on the tunnel (the fast thaw, the daemon's own exit as evidence) counts.
// - connected, but the route leaves by another interface: the daemon does not speak for this
//   Mac's traffic (another VPN on top). Like a client without an interface: it adds nothing, and
//   the route, DNS and the exit are judged on their own.
// - connecting, disconnecting, disconnected, error: the tunnel is not up: what the lock calls
//   `clientTunOff`. The window words it for this kind, and offers "connect" unless the state is on
//   its way to another one.
// - a protected app excluded from the tunnel (split tunnelling): rules decide per app, and some
//   connections leave directly: what a Clash-type client says with "rule mode", and what the lock
//   calls `clientNotGlobal`. The apps stay frozen until the exclusion is removed.
// - the status unreadable: like a client without an interface. The helper's own DNS rule
//   (`DaemonVPNPolicy`) and a plain exit check still work.
//
// The relay's name, the exit address and the excluded paths stay in memory.

/// What the macOS layer hands in for one read: bytes as the tool printed them, and three facts
/// of this Mac.
public struct DaemonVPNInput: Sendable {
    /// The catalogue id of the client that was asked.
    public var clientID: String
    /// Root's daemon of the client's name is in the process list.
    public var daemonRunning: Bool
    /// The output of each command; `nil` when it was not run (the tool may not be run:
    /// `DaemonVPNCommand.invocation`), did not end in time, ended with an error or printed too much.
    public var status: Data?
    public var splitTunnel: Data?
    public var lockdown: Data?
    /// The interface the route to the internet leaves by, when it is known.
    public var routeInterface: String?
    /// The protected apps as the helper last listed them.
    public var protectedApps: [ProtectedApp]

    public init(clientID: String, daemonRunning: Bool, status: Data?, splitTunnel: Data?, lockdown: Data?, routeInterface: String?,
                protectedApps: [ProtectedApp]) {
        self.clientID = clientID
        self.daemonRunning = daemonRunning
        self.status = status
        self.splitTunnel = splitTunnel
        self.lockdown = lockdown
        self.routeInterface = routeInterface
        self.protectedApps = protectedApps
    }
}

/// What the agent read of a VPN with its own daemon.
public struct DaemonVPNObservation: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public var clientID: String
    public var daemonRunning: Bool
    public var reading: DaemonVPNReading
    /// The tunnel the daemon names is the interface the default route leaves by; `nil` when the
    /// daemon names none or the route is not known.
    public var carriesRoute: Bool?
    /// Lockdown mode (the client's kill switch); `nil` when not known.
    public var lockdown: Bool?
    /// The protected apps the client excludes from its tunnel; `nil` when the list could not be read.
    public var excludedApps: [BundleID]?
    /// Since when (the agent's awake clock, `AgentTime.mono`) the readings have shown `state`;
    /// set by the agent from one reading to the next (`DaemonVPNProbe.carried`), `nil` before.
    public var stateSince: Double?
    /// On its way from one state to another for longer than `DaemonVPNProbe.transitionPatience`:
    /// no longer "one moment", and the user is told to look in the client.
    public var stuck: Bool

    public init(clientID: String, daemonRunning: Bool, reading: DaemonVPNReading, carriesRoute: Bool? = nil, lockdown: Bool? = nil,
                excludedApps: [BundleID]? = nil, stateSince: Double? = nil, stuck: Bool = false) {
        self.clientID = clientID
        self.daemonRunning = daemonRunning
        self.reading = reading
        self.carriesRoute = carriesRoute
        self.lockdown = lockdown
        self.excludedApps = excludedApps
        self.stateSince = stateSince
        self.stuck = stuck
    }

    /// The daemon's state; `nil` when the status could not be read.
    public var state: DaemonVPNState? {
        if case .read(let status) = reading { return status.state }
        return nil
    }

    /// Connected, with the daemon's tunnel carrying the default route.
    public var carriesTraffic: Bool { state == .connected && carriesRoute == true }

    /// The exit address the daemon stands behind: it runs as root's daemon, it is connected, its
    /// tunnel carries the default route, and it says the address it measured is one of its own
    /// exits. Anything less and there is none: this is what the echo's address is compared with
    /// (`ExitFollowEvent.daemonExit`), and what the helper is told as evidence.
    public var vouchedExit: IPAddress? {
        guard daemonRunning, carriesTraffic, case .read(let status) = reading, status.isOwnExit == true else { return nil }
        return status.exitIPv4
    }

    /// Connected with lockdown mode known to be off: worth a suggestion, never a reason.
    public var suggestsLockdown: Bool { state == .connected && lockdown == false }

    public var description: String {
        func known(_ value: Bool?) -> String { value.map { $0 ? "yes" : "no" } ?? "unknown" }
        return "daemon VPN (daemon \(daemonRunning ? "running" : "not running"), state \(state?.rawValue ?? "unreadable"), "
            + "carries the route: \(known(carriesRoute)), lockdown: \(known(lockdown)), "
            + "excluded apps: \(excludedApps.map { String($0.count) } ?? "unreadable")\(stuck ? ", stuck" : ""))"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum DaemonVPNProbe {
    /// The commands of one read, in the order they are run. Never `connect`.
    public static let reads: [DaemonVPNCommand.Kind] = [.status, .splitTunnel, .lockdown]

    /// Seconds a state on its way to another (connecting, disconnecting) may last before the
    /// window stops saying "one moment" and tells the user to open the client: a daemon that does
    /// not arrive would otherwise leave the apps frozen with nothing to do.
    public static let transitionPatience: Double = 30

    /// A new reading, with what the readings before it showed carried on: since when the daemon
    /// has been in its state, and whether it is stuck on its way. The agent calls it on every read
    /// with the reading before and its own awake clock. Another client, another state or no
    /// reading of this kind before starts the time again; a reading of another kind passes as it is.
    public static func carried(_ observation: ClientObservation, from previous: ClientObservation?, at mono: Double) -> ClientObservation {
        guard var daemon = observation.daemonVPN else { return observation }
        if let before = previous?.daemonVPN, before.clientID == daemon.clientID, before.state == daemon.state,
           let since = before.stateSince, since <= mono {
            daemon.stateSince = since
        } else {
            daemon.stateSince = mono
        }
        daemon.stuck = daemon.state?.isTransition == true && mono - (daemon.stateSince ?? mono) > transitionPatience
        var out = observation
        out.daemonVPN = daemon
        return out
    }

    /// The client of this kind to ask, of those discovery recognised: the first in catalogue order.
    public static func client(among running: [KnownClient]) -> KnownClient? {
        running.first { $0.daemon != nil }
    }

    /// One read, from the tool's bytes and this Mac's facts.
    public static func observe(_ input: DaemonVPNInput) -> DaemonVPNObservation {
        let reading = input.status.map(DaemonVPNStatus.parse) ?? .unreadable
        var observation = DaemonVPNObservation(clientID: input.clientID, daemonRunning: input.daemonRunning, reading: reading)
        if case .read(let status) = reading {
            if let tunnel = status.tunnelInterface, let route = input.routeInterface, !route.isEmpty {
                observation.carriesRoute = tunnel == route
            }
            observation.lockdown = status.lockedDown
        }
        // The command made for the question goes before a field of the status.
        if let word = input.lockdown.flatMap(DaemonVPNStatus.parseLockdown) { observation.lockdown = word }
        observation.excludedApps = input.splitTunnel.flatMap(DaemonVPNStatus.parseSplitTunnel).map {
            DaemonVPNStatus.excludedApps($0, among: input.protectedApps)
        }
        return observation
    }

    /// The reading in the lock's terms (see the top of this file).
    public static func status(of observation: DaemonVPNObservation) -> ClientObservation.Status {
        guard case .read(let status) = observation.reading else { return .noInterface }
        // An exclusion counts whatever the state: connected next, it would let the app out directly.
        let mode: ClientMode = observation.excludedApps?.isEmpty == false ? .rule : .global
        func read(tun: Bool?, device: String?, node: String?) -> ClientObservation.Status {
            .read(ClientState(mode: mode, tunEnabled: tun, tunDevice: device, globalNode: node), core: .daemonVPN,
                  clientID: observation.clientID, source: .daemonTool)
        }
        switch status.state {
        case .connected:
            switch observation.carriesRoute {
            case true?: return read(tun: true, device: status.tunnelInterface, node: status.relay)
            case false?: return .noInterface
            case nil: return read(tun: nil, device: nil, node: status.relay)
            }
        case .connecting, .disconnecting, .disconnected, .error:
            return read(tun: false, device: nil, node: nil)
        }
    }

    /// What the agent says of the VPN client, from both kinds of reading: `clashType` is what
    /// `ClientProbe.examine` made of the controllers, `daemon` the reading of a VPN with its own
    /// daemon when one was recognised. The daemon's word goes first while its tunnel carries the
    /// default route: whatever else answers does not carry it. Otherwise a controller that was
    /// read stands (`examine` has already set aside those that carry nothing), and with none the
    /// daemon's reading does, connected or not.
    public static func combine(clashType: ClientObservation, daemon: DaemonVPNObservation?) -> ClientObservation {
        guard let daemon = daemon else { return clashType }
        if case .read = clashType.status, !daemon.carriesTraffic { return clashType }
        return ClientObservation(running: clashType.running, status: status(of: daemon), daemonVPN: daemon)
    }
}

// MARK: - Advice

extension DaemonVPNProbe {
    /// The advice for a VPN of this kind, from the advice the reasons gave. What cannot be
    /// followed with such a client (turn on TUN, switch to global mode, fake-IP, a DNS server set
    /// by hand: the daemon rewrites the system DNS on every service) is replaced by the step that
    /// can: connect, or take the app out of the split-tunnel list, or leave DNS and IPv6 to the
    /// client. While the daemon is on its way from one state to another there is nothing to do
    /// about the tunnel yet, for `transitionPatience` seconds; after that, and in the error state,
    /// the step is to open the client: in the error state it blocks all traffic (not logged in, no
    /// server that matches its settings) and connecting again is what put it there. The rest is
    /// passed on as it is; the window words it for this kind.
    public static func adapt(_ advice: [Advice], for daemon: DaemonVPNObservation) -> [Advice] {
        var out: [Advice] = []
        func add(_ item: Advice) { if !out.contains(item) { out.append(item) } }
        let excluded = daemon.excludedApps ?? []
        for item in advice {
            switch item {
            case .switchClientToGlobal where !excluded.isEmpty:
                // The one way this kind is "not global": a protected app is excluded.
                add(.includeInTunnel(excluded))
            case .connectVPN, .turnOnTUN, .switchClientToGlobal:
                if daemon.state == .error || daemon.stuck {
                    add(.openDaemonVPN)
                } else if daemon.state?.isTransition != true {
                    add(.connectDaemonVPN)
                }
            case .enableFakeIP, .routeDNSThroughVPN:
                add(.useDaemonVPNDNS)
            case .routeIPv6ThroughVPN:
                add(.enableDaemonVPNIPv6)
            default:
                add(item)
            }
        }
        if !excluded.isEmpty { add(.includeInTunnel(excluded)) }
        return out
    }

    /// The advice that never applies to a client of this kind. A test walks every lock reason and
    /// finds none of these.
    static let neverForDaemonVPN: [Advice] = [.connectVPN, .turnOnTUN, .switchClientToGlobal, .enableFakeIP, .routeDNSThroughVPN,
                                              .routeIPv6ThroughVPN]
}

// MARK: - Diagnostics

/// The block of the self-test and of "copy report" for a VPN of this kind: yes, no and the state's
/// word, and nothing else (no address, no relay, no path, no app).
public struct DaemonVPNDiagnostics: Equatable, Sendable {
    public var clientID: String
    public var daemonRunning: Bool
    public var statusReadable: Bool
    public var state: DaemonVPNState?
    public var tunnelMatchesRoute: Bool?
    /// As root sees it (`DaemonVPNHelperFacts.resolverOwnerIsDaemon`); `nil` when the helper did not say.
    public var dnsOwnedByDaemon: Bool?
    /// The daemon's own exit address is the one the last exit check saw; `nil` when no exit was measured.
    public var exitAddressMatches: Bool?
    public var splitTunnelReadable: Bool

    /// - Parameters:
    ///   - dnsOwnedByDaemon: the helper's word, when it gave one.
    ///   - exitEvidence: the evidence of the exit the agent submitted last (`ProtectionAgent.exitEvidence`).
    public init(_ observation: DaemonVPNObservation, dnsOwnedByDaemon: Bool?, exitEvidence: ExitProposalSubmission.Evidence?) {
        clientID = observation.clientID
        daemonRunning = observation.daemonRunning
        statusReadable = observation.state != nil
        state = observation.state
        tunnelMatchesRoute = observation.carriesRoute
        self.dnsOwnedByDaemon = dnsOwnedByDaemon
        exitAddressMatches = exitEvidence.map { $0 == .daemonExit }
        splitTunnelReadable = observation.excludedApps != nil
    }

    /// The lines of the block, the heading first.
    public func lines(language: Language) -> [String] {
        func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String { Strings.text(key, language, parameters) }
        func word(_ value: Bool?) -> String { t(value.map { $0 ? .dvYes : .dvNo } ?? .dvUnknown) }
        let name = ClientCatalog.daemonVPN(id: clientID)?.name ?? t(.adYourClient)
        return [
            t(.dvDiagTitle, ["client": name]),
            t(.dvDiagDaemon, ["value": word(daemonRunning)]),
            t(.dvDiagStatus, ["value": word(statusReadable)]),
            t(.dvDiagState, ["value": state?.rawValue ?? t(.dvUnknown)]),
            t(.dvDiagRoute, ["value": word(tunnelMatchesRoute)]),
            t(.dvDiagDNS, ["value": word(dnsOwnedByDaemon)]),
            t(.dvDiagExit, ["value": word(exitAddressMatches)]),
            t(.dvDiagSplit, ["value": word(splitTunnelReadable)]),
        ]
    }
}

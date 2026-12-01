import Foundation

// What the agent's window shows about the protection (0.3.0, spec v2 §4, the Overview's
// "Protection"): whether the protected apps run under a verified disguise or are frozen, why, what
// the user can do about each reason, and what this Mac shows whatever is done.
//
// It is built from what the helper last said (`HelperStatus`; nil while it does not answer) and
// from the agent's own view: the VPN client as it read it, its exit measurement, its DNS probe and
// how long the helper has been silent. The helper's lock is the authority on frozen and why; the
// agent's own view adds advice the helper may not have heard of yet (a client switched to rule
// mode a second ago). A helper that has not answered for `helperSilenceLimit` seconds is taken
// for gone: the agent freezes the protected apps itself, as their own user may (spec v2 §4), and
// the window says how to let the helper run again.
//
// No strings: the window maps each enum to its words and to the one-click way where there is
// one. Nothing here prints a zone, a node or an app.

/// One thing the user can do, for the window to put into words and a button.
public enum Advice: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The system helper does not answer: allow it in System Settings → Login Items.
    case enableHelperInLoginItems
    /// ZoneCloak's agent is not running as a login item: allow it, or the apps freeze whenever it
    /// is not running (nobody measures the exit then).
    case enableAgentInLoginItems
    /// The ZoneCloak that talks to the helper is not the build the installer recorded: install again.
    case reinstall
    /// The exit is this Mac's own network, or the system proxy points at a client that is not
    /// running: connect the VPN client (TUN on, global mode).
    case connectVPN
    /// Traffic does not go through the VPN's tunnel: connect the client with its TUN mode on.
    case turnOnTUN
    /// The client is in rule or direct mode, or its GLOBAL group ends at DIRECT: switch it to global
    /// mode with a node.
    case switchClientToGlobal
    /// The client resolves names outside the VPN: turn on its fake-IP mode (or respect-rules).
    case enableFakeIP
    /// DNS queries reach a server outside the tunnel (routed or bound to Wi-Fi): let the client
    /// take over DNS (its DNS hijack, or the Wi-Fi DNS set to the client).
    case routeDNSThroughVPN
    /// IPv6 traffic leaves outside the tunnel and ZoneCloak could not turn IPv6 off on this
    /// network: turn on IPv6 in the client's TUN settings.
    case routeIPv6ThroughVPN
    /// The exit flips between regions: pin one node rather than a group that picks by latency.
    case pinOneNode
    /// The location services did not agree on the exit's zone, and the address is not looked up
    /// again for an hour: choose another node, or set the zone by hand.
    case chooseAnotherNode
    /// Following stopped after too many region changes: an administrator says to follow again.
    case followAgain
    /// Location Services are on (or the automatic time zone, which needs them): Privacy & Security
    /// → Location Services.
    case turnOffLocationServices
    /// These apps keep the zone they started with (a runtime that reads it once, or apps that were
    /// running at the first switch): restart them.
    case restartApps([BundleID])

    /// The order they are shown in: what keeps everything frozen first, the apps to restart last.
    var rank: Int {
        switch self {
        case .enableHelperInLoginItems: return 0
        case .enableAgentInLoginItems: return 1
        case .reinstall: return 2
        case .connectVPN: return 3
        case .turnOnTUN: return 4
        case .switchClientToGlobal: return 5
        case .enableFakeIP: return 6
        case .routeDNSThroughVPN: return 7
        case .routeIPv6ThroughVPN: return 8
        case .pinOneNode: return 9
        case .chooseAnotherNode: return 10
        case .followAgain: return 11
        case .turnOffLocationServices: return 12
        case .restartApps: return 13
        }
    }

    public var description: String {
        switch self {
        case .enableHelperInLoginItems: return "enable the helper in Login Items"
        case .enableAgentInLoginItems: return "enable the agent in Login Items"
        case .reinstall: return "reinstall"
        case .connectVPN: return "connect the VPN"
        case .turnOnTUN: return "turn on TUN"
        case .switchClientToGlobal: return "switch the client to global mode"
        case .enableFakeIP: return "enable fake-IP DNS"
        case .routeDNSThroughVPN: return "route DNS through the VPN"
        case .routeIPv6ThroughVPN: return "route IPv6 through the VPN"
        case .pinOneNode: return "pin one node"
        case .chooseAnotherNode: return "choose another node"
        case .followAgain: return "follow again"
        case .turnOffLocationServices: return "turn off Location Services"
        case .restartApps(let apps): return "restart \(apps.count) apps"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The protection as the window shows it.
public struct ProtectionSnapshot: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Reasons of one kind, in the order of `LockReason`.
    public struct ReasonGroup: Equatable, Sendable {
        public var kind: LockReasonKind
        public var reasons: [LockReason]

        public init(kind: LockReasonKind, reasons: [LockReason]) {
            self.kind = kind
            self.reasons = reasons
        }
    }

    /// How long the helper may not answer before the agent takes it for gone and freezes the
    /// protected apps itself.
    public static let helperSilenceLimit: Double = 15

    /// The helper answers.
    public let helperReachable: Bool
    /// The helper has not answered for the limit: the agent freezes the protected apps itself
    /// (unless the helper last said protection was off).
    public let agentFreezes: Bool
    /// Protection is on, as the helper last said (in this run of the agent, or as the agent kept
    /// it on disk: `enabledBefore`); taken as on when it never did.
    public let enabled: Bool
    /// The protected apps are stopped: by the helper's lock, or by the agent while the helper is gone.
    public let frozen: Bool
    /// The helper answers, protection is on and its lock lets the apps run: they run under a
    /// verified disguise.
    public let isProtected: Bool
    /// Why the helper's lock holds, kind by kind in the order of `LockReasonKind`. Empty while
    /// frozen only during the thaw delay, and while the helper does not answer.
    public let reasons: [ReasonGroup]
    /// What the user can do, most pressing first, each once.
    public let whatToDo: [Advice]
    /// What this Mac shows whatever is done, in the order of `CannotHide`.
    public let cannotHide: [CannotHide]
    /// Each fix and where it stands, as the helper last said.
    public let fixes: [FixID: FixStatus]
    /// The agent's own exit measurement.
    public let exit: ExitFollowStatus
    /// The exit as the helper composed it; `nil` while the helper does not answer.
    public let helperExit: ExitState?

    /// - Parameters:
    ///   - helper: the helper's last status; `nil` when it has not answered.
    ///   - client: what the agent read of the VPN client; `nil` when it did not look.
    ///   - exit: the agent's exit following.
    ///   - dnsFakeIP: the agent's DNS probe (`AgentReport.dnsFakeIP`).
    ///   - helperSilentFor: seconds since the helper last answered (since the agent began asking,
    ///     when it never did); `nil` while it answers.
    ///   - agentIsLoginItem: whether the agent runs as the login item the installer set up
    ///     (`ZC_STARTED_BY`); `nil` when not known.
    ///   - appsToRestart: the protected apps the agent found keeping the zone they started with.
    public init(helper: HelperStatus?, client: ClientObservation?, exit: ExitFollowStatus, dnsFakeIP: Bool?, helperSilentFor: Double?,
                agentIsLoginItem: Bool? = nil, appsToRestart: [BundleID] = [], enabledBefore: Bool? = nil) {
        // A silence that is no number is taken for a long one.
        let longSilent = helperSilentFor.map { !($0 < ProtectionSnapshot.helperSilenceLimit) } ?? (helper == nil)
        let reachable = helper != nil && !longSilent
        let enabled = helper?.enabled ?? enabledBefore ?? true
        helperReachable = reachable
        self.enabled = enabled
        agentFreezes = longSilent && enabled
        frozen = reachable ? helper?.lock.frozen == true : agentFreezes
        isProtected = reachable && enabled && !frozen
        let lockReasons = reachable ? helper?.lock.reasons ?? [] : []
        reasons = LockReasonKind.allCases.compactMap { kind in
            let ofKind = lockReasons.filter { $0.kind == kind }
            return ofKind.isEmpty ? nil : ReasonGroup(kind: kind, reasons: ofKind)
        }
        cannotHide = CannotHide.ordered((helper?.cannotHide ?? []) + [.unifiedLogOffsets])
        fixes = helper?.fixes ?? [:]
        self.exit = exit
        helperExit = reachable ? helper?.exit : nil

        var advice: [Advice] = []
        func add(_ item: Advice) { if !advice.contains(item) { advice.append(item) } }
        if longSilent { add(.enableHelperInLoginItems) }
        if agentIsLoginItem == false { add(.enableAgentInLoginItems) }
        if enabled {
            // DNS or IPv6 outside the tunnel is only worth its own advice while the tunnel itself
            // carries the traffic: when the VPN is down, connecting it is the one thing to do.
            let tunnelMissing = lockReasons.contains { [.offline, .noTunnel, .proxyOnly, .proxyNotListening, .automaticProxy,
                                                        .routeUnknown, .clientTunOff, .exitDirect].contains($0) }
            for reason in lockReasons {
                switch reason {
                case .locationServicesOn, .automaticZoneOn: add(.turnOffLocationServices)
                case .clientNotGlobal: add(.switchClientToGlobal)
                case .clientTunOff, .noTunnel, .proxyOnly, .automaticProxy: add(.turnOnTUN)
                case .exitDirect, .proxyNotListening: add(.connectVPN)
                case .dnsOutsideTunnel where !tunnelMissing: add(.routeDNSThroughVPN)
                // The helper turns IPv6 off itself where it can; the advice is for where it cannot.
                case .ipv6OutsideTunnel where !tunnelMissing && helper?.fixes[.ipv6OffOnPhysical] != .applied:
                    add(.routeIPv6ThroughVPN)
                case .dnsUnknown where dnsFakeIP != true: add(.enableFakeIP)
                case .exitUnstable: add(.pinOneNode)
                case .exitStoppedFollowing: add(.followAgain)
                case .agentSilent: add(.enableAgentInLoginItems)
                case .agentNotRegistered: add(.reinstall)
                default: break
                }
            }
            // The agent's own reading may be newer than the helper's last decision.
            if case .read(let state, _, _, _)? = client?.status {
                if state.mode != .global || state.globalEndsDirect { add(.switchClientToGlobal) }
                if state.tunEnabled == false { add(.turnOnTUN) }
            }
            if exit == .unstable { add(.pinOneNode) }
            if exit == .failed(.noAgreement) { add(.chooseAnotherNode) }
            if exit == .stoppedFollowing || (reachable && helper?.following == .stopped) { add(.followAgain) }
        }
        let restart = Array(Set(appsToRestart)).sorted()
        if !restart.isEmpty { add(.restartApps(restart)) }
        whatToDo = advice.sorted { $0.rank < $1.rank }
    }

    public var description: String {
        let state = isProtected ? "protected" : !enabled ? "off" : frozen ? (agentFreezes ? "frozen by the agent" : "frozen") : "not protected"
        return "protection (\(state); helper \(helperReachable ? "answers" : "does not answer"); "
            + "reasons [\(reasons.flatMap(\.reasons).map(\.rawValue).joined(separator: ", "))]; "
            + "advice [\(whatToDo.map(\.description).joined(separator: ", "))])"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

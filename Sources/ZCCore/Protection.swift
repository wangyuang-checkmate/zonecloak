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
    /// This copy of ZoneCloak was never installed (no system helper: opened from the downloaded
    /// archive, for example): run the install command (field review INST-1).
    case install
    /// The system helper does not answer: allow it in System Settings → Login Items.
    case enableHelperInLoginItems
    /// ZoneCloak's agent is not running as a login item: allow it, or the apps freeze whenever it
    /// is not running (nobody measures the exit then). Since 0.4.1 given when launchd's listing
    /// says the job is switched off (`LaunchPolicy.JobStanding.switchedOff`), or when the helper
    /// says it has not heard from the agent (`LockReason.agentSilent`).
    case enableAgentInLoginItems
    /// The job that keeps the agent running is switched on, and launchd does not run it: it is not
    /// loaded, or launchd refused to start it (0.4.1). Log out and in again; when that does not
    /// help, run the install command again.
    case agentJobNotRunning
    /// The job that keeps the agent running is missing (no job file, or its program is gone): run
    /// the install command again (0.4.1).
    case restoreAgentJob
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
    /// The exit flips between regions, or its address is another one every time it is looked at:
    /// pin one node rather than a group that picks by latency or spreads the load.
    case pinOneNode
    /// The exit could not be located: the location services did not agree on its zone (the
    /// address is not looked up again for an hour) or did not answer through this node. Choose
    /// another node; Check Now asks again. A zone set by hand does not help: the apps run only on
    /// a measured exit (field review LOCK-3).
    case chooseAnotherNode
    /// The agent measured and located the exit, and the system helper did not take it, again: it
    /// is in this Mac's own time zone and nothing showed the check went through a node (field
    /// review LOCK-4, VC-7). Choose a node in another region.
    case exitNotTaken
    /// Something keeps setting the system time zone back, and ZoneCloak waits before it puts the
    /// zone back again: turn off "Set time zone automatically" (and Location Services), and do not
    /// change the zone by hand (field review HELPER-SIP-3, LOCK-5).
    case stopZoneChanges
    /// Following stopped after too many region changes: an administrator says to follow again.
    case followAgain
    /// Location Services are on (or the automatic time zone, which needs them): Privacy & Security
    /// → Location Services.
    case turnOffLocationServices
    /// These apps keep the zone they started with (a runtime that reads it once, or apps that were
    /// running at the first switch): restart them.
    case restartApps([BundleID])
    // For a VPN with its own daemon (`DaemonVPNProbe.adapt`), in place of what cannot be followed there.
    /// The VPN is not connected (or its tunnel does not carry the traffic): connect it.
    case connectDaemonVPN
    /// These protected apps are excluded from the VPN's tunnel (split tunnelling): take them out
    /// of that list.
    case includeInTunnel([BundleID])
    /// DNS is not known to go through the VPN: let the VPN use its own DNS (no custom server, no
    /// other program answering DNS on this Mac).
    case useDaemonVPNDNS
    /// IPv6 leaves outside the tunnel and ZoneCloak could not turn it off: turn on IPv6 in the VPN.
    case enableDaemonVPNIPv6
    /// The VPN blocks all traffic (its error state: not logged in, no server), or has been on its
    /// way from one state to another for too long: open it, where it says what is wrong.
    case openDaemonVPN

    /// The order they are shown in: what keeps everything frozen first, the apps to restart last.
    var rank: Int {
        switch self {
        case .install: return 0
        case .enableHelperInLoginItems: return 1
        case .enableAgentInLoginItems: return 2
        case .agentJobNotRunning: return 3
        case .restoreAgentJob: return 4
        case .reinstall: return 5
        case .connectVPN, .connectDaemonVPN, .openDaemonVPN: return 6
        case .turnOnTUN: return 7
        case .switchClientToGlobal, .includeInTunnel: return 8
        case .enableFakeIP: return 9
        case .routeDNSThroughVPN, .useDaemonVPNDNS: return 10
        case .routeIPv6ThroughVPN, .enableDaemonVPNIPv6: return 11
        case .pinOneNode: return 12
        case .chooseAnotherNode: return 13
        case .exitNotTaken: return 14
        case .followAgain: return 15
        case .turnOffLocationServices: return 16
        case .stopZoneChanges: return 17
        case .restartApps: return 18
        }
    }

    public var description: String {
        switch self {
        case .install: return "install"
        case .enableHelperInLoginItems: return "enable the helper in Login Items"
        case .enableAgentInLoginItems: return "enable the agent in Login Items"
        case .agentJobNotRunning: return "the agent's launchd job does not run"
        case .restoreAgentJob: return "the agent's launchd job is missing"
        case .reinstall: return "reinstall"
        case .connectVPN: return "connect the VPN"
        case .turnOnTUN: return "turn on TUN"
        case .switchClientToGlobal: return "switch the client to global mode"
        case .enableFakeIP: return "enable fake-IP DNS"
        case .routeDNSThroughVPN: return "route DNS through the VPN"
        case .routeIPv6ThroughVPN: return "route IPv6 through the VPN"
        case .pinOneNode: return "pin one node"
        case .chooseAnotherNode: return "choose another node"
        case .exitNotTaken: return "the exit was not taken"
        case .stopZoneChanges: return "stop changing the zone"
        case .followAgain: return "follow again"
        case .turnOffLocationServices: return "turn off Location Services"
        case .restartApps(let apps): return "restart \(apps.count) apps"
        case .connectDaemonVPN: return "connect the VPN's daemon"
        case .includeInTunnel(let apps): return "take \(apps.count) apps out of the split tunnel"
        case .useDaemonVPNDNS: return "let the VPN use its own DNS"
        case .enableDaemonVPNIPv6: return "turn on IPv6 in the VPN"
        case .openDaemonVPN: return "open the VPN: it blocks the network or does not arrive"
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
    /// The helper has not answered for the limit (or never did).
    public let helperLongSilent: Bool
    /// Whether this copy is installed with its system helper (the helper's public pin file is
    /// there); `nil` when not known. A copy opened from the downloaded archive is not.
    public let helperInstalled: Bool?
    /// The helper has not answered for the limit and the agent holds apps to freeze: it freezes
    /// them itself (unless the helper last said protection was off). With no app to hold, nothing
    /// is frozen and nothing is said to be (field review CI-6, W7).
    public let agentFreezes: Bool
    /// Protection is on, as the helper last said (in this run of the agent, or as the agent kept
    /// it on disk: `enabledBefore`); taken as on when it never did.
    public let enabled: Bool
    /// The protected apps are stopped: by the helper's lock, or by the agent while the helper is gone.
    public let frozen: Bool
    /// The helper answers, protection is on, its lock lets the apps run and the session is not
    /// ending: they run under a verified disguise. While the session ends the lock is suspended:
    /// it lets the apps run and has verified nothing (field review LOCK-7).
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
    /// The session is ending (as the helper says): the lock is suspended for up to three minutes,
    /// whatever it shows (field review LOCK-6).
    public let sessionEnding: Bool
    /// The agent's measuring is allowed by the helper's word: it answers, protection is on, the
    /// session is not ending, and its lock names no network reason (`ProtectionAgent.pathClear`).
    /// The window tells a check that cannot run from one that runs (field review CI-4).
    public let pathClear: Bool
    /// A check of the VPN location the user asked for (0.4.4): running from the click until its
    /// answer, the answers so far, and the clicks that could not start one
    /// (`ProtectionAgent.manualCheck`). Set by the agent after the rest is made.
    public var manualCheck = ManualExitCheck()
    /// The agent itself heard that the user's session is ending (`ProtectionAgent.sessionEnding`),
    /// whether or not the helper says so yet (`sessionEnding` is the helper's word, which comes a
    /// step later or not at all). Set by the agent after the rest is made. Nothing is told while
    /// it holds (`NotificationFacts.sessionEnding`), and no check by hand can start.
    public var agentSessionEnding = false

    /// - Parameters:
    ///   - helper: the helper's last status; `nil` when it has not answered.
    ///   - client: what the agent read of the VPN client; `nil` when it did not look.
    ///   - exit: the agent's exit following.
    ///   - dnsFakeIP: the agent's DNS probe (`AgentReport.dnsFakeIP`).
    ///   - helperSilentFor: seconds since the helper last answered (since the agent began asking,
    ///     when it never did); `nil` while it answers.
    ///   - agentJob: where launchd's job for the agent stands, as the agent last measured it
    ///     (`LaunchPolicy.JobStanding`); `nil` when not known.
    ///   - appsToRestart: the protected apps the agent found keeping the zone they started with.
    ///   - agentHoldsApps: whether the agent holds apps it would freeze itself (the helper's last
    ///     list or the one it kept, or a freeze of its own under way).
    ///   - helperInstalled: whether this copy is installed with its system helper; `nil` when not known.
    ///   - exitNotTaken: the agent's located exit was submitted again and the helper refused it.
    ///   - exitKeepsMoving: check after check ended with the exit's address changing while it was
    ///     looked at (`ExitFollowState.keepsMoving`): not a passing thing any more.
    public init(helper: HelperStatus?, client: ClientObservation?, exit: ExitFollowStatus, dnsFakeIP: Bool?, helperSilentFor: Double?,
                agentJob: LaunchPolicy.JobStanding? = nil, appsToRestart: [BundleID] = [], enabledBefore: Bool? = nil, agentHoldsApps: Bool = true,
                helperInstalled: Bool? = nil, exitNotTaken: Bool = false, exitKeepsMoving: Bool = false) {
        // A silence that is no number is taken for a long one.
        let longSilent = helperSilentFor.map { !($0 < ProtectionSnapshot.helperSilenceLimit) } ?? (helper == nil)
        let reachable = helper != nil && !longSilent
        let enabled = helper?.enabled ?? enabledBefore ?? true
        let notInstalled = helperInstalled == false
        helperReachable = reachable
        helperLongSilent = longSilent
        self.helperInstalled = helperInstalled
        self.enabled = enabled
        // A copy that is not installed holds nothing; it says so, and freezes nothing (the agent's
        // own freeze goes by the same word: `ProtectionAgent.decideOwnFreeze`).
        agentFreezes = longSilent && enabled && agentHoldsApps && !notInstalled
        frozen = reachable ? helper?.lock.frozen == true : agentFreezes
        sessionEnding = reachable && helper?.sessionEnding == true
        isProtected = reachable && enabled && !frozen && !sessionEnding
        let lockReasons = reachable ? helper?.lock.reasons ?? [] : []
        pathClear = reachable && enabled && !sessionEnding && !lockReasons.contains { $0.kind == .network }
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
        // Not installed: installing is the one thing to do; the Login Items it would point to do
        // not exist (field review INST-1).
        if notInstalled {
            add(.install)
            whatToDo = advice
            return
        }
        if longSilent { add(.enableHelperInLoginItems) }
        // What launchd's job measured says (U15.1 A): the switch in Login Items only when the
        // listing says it is off; a job that is on and does not run, or is missing, has a step of
        // its own; a job that runs the agent, or takes over from this process, or cannot be read,
        // asks for nothing.
        switch agentJob {
        case .switchedOff?: add(.enableAgentInLoginItems)
        case .notLoaded?, .refused?: add(.agentJobNotRunning)
        case .noJobFile?: add(.restoreAgentJob)
        case .isTheJob?, .handingOver?, .unknown?, nil: break
        }
        if enabled {
            // DNS or IPv6 outside the tunnel is only worth its own advice while the tunnel itself
            // carries the traffic: when the VPN is down, connecting it is the one thing to do.
            let tunnelMissing = lockReasons.contains { [.offline, .noTunnel, .proxyOnly, .proxyNotListening, .automaticProxy,
                                                        .routeUnknown, .clientTunOff, .exitDirect].contains($0) }
            // Every reason that can last has a step the user can take (field review W1, LOCK-1):
            // a frozen Overview with nothing to do is a dead end.
            for reason in lockReasons {
                switch reason {
                case .locationServicesOn, .automaticZoneOn, .locationServicesUnreadable, .automaticZoneUnreadable:
                    add(.turnOffLocationServices)
                case .clientNotGlobal: add(.switchClientToGlobal)
                case .clientTunOff, .noTunnel, .proxyOnly, .automaticProxy, .routeUnknown: add(.turnOnTUN)
                case .exitDirect, .proxyNotListening: add(.connectVPN)
                case .dnsOutsideTunnel where !tunnelMissing: add(.routeDNSThroughVPN)
                // A program on this Mac answers DNS: in fake-IP mode it would have passed, so it
                // answered for real (fake-IP is the step), or it has not been probed yet (pointing
                // the system DNS into the tunnel always works).
                case .dnsUnknown where !tunnelMissing: add(dnsFakeIP == false ? .enableFakeIP : .routeDNSThroughVPN)
                // The helper turns IPv6 off itself where it can; the advice is for where it cannot.
                case .ipv6OutsideTunnel where !tunnelMissing && helper?.fixes[.ipv6OffOnPhysical] != .applied:
                    add(.routeIPv6ThroughVPN)
                case .ipv6Unknown where !tunnelMissing: add(.routeIPv6ThroughVPN)
                case .exitUnstable: add(.pinOneNode)
                case .exitStoppedFollowing: add(.followAgain)
                case .agentSilent: add(.enableAgentInLoginItems)
                case .agentNotRegistered: add(.reinstall)
                case .zoneMismatch where helper?.zoneGuardAlarm == true: add(.stopZoneChanges)
                default: break
                }
            }
            // The agent's own reading may be newer than the helper's last decision.
            if case .read(let state, _, _, _)? = client?.status {
                if state.mode != .global || state.globalEndsDirect { add(.switchClientToGlobal) }
                if state.tunEnabled == false { add(.turnOnTUN) }
            }
            // One check that saw the exit move is settled by the next. Check after check, it is a
            // group that sends each connection through another node: nothing ever locates such an
            // exit, and choosing one node is the step (field review LOCK-4).
            if exit == .unstable || (exitKeepsMoving && exit == .failed(.exitMoved)) { add(.pinOneNode) }
            if exit == .failed(.noAgreement) || exit == .failed(.unreachable) { add(.chooseAnotherNode) }
            if exitNotTaken { add(.exitNotTaken) }
            if exit == .stoppedFollowing || (reachable && helper?.following == .stopped) { add(.followAgain) }
            // A VPN with its own daemon has no TUN switch, no global mode and no fake-IP: what
            // cannot be followed there gives way to what can.
            if let daemon = client?.daemonVPN { advice = DaemonVPNProbe.adapt(advice, for: daemon) }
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

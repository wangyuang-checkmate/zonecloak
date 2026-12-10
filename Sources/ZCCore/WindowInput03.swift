import Foundation

// What the 0.3.0 window and status menu are built from (spec v2 §4). The agent (the app) makes one
// `WindowInput03` from what it knows: the protection as `ProtectionSnapshot` says it, the helper's
// last status, what it read of the VPN client, its own fixes, the environment check and the
// helper's self-test. The window adds the apps it found on this Mac. `WindowModel.build` and
// `MenuModel.build(_:)` take nothing else, so every page and the menu can be tested without a Mac.
//
// Privacy, as for everything the window shows: the only zones in here are the zone the helper set
// (`HelperStatus.acceptedZone`, which every app reads as the system zone anyway) and the exit's
// zone as the helper composed it. The client's node, addresses and the real zone are not in here,
// and the window is built so that a zone the agent measured but the helper did not accept (which
// may be the real one) is never shown.

/// One read-only check of the system helper's self-test (spec v2 §1). The helper reads, and never
/// writes: whether System Integrity Protection is on, the zones `systemsetup` lists, who answers
/// DNS on this Mac, the Preboot copy of the zone, Location Services and the automatic time zone as
/// root, and how the agent is signed.
public enum SelfTestCheck: String, CaseIterable, Codable, Sendable {
    /// System Integrity Protection is fully on (`csrutil status`).
    case systemIntegrity
    /// `systemsetup -listtimezones` answers as root: the helper's way of setting the zone works.
    case zoneList
    /// The loopback DNS listener, when there is one, is a VPN client's core (by code identity).
    case resolver
    /// The Preboot volume's copy of the zone can be read and names the zone the link names.
    case preboot
    /// Location Services can be read as root.
    case locationServices
    /// The automatic time zone can be read as root.
    case automaticZone
    /// The agent is signed with the hardened runtime and none of the exception entitlements.
    case agentSigning
}

/// How one self-test check came out.
public enum SelfTestVerdict: String, CaseIterable, Codable, Sendable {
    case pass
    /// Not a failure of the helper, but something to know (SIP off, a stale Preboot copy).
    case attention
    case fail
    /// The helper could not tell.
    case unknown
}

/// The self-test's result: one verdict per check the helper ran, nothing more (no zone, no path).
public struct SelfTestReport: Equatable, Sendable {
    public var results: [SelfTestCheck: SelfTestVerdict]

    public init(results: [SelfTestCheck: SelfTestVerdict]) {
        self.results = results
    }

    /// Every check passed (and there was at least one).
    public var passed: Bool { !results.isEmpty && results.values.allSatisfy { $0 == .pass } }
}

/// The self-test as the window shows it.
public enum SelfTestState: Equatable, Sendable {
    case never
    case running
    case finished(SelfTestReport)
    /// The helper gave no result (it did not answer, or answered with nothing the agent could read).
    case failed
}

/// Where in System Settings a one-click way leads. The window never opens anything else of
/// System Settings.
public enum SettingsPane: String, CaseIterable, Sendable {
    /// General → Login Items & Extensions, where the helper and the agent are allowed to run.
    /// Opened with `SMAppService.openSystemSettingsLoginItems()` (macOS 13), not by an address.
    case loginItems
    /// Privacy & Security → Location Services.
    case locationServices

    /// The address that opens the pane, for the panes opened by address. Location Services has no
    /// API of its own; this address is the one System Settings has answered to since macOS 13
    /// [需核实: not in Apple's documentation; check on macOS 15, 26 and 27].
    public var address: String? {
        switch self {
        case .loginItems: return nil
        case .locationServices: return "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices"
        }
    }
}

/// How the agent answered something the window asked of it. The helper says only accepted,
/// refused or needs an administrator, never why (`HelperReply`); the window says no more.
public enum WindowAnswer: Equatable, Sendable {
    /// Done (the helper accepted the request; the agent did what was asked).
    case done
    /// The helper turned it down.
    case refused
    /// No administrator approved it: the dialog was cancelled, or the password was not an
    /// administrator's (`HelperReply.needsAdmin`).
    case notAuthorized
    /// The helper did not answer in time, or the connection to it failed.
    case unreachable
    /// A command of the command line was carried out; this is its answer, as it would print it.
    case text(exitCode: Int32, output: String)
    /// The agent was to put launchd's job back (0.4.2, `WindowModel.restoreAnswer`): what became
    /// of the file once it was back, or `nil` when it was not put back.
    case jobRestore(AgentJobRestore.Loading?)
    /// The saved Wi‑Fi networks the helper listed (0.4.5), for the list in the window only.
    case savedWiFi([SavedWiFiNetwork])
    /// The helper forgot this many of the networks asked for, and not that many (0.4.5).
    case forgotten(removed: Int, failed: Int)
}

/// Everything the 0.3.0 window and the status menu show.
public struct WindowInput03: Sendable {
    /// The protection as the agent sees it: the authority on protected, frozen, why, and what to do.
    public var protection: ProtectionSnapshot
    /// The helper's last status, the one `protection` was built from; `nil` while it never answered.
    /// The window takes from it what the snapshot does not carry: the protected list, how the zone
    /// is chosen (following, stopped, by hand) and the zone the helper set. While the helper does
    /// not answer (`protection.helperReachable` is false) it is shown as the last word it said.
    public var helper: HelperStatus?
    /// What the agent read of the VPN client; `nil` before it first looked.
    public var client: ClientObservation?
    /// The agent's DNS probe: fake-IP answers (`true`), real ones (`false`), or not known.
    public var dnsFakeIP: Bool?
    /// What the client said about the echo of the exit the agent confirmed last
    /// (`ExitProposalSubmission.evidence` of the submission it keeps); `nil` when there is none.
    public var exitEvidence: ExitProposalSubmission.Evidence?
    /// The agent's own fixes: the region format, and the stored city in the user's own domain.
    public var agentFixes: [FixID: FixStatus]
    /// The environment check (0.2.1, unchanged).
    public var environment: EnvironmentState
    /// The helper's read-only self-test.
    public var selfTest: SelfTestState
    /// What the move from 0.2.x changed (`Migration03`), shown until the user dismisses it.
    public var migrationNotes: [MigrationNote]
    /// The apps found on this Mac (the window scans them itself; the agent may leave this empty).
    public var installed: [AppCandidate]
    /// The zones this Mac knows, for the zone search and for spelling zones.
    public var zones: ZoneCatalog
    public var version: String
    public var language: Language
    /// Where the build came from, "owner/name" (the app's `ZCRepository`): for the releases page
    /// and the uninstall command. `nil` when the build does not say.
    public var repository: String?
    /// The user's home folder, for ~/Applications.
    public var userHome: String
    public var now: Timestamp
    /// Updates as the updater sees them (`UpdateCoordinator.view`). Until the agent sets it: the
    /// user's choice at its default and nothing checked yet.
    public var update = UpdateView()
    /// The user's switches for what the agent does by itself (0.4.0; `AgentState.automation`).
    public var automation = AutomationSettings()
    /// When the self-test and the environment check last gave a result, on the clock of `now`;
    /// `nil` when they have none. Opening the Check page runs each again by itself when its
    /// result is older than `WindowModel.checkFreshFor`.
    public var selfTestAt: Timestamp?
    public var environmentAt: Timestamp?
    /// This copy could put launchd's job back (0.4.2, `AgentJobRestore.couldRestore`: it runs from
    /// /Applications/ZoneCloak.app with the system helper installed). When it could not, the window
    /// offers the install command in place of the button, whose click could only be refused.
    public var jobRestorable = true
    /// The country the region format follows (two capital letters, `AgentFixState.regionCountry`),
    /// for Settings' "Current region" (0.4.3); `nil` before the agent set one or when not given.
    public var regionCountry: String?
    /// How ZoneCloak looks (0.4.4, `AgentState.display`), for the Settings page's Appearance.
    public var appearance: AppearanceChoice = .system
    /// The country of the VPN location as the agent confirmed it (two capital letters,
    /// `AgentService.exitCountry`, 0.4.4): the leak test compares what points at the real country
    /// with it. `nil` while none is confirmed; nothing is then judged a difference.
    public var exitCountry: String?
    /// The system DNS fix stopped being in effect while still wanted because the tunnel stopped
    /// carrying the route, as the helper's lock says (0.4.4, `ProtectionAgent.dnsFollowRow`): the
    /// row says the VPN dropped and the settings were put back.
    public var dnsFollowDropped = false
    /// The helper is of a version that knows the system DNS fix (`DNSFollow.helperKnowsFix`): only
    /// then is the fix offered while it is off. A helper that reports it knows it whatever this says.
    public var helperKnowsDNSFollow = true
    /// The helper's version as far as the agent can read it (the installed app's, 0.4.5): what
    /// `HelperVersionGate` offers by. `nil`: not known, taken as one that knows everything.
    public var helperVersion: String?

    /// The helper knows the fix or the request (0.4.5, `HelperVersionGate`).
    public func helperKnows(_ feature: HelperFeature) -> Bool {
        if feature == .systemDNSFollowsVPN && !helperKnowsDNSFollow { return false }
        return HelperVersionGate.helperKnows(feature, version: helperVersion)
    }
    /// 0.4.5: the user put the offer of the new fixes away ("Not Now", `AgentState.newFixesDeclined`).
    public var newFixesDeclined = false
    /// 0.4.6: whether Chrome runs as the user, as the agent last saw it (`NSRunningApplication`):
    /// its remembered country is reset only while it is closed (`false`); `nil` is not known.
    public var chromeRunning: Bool?

    public init(protection: ProtectionSnapshot, helper: HelperStatus?, client: ClientObservation? = nil, dnsFakeIP: Bool? = nil,
                exitEvidence: ExitProposalSubmission.Evidence? = nil, agentFixes: [FixID: FixStatus] = [:],
                environment: EnvironmentState = .never, selfTest: SelfTestState = .never, migrationNotes: [MigrationNote] = [],
                installed: [AppCandidate] = [], zones: ZoneCatalog, version: String, language: Language, repository: String? = nil,
                userHome: String, now: Timestamp) {
        self.protection = protection
        self.helper = helper
        self.client = client
        self.dnsFakeIP = dnsFakeIP
        self.exitEvidence = exitEvidence
        self.agentFixes = agentFixes
        self.environment = environment
        self.selfTest = selfTest
        self.migrationNotes = migrationNotes
        self.installed = installed
        self.zones = zones
        self.version = version
        self.language = language
        self.repository = repository
        self.userHome = userHome
        self.now = now
    }

    /// The protected apps as the helper last listed them, in the order of their names.
    public var protectedApps: [ProtectedApp] { helper?.protectedApps ?? [] }

    /// Whether a request to the helper can be made now: it answers.
    public var helperAnswers: Bool { protection.helperReachable && helper != nil }

    /// The fixes the agent alone carries out: the region format is the user's own setting.
    static let agentOnlyFixes: Set<FixID> = [.regionFollowsExit]

    /// Where each fix stands: the helper's word, together with the agent's for the fixes it does
    /// itself. Where both have a part (the stored city: the helper removes it for every user, the
    /// agent in the user's own domain) the less finished part says how the fix stands, and such a
    /// fix is never taken as done on the agent's word alone: the helper's part may not be, and
    /// one the helper was not asked for is not done (the window then offers to apply it).
    public var fixes: [FixID: FixStatus] {
        var merged = protection.fixes
        for (fix, status) in agentFixes {
            if WindowInput03.agentOnlyFixes.contains(fix) {
                merged[fix] = status
            } else if let helpers = merged[fix] {
                merged[fix] = WindowInput03.lessFinished(helpers, status)
            }
        }
        return merged
    }

    /// Of two parts of one fix, the one that says more is still to happen: one that cannot be
    /// done on this Mac, then one that waits, then one nobody asked for, then one that is done.
    /// Only both parts done make the fix done: half of the stored city removed is not removed.
    static func lessFinished(_ a: FixStatus, _ b: FixStatus) -> FixStatus {
        func rank(_ status: FixStatus) -> Int {
            switch status {
            case .applied: return 0
            case .notWanted: return 1
            case .pending: return 2
            case .cannotOnThisMac: return 3
            }
        }
        return rank(a) >= rank(b) ? a : b
    }
}

/// The protection in a word, for the menu bar, the menu's first line and the overview's first
/// section. Worked out from the snapshot alone, in this order: what the helper last said about the
/// switch, then whether it answers, then the protected list, then its lock.
public enum ProtectionHeadline: String, CaseIterable, Sendable {
    /// This copy was never installed: there is no system helper (field review INST-1).
    case notInstalled
    /// The agent has just started and the helper has not answered yet.
    case connecting
    /// The helper has not answered for the limit and the agent holds nothing to freeze.
    case helperSilent
    /// The session is ending: the lock is suspended for up to three minutes (field review LOCK-6).
    case sessionEnding
    /// Protection is switched off (as the helper last said).
    case off
    /// The helper has not answered for the limit: ZoneCloak freezes the protected apps itself.
    case frozenByAgent
    /// The protected list is empty: nothing is frozen, whatever the lock says.
    case nothingProtected
    /// The helper's lock holds: the protected apps are stopped.
    case frozen
    /// The lock still holds, but nothing is wrong any more: they go on after the thaw delay (the
    /// helper's lock has a clear period running).
    case thawing
    /// The protected apps run, and everything the lock checks is in order.
    case protected

    public init(_ input: WindowInput03) {
        let protection = input.protection
        if protection.helperInstalled == false {
            self = .notInstalled
        } else if !protection.enabled {
            self = .off
        } else if protection.sessionEnding {
            self = .sessionEnding
        } else if let helper = input.helper, helper.protectedApps.isEmpty {
            self = .nothingProtected
        } else if protection.agentFreezes {
            self = .frozenByAgent
        } else if !protection.helperReachable {
            self = protection.helperLongSilent ? .helperSilent : .connecting
        } else if protection.frozen {
            // Frozen with no reason is the thaw delay only while a clear period runs. A helper that
            // has just started holds a lock with neither (`LockState.fresh`): nothing has been
            // checked yet, which is no reason to say that everything is in order again.
            let clearing = input.helper?.lock.clearSince != nil
            self = protection.reasons.isEmpty && clearing ? .thawing : .frozen
        } else {
            self = .protected
        }
    }

    /// The protected apps are stopped right now (by the helper or by the agent).
    public var appsStopped: Bool {
        switch self {
        case .frozen, .thawing, .frozenByAgent: return true
        case .notInstalled, .connecting, .helperSilent, .sessionEnding, .off, .nothingProtected, .protected: return false
        }
    }
}

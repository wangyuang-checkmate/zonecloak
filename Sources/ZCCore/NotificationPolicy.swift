import Foundation

// What the agent tells the user while the window is closed, and when (0.4.0). Pure: the macOS
// layer hands in what it knows and posts what comes back with UNUserNotificationCenter.
//
// Until 0.3.1 nothing was said at all: the protected apps froze, and the user found a browser
// that did not react. The rules:
//
// - Frozen: once the apps have been stopped for `frozenAfter` seconds without a break (a freeze
//   that passes in a moment, a change of node or of the network, is not news). It says why, in
//   the window's own words for the first reason, and the one step the window offers first.
// - Running again: only after a freeze that was told. A freeze nobody was told about ends in
//   silence.
// - Apps restarted, apps that wait for a restart, an update installed or not: when they happen
//   (`NotificationEvent`, plain values from `RestartPolicy` and from the updater).
// - Never while the window is in front (the user sees it there), never while the session ends,
//   never while the switch on the Settings page is off.
// - The same kind (`UserNotification.id`) at most once in `sameKindEvery` seconds, and at most
//   `perHour` in an hour of all kinds. A freeze that is held back by these is told as soon as
//   they allow, if the apps are then still frozen; an event that is held back is dropped (the
//   window shows it).
// - The answer to Check Now (0.4.4, `NotificationFacts.manualAnswered`): once per answer, past both
//   limits and outside their count (the user asked for it), under the same three silences. It says
//   verified, or why not in the window's own short words.
// - A freeze is told only while the headline says frozen, and "running again" only while it says
//   protected: during the thaw delay there is no reason left to give, and a helper that is silent
//   says nothing about the apps. What waits then waits for the facts to change, not for a time
//   (`wake` names none).
// - What was delivered and no longer holds is taken away, also when nothing takes its place
//   (`NotificationState.withdrawn`): "frozen" once the apps run, "running again" once they are
//   stopped again.
// - No text names a zone, a city, a node or an address: a notification stays on the lock screen.
//   What is filled in: names of the user's apps, a count, a release version.
//
// Use: keep one `NotificationState` in memory; call `NotificationPolicy.step` whenever anything
// in `NotificationFacts` changes (the headline, the switch, the window coming to the front or
// leaving it), when an event happens (one call per event), and at the time `wake` names. After
// every step: remove the delivered notifications `state.withdrawn` names, then post what came back.

/// Something that happened, for a notification of its own.
public enum NotificationEvent: Equatable, Sendable {
    /// These apps were quit and opened again after a zone change (their names as the window shows them).
    case appsRestarted([String])
    /// These apps keep the zone they started with and were not restarted automatically.
    case appsAwaitRestart([String])
    /// An update was installed; the version it says it is.
    case updateInstalled(version: String)
    /// An update could not be installed (the version before is in use).
    case updateFailed
    /// A check of the VPN location the user asked for has its answer (0.4.4). Told once per
    /// answer, past the limits (the user asked for it), and quiet as everything else is.
    case manualCheckFinished(ManualCheckVerdict)
}

/// One notification to post.
public struct UserNotification: Equatable, Sendable {
    /// Stable per kind: posted under this identifier, a newer one replaces an older one.
    public var id: String
    public var title: String
    public var body: String
    /// Delivered notifications to take away when this one is posted, by identifier (a freeze that
    /// is over, a "running again" that no longer holds).
    public var replaces: [String]

    public init(id: String, title: String, body: String, replaces: [String] = []) {
        self.id = id
        self.title = title
        self.body = body
        self.replaces = replaces
    }
}

/// What a step goes by.
public struct NotificationFacts: Equatable, Sendable {
    public var headline: ProtectionHeadline
    /// Why the lock holds, in the snapshot's order (`ProtectionSnapshot.reasons`, flattened).
    public var reasons: [LockReason]
    /// What the user can do, in the snapshot's order (`ProtectionSnapshot.whatToDo`).
    public var advice: [Advice]
    /// The VPN client's name as the window says it; `nil` when none is known.
    public var clientName: String?
    /// The switch on the Settings page (`AutomationSettings.notifications`).
    public var enabled: Bool
    /// The main window is the frontmost window of the frontmost app.
    public var windowFrontmost: Bool
    public var language: Language
    /// Seconds on a clock that does not go back while the agent runs (its monotonic clock).
    public var now: Timestamp
    /// How many checks the user asked for have had their answer (`ManualExitCheck.answered`), and
    /// what the window says of the VPN location now, as that answer (0.4.4).
    public var manualAnswered: Int
    public var manualVerdict: ManualCheckVerdict?
    /// The user's session is ending, as the agent itself heard it or the helper says
    /// (`ProtectionSnapshot.agentSessionEnding`, `.sessionEnding`): nothing is told. The headline
    /// says so only from the helper's word, which comes a step later than the agent's own.
    public var sessionEnding: Bool

    public init(headline: ProtectionHeadline, reasons: [LockReason] = [], advice: [Advice] = [], clientName: String? = nil,
                enabled: Bool = true, windowFrontmost: Bool = false, language: Language, now: Timestamp, manualAnswered: Int = 0,
                manualVerdict: ManualCheckVerdict? = nil, sessionEnding: Bool = false) {
        self.headline = headline
        self.reasons = reasons
        self.advice = advice
        self.clientName = clientName
        self.enabled = enabled
        self.windowFrontmost = windowFrontmost
        self.language = language
        self.now = now
        self.manualAnswered = manualAnswered
        self.manualVerdict = manualVerdict
        self.sessionEnding = sessionEnding
    }

    /// The facts of what the window is built from.
    public init(_ input: WindowInput03, windowFrontmost: Bool, now: Timestamp) {
        let page = Page(input: input, ui: WindowUIState())
        self.init(headline: ProtectionHeadline(input), reasons: input.protection.reasons.flatMap(\.reasons),
                  advice: input.protection.whatToDo, clientName: page.clientName, enabled: input.automation.notifications,
                  windowFrontmost: windowFrontmost, language: input.language, now: now,
                  manualAnswered: input.protection.manualCheck.answered, manualVerdict: page.manualVerdict,
                  sessionEnding: input.protection.sessionEnding || input.protection.agentSessionEnding)
    }
}

/// What the policy remembers between steps. In memory only: a new run of the agent starts afresh.
public struct NotificationState: Equatable, Sendable {
    enum Freeze: Equatable, Sendable {
        /// The apps run, or nothing is known.
        case none
        /// Stopped since then, and nobody was told yet.
        case since(Timestamp)
        /// Stopped, and the user saw it in the window: nothing is told about this freeze.
        case seen
        /// Stopped, and told.
        case told
        /// Running again after a freeze that was told, and that not told yet.
        case overUntold
    }

    var freeze: Freeze = .none
    /// What waits to be told is held back by the facts of the last step themselves (the switch,
    /// the session ending, the window in front, a headline that is not the one to tell): only
    /// another step with other facts lets it go, no passing of time (`NotificationPolicy.wake`).
    var held = false
    /// Delivered notifications that stopped being true at the last step, by identifier: the
    /// caller removes them from Notification Centre. Empty again at the next step.
    public internal(set) var withdrawn: [String] = []
    /// When each kind was last posted.
    var lastPosted: [String: Timestamp] = [:]
    /// When anything was posted, as far as it still counts.
    var posted: [Timestamp] = []
    /// The answers to checks by hand taken in so far (`NotificationFacts.manualAnswered`): each
    /// newer one is told once, or dropped when it cannot be told at that moment.
    var manualAnswered = 0

    public init() {}
}

public enum NotificationPolicy {
    /// A freeze is told once it has lasted this long.
    public static let frozenAfter: Double = 10
    /// The same kind at most once in this many seconds.
    public static let sameKindEvery: Double = 600
    /// At most this many in `rateWindow` seconds, of all kinds.
    public static let perHour = 6
    public static let rateWindow: Double = 3600
    /// The most app names one notification spells out.
    public static let namesShown = 3
    static let maxNameLength = 40

    public enum ID {
        public static let frozen = "protection.frozen"
        public static let running = "protection.running"
        public static let restarted = "apps.restarted"
        public static let awaitRestart = "apps.awaitRestart"
        public static let updated = "update.installed"
        public static let updateFailed = "update.failed"
        /// The answer to Check Now (0.4.4): a newer one replaces an older one.
        public static let manualCheck = "exit.manualCheck"
        public static let all = [frozen, running, restarted, awaitRestart, updated, updateFailed, manualCheck]
    }

    /// One step: takes in the facts (and an event, when one just happened) and returns at most one
    /// notification to post now. When an event and a notification about the protection are due
    /// at the same moment the event goes first, and `wake` then names this moment for the other.
    public static func step(_ state: inout NotificationState, _ facts: NotificationFacts, event: NotificationEvent? = nil) -> UserNotification? {
        state.withdrawn = []
        follow(&state, facts)
        // What may not be said now is not said later either, for an event: the window shows it.
        let quiet = !facts.enabled || facts.windowFrontmost || facts.headline == .sessionEnding || facts.sessionEnding
        state.held = held(state, facts, quiet: quiet)
        // The answer to a check the user asked for (0.4.4): told first, once per answer, whatever
        // the limits say, since the user asked for it; and it takes nothing from them. Quiet as
        // the rest: what cannot be told now is dropped (the window shows it). A smaller number is
        // another run of the agent, counting afresh: nothing to tell.
        if facts.manualAnswered != state.manualAnswered {
            let fresh = facts.manualAnswered > state.manualAnswered
            state.manualAnswered = facts.manualAnswered
            if fresh, !quiet, let verdict = facts.manualVerdict,
               let made = notification(for: .manualCheckFinished(verdict), language: facts.language) {
                return made
            }
        }
        if let event = event {
            if case .manualCheckFinished = event {
                // Handed in directly: the same terms, without the count.
                return quiet ? nil : notification(for: event, language: facts.language)
            }
            guard !quiet, let made = notification(for: event, language: facts.language), allowed(made.id, state, facts.now) else { return nil }
            return post(made, &state, facts.now)
        }
        switch state.freeze {
        case .none, .seen, .told:
            return nil
        case .since(let began):
            if facts.windowFrontmost {
                // Seen where it says more than a notification can.
                state.freeze = .seen
                return nil
            }
            guard !state.held, facts.now - began >= frozenAfter, allowed(ID.frozen, state, facts.now) else { return nil }
            state.freeze = .told
            return post(frozen(facts), &state, facts.now)
        case .overUntold:
            if facts.windowFrontmost || !facts.enabled {
                state.freeze = .none
                return nil
            }
            guard !state.held, allowed(ID.running, state, facts.now) else { return nil }
            state.freeze = .none
            return post(UserNotification(id: ID.running, title: Strings.text(.ntfRunningTitle, facts.language),
                                         body: Strings.text(.ntfRunningBody, facts.language), replaces: [ID.frozen]), &state, facts.now)
        }
    }

    /// When `step` is worth calling again although nothing changed: a freeze becomes news, or a
    /// notification that the debounce held back may go. `nil` when nothing waits, and when what
    /// waits is held back by the facts of the last step: never a time at or before `now` after a
    /// step at `now` that had nothing to post.
    public static func wake(_ state: NotificationState, now: Timestamp) -> Timestamp? {
        // Held back by the facts: a wake would find them as they are, at once and for ever.
        guard !state.held else { return nil }
        let id: String
        var earliest = now
        switch state.freeze {
        case .none, .seen, .told: return nil
        case .since(let began):
            id = ID.frozen
            earliest = max(earliest, began + frozenAfter)
        case .overUntold:
            id = ID.running
        }
        if let last = state.lastPosted[id], last <= now { earliest = max(earliest, last + sameKindEvery) }
        let counted = state.posted.filter { $0 <= now && now - $0 < rateWindow }.sorted()
        if counted.count >= perHour { earliest = max(earliest, counted[counted.count - perHour] + rateWindow) }
        return earliest
    }

    // MARK: The freeze, followed

    /// Where the freeze stands after these facts. Stopped: by the helper's lock or by the agent
    /// itself. The thaw delay is still part of the freeze (the apps are stopped), and neither
    /// starts one that is told nor ends one. Only "protected" ends a freeze with "running again":
    /// protection switched off, an emptied list or a helper that went silent are the user's own
    /// doing or say nothing about the apps.
    static func follow(_ state: inout NotificationState, _ facts: NotificationFacts) {
        switch facts.headline {
        case .frozen, .frozenByAgent:
            switch state.freeze {
            case .none, .overUntold:
                // Whatever said that they run no longer holds.
                state.withdrawn.append(ID.running)
                state.freeze = .since(facts.now)
            case .since(let began):
                // A clock that went back: the freeze did not begin after now.
                if began > facts.now { state.freeze = .since(facts.now) }
            case .seen, .told: break
            }
        case .thawing, .connecting, .helperSilent, .sessionEnding:
            break
        case .protected:
            switch state.freeze {
            case .told:
                // They run: "frozen" goes now, whether or not "running again" can be said yet.
                state.withdrawn.append(ID.frozen)
                state.freeze = .overUntold
            case .since, .seen: state.freeze = .none
            case .none, .overUntold: break
            }
        case .off, .nothingProtected, .notInstalled:
            if state.freeze == .told { state.withdrawn.append(ID.frozen) }
            state.freeze = .none
        }
    }

    /// Whether what waits to be told cannot be told for a reason no passing of time lifts.
    static func held(_ state: NotificationState, _ facts: NotificationFacts, quiet: Bool) -> Bool {
        switch state.freeze {
        case .none, .seen, .told: return false
        case .since: return quiet || !(facts.headline == .frozen || facts.headline == .frozenByAgent)
        case .overUntold: return quiet || facts.headline != .protected
        }
    }

    // MARK: Debounce

    static func allowed(_ id: String, _ state: NotificationState, _ now: Timestamp) -> Bool {
        guard now.isFinite else { return false }
        // A time after now is no time anything was posted (the clock went back): it does not count.
        if let last = state.lastPosted[id], last <= now, now - last < sameKindEvery { return false }
        return state.posted.filter { $0 <= now && now - $0 < rateWindow }.count < perHour
    }

    private static func post(_ made: UserNotification, _ state: inout NotificationState, _ now: Timestamp) -> UserNotification {
        state.lastPosted[made.id] = now
        state.posted = state.posted.filter { $0 <= now && now - $0 < rateWindow } + [now]
        return made
    }

    // MARK: Texts

    /// The frozen notification: the window's headline as the title, then the first reason and the
    /// first step the window offers for the freeze (a restart of apps is not one).
    static func frozen(_ facts: NotificationFacts) -> UserNotification {
        let language = facts.language
        func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String { Strings.text(key, language, parameters) }
        if facts.headline == .frozenByAgent {
            return UserNotification(id: ID.frozen, title: t(.hlAgentTitle), body: t(.ntfFrozenByAgentBody), replaces: [ID.running])
        }
        let reason = facts.reasons.first.map { t(Page.reasonKey($0)) } ?? ""
        let step = facts.advice.first { advice in
            if case .restartApps = advice { return false }
            return true
        }.flatMap { stepTitle($0, clientName: facts.clientName, language: language) }
        let body = step.map { t(.ntfFrozenStep, ["reason": reason, "step": $0]) } ?? t(.ntfFrozenNoStep, ["reason": reason])
        return UserNotification(id: ID.frozen, title: t(.hlFrozenTitle), body: body.trimmingCharacters(in: .whitespaces), replaces: [ID.running])
    }

    /// The title of the advice as the window shows it (`Page.advice`), without the full stop a
    /// sentence around it adds. `nil` for advice that names apps.
    static func stepTitle(_ advice: Advice, clientName: String?, language: Language) -> String? {
        let key: StringKey
        switch advice {
        case .install: key = .adInstallTitle
        case .enableHelperInLoginItems: key = .adHelperTitle
        case .enableAgentInLoginItems: key = .adAgentTitle
        case .agentJobNotRunning: key = .adJobNotRunningTitle
        case .restoreAgentJob: key = .adJobMissingTitle
        case .reinstall: key = .adReinstallTitle
        case .connectVPN: key = .adConnectTitle
        case .turnOnTUN: key = .adTUNTitle
        case .switchClientToGlobal: key = .adGlobalTitle
        case .enableFakeIP: key = .adFakeIPTitle
        case .routeDNSThroughVPN: key = .adDNSTitle
        case .routeIPv6ThroughVPN: key = .adIPv6Title
        case .pinOneNode: key = .adNodeTitle
        case .chooseAnotherNode: key = .adAnotherTitle
        case .exitNotTaken: key = .adNotTakenTitle
        case .stopZoneChanges: key = .adZoneGuardTitle
        case .followAgain: key = .adFollowTitle
        case .turnOffLocationServices: key = .adLocationTitle
        case .connectDaemonVPN: key = .dvConnectTitle
        case .useDaemonVPNDNS: key = .dvDNSTitle
        case .enableDaemonVPNIPv6: key = .dvIPv6Title
        case .openDaemonVPN: key = .dvOpenTitle
        case .includeInTunnel, .restartApps: return nil
        }
        return Strings.text(key, language, ["client": clientName.map(plain) ?? Strings.text(.adYourClient, language)])
    }

    /// The notification of an event; `nil` for one with nothing to say (no app named).
    static func notification(for event: NotificationEvent, language: Language) -> UserNotification? {
        func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String { Strings.text(key, language, parameters) }
        switch event {
        case .appsRestarted(let names):
            guard let apps = list(names, language: language) else { return nil }
            return UserNotification(id: ID.restarted, title: t(.ntfRestartedTitle, ["apps": apps]), body: t(.ntfRestartedBody),
                                    replaces: [ID.awaitRestart])
        case .appsAwaitRestart(let names):
            guard let apps = list(names, language: language) else { return nil }
            return UserNotification(id: ID.awaitRestart, title: t(.ntfAwaitRestartTitle, ["apps": apps]), body: t(.ntfAwaitRestartBody))
        case .updateInstalled(let version):
            let title = isReleaseVersion(version) ? t(.ntfUpdatedTitle, ["version": version]) : t(.ntfUpdatedTitleNoVersion)
            return UserNotification(id: ID.updated, title: title, body: t(.ntfUpdatedBody), replaces: [ID.updateFailed])
        case .updateFailed:
            return UserNotification(id: ID.updateFailed, title: t(.ntfUpdateFailedTitle), body: t(.ntfUpdateFailedBody))
        case .manualCheckFinished(.verified):
            return UserNotification(id: ID.manualCheck, title: t(.exitTitle), body: t(.ntfManualVerified))
        case .manualCheckFinished(.notVerified(let reason)):
            return UserNotification(id: ID.manualCheck, title: t(.exitTitle), body: t(.ntfManualNotVerified, ["reason": t(reason)]))
        }
    }

    /// Up to `namesShown` names, and how many more.
    static func list(_ names: [String], language: Language) -> String? {
        var seen: Set<String> = []
        let clean = names.map(plain).filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !clean.isEmpty else { return nil }
        let shown = clean.prefix(namesShown).joined(separator: language == .zhHans ? "、" : ", ")
        guard clean.count > namesShown else { return shown }
        return Strings.text(.ntfAndMore, language, ["names": shown, "more": String(clean.count - namesShown)])
    }

    /// A name as a notification shows it: one line, no control characters, not longer than a name is.
    static func plain(_ name: String) -> String {
        let line = String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F && !(0x80...0x9F).contains($0.value)
                && $0.value != 0x2028 && $0.value != 0x2029 }))
            .trimmingCharacters(in: .whitespaces)
        return line.count > maxNameLength ? String(line.prefix(maxNameLength - 1)) + "…" : line
    }

    /// "1.2.3": what a release calls itself. Anything else is not shown (it is another program's word).
    static func isReleaseVersion(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.utf8.count <= 4 && $0.utf8.allSatisfy { $0 >= 48 && $0 <= 57 } }
    }
}

import Foundation

// Restarting, by itself, the protected apps that keep the zone they started with (0.4.0).
//
// Some apps read the system zone once, when they start (an Electron main process, Java, Go:
// `RestartNeeds`). After the helper set another zone they go on showing the old one until they
// are restarted; until 0.3.1 that was a button the user had to find. Now the agent does it, under
// rules that keep it from costing the user anything:
//
// - Only a normal quit (the app is asked to quit, as by its own menu, and opened again once it is
//   gone: `AppRelauncher`). Never a kill. An app that does not quit (a question about unsaved
//   work, a running job) stays, and is shown as waiting.
// - Only while the protected apps run under a verified disguise (`ProtectionHeadline.protected`):
//   a stopped app cannot answer a request to quit, and while anything is wrong the zone may be
//   about to change again. What is due waits for the thaw. Never while the session ends.
// - Not the app in front, and not one the user left less than `background` seconds ago: someone
//   who switched away for a moment (to copy a password, to answer a message) comes back to the app
//   as they left it. "The user is idle in it" is taken to be exactly this, the app has been out
//   of the front for a while; idle time of the whole Mac says nothing about one app.
// - Not an app that shows unsaved work, where the macOS layer can tell (`unsavedWork`; `nil`
//   when it cannot: the app's own question then stops the quit, which is the first rule).
// - Not before the zone change is `settle` seconds old: an exit that has just moved may move
//   again, and one restart is all an app gets.
// - At most once per app per zone change (`RestartMemory`, kept on disk with the agent's state): an
//   app whose restart did not work, or that needs one again for the same change, waits for the
//   user's click.
// - Not while the switch on the Settings page is off.
//
// Everything that needs a restart and does not get one now is "waiting": the window shows it as
// such with the button it always had, and the user is told once per zone change
// (`RestartPlan.announce`), promptly: an app in use that shows the old zone is what they should
// know about.

/// The user's switches for what the agent does by itself (the Settings page). Kept in the
/// agent's state; both on unless switched off.
public struct AutomationSettings: Equatable, Codable, Sendable {
    /// Notifications (`NotificationPolicy`).
    public var notifications = true
    /// Restart the apps that need it after the zone changes (`RestartPolicy`).
    public var restartApps = true
    /// Switches a later version wrote that this one does not know (0.4.1, U15.1 H), exactly as
    /// read: written back unchanged, never interpreted.
    public internal(set) var unknownFields: [String: JSONValue] = [:]

    public init(notifications: Bool = true, restartApps: Bool = true) {
        self.notifications = notifications
        self.restartApps = restartApps
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case notifications, restartApps
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    // A value that cannot be read is the default: the file is the user's to write.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        notifications = (try? container.decodeIfPresent(Bool.self, forKey: .notifications)) ?? true
        restartApps = (try? container.decodeIfPresent(Bool.self, forKey: .restartApps)) ?? true
        unknownFields = UnknownKeys.read(from: decoder, known: AutomationSettings.knownKeys)
    }

    // As the synthesized form wrote it up to 0.4.0, then what a later version wrote.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(notifications, forKey: .notifications)
        try container.encode(restartApps, forKey: .restartApps)
        try UnknownKeys.write(unknownFields, to: encoder, known: AutomationSettings.knownKeys)
    }
}

/// One running protected app that needs a restart (`RestartNeeds.apps`), as the macOS layer sees it.
public struct RestartCandidate: Equatable, Sendable {
    public var bundleID: BundleID
    /// It is the frontmost app.
    public var frontmost: Bool
    /// Seconds since it was last the frontmost app; since the agent began to watch when it has
    /// not been in front since (a lower bound either way).
    public var inBackgroundFor: Double
    /// One of its windows shows unsaved work; `nil` when that cannot be told.
    public var unsavedWork: Bool?

    public init(bundleID: BundleID, frontmost: Bool, inBackgroundFor: Double, unsavedWork: Bool? = nil) {
        self.bundleID = bundleID
        self.frontmost = frontmost
        self.inBackgroundFor = inBackgroundFor
        self.unsavedWork = unsavedWork
    }
}

/// Which zone change each app was last restarted for automatically, and which one the user was
/// last told about. Part of the agent's state on disk: a new run of the agent does not try again.
public struct RestartMemory: Equatable, Codable, Sendable {
    /// By bundle identifier in lower case: the change (`RestartPolicy.change`) it was tried for.
    public private(set) var tried: [String: Timestamp] = [:]
    /// The change the waiting apps were announced for.
    public private(set) var announced: Timestamp?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case tried, announced
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let read = (try? container.decodeIfPresent([String: Timestamp].self, forKey: .tried)) ?? [:]
        // Bounded: no list of protected apps is longer.
        tried = read.count <= RestartMemory.maxEntries ? read.filter { $0.value.isFinite } : [:]
        announced = ((try? container.decodeIfPresent(Timestamp.self, forKey: .announced)) ?? nil).flatMap { $0.isFinite ? $0 : nil }
    }

    static let maxEntries = 4 * HelperChannel.maxProtectedApps

    func wasTried(_ app: BundleID, for change: Timestamp) -> Bool {
        tried[app.lowercased()] == change
    }

    mutating func noteTried(_ apps: [BundleID], for change: Timestamp) {
        // What was tried for an earlier change no longer matters.
        tried = tried.filter { $0.value == change }
        for app in apps { tried[app.lowercased()] = change }
    }

    mutating func noteAnnounced(_ change: Timestamp) {
        announced = change
    }
}

/// What to do now about the apps that need a restart.
public struct RestartPlan: Equatable, Sendable {
    /// Ask these to quit normally and open them again, now (`WindowEffect.relaunch`'s way).
    public var restart: [BundleID]
    /// These need a restart and do not get one now: shown as waiting, with the button.
    public var waiting: [BundleID]
    /// Tell the user about these waiting apps now (`NotificationEvent.appsAwaitRestart`): once
    /// per zone change. Empty otherwise.
    public var announce: [BundleID]
    /// When to ask again although nothing changed (an app has been out of the front long enough,
    /// the change has settled); `nil` when only a change of the facts can change the plan.
    public var wake: Timestamp?

    public init(restart: [BundleID] = [], waiting: [BundleID] = [], announce: [BundleID] = [], wake: Timestamp? = nil) {
        self.restart = restart
        self.waiting = waiting
        self.announce = announce
        self.wake = wake
    }
}

public enum RestartPolicy {
    /// An app is restarted only once it has been out of the front for this long.
    public static let background: Double = 60
    /// And only once the zone change is this old.
    public static let settle: Double = 10

    /// The zone change the apps need their restart for: the later of the last change of the
    /// system zone and the first switch (`AgentState`); 0 when neither is on record (an app that
    /// carries a zone variable from 0.2.x needs one all the same).
    public static func change(zoneChangedAt: Timestamp?, firstSwitchAt: Timestamp?) -> Timestamp {
        [zoneChangedAt, firstSwitchAt].compactMap { $0 }.filter(\.isFinite).max() ?? 0
    }

    /// The plan for now.
    /// - Parameters:
    ///   - memory: updated for what the plan restarts and announces; save the agent's state when it changed.
    ///   - candidates: the running apps that need a restart (`RestartNeeds.apps`), each once.
    ///   - headline: the protection as the window says it.
    ///   - change: `RestartPolicy.change(...)`.
    ///   - now: wall time, as `zoneChangedAt` is.
    public static func plan(_ memory: inout RestartMemory, candidates: [RestartCandidate], headline: ProtectionHeadline,
                            settings: AutomationSettings, change: Timestamp, now: Timestamp) -> RestartPlan {
        var seen: Set<String> = []
        let apps = candidates.filter { seen.insert($0.bundleID.lowercased()).inserted }
        guard !apps.isEmpty else { return RestartPlan() }
        let all = apps.map(\.bundleID)
        // Stopped, unverified, or the session is ending: nothing is done and nothing is said. It
        // is all still due at the thaw.
        guard headline == .protected, now.isFinite else { return RestartPlan(waiting: all) }
        // A change "after now" (the clock went back) has settled as far as anyone can tell.
        let settledAt = change + settle
        guard now >= settledAt || change > now else { return RestartPlan(waiting: all, wake: settledAt) }

        var restart: [BundleID] = []
        var waiting: [BundleID] = []
        // Waiting for the user, not for a minute to pass: these are worth a word.
        var forTheUser: [BundleID] = []
        var wake: Timestamp?
        for app in apps {
            let behind = app.inBackgroundFor.isFinite ? app.inBackgroundFor : 0
            if !settings.restartApps || memory.wasTried(app.bundleID, for: change) || app.frontmost || app.unsavedWork == true {
                waiting.append(app.bundleID)
                forTheUser.append(app.bundleID)
            } else if behind < background {
                waiting.append(app.bundleID)
                let due = now + (background - max(behind, 0))
                wake = wake.map { min($0, due) } ?? due
            } else {
                restart.append(app.bundleID)
            }
        }
        if !restart.isEmpty { memory.noteTried(restart, for: change) }
        var announce: [BundleID] = []
        if !forTheUser.isEmpty, memory.announced != change {
            announce = forTheUser
            memory.noteAnnounced(change)
        }
        return RestartPlan(restart: restart, waiting: waiting, announce: announce, wake: wake)
    }

    /// What to tell the user once the relauncher is done with a plan's apps: those that came back
    /// (`restarted`), by the names the window shows. `nil` when none did; an app that did not quit
    /// is waiting, and the next plan shows it so.
    public static func finished(restarted names: [String]) -> NotificationEvent? {
        names.isEmpty ? nil : .appsRestarted(names)
    }
}

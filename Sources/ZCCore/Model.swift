import Foundation

// Core vocabulary shared by every module of ZCCore.
// Pure value types: no I/O, no clocks, no platform APIs. Time is always passed in
// as seconds since 1970 so that the planner can be driven by a fake clock in tests.

public typealias BundleID = String

/// An IANA time zone identifier of the form Region/City that passed `ZoneCatalog` validation.
public typealias ZoneID = String

public typealias Timestamp = Double

// MARK: - Processes

/// Identity of one process instance. A pid alone is not enough: pids are reused.
public struct ProcKey: Hashable, Codable, Sendable, CustomStringConvertible {
    public var pid: Int32
    /// Process start time, seconds since 1970.
    public var start: Timestamp

    public init(pid: Int32, start: Timestamp) {
        self.pid = pid
        self.start = start
    }

    public var description: String { "\(pid)@\(start)" }
}

/// What reading a process's initial environment (KERN_PROCARGS2) gave us.
/// With SIP on, the kernel silently drops the environment of restricted targets,
/// so "unreadable" must never be treated as "has no TZ".
public enum EnvRead: Equatable, Codable, Sendable {
    case unreadable
    case readable(tz: String?, hasTZFILE: Bool)
}

/// One running instance of an application, as observed by the platform layer.
public struct Proc: Equatable, Sendable {
    public var key: ProcKey
    public var bundleID: BundleID
    public var bundlePath: String
    /// `true` when the parent process is launchd (an ordinary LaunchServices start),
    /// `false` when it is some other process, `nil` when it could not be determined.
    public var parentIsLaunchd: Bool?
    /// argv[1...] of the process, `nil` when argv could not be read.
    public var extraArgs: [String]?
    public var env: EnvRead
    /// `true` for apps with a regular activation policy (shown in the Dock).
    public var isRegularApp: Bool

    public init(key: ProcKey, bundleID: BundleID, bundlePath: String,
                parentIsLaunchd: Bool?, extraArgs: [String]?, env: EnvRead, isRegularApp: Bool = true) {
        self.key = key
        self.bundleID = bundleID
        self.bundlePath = bundlePath
        self.parentIsLaunchd = parentIsLaunchd
        self.extraArgs = extraArgs
        self.env = env
        self.isRegularApp = isRegularApp
    }
}

// MARK: - Configuration

/// The global lever that gives a zone to apps without a rule.
/// `none` = scope A (selected apps only), `session` = scope B (login session
/// environment), `system` = scope C (the macOS system time zone itself).
public enum Carrier: String, Codable, Sendable {
    case none
    case session
    case system
}

public enum RuleMode: Equatable, Codable, Sendable {
    /// Use the active zone (manual value, or the last exit-sync result).
    case follow
    /// Always use this zone.
    case fixed(ZoneID)
    /// Keep the real zone even when a carrier would change it.
    case real

    /// "follow", "real", or the zone itself: the form used in files and on the command line.
    public var text: String {
        switch self {
        case .follow: return "follow"
        case .real: return "real"
        case .fixed(let zone): return zone
        }
    }

    public init(text: String) {
        switch text {
        case "follow": self = .follow
        case "real": self = .real
        default: self = .fixed(text)
        }
    }

    public init(from decoder: Decoder) throws {
        self.init(text: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}

public enum Enforce: String, Codable, Sendable {
    /// Quit and reopen once when the app was cold-started outside the tool.
    case auto
    /// Only show that a restart is needed.
    case ask
}

public struct Rule: Equatable, Codable, Sendable {
    public var mode: RuleMode
    public var enforce: Enforce
    public var keepWarm: Bool

    public init(mode: RuleMode, enforce: Enforce = .ask, keepWarm: Bool = false) {
        self.mode = mode
        self.enforce = enforce
        self.keepWarm = keepWarm
    }

    // Files written by an older version lack fields added later; they get the default instead of failing.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decode(RuleMode.self, forKey: .mode)
        enforce = try container.decodeIfPresent(Enforce.self, forKey: .enforce) ?? .ask
        keepWarm = try container.decodeIfPresent(Bool.self, forKey: .keepWarm) ?? false
    }
}

/// Every time constant of the engine, in seconds. CI uses shortened values.
public struct Timing: Equatable, Codable, Sendable {
    /// A cold start outside the tool is repaired automatically only while the process is younger than this.
    public var repairWindow: Double = 10
    /// How long a graceful quit may take before the relaunch turns into "waiting for you to quit".
    public var quitTimeout: Double = 20
    /// Pause between the last victim exiting and the reopen, so a logout in progress can be noticed.
    public var reopenDelay: Double = 3
    /// A pending relaunch is dropped after this long.
    public var intentExpiry: Double = 600
    /// After an abnormal tool exit, intents younger than this are completed without asking.
    public var crashIntentGrace: Double = 60
    /// Window and limit of the loop guard: the `guardLimit`-th automatic relaunch inside the window is refused.
    public var guardWindow: Double = 300
    public var guardLimit: Int = 3
    /// Delay between the last instance exiting and a keep-warm launch.
    public var keepWarmDelay: Double = 30
    /// A warmed instance that exits sooner than this counts as "the user did not want it".
    public var keepWarmQuickQuit: Double = 120
    /// The tool counts as "started with the login" when it starts within this long after the session began.
    public var loginGrace: Double = 120
    /// Keep-warm resumes this long after a power-off notification if the session is still alive.
    public var powerOffResume: Double = 300
    /// Period of the watchdog timer.
    public var observeInterval: Double = 60
    /// A launch whose completion has not arrived after this long stops blocking its app
    /// (a system dialog may be waiting for an answer); a late completion is still honoured.
    public var launchTimeout: Double = 60
    /// A ledger entry is kept this long even if its process is not in the process list yet:
    /// the completion of a launch can arrive before the list shows the new process.
    public var ledgerGrace: Double = 30

    public init() {}

    /// The timings as the tool will use them when they come from a file. The file is where
    /// tests shorten them; a value nobody can have meant (a watchdog that never fires, a repair
    /// window without end) is brought back into a range, and one that is no number at all to
    /// its default.
    public func withinBounds() -> Timing {
        let defaults = Timing()
        func bounded(_ value: Double, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            guard value.isFinite else { return fallback }
            return min(max(value, range.lowerBound), range.upperBound)
        }
        var out = self
        out.repairWindow = bounded(repairWindow, defaults.repairWindow, 0...60)
        out.quitTimeout = bounded(quitTimeout, defaults.quitTimeout, 1...600)
        out.reopenDelay = bounded(reopenDelay, defaults.reopenDelay, 0...60)
        out.intentExpiry = bounded(intentExpiry, defaults.intentExpiry, 10...86_400)
        out.crashIntentGrace = bounded(crashIntentGrace, defaults.crashIntentGrace, 0...3600)
        out.guardWindow = bounded(guardWindow, defaults.guardWindow, 1...86_400)
        out.guardLimit = min(max(guardLimit, 2), 100)
        out.keepWarmDelay = bounded(keepWarmDelay, defaults.keepWarmDelay, 1...3600)
        out.keepWarmQuickQuit = bounded(keepWarmQuickQuit, defaults.keepWarmQuickQuit, 0...3600)
        out.loginGrace = bounded(loginGrace, defaults.loginGrace, 0...3600)
        out.powerOffResume = bounded(powerOffResume, defaults.powerOffResume, 1...3600)
        out.observeInterval = bounded(observeInterval, defaults.observeInterval, 1...3600)
        out.launchTimeout = bounded(launchTimeout, defaults.launchTimeout, 1...3600)
        out.ledgerGrace = bounded(ledgerGrace, defaults.ledgerGrace, 0...600)
        return out
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys, _ fallback: Double) throws -> Double {
            try container.decodeIfPresent(Double.self, forKey: key) ?? fallback
        }
        let defaults = Timing()
        repairWindow = try value(.repairWindow, defaults.repairWindow)
        quitTimeout = try value(.quitTimeout, defaults.quitTimeout)
        reopenDelay = try value(.reopenDelay, defaults.reopenDelay)
        intentExpiry = try value(.intentExpiry, defaults.intentExpiry)
        crashIntentGrace = try value(.crashIntentGrace, defaults.crashIntentGrace)
        guardWindow = try value(.guardWindow, defaults.guardWindow)
        guardLimit = try container.decodeIfPresent(Int.self, forKey: .guardLimit) ?? defaults.guardLimit
        keepWarmDelay = try value(.keepWarmDelay, defaults.keepWarmDelay)
        keepWarmQuickQuit = try value(.keepWarmQuickQuit, defaults.keepWarmQuickQuit)
        loginGrace = try value(.loginGrace, defaults.loginGrace)
        powerOffResume = try value(.powerOffResume, defaults.powerOffResume)
        observeInterval = try value(.observeInterval, defaults.observeInterval)
        launchTimeout = try value(.launchTimeout, defaults.launchTimeout)
        ledgerGrace = try value(.ledgerGrace, defaults.ledgerGrace)
    }
}

public struct Config: Equatable, Codable, Sendable {
    public static let currentSchema = 1

    public var schemaVersion: Int = Config.currentSchema
    /// Master switch. When off, no rule has a target and nothing is launched or repaired.
    public var enabled: Bool = true
    public var carrier: Carrier = .none
    /// Mandatory fallback zone, so "follow" always has a value.
    public var manualZone: ZoneID
    /// `false` until the user has chosen a zone. Until then "follow" means the system zone as it
    /// is at each moment, so that nothing is changed for anybody: the zone the Mac happened to
    /// be in at the first run must not become a target when the Mac moves on.
    public var zoneChosen: Bool = true
    /// Exit sync. Keep-warm requires it.
    public var syncEnabled: Bool = false
    /// The real zone recorded when scope C was entered.
    public var homeZone: ZoneID?
    public var rules: [BundleID: Rule] = [:]
    /// Bundles whose processes were shown (experiment S10) to follow a system zone change live.
    public var liveFollow: Set<BundleID> = []
    /// Whether the tool registers itself to start with the login session.
    public var startAtLogin: Bool = false
    public var timing: Timing = Timing()

    public init(manualZone: ZoneID) {
        self.manualZone = manualZone
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Config.currentSchema
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        carrier = try container.decodeIfPresent(Carrier.self, forKey: .carrier) ?? .none
        manualZone = try container.decode(ZoneID.self, forKey: .manualZone)
        zoneChosen = try container.decodeIfPresent(Bool.self, forKey: .zoneChosen) ?? true
        syncEnabled = try container.decodeIfPresent(Bool.self, forKey: .syncEnabled) ?? false
        homeZone = try container.decodeIfPresent(ZoneID.self, forKey: .homeZone)
        rules = try container.decodeIfPresent([BundleID: Rule].self, forKey: .rules) ?? [:]
        liveFollow = try container.decodeIfPresent(Set<BundleID>.self, forKey: .liveFollow) ?? []
        startAtLogin = try container.decodeIfPresent(Bool.self, forKey: .startAtLogin) ?? false
        timing = try container.decodeIfPresent(Timing.self, forKey: .timing) ?? Timing()
    }
}

// MARK: - Persisted engine state

/// A launch made by the tool. Being in the ledger means "the tool started this process".
public struct LedgerEntry: Equatable, Codable, Sendable {
    /// The TZ passed explicitly, or `nil` when the process was started without one
    /// because the carrier already provides the wanted zone.
    public var tz: ZoneID?
    /// Arguments the tool passed, replayed on a later relaunch.
    public var args: [String]
    public var launchedAt: Timestamp
    /// `true` for a hidden keep-warm launch.
    public var warm: Bool

    public init(tz: ZoneID?, args: [String] = [], launchedAt: Timestamp, warm: Bool = false) {
        self.tz = tz
        self.args = args
        self.launchedAt = launchedAt
        self.warm = warm
    }
}

public enum RelaunchSource: String, Codable, Sendable {
    case auto
    case manual
}

public enum IntentPhase: Equatable, Codable, Sendable {
    /// terminate() was sent at `since`; waiting for the victims to exit.
    case terminating(since: Timestamp)
    /// The quit timeout passed. No further events are sent; the user quits the app themselves.
    case waitingQuit
    /// All victims are gone; reopen at `at` unless a logout is noticed first.
    case reopening(at: Timestamp)
    /// The reopen was handed to the system at `since` with this zone; its completion is outstanding.
    /// The promise stays on disk until then, so that a tool that dies in between still knows about it.
    case launching(since: Timestamp, tz: ZoneID?)
    /// Left over from an abnormal tool exit and too old to complete silently, or a reopen that
    /// failed: the user is asked.
    case awaitingUser
}

/// A durable promise: "this app was (or is being) quit by the tool and will be reopened".
public struct Intent: Equatable, Codable, Sendable {
    public var createdAt: Timestamp
    public var bundlePath: String
    public var source: RelaunchSource
    public var phase: IntentPhase
    /// Instances the tool asked to quit.
    public var victims: [ProcKey]
    /// URLs to deliver after the reopen (`zonecloak open --restart <url>`).
    public var urls: [String]
    /// Arguments the tool had passed to the instance being replaced; replayed on the reopen.
    public var args: [String]
    /// `true` once the restart stopped being a clean one: the quit timed out or was refused, or
    /// the restart was picked up again after the tool itself had died.
    public var wentWaiting: Bool

    public init(createdAt: Timestamp, bundlePath: String, source: RelaunchSource,
                phase: IntentPhase, victims: [ProcKey], urls: [String] = [], args: [String] = [],
                wentWaiting: Bool = false) {
        self.createdAt = createdAt
        self.bundlePath = bundlePath
        self.source = source
        self.phase = phase
        self.victims = victims
        self.urls = urls
        self.args = args
        self.wentWaiting = wentWaiting
    }
}

/// One change of a carrier, so that "what did a process without an explicit TZ read when it was born" can be answered later.
public enum EpochEvent: Equatable, Codable, Sendable {
    case sessionSet(ZoneID)
    case sessionUnset
    /// The system zone changed from `from` to `to`.
    case systemZone(from: ZoneID, to: ZoneID)
}

public struct EpochEntry: Equatable, Codable, Sendable {
    public var time: Timestamp
    public var event: EpochEvent

    public init(time: Timestamp, event: EpochEvent) {
        self.time = time
        self.event = event
    }

    /// About the session variable (written or revoked), as opposed to the system zone.
    public var isSessionEvent: Bool {
        switch event {
        case .sessionSet, .sessionUnset: return true
        case .systemZone: return false
        }
    }
}

/// How the wanted zone reaches a process. Verification results are only valid for the mechanism they were measured with.
public enum Injection: String, Codable, Sendable {
    /// Nothing is injected: the wanted zone is what the process reads anyway.
    case none
    case explicitEnv
    case sessionVar
    case systemZone
}

public struct VerifyKey: Hashable, Codable, Sendable {
    public var bundleID: BundleID
    public var appVersion: String
    public var osBuild: String
    public var injection: Injection

    public init(bundleID: BundleID, appVersion: String, osBuild: String, injection: Injection) {
        self.bundleID = bundleID
        self.appVersion = appVersion
        self.osBuild = osBuild
        self.injection = injection
    }
}

public enum VerifyResult: String, Codable, Sendable {
    case pass
    case fail
}

/// Per-app bookkeeping of the loop guard and of keep-warm.
public struct GuardState: Equatable, Codable, Sendable {
    /// Times at which an automatic relaunch was started, per app.
    public var autoStarts: [BundleID: [Timestamp]] = [:]
    /// Times at which a keep-warm launch was started, per app.
    public var warmStarts: [BundleID: [Timestamp]] = [:]
    /// Apps whose automatic repair is paused until the user resumes it.
    public var paused: Set<BundleID> = []
    /// Apps whose keep-warm is paused until the next user-initiated start.
    public var warmPaused: Set<BundleID> = []
    /// Consecutive quick exits of a warmed instance, per app.
    public var warmQuickQuits: [BundleID: Int] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        autoStarts = try container.decodeIfPresent([BundleID: [Timestamp]].self, forKey: .autoStarts) ?? [:]
        warmStarts = try container.decodeIfPresent([BundleID: [Timestamp]].self, forKey: .warmStarts) ?? [:]
        paused = try container.decodeIfPresent(Set<BundleID>.self, forKey: .paused) ?? []
        warmPaused = try container.decodeIfPresent(Set<BundleID>.self, forKey: .warmPaused) ?? []
        warmQuickQuits = try container.decodeIfPresent([BundleID: Int].self, forKey: .warmQuickQuits) ?? [:]
    }
}

/// A launch the tool has issued and whose completion callback has not arrived yet. Not persisted.
public struct PendingLaunch: Equatable, Sendable {
    public var opID: Int
    public var pre: Set<Int32>
    public var openedAt: Timestamp
    public var tz: ZoneID?
    public var args: [String]
    public var warm: Bool
    /// Set when this launch completes a relaunch; `nil` for a plain start.
    public var source: RelaunchSource?
    /// `true` when the relaunch never had to wait for the user to quit the app.
    public var clean: Bool
    /// Set for a reopen that stands in for one that was handed to the system before and never
    /// heard of again (by an earlier run of the tool, or answered "failed"): the system may
    /// still go through with that first one, so a process that started from that hand-over on
    /// can be the product, not only one that started after `openedAt`.
    public var handOver: HandOver?
    /// The launch asked the system for a new instance: what its completion names was made for it.
    public var newInstance = false

    public init(opID: Int, pre: Set<Int32>, openedAt: Timestamp, tz: ZoneID?, args: [String], warm: Bool,
                source: RelaunchSource?, clean: Bool = false) {
        self.opID = opID
        self.pre = pre
        self.openedAt = openedAt
        self.tz = tz
        self.args = args
        self.warm = warm
        self.source = source
        self.clean = clean
    }

    /// Whether the process can be what this launch started: it was not there when the launch
    /// was issued, and it did not start before the launch could have made it.
    public func couldHaveMade(_ key: ProcKey) -> Bool {
        // One second of allowance, as when the product is looked for at the start of the tool.
        !pre.contains(key.pid) && key.start >= (handOver.map { $0.since - 1 } ?? openedAt)
    }
}

/// A reopen that was handed to the system and whose completion the tool never got: when, and
/// with which zone.
public struct HandOver: Equatable, Sendable {
    public var since: Timestamp
    public var tz: ZoneID?

    public init(since: Timestamp, tz: ZoneID?) {
        self.since = since
        self.tz = tz
    }
}

/// A launch that outlived the launch timeout.
public struct LateLaunch: Equatable, Sendable {
    public var bundleID: BundleID
    public var pending: PendingLaunch

    public init(bundleID: BundleID, pending: PendingLaunch) {
        self.bundleID = bundleID
        self.pending = pending
    }
}

public struct EngineState: Equatable, Sendable {
    // Persisted.
    public var ledger: [ProcKey: LedgerEntry] = [:]
    public var intents: [BundleID: Intent] = [:]
    public var epochs: [EpochEntry] = []
    public var verify: [VerifyKey: VerifyResult] = [:]
    public var guardState = GuardState()
    /// Last zone committed by exit sync.
    public var syncedZone: ZoneID?
    /// (bundle, OS build) pairs for which one clean, user-triggered restart has been seen on this Mac.
    public var autoProven: Set<String> = []
    /// Apps demoted to "ask" because a real terminate() failed on this OS build.
    public var autoDemoted: Set<String> = []
    /// `false` while the tool runs; set to `true` by a clean shutdown. Read at the next start.
    public var cleanShutdown: Bool = true
    /// The system zone at the last step, so that a change made while the tool was not running is noticed.
    public var lastSystemZone: ZoneID?

    // Volatile.
    /// Instances already evaluated once; anything else counts as "a new process appeared".
    public var seen: Set<ProcKey> = []
    public var pendingLaunches: [BundleID: PendingLaunch] = [:]
    /// Keep-warm launches waiting for their delay: app -> due time.
    public var warmDue: [BundleID: Timestamp] = [:]
    /// Keep-warm launches waiting for a fresh exit check.
    public var warmChecking: Set<BundleID> = []
    /// Apps that had at least one instance at the previous evaluation.
    public var runningBundles: Set<BundleID> = []
    /// Keep-warm and reopening are suspended until this time after a power-off notification.
    public var suspendedUntil: Timestamp?
    /// The first evaluation after the tool started has not happened yet.
    public var firstEnumerationPending: Bool = true
    /// When the most recent keep-warm launch of each app was adopted.
    public var lastWarmLaunch: [BundleID: Timestamp] = [:]
    /// Launches whose completion is overdue, by operation number. They no longer block their app,
    /// but a completion that still arrives is honoured.
    public var lateLaunches: [Int: LateLaunch] = [:]
    /// Launches that were given up for good (no completion within the time a late one is
    /// honoured for), by operation number, until their completion does arrive. A completion
    /// that arrives for one is not honoured; they are remembered because the system may still go
    /// through with such a launch, and the process it then makes is not another launch's.
    public var lapsedLaunches: [Int: LateLaunch] = [:]
    /// The tool is about to exit: restarts in flight are finished, no automatic one is started.
    public var draining: Bool = false
    /// Reopens that were handed to the system and never heard of again (an earlier run of the
    /// tool handed it over and its product was not there when this run started, or the launch
    /// was answered "failed", which is not always the last word): app -> that hand-over.
    public var handedOver: [BundleID: HandOver] = [:]
    /// Processes that two launches carrying different zones both ended in. Which of the two made
    /// the process is not known, so nothing is claimed about its zone.
    public var contested: Set<ProcKey> = []
    /// Processes known to be the work of the launch that claimed them: the system made each
    /// for a launch that asked for a new instance, or it shows the zone that launch passed.
    /// The completion of another launch that names one of them was handed to it. In memory only.
    public var settled: Set<ProcKey> = []
    /// How often the instances of an app that is being quit have been asked so far.
    public var quitAsks: [BundleID: Int] = [:]
    public var nextOpID: Int = 1

    public init() {}
}

// MARK: - The world as the platform layer reports it

public struct World: Equatable, Sendable {
    public var now: Timestamp
    /// The zone the /etc/localtime symlink points at. Never `TimeZone.current`.
    public var systemZone: ZoneID
    /// Every running instance of every app that has a rule, plus regular apps without one.
    public var procs: [Proc]
    /// The zone the tool has written into the login session environment, if any.
    public var sessionZone: ZoneID?
    /// That zone is there for a moment only: the tool put it there itself for its self-check
    /// (or a run that died left it, and it is about to be taken back). Nothing is to depend on it.
    public var sessionZoneIsTransient: Bool = false
    /// Apps of which the tool's self-check is running an instance of its own right now, started
    /// outside the engine and about to be quit again. Such an instance is no cold start by the
    /// user: it is never repaired.
    public var underCheck: Set<BundleID> = []
    /// When the GUI login session began, if known.
    public var loginTime: Timestamp?
    /// When this run of the tool started.
    public var toolStart: Timestamp
    public var osBuild: String
    /// `true` when this Mac runs an OS version above the highest one CI has tested:
    /// automatic repair then needs one clean user-triggered restart per app first.
    public var autoNeedsLocalProof: Bool
    public var appVersions: [BundleID: String]
    /// Where each app with a rule is installed, so an app that is not running can be started.
    public var appPaths: [BundleID: String]

    public init(now: Timestamp, systemZone: ZoneID, procs: [Proc] = [], sessionZone: ZoneID? = nil,
                loginTime: Timestamp? = nil, toolStart: Timestamp = 0, osBuild: String = "",
                autoNeedsLocalProof: Bool = false, appVersions: [BundleID: String] = [:],
                appPaths: [BundleID: String] = [:]) {
        self.now = now
        self.systemZone = systemZone
        self.procs = procs
        self.sessionZone = sessionZone
        self.loginTime = loginTime
        self.toolStart = toolStart
        self.osBuild = osBuild
        self.autoNeedsLocalProof = autoNeedsLocalProof
        self.appVersions = appVersions
        self.appPaths = appPaths
    }
}

// MARK: - Events in, actions out

public struct LaunchOutcome: Equatable, Sendable {
    /// The process the completion handler returned, or `nil` when the launch failed.
    public var key: ProcKey?
    public var error: String?

    public init(key: ProcKey?, error: String? = nil) {
        self.key = key
        self.error = error
    }
}

public enum Event: Equatable, Sendable {
    /// First evaluation after the tool started. `afterCrash` is `true` when the previous run did not shut down cleanly.
    case toolStarted(afterCrash: Bool)
    /// The set of running instances changed.
    case procsChanged
    /// The watchdog timer, or a wake-up the planner asked for.
    case tick
    /// Rules, master switch, scope, manual zone or timing changed.
    case configChanged
    /// The session variable was written or revoked, or (in scope C) the system zone changed.
    case carrierChanged(EpochEvent)
    case syncCommitted(ZoneID)
    case launchCompleted(bundleID: BundleID, opID: Int, outcome: LaunchOutcome)
    /// terminate() returned `false` for this instance.
    case terminateRefused(ProcKey)
    /// This instance was not asked to quit at all: the promise to reopen its app could not be
    /// written to disk first. That says nothing about the app, so it is no refusal.
    case terminateNotSent(ProcKey)
    /// The user asked to restart this app (already confirmed in the UI where needed). URLs are delivered after the reopen.
    case userRelaunch(bundleID: BundleID, urls: [String])
    case userCancelRelaunch(BundleID)
    /// The user asked to start an app that is not running ("以该时区启动", `zonecloak open`).
    case userLaunch(bundleID: BundleID, bundlePath: String, urls: [String], args: [String])
    /// The user resumed automatic repair for a paused app.
    case userResume(BundleID)
    /// The user chose "quit and pause keep-warm" for this app.
    case userPauseWarm(BundleID)
    /// A power-off notification arrived, or the tool itself is exiting for good: promises are dropped.
    case powerOff
    /// The tool was asked to quit: no automatic restart is started any more, the ones in flight finish.
    case beginShutdown
    case verification(VerifyKey, VerifyResult)
    /// Result of the fresh exit check requested before a keep-warm launch.
    case exitChecked(bundleID: BundleID, confirmed: Bool)
    /// After an abnormal exit the user answered the question about an old intent.
    case userResolveIntent(bundleID: BundleID, reopen: Bool)
}

public struct LaunchRequest: Equatable, Sendable {
    public var opID: Int
    public var bundleID: BundleID
    public var bundlePath: String
    /// Environment to pass. Empty when the carrier already provides the wanted zone.
    public var environment: [String: String]
    public var arguments: [String]
    public var urls: [String]
    public var hidden: Bool
    public var newInstance: Bool

    public init(opID: Int, bundleID: BundleID, bundlePath: String, environment: [String: String],
                arguments: [String], urls: [String], hidden: Bool, newInstance: Bool) {
        self.opID = opID
        self.bundleID = bundleID
        self.bundlePath = bundlePath
        self.environment = environment
        self.arguments = arguments
        self.urls = urls
        self.hidden = hidden
        self.newInstance = newInstance
    }
}

public enum Action: Equatable, Sendable {
    /// Ask this instance to quit gracefully. Never a forced kill.
    case terminate(ProcKey)
    case launch(LaunchRequest)
    /// Run one fresh exit echo for this app's keep-warm launch and report back with `.exitChecked`.
    case requestExitCheck(BundleID)
    /// Persist the engine state now (an intent must be on disk before any quit is sent).
    case persist
    /// Call the planner again with `.tick` no later than this time.
    case wake(at: Timestamp)
    /// Ask the user what to do with an intent left over from an abnormal exit.
    case askAboutIntent(BundleID)
    /// Something happened to an app that whoever asked for it should hear about.
    case report(AppReport)
    case log(String)
}

/// The outcome of something that was asked for, or that the engine did, for one app. State alone
/// cannot tell "the launch was ignored" from "nothing happened yet", so outcomes are said out loud.
public struct AppReport: Equatable, Sendable {
    public enum Ignored: String, Equatable, Sendable {
        /// The tool is already quitting or starting this app.
        case busy
        /// An instance is running in the wrong zone; nothing is handed to it.
        case wrongZone
    }

    public enum Abandoned: String, Equatable, Sendable {
        case powerOff
        case expired
        case cancelled
        /// Somebody else started the app before the tool reopened it.
        case alreadyRunning
        /// The promise to reopen the app could not be saved, so the app was never asked to quit.
        case notSaved
    }

    public enum Kind: Equatable, Sendable {
        /// A new instance started by the tool is running.
        case launched
        /// The open landed on an instance that was already running.
        case delivered
        /// The open landed on an instance that runs in another zone than the wanted one (an
        /// instance the tool did not start, next to its own). What was handed over is there now.
        case misdelivered
        case launchFailed(String)
        /// The launch has not completed within the launch timeout.
        case launchStalled
        case launchIgnored(Ignored)
        /// A restart was asked for but no instance needed one.
        case nothingToRestart
        /// The quit timed out: the app reopens once it quits, addresses given with the request are dropped.
        case waitingForQuit
        case abandoned(Abandoned)
    }

    public var bundleID: BundleID
    public var kind: Kind

    public init(_ bundleID: BundleID, _ kind: Kind) {
        self.bundleID = bundleID
        self.kind = kind
    }
}

// MARK: - What the UI shows

public enum Evidence: String, Equatable, Codable, Sendable {
    /// The verify page measured the wanted zone for this app version, OS build and injection mechanism.
    case verified
    /// The environment read-back or the ledger shows the process was born with the wanted zone.
    case injected
    /// Covered by a carrier; no direct evidence.
    case presumed
    /// Nothing needed to be injected.
    case native

    /// How much is known, for choosing what a row with several instances may claim.
    var certainty: Int {
        switch self {
        case .presumed: return 0
        case .injected: return 1
        case .verified: return 2
        case .native: return 3
        }
    }
}

/// Classification of one process.
public enum ProcStatus: Equatable, Sendable {
    case unmanaged
    case stale
    case ineffective
    case active(Evidence)
    case external
    case needsRelaunch
}

public enum AppStatus: Equatable, Sendable {
    case notRunning
    case active(Evidence)
    case ineffective
    case needsRelaunch
    case waitingQuit
    case relaunching
    case paused
    case stale
    case unmanaged
}

public struct AppRow: Equatable, Sendable {
    public var bundleID: BundleID
    public var status: AppStatus
    /// Further instances that need a restart, besides the one the status describes.
    public var pendingInstances: Int
    /// Instances marked external (labelled only, never touched).
    public var externalInstances: Int
    /// The zone this app should have, if it has a rule.
    public var target: ZoneID?
    public var keepWarmPaused: Bool

    public init(bundleID: BundleID, status: AppStatus, pendingInstances: Int = 0, externalInstances: Int = 0,
                target: ZoneID? = nil, keepWarmPaused: Bool = false) {
        self.bundleID = bundleID
        self.status = status
        self.pendingInstances = pendingInstances
        self.externalInstances = externalInstances
        self.target = target
        self.keepWarmPaused = keepWarmPaused
    }
}

import Foundation

/// What the app knows about how it came to be started, at the moment it decides about its window.
public struct LaunchFacts: Equatable, Sendable {
    /// The command line started it, to answer a command.
    public var startedForCommand: Bool
    /// The system marked the start as one made by the login item.
    public var markedAsLoginItemStart: Bool
    /// How long after the login the process was started; `nil` when the login is not known.
    public var secondsSinceLogin: Double?
    /// The tool is registered to start with the login session.
    public var loginItemRegistered: Bool
    /// The last time a window was being opened, the process ended before it was up.
    public var lastWindowOpenCrashed: Bool

    public init(startedForCommand: Bool, markedAsLoginItemStart: Bool, secondsSinceLogin: Double?,
                loginItemRegistered: Bool, lastWindowOpenCrashed: Bool) {
        self.startedForCommand = startedForCommand
        self.markedAsLoginItemStart = markedAsLoginItemStart
        self.secondsSinceLogin = secondsSinceLogin
        self.loginItemRegistered = loginItemRegistered
        self.lastWindowOpenCrashed = lastWindowOpenCrashed
    }
}

/// Whether a start of the app brings its window up. Somebody who opens the app wants to see it;
/// a start at login, or one made to answer a command, should not put a window on the screen.
/// When in doubt the window comes: one window too many is the smaller mistake.
public enum LaunchPolicy {

    public struct Decision: Equatable, Sendable {
        public var show: Bool
        /// For the log: which rule decided.
        public var why: String
    }

    public static func windowAtLaunch(_ facts: LaunchFacts, loginGrace: Double) -> Decision {
        if facts.startedForCommand {
            return Decision(show: false, why: "started to answer a command")
        }
        if facts.lastWindowOpenCrashed {
            return Decision(show: false, why: "the window did not come up the last time; it opens when asked for")
        }
        if facts.markedAsLoginItemStart {
            return Decision(show: false, why: "started by the login item (the system says so)")
        }
        if startedWithTheLogin(facts, loginGrace: loginGrace) {
            return Decision(show: false, why: "started with the login session")
        }
        return Decision(show: true, why: "opened by a person")
    }

    /// The same allowance the engine gives apps that the system starts at login: within
    /// `loginGrace` of the login. Only with the login item registered, for without it nothing
    /// but a person starts the tool that early.
    private static func startedWithTheLogin(_ facts: LaunchFacts, loginGrace: Double) -> Bool {
        guard facts.loginItemRegistered, let since = facts.secondsSinceLogin else { return false }
        return since >= 0 && since <= loginGrace
    }

    public enum SecondStart: Equatable, Sendable {
        /// Hand the wish for the window to the app that runs, then leave.
        case askRunningAppForWindow(pid: Int32)
        case leave
    }

    /// What a start does that found the app already running: opened by a person, it asks the
    /// running app for its window. Whether the last window came up does not matter here.
    public static func secondStart(origin: Store.StartOrigin, outcome: Store.StartOutcome, _ facts: LaunchFacts,
                                   loginGrace: Double) -> SecondStart {
        guard origin == .plain, case .appAlreadyRuns(let pid) = outcome else { return .leave }
        var asked = facts
        asked.lastWindowOpenCrashed = false
        return windowAtLaunch(asked, loginGrace: loginGrace).show ? .askRunningAppForWindow(pid: pid) : .leave
    }
}

import Foundation

/// How long each tool of a series may run (0.4.6, after the second review of the macOS layer): a
/// fixed limit for each, or what is left before a deadline on a monotonic clock, at most
/// `longest`, and none at all once less than `shortest` is left (the tool is not started, and the
/// caller takes its reading as not made or its step as not done). A series under a deadline never
/// runs past it by more than the last tool's kill: the helper's runner sends SIGTERM at the limit
/// and SIGKILL `killGrace` later.
///
/// The stop's take-back (`StopTakeBack.limit`) and pf's writes under the tunnel guard's write lock
/// (`TunnelGuard.lockedLimit`) use a deadline: a fixed time per tool let an item that runs nine
/// tools overrun launchd's limit, and an apply's pfctl outlive the stop's wait for the lock.
public struct ToolLimit {
    /// The longest a tool may run.
    public let longest: Double
    /// The least time worth starting a tool with.
    public let shortest: Double
    /// The deadline on `clock`'s scale; `nil` for a fixed limit.
    public let deadline: Double?
    private let clock: () -> Double

    /// The runner's time between SIGTERM and SIGKILL (zonecloakd's `Runner`).
    public static let killGrace: Double = 2

    private init(longest: Double, shortest: Double, deadline: Double?, clock: @escaping () -> Double) {
        self.longest = longest
        self.shortest = shortest
        self.deadline = deadline
        self.clock = clock
    }

    /// `seconds` for every tool, whenever it runs.
    public static func fixed(_ seconds: Double) -> ToolLimit {
        ToolLimit(longest: seconds, shortest: 0, deadline: nil) { 0 }
    }

    /// What is left before `deadline` on `clock` (monotonic seconds), at most `longest`, none
    /// below `shortest`.
    public static func until(_ deadline: Double, longest: Double, shortest: Double, clock: @escaping () -> Double) -> ToolLimit {
        ToolLimit(longest: longest, shortest: shortest, deadline: deadline, clock: clock)
    }

    /// The time limit of the next tool; `nil`: out of time (or a clock that is not a time), the
    /// tool is not started.
    public func next() -> Double? {
        guard let deadline = deadline else { return longest }
        let now = clock()
        guard deadline.isFinite, now.isFinite else { return nil }
        let left = min(longest, deadline - now)
        return left >= shortest && left > 0 ? left : nil
    }
}

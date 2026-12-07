import Foundation

// Location Services turned on again while their fix is chosen (0.4.0).
//
// Until 0.3.1 the helper tried the Location Services fix at its start and at an administrator's
// word only. A user (or macOS, after an update) who turned Location Services back on left the
// protected apps frozen until somebody asked for the fixes again, with a password. Now the helper
// tries that one fix again by itself whenever the agent's report reads them on:
//
// - at once at the first such reading (and again at once after they were read off in between);
// - then at most every `interval` seconds while they still read on;
// - not while the helper's own write is still being checked (the fix stands as pending:
//   `HelperFixes.locationCheck` gives its verdict within `locationCheckLimit`), and not while a
//   run of the fixes is under way;
// - at most `maxInARow` times without the agent reading them off once: on a Mac where the write
//   never takes (a profile that forces Location Services on) locationd would otherwise be
//   restarted every minute for ever. After that it is the helper's start and the administrator's
//   word again, as before; the window keeps showing the one-click way.
//
// The automatic time zone has no fix of the helper's any more (`FixID.automaticZoneOff` is never
// planned): with Location Services off it has nothing to go by, so this retry is its answer too.
//
// The helper keeps one `LocationRetry` in memory (a restart starts afresh, and tries every fix
// anyway) and asks `due` each time it has taken in a report, after `checkLocationFix`. `true`
// means: run the fixes in `HelperFixScope.location` now.

public struct LocationRetry: Equatable, Sendable, CustomStringConvertible {
    /// The least time between two tries while Location Services keep reading on.
    public static let interval: Double = 60
    /// The most tries in a row without a reading of "off" between them.
    public static let maxInARow = 5

    /// When the fix was last tried again for a reading of "on".
    public private(set) var lastAt: Timestamp?
    /// The tries since Location Services were last read off (or the fix was last not chosen).
    public private(set) var inARow = 0

    public init() {}

    /// Whether the fix is tried again now, for this reading. Counts the try when it says yes.
    /// - Parameters:
    ///   - wanted: the Location Services fix is chosen (`HelperFixState.isWanted`).
    ///   - status: where the fix stands, after this reading was taken in (`checkLocationFix`).
    ///   - agentReading: Location Services as the agent's report reads them; `nil` when it could not.
    ///   - busy: a run of the fixes is under way.
    public mutating func due(wanted: Bool, status: FixStatus?, agentReading: Bool?, busy: Bool, now: Timestamp) -> Bool {
        guard wanted, agentReading != false else {
            // Off, or no longer the helper's to keep off: the next "on" is tried at once.
            self = LocationRetry()
            return false
        }
        // Not known is not on: nothing is written on a reading nobody made.
        guard agentReading == true, !busy, status != .pending, inARow < LocationRetry.maxInARow, now.isFinite else { return false }
        if let last = lastAt, abs(now - last) < LocationRetry.interval { return false }
        lastAt = now
        inARow += 1
        return true
    }

    /// The tries in a row are used up: nothing more happens by itself until they read off.
    public var gaveUp: Bool { inARow >= LocationRetry.maxInARow }

    public var description: String { "location retry: \(inARow) in a row" + (gaveUp ? ", gave up" : "") }
}

import Foundation

// Following that resumes by itself (0.4.0).
//
// Until 0.3.1 following that stopped (more than one change of the exit's region within an hour,
// `HelperPolicy.consider`) stayed stopped until an administrator said "follow again": one more
// password dialog, and a Mac left in an old zone when nobody noticed. Now the helper resumes by
// itself:
//
// - one hour after following stopped;
// - a stop that comes within 24 hours of such a resume waits twice as long as the wait before
//   it, up to eight hours: an exit that keeps changing region is followed ever more slowly, never
//   again at the rate that stopped it (each change of the system zone can be seen by every app);
// - a stop later than that waits one hour again.
//
// What resuming does NOT do: it never ends the zone guard's alarm (`zoneGuardRewrites`, an
// administrator's word only), never clears a zone set by hand (`.manual` is not `.stopped`), and
// never resumes a stop whose time is not on record (a state that could not be read is taken as
// stopped, with no time: `HelperRecord.init(from:)`). "Follow again" by hand stays an
// administrator's request (`AdminRequest.manualZone(nil)`), and works at once as it always did.
//
// The helper calls `HelperPolicy.resumeIfDue` on its timer (every pass of its loop is enough) and
// saves the record when the answer says it changed. It calls the form that takes its last
// submission and the verdict on it: a resume forgets both, as an administrator's "follow again"
// does. Kept, the verdict that stopped following would go on composing the exit as "stopped
// following" (`LockExit`), and the agent sends its exit again only while the helper says
// "unconfirmed": the apps would stay frozen with following resumed on record.
//
// The agent's own following stops too, and usually first (`ExitFollow` counts the same changes
// before it proposes anything): it resumes by itself by the same table (`resumeWait`), kept in
// `ExitFollowPersisted`.

/// The last time following resumed by itself, as the record keeps it.
public struct FollowResume: Equatable, Codable, Sendable {
    /// When it resumed.
    public var at: Timestamp
    /// How long following had been stopped then: what the next wait is doubled from.
    public var waited: Double

    public init(at: Timestamp, waited: Double) {
        self.at = at
        self.waited = waited
    }
}

/// What `HelperPolicy.resumeIfDue` found.
public enum FollowResumeCheck: Equatable, Sendable {
    /// Following has not stopped, or the stop has no time on record: nothing to do, nothing changed.
    case nothing
    /// Stopped, and not long enough: due at `until`. `restamped` says the record changed (the
    /// stop's time lay further ahead of the clock than a whole wait and was set to now): save it.
    case waiting(until: Timestamp, restamped: Bool)
    /// Following resumed: the record changed. Save it, and reconcile (the agent's next submission
    /// is considered again).
    case resumed

    /// Whether the record was changed and has to be saved.
    public var changedRecord: Bool {
        switch self {
        case .nothing: return false
        case .waiting(_, let restamped): return restamped
        case .resumed: return true
        }
    }
}

extension HelperPolicy {
    /// How long following stays stopped before it resumes by itself the first time.
    public static let resumeWait: Double = 3600
    /// The longest it ever waits.
    public static let resumeWaitCap: Double = 8 * 3600
    /// A stop this soon after a self-resume waits twice as long as the wait before it.
    public static let resumeDoublingWindow: Double = 24 * 3600

    /// How long a stop at `stoppedAt` waits, given the last self-resume on record.
    public static func resumeWait(stoppedAt: Timestamp, last: FollowResume?) -> Double {
        guard let last = last, last.at.isFinite, last.waited.isFinite, stoppedAt.isFinite else { return resumeWait }
        // Within the window on either side: a clock stepped back a little between the resume and
        // the stop must not win the short wait back.
        guard abs(stoppedAt - last.at) < resumeDoublingWindow else { return resumeWait }
        return min(max(last.waited, resumeWait) * 2, resumeWaitCap)
    }

    /// Resumes following when it has been stopped for long enough. Changes the record only as the
    /// answer says. Protection that is off, a zone set by hand and following that goes on are all
    /// `.nothing`.
    ///
    /// The clock is not trusted to run forward: a stop "after now" is waited for from its own
    /// time (never resumed early), unless it lies further ahead than a whole wait, where it cannot
    /// be placed; then the wait starts again from now, rather than never ending.
    public static func resumeIfDue(record: inout HelperRecord, now: Timestamp) -> FollowResumeCheck {
        guard record.following == .stopped, let since = record.followingSince, since.isFinite, now.isFinite else { return .nothing }
        let wait = resumeWait(stoppedAt: since, last: record.followResume)
        if since - now > wait {
            record.followingSince = now
            return .waiting(until: now + wait, restamped: true)
        }
        guard now - since >= wait else { return .waiting(until: since + wait, restamped: false) }
        record.following = .following
        record.followingSince = now
        // What stopped it is forgiven, as it is by an administrator's "follow again": the next
        // change is taken, and a second one within the hour stops following again, for longer.
        record.regionChanges = []
        record.followResume = FollowResume(at: now, waited: wait)
        return .resumed
    }

    /// The same, for the helper: a resume also forgets the last submission and the verdict on it
    /// (the one that stopped following), so that the exit is composed as unconfirmed and the agent
    /// sends it again to be judged afresh. Nothing is forgotten while it waits.
    public static func resumeIfDue(record: inout HelperRecord, lastSubmission: inout ExitProposalSubmission?,
                                   lastVerdict: inout HelperVerdict?, now: Timestamp) -> FollowResumeCheck {
        let check = resumeIfDue(record: &record, now: now)
        if check == .resumed {
            lastSubmission = nil
            lastVerdict = nil
        }
        return check
    }
}

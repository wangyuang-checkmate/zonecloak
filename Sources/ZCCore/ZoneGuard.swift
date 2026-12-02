import Foundation

// The zone guard (0.3.0, spec v2 §2.7; the plan's U8.4 "guard the system zone").
//
// Once the helper has set the accepted zone, something else can change the link: the user
// clicking the map in Date & Time, or the automatic time zone on a Mac where Location Services are
// still on. The lock freezes the protected apps at once (the system zone is not the accepted one),
// and without a guard they would stay frozen until the exit changed region, while the apps that
// are not protected see whatever zone was set, possibly the real one. So the helper, which hears
// of every change of the link (notifyd's `com.apple.system.timezone`) and looks on a slow timer
// too, asks the guard what to do:
//
// - The link holds the accepted zone, under whichever of its names: nothing to do. The helper
//   never rewrites a link that already names the zone: every write replaces the link, with a new
//   change time that any app can read.
// - The helper is changing the zone itself (a transition): the link is expected to differ.
// - No zone accepted yet: nothing to guard (the lock freezes on the unknown zone meanwhile).
// - Otherwise put the accepted zone back, but at most twice within ten minutes. A third time
//   within ten minutes is a fight the helper does not win (each rewrite is a change every running
//   app sees): the guard raises an alarm instead, and stays at the alarm until ten minutes have
//   passed since its last rewrite, the accepted zone changes, an administrator acts, or the cause
//   is gone. Then it puts the zone back once more: when the cause is gone, that is the end of it;
//   when it is not, the next change raises the alarm again at once. So a fight costs one rewrite
//   every ten minutes, and the protected apps are not frozen for good once whatever changed the
//   zone has stopped (review HR-5).
// - The usual cause is the automatic time zone, which follows Location Services. When the agent's
//   report shows them going off (`causeGone`), the helper does not wait out the ten minutes: it
//   clears the history at once, and the guard puts the zone back at the next look (field review
//   HELPER-SIP-3, LOCK-5).
// - A new accepted zone and an administrator's request clear the history too, which the helper
//   keeps in its record (`HelperRecord.zoneGuardRewrites`): `HelperPolicy.consider` when it takes
//   a new zone, `HelperPolicy.manual` and `HelperPolicy.restoreAll` themselves; for every other
//   administrator's request the helper clears it after carrying the request out.
// - A link that cannot be read counts as not holding the accepted zone: it is put back, within the
//   same limit.
//
// While the alarm stands, the link is not the accepted zone, so the lock keeps the apps frozen for
// that reason; the alarm is for the window (`HelperStatus.zoneGuardAlarm`), which says that
// something keeps changing the zone. Nothing here prints a zone.

public enum ZoneGuardDecision: String, Equatable, Sendable, CaseIterable {
    /// Nothing to do.
    case ok
    /// Write the accepted zone again, then record the rewrite (`ZoneGuard.recordRewrite`).
    case rewrite
    /// Something keeps changing the zone: leave it, keep the apps frozen, and say so.
    case alarm
}

public enum ZoneGuard {
    /// The span within which at most `rewritesPerWindow` rewrites are made.
    public static let window: Double = 600
    public static let rewritesPerWindow = 2
    /// The rewrites the record keeps: the most recent ones are all the rule looks at.
    public static let maxHistory = 16

    /// What to do about the link now. `linkZone` is the zone the link names, `nil` when it could not
    /// be read; `history` holds the rewrites since the accepted zone last changed or an
    /// administrator last acted.
    public static func decide(linkZone: ZoneID?, acceptedZone: ZoneID?, inTransition: Bool, history: [Timestamp],
                              now: Timestamp) -> ZoneGuardDecision {
        guard !inTransition, let accepted = acceptedZone else { return .ok }
        // An accepted zone that cannot be a zone's name is nothing to write back.
        guard ZoneCatalog.isPassable(accepted) else { return .alarm }
        if let link = linkZone, ZoneCatalog.isPassable(link), ZoneCatalog.equivalent(link, accepted) { return .ok }
        return fought(history) && !cooledDown(history, now: now) ? .alarm : .rewrite
    }

    /// Whether `window` has passed since the last rewrite. A clock that reads earlier than the last
    /// rewrite (set back) has not: it gives no rewrite the rule would not.
    static func cooledDown(_ history: [Timestamp], now: Timestamp) -> Bool {
        guard now.isFinite, let last = history.filter(\.isFinite).max() else { return true }
        return now - last >= window
    }

    /// Whether the cause of a fight is gone: Location Services, which the automatic time zone needs,
    /// read off now where they read on before, or were not known (the first report after a start).
    /// Off and off again is no news, and a reading that is lost (`nil`) is not "off".
    public static func causeGone(before: Bool?, after: Bool?) -> Bool {
        after == false && before != false
    }

    /// The history after a rewrite at `now`: the most recent `maxHistory` rewrites, in time order.
    /// A time that is no number is not kept: it could be placed nowhere.
    public static func recordRewrite(at now: Timestamp, history: [Timestamp]) -> [Timestamp] {
        let kept = (history + [now]).filter(\.isFinite).sorted()
        return Array(kept.suffix(maxHistory))
    }

    /// Whether `rewritesPerWindow` rewrites already lie within one `window`: a fight. The
    /// rewrites are compared with each other, not with now; `cooledDown` says when the next one may
    /// be tried.
    static func fought(_ history: [Timestamp]) -> Bool {
        let times = history.filter(\.isFinite).sorted()
        let span = rewritesPerWindow - 1
        guard times.count > span else { return false }
        return (0..<(times.count - span)).contains { times[$0 + span] - times[$0] < window }
    }
}

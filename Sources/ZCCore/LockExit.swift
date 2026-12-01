import Foundation

// The exit the lock goes by (0.3.0, spec v2 §2.1 and §2.4): what the agent measured, put together
// with what the helper made of it.
//
// The agent measures the exit (ExitFollow) and says `.confirmed(zone)` as soon as it has located
// an exit and proposed it. Whether the helper took that exit, the agent is never told why not
// (HelperVerdict.reply). Passed through as it is, the agent's word would thaw the protected apps
// in exactly the cases the helper's rules exist for: an echo that left at home while the client
// could not be read, a region change the helper refused after the agent restarted, a refusal for
// a passing reason. So the helper composes the exit itself, here, from the agent's report, the
// last submission and its own verdict on it, and its record. The rules, in order:
//
// - No report: unconfirmed. Nobody measures the exit.
// - The agent's direct, unstable and stopped-following pass through: it measured them.
// - The agent's unconfirmed passes through, but for the fast thaw below.
// - Following stopped in the helper's record: stopped following, whatever the agent says.
// - The agent's confirmed(z) stays confirmed only when the helper's verdict for that same exit
//   (the last submission, when its zone is z's) took it or found it unchanged, and z is the
//   accepted zone. Otherwise a home or direct refusal makes the exit direct; a refusal for too
//   many region changes, stopped following; anything else (no verdict for that exit, a passing
//   refusal, a zone that is no longer the accepted one), unconfirmed.
// - A manual zone (an administrator's) counts as confirmed for the lock: the exit's zone is not
//   followed then, so the verdict may refuse it as "manual zone" and z may be any zone. Home and
//   direct still make it direct.
//
// The fast thaw (spec v2 §2.4): every wake and every change of the network makes the agent's exit
// unconfirmed for ten seconds and more, and each would freeze the protected apps for that long.
// But the exit's address belongs to the node, not to the local network: when the client is read
// again in global mode with its TUN on, GLOBAL not ending at DIRECT and the same node as when the
// accepted zone was last confirmed (the same node epoch), the exit counts as confirmed at once,
// while the agent checks it again in the background. It holds only right after the change: the
// pair must have been first confirmed before it (a node or zone confirmed since is the agent's
// fresh word, and its going unconfirmed again is a disagreement), and only for `fastThawWindow`,
// so that a background check that fails, or finds the exit moved and cannot locate it, still
// freezes the apps. The window runs from the first change the fast thaw carried the pair across
// since the agent last confirmed it, however many changes follow: each change makes the agent
// abandon its check and settle again, so a network that changes faster than a check takes would
// otherwise keep the apps thawed, on a pair nobody has checked since, for as long as it does.
// Never without a client read (the cautious path: the apps wait for the check), never when the
// node changed, never when the agent says direct, unstable or stopped following, never when the
// helper's record says stopped, never after a refusal.
//
// The zone of a confirmed exit is the window's only: nothing here prints it.

/// The client's node and the accepted zone the exit was last confirmed with, and when. The helper
/// keeps it in its record, so that the fast thaw also works after the helper restarted.
public struct ConfirmedPair: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The agent's counter for the node at the end of the client's GLOBAL group (`ClientSummary`).
    public var nodeEpoch: Int
    /// The accepted zone, in this Mac's spelling.
    public var zone: ZoneID
    /// When the exit was first confirmed with this node and zone (confirmed again, the pair keeps it).
    public var at: Timestamp
    /// The wake or change of the network the fast thaw carried the exit across since the agent
    /// last confirmed it with this node and zone; `nil` when it has not. The fast thaw holds for
    /// `LockExit.fastThawWindow` from that change, whatever changes follow, until the agent
    /// confirms the exit again.
    public var thawedAcross: Timestamp?

    public init(nodeEpoch: Int, zone: ZoneID, at: Timestamp, thawedAcross: Timestamp? = nil) {
        self.nodeEpoch = nodeEpoch
        self.zone = zone
        self.at = at
        self.thawedAcross = thawedAcross
    }

    public var description: String { "a confirmed node and zone" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum LockExit {
    /// How long after a wake or a change of the network the fast thaw may hold: the agent's settle
    /// delay (10 s), an echo that times out (8 s) and the next one, with room to spare. A background
    /// check that has not confirmed the exit by then leaves it to the agent: the apps freeze.
    public static let fastThawWindow: Double = 30

    /// Which rule gave the exit, for tests and the helper's log.
    public enum Basis: String, Equatable, Sendable, CaseIterable {
        /// No report from the agent.
        case noReport
        /// The agent's own state, passed through.
        case agent
        /// Following stopped in the helper's record.
        case followingStopped
        /// The agent's confirmed exit, and the helper's verdict for that same exit.
        case verdict
        /// An administrator fixed the zone: the agent's confirmed exit counts.
        case manualZone
        /// The agent says confirmed, and the helper has no verdict for that exit.
        case noVerdict
        /// The node and zone confirmed before the latest wake or change of the network.
        case fastThaw
    }

    /// The composed exit, why, and the confirmed pair the helper keeps from now on.
    public struct Outcome: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
        public var exit: ExitState
        public var basis: Basis
        /// The pair to keep: a new one when the agent's own confirmation counts with a node or zone
        /// other than the pair's, dropped when the exit turned out to be something else or the
        /// accepted zone moved on, kept otherwise (with the change a fast thaw carries it across,
        /// which the agent's next confirmation clears).
        public var pair: ConfirmedPair?

        public var description: String {
            "exit \(exit) (\(basis.rawValue))" + (pair == nil ? ", no confirmed pair" : ", a confirmed pair")
        }

        public var customMirror: Mirror { Mirror(self, children: []) }
    }

    /// The exit the lock goes by. `confirmedPair` is the pair the helper last confirmed (its
    /// record's); `lastChange` is when the helper last saw the Mac wake or the network change
    /// (spec v2 §2.4's narrow list: the primary interface, the default route, the DNS servers, the
    /// proxy settings), `nil` when it has not since it started.
    public static func compose(agent: AgentReport?, lastSubmission: ExitProposalSubmission?, lastVerdict: HelperVerdict?,
                               record: HelperRecord, confirmedPair: ConfirmedPair?, lastChange: Timestamp?,
                               now: Timestamp) -> ExitState {
        evaluate(agent: agent, lastSubmission: lastSubmission, lastVerdict: lastVerdict, record: record,
                 confirmedPair: confirmedPair, lastChange: lastChange, now: now).exit
    }

    /// The same, with the rule that gave it and the pair to keep.
    public static func evaluate(agent: AgentReport?, lastSubmission: ExitProposalSubmission?, lastVerdict: HelperVerdict?,
                                record: HelperRecord, confirmedPair: ConfirmedPair?, lastChange: Timestamp?,
                                now: Timestamp) -> Outcome {
        // The pair as far as it still describes the accepted zone.
        let kept = confirmedPair.flatMap { pair in sameZone(pair.zone, record.acceptedZone) ? pair : nil }
        guard let report = agent else { return Outcome(exit: .unconfirmed, basis: .noReport, pair: kept) }

        func fastThaw(_ zone: ZoneID?) -> Outcome? {
            guard let pair = kept, let change = lastChange, zone.map({ sameZone($0, pair.zone) }) ?? true,
                  fastThawHolds(report: report, lastVerdict: lastVerdict, record: record, pair: pair, lastChange: change, now: now)
            else { return nil }
            // The pair remembers the change it is carried across, so that the next ones do not
            // carry it further.
            var carried = pair
            carried.thawedAcross = pair.thawedAcross ?? change
            return Outcome(exit: .confirmed(pair.zone), basis: .fastThaw, pair: carried)
        }

        let z: ZoneID
        switch report.exit {
        case .direct, .unstable, .stoppedFollowing:
            // The exit was seen to be something else than the pair says.
            return Outcome(exit: report.exit, basis: .agent, pair: nil)
        case .unconfirmed:
            return fastThaw(nil) ?? Outcome(exit: .unconfirmed, basis: .agent, pair: kept)
        case .confirmed(let zone):
            z = zone
        }

        if record.following == .stopped { return Outcome(exit: .stoppedFollowing, basis: .followingStopped, pair: nil) }

        // The helper's word on this very exit: the last submission, when it was for this zone.
        // A verdict on another exit says nothing about this one.
        let verdict = lastSubmission.map { sameZone($0.zone, z) } == true ? lastVerdict : nil
        let manual = record.following == .manual
        func confirmed(_ basis: Basis) -> Outcome {
            // The pair names the node the client names now; without a client read there is no
            // node to name, and the pair stays as it was. The same node and zone confirmed again
            // keep the time they were first confirmed: the helper composes at every event, and a
            // report sent just before a change, composed just after it, must not make the pair
            // look as if it was confirmed after the change.
            guard let client = report.client, client.status == .read else { return Outcome(exit: .confirmed(z), basis: basis, pair: kept) }
            let zone = record.acceptedZone ?? z
            if let pair = kept, pair.nodeEpoch == client.nodeEpoch, sameZone(pair.zone, zone) {
                // The agent's word on this node and zone: the next change gets its window again.
                var renewed = pair
                renewed.thawedAcross = nil
                return Outcome(exit: .confirmed(z), basis: basis, pair: renewed)
            }
            return Outcome(exit: .confirmed(z), basis: basis, pair: ConfirmedPair(nodeEpoch: client.nodeEpoch, zone: zone, at: now))
        }

        switch verdict {
        case nil:
            return fastThaw(z) ?? Outcome(exit: .unconfirmed, basis: .noVerdict, pair: kept)
        case .accept?, .refuse(.unchanged)?:
            if manual { return confirmed(.manualZone) }
            return sameZone(z, record.acceptedZone) ? confirmed(.verdict) : Outcome(exit: .unconfirmed, basis: .verdict, pair: kept)
        case .refuse(.manualZone)? where manual:
            return confirmed(.manualZone)
        case .refuse(.homeNetwork)?, .refuse(.evidenceDirect)?:
            return Outcome(exit: .direct, basis: .verdict, pair: nil)
        case .refuse(.followingStopped)?, .refuse(.tooManyRegionChanges)?:
            return Outcome(exit: .stoppedFollowing, basis: .verdict, pair: nil)
        case .refuse?:
            return Outcome(exit: .unconfirmed, basis: .verdict, pair: kept)
        }
    }

    /// The fast thaw's conditions, all of them (see the top of this file).
    private static func fastThawHolds(report: AgentReport, lastVerdict: HelperVerdict?, record: HelperRecord, pair: ConfirmedPair,
                                      lastChange: Timestamp?, now: Timestamp) -> Bool {
        // Right after a wake or a change of the network the helper saw itself, with a pair first
        // confirmed before it. A clock stepped back a little after a wake (a time server) still
        // counts as right after; one stepped further is no moment to thaw at.
        guard let change = lastChange, change.isFinite, now.isFinite, pair.at.isFinite, pair.at <= change,
              abs(now - change) <= fastThawWindow else { return false }
        // However many changes followed, the window runs from the first one the pair was carried
        // across since the agent last confirmed it.
        if let first = pair.thawedAcross, !(first.isFinite && abs(now - first) <= fastThawWindow) { return false }
        guard record.following != .stopped, sameZone(pair.zone, record.acceptedZone) else { return false }
        // The client read, everything through one node, and that node the one of the pair.
        guard let client = report.client, client.isGlobalThroughTUN, client.nodeEpoch == pair.nodeEpoch else { return false }
        // The helper's last word on the agent's exit was no refusal (but the two that are not one).
        if case .refuse(let reason)? = lastVerdict {
            return reason == .unchanged || (reason == .manualZone && record.following == .manual)
        }
        return true
    }

    /// Two zones that are the same zone under whichever names; `false` when either is not known
    /// or cannot be a zone's name.
    private static func sameZone(_ a: ZoneID?, _ b: ZoneID?) -> Bool {
        guard let a = a, let b = b, ZoneCatalog.isPassable(a), ZoneCatalog.isPassable(b) else { return false }
        return ZoneCatalog.equivalent(a, b)
    }
}

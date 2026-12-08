import Foundation

// The fixes the agent carries out itself (0.3.0, spec v2 §1 and §4): what lives in the user's own
// preferences, which the root helper leaves to the user's own process.
//
// - The region format (`AppleLocale` in the user's global domain) follows the country of the
//   exit, in the user's own language: "zh-Hans_CN" becomes "zh-Hans_JP". Only when the exit's
//   country changes: a format the user picks by hand afterwards stays until the next country
//   (fixes-that-bite b: every write is a change the user sees, in dates, numbers, units and the
//   first day of the week; the window says so). Only for an exit the helper composed as
//   confirmed in the agent's own measured zone (`ProtectionAgent.confirmedExitCountry`): the
//   country of an exit the helper refused may be the real one.
// - The stored "selected city" entries of the user's own global domain are removed (the helper
//   removes those of every user's domain); looked at again after each change of the zone and
//   every few minutes, since the system writes them back when the zone changes by hand.
//
// The region format's original is recorded before the first change (`FixRecord`, record before
// write) in the agent's state directory, which only the user can read: it is the user's own
// setting. Taking it back is three-way (`FixPlan.restore`): a format the user changed since stays
// theirs. The uninstaller's `restore` does it. The stored cities are removed without their
// originals: they name the home (its zone, its city, its coordinates), and every unsandboxed app of
// the user can read the state directory (review agent-json-keeps-real-city). macOS writes them
// again the next time the zone is set in System Settings; the helper keeps the originals of the
// other domain where only root reads them.
//
// Nothing here prints a value: a region names the home country, a city the home.

/// The agent's fixes and where they stand, kept in its state directory (0600).
public struct AgentFixState: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// What the agent changed and what was there before.
    public var record = FixRecord()
    /// The exit country the region format was last set for (two capital letters); `nil` before the
    /// first. A country is no zone and no address, and it is the region format already shown.
    public var regionCountry: String?
    /// Where each of the agent's fixes stands.
    public var status: [FixID: FixStatus] = [:]
    /// What a later version wrote that this one does not know (0.4.1, U15.1 H), exactly as read
    /// and written back unchanged: the statuses of fixes that are not this version's agent fixes,
    /// and fields of its own. Never interpreted. Its entries in the record are `FixRecord`'s.
    public private(set) var unknownStatus: [String: JSONValue] = [:]
    public private(set) var unknownFields: [String: JSONValue] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        record = (try? container.decodeIfPresent(FixRecord.self, forKey: .record)) ?? FixRecord()
        // A stored city's original from an earlier build is dropped: it is written no more.
        record.entries.removeAll { if case .cityKey = $0.target { return true } else { return false } }
        regionCountry = (try? container.decodeIfPresent(String.self, forKey: .regionCountry)).flatMap { FixPlan.countryCode($0) }
        var statuses: [FixID: FixStatus] = [:]
        if let names = try? container.decodeIfPresent([String: JSONValue].self, forKey: .status) {
            for (name, value) in names {
                guard let fix = FixID(rawValue: name), AgentFixes.fixes.contains(fix) else {
                    unknownStatus[name] = value
                    continue
                }
                // A status of this version's fix that it cannot read is left out (the fix then
                // reads as not yet tried), as before.
                guard case .string(let text) = value, let state = FixStatus(rawValue: text) else { continue }
                statuses[fix] = state
            }
        }
        status = statuses
        unknownFields = UnknownKeys.read(from: decoder, known: AgentFixState.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(record, forKey: .record)
        try container.encodeIfPresent(regionCountry, forKey: .regionCountry)
        var statuses = unknownStatus
        for (fix, state) in status { statuses[fix.rawValue] = .string(state.rawValue) }
        try container.encode(statuses, forKey: .status)
        try UnknownKeys.write(unknownFields, to: encoder, known: AgentFixState.knownKeys)
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case record, regionCountry, status
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    /// Afresh for this version's fixes (all of them taken back), with what a later version wrote
    /// kept as it was: its entries in the record, its statuses, its fields.
    public var afreshKeepingLaterVersions: AgentFixState {
        var out = AgentFixState()
        out.record = record.withoutKnownEntries
        out.unknownStatus = unknownStatus
        out.unknownFields = unknownFields
        return out
    }

    public var description: String {
        "agent fixes: \(record.entries.count) setting(s) changed, region " + (regionCountry == nil ? "never set" : "set")
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum AgentFixes {
    /// The agent's fixes. The stored cities are the helper's fix too, for the other domain.
    public static let fixes: [FixID] = [.regionFollowsExit, .cityKeysRemoved]

    /// The steps to take now. The region format is planned only for a country other than the one
    /// it was last set for; the user's stored cities whenever they are there. Only entries of the
    /// user's own domain are ever planned: the other domain is root's.
    public static func plan(facts: FixFacts, state: AgentFixState, exitCountry: String?) -> [FixStep] {
        var wanted: Set<FixID> = [.cityKeysRemoved]
        if let country = FixPlan.countryCode(exitCountry), country != state.regionCountry { wanted.insert(.regionFollowsExit) }
        return FixPlan.plan(current: userOnly(facts), wanted: wanted, exitCountry: exitCountry).filter(isUsers)
    }

    /// Whether the original a step replaces is recorded: not a stored city's (see the top).
    public static func keepsOriginal(_ step: FixStep) -> Bool {
        if case .cityKey = step.target { return false }
        return true
    }

    /// After the steps were tried: the state to keep. `applied` holds the steps that took (the
    /// value read back is the one set). The record must already hold every step (`FixRecord.record`
    /// before the first write); a step that did not take leaves its entry, which a restore finds
    /// unchanged and forgets.
    public static func settle(_ state: AgentFixState, steps: [FixStep], applied: [FixStep], facts: FixFacts,
                              exitCountry: String?) -> AgentFixState {
        var next = state
        let failed = steps.filter { !applied.contains($0) }
        // The region format.
        let country = FixPlan.countryCode(exitCountry)
        let regionSteps = steps.filter { $0.fix == .regionFollowsExit }
        if FixPlan.blockers(current: userOnly(facts), wanted: [.regionFollowsExit], exitCountry: exitCountry).contains(where: { $0.reason == .unreadable }),
           country != nil, country != state.regionCountry {
            next.status[.regionFollowsExit] = .cannotOnThisMac
        } else if regionSteps.contains(where: failed.contains) {
            next.status[.regionFollowsExit] = .cannotOnThisMac
        } else if let country = country {
            if country != state.regionCountry { next.regionCountry = country }
            next.status[.regionFollowsExit] = .applied
        } else if next.status[.regionFollowsExit] == nil {
            // No confirmed exit yet: the format waits for its country.
            next.status[.regionFollowsExit] = .pending
        }
        // The stored cities.
        if userOnly(facts).cityKeys == nil {
            next.status[.cityKeysRemoved] = .cannotOnThisMac
        } else if steps.contains(where: { $0.fix == .cityKeysRemoved && failed.contains($0) }) {
            next.status[.cityKeysRemoved] = .cannotOnThisMac
        } else {
            next.status[.cityKeysRemoved] = .applied
        }
        return next
    }

    /// Taking the agent's fixes back (the uninstaller's `restore`): three-way, the user's own
    /// changes since stay.
    public static func restore(_ state: AgentFixState, facts: FixFacts) -> FixRestore {
        FixPlan.restore(record: state.record, current: userOnly(facts))
    }

    /// The facts with the stored cities of the user's own domain only.
    static func userOnly(_ facts: FixFacts) -> FixFacts {
        var out = facts
        out.cityKeys = facts.cityKeys.map { $0.filter { $0.key.scope == .currentUser } }
        return out
    }

    static func isUsers(_ step: FixStep) -> Bool {
        switch step.target {
        case .regionFormat: return step.fix == .regionFollowsExit
        case .cityKey(let key): return key.scope == .currentUser && step.fix == .cityKeysRemoved
        default: return false
        }
    }
}

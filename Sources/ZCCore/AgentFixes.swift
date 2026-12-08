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
// - The preferred languages (`AppleLanguages`, same domain) follow with it (0.4.1): the region of
//   each entry takes the exit's country ("en-CN" becomes "en-JP"), language and script kept, an
//   entry without a region left without one (`FixPlan.preferredLanguages`). Set once per country
//   too, apart from the format (`languagesCountry`), so that an agent updated from 0.4.0, whose
//   format is already set, sets them for the country it has.
// - The stored "selected city" entries of the user's own global domain are removed (the helper
//   removes those of every user's domain); looked at again after each change of the zone and
//   every few minutes, since the system writes them back when the zone changes by hand.
//
// The region format's original is recorded before the first change (`FixRecord`, record before
// write) in the agent's state directory, which only the user can read: it is the user's own
// setting. The languages' original is recorded the same way, in a file of its own
// (`<home>/languages.json`, `AgentLanguagesFile`; security review 0.4.1): an agent of 0.4.0 reads
// agent.json with its own keys and writes back only those, so whatever 0.4.1 kept there for the
// languages would be gone after one run of 0.4.0 (an update rolled back, the 0.4.0 install command
// run by hand), and in `record` it would cost the region format's original too (0.4.0 drops all of
// `record` over a target it does not know). No 0.4.0 code reads or writes languages.json. Taking
// them back is three-way (`FixPlan.restore`): a format the user changed since stays theirs. The
// uninstaller's `restore` does it. The stored cities are removed without their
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
    /// What the agent changed of the preferred languages and what was there before (0.4.1): kept
    /// in languages.json, never in agent.json (see the top, `AgentLanguagesFile`).
    public var languages = FixRecord()
    /// The exit country the preferred languages were last set for; `nil` before the first. Kept
    /// with `languages`.
    public var languagesCountry: String?
    /// Fields of languages.json a later version wrote, exactly as read.
    public private(set) var languagesUnknownFields: [String: JSONValue] = [:]
    /// What a later version wrote that this one does not know (0.4.1, U15.1 H), exactly as read
    /// and written back unchanged: the statuses of fixes that are not this version's agent fixes,
    /// and fields of its own. Never interpreted. Its entries in the records are `FixRecord`'s.
    public private(set) var unknownStatus: [String: JSONValue] = [:]
    public private(set) var unknownFields: [String: JSONValue] = [:]

    public init() {}

    /// Call with the steps of a plan BEFORE carrying them out: each original goes where it is
    /// kept (not a stored city's, `AgentFixes.keepsOriginal`).
    ///
    /// The preferred languages as the user changed them since the agent's last write (a language
    /// added, say) are rebased first (security review 0.4.1): the original on record becomes the
    /// list now with each entry the agent wrote mapped back to the entries it came from, the
    /// user's own entries as they are (`FixPlan.languagesRebased`). Otherwise the restore, finding
    /// the agent's new list, would put back the list of before the first change, and what the user
    /// added in between would be gone.
    public mutating func recordBeforeWrite(_ steps: [FixStep], at now: Timestamp) {
        let kept = steps.filter(AgentFixes.keepsOriginal)
        record.record(kept.filter { $0.target != .preferredLanguages }, at: now)
        for step in kept where step.target == .preferredLanguages {
            if let existing = languages.entry(for: .preferredLanguages), step.original != existing.ours,
               case .list(let found) = step.original, case .list(let before) = existing.original {
                let rebased = FixPlan.languagesRebased(found, original: before, previousCountry: languagesCountry)
                languages.rebase(.preferredLanguages, original: .list(rebased), at: now)
            }
            languages.record([step], at: now)
        }
    }

    /// Call with `FixRestore.forget` once the restore's steps have succeeded.
    public mutating func forget(_ targets: [FixTarget]) {
        record.forget(targets)
        languages.forget(targets)
    }

    /// Nothing the agent changed is left on record.
    public var nothingOnRecord: Bool { record.entries.isEmpty && languages.entries.isEmpty }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        record = (try? container.decodeIfPresent(FixRecord.self, forKey: .record)) ?? FixRecord()
        // A stored city's original from an earlier build is dropped: it is written no more.
        record.entries.removeAll { if case .cityKey = $0.target { return true } else { return false } }
        record.entries.removeAll { $0.target == .preferredLanguages }
        regionCountry = (try? container.decodeIfPresent(String.self, forKey: .regionCountry)).flatMap { FixPlan.countryCode($0) }
        // Where a development build of 0.4.1 kept the languages: read, never written back here
        // (`encode`). `Store.loadAgentState` takes them only while there is no languages.json.
        languages = (try?container.decodeIfPresent(FixRecord.self, forKey: .languages)) ?? FixRecord()
        languages.entries.removeAll { $0.target != .preferredLanguages }
        languagesCountry = (try? container.decodeIfPresent(String.self, forKey: .languagesCountry)).flatMap { FixPlan.countryCode($0) }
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

    // As 0.4.0 wrote it, then what a later version wrote. The languages are not written here:
    // they go to languages.json (`Store.saveAgentState`).
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(record, forKey: .record)
        try container.encodeIfPresent(regionCountry, forKey: .regionCountry)
        var statuses = unknownStatus
        for (fix, state) in status { statuses[fix.rawValue] = .string(state.rawValue) }
        try container.encode(statuses, forKey: .status)
        try UnknownKeys.write(unknownFields, to: encoder, known: AgentFixState.knownKeys)
    }

    /// `languages` and `languagesCountry` are known so that they are never kept as a later
    /// version's fields: a development build of 0.4.1 wrote them there, and they are not written
    /// back.
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case record, regionCountry, status, languages, languagesCountry
    }

    /// What languages.json holds.
    public var languagesFile: AgentLanguagesFile {
        AgentLanguagesFile(record: languages, country: languagesCountry, unknownFields: languagesUnknownFields)
    }

    /// Takes what languages.json holds, in place of anything read from agent.json.
    public mutating func adopt(_ file: AgentLanguagesFile) {
        languages = file.record
        languages.entries.removeAll { $0.target != .preferredLanguages }
        languagesCountry = file.country
        languagesUnknownFields = file.unknownFields
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    /// Afresh for this version's fixes (all of them taken back), with what a later version wrote
    /// kept as it was: its entries in the record, its statuses, its fields, and the country of a
    /// setting it holds (`FixRecord.laterTargets`).
    public var afreshKeepingLaterVersions: AgentFixState {
        var out = AgentFixState()
        out.record = record.withoutKnownEntries
        out.languages = languages.withoutKnownEntries
        out.languagesUnknownFields = languagesUnknownFields
        if record.isLaterVersions(.regionFormat) { out.regionCountry = regionCountry }
        if languages.isLaterVersions(.preferredLanguages) { out.languagesCountry = languagesCountry }
        out.unknownStatus = unknownStatus
        out.unknownFields = unknownFields
        return out
    }

    public var description: String {
        "agent fixes: \(record.entries.count + languages.entries.count) setting(s) changed, region "
            + (regionCountry == nil ? "never set" : "set") + ", languages " + (languagesCountry == nil ? "never set" : "set")
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum AgentFixes {
    /// The agent's fixes. The stored cities are the helper's fix too, for the other domain.
    public static let fixes: [FixID] = [.regionFollowsExit, .cityKeysRemoved]

    /// The steps to take now. The region format is planned only for a country other than the one
    /// it was last set for, and the preferred languages the same way, each on its own; the user's
    /// stored cities whenever they are there. Only entries of the user's own domain are ever
    /// planned: the other domain is root's.
    ///
    /// A setting a later version holds in the record (`FixRecord.laterTargets`) is never planned:
    /// its original is in an entry this version cannot read. And the preferred languages are not
    /// planned when nothing is on record for them and every region in the list is the exit's
    /// country already (security review 0.4.1, defence in depth): such a list may be one the agent
    /// wrote itself whose record is gone, which is no original to keep, and nothing would change
    /// but the spelling (`FixPlan.languagesAlreadyFor`).
    public static func plan(facts: FixFacts, state: AgentFixState, exitCountry: String?) -> [FixStep] {
        var wanted: Set<FixID> = [.cityKeysRemoved]
        let country = FixPlan.countryCode(exitCountry)
        if let country = country, country != state.regionCountry || country != state.languagesCountry { wanted.insert(.regionFollowsExit) }
        return FixPlan.plan(current: userOnly(facts), wanted: wanted, exitCountry: exitCountry).filter(isUsers).filter { step in
            if state.record.isLaterVersions(step.target) || state.languages.isLaterVersions(step.target) { return false }
            switch step.target {
            case .regionFormat: return country != state.regionCountry
            case .preferredLanguages:
                guard let country = country, country != state.languagesCountry else { return false }
                if state.languages.entry(for: .preferredLanguages) == nil, case .list(let found) = step.original,
                   FixPlan.languagesAlreadyFor(found, country: country) {
                    return false
                }
                return true
            default: return true
            }
        }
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
        // The preferred languages: set for this country once read and not refused; tried again at
        // the next check otherwise. A setting a later version holds (`FixRecord.laterTargets`) keeps
        // the country that version set it for: this one changed nothing.
        if let country = country, facts.preferredLanguages != nil, !state.languages.isLaterVersions(.preferredLanguages),
           !steps.contains(where: { $0.target == .preferredLanguages && failed.contains($0) }) {
            next.languagesCountry = country
        }
        if FixPlan.blockers(current: userOnly(facts), wanted: [.regionFollowsExit], exitCountry: exitCountry).contains(where: { $0.reason == .unreadable }),
           country != nil, country != state.regionCountry {
            next.status[.regionFollowsExit] = .cannotOnThisMac
        } else if regionSteps.contains(where: failed.contains) {
            next.status[.regionFollowsExit] = .cannotOnThisMac
        } else if let country = country,
                  (state.record.isLaterVersions(.regionFormat) && state.regionCountry != country)
                    || (state.languages.isLaterVersions(.preferredLanguages) && state.languagesCountry != country) {
            // A later version holds the setting, set for another country: this version does not
            // change it, so it does not follow the exit. Not done; the window gives the way to do it
            // by hand (security review 0.4.1).
            next.status[.regionFollowsExit] = .cannotOnThisMac
        } else if let country = country {
            if country != state.regionCountry, !state.record.isLaterVersions(.regionFormat) { next.regionCountry = country }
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
    /// changes since stay. The preferred languages with the rest.
    public static func restore(_ state: AgentFixState, facts: FixFacts) -> FixRestore {
        var out = FixPlan.restore(record: state.record, current: userOnly(facts))
        let languages = FixPlan.restore(record: state.languages, current: facts)
        out.steps += languages.steps
        out.forget += languages.forget
        out.conflicts += languages.conflicts
        out.unreadable += languages.unreadable
        return out
    }

    /// The facts with the stored cities of the user's own domain only.
    static func userOnly(_ facts: FixFacts) -> FixFacts {
        var out = facts
        out.cityKeys = facts.cityKeys.map { $0.filter { $0.key.scope == .currentUser } }
        return out
    }

    static func isUsers(_ step: FixStep) -> Bool {
        switch step.target {
        case .regionFormat, .preferredLanguages: return step.fix == .regionFollowsExit
        case .cityKey(let key): return key.scope == .currentUser && step.fix == .cityKeysRemoved
        default: return false
        }
    }
}

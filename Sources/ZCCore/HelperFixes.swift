import Foundation

// The root helper's share of the reversible fixes (0.3.0, spec v2 §1 and §3): what it carries out
// itself, how it keeps the originals, and where each fix stands.
//
// - The helper's fixes: Location Services off, the stored cities of every user (the any-user
//   domain) removed, IPv6 off on physical services (only while that is safe, `FixPlan.ipv6Decision`),
//   a generic computer name, ipconfig's verbose mode off. The region format and the user's own
//   stored cities are the agent's; the automatic time zone is no longer written at all.
// - The originals live in the record (`HelperOriginals`), recorded before the first change and
//   never overwritten while it stands. Taking a fix back is three-way (`FixPlan.restore`): the
//   record of what the helper changed is rebuilt from the originals and the values the fixes set,
//   and only a setting that still holds the helper's value gets its original back.
// - The stored cities are kept as one blob: every entry of the any-user domain as it was before
//   the first removal. An entry that is not in the blob was not there before ZoneCloak; one that
//   appears later is the system's doing (it writes the city of a zone it is set to) and is no
//   original.
// - Location Services are read from locationd's own preferences, and where those cannot be read,
//   from CoreLocation as the helper's process sees it (`locationReading`), so that the fix has an
//   original to record either way. They are written as locationd's account and locationd is then
//   restarted (`LocationdRestart`), and verified by their effect, as the agent's CLLocationManager
//   reads them: a write the agent does not see take within `locationCheckLimit` is "cannot on this
//   Mac", and the lock keeps its reason; the window then gives the one-click way.
// - A write is worth nothing until locationd reads it, and the file alone never says that it did.
//   So the file read again never decides how a Location Services step went: the write and the
//   restart do (`LocationWrite`). Where nothing could be stopped the write is undone, so that the
//   file says what locationd holds; a write that stands without a restart seen to work is finished
//   later by a restart alone (`restartsLocationdAlone` for the fix, `HelperFixState.locationRestartOwed`
//   for its restore).
// - The file can be ahead of locationd before a write: it holds an earlier write of the helper's
//   that locationd never read (0.3.0 left every Mac whose locationd it could not restart so: off
//   in the file, on in locationd). The value a write replaces is then not what locationd holds,
//   the value written is, and such a write is never undone (`LocationWrite.fileAhead`): it stands,
//   and the restart it is still owed is made later, as above.
// - Nothing is tried in a loop: a fix that did not take is tried again when an administrator asks
//   for the fixes again, and once at every start of the helper (`tryable`): it may have failed only
//   because its setting could not be read then. Since 0.4.0 Location Services that the agent reads
//   on are also tried again by themselves, a bounded number of times (`LocationRetry`).
//
// Nothing here prints a value: names, cities and services are the user's.

/// Where the helper's fixes stand, kept next to the record (root-only, 0600).
public struct HelperFixState: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The fixes the administrator asked for, each once, in the order of `FixID`.
    public private(set) var wanted: [FixID] = []
    /// Where each wanted fix of the helper's stands.
    public var status: [FixID: FixStatus] = [:]
    /// When the Location Services write was made (or locationd restarted for an earlier write),
    /// while the agent has not yet seen it take.
    public var locationWrittenAt: Timestamp?
    /// A stored city came back after the helper removed it (re-checked after each change of the
    /// zone and on a slow timer).
    public var cityKeysReturned = false
    /// Taking the Location Services fix back wrote the original into locationd's preferences, and
    /// locationd has not been seen to read it (`LocationWrite.Result.restartOwed`): the file reads
    /// as the original while locationd may still hold the helper's value. Until a restart takes
    /// effect the original stays on record and Location Services count as not put back
    /// (`HelperFixes.notBack`). It outlives what is wanted: a restore wants nothing.
    public var locationRestartOwed = false
    /// The Location Services fix stopped being wanted while it had not been seen to take (it stood
    /// as pending or as impossible): its write may stand in locationd's file while locationd holds
    /// the setting from before, which is how 0.3.0 left a Mac whose locationd it could not restart.
    /// Taking the fix back then writes what locationd holds already, and such a write is not undone
    /// where nothing can be stopped (`LocationWrite.fileAhead`). What is wanted drops the status
    /// before the pass that takes the fix back can read it, and the helper may be started in
    /// between, so what the status said is kept here. It ends when a write of the restore's stands
    /// in the file (`tookBack`), and when the fix is given up again after it was seen to take.
    public var locationNeverTook = false
    /// What a later version wrote that this one does not know (0.4.1, U15.1 H), exactly as read and
    /// written back unchanged: fixes it wanted, by name in the order read; their statuses; and
    /// fields of its own. Never interpreted: this version neither carries out nor takes back a
    /// fix it does not know, and choosing the fixes it knows (`setWanted`) leaves them as they are.
    public private(set) var unknownWanted: [String] = []
    public private(set) var unknownStatus: [String: String] = [:]
    public private(set) var unknownFields: [String: JSONValue] = [:]

    public init() {}

    /// A helper's first state, before an administrator chose: every fix of the helper's is wanted
    /// (spec v2 §1: the helper turns Location Services off, removes the stored cities, gives the
    /// Mac a generic name, turns ipconfig's verbose mode off, and IPv6 off where that is safe). The
    /// install script's administrator authorised the helper to do so; `applyFixes` changes the
    /// choice, and `restoreAll` takes everything back. An opt-in fix (`HelperFixes.optInFixes`, the
    /// system DNS following the VPN) is not among them: only an administrator turns it on.
    public static var initial: HelperFixState {
        var state = HelperFixState()
        state.setWanted(HelperFixes.defaultFixes)
        return state
    }

    public mutating func setWanted(_ fixes: [FixID]) {
        let set = Set(fixes)
        // The status goes with the fix; whether it was ever seen to take is still needed to take
        // it back. No status says nothing new: a restore says twice that nothing is wanted.
        if !set.contains(.locationServicesOff), let stood = status[.locationServicesOff] {
            locationNeverTook = stood == .pending || stood == .cannotOnThisMac
        }
        wanted = FixID.allCases.filter(set.contains)
        status = status.filter { set.contains($0.key) }
        if !set.contains(.locationServicesOff) { locationWrittenAt = nil }
        if !set.contains(.cityKeysRemoved) { cityKeysReturned = false }
    }

    public func isWanted(_ fix: FixID) -> Bool { wanted.contains(fix) }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case wanted, status, locationWrittenAt, cityKeysReturned, locationRestartOwed, locationNeverTook, wantedAsWritten
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    /// The last version that knows no field `wantedAsWritten`: what it chose is told by the field
    /// it kept unchanged (`HelperFixState.olderChoseSince`).
    static let lastWithoutWantedAsWritten: VersionTriple = (0, 4, 5)

    /// Whether a helper that keeps `wantedAsWritten` without knowing it (0.4.5 and before) chose
    /// the fixes since this file was last written by one that knows it (round 8): the wanted
    /// names read (`read`, known or not) are no longer the ones written with them (`written`, the
    /// field). In any order: a later version writes the same names in its own. No field (a file
    /// of 0.4.5's own, or one written before 0.4.6): `false`. Not seen: 0.4.5's restore-all with
    /// nothing it knows wanted leaves the file as it was (an accepted limit; the 0.4.6 defaults
    /// are wanted from the first start, so this takes a choice of none of them first).
    static func olderChoseSince(read: [String], written: [String]?) -> Bool {
        guard let written = written else { return false }
        return Set(read) != Set(written)
    }

    // A fix or a status a newer helper wrote never makes the file unreadable. A fix this version
    // does not know is kept as it was read, with its status (U15.1 H); a status this version
    // cannot read, of a fix it knows, is left out as before (the fix then reads as pending).
    //
    // Round 8: an older helper's restore-all (`setWanted([])`) keeps the names it does not know
    // and their statuses, so an update back to 0.4.6 would turn 0.4.6's opt-in fixes on again with
    // stale statuses. When an older helper chose since (`olderChoseSince`), every fix newer than
    // it (`FixVersions.firstVersion` after `lastWithoutWantedAsWritten`) is dropped, wish and
    // status: what it chose stands, and nothing of 0.4.6's comes back without a new word.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var names = try container.decodeIfPresent([String].self, forKey: .wanted) ?? []
        let written = (try? container.decodeIfPresent([String].self, forKey: .wantedAsWritten)) ?? nil
        // A name this version does not know is newer than 0.4.5 as well (verification of round 8):
        // dropped with its status, or the next write would make both fields agree again.
        let olderChose = HelperFixState.olderChoseSince(read: names, written: written)
        if olderChose {
            names = names.filter { name in
                guard let fix = FixID(rawValue: name) else { return false }
                return FixVersions.firstVersion(fix) <= HelperFixState.lastWithoutWantedAsWritten
            }
        }
        setWanted(names.compactMap(FixID.init(rawValue:)))
        var seen = Set<String>()
        unknownWanted = names.filter { FixID(rawValue: $0) == nil && seen.insert($0).inserted }
        let statuses = try container.decodeIfPresent([String: String].self, forKey: .status) ?? [:]
        for (name, value) in statuses {
            guard let fix = FixID(rawValue: name) else {
                if !olderChose { unknownStatus[name] = value }
                continue
            }
            guard wanted.contains(fix), let state = FixStatus(rawValue: value) else { continue }
            status[fix] = state
        }
        unknownFields = UnknownKeys.read(from: decoder, known: HelperFixState.knownKeys)
        locationWrittenAt = (try? container.decodeIfPresent(Timestamp.self, forKey: .locationWrittenAt)) ?? nil
        cityKeysReturned = (try? container.decodeIfPresent(Bool.self, forKey: .cityKeysReturned)) ?? false
        locationRestartOwed = (try? container.decodeIfPresent(Bool.self, forKey: .locationRestartOwed)) ?? false
        locationNeverTook = (try? container.decodeIfPresent(Bool.self, forKey: .locationNeverTook)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // The wanted names twice (round 8): an older helper keeps the field unchanged
        // (`unknownFields`) when it chooses, so a difference tells this version it did.
        try container.encode(wanted.map(\.rawValue) + unknownWanted, forKey: .wanted)
        try container.encode(wanted.map(\.rawValue) + unknownWanted, forKey: .wantedAsWritten)
        var statuses = unknownStatus
        for (fix, state) in status { statuses[fix.rawValue] = state.rawValue }
        try container.encode(statuses, forKey: .status)
        try container.encodeIfPresent(locationWrittenAt, forKey: .locationWrittenAt)
        try container.encode(cityKeysReturned, forKey: .cityKeysReturned)
        try container.encode(locationRestartOwed, forKey: .locationRestartOwed)
        try container.encode(locationNeverTook, forKey: .locationNeverTook)
        try UnknownKeys.write(unknownFields, to: encoder, known: HelperFixState.knownKeys)
    }

    /// Every fix of the helper's and where it stands, for the status (`HelperStatus.fixes`): the
    /// agent's own fixes are not the helper's to report. An opt-in fix nobody asked for is left out,
    /// never sent as `notWanted`: an agent of 0.4.3 decodes the status strictly and refuses a fix it
    /// does not know, and it can only be wanted through an agent that knows it.
    public var report: [FixID: FixStatus] {
        var out: [FixID: FixStatus] = [:]
        for fix in HelperFixes.helperFixes {
            if wanted.contains(fix) {
                out[fix] = status[fix] ?? .pending
            } else if !HelperFixes.onWireOnlyWhenWanted.contains(fix) {
                out[fix] = .notWanted
            }
        }
        return out
    }

    public var description: String {
        "helper fixes: \(wanted.count) wanted, " + FixStatus.allCases.map { state in
            "\(status.values.filter { $0 == state }.count) \(state.rawValue)"
        }.joined(separator: ", ")
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What carrying out one step takes, on the macOS side.
public enum FixCommand: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    /// Run a program with these arguments (no shell); its output may hold a value and is not logged.
    case run(path: String, arguments: [String])
    /// One switch of IPConfiguration's control preferences (0.4.5, "HideWiFiInfo"), written through
    /// SCPreferences; `nil` removes the key.
    case ipconfigControl(key: String, value: Bool?)
    /// Location Services on or off: written as `_locationd`, then locationd restarted
    /// (`LocationdRestart`). What the two came to is a `LocationWrite.Result`.
    case locationServices(Bool)
    /// One stored city of the any-user domain: removed (`nil`) or written back from its blob.
    case cityKey(name: String, value: Data?)
    /// The network time servers' file written back as it was recorded (0.4.5, `TimeServer`): first
    /// systemsetup is told the first server (`first`, when there is one), so that timed hears of
    /// the change, then the file is replaced with `text`, root's, 0644.
    case timeServerFile(text: String, first: String?)

    public var description: String {
        switch self {
        case .run(let path, _): return "run \((path as NSString).lastPathComponent)"
        case .locationServices(let on): return "Location Services " + (on ? "on" : "off")
        case .cityKey(_, let value): return value == nil ? "remove a stored city" : "write a stored city back"
        case .ipconfigControl(let key, _): return "set ipconfig's \(key)"
        case .timeServerFile: return "write the network time servers' file back"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// Which fixes one run of the helper's looks at.
public enum HelperFixScope: String, Equatable, Sendable, CaseIterable {
    /// An administrator asked: every wanted fix, those that did not take before included.
    case admin
    /// The helper started (a fresh install, an update, a restart of the Mac or of macOS): every
    /// wanted fix, those that did not take before included. A fix may have failed only because its
    /// setting could not be read at the time (locationd's file among another host's, field review
    /// HELPER-SIP-1): skipped at every start, it would never be tried again. Once per start is no
    /// loop.
    case start
    /// After a zone change and every minute: the stored cities, which the system writes again
    /// when the zone changes. Nothing else is applied again: a fix is never looped.
    case cities
    /// The network changed what IPv6 should be (`FixPlan.ipv6Decision`).
    case ipv6
    /// The agent reads Location Services on while their fix is chosen (0.4.0, `LocationRetry`):
    /// that fix alone, also where it was found impossible before; `LocationRetry` bounds how often.
    case location
    /// The system DNS following the VPN (0.4.4): that fix alone, while not found impossible. Its
    /// steps and its status are `DNSFollow`'s; it never takes back what is not wanted.
    case dnsFollow
}

/// One write of Location Services by the helper, for the fix or for taking it back: what the write
/// and the restart that follows it came to. The write goes into locationd's preferences; locationd
/// holds the setting in memory and reads the file only when it starts. So how the step went is
/// decided here, from the write and the restart, and never by reading the file again: after a
/// write that took, the file reads as written whether or not locationd knows (review
/// BRANCH-HELPER-1: with another step carried out in the same run the file was read again, and a
/// fix whose restart had failed read "applied" for good).
public enum LocationWrite {
    public enum Result: String, Equatable, Sendable, CaseIterable {
        /// The write did not take: nothing changed.
        case notWritten
        /// Written, and locationd was restarted or reads the file when it starts.
        case tookEffect
        /// Written, and locationd was stopped but not seen back in time: it reads the file when
        /// launchd starts it, which nobody saw.
        case awaitsLocationd
        /// Written, nothing could be stopped, and the write was undone: the file says again what
        /// locationd holds, and nothing changed.
        case undone
        /// Written, nothing could be stopped, and the write could not be undone either: the file
        /// reads as written while locationd holds the old setting.
        case notUndone
        /// Written, nothing could be stopped, and the write was left as it is, because the file
        /// was ahead of locationd before it (`fileAhead`): the value written is the one locationd
        /// is taken to hold, and the value it replaced is not. Nobody saw locationd read it.
        case standsUnread

        /// The file holds the written value now.
        public var inFile: Bool { self == .tookEffect || self == .awaitsLocationd || self == .notUndone || self == .standsUnread }

        /// The step was made, as far as the helper can tell: for the fix, the agent's reading of
        /// the effect decides from here (`HelperFixes.locationStatus`).
        public var made: Bool { self == .tookEffect || self == .awaitsLocationd }

        /// The file holds a value locationd has not been seen to read: a restart is still owed.
        public var restartOwed: Bool { self == .awaitsLocationd || self == .notUndone || self == .standsUnread }

        /// What the log adds to the restart's own words; never the setting.
        public var logText: String {
            switch self {
            case .notWritten: return "the write did not take, so locationd was left as it is"
            case .tookEffect: return "the write stands"
            case .awaitsLocationd: return "the write stands, and whether it took effect is not known yet"
            case .undone: return "the write was undone, so the setting reads as locationd holds it"
            case .notUndone: return "the write could not be undone: the setting reads as written while locationd holds the old one"
            case .standsUnread: return "the write stands: locationd was not seen to read the setting it replaced, and a restart is still owed"
            }
        }
    }

    /// What a write that took came to, by how the restart went. Where nothing was stopped
    /// (`LocationdRestart.Outcome.nothingStopped`) locationd runs on with the setting it held. That
    /// is the value the write replaced, and `undo` writes it back so that the file matches
    /// locationd; unless the file was ahead of locationd before the write (`fileAhead`): then the
    /// value written is the one locationd holds, and writing the old one back would put the file
    /// wrong again (second review round: from the state 0.3.0 left, every restore ended with "off"
    /// in the file under a locationd that held "on", and Location Services went off at the next
    /// restart of the Mac, with ZoneCloak removed). `undo` is not called otherwise.
    public static func finish(restart: LocationdRestart.Outcome, fileAhead: Bool, undo: () -> Bool) -> Result {
        if restart.takesEffect { return .tookEffect }
        guard restart.nothingStopped else { return .awaitsLocationd }
        if fileAhead { return .standsUnread }
        return undo() ? .undone : .notUndone
    }

    /// Whether locationd's file is ahead of locationd before a write of `value`: the file holds an
    /// earlier write of the helper's that locationd was not seen to read, so locationd is taken to
    /// hold the other value still, which is the one written now.
    ///
    /// - The fix (`restoring` false) writes over a restore's write whose restart is owed
    ///   (`HelperFixState.locationRestartOwed`): the original in the file, the helper's value in
    ///   locationd. The agent's reading is not asked here: it may be from before the agent
    ///   stopped, and a write left standing on an old "off" would read as applied by that same
    ///   reading (`HelperFixes.locationCheck`) while locationd holds "on", with nothing to finish it.
    /// - Taking the fix back writes over a fix never seen to take
    ///   (`HelperFixState.locationNeverTook`), or the agent's last reading is the value being
    ///   written: CoreLocation's word is what locationd holds. A reading that is out of date errs
    ///   to the side of the original in the file, with the restart owed.
    ///
    /// Neither is proof, so a write that stands for this reason still counts as unread
    /// (`Result.standsUnread`): a restart is owed, and what was to be done is not reported done.
    public static func fileAhead(restoring: Bool, writing value: Bool, restartOwed: Bool, neverTook: Bool, agentReading: Bool?) -> Bool {
        restoring ? neverTook || agentReading == value : restartOwed
    }
}

/// What one pass over the fixes did about Location Services.
public enum LocationAttempt: Equatable, Sendable {
    /// Nothing: no step was planned or it could not be attempted, and no restart was owed.
    case nothing
    /// The setting was written (or the write was tried).
    case wrote(LocationWrite.Result)
    /// The file held the wanted value already, from a write locationd was not seen to read: only
    /// locationd was restarted.
    case restartedAlone(LocationdRestart.Outcome)
}

/// What one run of the helper's fixes found and did, as `HelperFixState.take` takes it in.
public struct HelperFixRun: Equatable, Sendable {
    /// The fixes the run looked at (`HelperFixes.tryable`).
    public var tried: Set<FixID>
    /// Those of them it planned steps for: all but IPv6 while that waits for its moment.
    public var planned: Set<FixID>
    /// Where each fix stood when the run began.
    public var statusBefore: [FixID: FixStatus]
    /// The steps planned from the first reading.
    public var steps: [FixStep]
    /// The steps still to do by the reading after the run (the first one when nothing was carried out).
    public var remaining: [FixStep]
    public var blockers: [FixBlocker]
    /// The steps the run carried out.
    public var carriedOut: [FixStep]
    public var location: LocationAttempt
    /// An IPv6 original is on record: the fix stands applied on some service.
    public var ipv6OnRecord: Bool
    /// Location Services as the agent's latest report reads them when the run is taken in (0.4.4);
    /// `nil` when no agent has said. Only this makes the fix applied: the file never does.
    public var agentReading: Bool?

    public init(tried: Set<FixID>, planned: Set<FixID>, statusBefore: [FixID: FixStatus], steps: [FixStep], remaining: [FixStep],
                blockers: [FixBlocker], carriedOut: [FixStep], location: LocationAttempt, ipv6OnRecord: Bool, agentReading: Bool? = nil) {
        self.tried = tried
        self.planned = planned
        self.statusBefore = statusBefore
        self.steps = steps
        self.remaining = remaining
        self.blockers = blockers
        self.carriedOut = carriedOut
        self.location = location
        self.ipv6OnRecord = ipv6OnRecord
        self.agentReading = agentReading
    }
}

extension HelperFixState {
    /// Takes in what one run did: where each fix it tried stands now. Returns the lines for the
    /// log, which name fixes and states and never a value.
    ///
    /// Location Services go by what the run did about them (`HelperFixes.locationAfterRun`), with
    /// where the fix stands at this moment as "before": the agent's readings during the run have
    /// been taken in already. A write of the fix's that stands in the file ends what a restore
    /// still owed: the original it wrote is no longer there.
    public mutating func take(_ run: HelperFixRun, now: Timestamp) -> [String] {
        var lines: [String] = []
        for fix in FixID.allCases where run.tried.contains(fix) {
            // Where a live fix stands is its own looks' to say alone (`DNSFollow.status`,
            // `RouterBlock.status`, `LeasePin.status`, `DeviceRegion.decide`): a run plans nothing
            // for it, which would read as applied.
            if HelperFixes.liveFixes.contains(fix) { continue }
            var state: FixStatus
            if fix == .ipv6OffOnPhysical && !run.planned.contains(fix) {
                // Waiting for its moment, or applied and left as it is.
                state = run.ipv6OnRecord ? .applied : .pending
            } else {
                state = HelperFixes.status(of: fix, remaining: run.remaining, blockers: run.blockers, carriedOut: run.carriedOut)
            }
            if fix == .locationServicesOff {
                let verdict = HelperFixes.locationAfterRun(state, before: status[fix], did: run.location, agentReading: run.agentReading)
                state = verdict.status
                if verdict.written {
                    locationWrittenAt = now
                } else if state != .pending {
                    locationWrittenAt = nil
                }
                switch run.location {
                case .wrote(let result) where result.inFile: locationRestartOwed = false
                case .restartedAlone: locationRestartOwed = false
                default: break
                }
            }
            if HelperFixes.cityKeysReturned(fix: fix, before: run.statusBefore[fix], steps: run.steps) {
                cityKeysReturned = true
                lines.append("a stored city came back and was removed again")
            }
            if status[fix] != state { lines.append("fix \(fix.rawValue): \(state.rawValue)") }
            status[fix] = state
        }
        return lines
    }

    /// Takes in what a restore pass did about Location Services: whether a restart is owed from
    /// now on (`HelperFixes.restartOwed(afterRestore:)`), and the end of the mark that the fix
    /// never took once a write of the restore's stands in the file, because the write that never
    /// took is no longer there. Returns whether anything changed, which is when the state is saved.
    @discardableResult
    public mutating func tookBack(_ did: LocationAttempt) -> Bool {
        let before = self
        locationRestartOwed = HelperFixes.restartOwed(afterRestore: did, before: locationRestartOwed)
        if case .wrote(let result) = did, result.inFile { locationNeverTook = false }
        return self != before
    }

    /// Takes in a reading of the agent's (`HelperFixes.locationCheck`), with the time the check's
    /// limit counts from: from the write, or, for a fix that stood applied and is read on again,
    /// from that reading (0.4.4, gap A). A fix that is pending with nothing written (the file read
    /// off at a run, and no agent had said) has no time yet: its first reading of "on" starts it,
    /// and with no reading it stays pending, at the login window as long as it takes. Returns the
    /// line for the log when anything changed, which is when the state is saved; `nil` otherwise.
    public mutating func checkLocation(agentReading: Bool?, now: Timestamp) -> String? {
        guard isWanted(.locationServicesOff) else { return nil }
        let current = status[.locationServicesOff]
        if current == .pending, locationWrittenAt == nil, agentReading == true {
            locationWrittenAt = now
            return "fix locationServicesOff: pending, read on: checked from now"
        }
        guard let state = HelperFixes.locationCheck(current: current, writtenAt: locationWrittenAt, agentReading: agentReading, now: now),
              state != current else { return nil }
        status[.locationServicesOff] = state
        locationWrittenAt = state == .pending ? now : nil
        return "fix locationServicesOff: \(state.rawValue)"
    }
}

public enum HelperFixes {
    /// The fixes the helper carries out itself: what a restore, taking back what is not wanted and
    /// the tries at the start go over.
    public static let helperFixes: [FixID] = [.locationServicesOff, .cityKeysRemoved, .ipv6OffOnPhysical, .genericComputerName,
                                              .ipconfigVerboseOff, .systemDNSFollowsVPN, .routerAddressQueriesBlocked, .neutralTimeServer,
                                              .localNetworkDetailsHidden, .deviceRegionFollowsExit, .tunnelOutsideBlocked,
                                              .wifiOffWhileProtected, .browserWebRTCPolicy]
    /// The fixes an administrator chooses to have (0.4.4): never on by default, and on the wire
    /// only when wanted (`HelperFixState.report`). Pinning the lease (0.4.5) can cut the Mac off on
    /// a network that dislikes it, and the region fix (0.4.5) loads a kernel extension and needs SIP
    /// off: chosen, never given. All three of 0.4.6 cost something the user has to accept first:
    /// the tunnel guard cuts the local network, the Wi‑Fi fix takes Wi‑Fi away, the browser
    /// policies have the browser say it is managed.
    public static let optInFixes: Set<FixID> = [.systemDNSFollowsVPN, .localNetworkDetailsHidden, .deviceRegionFollowsExit,
                                                .tunnelOutsideBlocked, .wifiOffWhileProtected, .browserWebRTCPolicy]
    /// The fixes a fresh helper wants (`HelperFixState.initial`). The two new ones of 0.4.5 that
    /// cannot cut the Mac off are among them; a helper updated from 0.4.4 keeps the choice it had
    /// (its state file), and the window offers them (`recommendedNew`).
    public static let defaultFixes: [FixID] = helperFixes.filter { !optInFixes.contains($0) }
    /// Fixes whose state is their own looks' (`HelperFixState.take` leaves them alone).
    /// 0.4.6: the tunnel guard (`TunnelGuard.status`) and Wi‑Fi off (`WiFiPower.status`, which
    /// depends on protection being on) too, and the browsers' WebRTC policy, whose steps and status
    /// are its own decision's (workstream B): `FixPlan.plan` gives it no step, which `take` would
    /// otherwise read as applied.
    public static let liveFixes: Set<FixID> = [.systemDNSFollowsVPN, .routerAddressQueriesBlocked, .localNetworkDetailsHidden,
                                              .deviceRegionFollowsExit, .tunnelOutsideBlocked, .wifiOffWhileProtected]
    /// The fixes left out of the status unless wanted: the opt-in ones, and every one an agent of
    /// 0.4.4 does not know (it decodes the status strictly, `FixVersions`).
    public static let onWireOnlyWhenWanted: Set<FixID> = optInFixes.union(helperFixes.filter { FixVersions.firstVersion($0) > (0, 4, 4) })
    /// The new fixes of 0.4.5 the window offers on a Mac updated from 0.4.4 (Overview, "To do"),
    /// all of them in one administrator's request. None of 0.4.6's: all three are opt-in, so the
    /// to-do of 0.4.6 is empty on the helper's side (spec §4).
    public static let recommendedNew: [FixID] = [.routerAddressQueriesBlocked, .neutralTimeServer, .localNetworkDetailsHidden]
    /// The fixes the window turns off from their row: the opt-in ones (0.4.6's among them) and the
    /// new ones of 0.4.5.
    public static let turnOffable: Set<FixID> = optInFixes.union(recommendedNew)
    /// How long the agent has to see Location Services off after the write (spec v2 §1).
    public static let locationCheckLimit: Double = 10

    // MARK: Which fixes a run tries

    /// The wanted fixes of the helper's that one run in `scope` tries: at an administrator's word
    /// and at the start, all of them; the checks after a zone change and of the network, only the
    /// one they are about, and only while it has not been found impossible on this Mac.
    public static func tryable(scope: HelperFixScope, wanted: [FixID], status: [FixID: FixStatus]) -> Set<FixID> {
        let mine = Set(wanted).intersection(helperFixes)
        let possible = mine.filter { status[$0] != .cannotOnThisMac }
        switch scope {
        case .admin, .start: return mine
        case .cities: return possible.intersection([.cityKeysRemoved])
        case .ipv6: return possible.intersection([.ipv6OffOnPhysical])
        case .location: return mine.intersection([.locationServicesOff])
        case .dnsFollow: return possible.intersection([.systemDNSFollowsVPN])
        }
    }

    /// Whether a run in `scope` also takes back the fixes no longer wanted: what is wanted changes
    /// only by an administrator's word, so only then and at the start.
    public static func takesBackUnwanted(_ scope: HelperFixScope) -> Bool {
        switch scope {
        case .admin, .start: return true
        case .cities, .ipv6, .location, .dnsFollow: return false
        }
    }

    // MARK: Location Services

    /// Location Services as the fixes, their restore and the self-test read them: locationd's own
    /// preferences, and where those cannot be read, CoreLocation as the helper's own process sees
    /// it (`CLLocationManager.locationServicesEnabled()`). Either reading gives the fix an original
    /// to record, so it is attempted; only both missing leave it unreadable. The file read alone
    /// left the fix "cannot on this Mac" on every Mac whose file could not be told apart (field
    /// review HELPER-SIP-1, CI-2). CoreLocation is asked only when the file gives nothing.
    public static func locationReading(file: Bool?, coreLocation: @autoclosure () -> Bool?) -> Bool? {
        if let file = file { return file }
        return coreLocation()
    }

    // MARK: Originals

    /// Records the originals the steps change that are not on record yet: call before the first
    /// step is carried out, and save the record first. Returns whether anything was recorded.
    @discardableResult
    public static func keepOriginals(of steps: [FixStep], facts: FixFacts, in originals: inout HelperOriginals,
                                     at now: Timestamp) -> Bool {
        var recorded = false
        for step in steps {
            switch (step.target, step.original) {
            case (.locationServices, .flag(let on)):
                recorded = originals.keep(\.locationServices, on, at: now) || recorded
            case (.cityKey(let key), _) where key.scope == .anyUser:
                // All of the domain's entries at once, as they are before the first removal.
                guard originals.cityKeys == nil, let blob = cityBlob(anyUserCities(facts)) else { continue }
                recorded = originals.keep(\.cityKeys, blob, at: now) || recorded
            case (.ipv6(let service), .ipv6(let mode)):
                guard let text = NetworkSetupParse.recordText(mode) else { continue }
                recorded = originals.keepIPv6Mode(text, service: service, at: now) || recorded
            case (.computerName, .text(let name)):
                recorded = originals.keep(\.computerName, name, at: now) || recorded
                recorded = keepSMBOriginals(facts, in: &originals, at: now) || recorded
            case (.localHostName, .text(let name)):
                recorded = originals.keep(\.localHostName, name, at: now) || recorded
                recorded = keepSMBOriginals(facts, in: &originals, at: now) || recorded
            case (.smbNetBIOSName, .text), (.smbServerDescription, .text):
                recorded = keepSMBOriginals(facts, in: &originals, at: now) || recorded
            case (.browserPolicy(let domain, let key), let found):
                // Before the first change the value found; later only what the fix sets now.
                guard case .plist(let ours) = step.value else { continue }
                let original: PlistValue?
                switch found {
                case .absent: original = nil
                case .plist(let value): original = value
                default: continue
                }
                recorded = originals.keepBrowserPolicy(domain: domain, key: key, original: original, ours: ours, at: now) || recorded
            case (.hostName, .text(let name)):
                recorded = originals.keep(\.hostName, name, at: now) || recorded
            case (.hostName, .absent):
                // There was none: an entry without a value (0.4.1). A 0.4.0 helper reads it as
                // recorded with nothing to put back, and leaves the host name as it is.
                recorded = originals.keep(\.hostName, String?.none, at: now) || recorded
            case (.ipconfigVerbose, .flag(let on)):
                recorded = originals.keep(\.ipconfigVerbose, on, at: now) || recorded
            case (.ipconfigHideWiFiInfo, let found) where found == .absent || found == .flag(true) || found == .flag(false):
                // A later version's item of the same name (unreadable here) is its own.
                guard originals.unknownItems["ipconfigHideWiFiInfo"] == nil else { continue }
                let value: Bool? = { if case .flag(let on) = found { return on } else { return nil } }()
                recorded = originals.keep(\.ipconfigHideWiFiInfo, value, at: now) || recorded
            case (.timeServer, .text(let server)):
                guard originals.unknownItems["timeServer"] == nil, TimeServer.reading(fileText: server) == server else { continue }
                recorded = originals.keep(\.timeServer, server, at: now) || recorded
            case (.wifiPower(let interface), .flag(let on)):
                recorded = originals.keepWiFiPower(on, interface: interface, at: now) || recorded
            case (.dnsServers(let service), let found):
                // Before the first change the value found; later only what the fix sets now.
                guard let original = DNSSetting(fixValue: found), let ours = DNSSetting(fixValue: step.value) else { continue }
                recorded = originals.keepDNS(service: service, original: original, ours: ours, at: now,
                                             location: facts.networkLocation) || recorded
            default:
                continue
            }
        }
        return recorded
    }

    /// What an SMB key's original is, as far as it can be known (0.4.6, after the first z3 run on
    /// macOS 27): netbiosd sets the keys from the computer name and the local host name by itself,
    /// so what they hold once a name of the fix's stands (this version's, or an older version's
    /// that renamed the Mac) is netbiosd's work, not the user's.
    public enum SMBOriginal: Equatable, Sendable {
        /// The key holds this, and it is the user's: recorded and put back.
        case value(String)
        /// The key is not set, read while no name of the fix's stood: recorded as "none", and the
        /// restore removes a value netbiosd made of the generic name.
        case absent
        /// What the key held before the names changed cannot be told (a value of the generic
        /// name's, or no value while a name of the fix's stands): nothing is recorded, and no
        /// restore ever touches the key (it never removes one that exists).
        case notKnowable
    }

    /// Whether a name of the fix's stands now: the computer name or the local host name is the
    /// generic one (or a numbered form of it). `nil`: the names cannot be read.
    public static func namesHoldOurs(_ facts: FixFacts) -> Bool? {
        guard let names = facts.names else { return nil }
        let generic = FixPlan.genericName(modelFamily: facts.modelFamily)
        let local = FixPlan.localHostName(from: generic)
        return names.computerName == generic || FixPlan.isNumbered(names.computerName, generic, open: " (", close: ")")
            || names.localHostName == local || FixPlan.isNumbered(names.localHostName, local, open: "-", close: "")
    }

    /// The rule for one key: a value that is not the generic name's (`FixPlan.isSMBOurs`) is always
    /// the user's; a value of the generic name's is never an original, whatever the names read
    /// (round 4 of the review: with the names back, the fix turned off and on again within
    /// netbiosd's follow window, or netbiosd never following the restored names back, the keys
    /// still hold its names of the generic one, and a restore would "put them back" as the
    /// user's). No value is an original ("none") only while no name of the fix's stands
    /// (`namesOurs` false: a fresh install, read before the first name write): deliberately, so
    /// that the restore removes what netbiosd derived from the generic name. A Mac an older
    /// version renamed (0.4.4, 0.4.5) has netbiosd's names of the generic one there, or none: not
    /// knowable. Recording "none" there had the take-back of every stop delete both keys (z3 on
    /// macOS 27).
    public static func smbOriginal(_ found: String?, generic: String, namesOurs: Bool?) -> SMBOriginal {
        if let found = found {
            return FixPlan.isSMBOurs(found, generic: generic) ? .notKnowable : .value(found)
        }
        return namesOurs == false ? .absent : .notKnowable
    }

    /// Records the SMB server's names as `facts` read them (0.4.6), both at once, with the first
    /// change of a name or of either key: netbiosd sets them by itself once a name changed, and
    /// what it writes then is no original (`smbOriginal`: one that cannot be known is not
    /// recorded). Not readable: nothing, and no name step is carried out (`originalsKept`). A
    /// later version's item of either name (unreadable here) is its own.
    static func keepSMBOriginals(_ facts: FixFacts, in originals: inout HelperOriginals, at now: Timestamp) -> Bool {
        guard let smb = facts.smbNames else { return false }
        let generic = FixPlan.genericName(modelFamily: facts.modelFamily)
        let namesOurs = namesHoldOurs(facts)
        func keep(_ item: WritableKeyPath<HelperOriginals, HelperOriginals.Entry<String>?>, _ name: String, _ found: String?) -> Bool {
            guard originals.unknownItems[name] == nil else { return false }
            switch smbOriginal(found, generic: generic, namesOurs: namesOurs) {
            case .value(let value): return originals.keep(item, value, at: now)
            case .absent: return originals.keep(item, String?.none, at: now)
            case .notKnowable: return false
            }
        }
        var recorded = keep(\.smbNetBIOSName, "smbNetBIOSName", smb.netBIOSName)
        recorded = keep(\.smbServerDescription, "smbServerDescription", smb.serverDescription) || recorded
        // Round 7: with them, the names they were derived from (`smbNamesAtRecording`), never
        // replaced while an SMB entry stands; none over a later version's item of that name.
        if recorded, originals.smbNamesAtRecording == nil, originals.unknownItems["smbNamesAtRecording"] == nil {
            originals.smbNamesAtRecording = smbRecordingNames(facts, originals: originals)
        }
        return recorded
    }

    /// Whether the SMB server's names are on record (0.4.6), or held by a later version's items:
    /// a change of the computer name or the local host name has netbiosd change them, so neither
    /// is carried out before (review of 0.4.6: with them unreadable at the first change, netbiosd's
    /// names derived from the generic one were never recorded, and no restore gave them back).
    /// With `facts` (the reading the steps were planned from), a key whose original cannot be known
    /// (`smbOriginal`) counts as settled too: there is nothing to record, ever, and the names go on.
    static func smbOriginalsKept(_ originals: HelperOriginals, facts: FixFacts? = nil) -> Bool {
        func settled(_ entry: Bool, _ name: String, _ found: String?) -> Bool {
            if entry || originals.unknownItems[name] != nil { return true }
            guard let facts = facts, facts.smbNames != nil else { return false }
            let generic = FixPlan.genericName(modelFamily: facts.modelFamily)
            return smbOriginal(found, generic: generic, namesOurs: namesHoldOurs(facts)) == .notKnowable
        }
        return settled(originals.smbNetBIOSName != nil, "smbNetBIOSName", facts?.smbNames?.netBIOSName)
            && settled(originals.smbServerDescription != nil, "smbServerDescription", facts?.smbNames?.serverDescription)
    }

    /// How long netbiosd takes at most to set the SMB names after a name changed (0.4.6 spike Q7:
    /// within 10 s). The helper carries out the names' steps, waits this long, reads the facts
    /// again and plans the SMB keys from what netbiosd left (`waitsForNetbiosd`).
    public static let netbiosdFollow: Double = 10

    /// Whether a run's steps change a name and an SMB key both: the names are then carried out
    /// first, and the SMB keys only after `netbiosdFollow`, planned again from a new reading, so
    /// that netbiosd does not write over the helper's value after it.
    public static func waitsForNetbiosd(_ steps: [FixStep]) -> Bool {
        let names: Set<FixTarget> = [.computerName, .localHostName]
        let smb: Set<FixTarget> = [.smbNetBIOSName, .smbServerDescription]
        return steps.contains { names.contains($0.target) } && steps.contains { smb.contains($0.target) }
    }

    /// Whether every step has its original on record: a step whose original could not be kept is
    /// not carried out (it could not be undone). `facts`: the reading the steps were planned from;
    /// with it, a name step goes on when an SMB key's original cannot be known (`smbOriginal`).
    public static func originalsKept(for steps: [FixStep], in originals: HelperOriginals, facts: FixFacts? = nil) -> [FixStep] {
        steps.filter { step in
            switch step.target {
            case .locationServices: return originals.locationServices != nil
            case .cityKey(let key): return key.scope == .anyUser && originals.cityKeys != nil
            case .ipv6(let service): return originals.ipv6Modes[service] != nil
            // netbiosd follows these two with the SMB names (0.4.6): only with those on record too.
            case .computerName: return originals.computerName != nil && smbOriginalsKept(originals, facts: facts)
            case .localHostName: return originals.localHostName != nil && smbOriginalsKept(originals, facts: facts)
            case .hostName: return originals.hostName != nil
            case .ipconfigVerbose: return originals.ipconfigVerbose != nil
            case .ipconfigHideWiFiInfo: return originals.ipconfigHideWiFiInfo != nil
            case .timeServer: return originals.timeServer != nil
            case .wifiPower(let interface): return originals.wifiPower[interface] != nil
            case .smbNetBIOSName: return originals.smbNetBIOSName != nil
            case .smbServerDescription: return originals.smbServerDescription != nil
            case .browserPolicy(let domain, let key): return originals.browserPolicy(domain: domain, key: key) != nil
            // Not one the user changed while the fix stood (`leftAlone`): that is never written again.
            case .dnsServers(let service): return originals.dnsServers[service].map { !$0.leftAlone } ?? false
            case .automaticZone, .regionFormat, .preferredLanguages: return false
            }
        }
    }

    /// The record of what the helper changed, as `FixPlan.restore` takes it: each recorded
    /// original against the value its fix sets. The generic names are worked out as the fix works
    /// them out on this Mac, and a numbered form macOS gave one ("MacBook Pro (2)") counts as the
    /// helper's own.
    /// `netbiosdWrote`: the SMB keys netbiosd was seen to change in its follow of names a restore
    /// just wrote back (`netbiosdWrote(before:after:)`): what they hold now is netbiosd's doing,
    /// whatever its shape, and the recorded original goes back over it (z3 on macOS 27, f0a6c8c0).
    public static func fixRecord(originals: HelperOriginals, current: FixFacts, netbiosdWrote: Set<FixTarget> = []) -> FixRecord {
        var record = FixRecord()
        var steps: [FixStep] = []
        var times: [FixTarget: Timestamp] = [:]
        func add(_ fix: FixID, _ target: FixTarget, original: FixValue, ours: FixValue, at time: Timestamp) {
            guard original != ours else { return }
            steps.append(FixStep(fix: fix, target: target, original: original, value: ours))
            times[target] = time
        }
        if let entry = originals.locationServices, let on = entry.value {
            add(.locationServicesOff, .locationServices, original: .flag(on), ours: .flag(false), at: entry.at)
        }
        if let entry = originals.cityKeys, let blob = entry.value, let keys = cityKeys(blob: blob) {
            for name in FixFacts.CityKey.names {
                guard let value = keys[name] else { continue }
                add(.cityKeysRemoved, .cityKey(FixFacts.CityKey(scope: .anyUser, name: name)), original: .blob(value), ours: .absent,
                    at: entry.at)
            }
        }
        for (service, entry) in originals.ipv6Modes.sorted(by: { $0.key < $1.key }) {
            guard let mode = NetworkSetupParse.mode(recordText: entry.value) else { continue }
            add(.ipv6OffOnPhysical, .ipv6(service: service), original: .ipv6(mode), ours: .ipv6(.off), at: entry.at)
        }
        let generic = FixPlan.genericName(modelFamily: current.modelFamily)
        let local = FixPlan.localHostName(from: generic)
        func ours(_ found: String?, _ name: String, open: String, close: String) -> FixValue {
            if let found = found, FixPlan.isNumbered(found, name, open: open, close: close) { return .text(found) }
            return .text(name)
        }
        if let entry = originals.computerName, let name = entry.value {
            add(.genericComputerName, .computerName, original: .text(name),
                ours: ours(current.names?.computerName, generic, open: " (", close: ")"), at: entry.at)
        }
        if let entry = originals.localHostName, let name = entry.value {
            add(.genericComputerName, .localHostName, original: .text(name),
                ours: ours(current.names?.localHostName, local, open: "-", close: ""), at: entry.at)
        }
        if let entry = originals.hostName {
            // No value: there was no host name, and restoring removes the helper's.
            add(.genericComputerName, .hostName, original: entry.value.map(FixValue.text) ?? .absent, ours: .text(local), at: entry.at)
        }
        // 0.4.6: the SMB keys, after the names. A value netbiosd derived from the generic name (or a
        // numbered form of it) is the helper's own as much as the one it wrote (`FixPlan.isSMBOurs`).
        // netbiosd follows the restored names too (the second run on macOS 27): what it derives
        // from a name as it read when the SMB originals were recorded (`smbNamesAtRecording`, its
        // `FixPlan.smbOurs` forms, numbered or not) is the helper's doing as well, and the recorded
        // SMB original goes back over it. Round 7: judged by that stored name only, never by the
        // names on record or read now, so that every pass judges alike (the stop reads no names,
        // and the names' entries are forgotten once they are back). A value of any other shape is
        // the person's; the original itself is back as it was (forgotten without a write).
        let namesAtRecording = originals.smbNamesAtRecording
        func smbOurs(_ target: FixTarget, _ value: String, original: String?) -> FixValue {
            guard case .text(let text)? = current.value(of: target) else { return .text(value) }
            if netbiosdWrote.contains(target), text != original { return .text(text) }
            return smbHeldOurs(text, original: original, generic: generic, namesAtRecording: namesAtRecording) ? .text(text) : .text(value)
        }
        if let entry = originals.smbNetBIOSName {
            add(.genericComputerName, .smbNetBIOSName, original: entry.value.map(FixValue.text) ?? .absent,
                ours: smbOurs(.smbNetBIOSName, FixPlan.netBIOSName(fromGeneric: generic), original: entry.value),
                at: entry.at)
        }
        if let entry = originals.smbServerDescription {
            add(.genericComputerName, .smbServerDescription, original: entry.value.map(FixValue.text) ?? .absent,
                ours: smbOurs(.smbServerDescription, generic, original: entry.value), at: entry.at)
        }
        // 0.4.6: the browsers' policies. A value the fix set earlier that is still in place (a later
        // write failed) is its own too (`BrowserPolicyEntry.holdsOurs`).
        for entry in originals.browserPolicies {
            let target = FixTarget.browserPolicy(domain: entry.domain, key: entry.key)
            let found = current.value(of: target)
            // Firefox's shared Preferences dictionary: the fix's own entries only (review of 0.4.6).
            if let shared = BrowserPolicy.sharedEntries(entry, found: found) {
                add(.browserWebRTCPolicy, target, original: shared.original, ours: shared.ours, at: entry.at)
                continue
            }
            let ours: PlistValue = { if case .plist(let value)? = found, entry.holdsOurs(value) { return value } else { return entry.ours } }()
            add(.browserWebRTCPolicy, target, original: entry.original.map(FixValue.plist) ?? .absent, ours: .plist(ours), at: entry.at)
        }
        if let entry = originals.ipconfigVerbose, let on = entry.value {
            add(.ipconfigVerboseOff, .ipconfigVerbose, original: .flag(on), ours: .flag(false), at: entry.at)
        }
        if let entry = originals.ipconfigHideWiFiInfo {
            // No value: the key was not set, and restoring removes it.
            add(.ipconfigVerboseOff, .ipconfigHideWiFiInfo, original: entry.value.map(FixValue.flag) ?? .absent, ours: .flag(true),
                at: entry.at)
        }
        if let entry = originals.timeServer, let server = entry.value {
            add(.neutralTimeServer, .timeServer, original: .text(server), ours: .text(TimeServer.ours), at: entry.at)
        }
        // 0.4.6: an interface that was on and that the fix turned off. One that was off has
        // nothing of the fix's to put back.
        for (interface, entry) in originals.wifiPower.sorted(by: { $0.key < $1.key }) {
            guard let on = entry.value else { continue }
            add(.wifiOffWhileProtected, .wifiPower(interface: interface), original: .flag(on), ours: .flag(false), at: entry.at)
        }
        // A setting the user changed while the fix stood is the user's: nothing to put back. Any
        // value the fix wrote that may still be in place is its own (a later write failed or has
        // not been read back yet): the service holding one of them is the fix's to put back, even
        // one left to the user before (something put the fix's value back on it since). One that
        // cannot be read may hold such a value too, left to the user or not: it stays on record as
        // unreadable. So does one of another network location (or of one not known now): a
        // service of the same name read here is another service, and says nothing about it
        // (`DNSFollow.inLocation`).
        var elsewhere: Set<FixTarget> = []
        for (service, entry) in originals.dnsServers.sorted(by: { $0.key < $1.key }) {
            let target = FixTarget.dnsServers(service: service)
            let here = DNSFollow.inLocation(entry, current.networkLocation)
            let found = here ? current.value(of: target).flatMap(DNSSetting.init(fixValue:)) : nil
            let holds = found.map(entry.holdsOurs) ?? false
            guard !entry.leftAlone || holds || found == nil else { continue }
            let ours = holds ? (found ?? entry.ours).normalized : entry.ours
            add(.systemDNSFollowsVPN, target, original: entry.original.fixValue, ours: ours.fixValue, at: entry.at)
            if !here { elsewhere.insert(target) }
        }
        for step in steps { record.record([step], at: times[step.target] ?? 0) }
        record.unreadableHere = elsewhere
        if !originals.dnsServers.isEmpty { record.dnsLocation = .some(current.networkLocation) }
        return record
    }

    /// The targets that read as their original now: only these may be forgotten. `FixPlan.restore`
    /// also lists for forgetting the targets it gives a step for, to be dropped once the step has
    /// succeeded; read again after the steps, a step that failed leaves its target holding the
    /// helper's value, and its original stays on record to be tried again.
    ///
    /// Location Services are not settled while a restart is owed (`locationRestartOwed`): their
    /// file reads as the original as soon as it is written, and locationd holds the helper's value
    /// until it starts again (review BRANCH-HELPER-1: read again after another step, the original
    /// was forgotten and the restore reported everything back).
    public static func settled(record: FixRecord, current: FixFacts, fixes: Set<FixID>? = nil,
                               locationRestartOwed: Bool = false) -> [FixTarget] {
        let restore = FixPlan.restore(record: record, current: current, fixes: fixes)
        let pending = Set(restore.steps.map(\.target))
        return restore.forget.filter { !pending.contains($0) && !(locationRestartOwed && $0 == .locationServices) }
    }

    /// Forgets the originals of targets that are back as they were: the next change records the
    /// Mac as it is then. The stored cities are forgotten together, once none of them is left to
    /// put back.
    public static func forget(_ targets: [FixTarget], remaining: FixRecord, in originals: inout HelperOriginals) {
        for target in targets {
            switch target {
            case .locationServices: originals.forget(\.locationServices)
            case .ipv6(let service): originals.forgetIPv6Mode(service: service)
            case .computerName: originals.forget(\.computerName)
            case .localHostName: originals.forget(\.localHostName)
            case .hostName: originals.forget(\.hostName)
            case .ipconfigVerbose: originals.forget(\.ipconfigVerbose)
            case .ipconfigHideWiFiInfo: originals.forget(\.ipconfigHideWiFiInfo)
            case .timeServer: originals.forget(\.timeServer)
            case .wifiPower(let interface): originals.wifiPower[interface] = nil
            case .smbNetBIOSName: originals.forget(\.smbNetBIOSName)
            case .smbServerDescription: originals.forget(\.smbServerDescription)
            case .browserPolicy(let domain, let key): originals.forgetBrowserPolicy(domain: domain, key: key)
            case .dnsServers(let service): originals.forgetDNS(service: service)
            case .cityKey, .automaticZone, .regionFormat, .preferredLanguages: continue
            }
        }
        let citiesLeft = remaining.entries.contains { entry in
            if case .cityKey = entry.target { return !targets.contains(entry.target) }
            return false
        }
        if targets.contains(where: { if case .cityKey = $0 { return true } else { return false } }), !citiesLeft {
            originals.forget(\.cityKeys)
        }
        // The names the SMB originals were derived from (round 7): with the last SMB entry.
        if originals.smbNetBIOSName == nil, originals.smbServerDescription == nil { originals.smbNamesAtRecording = nil }
    }

    // MARK: The stored cities

    /// The entries of the any-user domain that exist, by name.
    public static func anyUserCities(_ facts: FixFacts) -> [String: Data] {
        var out: [String: Data] = [:]
        for (key, value) in facts.cityKeys ?? [:] where key.scope == .anyUser { out[key.name] = value }
        return out
    }

    /// The entries as one blob, and back. An empty domain is a blob too: nothing to put back.
    public static func cityBlob(_ keys: [String: Data]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(keys)
    }

    public static func cityKeys(blob: Data) -> [String: Data]? {
        try? JSONDecoder().decode([String: Data].self, from: blob)
    }

    // MARK: Steps into commands

    /// The SMB server's preferences (0.4.6), as `defaults` takes a file: the path without ".plist".
    /// Root's, 0644: any app reads them, root writes them (0.4.6 spike Q7: a direct write reads
    /// back, and a restore is byte-identical).
    public static let smbServerPreferences = "/Library/Preferences/SystemConfiguration/com.apple.smb.server"

    /// What one step takes. `nil` for a step the helper does not carry out (the agent's region
    /// format and stored cities, the retired automatic zone, an IPv6 mode set by hand).
    public static func command(for step: FixStep) -> FixCommand? {
        switch (step.target, step.value) {
        case (.locationServices, .flag(let on)):
            return .locationServices(on)
        case (.cityKey(let key), .absent) where key.scope == .anyUser:
            return .cityKey(name: key.name, value: nil)
        case (.cityKey(let key), .blob(let data)) where key.scope == .anyUser:
            return .cityKey(name: key.name, value: data)
        case (.ipv6(let service), .ipv6(let mode)):
            return NetworkSetupParse.arguments(setting: mode, service: service).map { .run(path: "/usr/sbin/networksetup", arguments: $0) }
        case (.computerName, .text(let name)):
            return .run(path: "/usr/sbin/scutil", arguments: ["--set", "ComputerName", name])
        case (.localHostName, .text(let name)):
            return .run(path: "/usr/sbin/scutil", arguments: ["--set", "LocalHostName", name])
        case (.hostName, .text(let name)):
            return .run(path: "/usr/sbin/scutil", arguments: ["--set", "HostName", name])
        case (.hostName, .absent):
            // An empty name removes the host name (configd's scutil: `set_HostName` passes no name
            // to `SCPreferencesSetHostName` for an empty argument); `scutil --get HostName` then
            // says "not set" (`ScutilParse.name`), which reads as the original.
            // [unverified: the empty argument's effect is to be confirmed on CI]
            return .run(path: "/usr/sbin/scutil", arguments: ["--set", "HostName", ""])
        case (.ipconfigVerbose, .flag(let on)):
            return .run(path: "/usr/sbin/ipconfig", arguments: ["setverbose", on ? "1" : "0"])
        case (.ipconfigHideWiFiInfo, .flag(let on)):
            return .ipconfigControl(key: "HideWiFiInfo", value: on)
        case (.ipconfigHideWiFiInfo, .absent):
            return .ipconfigControl(key: "HideWiFiInfo", value: nil)
        case (.timeServer, .text(let file)):
            // Ours is one server line systemsetup writes; an original goes back as the file it was.
            if file == TimeServer.ours { return TimeServer.arguments(setting: TimeServer.neutral).map { .run(path: "/usr/sbin/systemsetup", arguments: $0) } }
            return TimeServer.restoreCommand(fileText: file)
        case (.wifiPower(let interface), .flag(let on)):
            return WiFiPower.arguments(interface: interface, on: on).map { .run(path: "/usr/sbin/networksetup", arguments: $0) }
        case (.smbNetBIOSName, .text(let name)):
            return .run(path: "/usr/bin/defaults", arguments: ["write", smbServerPreferences, "NetBIOSName", "-string", name])
        case (.smbNetBIOSName, .absent):
            return .run(path: "/usr/bin/defaults", arguments: ["delete", smbServerPreferences, "NetBIOSName"])
        case (.smbServerDescription, .text(let name)):
            return .run(path: "/usr/bin/defaults", arguments: ["write", smbServerPreferences, "ServerDescription", "-string", name])
        case (.smbServerDescription, .absent):
            return .run(path: "/usr/bin/defaults", arguments: ["delete", smbServerPreferences, "ServerDescription"])
        case (.dnsServers(let service), let value):
            // None for what networksetup would not take: the step then counts as failed.
            guard let setting = DNSSetting(fixValue: value) else { return nil }
            let arguments = NetworkSetupParse.dnsArguments(setting: setting, service: service)
            return arguments.isEmpty ? nil : .run(path: "/usr/sbin/networksetup", arguments: arguments)
        default:
            return nil
        }
    }

    // MARK: Where a fix stands

    /// Where a wanted fix stands after the helper tried it: nothing left to do and nothing that
    /// blocks it, applied (Location Services the helper had to write: pending until the agent sees
    /// the effect); steps that did not take, or a setting that cannot be read, cannot on this Mac;
    /// a moment that has not come (a network without IPv4), pending. `carriedOut` holds the steps
    /// the helper carried out just now.
    public static func status(of fix: FixID, remaining: [FixStep], blockers: [FixBlocker], carriedOut: [FixStep]) -> FixStatus {
        if blockers.contains(where: { $0.fix == fix && $0.reason == .ipv6OnlyNetwork }) { return .pending }
        if blockers.contains(where: { $0.fix == fix && $0.reason == .retired }) { return .notWanted }
        if remaining.contains(where: { $0.fix == fix }) || blockers.contains(where: { $0.fix == fix }) { return .cannotOnThisMac }
        if fix == .locationServicesOff, carriedOut.contains(where: { $0.fix == fix }) { return .pending }
        return .applied
    }

    /// Where Location Services stand after a run that tried their fix, and whether the agent's
    /// check of the effect starts now (`written`: the write's time is then this moment). `found` is
    /// what the readings alone say (`status`); what the run did about Location Services decides
    /// over it, because the file reads as written whether or not locationd knows.
    ///
    /// - A write: made (locationd restarted, or stopped and not seen back), pending, and the
    ///   agent's reading decides; anything else (not written, undone, or left in the file with
    ///   nothing stopped, because it could not be undone or because the file was ahead of
    ///   locationd), cannot on this Mac, whatever the file reads now. It is tried again at the
    ///   next start.
    /// - A restart alone, of a file that read off already: locationd stopped or not running,
    ///   pending from now; nothing stopped, cannot on this Mac.
    /// - Nothing done because the setting reads off: the file alone never makes the fix applied
    ///   (0.4.4, gap A). What reads off can be the helper's own earlier write that locationd never
    ///   took up (0.3.0's restart was refused with SIP on, field review HELPER-SIP-1), off in the
    ///   file and on in effect. Only the agent's reading of off (`agentReading`, its latest) makes
    ///   it applied; a fix found impossible before stays so; anything else is pending, with no
    ///   write to time: the agent's next reading decides (`HelperFixState.checkLocation`: off
    ///   makes it applied, on starts the check's limit).
    public static func locationAfterRun(_ found: FixStatus, before: FixStatus?, did: LocationAttempt,
                                        agentReading: Bool? = nil) -> (status: FixStatus, written: Bool) {
        switch did {
        case .wrote(let result):
            return result.made ? (.pending, true) : (.cannotOnThisMac, false)
        case .restartedAlone(let outcome):
            return outcome.nothingStopped ? (.cannotOnThisMac, false) : (.pending, true)
        case .nothing:
            guard found == .applied else { return (found, false) }
            if agentReading == false { return (.applied, false) }
            return (before == .cannotOnThisMac ? .cannotOnThisMac : .pending, false)
        }
    }

    /// What cannot be hidden on this Mac, with "Location Services still on" whenever the agent's
    /// latest reading says on, or their fix cannot be made on this Mac (0.4.4, gap B: the self-test
    /// said so of a reading of on, the helper's status only of the fix); once.
    public static func cannotHide(_ items: [CannotHide], locationFix: FixStatus?, agentReading: Bool?) -> [CannotHide] {
        guard agentReading == true || locationFix == .cannotOnThisMac, !items.contains(.locationServicesStillOn) else { return items }
        return items + [.locationServicesStillOn]
    }

    /// Whether a run restarts locationd without writing anything (review BRANCH-HELPER-2): the fix
    /// is tried, at the helper's start or at an administrator's word, locationd's file reads off
    /// already, so that no step is planned, and Location Services were not seen to go off: the fix
    /// stands as pending or as impossible, or the agent reads them on. That is a write locationd
    /// never took up: 0.3.0's, whose restart macOS refused, or one of this helper's whose restart
    /// did not work. Without this nothing ever finished it: the file reads as wanted, so no step
    /// is planned and no restart follows one. The agent reading them off means it took effect, and
    /// a fix never tried (no status) with the file off is the Mac as the helper found it.
    ///
    /// Not so while an original for Location Services is on record (`originalOnRecord`): the "off"
    /// in the file is then the helper's own write, and no status means only that the status was
    /// dropped (the fix was unticked or everything restored, and the step that took the fix back
    /// did not stand), not that the write was seen to take. It counts as pending (second review
    /// round: wanted again with no agent reporting, such a fix read "applied" by the file's word
    /// while locationd held "on", and nothing repaired it before the Mac restarted).
    ///
    /// `steps` are the run's planned steps: one for Location Services writes and restarts by
    /// itself. `file` is locationd's own file (not CoreLocation's word, which is the effect) and is
    /// read only when everything else says a restart is owed.
    public static func restartsLocationdAlone(scope: HelperFixScope, tried: Set<FixID>, steps: [FixStep], status: FixStatus?,
                                              originalOnRecord: Bool, agentReading: Bool?, file: @autoclosure () -> Bool?) -> Bool {
        guard scope == .admin || scope == .start || scope == .location, tried.contains(.locationServicesOff),
              !steps.contains(where: { $0.target == .locationServices }), agentReading != false,
              status == .pending || status == .cannotOnThisMac || (status == nil && originalOnRecord) || agentReading == true else {
            return false
        }
        return file() == false
    }

    // MARK: Taking Location Services back

    /// Whether a restore pass restarts locationd without writing anything: an earlier pass wrote
    /// the original back without a restart seen to work (`HelperFixState.locationRestartOwed`),
    /// the original is still on record, and the setting still reads as the original. Read as the
    /// helper's value again, it gets the usual step instead, and the mark is void.
    public static func restoreRestartsLocationd(owed: Bool, record: FixRecord, current: FixFacts, fixes: Set<FixID>? = nil) -> Bool {
        guard owed, let entry = record.entry(for: .locationServices), fixes?.contains(entry.fix) ?? true else { return false }
        return current.value(of: .locationServices) == entry.original
    }

    /// Whether a restart is still owed after a restore pass. A write: owed when it stands in the
    /// file without a restart seen to work, and not otherwise (before it the file read as the
    /// helper's value, so nothing of an earlier pass was left). A restart alone: owed until one
    /// takes effect. Nothing done: as before. (`HelperFixState.tookBack` takes it in.)
    public static func restartOwed(afterRestore did: LocationAttempt, before: Bool) -> Bool {
        switch did {
        case .nothing: return before
        case .wrote(let result): return result.restartOwed
        case .restartedAlone(let outcome): return !outcome.takesEffect
        }
    }

    /// What a restore pass leaves not back, read after its steps: the settings that still hold the
    /// helper's value, those that cannot be read, and Location Services while a restart is owed,
    /// though their file reads as the original.
    public static func notBack(record: FixRecord, current: FixFacts, fixes: Set<FixID>? = nil, locationRestartOwed: Bool) -> [FixTarget] {
        let restore = FixPlan.restore(record: record, current: current, fixes: fixes)
        var left = restore.steps.map(\.target) + restore.unreadable
        if locationRestartOwed, restore.forget.contains(.locationServices), !left.contains(.locationServices) {
            left.insert(.locationServices, at: 0)
        }
        return left
    }

    /// Whether a stored city came back: the fix had taken before, and a check finds a city to
    /// remove again (the system writes the city of the zone it is set to). "Cannot be hidden on
    /// this Mac": an app may read it between the change and the check.
    public static func cityKeysReturned(fix: FixID, before: FixStatus?, steps: [FixStep]) -> Bool {
        fix == .cityKeysRemoved && before == .applied && steps.contains { $0.fix == .cityKeysRemoved }
    }

    /// Where Location Services stand after a reading of the agent's, `nil` when that reading
    /// changes nothing: off as the agent reads them, applied, whenever that is (the write took, or
    /// the user turned them off by hand through the window's one-click way: the fix's aim holds);
    /// on while the fix stood applied, pending again (0.4.4: turned on since, or never off in
    /// effect; the check's limit then counts from this reading, `HelperFixState.checkLocation`);
    /// while the helper's write is being checked, `locationStatus`.
    public static func locationCheck(current: FixStatus?, writtenAt: Timestamp?, agentReading: Bool?, now: Timestamp) -> FixStatus? {
        if agentReading == false { return .applied }
        if current == .applied, agentReading == true { return .pending }
        guard current == .pending, let written = writtenAt else { return nil }
        return locationStatus(writtenAt: written, agentReading: agentReading, now: now)
    }

    /// Location Services after the helper's write, by their effect: off as the agent reads them,
    /// applied; still on when `locationCheckLimit` has passed since the write (or the time cannot
    /// be placed), cannot on this Mac; otherwise pending. A reading of "off" before the write is
    /// none of the helper's doing, but the fix's aim holds all the same.
    public static func locationStatus(writtenAt: Timestamp?, agentReading: Bool?, now: Timestamp) -> FixStatus {
        if agentReading == false { return .applied }
        guard let written = writtenAt else { return .pending }
        guard written.isFinite, now.isFinite, now >= written else { return .cannotOnThisMac }
        return now - written > locationCheckLimit ? .cannotOnThisMac : .pending
    }
}

/// Restarting locationd after its preferences were written, so that it reads them: for the fix and
/// for its restore alike. `launchctl kickstart -k system/com.apple.locationd` did this until 0.3.0,
/// with its result ignored; since macOS 14.4 kickstart -k is no longer permitted for critical
/// system processes, and Apple recommends kill instead (macOS 14.4 release notes, 123028502). NIST's
/// mSCP (rule system_settings_location_services_disable) finds locationd's pid and sends it
/// SIGKILL; launchd then starts locationd again, and it reads its preferences anew. So: the pid
/// launchd names (`LaunchctlParse.service`; where its output cannot be read, the process table:
/// `service(inTable:)`), checked to be locationd's program run by locationd's own account
/// (`mayKill`), SIGKILL, then up to `wait` seconds for launchd to show another pid, or none, when
/// it starts locationd only once something asks for it (`isBack`). What a write followed by such a
/// restart came to is `LocationWrite.finish`.
public enum LocationdRestart {
    /// The service as `launchctl print` names it.
    public static let target = "system/com.apple.locationd"
    /// Where locationd's program lies (launchd's word on it is taken too: `mayKill`).
    public static let program = "/usr/libexec/locationd"
    /// The account locationd runs as, and whose preferences hold the switch.
    public static let account = "_locationd"
    /// How long launchd is given to start locationd again after the kill, and how often it is
    /// asked meanwhile.
    public static let wait: Double = 5
    public static let interval: Double = 0.25

    /// How a restart went. The log says it in words, never with a pid or the setting.
    public enum Outcome: String, Equatable, Sendable, CaseIterable {
        /// Killed, and launchd shows another pid, or none (started again when next asked for).
        case restarted
        /// Not running: it reads the new setting whenever launchd starts it.
        case notRunning
        /// launchd's word on it could not be read: nothing was killed.
        case unknown
        /// The process launchd names is not locationd's program, or not run by its account: left
        /// alone.
        case notLocationd
        /// The signal was refused.
        case refused
        /// launchd still showed the killed pid after `wait` seconds.
        case notBack

        /// The written setting takes effect: locationd was started again, or reads it when it
        /// starts.
        public var takesEffect: Bool { self == .restarted || self == .notRunning }

        /// locationd runs on as it was, with the setting it held: nothing was stopped. (Not so
        /// after `notBack`: it was stopped, and reads the file whenever launchd starts it.)
        public var nothingStopped: Bool { self == .unknown || self == .notLocationd || self == .refused }

        public var logText: String {
            switch self {
            case .restarted: return "locationd was restarted"
            case .notRunning: return "locationd was not running and reads it when it starts"
            case .unknown: return "locationd's process could not be found, so it was not restarted"
            case .notLocationd: return "the process launchd names is not locationd's, so nothing was restarted"
            case .refused: return "locationd could not be stopped, so it was not restarted"
            case .notBack: return "locationd was stopped but did not come back in time"
            }
        }
    }

    /// Whether the process with this pid may be killed as locationd: a pid above 1 (kill() reads 0
    /// and below as process groups), its executable locationd's program (where it always lies, or
    /// where launchd says it runs it from), and its owner locationd's own account, which is not
    /// root. Anything not known is a no: root's SIGKILL must never reach another process.
    public static func mayKill(pid: Int32, path: String?, uid: UInt32?, accountUID: UInt32?, launchdProgram: String?) -> Bool {
        guard pid > 1, let path = path, let uid = uid, let account = accountUID, account != 0, uid == account else { return false }
        return path == program || (launchdProgram.map { $0.hasPrefix("/") && path == $0 } ?? false)
    }

    /// One process whose kernel name is locationd's, as the process table shows it: the kernel's
    /// pid and owner, the path of its executable (`proc_pidpath`; `nil` when it cannot be read),
    /// and whether it is a zombie (it has exited and only waits to be reaped: no program, no path).
    /// The helper never says "zombie": `proc_pidinfo`, as it asks, finds no zombie, so one reads as
    /// gone and is left out before it gets here. The flag is for a table that does show them.
    public struct Seen: Equatable, Sendable {
        public var pid: Int32
        public var uid: UInt32
        public var path: String?
        public var zombie: Bool

        public init(pid: Int32, uid: UInt32, path: String?, zombie: Bool = false) {
            self.pid = pid
            self.uid = uid
            self.path = path
            self.zombie = zombie
        }
    }

    /// locationd as the process table shows it, for when launchd's word cannot be read
    /// (`launchctl print` is no API, launchctl(1) says, and its shape may change). `processes` are
    /// all those whose kernel name is locationd's. One that runs locationd's program as
    /// locationd's account is locationd, running; more than one cannot be told apart.
    ///
    /// "Not running" is said only when nothing in the table could be locationd, because the caller
    /// then takes the written setting to take effect at locationd's next start. A live process
    /// that might be locationd makes the answer "unknown" (review BRANCH-HELPER-3: a running
    /// locationd whose path could not be read counted as not running, and the step as carried
    /// out with nothing restarted): one whose path cannot be read, one of locationd's account
    /// that runs from somewhere else (locationd moved), or locationd's program run by another
    /// account. A zombie runs nothing, and another account's program of the same name somewhere
    /// else is not locationd.
    public static func service(inTable processes: [Seen], accountUID: UInt32?) -> LaunchctlParse.Service {
        guard let account = accountUID, account != 0 else { return .unknown }
        let live = processes.filter { $0.pid > 1 && !$0.zombie }
        let found = live.filter { $0.uid == account && $0.path == program }
        let doubtful = live.contains { $0.path == nil || ($0.uid == account) != ($0.path == program) }
        guard !doubtful else { return .unknown }
        switch found.count {
        case 0: return .notRunning
        case 1: return .running(pid: found[0].pid)
        default: return .unknown
        }
    }

    /// Whether a look at launchd after the kill shows locationd started again: another pid, or none
    /// (launchd starts it when something next asks for it). The killed pid still, or a look that
    /// cannot be read, is not yet.
    public static func isBack(killed: Int32, now: LaunchctlParse.Service) -> Bool {
        switch now {
        case .running(let pid): return pid != killed
        case .notRunning: return true
        case .unknown: return false
        }
    }
}

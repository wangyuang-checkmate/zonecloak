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
// - Nothing is tried in a loop: a fix that did not take is tried again when an administrator asks
//   for the fixes again, and once at every start of the helper (`tryable`): it may have failed only
//   because its setting could not be read then.
//
// Nothing here prints a value: names, cities and services are the user's.

/// Where the helper's fixes stand, kept next to the record (root-only, 0600).
public struct HelperFixState: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    /// The fixes the administrator asked for, each once, in the order of `FixID`.
    public private(set) var wanted: [FixID] = []
    /// Where each wanted fix of the helper's stands.
    public var status: [FixID: FixStatus] = [:]
    /// When the Location Services write was made, while the agent has not yet seen it take.
    public var locationWrittenAt: Timestamp?
    /// A stored city came back after the helper removed it (re-checked after each change of the
    /// zone and on a slow timer).
    public var cityKeysReturned = false

    public init() {}

    /// A helper's first state, before an administrator chose: every fix of the helper's is wanted
    /// (spec v2 §1: the helper turns Location Services off, removes the stored cities, gives the
    /// Mac a generic name, turns ipconfig's verbose mode off, and IPv6 off where that is safe). The
    /// install script's administrator authorised the helper to do so; `applyFixes` changes the
    /// choice, and `restoreAll` takes everything back.
    public static var initial: HelperFixState {
        var state = HelperFixState()
        state.setWanted(HelperFixes.helperFixes)
        return state
    }

    public mutating func setWanted(_ fixes: [FixID]) {
        let set = Set(fixes)
        wanted = FixID.allCases.filter(set.contains)
        status = status.filter { set.contains($0.key) }
        if !set.contains(.locationServicesOff) { locationWrittenAt = nil }
        if !set.contains(.cityKeysRemoved) { cityKeysReturned = false }
    }

    public func isWanted(_ fix: FixID) -> Bool { wanted.contains(fix) }

    private enum CodingKeys: String, CodingKey {
        case wanted, status, locationWrittenAt, cityKeysReturned
    }

    // A fix or a status a newer helper wrote is left out rather than making the file unreadable.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let names = try container.decodeIfPresent([String].self, forKey: .wanted) ?? []
        setWanted(names.compactMap(FixID.init(rawValue:)))
        let statuses = try container.decodeIfPresent([String: String].self, forKey: .status) ?? [:]
        for (name, value) in statuses {
            guard let fix = FixID(rawValue: name), wanted.contains(fix), let state = FixStatus(rawValue: value) else { continue }
            status[fix] = state
        }
        locationWrittenAt = (try? container.decodeIfPresent(Timestamp.self, forKey: .locationWrittenAt)) ?? nil
        cityKeysReturned = (try? container.decodeIfPresent(Bool.self, forKey: .cityKeysReturned)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(wanted.map(\.rawValue), forKey: .wanted)
        try container.encode(Dictionary(uniqueKeysWithValues: status.map { ($0.key.rawValue, $0.value.rawValue) }), forKey: .status)
        try container.encodeIfPresent(locationWrittenAt, forKey: .locationWrittenAt)
        try container.encode(cityKeysReturned, forKey: .cityKeysReturned)
    }

    /// Every fix of the helper's and where it stands, for the status (`HelperStatus.fixes`): the
    /// agent's own fixes are not the helper's to report.
    public var report: [FixID: FixStatus] {
        var out: [FixID: FixStatus] = [:]
        for fix in HelperFixes.helperFixes {
            out[fix] = wanted.contains(fix) ? status[fix] ?? .pending : .notWanted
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
    /// Location Services on or off: written as `_locationd`, then locationd restarted
    /// (`LocationdRestart`). Carried out only when both happened.
    case locationServices(Bool)
    /// One stored city of the any-user domain: removed (`nil`) or written back from its blob.
    case cityKey(name: String, value: Data?)

    public var description: String {
        switch self {
        case .run(let path, _): return "run \((path as NSString).lastPathComponent)"
        case .locationServices(let on): return "Location Services " + (on ? "on" : "off")
        case .cityKey(_, let value): return value == nil ? "remove a stored city" : "write a stored city back"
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
}

public enum HelperFixes {
    /// The fixes the helper carries out itself.
    public static let helperFixes: [FixID] = [.locationServicesOff, .cityKeysRemoved, .ipv6OffOnPhysical, .genericComputerName,
                                              .ipconfigVerboseOff]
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
        }
    }

    /// Whether a run in `scope` also takes back the fixes no longer wanted: what is wanted changes
    /// only by an administrator's word, so only then and at the start.
    public static func takesBackUnwanted(_ scope: HelperFixScope) -> Bool {
        switch scope {
        case .admin, .start: return true
        case .cities, .ipv6: return false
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
            case (.localHostName, .text(let name)):
                recorded = originals.keep(\.localHostName, name, at: now) || recorded
            case (.hostName, .text(let name)):
                recorded = originals.keep(\.hostName, name, at: now) || recorded
            case (.ipconfigVerbose, .flag(let on)):
                recorded = originals.keep(\.ipconfigVerbose, on, at: now) || recorded
            default:
                continue
            }
        }
        return recorded
    }

    /// Whether every step has its original on record: a step whose original could not be kept is
    /// not carried out (it could not be undone).
    public static func originalsKept(for steps: [FixStep], in originals: HelperOriginals) -> [FixStep] {
        steps.filter { step in
            switch step.target {
            case .locationServices: return originals.locationServices != nil
            case .cityKey(let key): return key.scope == .anyUser && originals.cityKeys != nil
            case .ipv6(let service): return originals.ipv6Modes[service] != nil
            case .computerName: return originals.computerName != nil
            case .localHostName: return originals.localHostName != nil
            case .hostName: return originals.hostName != nil
            case .ipconfigVerbose: return originals.ipconfigVerbose != nil
            case .automaticZone, .regionFormat: return false
            }
        }
    }

    /// The record of what the helper changed, as `FixPlan.restore` takes it: each recorded
    /// original against the value its fix sets. The generic names are worked out as the fix works
    /// them out on this Mac, and a numbered form macOS gave one ("MacBook Pro (2)") counts as the
    /// helper's own.
    public static func fixRecord(originals: HelperOriginals, current: FixFacts) -> FixRecord {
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
        if let entry = originals.hostName, let name = entry.value {
            add(.genericComputerName, .hostName, original: .text(name), ours: .text(local), at: entry.at)
        }
        if let entry = originals.ipconfigVerbose, let on = entry.value {
            add(.ipconfigVerboseOff, .ipconfigVerbose, original: .flag(on), ours: .flag(false), at: entry.at)
        }
        for step in steps { record.record([step], at: times[step.target] ?? 0) }
        return record
    }

    /// The targets that read as their original now: only these may be forgotten. `FixPlan.restore`
    /// also lists for forgetting the targets it gives a step for, to be dropped once the step has
    /// succeeded; read again after the steps, a step that failed leaves its target holding the
    /// helper's value, and its original stays on record to be tried again.
    public static func settled(record: FixRecord, current: FixFacts, fixes: Set<FixID>? = nil) -> [FixTarget] {
        let restore = FixPlan.restore(record: record, current: current, fixes: fixes)
        let pending = Set(restore.steps.map(\.target))
        return restore.forget.filter { !pending.contains($0) }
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
            case .cityKey, .automaticZone, .regionFormat: continue
            }
        }
        let citiesLeft = remaining.entries.contains { entry in
            if case .cityKey = entry.target { return !targets.contains(entry.target) }
            return false
        }
        if targets.contains(where: { if case .cityKey = $0 { return true } else { return false } }), !citiesLeft {
            originals.forget(\.cityKeys)
        }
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
        case (.ipconfigVerbose, .flag(let on)):
            return .run(path: "/usr/sbin/ipconfig", arguments: ["setverbose", on ? "1" : "0"])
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

    /// Where Location Services stand after a run that tried their fix. A run that wrote nothing for
    /// them because the setting reads off does not make a fix applied that stood as pending or as
    /// impossible before: what reads off can be the helper's own earlier write that locationd never
    /// took up (0.3.0's restart was refused with SIP on, field review HELPER-SIP-1), off in the file
    /// and on in effect. Tried again at every start, such a fix would otherwise read as applied while
    /// Location Services are on. The agent's reading of the effect decides (`locationCheck`, at its
    /// next reading: off makes it applied).
    public static func locationAfterRun(_ state: FixStatus, before: FixStatus?, wrote: Bool) -> FixStatus {
        guard state == .applied, !wrote, let before = before, before == .pending || before == .cannotOnThisMac else { return state }
        return before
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
    /// while the helper's write is being checked, `locationStatus`.
    public static func locationCheck(current: FixStatus?, writtenAt: Timestamp?, agentReading: Bool?, now: Timestamp) -> FixStatus? {
        if agentReading == false { return .applied }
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
/// it starts locationd only once something asks for it (`isBack`).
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
        /// starts. Only then has a Location Services step been carried out.
        public var takesEffect: Bool { self == .restarted || self == .notRunning }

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

    /// One process as the process table shows it: the kernel's pid and owner, and the path of its
    /// executable (`proc_pidpath`; `nil` when it cannot be read).
    public struct Seen: Equatable, Sendable {
        public var pid: Int32
        public var uid: UInt32
        public var path: String?

        public init(pid: Int32, uid: UInt32, path: String?) {
            self.pid = pid
            self.uid = uid
            self.path = path
        }
    }

    /// locationd as the process table shows it, for when launchd's word cannot be read
    /// (`launchctl print` is no API, launchctl(1) says, and its shape may change): the processes
    /// that run locationd's program as locationd's account. One is running; none is not running
    /// (launchd starts it when something next asks for it); more than one, or an account that is not
    /// known, cannot be told apart.
    public static func service(inTable processes: [Seen], accountUID: UInt32?) -> LaunchctlParse.Service {
        guard let account = accountUID, account != 0 else { return .unknown }
        let found = processes.filter { $0.pid > 1 && $0.uid == account && $0.path == program }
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

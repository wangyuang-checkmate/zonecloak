import Foundation

/// The part of `EngineState` that is written to disk. Everything else in the engine state is
/// rebuilt from what the platform layer observes after a restart.
public struct PersistedState: Equatable, Codable, Sendable {
    public static let currentSchema = 1

    public var schemaVersion: Int = PersistedState.currentSchema
    public var ledger: [LedgerRecord] = []
    public var intents: [BundleID: Intent] = [:]
    public var epochs: [EpochEntry] = []
    public var verify: [VerifyRecord] = []
    public var guardState = GuardState()
    public var syncedZone: ZoneID?
    public var autoProven: [String] = []
    public var autoDemoted: [String] = []
    public var cleanShutdown: Bool = true
    public var lastSystemZone: ZoneID?
    /// Launches that were with the system when this was saved (see `SavedLaunch`).
    public var inFlight: [SavedLaunch] = []

    public init() {}

    // A file from an older version lacks fields added later; they get the default instead of failing.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? PersistedState.currentSchema
        ledger = try container.decodeIfPresent([LedgerRecord].self, forKey: .ledger) ?? []
        intents = try container.decodeIfPresent([BundleID: Intent].self, forKey: .intents) ?? [:]
        epochs = try container.decodeIfPresent([EpochEntry].self, forKey: .epochs) ?? []
        verify = try container.decodeIfPresent([VerifyRecord].self, forKey: .verify) ?? []
        guardState = try container.decodeIfPresent(GuardState.self, forKey: .guardState) ?? GuardState()
        syncedZone = try container.decodeIfPresent(ZoneID.self, forKey: .syncedZone)
        autoProven = try container.decodeIfPresent([String].self, forKey: .autoProven) ?? []
        autoDemoted = try container.decodeIfPresent([String].self, forKey: .autoDemoted) ?? []
        cleanShutdown = try container.decodeIfPresent(Bool.self, forKey: .cleanShutdown) ?? true
        lastSystemZone = try container.decodeIfPresent(ZoneID.self, forKey: .lastSystemZone)
        inFlight = try container.decodeIfPresent([SavedLaunch].self, forKey: .inFlight) ?? []
    }
}

/// A launch that had been handed to the system and had not completed when the state was saved.
/// The system may still go through with it after the tool has gone and come back (it waits
/// behind a dialog for as long as nobody answers), and the app it then starts carries the zone
/// of that launch. A later run cannot hear its completion, but it has to know that the launch
/// was made: a process it could have started is not claimed for another zone.
public struct SavedLaunch: Equatable, Codable, Sendable {
    public var bundleID: BundleID
    public var openedAt: Timestamp
    public var tz: ZoneID?
    /// Instances of the app that were running when the launch was issued.
    public var pre: [Int32]

    public init(bundleID: BundleID, openedAt: Timestamp, tz: ZoneID?, pre: [Int32]) {
        self.bundleID = bundleID
        self.openedAt = openedAt
        self.tz = tz
        self.pre = pre
    }
}

/// One ledger entry with its key. Stored as a list so that the file stays readable JSON.
public struct LedgerRecord: Equatable, Codable, Sendable {
    public var key: ProcKey
    public var entry: LedgerEntry

    public init(key: ProcKey, entry: LedgerEntry) {
        self.key = key
        self.entry = entry
    }
}

public struct VerifyRecord: Equatable, Codable, Sendable {
    public var key: VerifyKey
    public var result: VerifyResult

    public init(key: VerifyKey, result: VerifyResult) {
        self.key = key
        self.result = result
    }
}

extension EngineState {
    /// What has to survive a restart of the tool.
    public var persisted: PersistedState {
        var out = PersistedState()
        out.ledger = ledger.map { LedgerRecord(key: $0.key, entry: $0.value) }
            .sorted { ($0.key.start, $0.key.pid) < ($1.key.start, $1.key.pid) }
        out.intents = intents
        out.epochs = epochs
        out.verify = verify.map { VerifyRecord(key: $0.key, result: $0.value) }
            .sorted { ($0.key.bundleID, $0.key.appVersion, $0.key.osBuild, $0.key.injection.rawValue)
                < ($1.key.bundleID, $1.key.appVersion, $1.key.osBuild, $1.key.injection.rawValue) }
        out.guardState = guardState
        out.syncedZone = syncedZone
        out.autoProven = autoProven.sorted()
        out.autoDemoted = autoDemoted.sorted()
        out.cleanShutdown = cleanShutdown
        out.lastSystemZone = lastSystemZone
        out.inFlight = launchesWithTheSystem
        return out
    }

    /// Every launch that has been handed to the system and has not completed, whatever this
    /// run still expects of it: in flight, overdue, or given up.
    var launchesWithTheSystem: [SavedLaunch] {
        var flying = pendingLaunches.map { (bundleID: $0.key, pending: $0.value) }
        flying += lateLaunches.values.map { (bundleID: $0.bundleID, pending: $0.pending) }
        flying += lapsedLaunches.values.map { (bundleID: $0.bundleID, pending: $0.pending) }
        return flying
            .map { SavedLaunch(bundleID: $0.bundleID, openedAt: $0.pending.openedAt, tz: $0.pending.tz, pre: $0.pending.pre.sorted()) }
            .sorted { ($0.openedAt, $0.bundleID) < ($1.openedAt, $1.bundleID) }
    }

    /// A fresh engine state carrying what was on disk. A file written by a newer schema is not
    /// interpreted: the caller gets `nil` and starts clean rather than guessing.
    public init?(persisted: PersistedState) {
        guard persisted.schemaVersion == PersistedState.currentSchema else { return nil }
        self.init()
        for record in persisted.ledger { ledger[record.key] = record.entry }
        intents = persisted.intents
        epochs = persisted.epochs
        for record in persisted.verify { verify[record.key] = record.result }
        guardState = persisted.guardState
        syncedZone = persisted.syncedZone
        autoProven = Set(persisted.autoProven)
        autoDemoted = Set(persisted.autoDemoted)
        cleanShutdown = persisted.cleanShutdown
        lastSystemZone = persisted.lastSystemZone
        // No completion of these will ever be heard: they are kept as launches that were given
        // up (the newest few), under keys no launch of this run can have.
        for (index, saved) in persisted.inFlight.suffix(32).enumerated() {
            let id = -(index + 1)
            lapsedLaunches[id] = LateLaunch(bundleID: saved.bundleID,
                                            pending: PendingLaunch(opID: id, pre: Set(saved.pre), openedAt: saved.openedAt, tz: saved.tz,
                                                                   args: [], warm: false, source: nil))
        }
    }
}

/// Encoding used for every file the tool writes: stable key order, readable, one format everywhere.
public enum StateCoding {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }
}

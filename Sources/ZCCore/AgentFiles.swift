import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// The agent's own files (0.3.0), next to the request channel in the state directory (0700, every
// file 0600, written atomically like the rest):
//
//     <home>/agent.json                  what the agent keeps between runs (`AgentState`)
//     <home>/languages.json              the preferred languages' original (0.4.1, `AgentLanguagesFile`),
//                                        apart from agent.json, which a 0.4.0 agent rewrites
//     <home>/migrated-protected.json     the protected list moved from 0.2.x, for the installer
//
// (and, from other parts: update.json, the updater's; window-opening, the app's mark; debug/, the
// tests' pictures; the request channel, the lock and the logs, `Store`'s).
//
// and the one-time move from 0.2.x (`AgentMigration`), which takes what 0.2.x left there: its
// configuration and state (zones, among them the real one), its journal of outside changes (the
// login item, the session's zone variables), the self-check's result files, and its logs.

/// What the agent keeps between runs. Nothing in it names an address, a zone or a node: the
/// accepted zone is kept as a digest, only to tell that it changed.
public struct AgentState: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public static let currentSchema = 1

    public var schemaVersion = AgentState.currentSchema
    public var protection = ProtectionAgentPersisted()
    public var fixes = AgentFixState()
    /// What the move from 0.2.x has to tell the user, until they dismiss it.
    public var migrationNotes: [MigrationNote] = []
    /// When the agent saw the system zone the helper set change, and when it saw the helper set
    /// a zone where it had none (the first switch, which every running app saw).
    public var zoneChangedAt: Timestamp?
    public var firstSwitchAt: Timestamp?
    /// SHA-256 of the accepted zone as the agent last saw it (`AgentState.digest`).
    public var acceptedZoneDigest: String?
    /// The processes the agent stopped itself while the helper was silent.
    public var ownFreeze = AgentFreezer()
    /// The user's switches for what the agent does by itself, and which zone change each app was
    /// last restarted for (0.4.0, `AutomationSettings`, `RestartMemory`).
    public var automation = AutomationSettings()
    public var restarts = RestartMemory()
    /// How ZoneCloak looks (0.4.4, `DisplaySettings`): follows the system unless the user chose
    /// light or dark. Written only once it is not the default.
    public var display = DisplaySettings()
    /// The user put the offer of 0.4.5's new fixes away ("Not Now"). Written only once set.
    public var newFixesDeclined = false
    /// Parts a later version wrote that this one does not know (0.4.1, U15.1 H), exactly as read:
    /// written back unchanged and never interpreted, so that a rollback loses none of them.
    public var unknownParts: [String: JSONValue] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion, protection, fixes, migrationNotes, zoneChangedAt, firstSwitchAt, acceptedZoneDigest, ownFreeze
        case automation, restarts, display
        case newFixesDeclined
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    // Any part that cannot be read starts afresh: the file is the user's to write, and nothing in
    // it may stop the agent from running.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        unknownParts = UnknownKeys.read(from: decoder, known: AgentState.knownKeys)
        protection = (try? container.decodeIfPresent(ProtectionAgentPersisted.self, forKey: .protection)) ?? ProtectionAgentPersisted()
        fixes = (try? container.decodeIfPresent(AgentFixState.self, forKey: .fixes)) ?? AgentFixState()
        migrationNotes = (try? container.decodeIfPresent([MigrationNote].self, forKey: .migrationNotes)) ?? []
        zoneChangedAt = (try? container.decodeIfPresent(Timestamp.self, forKey: .zoneChangedAt)) ?? nil
        firstSwitchAt = (try? container.decodeIfPresent(Timestamp.self, forKey: .firstSwitchAt)) ?? nil
        acceptedZoneDigest = (try? container.decodeIfPresent(String.self, forKey: .acceptedZoneDigest)) ?? nil
        ownFreeze = (try? container.decodeIfPresent(AgentFreezer.self, forKey: .ownFreeze)) ?? AgentFreezer()
        automation = (try? container.decodeIfPresent(AutomationSettings.self, forKey: .automation)) ?? AutomationSettings()
        restarts = (try? container.decodeIfPresent(RestartMemory.self, forKey: .restarts)) ?? RestartMemory()
        display = (try? container.decodeIfPresent(DisplaySettings.self, forKey: .display)) ?? DisplaySettings()
        newFixesDeclined = (try? container.decodeIfPresent(Bool.self, forKey: .newFixesDeclined)) ?? false
    }

    // As the synthesized form wrote it up to 0.4.0, and then what a later version wrote.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(protection, forKey: .protection)
        try container.encode(fixes, forKey: .fixes)
        try container.encode(migrationNotes, forKey: .migrationNotes)
        try container.encodeIfPresent(zoneChangedAt, forKey: .zoneChangedAt)
        try container.encodeIfPresent(firstSwitchAt, forKey: .firstSwitchAt)
        try container.encodeIfPresent(acceptedZoneDigest, forKey: .acceptedZoneDigest)
        try container.encode(ownFreeze, forKey: .ownFreeze)
        try container.encode(automation, forKey: .automation)
        try container.encode(restarts, forKey: .restarts)
        if !display.isDefault { try container.encode(display, forKey: .display) }
        if newFixesDeclined { try container.encode(true, forKey: .newFixesDeclined) }
        try UnknownKeys.write(unknownParts, to: encoder, known: AgentState.knownKeys)
    }

    /// The digest the agent keeps of an accepted zone: of its canonical name, so that the same zone
    /// under another of its names is no change.
    public static func digest(_ zone: ZoneID?) -> String? {
        guard let zone = zone, ZoneCatalog.isPassable(zone) else { return nil }
        return SHA256.hex(Array(("zone\u{0}" + ZoneCatalog.resolve(zone)).utf8))
    }

    /// Notes the accepted zone of a status. A change from one zone to another is a change of the
    /// system zone; from none to one, the first switch (also after a restore).
    public mutating func note(acceptedZone: ZoneID?, at now: Timestamp) {
        let digest = AgentState.digest(acceptedZone)
        guard digest != acceptedZoneDigest else { return }
        if digest != nil {
            zoneChangedAt = now
            if acceptedZoneDigest == nil { firstSwitchAt = now }
        }
        acceptedZoneDigest = digest
    }

    public var description: String {
        "agent state: \(protection.protectedApps.count) protected apps on record, \(migrationNotes.count) migration notes, \(fixes), \(ownFreeze)"
    }

    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What `<home>/languages.json` holds (security review 0.4.1): the agent's record of the preferred
/// languages (`AgentFixState.languages`) and the exit country they were last set for. A file of
/// its own, which no 0.4.0 code reads or writes: a 0.4.0 agent writes agent.json back with only the
/// keys it knows, so a record kept there is gone after one run of 0.4.0, and 0.4.1 would then take
/// the list it had rewritten itself for the user's original. Written only while it holds
/// something; removed once the languages are back as they were.
public struct AgentLanguagesFile: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public var record = FixRecord()
    /// Two capital letters (`FixPlan.countryCode`); `nil` before the first.
    public var country: String?
    /// Fields a later version wrote, exactly as read (U15.1 H).
    public private(set) var unknownFields: [String: JSONValue] = [:]

    public init(record: FixRecord = FixRecord(), country: String? = nil, unknownFields: [String: JSONValue] = [:]) {
        self.record = record
        self.country = country
        self.unknownFields = unknownFields
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case record, country
    }

    private static let knownKeys = Set(CodingKeys.allCases.map(\.rawValue))

    // A record that cannot be read makes the file unreadable (it is set aside, `loadAgentState`):
    // what it held is not taken for nothing on record while it stays in the file.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        record = try container.decodeIfPresent(FixRecord.self, forKey: .record) ?? FixRecord()
        country = (try? container.decodeIfPresent(String.self, forKey: .country)).flatMap { FixPlan.countryCode($0) }
        unknownFields = UnknownKeys.read(from: decoder, known: AgentLanguagesFile.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(record, forKey: .record)
        try container.encodeIfPresent(country, forKey: .country)
        try UnknownKeys.write(unknownFields, to: encoder, known: AgentLanguagesFile.knownKeys)
    }

    /// Nothing to keep: no entry (this version's or a later one's), no country, nothing else.
    public var isEmpty: Bool {
        record.entries.isEmpty && record.unknownEntries.isEmpty && record.unknownFields.isEmpty && country == nil && unknownFields.isEmpty
    }

    public var description: String { "languages: \(record), " + (country == nil ? "never set" : "set") }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension Store {
    public var agentStateURL: URL { home.appendingPathComponent("agent.json") }
    /// The preferred languages' record (`AgentLanguagesFile`).
    public var agentLanguagesURL: URL { home.appendingPathComponent("languages.json") }
    /// The protected list moved from 0.2.x (`Settings03`), which the installer reads after the
    /// agent's first start and hands to the helper (`admin set-protected <bundle path>...`).
    public var migratedProtectedURL: URL { home.appendingPathComponent("migrated-protected.json") }

    /// The agent's state; a fresh one when there is none or it cannot be read (an unreadable file is
    /// set aside, not overwritten). With the preferred languages' record from languages.json; while
    /// there is none, whatever a development build of 0.4.1 left in agent.json.
    public func loadAgentState(now: Timestamp) -> AgentState {
        var state = AgentState()
        if FileManager.default.fileExists(atPath: agentStateURL.path) {
            if let data = readOwnFile(agentStateURL, limit: Store.fileLimit), let read = try? StateCoding.decode(AgentState.self, from: data),
               read.schemaVersion <= AgentState.currentSchema {
                state = read
            } else {
                _ = rename(agentStateURL.path, agentStateURL.path + ".unreadable-\(Int(now))")
            }
        }
        if let languages = loadAgentLanguages(now: now) { state.fixes.adopt(languages) }
        return state
    }

    /// languages.json; `nil` when there is none. One that cannot be read is set aside, as
    /// agent.json is, and reads as an empty one.
    func loadAgentLanguages(now: Timestamp) -> AgentLanguagesFile? {
        guard FileManager.default.fileExists(atPath: agentLanguagesURL.path) else { return nil }
        guard let data = readOwnFile(agentLanguagesURL, limit: Store.fileLimit),
              let file = try? StateCoding.decode(AgentLanguagesFile.self, from: data) else {
            _ = rename(agentLanguagesURL.path, agentLanguagesURL.path + ".unreadable-\(Int(now))")
            return AgentLanguagesFile()
        }
        return file
    }

    /// languages.json first, then agent.json: a step is carried out only once both are on disk
    /// (record before write). languages.json is removed when it has nothing to keep.
    public func saveAgentState(_ state: AgentState) throws {
        let languages = state.fixes.languagesFile
        if languages.isEmpty {
            // As `writeAtomically`: nothing in a state directory that may be another instance's by now.
            guard !lostTheLockFile else { throw StoreError.cannotWrite(agentLanguagesURL.lastPathComponent) }
            if unlink(agentLanguagesURL.path) != 0, errno != ENOENT { throw StoreError.cannotWrite(agentLanguagesURL.lastPathComponent) }
        } else {
            try writeAtomically(try StateCoding.encode(languages), to: agentLanguagesURL)
        }
        try writeAtomically(try StateCoding.encode(state), to: agentStateURL)
    }

    /// The list moved from 0.2.x, as the installer reads it; `nil` when there is none.
    public func loadMigratedProtected() -> Settings03? {
        guard let data = readOwnFile(migratedProtectedURL, limit: Store.fileLimit) else { return nil }
        return try? StateCoding.decode(Settings03.self, from: data)
    }

    func saveMigratedProtected(_ settings: Settings03) throws {
        try writeAtomically(try StateCoding.encode(settings), to: migratedProtectedURL)
    }
}

/// The one-time move from 0.2.x (WP3; spec v2 §4 "Migration from 0.2.x"; review:
/// privacy-logs-and-leftovers). It runs at the agent's start while the state directory still holds
/// 0.2.x's configuration or state, and leaves neither behind, so it runs once.
///
/// 1. The protected list (`Migration03.migrate`) is written to `migrated-protected.json` for the
///    installer, which hands it to the helper with an administrator's authority (sudo); the notes
///    go into the agent's state for the window.
/// 2. What 0.2.x changed outside its files is taken back, three-way, by its own journal: the login
///    item (0.3.0 runs as a LaunchAgent) and the session's zone variables, which every app started
///    afterwards would inherit.
/// 3. Its configuration, state and journal are removed (with copies an earlier run set aside),
///    and so are the self-check's result files: they hold zones, the real one among them. Its
///    logs are scrubbed of zones, places and addresses (`TraceScrubber`).
public enum AgentMigration {
    /// The files of 0.2.x that hold zones, by name (and the copies set aside under "<name>.unreadable-…").
    static let leftoverNames = ["config.json", "state.json", "manifest.json"]

    public struct Outcome: Equatable, Sendable, CustomStringConvertible {
        /// The protected list and the notes, when a 0.2.x configuration was there.
        public var result: MigrationResult?
        /// Outside changes taken back, and those that could not be.
        public var undone: Int
        public var failed: [OwnedTarget]
        public var removedFiles: Int
        public var scrubbedLogs: Int

        public var description: String {
            "migration: " + (result.map { "\($0)" } ?? "no configuration") + ", \(undone) outside changes taken back, "
                + "\(failed.count) not, \(removedFiles) files removed, \(scrubbedLogs) logs scrubbed"
        }
    }

    /// Whether 0.2.x left its configuration or state here.
    public static func pending(_ store: Store) -> Bool {
        leftovers(store).contains { name in name == "config.json" || name == "state.json" }
    }

    /// The names in the state directory that 0.2.x wrote and 0.3.0 does not keep.
    static func leftovers(_ store: Store) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: store.home.path)) ?? []
        return names.filter { name in leftoverNames.contains { name == $0 || name.hasPrefix($0 + ".unreadable-") } }.sorted()
    }

    /// - Parameters:
    ///   - systemZone: the zone the link names now, for a 0.2.x that followed the system zone.
    ///   - read, apply: the outside state 0.2.x's journal names, as the macOS layer reads and changes it.
    public static func run(_ store: Store, systemZone: ZoneID?, userHome: String, catalog: ZoneCatalog, now: Timestamp,
                           resolvePath: (BundleID) -> String?, read: (OwnedTarget) -> PlistValue?,
                           apply: (ManifestOp) -> Bool) -> Outcome {
        var outcome = Outcome(result: nil, undone: 0, failed: [], removedFiles: 0, scrubbedLogs: 0)

        // 1. The protected list, first: should anything after it fail, the next start does it again.
        if case .value(let config) = store.loadConfig(now: now) {
            var synced: ZoneID?
            if case .value(let state) = store.loadState(now: now) { synced = state.syncedZone }
            let followed = followedZone(config, syncedZone: synced, systemZone: systemZone)
            let result = Migration03.migrate(config, followedZone: followed, userHome: userHome, resolvePath: resolvePath)
            outcome.result = result
            if (try? store.saveMigratedProtected(result.settings)) == nil { return outcome }
            var state = store.loadAgentState(now: now)
            state.migrationNotes = result.notes
            if (try? store.saveAgentState(state)) == nil { return outcome }
        }

        // 2. What 0.2.x changed outside, by its journal (only what it could have written).
        if case .value(var manifest) = store.loadManifest(now: now) {
            let plan = manifest.plan(desired: [:], current: read, now: now)
            for op in plan.ops {
                if Service.isAllowed(op.target), apply(op) { outcome.undone += 1 } else { outcome.failed.append(op.target) }
            }
            manifest.forget(plan.forget.filter { !outcome.failed.contains($0) })
            if !outcome.failed.isEmpty || !plan.conflicts.isEmpty {
                // Kept for a later restore; its values are scrubbed with the rest below only once it is done.
                try? store.saveManifest(manifest)
            }
        }
        // The login item 0.2.x registered is the app's own, journal or not: 0.3.0 starts as a LaunchAgent.
        if read(.loginItem) == .bool(true) {
            if apply(.restore(.loginItem, nil)) { outcome.undone += 1 } else { outcome.failed.append(.loginItem) }
        }

        // 3. The files.
        for name in leftovers(store) {
            if name == "manifest.json", !outcome.failed.isEmpty { continue }
            if unlink(store.home.appendingPathComponent(name).path) == 0 { outcome.removedFiles += 1 }
        }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: store.canaryURL.path)) ?? [] {
            if unlink(store.canaryURL.appendingPathComponent(name).path) == 0 { outcome.removedFiles += 1 }
        }
        let scrubber = TraceScrubber(catalog: catalog)
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: store.logsURL.path)) ?? []).sorted() where name.hasSuffix(".log") {
            let url = store.logsURL.appendingPathComponent(name)
            guard let data = store.readOwnFile(url, limit: Store.fileLimit) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            let clean = scrubber.scrub(text)
            guard clean != text else { continue }
            if (try? store.writeAtomically(Data(clean.utf8), to: url)) != nil { outcome.scrubbedLogs += 1 }
        }
        return outcome
    }

    /// The zone 0.2.x gave apps with a "follow" rule (`Planner.activeZone`): the system zone in
    /// scope C, the zone the exit sync committed when it was on, the zone chosen, or the system zone.
    static func followedZone(_ config: Config, syncedZone: ZoneID?, systemZone: ZoneID?) -> ZoneID? {
        if config.carrier == .system { return systemZone }
        if config.syncEnabled, let synced = syncedZone { return synced }
        return config.zoneChosen ? config.manualZone : systemZone
    }
}

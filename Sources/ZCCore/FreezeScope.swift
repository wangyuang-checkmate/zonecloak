import Foundation

// Which processes a freeze stops, whether it took, and which processes a thaw continues (0.3.0,
// the lock of U8.4).
//
// While the lock holds, the root helper stops the processes of the apps the user protects with
// SIGSTOP (never a kill: nothing is lost) and, when it lifts, continues with SIGCONT exactly the
// processes it stopped. Everything here is pure: the helper reads the process table and passes
// it in, so every rule runs in tests.
//
// Rules, and why:
// - Only the processes of the user the helper serves (the owner recorded at install, whoever is
//   at the console). Never pid 1 (launchd) or anything below it: kill() reads 0 as the caller's
//   process group, -1 as every process and other negative numbers as process groups. Never
//   root's or another user's processes, and never a program of the system (under /System, /usr,
//   /bin, /sbin or /Library/Apple): stopping one of those can hang the session, and none of them
//   is one of the user's apps. Two exceptions under /System only, both below.
// - A process is an app's main process when its executable lies in the app's bundle, under
//   Contents, compared by whole path components (/Applications/Foo.app does not hold
//   /Applications/Foo.app2/...), or is the app's executable itself. Requiring Contents also means
//   that a path which is no bundle (/Applications, /) holds nothing. The bundle is the one the
//   user chose and also the one the helper resolved when the app was protected (`realpath`, never
//   at freeze time, so that a link put into /Applications later cannot redirect a freeze):
//   /Applications/Safari.app runs from the cryptex on the Preboot volume, under /System.
// - An app the helper resolved into Apple's own app folders (the cryptex's Applications, and
//   /System/Applications) is the one program under /System that may be stopped as a main process:
//   Safari, Mail and the like are user apps that live there.
// - A process in the resource coalition of an app's main process works for that app: the kernel
//   puts WebKit's web content and networking processes, and the XPC services of the open and save
//   panels, into Safari's coalition, although launchd starts them outside its process tree (W1).
//   Such a member is stopped with the app, under /System too (only there: what lies under /usr,
//   /bin, /sbin or /Library/Apple is never stopped). Programs an app starts itself share its
//   coalition, so they are members whatever `includeForeignChildren` says; the setting still
//   decides for processes whose coalition is not known. A process without a coalition is judged by
//   the other rules only, and a main process without one gives no members.
// - A process that an app's process started, at any depth, is that app's too when its executable
//   cannot be read, or, when the user turned it on for that app, whatever it runs: the commands a
//   terminal starts are that terminal's work. It counts for the nearest such ancestor's app, so
//   each process is counted once.
// - Exclusions always win: ZoneCloak, the helper and the VPN client (by path, the client's cores
//   by their kernel names, and every process in the coalition of a VPN client's main process,
//   where the client's own web views run) are never stopped, and nothing counts as an app's
//   through them, not even as a member of the app's coalition: what a VPN core started from a
//   protected terminal starts shares the terminal's coalition. Stopping the VPN or ZoneCloak would
//   keep the lock from ever lifting.
// - Paths are compared without regard to case, after empty and "." components are dropped and
//   ".." is resolved: macOS volumes ignore case unless formatted otherwise, and a system program
//   or an excluded one must not slip past its rule through a capital letter or a doubled slash.
// - A process is identified by its pid and its start time: pids are reused, and a thaw must never
//   continue a process that only took over the pid of one the helper stopped.
// - A table that lists a pid more than once is read for the process that holds it now, the one
//   that started last; every listing that may be that one (the same start time, or none that is a
//   number) has its say on what is never stopped, since a SIGSTOP to the pid reaches whichever it is.
//
// Which apps are protected is kept in the helper's root-only record. Nothing here that can end up
// in a log (descriptions, dumps, assertion messages) names an app, a path or a program.

/// One process as the helper reads it from the kernel.
public struct ProcessEntry: Hashable, Codable, Sendable {
    public var pid: Int32
    public var ppid: Int32
    public var uid: UInt32
    /// `nil` when the kernel would not tell. Only an absolute path counts as read.
    public var executablePath: String?
    /// The kernel's name for it, at most 16 bytes.
    public var name: String
    /// Seconds since 1970, always from the same source: with the pid, it identifies the process.
    public var startTime: Timestamp
    /// The resource coalition the kernel put the process in (`proc_pidinfo` flavor 20); `nil` when
    /// it could not be read. Readable for any process, by any process (W1). 0 is no coalition: the
    /// kernel gives it for a task that is in none (one that is exiting, say), and the rules take it
    /// as not known, so that such tasks are not all one coalition.
    public var coalition: UInt64?

    public init(pid: Int32, ppid: Int32, uid: UInt32, executablePath: String?, name: String, startTime: Timestamp,
                coalition: UInt64? = nil) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.executablePath = executablePath
        self.name = name
        self.startTime = startTime
        self.coalition = coalition
    }

    public var key: ProcKey { ProcKey(pid: pid, start: startTime) }
}

/// An app the user protects, as the helper's record holds it.
public struct ProtectedApp: Hashable, Codable, Sendable {
    public var bundleID: BundleID
    /// The bundle as the user chose it (in /Applications, ~/Applications, /System/Applications).
    public var bundlePath: String
    /// Whether programs from elsewhere that the app starts are frozen with it (the commands a
    /// terminal runs). Off unless the user turns it on for the app.
    public var includeForeignChildren: Bool
    /// The bundle's real path, which the helper resolved when the app was protected (`realpath`):
    /// /Applications/Safari.app is a link into the cryptex on the Preboot volume. `nil` until the
    /// helper has resolved it; never taken from the agent.
    public var resolvedBundlePath: String?
    /// The real path of the bundle's main executable (Contents/MacOS/<CFBundleExecutable>),
    /// resolved the same way at the same time.
    public var resolvedExecutable: String?

    public init(bundleID: BundleID, bundlePath: String, includeForeignChildren: Bool = false, resolvedBundlePath: String? = nil,
                resolvedExecutable: String? = nil) {
        self.bundleID = bundleID
        self.bundlePath = bundlePath
        self.includeForeignChildren = includeForeignChildren
        self.resolvedBundlePath = resolvedBundlePath
        self.resolvedExecutable = resolvedExecutable
    }

    // A list saved before the setting existed reads as "off"; one saved before the helper
    // resolved paths reads as not resolved.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bundleID = try container.decode(BundleID.self, forKey: .bundleID)
        bundlePath = try container.decode(String.self, forKey: .bundlePath)
        includeForeignChildren = try container.decodeIfPresent(Bool.self, forKey: .includeForeignChildren) ?? false
        resolvedBundlePath = try container.decodeIfPresent(String.self, forKey: .resolvedBundlePath)
        resolvedExecutable = try container.decodeIfPresent(String.self, forKey: .resolvedExecutable)
    }
}

/// What decides which processes a freeze stops. A plan keeps the rules it was made with, so that
/// the check after the freeze applies the same ones to a later table.
public struct FreezeRules: Equatable, Codable, Sendable {
    public var apps: [ProtectedApp]
    /// The user whose apps are protected: the owner the helper recorded at install, whoever is at
    /// the console (the name is the first draft's). Root (0): then nothing is stopped.
    public var consoleUID: UInt32
    /// ZoneCloak's bundle, the helper's program, the VPN client's bundles: never stopped, nor
    /// anything below them.
    public var excludedPathPrefixes: [String]
    /// Kernel names of programs that are never stopped (the VPN cores, wherever they run from).
    public var excludedNames: Set<String>
    /// The coalitions of the VPN clients' main processes: nothing in them is ever stopped. A
    /// client's window may be a web view (Clash Verge Rev and Clash Nyanpasu are Tauri apps), whose
    /// processes run from /System in the client's coalition.
    public var excludedCoalitions: Set<UInt64>

    public init(apps: [ProtectedApp], consoleUID: UInt32, excludedPathPrefixes: [String], excludedNames: Set<String>,
                excludedCoalitions: Set<UInt64> = []) {
        self.apps = apps
        self.consoleUID = consoleUID
        self.excludedPathPrefixes = excludedPathPrefixes
        self.excludedNames = excludedNames
        self.excludedCoalitions = excludedCoalitions
    }

    // A plan saved before coalitions were known excludes none.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        apps = try container.decode([ProtectedApp].self, forKey: .apps)
        consoleUID = try container.decode(UInt32.self, forKey: .consoleUID)
        excludedPathPrefixes = try container.decode([String].self, forKey: .excludedPathPrefixes)
        excludedNames = try container.decode(Set<String>.self, forKey: .excludedNames)
        excludedCoalitions = try container.decodeIfPresent(Set<UInt64>.self, forKey: .excludedCoalitions) ?? []
    }
}

/// One process the helper stops (or stopped), as it saves it so that the thaw continues exactly
/// that process.
public struct FrozenRecord: Hashable, Codable, Sendable {
    public var pid: Int32
    public var startTime: Timestamp
    /// The protected app it was stopped for.
    public var bundleID: BundleID

    public init(pid: Int32, startTime: Timestamp, bundleID: BundleID) {
        self.pid = pid
        self.startTime = startTime
        self.bundleID = bundleID
    }

    public var key: ProcKey { ProcKey(pid: pid, start: startTime) }
}

/// The processes to stop.
public struct FreezePlan: Equatable, Codable, Sendable {
    /// One record per process to stop, by pid.
    public let records: [FrozenRecord]
    public let rules: FreezeRules

    /// A record of a process that may never be stopped is dropped, however the plan was made: the
    /// helper sends SIGSTOP to the targets, and kill() reads 0 and negative pids as process groups
    /// and -1 as every process there is, pid 1 is launchd, and a process without a start time that
    /// is a number could not be recognised at the thaw (nor saved as JSON).
    public init(records: [FrozenRecord], rules: FreezeRules) {
        self.records = records.filter { $0.pid > 1 && $0.startTime.isFinite }.sorted { a, b in
            if a.pid != b.pid { return a.pid < b.pid }
            if a.bundleID != b.bundleID { return a.bundleID < b.bundleID }
            return !b.startTime.isTotallyOrdered(belowOrEqualTo: a.startTime)
        }
        self.rules = rules
    }

    // A plan read back from a file is held to the same rules, and in the same order, as one made here.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(records: try container.decode([FrozenRecord].self, forKey: .records),
                  rules: try container.decode(FreezeRules.self, forKey: .rules))
    }

    /// The pids to stop, in ascending order.
    public var targets: [Int32] { Array(Set(records.map(\.pid))).sorted() }

    /// The pids to stop for each protected app that has any, each list in ascending order.
    public var byApp: [BundleID: [Int32]] {
        var pids: [BundleID: Set<Int32>] = [:]
        for record in records { pids[record.bundleID, default: []].insert(record.pid) }
        return pids.mapValues { $0.sorted() }
    }
}

public enum FreezeScope {
    /// The directories of the system's own programs: nothing under them is ever stopped, but for
    /// the two exceptions under /System (`appleAppDirectories`, and members of a protected app's
    /// coalition).
    public static let systemDirectories = ["/System", "/usr", "/bin", "/sbin", "/Library/Apple"]

    /// Where Apple's own apps live: Safari in the cryptex on the Preboot volume, the others in
    /// /System/Applications. An app the helper resolved into one of these may be stopped as a main
    /// process although it lies under /System. The helper accepts such a resolved path only when
    /// it is root's.
    public static let appleAppDirectories = ["/System/Volumes/Preboot/Cryptexes/App/System/Applications", "/System/Applications"]

    /// How many bytes of a program's name the kernel keeps (MAXCOMLEN).
    public static let kernelNameLength = 16

    /// The kernel names of the VPN cores the client catalogue knows: what `excludedNames` holds at
    /// the least.
    public static var clientCoreNames: Set<String> {
        Set(ClientCatalog.all.flatMap(\.coreNames)).union(ClientCatalog.mihomoCoreNames).union(ClientCatalog.singboxCoreNames)
    }

    /// The processes to stop now. Save the plan's `records` before sending the first SIGSTOP
    /// (record before write, as `Manifest` does): a helper that died between the signal and the
    /// save would leave a process stopped that nothing continues, while a record of a process that
    /// was never stopped only costs a SIGCONT, which changes nothing for a process that runs.
    public static func plan(_ table: [ProcessEntry], apps: [ProtectedApp], consoleUID: UInt32,
                            excludedPathPrefixes: [String], excludedNames: Set<String>,
                            excludedCoalitions: Set<UInt64> = []) -> FreezePlan {
        plan(table, rules: FreezeRules(apps: apps, consoleUID: consoleUID, excludedPathPrefixes: excludedPathPrefixes,
                                       excludedNames: excludedNames, excludedCoalitions: excludedCoalitions))
    }

    public static func plan(_ table: [ProcessEntry], rules: FreezeRules) -> FreezePlan {
        select(table, rules: rules, chosen: [:])
    }

    /// The plan as it stands on a later table, with the same rules: the processes it chose that are
    /// still there (same pid and start time) and may still be stopped, even when their parent has
    /// exited or they run another program since, and the processes of a protected app that
    /// appeared since, children of the chosen ones included. Its records are what a second pass
    /// saves before it stops the pids `verify` gives.
    public static func replan(_ plan: FreezePlan, after table: [ProcessEntry]) -> FreezePlan {
        let chosen = Dictionary(plan.records.map { ($0.key, $0.bundleID) }, uniquingKeysWith: { first, _ in first })
        return select(table, rules: plan.rules, chosen: chosen)
    }

    /// What a freeze has not stopped, from the table read after the signals were sent: the plan's
    /// processes that are still running, and processes of a protected app that appeared since (a
    /// new instance, or a child forked before its parent stopped). Save the records of
    /// `replan(plan, after:)` before stopping these. Ask again whenever the table is read while the
    /// freeze holds: launchd, and an app's process that is never stopped (a system program), can
    /// start new ones at any time. Ask with every record saved so far in the plan
    /// (`FreezePlan(records: plan.records + saved, rules: plan.rules)`): a process stopped in a
    /// later pass stays its app's through its record only, once the process that tied it to the
    /// app (a terminal's shell, which is never stopped) has exited.
    ///
    /// `stopped` holds the pids the table shows not running: stopped, and also exited but not yet
    /// reaped. A child that exits after its parent was stopped stays such a zombie until the thaw
    /// (its parent cannot reap it), and no signal reaches it: left out, it would be asked for again
    /// at every check.
    public static func verify(_ plan: FreezePlan, after table: [ProcessEntry], stopped: Set<Int32>) -> [Int32] {
        replan(plan, after: table).targets.filter { !stopped.contains($0) }
    }

    /// The pids to continue: those of the recorded processes that still run, recognised by their
    /// start time. A process that took over the pid of one that exited is not one the helper
    /// stopped, and is left alone. Whatever a recorded process runs now, it is continued: the
    /// helper stopped it, and nobody else would.
    public static func thawTargets(_ records: [FrozenRecord], in table: [ProcessEntry]) -> [Int32] {
        let holders = holders(table)
        let due = records.filter { $0.pid > 1 && holders[$0.pid]?.entry.startTime == $0.startTime }
        return Array(Set(due.map(\.pid))).sorted()
    }

    // MARK: Selection

    /// The first bytes of a name, as many as the kernel keeps: a name in the list may be longer
    /// than the kernel's ("verge-mihomo-alpha" runs as "verge-mihomo-alp"), and a name read with
    /// proc_name longer than the list's.
    static func kernelName(_ name: String) -> [UInt8] {
        Array(name.utf8.prefix(kernelNameLength))
    }

    /// The process that holds a pid, as the table lists it.
    struct Holder {
        var entry: ProcessEntry
        /// Other listings of the pid with the same start time and different facts: the table
        /// contradicts itself about the process.
        var others: [ProcessEntry] = []
        /// Listings of the pid whose start time is no number. They cannot be placed before or after
        /// `entry`, so any of them may be the process that holds the pid now.
        var unplaced: [ProcessEntry] = []

        var contradictory: Bool { !others.isEmpty }
    }

    /// Who holds each pid. When the table lists a pid twice, the process that started last holds
    /// it: the other one has exited, and a signal to the pid would reach the newer one. A listing
    /// without a start time that is a number does not hide that process, but is kept: it may be the
    /// one holding the pid. What the table says about a pid, not the order it says it in, decides.
    static func holders(_ table: [ProcessEntry]) -> [Int32: Holder] {
        var listings: [Int32: [ProcessEntry]] = [:]
        for entry in table { listings[entry.pid, default: []].append(entry) }
        return listings.mapValues { listed in
            if listed.count == 1 { return Holder(entry: listed[0]) }
            let unplaced = listed.filter { $0.startTime.isNaN }
            let latest = listed.lazy.map(\.startTime).filter { !$0.isNaN }.max()
            // Without a listing that can be placed, those that cannot are all there is.
            let current = latest.map { latest in listed.filter { $0.startTime == latest } } ?? unplaced
            let entry = current[0]
            return Holder(entry: entry, others: current.filter { !same($0, entry) }, unplaced: latest == nil ? [] : unplaced)
        }
    }

    /// Two listings of one process alike in everything, a start time that is no number included.
    static func same(_ a: ProcessEntry, _ b: ProcessEntry) -> Bool {
        a.pid == b.pid && a.ppid == b.ppid && a.uid == b.uid && a.executablePath == b.executablePath && a.name == b.name
            && (a.startTime == b.startTime || a.startTime.isNaN && b.startTime.isNaN) && coalition(of: a) == coalition(of: b)
    }

    /// The process's coalition as the rules take it: none for 0, which names no coalition.
    static func coalition(of entry: ProcessEntry) -> UInt64? {
        entry.coalition == 0 ? nil : entry.coalition
    }

    /// What the rules say about one process on its own, before its ancestors are looked at.
    struct Fact {
        var entry: ProcessEntry
        /// `nil` when the executable is not known.
        var path: Path?
        /// Never stopped, and nothing counts as an app's through it.
        var excluded: Bool
        /// The table lists it more than once with the same start time and different facts, so who
        /// its parent is cannot be told: it counts for an app only by its own bundle (every listing
        /// agreeing) or an earlier plan's choice, and passes only that app on to its children.
        var contradictory: Bool
        /// The user's own, above pid 1, in every listing.
        var owned: Bool
        /// A start time that is a number: without one the process could not be recognised at the thaw.
        var startKnown: Bool
        /// A program of the system (in some listing), other than an Apple app's main program as the
        /// helper resolved it.
        var system: Bool
        /// Every listing lies under /System, where membership of a protected app's coalition lifts
        /// the system rule; under the other system directories nothing does.
        var liftable: Bool
        /// The protected app whose bundle holds the executable (the innermost, when bundles nest),
        /// or whose resolved executable it is.
        var app: BundleID?
        /// The process's coalition, when every listing gives the same one.
        var coalition: UInt64?
        /// The protected app whose main process shares that coalition.
        var member: BundleID?

        /// May the process be stopped at all: for a program of the system, only as a member of a
        /// protected app's coalition, and only under /System.
        func mayStop(asMember: Bool) -> Bool {
            !excluded && owned && startKnown && (!system || (liftable && asMember))
        }

        /// Its coalition is one the app's own processes count by: a main process the rules allow.
        var givesCoalition: Bool { app != nil && !excluded && owned && !system }
    }

    /// The rules in the form they are applied in.
    struct Compiled {
        static let system = FreezeScope.systemDirectories.compactMap(Path.init)
        static let systemRoot = Path("/System")!
        static let appleApps = FreezeScope.appleAppDirectories.compactMap(Path.init)

        /// A bundle that names an app: as the user chose it, or as the helper resolved it. Only a
        /// resolved one in Apple's own app folders makes a main process under /System one that
        /// may be stopped.
        struct Bundle {
            var path: Path
            var app: BundleID
            var apple: Bool
        }

        let consoleUID: UInt32
        /// The protected bundles, chosen and resolved, the most deeply nested first, so that a
        /// process counts for the innermost bundle that holds it.
        let bundles: [Bundle]
        /// The resolved executables: the program a protected app runs as.
        let executables: [Path: Bundle]
        /// Apps whose processes take programs from elsewhere with them. An app listed more than
        /// once (two copies) takes them when any listing says so.
        let foreign: Set<BundleID>
        let excludedPaths: [Path]
        let excludedNames: Set<[UInt8]>
        let excludedCoalitions: Set<UInt64>

        init(_ rules: FreezeRules) {
            consoleUID = rules.consoleUID
            func apple(_ path: Path) -> Bool { Compiled.appleApps.contains { $0.holds(path) } }
            var bundles: [Bundle] = []
            var executables: [Path: Bundle] = [:]
            for app in rules.apps {
                if let path = Path(app.bundlePath) { bundles.append(Bundle(path: path, app: app.bundleID, apple: false)) }
                if let path = app.resolvedBundlePath.flatMap(Path.init) {
                    bundles.append(Bundle(path: path, app: app.bundleID, apple: apple(path)))
                }
                if let path = app.resolvedExecutable.flatMap(Path.init) {
                    // An executable listed for two apps (two copies of one) counts for the first by
                    // identifier, whatever the order of the list.
                    let bundle = Bundle(path: path, app: app.bundleID, apple: apple(path))
                    if let have = executables[path], have.app <= bundle.app { continue }
                    executables[path] = bundle
                }
            }
            self.bundles = bundles.sorted { a, b in
                if a.path.components.count != b.path.components.count { return a.path.components.count > b.path.components.count }
                if a.app != b.app { return a.app < b.app }
                return a.apple && !b.apple
            }
            self.executables = executables
            foreign = Set(rules.apps.filter(\.includeForeignChildren).map(\.bundleID))
            // A prefix that is not an absolute path names nothing.
            excludedPaths = rules.excludedPathPrefixes.compactMap(Path.init)
            excludedNames = Set(rules.excludedNames.map(FreezeScope.kernelName))
            excludedCoalitions = rules.excludedCoalitions
        }

        func fact(_ holder: Holder) -> Fact {
            let entry = holder.entry
            let path = entry.executablePath.flatMap(Path.init)
            var excluded = excludes(entry, path)
            var owned = owns(entry)
            var system = isSystemProgram(path)
            var liftable = path.map(Compiled.systemRoot.holds) ?? true
            var app = path.flatMap(ownApp)?.app
            var coalition = FreezeScope.coalition(of: entry)
            // Every listing that may be the process holding the pid has its say on what is never
            // stopped: a signal to the pid reaches whichever one it is. Where the table contradicts
            // itself, the process belongs to a bundle, or to a coalition, only when every listing
            // puts it there.
            for other in holder.others + holder.unplaced {
                let otherPath = other.executablePath.flatMap(Path.init)
                excluded = excluded || excludes(other, otherPath)
                owned = owned && owns(other)
                system = system || isSystemProgram(otherPath)
                liftable = liftable && (otherPath.map(Compiled.systemRoot.holds) ?? true)
                if FreezeScope.coalition(of: other) != coalition { coalition = nil }
            }
            if holder.others.contains(where: { $0.executablePath.flatMap(Path.init).flatMap(ownApp)?.app != app }) {
                app = nil
            }
            return Fact(entry: entry, path: path, excluded: excluded, contradictory: holder.contradictory, owned: owned,
                        startKnown: entry.startTime.isFinite, system: system, liftable: liftable, app: app, coalition: coalition)
        }

        func excludes(_ entry: ProcessEntry, _ path: Path?) -> Bool {
            excludedNames.contains(FreezeScope.kernelName(entry.name))
                || path.map { path in excludedPaths.contains { $0.holds(path) } } == true
                || FreezeScope.coalition(of: entry).map(excludedCoalitions.contains) == true
        }

        /// The user's, above pid 1.
        func owns(_ entry: ProcessEntry) -> Bool {
            entry.pid > 1 && entry.uid != 0 && entry.uid == consoleUID
        }

        /// Under the system's directories, and not the main program of an Apple app as the helper
        /// resolved it.
        func isSystemProgram(_ path: Path?) -> Bool {
            guard let path = path, Compiled.system.contains(where: { $0.holds(path) }) else { return false }
            return ownApp(path)?.apple != true
        }

        /// The app whose program this is: its resolved executable, or the innermost bundle holding it.
        func ownApp(_ path: Path) -> Bundle? {
            executables[path] ?? bundles.first { $0.path.holdsInContents(path) }
        }
    }

    /// The processes of `table` to stop under `rules`. `chosen` holds what an earlier plan chose
    /// (by pid and start time): such a process stays its app's while it may be stopped at all, and
    /// what it starts counts as started by that app.
    static func select(_ table: [ProcessEntry], rules: FreezeRules, chosen: [ProcKey: BundleID]) -> FreezePlan {
        let compiled = Compiled(rules)
        var facts: [Int32: Fact] = [:]
        for (pid, holder) in holders(table) { facts[pid] = compiled.fact(holder) }
        // The coalitions of the protected apps' main processes. Two apps in one coalition (one
        // started the other without launchd) cannot both have it: the first by identifier does,
        // whatever the order of the table.
        var coalitions: [UInt64: BundleID] = [:]
        for fact in facts.values where fact.givesCoalition {
            guard let coalition = fact.coalition, let app = fact.app else { continue }
            if let have = coalitions[coalition], have <= app { continue }
            coalitions[coalition] = app
        }
        for (pid, fact) in facts {
            guard let coalition = fact.coalition, let app = coalitions[coalition] else { continue }
            facts[pid]?.member = app
        }
        let inherited = inheritance(facts, foreign: compiled.foreign, chosen: chosen)
        var records: [FrozenRecord] = []
        for (pid, fact) in facts {
            // Its own bundle first, then the coalition it works in (unless that is only through an
            // excluded process), then an earlier plan's choice, then what its parents pass down
            // (when the table agrees on who its parent is).
            let above = fact.contradictory ? Inheritance() : inherited[pid] ?? Inheritance()
            let member = above.blocked ? nil : fact.member
            guard fact.mayStop(asMember: member != nil) else { continue }
            guard let app = fact.app ?? member ?? chosen[fact.entry.key] ?? (fact.path == nil ? above.any : above.foreign) else { continue }
            records.append(FrozenRecord(pid: pid, startTime: fact.entry.startTime, bundleID: app))
        }
        return FreezePlan(records: records, rules: rules)
    }

    /// What its parents pass down to a process: the nearest app above it, which takes a child
    /// whose executable is not known, and the nearest app above it that takes programs from
    /// elsewhere, which takes a child whose executable is known; and whether an excluded process is
    /// above it, which keeps it out of its coalition's app. Nothing passes an excluded process;
    /// ancestors that may not be stopped themselves (a root login, the system's shell, an app under
    /// /System) still pass their app on.
    struct Inheritance {
        var any: BundleID?
        var foreign: BundleID?
        var blocked = false
    }

    static func inheritance(_ facts: [Int32: Fact], foreign: Set<BundleID>, chosen: [ProcKey: BundleID]) -> [Int32: Inheritance] {
        /// The app a process passes on as its own: none through an excluded process, and its
        /// coalition's app only when no excluded process is above it.
        func app(of fact: Fact, blocked: Bool) -> BundleID? {
            guard !fact.excluded else { return nil }
            return fact.app ?? (blocked ? nil : fact.member) ?? chosen[fact.entry.key]
        }
        /// What a process passes to its children, given what it got from its parents. A process
        /// the table contradicts itself about has no parent that can be told: it passes on its own
        /// app only.
        func passes(_ fact: Fact, _ got: Inheritance) -> Inheritance {
            guard !fact.excluded else { return Inheritance(blocked: true) }
            let got = fact.contradictory ? Inheritance() : got
            let app = app(of: fact, blocked: got.blocked)
            return Inheritance(any: app ?? got.any, foreign: app.flatMap { foreign.contains($0) ? $0 : nil } ?? got.foreign,
                               blocked: got.blocked)
        }
        var inherited: [Int32: Inheritance] = [:]
        var children: [Int32: [Int32]] = [:]
        var queue: [Int32] = []
        for (pid, fact) in facts {
            // The kernel's own process is its own parent: like a process whose parent is not in
            // the table, it has nothing above it.
            if fact.entry.ppid != pid, facts[fact.entry.ppid] != nil {
                children[fact.entry.ppid, default: []].append(pid)
            } else {
                inherited[pid] = Inheritance()
                queue.append(pid)
            }
        }
        // Down from the queued processes to everything below them, each process once: a process
        // nested thousands deep (a runaway script in a protected terminal) costs no more than any other.
        func descend() {
            var next = 0
            while next < queue.count {
                let pid = queue[next]
                next += 1
                let passed = passes(facts[pid]!, inherited[pid]!)
                for child in children[pid] ?? [] where inherited[child] == nil {
                    inherited[child] = passed
                    queue.append(child)
                }
            }
            queue.removeAll(keepingCapacity: true)
        }
        descend()
        // What is left lies on or below a loop of parents, which a table read while pids were
        // reused can hold (one stale parent can close a loop through a whole chain). Each loop is
        // found once, by going up until a process comes round again. On the loop, each process gets
        // what the ones above it pass, nearest first, going round no further than to itself; what
        // hangs below the loop is then descended to as above. Each process is still looked at a
        // bounded number of times, however long the loop or deep the chain below it.
        func settle(_ loop: [Int32]) {
            // loop[k]'s parent is loop[k + 1], the last one's is loop[0]. Going round twice from the
            // end: the nearest position at or after each one past which nothing above passes (an
            // excluded process, or one the table contradicts itself about); whether an excluded
            // process is above each one (the nearest such end, reached before the loop comes back
            // round, is excluded; a process the table contradicts itself about has nothing above
            // it that can be told); the app each one passes on as its own, which may be its
            // coalition's only when nothing excluded is above it; and from those, the nearest
            // position that ends a search for any app, and for an app that takes programs from
            // elsewhere.
            let count = loop.count
            var nearestEnd = [Int](repeating: 2 * count, count: 2 * count + 1)
            for position in stride(from: 2 * count - 1, through: 0, by: -1) {
                let fact = facts[loop[position % count]]!
                nearestEnd[position] = fact.excluded || fact.contradictory ? position : nearestEnd[position + 1]
            }
            let blockedAt: [Bool] = (0..<count).map { index in
                guard !facts[loop[index]]!.contradictory else { return false }
                let end = nearestEnd[index + 1]
                return end < index + count && facts[loop[end % count]]!.excluded
            }
            let appAt: [BundleID?] = (0..<count).map { app(of: facts[loop[$0]]!, blocked: blockedAt[$0]) }
            var nearestAny = [Int](repeating: 2 * count, count: 2 * count + 1)
            var nearestForeign = nearestAny
            for position in stride(from: 2 * count - 1, through: 0, by: -1) {
                let fact = facts[loop[position % count]]!
                let app = appAt[position % count]
                let ends = fact.excluded || fact.contradictory
                nearestAny[position] = ends || app != nil ? position : nearestAny[position + 1]
                nearestForeign[position] = ends || app.map(foreign.contains) == true ? position : nearestForeign[position + 1]
            }
            for (index, pid) in loop.enumerated() {
                // Above it on the loop are the positions after it, up to where the loop comes back.
                func appAbove(at position: Int) -> BundleID? {
                    position < index + count ? appAt[position % count] : nil
                }
                inherited[pid] = Inheritance(any: appAbove(at: nearestAny[index + 1]),
                                             foreign: appAbove(at: nearestForeign[index + 1]).flatMap { foreign.contains($0) ? $0 : nil },
                                             blocked: blockedAt[index])
                queue.append(pid)
            }
        }
        for (start, _) in facts where inherited[start] == nil {
            var path: [Int32] = []
            var seen: [Int32: Int] = [:]
            var pid = start
            while seen[pid] == nil, inherited[pid] == nil, let fact = facts[pid] {
                seen[pid] = path.count
                path.append(pid)
                pid = fact.entry.ppid
            }
            if let first = seen[pid] {
                settle(Array(path[first...]))
            } else if inherited[pid] != nil {
                queue.append(pid)
            }
            descend()
        }
        return inherited
    }

    // MARK: Paths

    /// A path reduced to what names a file on a Mac: absolute, without empty or "." components,
    /// with ".." resolved and every component in lower case. `nil` for a path that is not absolute:
    /// it names nothing without a working directory.
    struct Path: Hashable, Sendable {
        let components: [String]

        init?(_ text: String) {
            guard text.hasPrefix("/") else { return nil }
            var components: [String] = []
            for part in text.split(separator: "/") {
                switch part {
                case ".": continue
                case "..": if !components.isEmpty { components.removeLast() }
                default: components.append(part.lowercased())
                }
            }
            self.components = components
        }

        /// `other` is this path or lies below it.
        func holds(_ other: Path) -> Bool {
            other.components.starts(with: components)
        }

        /// `other` lies under this bundle's Contents, below the directory itself.
        func holdsInContents(_ other: Path) -> Bool {
            other.components.count >= components.count + 2 && other.components.starts(with: components + ["contents"])
        }
    }
}

// What the standard library prints for these values is a count or a pid, never a bundle id, a
// path or a program's name: a protected app's name in a log line would give the list away.

extension ProcessEntry: CustomStringConvertible, CustomReflectable {
    public var description: String { "process \(pid)" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension ProtectedApp: CustomStringConvertible, CustomReflectable {
    public var description: String { "a protected app" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension FreezeRules: CustomStringConvertible, CustomReflectable {
    public var description: String { "freeze rules for \(apps.count) apps" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension FrozenRecord: CustomStringConvertible, CustomReflectable {
    public var description: String { "frozen process \(pid)" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension FreezePlan: CustomStringConvertible, CustomReflectable {
    public var description: String { "freeze plan: \(targets.count) processes of \(byApp.count) apps" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

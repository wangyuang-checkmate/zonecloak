import Foundation

// The agent's small probes and judgements (0.3.0, spec v2 §1, §2.5, §4), each the decision only:
// the macOS layer asks the system and hands the answers in.

// MARK: - DNS: is the client answering in fake-IP mode?

/// Whether the names this Mac resolves are answered by the VPN client in its fake-IP mode (spec
/// v2 §2.5, review: dns-mode-unchecked). The helper can see who listens for DNS on this Mac, not
/// where that program sends the lookups. A fresh random name under a random top-level label (none
/// that exists: it never resolves on the internet, and only the root servers would be asked) is
/// asked of the DNS servers themselves, only those on this Mac or reached through the tunnel
/// (`word`): a client in fake-IP mode answers it at once with an
/// address of its fake range and sends nothing anywhere; a client that resolves for real sends it
/// to a server, which knows no such name. Not `.example` or any other special-use name: the
/// "private" lists many clients keep out of fake-IP hold those, and such a client answers them for
/// real although every other name gets a fake address (field review VC-5). One random name per
/// probe, so that no cache answers for the client.
public enum DNSProbe {
    /// What the lookup gave.
    public enum Outcome: Equatable, Sendable {
        /// IPv4 addresses, in the numeric form.
        case addresses([String])
        /// The resolver answered that the name does not exist.
        case notFound
        /// The lookup did not complete: no network, a timeout, a resolver that did not answer.
        case failed
    }

    /// Random bytes a probe needs: eight for the first label, four for the second, ten for the
    /// top-level label.
    public static let randomBytes = 22

    /// "<16 hex>.<8 hex>.<10 letters>": nothing in it names ZoneCloak or this Mac, and the last
    /// label is no top-level domain that exists (ten random letters). `nil` without enough random
    /// bytes.
    public static func name(random: [UInt8]) -> String? {
        guard random.count >= randomBytes else { return nil }
        func hex(_ bytes: ArraySlice<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
        let top = String(String.UnicodeScalarView(random[12..<22].map { Unicode.Scalar(UInt8(97) + $0 % 26) }))
        return hex(random[0..<8]) + "." + hex(random[8..<12]) + "." + top
    }

    /// `true` when an answer lies in 198.18.0.0/15, the fake range of the Clash cores (and the
    /// default of sing-box); `false` when the lookup completed otherwise (real addresses, or no
    /// such name: it went to a server that resolves for real); `nil` when it did not complete.
    public static func fakeIP(_ outcome: Outcome) -> Bool? {
        switch outcome {
        case .addresses(let list):
            guard !list.isEmpty else { return false }
            return list.contains(where: isFakeIP)
        case .notFound:
            return false
        case .failed:
            return nil
        }
    }

    /// An IPv4 address in 198.18.0.0/15.
    public static func isFakeIP(_ text: String) -> Bool {
        guard let address = IPAddress(text), address.family == .ipv4 else { return false }
        return address.bytes[0] == 198 && address.bytes[1] & 0xFE == 18
    }

    // MARK: Which DNS a probe speaks of

    /// What one probe gave: its word, and which DNS it is a word on. A word says nothing about any
    /// other DNS than the one that gave it (review LOCK-1): the helper takes it only while the
    /// system's DNS servers are the ones it was probed under (`HelperLoop.probedFakeIP`).
    public struct Reading: Equatable, Sendable, CustomStringConvertible {
        /// `DNSProbe.fakeIP` of the lookup; `nil` when it did not complete, or when the DNS servers
        /// changed while it ran.
        public var fakeIP: Bool?
        /// `DNSProbe.digest` of the system's DNS servers as they were before the lookup and still
        /// were after it; `nil` without a word.
        public var servers: String?

        public init(fakeIP: Bool?, servers: String?) {
            self.fakeIP = fakeIP
            self.servers = fakeIP == nil ? nil : servers
        }

        /// No word: the lookup did not complete, or was given up.
        public static let unknown = Reading(fakeIP: nil, servers: nil)

        public var description: String {
            "dns probe (" + (fakeIP.map { $0 ? "fake-IP" : "not fake-IP" } ?? "unknown") + ")"
        }
    }

    /// A probe's reading, from the lookup's outcome and the system's DNS servers
    /// (State:/Network/Global/DNS, ServerAddresses) read right before the lookup and right after
    /// it. Servers that changed in between leave no word: the answer may be either DNS's.
    public static func reading(_ outcome: Outcome, serversBefore: [String], serversAfter: [String]) -> Reading {
        reading(word: fakeIP(outcome), serversBefore: serversBefore, serversAfter: serversAfter)
    }

    /// The same from a probe's word (`word(servers:routeIsTunnel:ask:)`).
    public static func reading(word: Bool?, serversBefore: [String], serversAfter: [String]) -> Reading {
        guard serversBefore == serversAfter else { return .unknown }
        return Reading(fakeIP: word, servers: digest(servers: serversBefore))
    }

    /// The probe's word under these DNS servers. Nothing is ever looked up through the system
    /// resolver: it sends the name wherever the system's DNS goes, and a name of this shape seen
    /// by the network's DNS outside the VPN tells it that the Mac runs ZoneCloak, exactly while it
    /// is not protected (U15.1 D).
    ///
    /// - DNS servers on this Mac (loopback addresses) are asked themselves (`ask`, one question
    ///   each, `DNSWire`): the system resolver answers from the servers of before for a moment after
    ///   a change, and a word it gave then would be taken for one on the new server (measured in
    ///   z3: the apps ran for a minute on a server that answers for real). Every one of them has to
    ///   give a fake address. Servers beside them are not asked.
    /// - With none on this Mac, the servers are asked themselves only when the route to every one
    ///   of them goes into a tunnel (`routeIsTunnel`, looked at for all of them first and again
    ///   right before each question); otherwise there is no probe and no word (`nil`).
    ///
    /// The lock goes by the word only where a server on this Mac answers (`LockPolicy.reasons`:
    /// `resolverIsTheClient` needs a `.local` DNS path, and the helper's `.local` is the same
    /// loopback test). Every other word only tells the window whether the client's DNS is in
    /// fake-IP mode and picks one of two advices (`ProtectionSnapshot`: `.enableFakeIP` or
    /// `.routeDNSThroughVPN`); no word there freezes nothing and thaws nothing.
    public static func word(servers: [String], routeIsTunnel: (String) -> Bool, ask: (String) -> Outcome) -> Bool? {
        let local = DNSWire.loopbackServers(servers)
        if !local.isEmpty { return DNSWire.fakeIP(perServer: local.map { fakeIP(ask($0)) }) }
        var seen: Set<String> = []
        let remote = servers.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        guard !remote.isEmpty, remote.allSatisfy(routeIsTunnel) else { return nil }
        var words: [Bool?] = []
        for server in remote {
            // The route can change while the probe runs: never send once it leaves the tunnel.
            guard routeIsTunnel(server) else { return nil }
            words.append(fakeIP(ask(server)))
        }
        return DNSWire.fakeIP(perServer: words)
    }

    /// The system's DNS servers as agent and helper compare them: a SHA-256 over the list in the
    /// system's order (the order is the order they are asked in). A digest and not the list: all
    /// the helper needs is to tell "the same servers as I read" from "others", and the addresses of
    /// the network's DNS servers name the network the Mac is on, which no message between agent and
    /// helper carries. Never printed.
    public static func digest(servers: [String]) -> String {
        var bytes = Array("dns\u{0}\(servers.count)".utf8)
        for server in servers { bytes += [0] + Array(server.utf8) }
        return SHA256.hex(bytes)
    }

    /// The form `digest(servers:)` has: 64 lowercase hexadecimal digits.
    public static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }
}

// MARK: - Apps that keep the zone they started with

/// A runtime that reads the zone once, when the app starts, and keeps it: the main process of an
/// Electron app (Node), a JVM, a Go program (spec v2 §1, review: electron-misread-no-relaunch-policy).
/// After a change of the system zone such an app shows the old zone until it is restarted.
public enum ZonePinningRuntime: String, CaseIterable, Codable, Sendable {
    case electron
    case java
    case go

    /// What the bundle shows of its runtime: the names in Contents/Frameworks, the names in
    /// Contents (a bundled JVM lives in Contents/PlugIns/*.jdk or Contents/runtime; Java apps keep
    /// their jars in Contents/Java), the names in Contents/PlugIns, and the first bytes of the main
    /// executable: a Go program's Mach-O header names its section "__go_buildinfo" among the load
    /// commands (the first few kilobytes, of each slice of a universal binary), and the build
    /// information itself begins with the magic "\u{FF} Go buildinf:".
    public static func detect(frameworks: [String], contents: [String], plugIns: [String], executableHead: Data?) -> ZonePinningRuntime? {
        if frameworks.contains(where: { $0.caseInsensitiveCompare("Electron Framework.framework") == .orderedSame }) { return .electron }
        if contents.contains(where: { ["java", "runtime"].contains($0.lowercased()) })
            || plugIns.contains(where: { $0.lowercased().hasSuffix(".jdk") || $0.lowercased().hasSuffix(".jre") })
            || frameworks.contains(where: { $0.lowercased().hasPrefix("javavm") }) { return .java }
        if let head = executableHead, isGoBinary(head) { return .go }
        return nil
    }

    static let goMagic: [UInt8] = [0xFF] + Array(" Go buildinf:".utf8)
    static let goSection: [UInt8] = Array("__go_buildinfo".utf8)

    /// Whether the bytes hold Go's build-information section name or its magic.
    public static func isGoBinary(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        return contains(bytes, goSection) || contains(bytes, goMagic)
    }

    private static func contains(_ bytes: [UInt8], _ pattern: [UInt8]) -> Bool {
        guard !pattern.isEmpty, bytes.count >= pattern.count else { return false }
        for start in 0...(bytes.count - pattern.count) where bytes[start] == pattern[0] {
            if bytes[start..<(start + pattern.count)].elementsEqual(pattern) { return true }
        }
        return false
    }
}

/// One running instance of a protected app, as the macOS layer reads it.
public struct RunningInstance: Equatable, Sendable, CustomStringConvertible {
    public var bundleID: BundleID
    public var pid: Int32
    /// Seconds since 1970, from the kernel.
    public var startTime: Timestamp
    /// Its environment holds TZ or __XPC_TZ: 0.2.x started it with a zone of its own, which it keeps
    /// whatever the system zone does. `nil` when the environment could not be read.
    public var hasZoneVariable: Bool?
    /// The runtime of the bundle, when it is one that keeps the zone it started with.
    public var runtime: ZonePinningRuntime?

    public init(bundleID: BundleID, pid: Int32, startTime: Timestamp, hasZoneVariable: Bool?, runtime: ZonePinningRuntime?) {
        self.bundleID = bundleID
        self.pid = pid
        self.startTime = startTime
        self.hasZoneVariable = hasZoneVariable
        self.runtime = runtime
    }

    public var description: String { "instance \(pid)" }
}

/// Which protected apps should be restarted to show the zone the system has now
/// (`ProtectionSnapshot.appsToRestart`). An app is listed while one of its instances
/// - carries a zone variable 0.2.x gave it: it keeps that zone whatever happens (review:
///   selftest-and-first-switch-visible);
/// - was running when the helper first set a zone, which it saw change (spec v2 §1: "first switch
///   and uninstall restore are visible to apps running at that moment"; a restart recommended);
/// - started before the latest change of the system zone and runs on a runtime that keeps the
///   zone it started with.
/// A restart ends each of these: the new instance starts after the change, without the variable.
public enum RestartNeeds {
    public static func apps(_ instances: [RunningInstance], protected: [ProtectedApp], zoneChangedAt: Timestamp?,
                            firstSwitchAt: Timestamp?) -> [BundleID] {
        let wanted = Set(protected.map { $0.bundleID.lowercased() })
        var found: Set<BundleID> = []
        for instance in instances where wanted.contains(instance.bundleID.lowercased()) && instance.pid > 1 && instance.startTime.isFinite {
            if instance.hasZoneVariable == true {
                found.insert(instance.bundleID)
            } else if let first = firstSwitchAt, first.isFinite, instance.startTime < first {
                found.insert(instance.bundleID)
            } else if let changed = zoneChangedAt, changed.isFinite, instance.startTime < changed, instance.runtime != nil {
                found.insert(instance.bundleID)
            }
        }
        return found.sorted()
    }

    /// The name of a zone variable in an environment as `ProcArgs` reads it: TZ, and __XPC_TZ which
    /// XPC services inherit.
    public static func holdsZoneVariable(_ environment: [String: String]) -> Bool {
        environment["TZ"] != nil || environment["__XPC_TZ"] != nil
    }
}

// MARK: - The agent's own freeze, while the helper is silent

/// What the agent stops itself while the helper does not answer (spec v2 §4, review: escape-paths):
/// the same rules as the helper's (`FreezeScope`), with what the agent sees of its own user's
/// processes, and only those: the user the rules name is the agent's own. Each pass plans again on
/// a fresh table, so that a protected app opened meanwhile, or let go on by another program, is
/// stopped too; the records are written before the signals are sent, so that a thaw continues
/// exactly the processes stopped, recognised by pid and start time.
///
/// A process table that could not be read is no table (review RT-1): a pass without one plans
/// nothing and drops no record, and the thaw needs none at all. It looks at each recorded pid at the
/// moment of its SIGCONT, as the helper does (`ProcessTable.signal`), and forgets a record only once
/// it is handled; one whose pid could not be looked at stays, on disk, for the next run. An empty
/// table read as "every process is gone" would otherwise forget every record and leave the apps the
/// agent stopped stopped for good.
public struct AgentFreezer: Equatable, Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public private(set) var records: [FrozenRecord] = []

    public init(records: [FrozenRecord] = []) {
        self.records = records
    }

    /// The rules for the agent's user: never the agent itself, the helper, the VPN clients (their
    /// bundles, their cores by name, and the coalitions of their main processes).
    public static func rules(apps: [ProtectedApp], ownUID: UInt32, ownBundle: String?, helperBinary: String,
                             clientBundles: [String], clientCoalitions: Set<UInt64>) -> FreezeRules {
        FreezeRules(apps: apps, consoleUID: ownUID,
                    excludedPathPrefixes: [ownBundle, helperBinary].compactMap { $0 } + clientBundles,
                    excludedNames: FreezeScope.clientCoreNames, excludedCoalitions: clientCoalitions)
    }

    /// One pass: the records to keep (save them before signalling) and the pids to stop now (those
    /// of the plan that the table does not show stopped). `nil`, with the records as they were, for
    /// a table that lists no process at all: the kernel's list always holds launchd and the agent
    /// itself, and an empty one would drop the record of every process stopped.
    public mutating func pass(_ table: [ProcessEntry], stopped: Set<Int32>, rules: FreezeRules) -> [Int32]? {
        guard !table.isEmpty else { return nil }
        let plan = FreezeScope.replan(FreezePlan(records: records, rules: rules), after: table)
        records = plan.records
        return plan.targets.filter { !stopped.contains($0) }
    }

    /// The thaw, with no table: `continueOne` takes each record to its process (the host's look at
    /// the pid and its SIGCONT, at one moment: `AgentFreezer.continueRecord`). A record it handled
    /// is dropped; one it could not look at is kept, for the next run. Save after it, never before:
    /// a record leaves the disk only after its signal. How many processes went on, and how many
    /// records are kept.
    public mutating func thaw(_ continueOne: (FrozenRecord) -> ThawResult) -> (continued: Int, kept: Int) {
        var continued: Set<Int32> = []
        var kept: [FrozenRecord] = []
        for record in records {
            // A file that lists a pid twice: the process it names went on with the first.
            if continued.contains(record.pid) { continue }
            switch continueOne(record) {
            case .continued: continued.insert(record.pid)
            case .notThere: break
            case .unreadable: kept.append(record)
            }
        }
        records = kept
        return (continued.count, kept.count)
    }

    /// The helper took over: the records are dropped and nothing is continued.
    public mutating func release() {
        records = []
    }

    public var description: String { "agent freezer: \(records.count) processes" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

extension AgentFreezer {
    /// What the agent can learn about one pid at the moment of a thaw's signal (`proc_pidinfo`
    /// PROC_PIDTBSDINFO). The kernel answers that call about the caller's own user's processes only,
    /// and, without an argument, not about a process that exited and is not reaped yet.
    public enum Look: Equatable, Sendable {
        /// A process holds the pid: when it started, and the user it runs as (the effective one, as
        /// the process table gives it).
        case running(start: Timestamp, uid: UInt32)
        /// No process holds it (ESRCH): the one stopped exited; a zombie needs no SIGCONT.
        case gone
        /// No answer: a failure that says nothing about the pid's process.
        case unreadable

        /// A look that failed, by its `errno`. "No such process" and a refusal both tell that
        /// nothing the agent stopped holds the pid: the kernel refuses (EPERM) to tell a user about
        /// another user's process only, and a process the agent stopped runs as the agent's user
        /// and cannot change its user while stopped, as the helper's rule has it ("runs as another
        /// user: not ours"). Kept, such a record would be tried at every run for as long as the
        /// other process lives.
        public static func failed(errno: Int32) -> Look {
            errno == ESRCH || errno == EPERM ? .gone : .unreadable
        }
    }

    /// What became of one record at a thaw.
    public enum ThawResult: Equatable, Sendable {
        /// SIGCONT went to the process the agent stopped.
        case continued
        /// Nothing of it is left to continue: no process holds the pid, another one does (another
        /// start time), it runs as another user now, the kernel will not let the agent signal it (so
        /// the agent never stopped it), or the record names a pid no signal may reach.
        case notThere
        /// Its pid could not be looked at, or the signal failed for another reason: the record is
        /// kept, and tried again at the next thaw (the agent's next run, at the latest).
        case unreadable
    }

    /// SIGCONT to the process a record names, as the helper's `ProcessTable.signal` does: judged on
    /// what the kernel says about the pid at that moment (`look`), never on a table, and sent
    /// (`send`: `nil` when the kernel took it, else its `errno`) only while the pid holds the
    /// recorded start time and runs as the agent's own user (`FreezeSignal`). A process cannot change
    /// its user while it is stopped, so one that runs as someone else now is not one the agent holds
    /// stopped; nor is another process that took over the pid, which must never be continued.
    public static func continueRecord(_ record: FrozenRecord, ownUID: UInt32, look: (Int32) -> Look,
                                      send: (Int32) -> Int32?) -> ThawResult {
        // Launchd or below (kill reads 0 and negative pids as groups, -1 as every process), a start
        // time that is no number, root as the user: nothing is asked, nothing is sent, and a record
        // that no signal could ever reach is not kept.
        guard record.pid > 1, record.startTime.isFinite, ownUID != 0 else { return .notThere }
        switch look(record.pid) {
        case .gone:
            return .notThere
        case .unreadable:
            return .unreadable
        case .running(let start, let uid):
            guard FreezeSignal.mayReach(pid: record.pid, recordedStart: record.startTime, start: start, uid: uid, owner: ownUID) else {
                return .notThere
            }
            guard let refused = send(record.pid) else { return .continued }
            // It exited between the look and the signal (ESRCH). Or the kernel will not let the agent
            // signal it (EPERM): SIGCONT is the signal it lets through more easily than any other,
            // never less, and a stopped process cannot change whom it runs as, so the SIGSTOP from
            // the same agent was refused too, and the agent does not hold this process stopped.
            // Kept, such a record would be tried, and reported as held, at every run for as long as
            // the process lives. Any other failure leaves it not known.
            return refused == ESRCH || refused == EPERM ? .notThere : .unreadable
        }
    }

    /// What one try at the kernel's process list (sysctl KERN_PROC_ALL) gave.
    public enum ListAttempt<Entry> {
        case listed([Entry])
        /// More processes appeared between the size and the list than the room left for them
        /// (ENOMEM, a burst of forks): worth another try with more room.
        case grew
        /// Any other failure: no list this time.
        case failed
    }

    /// How many tries the list gets.
    public static let listAttempts = 3

    /// The room for a try, in entries: the kernel's estimate and more, more at each try (as the
    /// helper's `ProcessTable.list`).
    public static func listRoom(estimate: Int, attempt: Int) -> Int {
        max(0, estimate) + (64 << min(max(0, attempt), 8)) * 4
    }

    /// The process list, as the helper reads it (review HS-4, HR-4, RT-1): another try with more room
    /// when the list grew past the room, up to `listAttempts`; `nil` when no try gave a list, or the
    /// list holds no process at all. Never an empty list: the own freeze would read it as "every
    /// process stopped is gone".
    public static func list<Entry>(_ attempt: (Int) -> ListAttempt<Entry>) -> [Entry]? {
        for index in 0..<listAttempts {
            switch attempt(index) {
            case .listed(let entries): return entries.isEmpty ? nil : entries
            case .grew: continue
            case .failed: return nil
            }
        }
        return nil
    }

    /// `sysctl(3)` as Swift imports it: the name and its length, the buffer for the old value and
    /// its size in bytes (in: the room; out: what was written), no new value. 0, or -1 with `errno`.
    public typealias Sysctl = (_ name: UnsafeMutablePointer<Int32>?, _ nameLength: UInt32, _ old: UnsafeMutableRawPointer?,
                               _ oldSize: UnsafeMutablePointer<Int>?, _ new: UnsafeMutableRawPointer?, _ newSize: Int) -> Int32

    /// The kernel's process list (`name`: CTL_KERN, KERN_PROC, KERN_PROC_ALL) read through `sysctl`,
    /// as entries of the layout of `filler` (kinfo_proc; a plain C struct). The one place the list is
    /// read: the macOS layer hands in Darwin's `sysctl`, the tests a stand-in, so what is tested is
    /// what ships (review BRANCH-RUNTIME-3). Each try asks for the size, makes room for that and
    /// more (`listRoom`), and asks for the list; a list that does not fit comes back cut short with
    /// ENOMEM and is never used: the next try has more room (`list`). `nil` when no try gave a list,
    /// or the list holds no process.
    public static func readList<Entry>(name: [Int32], filler: Entry, sysctl: Sysctl) -> [Entry]? {
        var name = name
        let entrySize = MemoryLayout<Entry>.stride
        guard entrySize > 0, !name.isEmpty else { return nil }
        return list { (attempt: Int) -> ListAttempt<Entry> in
            var size = 0
            guard sysctl(&name, UInt32(name.count), nil, &size, nil, 0) == 0, size > 0 else { return .failed }
            let room = listRoom(estimate: size / entrySize, attempt: attempt)
            var entries = [Entry](repeating: filler, count: room)
            size = room * entrySize
            let status = entries.withUnsafeMutableBytes { sysctl(&name, UInt32(name.count), $0.baseAddress, &size, nil, 0) }
            // Read `errno` before anything else can set it.
            guard status == 0 else { return errno == ENOMEM ? .grew : .failed }
            return .listed(Array(entries.prefix(min(room, max(0, size) / entrySize))))
        }
    }
}

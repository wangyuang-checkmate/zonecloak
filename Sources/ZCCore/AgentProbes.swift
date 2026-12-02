import Foundation

// The agent's small probes and judgements (0.3.0, spec v2 §1, §2.5, §4), each the decision only:
// the macOS layer asks the system and hands the answers in.

// MARK: - DNS: is the client answering in fake-IP mode?

/// Whether the names this Mac resolves are answered by the VPN client in its fake-IP mode (spec
/// v2 §2.5, review: dns-mode-unchecked). The helper can see who listens for DNS on this Mac, not
/// where that program sends the lookups. A fresh random name under a random top-level label (none
/// that exists: it never resolves on the internet, and only the root servers would be asked) is
/// looked up through the system resolver: a client in fake-IP mode answers it at once with an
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
    /// of the plan that the table does not show stopped).
    public mutating func pass(_ table: [ProcessEntry], stopped: Set<Int32>, rules: FreezeRules) -> [Int32] {
        let plan = FreezeScope.replan(FreezePlan(records: records, rules: rules), after: table)
        records = plan.records
        return plan.targets.filter { !stopped.contains($0) }
    }

    /// The pids to continue (by pid and start time); the records are dropped.
    public mutating func thaw(_ table: [ProcessEntry]) -> [Int32] {
        defer { records = [] }
        return FreezeScope.thawTargets(records, in: table)
    }

    /// The helper took over: the records are dropped and nothing is continued.
    public mutating func release() {
        records = []
    }

    public var description: String { "agent freezer: \(records.count) processes" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

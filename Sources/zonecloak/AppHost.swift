import AppKit
import ZCCore
import ZCMac

/// What the agent asks of macOS (`AgentHost`): the helper, the client, the exit's requests, the
/// probes, the own freeze, the preferences of its own fixes, restarts, the window and the end of
/// the process. Called on the main thread; every completion comes back on it. What blocks (a read
/// of the client, the process table's bundles) runs on a queue of its own.
final class AppHost: AgentHost {
    private let helper = HelperClient()
    private let reader = ClientReader()
    private let transport = ExitTransport()
    /// Reads of the client, one at a time (the reader keeps what the last discovery found).
    private let clientQueue = DispatchQueue(label: "dev.lumen.agent.client")
    private let fileLog: FileLog
    private var wakeTimer: Timer?

    var onWake: (() -> Void)?
    var onShowMenu: ((Double) -> Void)?
    var onTerminate: (() -> Void)?
    var onShowWindow: ((WindowRequest, @escaping (String) -> Void) -> Void)?
    var onWindowText: ((WindowRequest) -> String)?
    var onPressControl: ((String) -> String?)?
    var onWindowIsOpen: (() -> Bool)?
    /// Ends the process for launchd's job (`AgentHost.leaveToJob`); the argument: the job's agent
    /// was asked for its window.
    var onLeaveToJob: ((Bool) -> Void)?
    /// The protected apps as the helper last listed them: what a VPN's split-tunnel list is held
    /// against (`ClientReader.read`).
    var protectedApps: (() -> [ProtectedApp])?

    init(log: FileLog) {
        fileLog = log
    }

    // MARK: Clocks and the log

    func now() -> AgentTime {
        // Awake time: a helper that answered before a sleep has not been silent for the sleep.
        AgentTime(wall: Date().timeIntervalSince1970, mono: ProcessInfo.processInfo.systemUptime)
    }

    func scheduleWake(atMono: Double) {
        wakeTimer?.invalidate()
        let timer = Timer(timeInterval: max(0.05, atMono - now().mono), repeats: false) { [weak self] _ in self?.onWake?() }
        // Common modes, so that it also fires while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        wakeTimer = timer
    }

    func log(_ line: String) { fileLog.write(line) }

    // MARK: The protection loop

    func readClient(full: Bool, completion: @escaping (ClientObservation) -> Void) {
        let reader = self.reader
        let protected = protectedApps?() ?? []
        clientQueue.async {
            let observation = reader.read(full: full, protectedApps: protected)
            DispatchQueue.main.async { completion(observation) }
        }
    }

    /// A VPN with its own daemon: its status read again for the exit its daemon stands behind.
    /// Answered once, on the main queue, also with nothing.
    func readDaemonExit(clientID: String, completion: @escaping (IPAddress?) -> Void) {
        let reader = self.reader
        let protected = protectedApps?() ?? []
        clientQueue.async {
            let address = reader.daemonExit(clientID: clientID, protectedApps: protected)
            DispatchQueue.main.async { completion(address) }
        }
    }

    func send(_ request: HelperRequest, completion: @escaping (HelperReply?) -> Void) {
        helper.send(request, completion: completion)
    }

    func sendAdmin(_ request: AdminRequest, completion: @escaping (HelperReply?) -> Void) {
        helper.sendAdmin(request, completion: completion)
    }

    func sendBeforeExit(_ request: HelperRequest, limit: Double) -> Bool {
        helper.sendBeforeExit(request, limit: limit)
    }

    /// The read the connection to the helper makes, and no copy of it (`HelperClient.installation`).
    func helperInstalled() -> HelperInstallation { HelperClient.installation }

    // MARK: launchd's job for the agent

    func readAgentJob(completion: @escaping (AgentJob) -> Void) {
        // Two runs of launchctl: off the main thread, answered on it.
        DispatchQueue.global(qos: .utility).async {
            let job = CommandLineTool.agentJob()
            DispatchQueue.main.async { completion(job) }
        }
    }

    /// On the caller's thread (the main one, within the click of "Restore Background Job").
    func readAgentJobNow() -> AgentJob { CommandLineTool.agentJob() }
    func kickstartAgentJob() -> Bool { CommandLineTool.kickstartAgentJob() }
    func bootstrapAgentJob() -> Bool { CommandLineTool.bootstrapAgentJob() }
    func bootstrapAgentJob(path: String) -> Bool { CommandLineTool.bootstrapAgentJob(path: path) }
    func bootoutAgentJob() -> Bool { CommandLineTool.bootoutAgentJob() }
    var bundlePath: String { Bundle.main.bundlePath }
    var passwdHome: String? { CommandLineTool.passwdHome() }
    /// As this user, never root: the file is the user's own (`AgentJobFileWriter`).
    func writeAgentJobFile(_ contents: Data, homeDirectory: String) -> AgentJobFileWriter.Result {
        AgentJobFileWriter.write(contents, homeDirectory: homeDirectory, uid: getuid())
    }
    func windowIsOpen() -> Bool { onWindowIsOpen?() ?? false }
    func leaveToJob(askedForWindow: Bool) { onLeaveToJob?(askedForWindow) }

    func fetch(_ request: SyncRequest, completion: @escaping (SyncAnswer) -> Void) {
        transport.fetch(request, completion: completion)
    }

    func readClientConnections(completion: @escaping ([ClientConnection], [String: ClientProxy]) -> Void) {
        let reader = self.reader
        clientQueue.async {
            // Nothing comes back when the list cannot be read: the check goes on without it.
            guard let found = reader.connections() else { return }
            DispatchQueue.main.async { completion(found.0, found.1) }
        }
    }

    func probeDNS(completion: @escaping (DNSProbe.Reading) -> Void) { AgentReads.probeDNS(completion: completion) }
    func readLocationServices(completion: @escaping (Bool?) -> Void) { AgentReads.locationServices(completion: completion) }

    // MARK: The own freeze

    var userID: UInt32 { getuid() }
    func ownProcesses() -> (table: [ProcessEntry], stopped: Set<Int32>)? { AgentProcesses.table() }
    func freezeExclusions() -> (ownBundle: String?, clientBundles: [String], clientCoalitions: Set<UInt64>) {
        AgentProcesses.freezeExclusions()
    }
    func stopOwn(_ pids: [Int32]) { AgentProcesses.stop(pids) }
    func continueOwn(_ record: FrozenRecord) -> AgentFreezer.ThawResult { AgentProcesses.continueRecorded(record) }

    // MARK: Fixes, restarts, what 0.2.x left

    func readAgentFixFacts() -> FixFacts { SystemRestoreHost.shared.readAgentFixFacts() }
    func applyAgentFix(_ step: FixStep) -> Bool { SystemRestoreHost.shared.applyAgentFix(step) }
    func read(_ target: OwnedTarget) -> PlistValue? { SystemRestoreHost.shared.read(target) }
    func apply(_ op: ManifestOp) -> Bool { SystemRestoreHost.shared.apply(op) }

    func runningInstances(of apps: [ProtectedApp]) -> [RunningInstance] { AgentProcesses.instances(of: apps) }

    func relaunch(_ apps: [BundleID], completion: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated { AppRelauncher.relaunch(apps, completion: completion) }
    }

    func installedPath(of bundleID: BundleID) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
    }

    func systemZone() -> ZoneID? { SystemFacts.systemZone() }
    var userHome: String { NSHomeDirectory() }

    // MARK: The window, the menu, the process

    func environmentFacts(_ completion: @escaping (EnvironmentFacts) -> Void) {
        // It runs small system tools and asks CoreLocation:
        // off the main thread, answered on it. The agent adds what any app reads of where the Mac
        // is (0.4.4); the helper's reading has none of it.
        DispatchQueue.global(qos: .userInitiated).async {
            let facts = PlaceSignals.add(to: EnvironmentProbe.collect())
            DispatchQueue.main.async { completion(facts) }
        }
    }

    func showWindow(_ request: WindowRequest, completion: @escaping (String) -> Void) {
        guard let show = onShowWindow else { return completion("") }
        show(request, completion)
    }

    func windowText(_ request: WindowRequest) -> String { onWindowText?(request) ?? "" }
    func pressControl(_ id: String) -> String? { onPressControl.map { $0(id) } ?? "there is no window" }
    func testHooksEnabled() -> Bool { TestHooks.enabled() }
    func showMenu(holdSeconds: Double) { onShowMenu?(holdSeconds) }
    func terminate() { onTerminate?() }
}

/// What `restore` needs of macOS, for the agent and for a command line with no agent running: the
/// agent's own fixes in the user's preferences, and what 0.2.x left outside (its login item, the
/// session's zone variables). 0.3.0 writes none of the latter: they are only taken back.
final class SystemRestoreHost: AgentRestoreHost {
    static let shared = SystemRestoreHost()

    func readAgentFixFacts() -> FixFacts { AgentPreferences.facts() }
    func applyAgentFix(_ step: FixStep) -> Bool { AgentPreferences.apply(step) }

    func read(_ target: OwnedTarget) -> PlistValue? {
        switch target {
        case .loginItem: return LoginItem.isRegistered ? .bool(true) : nil
        case .sessionEnv(let name): return SystemFacts.sessionVariable(name).map { .string($0) }
        case .preference: return nil
        }
    }

    func apply(_ op: ManifestOp) -> Bool {
        switch op {
        case .restore(.loginItem, let prior):
            return prior == nil ? LoginItem.unregister() : false
        case .restore(.sessionEnv(let name), let prior):
            if case .string(let value)? = prior { return SystemFacts.setSessionVariable(name, value) }
            return SystemFacts.setSessionVariable(name, nil)
        default:
            // 0.3.0 makes none of 0.2's outside changes.
            return false
        }
    }
}

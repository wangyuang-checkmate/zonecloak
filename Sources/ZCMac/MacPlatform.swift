import AppKit
import ZCCore

/// macOS behind the engine's platform protocol. Main thread only: the one place where another
/// thread calls in (the answer to a launch) hops to the main queue before touching anything.
public final class MacPlatform: EnginePlatform, @unchecked Sendable {
    /// Called when the timer the engine asked for fires.
    public var onWake: (() -> Void)?
    /// Test switch: report every environment as unreadable, as System Integrity Protection does
    /// for restricted targets. Hosted CI runners have that protection switched off.
    public var forceUnreadable = false
    /// The zone the login session's environment holds, when it holds one: every app started
    /// without a zone of its own inherits it. Whoever writes or removes the variable says so here.
    public var sessionZone: ZoneID?
    /// That zone is the tool's own and about to be taken back (the self-check's, or what a run
    /// that died during the self-check left): the engine does not let anything depend on it.
    public var sessionZoneIsTransient = false
    /// Apps the self-check is running an instance of right now: the engine leaves it alone.
    public var underCheck: Set<BundleID> = []

    private let fileLog: FileLog
    private var wakeTimer: Timer?
    /// What is known about a process, by pid, valid while its start time stays the same.
    private var cache: [pid_t: Proc] = [:]
    private var bundleCache: [String: (name: String, version: String)] = [:]
    /// Products of the tool's own launches, kept for a while: the list of running applications
    /// can lag behind the completion of a launch.
    private var recent: [pid_t: (bundleID: BundleID, path: String, until: Timestamp)] = [:]
    private var cachedLoginTime: Timestamp?
    /// Quit requests that are waiting for their app to finish starting, by pid.
    private var deferredQuits: [pid_t: Timer] = [:]

    /// An app is not asked to quit before it has finished launching and is this old. Measured:
    /// Chrome on macOS 15, asked a fraction of a second after it started, never quit and ignored
    /// every later request as well; asked once it was up, it quit as usual.
    static let quitSettle = 2.0
    /// How long a quit request waits for an app to say that it has finished launching.
    static let quitPatience = 8.0
    private let build = SystemFacts.osBuild()
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    static let sessionAgents = ["com.apple.dock", "com.apple.finder", "com.apple.systemuiserver"]

    public init(log: FileLog) {
        fileLog = log
        // Left there by somebody else, or by a run of this tool that did not get to remove it.
        sessionZone = SystemFacts.sessionVariable("TZ")
    }

    // MARK: EnginePlatform

    public func now() -> Timestamp { Date().timeIntervalSince1970 }

    public func snapshot(managed: Set<BundleID>) -> PlatformSnapshot {
        var procs: [Proc] = []
        var names: [BundleID: String] = [:]
        var versions: [BundleID: String] = [:]
        var paths: [BundleID: String] = [:]
        var alive: Set<pid_t> = []

        func note(_ bundleID: BundleID, path: String, name: String?) {
            guard paths[bundleID] == nil, !path.isEmpty else { return }
            let known = bundleFacts(at: path, fallbackName: name)
            paths[bundleID] = path
            names[bundleID] = known.name
            versions[bundleID] = known.version
        }

        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            guard pid > 0, pid != ownPID, let bundleID = app.bundleIdentifier else { continue }
            let regular = app.activationPolicy == .regular
            guard regular || managed.contains(bundleID) else { continue }
            let path = app.bundleURL?.path ?? ""
            guard let found = process(pid: pid, bundleID: bundleID, path: path, regular: regular) else { continue }
            procs.append(found)
            alive.insert(pid)
            note(bundleID, path: path, name: app.localizedName)
        }
        // What the tool itself has just started, if the list above does not show it yet.
        let time = now()
        recent = recent.filter { $0.value.until > time }
        for (pid, entry) in recent where !alive.contains(pid) {
            guard let found = process(pid: pid, bundleID: entry.bundleID, path: entry.path, regular: true) else { continue }
            procs.append(found)
            alive.insert(pid)
            note(entry.bundleID, path: entry.path, name: nil)
        }
        cache = cache.filter { alive.contains($0.key) }

        // Managed apps that are not running still need a path, so that they can be started.
        for bundleID in managed where paths[bundleID] == nil {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                note(bundleID, path: url.path, name: nil)
            }
        }

        if cachedLoginTime == nil { cachedLoginTime = MacPlatform.sessionLoginTime() }
        var snapshot = PlatformSnapshot(systemZone: SystemFacts.systemZone(), procs: procs, sessionZone: sessionZone,
                                        loginTime: cachedLoginTime, osBuild: build, osVersion: SystemFacts.osVersion(),
                                        appVersions: versions, appPaths: paths, appNames: names)
        snapshot.sessionZoneIsTransient = sessionZoneIsTransient
        snapshot.underCheck = underCheck
        return snapshot
    }

    /// When the login session began, as far as its agents tell: the earliest start among the
    /// Dock, the Finder and the menu bar's server. `nil` when none of them is running.
    public static func sessionLoginTime() -> Timestamp? {
        let agents = sessionAgents.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).map(\.processIdentifier)
        }
        return SystemFacts.loginTime(agentPIDs: agents)
    }

    public func terminate(_ key: ProcKey) -> Bool {
        // The pid alone is not the process: make sure it is still the one that was meant.
        guard let facts = ProcProbe.facts(pid: key.pid), abs(facts.start - key.start) < 0.001,
              let app = NSRunningApplication(processIdentifier: key.pid) else { return false }
        let pid = key.pid
        if deferredQuits[pid] != nil { return true }        // it will be asked as soon as it is up
        let name = app.bundleIdentifier ?? "an app"
        if app.isFinishedLaunching, now() - facts.start >= MacPlatform.quitSettle {
            fileLog.write("asking \(name) to quit")
            let sent = app.terminate()
            // The answer to a repeated request when the app is already on its way out.
            if !sent { fileLog.write("the system did not send the request to \(name)") }
            return sent
        }
        fileLog.write("\(name) is still starting; it is asked to quit once it is up")
        let asked = now()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            guard let self = self else {
                timer.invalidate()
                return
            }
            let up = app.isFinishedLaunching && self.now() - facts.start >= MacPlatform.quitSettle
            let gone = app.isTerminated || ProcProbe.isGone(pid: pid)
            guard gone || up || self.now() - asked >= MacPlatform.quitPatience else { return }
            timer.invalidate()
            self.deferredQuits[pid] = nil
            guard !gone else { return }
            self.fileLog.write("asking \(name) to quit (\(up ? "it has finished starting" : "it still has not said that it finished starting"))")
            if !app.terminate() { self.fileLog.write("the system did not send the request to \(name)") }
        }
        RunLoop.main.add(timer, forMode: .common)
        deferredQuits[pid] = timer
        return true
    }

    public func launch(_ request: LaunchRequest, completion: @escaping (LaunchOutcome) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        if !request.environment.isEmpty { configuration.environment = request.environment }
        if !request.arguments.isEmpty { configuration.arguments = request.arguments }
        configuration.hides = request.hidden
        configuration.activates = !request.hidden
        configuration.createsNewApplicationInstance = request.newInstance
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = true

        let bundleID = request.bundleID
        let path = request.bundlePath
        let handler: @Sendable (NSRunningApplication?, Error?) -> Void = { [weak self] running, error in
            let pid = running?.processIdentifier
            let reason = error.map { ($0 as NSError).domain + " \(($0 as NSError).code)" }
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let pid = pid, pid > 0, let facts = ProcProbe.facts(pid: pid) {
                    self.recent[pid] = (bundleID, path, self.now() + 30)
                    completion(LaunchOutcome(key: ProcKey(pid: pid, start: facts.start)))
                } else {
                    completion(LaunchOutcome(key: nil, error: reason ?? "the application did not start"))
                }
            }
        }
        let appURL = URL(fileURLWithPath: path)
        let urls = request.urls.compactMap { URL(string: $0) }
        if urls.isEmpty {
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration, completionHandler: handler)
        } else {
            NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: configuration, completionHandler: handler)
        }
    }

    public func scheduleWake(at time: Timestamp) {
        wakeTimer?.invalidate()
        let timer = Timer(timeInterval: max(0.05, time - now()), repeats: false) { [weak self] _ in
            self?.onWake?()
        }
        // Common modes, so that it also fires while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        wakeTimer = timer
    }

    public func log(_ line: String) {
        fileLog.write(line)
    }

    // MARK: Helpers

    private func process(pid: pid_t, bundleID: BundleID, path: String, regular: Bool) -> Proc? {
        guard let started = ProcProbe.facts(pid: pid)?.start else { return nil }
        if var known = cache[pid], abs(known.key.start - started) < 0.001 {
            known.isRegularApp = regular
            return known
        }
        let fresh = ProcProbe.proc(pid: pid, bundleID: bundleID, bundlePath: path, isRegularApp: regular,
                                   forceUnreadable: forceUnreadable)
        // A process that is still starting has no arguments yet; do not remember that.
        if let fresh = fresh, fresh.extraArgs != nil { cache[pid] = fresh }
        return fresh
    }

    private func bundleFacts(at path: String, fallbackName: String?) -> (name: String, version: String) {
        if let known = bundleCache[path] { return known }
        let info = Bundle(path: path)?.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? (info?["CFBundleVersion"] as? String) ?? ""
        var name = fallbackName ?? FileManager.default.displayName(atPath: path)
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        let found = (name: name, version: version)
        bundleCache[path] = found
        return found
    }

    /// Where an app is installed, for apps that are not running.
    public func installedPath(of bundleID: BundleID) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
    }
}

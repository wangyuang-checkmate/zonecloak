import Foundation

public struct DoctorOptions: Equatable, Sendable {
    /// Also test session-wide variables (sets one for a few seconds).
    public var session: Bool
    /// Also start a throw-away instance of each supported browser.
    public var browsers: Bool

    public init(session: Bool = false, browsers: Bool = false) {
        self.session = session
        self.browsers = browsers
    }
}

/// What only the real app can do for the service.
public protocol ServiceHost: AnyObject {
    /// Runs the self-check. The completion comes back on the service's thread, always.
    func runDoctor(_ options: DoctorOptions, completion: @escaping (DoctorReport) -> Void)
    /// Reads what the environment check looks at, without sending anything over the network.
    /// The completion comes back on the service's thread, always.
    func environmentFacts(_ completion: @escaping (EnvironmentFacts) -> Void)
    func showMenu(holdSeconds: Double)
    /// Shows the main window, or closes it. The completion comes back on the service's thread,
    /// with nothing to say unless the request wants to know what is on the screen; that answer
    /// is given once the window has drawn itself.
    func showWindow(_ request: WindowRequest, completion: @escaping (String) -> Void)
    /// The text of a page as the window shows it (of the page it shows when none is named).
    func windowText(_ request: WindowRequest) -> String
    /// Does what a click on a control of the window does. `nil` when it did, otherwise why not.
    func pressControl(_ id: String) -> String?
    /// Ends the process. Called once every pending answer has been written.
    func terminate()
    /// The current value of something outside the tool's own files; `nil` when there is nothing.
    func read(_ target: OwnedTarget) -> PlistValue?
    /// Carries out one external change. `false` when it failed.
    func apply(_ op: ManifestOp) -> Bool
    /// Where an app is installed, or `nil` when it is not.
    func installedPath(of bundleID: BundleID) -> String?
    /// The login item is registered but still needs the user's approval in System Settings.
    var loginItemNeedsApproval: Bool { get }
}

/// The app without its windows: it owns the files, the engine and the answer to every command.
///
/// Everything here runs on one thread. A command that has to wait for something (an app to quit
/// and come back, the self-check) registers a waiter; a waiter always ends in exactly one answer,
/// at the latest when its deadline passes or when the tool itself quits.
public final class Service {
    public let store: Store
    public let driver: EngineDriver
    public private(set) var manifest: Manifest
    public let catalog: ZoneCatalog
    public let version: String
    public var language: Language
    /// Things found while loading the files that the user should hear about once.
    public private(set) var notices: [String] = []
    /// Called when what the menu shows may have changed.
    public var onChange: (() -> Void)?
    /// Called with a text the user should see (the outcome of "restore everything" from the menu).
    public var onMessage: ((String) -> Void)?

    private let platform: EnginePlatform
    private unowned let host: ServiceHost
    private var waiters: [Waiter] = []
    private var nextWaiterID = 1
    private var quitMode: QuitMode?
    /// The journal on disk could not be read at start: what it knew about changes outside is lost.
    private var manifestWasReset = false
    /// The system asked whether the process may end and was told "later" (the app's delegate
    /// says so here): from then on it waits, inside its own call, for the reply.
    public var systemAwaitsReply = false
    /// Looks at the inbox that are on the stack. They can nest: handling a request may run the
    /// run loop (a command that waits for a helper process, a menu held open), and the timer
    /// behind the next look fires inside it.
    private var lookDepth = 0
    /// The process is to end as soon as the outermost look at the inbox is over.
    private var endOwed = false
    /// Requests taken from the inbox that no look has got to yet. Kept here, not in the look,
    /// because a look can be cut short: when the tool finishes quitting inside one (the
    /// system's question arrived while a request was being handled), these are answered then.
    private var taken: [CLIRequest] = []
    /// Clicks in the menu that are being carried out (one may keep a message window open).
    private var performDepth = 0
    /// Numbers the requests that come from the window, so that each has an identifier of its own.
    private var windowRequests = 0
    /// The self-check as the window shows it: not run in this session, under way, or its last result.
    public private(set) var check: CheckState = .never
    /// The environment check as the window shows it. What it found stays in memory only.
    public private(set) var environment: EnvironmentState = .never
    /// The waiter of the quit under way; its answer ends the process.
    private var quitWaiter: Int?
    /// Everything is on disk and nothing more will be written: the process may end.
    public private(set) var quitFinished = false
    /// The finishing has begun (it runs once).
    private var quitFinishing = false
    /// The state directory was removed while this instance ran; it leaves.
    public private(set) var stateDirectoryGone = false
    /// The zone the self-check has put into the login session for a moment, while it is there.
    private var sessionProbe: ZoneID?

    private enum QuitMode {
        case plain
        case handover
    }

    /// An answer that is still owed. `Outcome` is an exit code and a text; the request id is added when it is sent.
    private typealias Outcome = (code: Int32, text: String)

    private final class Waiter {
        let id: Int
        let requestID: String
        let bundleID: BundleID?
        let deadline: Timestamp
        let onReport: (AppReport.Kind) -> Outcome?
        let check: () -> Outcome?
        let onTimeout: () -> Outcome
        let reply: (CLIResponse) -> Void

        init(id: Int, requestID: String, bundleID: BundleID?, deadline: Timestamp, onReport: @escaping (AppReport.Kind) -> Outcome?,
             check: @escaping () -> Outcome?, onTimeout: @escaping () -> Outcome, reply: @escaping (CLIResponse) -> Void) {
            self.id = id
            self.requestID = requestID
            self.bundleID = bundleID
            self.deadline = deadline
            self.onReport = onReport
            self.check = check
            self.onTimeout = onTimeout
            self.reply = reply
        }
    }

    /// The tool's own bundles are never managed by it.
    public static let ownBundlePrefix = "app.zonecloak."
    /// Apps under these directories run the session itself (Finder, the Dock, the login window).
    static let protectedPathPrefixes = ["/System/Library/CoreServices/"]
    /// How long a quit waits for restarts that are under way.
    static let quitDrain: Double = 30
    /// The self-check answers within this time or not at all.
    static let doctorLimit: Double = 240
    /// The environment check reads settings and runs two small system tools: it answers within this time or not at all.
    static let environmentLimit: Double = 25

    public init(store: Store, platform: EnginePlatform, host: ServiceHost, catalog: ZoneCatalog, version: String, language: Language) {
        self.store = store
        self.platform = platform
        self.host = host
        self.catalog = catalog
        self.version = version
        self.language = language

        let now = platform.now()
        let systemZone = platform.snapshot(managed: []).systemZone
        var found: [String] = []
        func reset(_ file: String) { found.append(Strings.text(.noticeFileReset, language, ["file": file])) }

        var config: Config
        var asWritten: Config?
        switch store.loadConfig(now: now) {
        case .value(let loaded):
            config = loaded
            asWritten = loaded
        case .missing:
            // Changes nothing until a zone is chosen: "follow" means the system zone until then.
            config = Config(manualZone: systemZone)
            config.zoneChosen = false
        case .unreadable:
            config = Config(manualZone: systemZone)
            config.zoneChosen = false
            reset("config.json")
        }
        config = Service.sanitized(config, catalog: catalog, systemZone: systemZone)
        // The session's own components are never managed, whoever wrote the rule: the command
        // refuses such a rule, and a file edited by hand does not get around that.
        for bundleID in config.rules.keys {
            if let path = host.installedPath(of: bundleID), Service.protectedPathPrefixes.contains(where: { path.hasPrefix($0) }) {
                config.rules[bundleID] = nil
            }
        }
        if let written = asWritten {
            // What could not be used is left out, and the next save makes that final. So it is
            // said, and the file as it was written is kept next to the new one.
            var dropped = written.rules.keys.filter { config.rules[$0] == nil }.sorted()
            if written.zoneChosen && !config.zoneChosen { dropped.insert(written.manualZone, at: 0) }
            if !dropped.isEmpty {
                store.keepConfigAsLoaded(now: now)
                // Saved at once, so that this is said once and one copy is kept, not one at every start.
                try? store.saveConfig(config)
                found.append(Strings.text(.noticeConfigCleaned, language, ["entries": dropped.joined(separator: ", ")]))
            }
        }

        var state: EngineState
        switch store.loadState(now: now) {
        case .value(let loaded): state = loaded
        case .missing: state = EngineState()
        case .unreadable:
            state = EngineState()
            reset("state.json")
        }
        state = Service.sanitized(state, installedPath: { host.installedPath(of: $0) })
        switch store.loadManifest(now: now) {
        case .value(let loaded): manifest = loaded
        case .missing: manifest = Manifest()
        case .unreadable:
            manifest = Manifest()
            manifestWasReset = true
            reset("manifest.json")
        }
        notices = found

        // Whether the engine's state as it is now has reached the disk.
        final class Saved { var ok = true }
        let saved = Saved()
        driver = EngineDriver(platform: platform, config: config, state: state, save: { [store, platform] state in
            do {
                try store.saveState(state)
                saved.ok = true
            } catch {
                saved.ok = false
                platform.log("state.json could not be written")
            }
        })
        driver.stateIsOnDisk = { saved.ok }
        driver.onReport = { [weak self] report in self?.received(report) }
        driver.onChange = { [weak self] in self?.engineChanged() }
    }

    /// The engine's state as the tool will use it. state.json can be written by any process of
    /// the user, so it carries nothing that no command could ask for: no arguments but the
    /// tool's own, no addresses but web addresses, and no path. An app that is owed a reopen is
    /// found again by its identifier, where the system has it, exactly as a command would
    /// find it; what the system does not know by that identifier is not started.
    static func sanitized(_ state: EngineState, installedPath: (BundleID) -> String?) -> EngineState {
        var out = state
        for (key, entry) in state.ledger {
            out.ledger[key]?.args = entry.args.filter { Planner.toolArguments.contains($0) }
        }
        for (bundleID, intent) in state.intents {
            guard CLIProtocol.isBundleIdentifier(bundleID), let path = installedPath(bundleID) else {
                out.intents[bundleID] = nil
                continue
            }
            out.intents[bundleID]?.bundlePath = path
            out.intents[bundleID]?.args = intent.args.filter { Planner.toolArguments.contains($0) }
            out.intents[bundleID]?.urls = intent.urls.filter(CLIProtocol.isAllowedURL)
        }
        return out
    }

    /// A configuration as the tool will use it: zones it cannot use are taken out here, once,
    /// rather than at every place that reads them. The file may have been edited by hand.
    static func sanitized(_ config: Config, catalog: ZoneCatalog, systemZone: ZoneID) -> Config {
        var out = config
        out.timing = config.timing.withinBounds()
        if let zone = catalog.canonicalize(config.manualZone) {
            out.manualZone = zone
        } else {
            // Not a zone that can be a target: as if none had been chosen.
            out.manualZone = systemZone
            out.zoneChosen = false
        }
        for (bundleID, rule) in config.rules {
            if bundleID.hasPrefix(ownBundlePrefix) || !CLIProtocol.isBundleIdentifier(bundleID) {
                out.rules[bundleID] = nil
            } else if case .fixed(let zone) = rule.mode {
                if let valid = catalog.canonicalize(zone) {
                    out.rules[bundleID]?.mode = .fixed(valid)
                } else {
                    out.rules[bundleID] = nil
                }
            }
        }
        // The home zone is whatever the system zone was, which on some systems is universal time.
        if let home = config.homeZone, catalog.canonicalize(home) == nil, home != "UTC", home != "GMT" { out.homeZone = nil }
        return out
    }

    public func start() {
        driver.start()
        // A variable in the login session does not outlive that session: an entry for one that
        // was written before this login began is about a variable that is gone, and a variable
        // of the same name and value found now is somebody else's.
        if let login = driver.world.loginTime {
            let stale = manifest.entries.filter { entry in
                if case .sessionEnv = entry.target { return entry.writtenAt < login }
                return false
            }
            if !stale.isEmpty {
                manifest.forget(stale.map(\.target))
                saveManifest()
            }
        }
        // A start of the tool takes back what an earlier run left; it writes nothing outside
        // the tool's files. In particular the login item is registered when somebody asks for
        // it and at no other time: one that the user removed in System Settings stays removed,
        // and the status says that the tool will not start at login.
        _ = reconcile(writes: false)
        pollInbox()
    }

    // MARK: Text

    private func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String {
        Strings.text(key, language, parameters)
    }

    private func name(_ bundleID: BundleID) -> String {
        driver.appNames[bundleID] ?? bundleID
    }

    private func zoneText(_ bundleID: BundleID) -> String {
        Planner.want(bundleID, driver.state, driver.config, driver.world)
    }

    private func modeText(_ mode: RuleMode) -> String {
        switch mode {
        case .follow: return t(.ruleFollow)
        case .real: return t(.ruleReal)
        case .fixed(let zone): return zone
        }
    }

    /// One more line when apps are waiting for a restart.
    private func withRestartHint(_ text: String, for audience: Audience = .commandLine) -> String {
        let pending = Planner.pendingRelaunch(driver.state, config: driver.config, world: driver.world).count
        return pending > 0 ? text + "\n" + t(Service.wording(.cliNeedRestart, for: audience), ["count": String(pending)]) : text
    }

    /// Who an answer is for. Somebody at a command line can be told which command comes next;
    /// in the window the same thing is said by naming the page that has the button.
    public enum Audience: Sendable {
        case commandLine
        case window
    }

    /// The sentence to use for an audience: the few that name a command have a twin that does not.
    static func wording(_ key: StringKey, for audience: Audience) -> StringKey {
        guard audience == .window else { return key }
        switch key {
        case .cliNeedRestart: return .wPendingRestart
        case .cliRestoreSwitchedOff: return .wRestoreSwitchedOff
        case .cliWrongZoneRunning: return .wWrongZoneRunning
        case .cliNotManaged: return .wNotManaged
        case .enabled: return .wSwitchOn
        case .disabled: return .wSwitchOff
        default: return key
        }
    }

    // MARK: The inbox

    /// Takes every request that is waiting and answers it, or starts answering it.
    public func pollInbox() {
        lookDepth += 1
        defer {
            lookDepth -= 1
            // The process is not ended while requests taken in a look are unanswered.
            if lookDepth == 0, endOwed {
                endOwed = false
                host.terminate()
            }
        }
        // An instance whose state directory is gone takes nothing from the directory at that
        // path: it may be a new one, and the requests in it are for the app that comes next.
        noteIfStateDirectoryIsGone()
        guard !stateDirectoryGone else {
            leaveIfStateDirectoryIsGone()
            return
        }
        let now = platform.now()
        let found = store.takeRequests(now: now)
        for rejected in found.rejected {
            platform.log("inbox: dropped \(rejected.fileName): \(rejected.reason)")
            // Whoever wrote a file with a request's name may be waiting: tell them rather than let them time out.
            if let id = rejected.id {
                send(CLIResponse(id: id, exitCode: CLIExit.usage, output: t(.cliInvalidRequest, ["reason": rejected.reason])))
            }
        }
        // Quits last: what arrived in the same look is carried out before the tool leaves.
        func isQuit(_ request: CLIRequest) -> Bool { if case .quit = request.command { return true } else { return false } }
        taken.append(contentsOf: found.requests.filter { !isQuit($0) } + found.requests.filter(isQuit))
        while !taken.isEmpty {
            let request = taken.removeFirst()
            handle(request) { [weak self] response in self?.send(response) }
        }
        store.sweepOutbox(now: now)
        noteIfStateDirectoryIsGone()
        leaveIfStateDirectoryIsGone()
    }

    /// Ends the process, at once or, during a look at the inbox, when that look is over. Not
    /// when the system was told "later": it waits for the reply inside its own call, on top of
    /// that look, so the look cannot end before the reply is given.
    private func endProcess() {
        if lookDepth > 0, !systemAwaitsReply { endOwed = true } else { host.terminate() }
    }

    // MARK: A state directory that was removed

    private func noteIfStateDirectoryIsGone() {
        guard !stateDirectoryGone, store.lostTheLockFile else { return }
        stateDirectoryGone = true
        platform.log("the state directory was removed while the app was running: this instance leaves")
    }

    /// The directory is this instance's identity. Without it the instance writes nothing more
    /// (the store refuses), takes back what it changed outside its files while it still knows
    /// what that was, finishes the restarts that are under way, and goes. Whatever starts next
    /// begins with an empty directory. Not while a click in the menu is being carried out: its
    /// message may still be on the screen.
    private func leaveIfStateDirectoryIsGone() {
        guard stateDirectoryGone, quitMode == nil, performDepth == 0 else { return }
        sessionProbe = nil
        // The login item belongs to the app, not to this instance. It is left to a successor
        // whose settings, in the directory that was made anew, ask for it: that one may just
        // have told the user that the item is on. Any other successor starts from nothing and
        // knows of no item, so the item goes with the instance that registered it.
        var keeps = false
        if store.homeIsThere, let data = store.readOwnFile(store.configURL, limit: Store.fileLimit),
           let theirs = try? StateCoding.decode(Config.self, from: data) {
            keeps = theirs.startAtLogin
        }
        let outcome = reconcile(desired: [:], only: keeps ? Set(Service.sessionProbeTargets) : nil,
                                unwantedLoginItemGoes: !keeps)
        for target in outcome.failed { platform.log("could not be taken back before leaving: \(target.displayName)") }
        beginQuit(handover: true, completion: {})
    }

    private func send(_ response: CLIResponse) {
        do {
            try store.respond(response)
        } catch {
            platform.log("an answer could not be written to the outbox")
        }
    }

    // MARK: Waiters

    public var hasWaiters: Bool { !waiters.isEmpty }

    /// The host calls this regularly while there are waiters, so that deadlines are met even when nothing else happens.
    public func tick() { evaluateWaiters() }

    @discardableResult
    private func wait(request requestID: String, for bundleID: BundleID?, seconds: Double,
                      onReport: @escaping (AppReport.Kind) -> Outcome? = { _ in nil },
                      check: @escaping () -> Outcome? = { nil }, onTimeout: @escaping () -> Outcome,
                      reply: @escaping (CLIResponse) -> Void) -> Int {
        let id = nextWaiterID
        nextWaiterID += 1
        waiters.append(Waiter(id: id, requestID: requestID, bundleID: bundleID, deadline: platform.now() + seconds,
                              onReport: onReport, check: check, onTimeout: onTimeout, reply: reply))
        return id
    }

    /// Ends a waiter with its one answer. A waiter that is already gone is left alone.
    private func resolve(_ waiterID: Int, _ outcome: Outcome) {
        guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.reply(CLIResponse(id: waiter.requestID, exitCode: outcome.code, output: outcome.text))
    }

    private func received(_ report: AppReport) {
        for waiter in waiters where waiter.bundleID == report.bundleID {
            if let outcome = waiter.onReport(report.kind) { resolve(waiter.id, outcome) }
        }
    }

    private func evaluateWaiters() {
        let now = platform.now()
        for waiter in waiters {
            if let outcome = waiter.check() {
                resolve(waiter.id, outcome)
            } else if now >= waiter.deadline {
                resolve(waiter.id, waiter.onTimeout())
            }
        }
    }

    private func engineChanged() {
        evaluateWaiters()
        onChange?()
        // A save that failed in the step just carried out may mean that the directory is gone.
        // Looked at here, after the step, never in the middle of it.
        noteIfStateDirectoryIsGone()
        leaveIfStateDirectoryIsGone()
    }

    // MARK: Commands

    /// Carries out what was asked for in the window: the same commands the command line sends,
    /// checked the same way, and answered in words that fit a window.
    public func perform(_ command: CLICommand, reply: @escaping (_ exitCode: Int32, _ output: String) -> Void) {
        performDepth += 1
        defer {
            performDepth -= 1
            noteIfStateDirectoryIsGone()
            leaveIfStateDirectoryIsGone()
        }
        do {
            try CLIProtocol.check(command)
        } catch {
            reply(CLIExit.usage, t(.cliInvalidRequest, ["reason": "\(error)"]))
            return
        }
        windowRequests += 1
        let request = CLIRequest(id: "window-\(windowRequests)", createdAt: platform.now(), command: command)
        handle(request, audience: .window) { response in reply(response.exitCode, response.output) }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    public func handle(_ request: CLIRequest, audience: Audience = .commandLine, reply: @escaping (CLIResponse) -> Void) {
        let id = request.id
        // Every sentence of an answer goes through here, so that none names a command to somebody in the window.
        func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String {
            self.t(Service.wording(key, for: audience), parameters)
        }
        func withRestartHint(_ text: String) -> String { self.withRestartHint(text, for: audience) }
        func ok(_ text: String) -> CLIResponse { CLIResponse(id: id, exitCode: CLIExit.ok, output: text) }
        func failed(_ text: String) -> CLIResponse { CLIResponse(id: id, exitCode: CLIExit.error, output: text) }
        func refused(_ text: String) -> CLIResponse { CLIResponse(id: id, exitCode: CLIExit.refused, output: text) }

        if quitMode != nil {
            // Nothing new is taken on by a tool that is leaving.
            if case .quit = request.command { reply(ok(t(.cliQuitting))) } else { reply(failed(t(.cliShuttingDown))) }
            return
        }

        switch request.command {
        case .version:
            reply(ok(version))

        case .status(let json):
            driver.refresh()
            reply(ok(json ? statusJSON() : statusText()))

        case .setEnabled(let on):
            var config = driver.config
            config.enabled = on
            guard commit(config) else { reply(failed(t(.cliWriteFailed))); return }
            reply(ok(withRestartHint(t(on ? .enabled : .disabled))))

        case .setZone(let zone):
            guard let valid = catalog.canonicalize(zone) else { reply(failed(t(.cliZoneUnknown, ["zone": zone]))); return }
            var config = driver.config
            config.manualZone = valid
            config.zoneChosen = true
            guard commit(config) else { reply(failed(t(.cliWriteFailed))); return }
            reply(ok(withRestartHint(t(.cliZoneSet, ["zone": valid]))))

        case .setRule(let app, let modeText, let enforceText):
            guard !app.hasPrefix(Service.ownBundlePrefix) else { reply(failed(t(.cliCannotManageSelf))); return }
            guard let path = host.installedPath(of: app) else { reply(failed(t(.cliNotInstalled, ["app": app]))); return }
            guard !Service.protectedPathPrefixes.contains(where: { path.hasPrefix($0) }) else {
                reply(failed(t(.cliCannotManageSystem, ["app": app])))
                return
            }
            var mode = RuleMode(text: modeText)
            if case .fixed(let zone) = mode {
                guard let valid = catalog.canonicalize(zone) else { reply(failed(t(.cliZoneUnknown, ["zone": zone]))); return }
                mode = .fixed(valid)
            }
            var config = driver.config
            let enforce = Enforce(rawValue: enforceText) ?? .ask
            config.rules[app] = Rule(mode: mode, enforce: enforce, keepWarm: config.rules[app]?.keepWarm ?? false)
            guard commit(config) else { reply(failed(t(.cliWriteFailed))); return }
            let text: String
            switch audience {
            case .commandLine:
                text = t(.cliRuleSet, ["app": name(app), "mode": self.modeText(mode), "enforce": t(enforce == .auto ? .enforceAuto : .enforceAsk)])
            case .window:
                // In the words of the two pop-ups the rule was set with.
                let chosen: String
                switch mode {
                case .follow: chosen = t(.wModeFollow, ["zone": Planner.activeZone(driver.state, driver.config, driver.world)])
                case .real: chosen = t(.wModeReal, ["zone": driver.world.systemZone])
                case .fixed(let zone): chosen = t(.wModeFixed, ["zone": zone])
                }
                text = t(.wRuleSet, ["app": name(app), "mode": chosen, "enforce": t(enforce == .auto ? .wEnforceAuto : .wEnforceAsk)])
            }
            reply(ok(withRestartHint(text)))

        case .removeRule(let app):
            var config = driver.config
            guard config.rules[app] != nil else { reply(failed(t(.cliNoSuchRule, ["app": app]))); return }
            config.rules[app] = nil
            guard commit(config) else { reply(failed(t(.cliWriteFailed))); return }
            reply(ok(withRestartHint(t(.cliRuleRemoved, ["app": name(app)]))))

        case .setStartAtLogin(let on):
            let before = driver.config
            var config = before
            config.startAtLogin = on
            guard commit(config) else { reply(failed(t(.cliWriteFailed))); return }
            let outcome = reconcile(unwantedLoginItemGoes: !on)
            if outcome.failed.contains(.loginItem) || outcome.conflicts.contains(where: { $0.target == .loginItem }) {
                // The setting goes back to what it was, so that it says what the answer says,
                // and the journal with it: an entry for a write that did not take place would
                // read "ours, to be taken back" from now on.
                _ = commit(before)
                _ = reconcile(writes: false)
                reply(failed(t(.cliLoginItemFailed, ["reason": OwnedTarget.loginItem.displayName])))
            } else if on && host.loginItemNeedsApproval {
                reply(ok(t(.cliLoginItemNeedsApproval)))
            } else {
                reply(ok(t(on ? .cliLoginItemOn : .cliLoginItemOff)))
            }

        case .open(let app, let urls, let restart):
            guard driver.config.rules[app] != nil else { reply(failed(t(.cliNotManaged, ["app": app]))); return }
            driver.refresh()
            guard let path = driver.world.appPaths[app] ?? host.installedPath(of: app) else {
                reply(failed(t(.cliNotInstalled, ["app": app])))
                return
            }
            guard !Planner.isBusy(app, driver.state) else { reply(refused(t(.cliBusy, ["app": name(app)]))); return }
            if Planner.hasWrongZoneInstance(app, driver.state, driver.config, driver.world) {
                guard restart else { reply(refused(t(.cliWrongZoneRunning, ["app": name(app)]))); return }
                relaunch(app, urls: urls, id: id, audience: audience, reply: reply)
            } else {
                launch(app, path: path, urls: urls, id: id, audience: audience, reply: reply)
            }

        case .relaunch(let app):
            driver.refresh()
            guard !Planner.isBusy(app, driver.state) else { reply(refused(t(.cliBusy, ["app": name(app)]))); return }
            // The tool quit this app and the reopen has not come through (it was reported as
            // stalled). A restart request then finds nothing to restart, and the planner lets
            // a new request take the place of the overdue promise: what the user is asking
            // for is the app, so it is started.
            // Somebody else's instance is not "the app is running". The path is the one the
            // system reports now, as for "open"; an app that is gone is said to be gone.
            if Planner.hasOverdueReopen(app, driver.state),
               !driver.world.procs.contains(where: { $0.bundleID == app && !Planner.isForeign($0, driver.state) }) {
                guard let path = driver.world.appPaths[app] ?? host.installedPath(of: app) else {
                    reply(failed(t(.cliNotInstalled, ["app": name(app)])))
                    return
                }
                launch(app, path: path, urls: [], id: id, audience: audience, reply: reply)
            } else {
                relaunch(app, urls: [], id: id, audience: audience, reply: reply)
            }

        case .relaunchAll:
            driver.refresh()
            let pending = Planner.pendingRelaunch(driver.state, config: driver.config, world: driver.world)
            guard !pending.isEmpty else { reply(ok(t(.cliNothingPending))); return }
            let names = pending.map(name).joined(separator: ", ")
            for app in pending { driver.send(.userRelaunch(bundleID: app, urls: [])) }
            reply(ok(t(.cliRestartingAll, ["apps": names])))

        case .cancel(let app):
            switch driver.state.intents[app]?.phase {
            case .waitingQuit?:
                driver.send(.userCancelRelaunch(app))
                reply(ok(t(.cliCancelled, ["app": name(app)])))
            case .awaitingUser?:
                // The app is not running: the tool quit it and was asked whether to reopen it.
                driver.send(.userCancelRelaunch(app))
                reply(ok(t(.wKeptClosed, ["app": name(app)])))
            default:
                reply(ok(t(.cliNothingToCancel, ["app": name(app)])))
            }

        case .resume(let app):
            guard driver.state.guardState.paused.contains(app) else { reply(ok(t(.cliNotPaused, ["app": name(app)]))); return }
            driver.send(.userResume(app))
            reply(ok(t(.cliResumed, ["app": name(app)])))

        case .doctor(let session, let browsers):
            // A waiter, so that the caller is answered even if the self-check never comes back or the tool quits.
            // One check at a time (the host answers a second one at once, saying so): what the
            // window shows stays with the check that is running.
            let first = check != .running
            let waiter = wait(request: id, for: nil, seconds: Service.doctorLimit, onTimeout: { [weak self] in
                let text = self?.t(.cliDoctorUnavailable) ?? ""
                // A check that never came back is not "running" for ever.
                if first, self?.check == .running {
                    self?.check = .failed(text)
                    self?.onChange?()
                }
                return (CLIExit.timeout, text)
            }, reply: reply)
            if first {
                check = .running
                onChange?()
            }
            host.runDoctor(DoctorOptions(session: session, browsers: browsers)) { [weak self] report in
                guard let self = self else { return }
                var full = report
                full.owned = self.ownedNames()
                // The window shows the newest result, whoever asked for the check.
                if first {
                    self.check = .finished(full)
                    self.onChange?()
                }
                self.resolve(waiter, (full.passed ? CLIExit.ok : CLIExit.error, full.render(self.language)))
            }

        case .environment(let json):
            // The same shape as the self-check: a waiter answers even if the facts never come
            // back, and the window keeps the check that is running.
            let first = environment != .running
            let waiter = wait(request: id, for: nil, seconds: Service.environmentLimit, onTimeout: { [weak self] in
                let text = self?.t(.cliEnvironmentUnavailable) ?? ""
                if first, self?.environment == .running {
                    self?.environment = .failed(text)
                    self?.onChange?()
                }
                return (CLIExit.timeout, text)
            }, reply: reply)
            if first {
                environment = .running
                onChange?()
            }
            host.environmentFacts { [weak self] facts in
                guard let self = self else { return }
                if first {
                    self.environment = .finished(facts)
                    self.onChange?()
                }
                let lines = EnvironmentCheck.assess(facts, target: self.environmentTarget(), language: self.language)
                // The check ran: what it found is the answer, not a failure of the command.
                self.resolve(waiter, (CLIExit.ok, json
                    ? EnvironmentCheck.json(lines, version: self.version, os: facts.os)
                    : EnvironmentCheck.render(lines, version: self.version, os: facts.os, language: self.language)))
            }

        case .restore:
            let result = restore(for: audience)
            reply(CLIResponse(id: id, exitCode: result.clean ? CLIExit.ok : CLIExit.conflicts, output: result.text))

        case .quit(let handover):
            beginQuit(handover: handover) { [weak self] in
                guard let self = self else { return }
                reply(ok(self.t(.cliQuitting)))
            }

        case .debugShowMenu(let hold):
            host.showMenu(holdSeconds: hold)
            reply(ok(""))

        case .showWindow(let page):
            showWindow(WindowRequest(page: page.flatMap { WindowPage(rawValue: $0) }), id: id, reply: reply)

        case .debugWindow(let page, let sample, let language, let dark, let close):
            showWindow(WindowRequest(page: page.flatMap { WindowPage(rawValue: $0) }, sample: sample,
                                     language: language.flatMap { WindowLanguageName.all[$0] },
                                     dark: dark, close: close, wantsFacts: true), id: id, reply: reply)

        case .debugAbout:
            // 0.2's engine has no About window.
            reply(failed("no About window in this service"))

        case .debugDump(let page, let sample, let language):
            reply(ok(host.windowText(WindowRequest(page: page.flatMap { WindowPage(rawValue: $0) }, sample: sample,
                                                   language: language.flatMap { WindowLanguageName.all[$0] }))))

        case .debugPress(let control):
            if let why = host.pressControl(control) { reply(failed(why)) } else { reply(ok("pressed")) }

        case .debugSession:
            // 0.2's engine has no protection to hand over: nothing to drive.
            reply(failed("no session hook in this service"))

        case .update:
            // 0.2's engine has no updater.
            reply(failed("no updater in this service"))
        }
    }

    /// How long the window is given to say that it is up.
    static let windowLimit: Double = 15

    /// A waiter, as for the self-check: whoever asked is answered even if the window never
    /// comes back, or the tool quits meanwhile.
    private func showWindow(_ request: WindowRequest, id: String, reply: @escaping (CLIResponse) -> Void) {
        let waiter = wait(request: id, for: nil, seconds: Service.windowLimit,
                          onTimeout: { (CLIExit.timeout, "the window did not answer") }, reply: reply)
        host.showWindow(request) { [weak self] facts in
            self?.resolve(waiter, (CLIExit.ok, facts))
        }
    }

    private func commit(_ config: Config) -> Bool {
        do {
            try store.saveConfig(config)
        } catch {
            platform.log("config.json could not be written")
            return false
        }
        driver.setConfig(config)
        return true
    }

    /// Starts an app (or hands addresses to its instance in the right zone) and answers when it is known how that went.
    private func launch(_ app: BundleID, path: String, urls: [String], id: String, audience: Audience = .commandLine,
                        reply: @escaping (CLIResponse) -> Void) {
        let timing = driver.config.timing
        let say = phrase(for: app, audience: audience)
        wait(request: id, for: app, seconds: timing.launchTimeout + 10, onReport: { kind in
            switch kind {
            case .launched: return (CLIExit.ok, say(.cliStarted, [:]))
            case .delivered: return (CLIExit.ok, say(.cliDelivered, [:]))
            case .misdelivered: return (CLIExit.error, say(.cliMisdelivered, [:]))
            case .launchFailed: return (CLIExit.error, say(.cliStartFailed, [:]))
            case .launchStalled: return (CLIExit.error, say(.cliStartStalled, ["seconds": String(Int(timing.launchTimeout))]))
            case .launchIgnored(.busy): return (CLIExit.refused, say(.cliBusy, [:]))
            case .launchIgnored(.wrongZone): return (CLIExit.refused, say(.cliWrongZoneRunning, [:]))
            case .nothingToRestart, .waitingForQuit, .abandoned: return nil
            }
        }, onTimeout: { (CLIExit.timeout, say(.cliNoAnswer, [:])) }, reply: reply)
        driver.send(.userLaunch(bundleID: app, bundlePath: path, urls: urls, args: []))
    }

    /// Restarts an app and answers when it is back, or when it is clear that it will not quit in time.
    private func relaunch(_ app: BundleID, urls: [String], id: String, audience: Audience = .commandLine,
                          reply: @escaping (CLIResponse) -> Void) {
        let timing = driver.config.timing
        let say = phrase(for: app, audience: audience)
        wait(request: id, for: app, seconds: timing.quitTimeout + timing.reopenDelay + timing.launchTimeout + 10, onReport: { [weak self] kind in
            switch kind {
            case .launched, .delivered:
                // Measured with default settings: Chromium brings its windows back when asked to,
                // Firefox and Safari start with a fresh window.
                let family = AppFamily.of(app)
                let hint = family == .firefox || family == .safari ? "\n" + say(.cliSessionHint, [:]) : ""
                return (CLIExit.ok, say(.cliRestarted, [:]) + hint)
            case .misdelivered: return (CLIExit.error, say(.cliMisdelivered, [:]))
            case .nothingToRestart: return (CLIExit.ok, say(.cliNothingToRestart, [:]))
            case .waitingForQuit:
                return (CLIExit.didNotQuit, say(urls.isEmpty ? .cliDidNotQuit : .cliDidNotQuitDropped, ["seconds": String(Int(timing.quitTimeout))]))
            case .launchFailed: return (CLIExit.error, say(.cliStartFailed, [:]))
            case .launchStalled: return (CLIExit.error, say(.cliStartStalled, ["seconds": String(Int(timing.launchTimeout))]))
            case .launchIgnored: return (CLIExit.refused, say(.cliBusy, [:]))
            case .abandoned(.alreadyRunning):
                // Nothing is reopened because an instance in the right zone is there. When that
                // is all that is left of the app, the wrong one is gone and the right one
                // stayed: what was asked for.
                if let self = self, self.driver.world.procs.contains(where: { $0.bundleID == app }),
                   !Planner.hasWrongZoneInstance(app, self.driver.state, self.driver.config, self.driver.world) {
                    return (CLIExit.ok, say(.cliRestarted, [:]))
                }
                return (CLIExit.error, say(.cliStartedElsewhere, [:]))
            case .abandoned(.notSaved): return (CLIExit.error, say(.cliNotSaved, [:]))
            case .abandoned: return (CLIExit.error, say(.cliAbandoned, [:]))
            }
        }, onTimeout: { (CLIExit.timeout, say(.cliNoAnswer, [:])) }, reply: reply)
        driver.send(.userRelaunch(bundleID: app, urls: urls))
    }

    /// Sentences about one app, with its name and wanted zone filled in at the time they are said.
    private func phrase(for app: BundleID, audience: Audience = .commandLine) -> (StringKey, [String: String]) -> String {
        return { [weak self] key, extra in
            guard let self = self else { return "" }
            var parameters = ["app": self.name(app), "zone": self.zoneText(app)]
            for (name, value) in extra { parameters[name] = value }
            return self.t(Service.wording(key, for: audience), parameters)
        }
    }

    // MARK: Status

    public func menuInput(features: MenuFeatures = .standard) -> MenuInput {
        let zone = Planner.activeZone(driver.state, driver.config, driver.world)
        let offset = TimeZone(identifier: zone)?.secondsFromGMT(for: Date(timeIntervalSince1970: driver.world.now)) ?? 0
        let rows = driver.rows()
        var attention: [AttentionKind] = []
        if Planner.wrongZoneRunning(driver.state, config: driver.config, world: driver.world) {
            attention.append(.wrongZoneRunning)
        }
        if host.read(.loginItem) != .bool(true) || host.loginItemNeedsApproval { attention.append(.noLoginProtection) }
        return MenuInput(enabled: driver.config.enabled, activeZone: zone, utcOffsetSeconds: offset, following: driver.config.syncEnabled,
                         attention: attention, rows: rows, appNames: driver.appNames, features: features,
                         startAtLogin: host.read(.loginItem) == .bool(true), zoneChosen: driver.config.zoneChosen,
                         awaiting: awaitingAnswer)
    }

    /// Apps the tool quit and did not reopen, where it now takes the user's word.
    private var awaitingAnswer: Set<BundleID> {
        Set(driver.state.intents.filter { $0.value.phase == .awaitingUser }.map(\.key))
    }

    /// Everything the main window shows about the tool.
    /// - Parameter installedInApplications: whether the app runs from an Applications folder (the app knows).
    /// - Parameter releasesURL: where new versions are published, when the build says.
    /// The zone the environment check compares the system zone with: the one rules follow, once
    /// the user has chosen one.
    func environmentTarget() -> ZoneID? {
        let config = driver.config
        guard config.zoneChosen else { return nil }
        return Planner.activeZone(driver.state, config, driver.world)
    }

    public func windowInput(installedInApplications: Bool = true, releasesURL: String? = nil) -> WindowInput {
        let config = driver.config
        let state = driver.state
        let world = driver.world
        var auto: [BundleID: AutoState] = [:]
        for (app, rule) in config.rules where rule.enforce == .auto {
            // The conditions of `Planner.autoAllowed` that do not go away by themselves.
            let proof = Planner.proofKey(app, world)
            if state.autoDemoted.contains(proof) {
                auto[app] = .demoted
            } else if world.autoNeedsLocalProof && !state.autoProven.contains(proof) {
                auto[app] = .needsProof
            } else {
                auto[app] = .on
            }
        }
        let login: LoginItemState
        if host.read(.loginItem) != .bool(true) {
            login = .off
        } else {
            login = host.loginItemNeedsApproval ? .needsApproval : .on
        }
        var paths = world.appPaths
        for app in config.rules.keys where paths[app] == nil { paths[app] = host.installedPath(of: app) }
        return WindowInput(menu: menuInput(), systemZone: world.systemZone, rules: config.rules, appPaths: paths,
                           awaiting: awaitingAnswer, autoState: auto, loginItem: login, check: check, environment: environment, notices: notices,
                           version: version, installedInApplications: installedInApplications, releasesURL: releasesURL, now: world.now)
    }

    func statusText() -> String {
        let items = MenuModel.build(menuInput(), language: language).filter { [.header, .appRow, .note].contains($0.kind) }
        var lines = MenuModel.render(items)
        lines.append(contentsOf: notices)
        return withRestartHint(lines.joined(separator: "\n"))
    }

    func statusJSON() -> String {
        let snapshot = StatusSnapshot(version: version, input: menuInput())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(snapshot)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    // MARK: Changes outside the tool's own files

    public struct ReconcileOutcome: Equatable {
        public var written = 0
        public var undone = 0
        public var conflicts: [ManifestConflict] = []
        public var foreign: [OwnedTarget] = []
        public var failed: [OwnedTarget] = []
    }

    /// What the tool may touch outside its own files. An entry in the manifest for anything else
    /// did not come from this code — the file is writable by any process of the user — and is never acted on.
    static func isAllowed(_ target: OwnedTarget) -> Bool {
        switch target {
        case .loginItem: return true
        case .sessionEnv(let name): return name == "TZ" || name == "__XPC_TZ"
        case .preference: return false
        }
    }

    /// What the tool holds outside its own files, by name, for the self-check report. Only what
    /// this code can have written: the manifest is a file any process of the user can write.
    public func ownedNames() -> [String] {
        manifest.entries.map(\.target).filter(Service.isAllowed).map(\.displayName).sorted()
    }

    /// The external state the configuration asks for right now.
    func desiredExternalState() -> [OwnedTarget: PlistValue] {
        var desired: [OwnedTarget: PlistValue] = [:]
        if driver.config.startAtLogin { desired[.loginItem] = .bool(true) }
        if let zone = sessionProbe {
            for target in Service.sessionProbeTargets { desired[target] = .string(zone) }
        }
        return desired
    }

    /// Brings the outside world to what the configuration asks for: journal first, then write.
    ///
    /// - `desired`: instead of what the configuration asks for (`[:]` undoes everything).
    /// - `only`: looks at these targets alone and leaves every other one as it is.
    /// - `unwantedLoginItemGoes`: the login item is this app's own registration. When somebody
    ///   says it is not wanted (autostart off, restore), it is taken back even without a journal
    ///   entry for it. Never at a start of the tool: an entry the user added in System Settings
    ///   would be gone the next time the tool starts.
    /// - `writes`: `false` only takes back; what the configuration asks for and is not there is
    ///   left for the request that asks for it.
    @discardableResult
    public func reconcile(desired override: [OwnedTarget: PlistValue]? = nil, only subset: Set<OwnedTarget>? = nil,
                          unwantedLoginItemGoes: Bool = false, writes: Bool = true) -> ReconcileOutcome {
        var outcome = ReconcileOutcome()
        var desired = override ?? desiredExternalState()
        var journal = manifest
        if let subset = subset {
            desired = desired.filter { subset.contains($0.key) }
            journal.entries = manifest.entries.filter { subset.contains($0.target) }
        }
        var plan = journal.plan(desired: desired, current: { [host] in host.read($0) }, now: platform.now())
        if !writes {
            // A write that is not made now leaves no entry for something that is not there: the
            // entry says "ours", and what is found is what was there before the tool wrote.
            for op in plan.ops {
                guard case .write(let target, _) = op, let entry = manifest.entry(for: target), host.read(target) == entry.prior else { continue }
                plan.forget.append(target)
            }
            plan.record = []
            plan.ops = plan.ops.filter { if case .write = $0 { return false } else { return true } }
        }
        outcome.conflicts = plan.conflicts
        outcome.foreign = plan.foreign
        manifest.record(plan.record.filter { Service.isAllowed($0.target) })
        // No journal, no write: a change nothing on disk records could never be taken back.
        // Taking something back is different: that needs no record to be made first.
        let journalled = saveManifest()
        var ops = plan.ops
        if unwantedLoginItemGoes, subset == nil, desired[.loginItem] == nil, manifest.entry(for: .loginItem) == nil,
           host.read(.loginItem) == .bool(true) {
            ops.append(.restore(.loginItem, nil))
        }
        for op in ops {
            if case .write = op, !journalled {
                outcome.failed.append(op.target)
                continue
            }
            guard Service.isAllowed(op.target), host.apply(op) else {
                outcome.failed.append(op.target)
                continue
            }
            if case .write = op { outcome.written += 1 } else { outcome.undone += 1 }
        }
        manifest.forget(plan.forget.filter { !outcome.failed.contains($0) })
        saveManifest()
        return outcome
    }

    @discardableResult
    private func saveManifest() -> Bool {
        do {
            try store.saveManifest(manifest)
            return true
        } catch {
            platform.log("manifest.json could not be written")
            return false
        }
    }

    /// Undoes every change made outside the tool's own files and switches the tool off.
    public func restore(for audience: Audience = .commandLine) -> (clean: Bool, text: String) {
        var config = driver.config
        config.enabled = false
        config.startAtLogin = false
        sessionProbe = nil
        // Undone against the switched-off configuration even when that cannot be saved; the
        // answer then says so, and is not a clean one.
        let saved = commit(config)
        if !saved { driver.setConfig(config) }
        let outcome = reconcile(unwantedLoginItemGoes: true)
        driver.refresh()

        var lines = [t(.cliRestoreDone, ["count": String(outcome.undone)])]
        if !saved { lines.append(t(.cliWriteFailed)) }
        for conflict in outcome.conflicts { lines.append(t(.cliRestoreConflict, ["target": conflict.target.displayName])) }
        for target in outcome.failed { lines.append(t(.cliRestoreFailed, ["target": target.displayName])) }
        let disguised = driver.rows().filter { $0.status == .stale }.map { name($0.bundleID) }
        if !disguised.isEmpty { lines.append(t(.cliStillDisguised, ["apps": disguised.joined(separator: ", ")])) }
        if driver.config.carrier == .system, let home = driver.config.homeZone, !Planner.same(home, driver.world.systemZone) {
            lines.append(t(.cliSystemZoneReminder, ["zone": driver.world.systemZone, "home": home]))
        }
        if saved { lines.append(t(Service.wording(.cliRestoreSwitchedOff, for: audience))) }
        // Said once, by the restore that had to work without the journal; one that follows and
        // finds nothing left to undo is a clean one.
        let journalWasLost = manifestWasReset
        manifestWasReset = false
        if journalWasLost { lines.append(t(.noticeFileReset, ["file": "manifest.json"])) }
        return (saved && !journalWasLost && outcome.conflicts.isEmpty && outcome.failed.isEmpty, lines.joined(separator: "\n"))
    }

    // MARK: Quitting

    /// Quits once the restarts that are under way have finished (or after `quitDrain` seconds).
    /// `handover` is the installer replacing the app: promises are kept on disk for the next version.
    /// `completion` runs after everything is on disk and before the host is asked to end the process.
    public func beginQuit(handover: Bool, completion: @escaping () -> Void) {
        guard quitMode == nil else { completion(); return }
        quitMode = handover ? .handover : .plain
        driver.send(.beginShutdown)
        let done: Outcome = (CLIExit.ok, "")
        quitWaiter = wait(request: "", for: nil, seconds: Service.quitDrain, check: { [weak self] in
            guard let self = self else { return done }
            return Planner.inFlight(self.driver.state) ? nil : done
        }, onTimeout: { done }, reply: { [weak self] _ in
            guard let self = self else { return }
            self.finishQuit(handover: handover)
            completion()
            self.endProcess()
        })
        evaluateWaiters()
    }

    /// A logout or shutdown was announced. It may still be cancelled, so the tool keeps running:
    /// promises are dropped (reopening an app now could hold the logout up) and nothing automatic
    /// happens for a while. Whoever was waiting for a restart hears that it was abandoned, unless
    /// its reopen is already with the system: that one goes through and reports for itself.
    public func noteLogoutAnnounced() {
        guard quitMode == nil else {
            // A quit is waiting for restarts that are under way. The session is ending: it
            // waits no longer, or the logout would be held up for as long as that takes.
            quitForLogout()
            return
        }
        driver.send(.powerOff)
    }

    /// The session is ending now: nothing is waited for, every promise is dropped.
    public func quitForLogout() {
        quitMode = .plain
        finishQuit(handover: false)
    }

    /// Runs once, whoever gets here first. Everything is on disk before the waiter of a quit that
    /// is under way gets its answer, because that answer ends the process.
    private func finishQuit(handover: Bool) {
        guard !quitFinishing else { return }
        quitFinishing = true
        // Everybody still waiting gets an answer before the process goes away.
        for waiter in waiters where waiter.id != quitWaiter { resolve(waiter.id, (CLIExit.error, t(.cliShuttingDown))) }
        // And so does every request that was taken from the inbox and not handled yet: the
        // process may be gone before the look that took them gets back to them.
        let unhandled = taken
        taken = []
        for request in unhandled { handle(request) { [weak self] response in self?.send(response) } }
        endSessionProbe()
        if handover {
            // The next version picks up where this one stops, by the rules for a tool that died.
            do { try store.saveState(driver.state) } catch { platform.log("state.json could not be written") }
        } else {
            driver.send(.powerOff)
        }
        // What is on disk now is final: a timer that still fires before the process is gone changes nothing.
        driver.stop()
        quitFinished = true
        if let waiting = quitWaiter { resolve(waiting, (CLIExit.ok, "")) }
    }

    // MARK: The self-check's variables in the login session

    static let sessionProbeTargets: [OwnedTarget] = [.sessionEnv(name: "TZ"), .sessionEnv(name: "__XPC_TZ")]

    public enum SessionProbeStart: Equatable, Sendable {
        /// Both variables are set, and the journal on disk says so.
        case started
        /// The session already holds one of them, and not from this tool: nothing was touched.
        case occupied
        /// Not set, or set and taken back again.
        case failed
    }

    /// Puts a zone into the login session for the self-check, the way every change outside the
    /// tool's files is made: journal first. A tool that dies in those seconds leaves the two
    /// entries on disk, and its next start, a restore or the uninstaller takes the variables back.
    public func beginSessionProbe(_ zone: ZoneID) -> SessionProbeStart {
        guard quitMode == nil, sessionProbe == nil, ZoneCatalog.isPassable(zone) else { return .failed }
        // Both names are looked at before either is written: a variable somebody else set is
        // never replaced, and never joined by half a pair.
        for target in Service.sessionProbeTargets where host.read(target) != nil && manifest.entry(for: target) == nil {
            return .occupied
        }
        sessionProbe = zone
        let outcome = reconcile(only: Set(Service.sessionProbeTargets))
        let inPlace = Service.sessionProbeTargets.allSatisfy { host.read($0) == .string(zone) && manifest.entry(for: $0) != nil }
        guard inPlace, outcome.failed.isEmpty, outcome.conflicts.isEmpty, outcome.foreign.isEmpty else {
            endSessionProbe()
            return .failed
        }
        return .started
    }

    /// Whether the zone variable the login session holds right now is one this tool put there
    /// (the self-check's, or what a run that died during the self-check left): it is about to
    /// be taken back, and nothing is to depend on it.
    public var sessionZoneIsOurs: Bool {
        let target = OwnedTarget.sessionEnv(name: "TZ")
        guard let entry = manifest.entry(for: target), let found = host.read(target) else { return false }
        return found == entry.ours
    }

    /// Takes the self-check's variables back. Safe at any time, also while the tool is quitting.
    public func endSessionProbe() {
        guard sessionProbe != nil || Service.sessionProbeTargets.contains(where: { manifest.entry(for: $0) != nil }) else { return }
        sessionProbe = nil
        reconcile(only: Set(Service.sessionProbeTargets))
    }

    // MARK: The menu

    /// Carries out a click in the status menu. Things that need a window are left to the host.
    public func perform(_ command: MenuCommand) {
        guard quitMode == nil else { return }
        performDepth += 1
        defer {
            performDepth -= 1
            noteIfStateDirectoryIsGone()
            leaveIfStateDirectoryIsGone()
        }
        switch command {
        case .toggleEnabled:
            var config = driver.config
            config.enabled.toggle()
            _ = commit(config)
        case .relaunch(let app):
            // A click on an app that is busy changes nothing, and its "busy" would be taken
            // for the answer by a command that is waiting for that app.
            guard !Planner.isBusy(app, driver.state) else { return }
            driver.send(.userRelaunch(bundleID: app, urls: []))
        case .cancelRelaunch(let app):
            driver.send(.userCancelRelaunch(app))
        case .launch(let app):
            driver.refresh()
            guard !Planner.isBusy(app, driver.state) else { return }
            if let path = driver.world.appPaths[app] ?? host.installedPath(of: app) {
                driver.send(.userLaunch(bundleID: app, bundlePath: path, urls: [], args: []))
            }
        case .relaunchAll:
            driver.refresh()
            for app in Planner.pendingRelaunch(driver.state, config: driver.config, world: driver.world) {
                driver.send(.userRelaunch(bundleID: app, urls: []))
            }
        case .toggleStartAtLogin:
            let before = driver.config
            var config = before
            // The line shows what the system reports, and the click asks for the opposite of
            // that: after the item was removed in System Settings the setting can still say "on".
            config.startAtLogin = host.read(.loginItem) != .bool(true)
            if commit(config) {
                let outcome = reconcile(unwantedLoginItemGoes: !config.startAtLogin)
                if outcome.failed.contains(.loginItem) || outcome.conflicts.contains(where: { $0.target == .loginItem }) {
                    _ = commit(before)
                    _ = reconcile(writes: false)
                }
            }
            onChange?()
        case .restoreAll:
            // Shown in a dialog by the menu: nobody there is at a command line.
            onMessage?(restore(for: .window).text)
            onChange?()
        case .quit:
            beginQuit(handover: false, completion: {})
        case .openWindow, .openZone, .openScope, .openHardening, .openDoctor, .openSettings, .showAbout, .openIssue, .checkNow, .setProtection:
            // What is shown is the app's business; it hears of these clicks itself.
            break
        }
    }
}

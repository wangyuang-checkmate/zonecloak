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
    func showMenu(holdSeconds: Double)
    func showSettings()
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
    private var manifestWasReset = false
    private var answeringBatch = false
    private var terminationOwed = false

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
        switch store.loadConfig(now: now) {
        case .value(let loaded): config = loaded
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

        var state: EngineState
        switch store.loadState(now: now) {
        case .value(let loaded): state = loaded
        case .missing: state = EngineState()
        case .unreadable:
            state = EngineState()
            reset("state.json")
        }
        // TRIAL S4: state.json is writable by any process of the user. Arguments this version never
        // passes, addresses it would not accept and keys that are no bundle identifiers are not taken from it.
        for (key, entry) in state.ledger { state.ledger[key]?.args = entry.args.filter { Planner.toolArguments.contains($0) } }
        for (bundleID, intent) in state.intents {
            guard CLIProtocol.isBundleIdentifier(bundleID) else { state.intents[bundleID] = nil; continue }
            state.intents[bundleID]?.args = intent.args.filter { Planner.toolArguments.contains($0) }
            state.intents[bundleID]?.urls = intent.urls.filter(CLIProtocol.isAllowedURL)
        }
        switch store.loadManifest(now: now) {
        case .value(let loaded): manifest = loaded
        case .missing: manifest = Manifest()
        case .unreadable:
            manifest = Manifest()
            manifestWasReset = true
            reset("manifest.json")
        }
        notices = found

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

    /// A configuration as the tool will use it: zones it cannot use are taken out here, once,
    /// rather than at every place that reads them. The file may have been edited by hand.
    static func sanitized(_ config: Config, catalog: ZoneCatalog, systemZone: ZoneID) -> Config {
        var out = config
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
        _ = reconcile()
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
    private func withRestartHint(_ text: String) -> String {
        let pending = Planner.pendingRelaunch(driver.state, config: driver.config, world: driver.world).count
        return pending > 0 ? text + "\n" + t(.cliNeedRestart, ["count": String(pending)]) : text
    }

    // MARK: The inbox

    /// Takes every request that is waiting and answers it, or starts answering it.
    public func pollInbox() {
        let now = platform.now()
        let taken = store.takeRequests(now: now)
        for rejected in taken.rejected {
            platform.log("inbox: dropped \(rejected.fileName): \(rejected.reason)")
            // Whoever wrote a file with a request's name may be waiting: tell them rather than let them time out.
            if let id = rejected.id {
                send(CLIResponse(id: id, exitCode: CLIExit.usage, output: t(.cliInvalidRequest, ["reason": rejected.reason])))
            }
        }
        // TRIAL S5: the process is not ended while requests taken in this look are unanswered.
        answeringBatch = true
        // Quits last: what arrived in the same look is carried out before the tool leaves.
        func isQuit(_ request: CLIRequest) -> Bool { if case .quit = request.command { return true } else { return false } }
        for request in taken.requests.filter({ !isQuit($0) }) + taken.requests.filter(isQuit) {
            handle(request) { [weak self] response in self?.send(response) }
        }
        answeringBatch = false
        store.sweepOutbox(now: now)
        if terminationOwed {
            terminationOwed = false
            host.terminate()
        }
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
    }

    // MARK: Commands

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    public func handle(_ request: CLIRequest, reply: @escaping (CLIResponse) -> Void) {
        let id = request.id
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
            let text = t(.cliRuleSet, ["app": name(app), "mode": self.modeText(mode), "enforce": t(enforce == .auto ? .enforceAuto : .enforceAsk)])
            reply(ok(withRestartHint(text)))

        case .removeRule(let app):
            var config = driver.config
            guard config.rules[app] != nil else { reply(failed(t(.cliNoSuchRule, ["app": app]))); return }
            config.rules[app] = nil
            guard commit(config) else { reply(failed(t(.cliWriteFailed))); return }
            reply(ok(withRestartHint(t(.cliRuleRemoved, ["app": name(app)]))))

        case .setStartAtLogin(let on):
            var config = driver.config
            config.startAtLogin = on
            guard commit(config) else { reply(failed(t(.cliWriteFailed))); return }
            let outcome = reconcile(unwantedLoginItemGoes: !on)
            if outcome.failed.contains(.loginItem) || outcome.conflicts.contains(where: { $0.target == .loginItem }) {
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
                relaunch(app, urls: urls, id: id, reply: reply)
            } else {
                launch(app, path: path, urls: urls, id: id, reply: reply)
            }

        case .relaunch(let app):
            driver.refresh()
            guard !Planner.isBusy(app, driver.state) else { reply(refused(t(.cliBusy, ["app": name(app)]))); return }
            relaunch(app, urls: [], id: id, reply: reply)

        case .relaunchAll:
            driver.refresh()
            let pending = Planner.pendingRelaunch(driver.state, config: driver.config, world: driver.world)
            guard !pending.isEmpty else { reply(ok(t(.cliNothingPending))); return }
            let names = pending.map(name).joined(separator: ", ")
            for app in pending { driver.send(.userRelaunch(bundleID: app, urls: [])) }
            reply(ok(t(.cliRestartingAll, ["apps": names])))

        case .cancel(let app):
            switch driver.state.intents[app]?.phase {
            case .waitingQuit?, .awaitingUser?:
                driver.send(.userCancelRelaunch(app))
                reply(ok(t(.cliCancelled, ["app": name(app)])))
            default:
                reply(ok(t(.cliNothingToCancel, ["app": name(app)])))
            }

        case .resume(let app):
            guard driver.state.guardState.paused.contains(app) else { reply(ok(t(.cliNotPaused, ["app": name(app)]))); return }
            driver.send(.userResume(app))
            reply(ok(t(.cliResumed, ["app": name(app)])))

        case .doctor(let session, let browsers):
            // A waiter, so that the caller is answered even if the self-check never comes back or the tool quits.
            let waiter = wait(request: id, for: nil, seconds: Service.doctorLimit,
                              onTimeout: { [weak self] in (CLIExit.timeout, self?.t(.cliDoctorUnavailable) ?? "") }, reply: reply)
            host.runDoctor(DoctorOptions(session: session, browsers: browsers)) { [weak self] report in
                guard let self = self else { return }
                var full = report
                full.owned = self.ownedNames()
                self.resolve(waiter, (full.passed ? CLIExit.ok : CLIExit.error, full.render(self.language)))
            }

        case .restore:
            let result = restore()
            reply(CLIResponse(id: id, exitCode: result.clean ? CLIExit.ok : CLIExit.conflicts, output: result.text))

        case .quit(let handover):
            beginQuit(handover: handover) { [weak self] in
                guard let self = self else { return }
                reply(ok(self.t(.cliQuitting)))
            }

        case .debugShowMenu(let hold):
            host.showMenu(holdSeconds: hold)
            reply(ok(""))

        case .debugShowSettings:
            host.showSettings()
            reply(ok(""))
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
    private func launch(_ app: BundleID, path: String, urls: [String], id: String, reply: @escaping (CLIResponse) -> Void) {
        let timing = driver.config.timing
        let say = phrase(for: app)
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
    private func relaunch(_ app: BundleID, urls: [String], id: String, reply: @escaping (CLIResponse) -> Void) {
        let timing = driver.config.timing
        let say = phrase(for: app)
        wait(request: id, for: app, seconds: timing.quitTimeout + timing.reopenDelay + timing.launchTimeout + 10, onReport: { kind in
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
            case .abandoned(.alreadyRunning): return (CLIExit.error, say(.cliStartedElsewhere, [:]))
            case .abandoned: return (CLIExit.error, say(.cliAbandoned, [:]))
            }
        }, onTimeout: { (CLIExit.timeout, say(.cliNoAnswer, [:])) }, reply: reply)
        driver.send(.userRelaunch(bundleID: app, urls: urls))
    }

    /// Sentences about one app, with its name and wanted zone filled in at the time they are said.
    private func phrase(for app: BundleID) -> (StringKey, [String: String]) -> String {
        return { [weak self] key, extra in
            guard let self = self else { return "" }
            var parameters = ["app": self.name(app), "zone": self.zoneText(app)]
            for (name, value) in extra { parameters[name] = value }
            return self.t(key, parameters)
        }
    }

    // MARK: Status

    public func menuInput(features: MenuFeatures = .minimal) -> MenuInput {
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
                         startAtLogin: driver.config.startAtLogin, zoneChosen: driver.config.zoneChosen)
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
        return desired
    }

    /// Brings the outside world to what the configuration asks for: journal first, then write.
    @discardableResult
    public func reconcile(unwantedLoginItemGoes: Bool = false) -> ReconcileOutcome {
        var outcome = ReconcileOutcome()
        let plan = manifest.plan(desired: desiredExternalState(), current: { [host] in host.read($0) }, now: platform.now())
        outcome.conflicts = plan.conflicts
        outcome.foreign = plan.foreign
        manifest.record(plan.record.filter { Service.isAllowed($0.target) })
        // TRIAL S3: journal first, then write; no journal, no write.
        let journalled = saveManifest()
        var ops = plan.ops
        // TRIAL S9: the login item is this app's own registration, journal entry or not. Taken
        // back only when somebody says that it is not wanted, never at a start of the tool.
        if unwantedLoginItemGoes, desiredExternalState()[.loginItem] == nil, manifest.entry(for: .loginItem) == nil,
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
    public func restore() -> (clean: Bool, text: String) {
        var config = driver.config
        config.enabled = false
        config.startAtLogin = false
        // TRIAL S1: undo against the switched-off configuration even when it cannot be saved.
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
        if saved { lines.append(t(.cliRestoreSwitchedOff)) }
        if manifestWasReset { lines.append(t(.noticeFileReset, ["file": "manifest.json"])) }
        return (saved && !manifestWasReset && outcome.conflicts.isEmpty && outcome.failed.isEmpty, lines.joined(separator: "\n"))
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
        wait(request: "", for: nil, seconds: Service.quitDrain, check: { [weak self] in
            guard let self = self else { return done }
            return Planner.inFlight(self.driver.state) ? nil : done
        }, onTimeout: { done }, reply: { [weak self] _ in
            guard let self = self else { return }
            self.finishQuit(handover: handover)
            completion()
            if self.answeringBatch { self.terminationOwed = true } else { self.host.terminate() }
        })
        evaluateWaiters()
    }

    /// A logout or shutdown was announced. It may still be cancelled, so the tool keeps running:
    /// promises are dropped (reopening an app now could hold the logout up) and nothing automatic
    /// happens for a while. Whoever was waiting for a restart hears that it was abandoned.
    public func noteLogoutAnnounced() {
        guard quitMode == nil else { return }
        driver.send(.powerOff)
    }

    /// The session is ending now: nothing is waited for, every promise is dropped.
    public func quitForLogout() {
        quitMode = .plain
        finishQuit(handover: false)
    }

    private func finishQuit(handover: Bool) {
        // Everybody still waiting gets an answer before the process goes away.
        for waiter in waiters { resolve(waiter.id, (CLIExit.error, t(.cliShuttingDown))) }
        if handover {
            // The next version picks up where this one stops, by the rules for a tool that died.
            do { try store.saveState(driver.state) } catch { platform.log("state.json could not be written") }
        } else {
            driver.send(.powerOff)
        }
        // What is on disk now is final: a timer that still fires before the process is gone changes nothing.
        driver.stop()
    }

    // MARK: The menu

    /// Carries out a click in the status menu. Things that need a window are left to the host.
    public func perform(_ command: MenuCommand) {
        guard quitMode == nil else { return }
        switch command {
        case .toggleEnabled:
            var config = driver.config
            config.enabled.toggle()
            _ = commit(config)
        case .relaunch(let app):
            // TRIAL S10: a click on an app that is busy is nobody's answer.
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
            var config = driver.config
            config.startAtLogin.toggle()
            if commit(config) { _ = reconcile(unwantedLoginItemGoes: !config.startAtLogin) }
            onChange?()
        case .restoreAll:
            onMessage?(restore().text)
            onChange?()
        case .quit:
            beginQuit(handover: false, completion: {})
        case .openZone, .openScope, .openHardening, .openDoctor, .openSettings:
            break
        }
    }
}

import AppKit
import ZCCore
import ZCMac

/// The 0.3.0 agent (spec v2 §4): wires `AgentService` to macOS, the window and the menu, and
/// decides how the process starts and ends.
///
/// - Started by launchd as the user's LaunchAgent (`ZC_STARTED_BY=launchd`): the agent, without
///   its window. Opened by a person: the agent too (one per state directory, `Store.beginAppStart`)
///   and the window; when the agent runs already, it is asked for its window and this start leaves.
/// - A start outside launchd (a person, the command line) that finds no agent running while
///   launchd's job runs one for this state directory has launchd start it, hands it the wish for
///   the window, and leaves (`LaunchPolicy.firstStart`).
/// - No app is ever started with a zone of its own: 0.2's engine is not run (no TZ, no __XPC_TZ).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: Store!
    private var log: FileLog!
    private var host: AppHost!
    private var agent: AgentService!
    private var bridge: AgentWindow!
    private var statusMenu: StatusMenu!
    private var windowDriver: WindowDriver!
    private var mainWindow: MainWindowController!
    private let zones = ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers)
    /// A file that is there while a window is being brought up. Found at a start, it says that
    /// the process ended in the middle of that, and the window is then not opened unasked.
    private var windowMark: URL { store.home.appendingPathComponent("window-opening") }
    private var watcher: DirectoryWatcher?
    private var network: NetworkWatch?
    private var timers: [Timer] = []
    private var observers: [NSObjectProtocol] = []
    private var signalSources: [DispatchSourceSignal] = []
    /// When the system last announced a logout or shutdown.
    private var logoutAnnouncedAt: Date?
    /// The order of answer and reply when the system asks whether the process may end.
    private var gate = TerminationGate()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The agent's own environment must never decide what it reads as the system zone.
        unsetenv("TZ")
        unsetenv("TZFILE")
        NSTimeZone.resetSystemTimeZone()

        let environment = ProcessInfo.processInfo.environment
        let startedBy = environment[CommandLineTool.startedByVariable]
        let forCommand = startedBy == CommandLineTool.startedByCommandLine
        let byLaunchd = startedBy == CommandLineTool.startedByLaunchd
        // The mark is not handed on to anything this process starts.
        unsetenv(CommandLineTool.startedByVariable)
        store = Store(home: Store.defaultHome(environment: environment, homeDirectory: NSHomeDirectory()))
        do {
            try store.prepare()
        } catch {
            exit(1)
        }
        log = FileLog(directory: store.logsURL, catalog: zones)
        let began = Date()
        let origin: Store.StartOrigin = forCommand ? .commandLine : .plain
        let outcome = store.beginAppStart(origin: origin, now: { Date().timeIntervalSince1970 })
        let waited = String(format: "%.1f", Date().timeIntervalSince(began))
        let how = byLaunchd ? "started by launchd" : forCommand ? "started for a command" : "started"
        let loginTime = MacPlatform.sessionLoginTime()
        let opened = NSAppleEventManager.shared().currentAppleEvent
        let facts = LaunchFacts(
            startedForCommand: forCommand,
            markedAsLoginItemStart: opened?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem,
            secondsSinceLogin: loginTime.map { began.timeIntervalSince1970 - $0 },
            // 0.3.0 starts with the session through its LaunchAgent, which says so itself.
            loginItemRegistered: false,
            lastWindowOpenCrashed: FileManager.default.fileExists(atPath: windowMark.path))
        let grace = Timing().loginGrace
        guard outcome == .run else {
            var leaves = "process \(getpid()), \(how), leaves after \(waited) s: \(AppDelegate.reason(outcome))"
            // A person opened the app while the agent runs: the agent shows its window. launchd's
            // own start of a second agent asks for nothing.
            if !byLaunchd, case .askRunningAppForWindow(let pid) = LaunchPolicy.secondStart(origin: origin, outcome: outcome, facts, loginGrace: grace) {
                let request = CLIRequest(id: UUID().uuidString, createdAt: Date().timeIntervalSince1970, command: .showWindow(page: nil))
                let asked = (try? store.submit(request)) != nil
                if let running = NSRunningApplication(processIdentifier: pid) {
                    NSApplication.shared.yieldActivation(to: running)
                    running.activate()
                }
                leaves += asked ? "; asked process \(pid) for its window" : "; could not ask process \(pid) for its window"
            }
            log.write(leaves)
            exit(0)
        }
        // A start outside launchd that found the state directory free leaves the agent to
        // launchd's job when that job runs one for this directory: next to it this process would
        // hold the lock, launchd's agent would leave and come back every ten seconds, and the window
        // would ask for a login item that is there (field review INST-3, RT-2).
        if !byLaunchd {
            let jobRuns = LaunchPolicy.jobRunsTheAgent(CommandLineTool.agentJob(), stateHome: store.home, homeDirectory: NSHomeDirectory())
            if case .leaveToJob(let askForWindow) = LaunchPolicy.firstStart(startedByLaunchd: byLaunchd, origin: origin, facts,
                                                                            jobRunsTheAgent: jobRuns, loginGrace: grace) {
                leaveToJob(askForWindow: askForWindow, how: how, waited: waited)
            }
        }

        let version = CommandLineTool.version
        host = AppHost(log: log)
        agent = AgentService(store: store, host: host, catalog: zones, version: version, language: CommandLineTool.language(environment),
                             startedByLaunchd: byLaunchd, seed: UInt64.random(in: UInt64.min...UInt64.max))
        host.onWake = { [weak self] in
            MainActor.assumeIsolated { self?.agent.wake() }
        }
        bridge = AgentWindow(agent: agent, zones: zones)
        let bridge = self.bridge!
        // The window is there to be asked for before the first look at the inbox (in `start`):
        // a command line may have started this process for no other reason than to show it.
        windowDriver = WindowDriver(state: { bridge.state() }, perform: { effect, answer in bridge.perform(effect, answer: answer) })
        let fileLog: FileLog = log
        mainWindow = MainWindowController(model: windowDriver.model, home: store.home, log: { fileLog.write($0) })
        windowDriver.window = { [weak self] in self?.mainWindow.nsWindow }
        // Coming back to the window after a while: what it shows may be stale.
        mainWindow.onFocus = { [weak self] in self?.windowDriver.prepareToShow() }
        mainWindow.onClose = { [weak self] in self?.windowDriver.windowClosed() }
        statusMenu = StatusMenu(state: { bridge.state() })
        statusMenu.onOpenWindow = { [weak self] in self?.showWindow(WindowRequest(), completion: { _ in }) }
        statusMenu.onQuit = { [weak self] in self?.agent.beginQuit(handover: false) {} }
        host.onShowWindow = { [weak self] request, completion in
            MainActor.assumeIsolated {
                guard let self = self else { return completion("") }
                self.showWindow(request, completion: completion)
            }
        }
        host.onWindowText = { [weak self] request in
            MainActor.assumeIsolated { () -> String in self?.windowDriver.text(request) ?? "" }
        }
        host.onPressControl = { [weak self] id in
            MainActor.assumeIsolated { () -> String? in
                guard let self = self else { return "there is no window" }
                guard self.mainWindow.isVisible else { return "the window is not open" }
                return self.windowDriver.press(id)
            }
        }
        host.onShowMenu = { [weak self] seconds in
            MainActor.assumeIsolated { self?.statusMenu.show(holdSeconds: seconds) }
        }
        host.onTerminate = { [weak self] in
            MainActor.assumeIsolated { self?.finishTermination() }
        }
        agent.onChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.statusMenu.refresh()
                if self.mainWindow.isVisible { self.windowDriver.refresh() }
            }
        }
        MainMenu.install(language: agent.language, target: self, quit: #selector(quitFromMenu(_:)))

        observe()
        log.write("\(how), version \(version), process \(getpid()), waited \(waited) s for the state directory")
        // The mark of a window that never came up has been read (into `facts`); the next start is
        // a fresh try. Taken away before the first look at the inbox: a request waiting there may
        // show the window, and that window's own mark has to stay.
        try? FileManager.default.removeItem(at: windowMark)
        agent.start()
        statusMenu.refresh()

        let decision = LaunchPolicy.windowAtLaunch(facts, loginGrace: grace)
        let show = !byLaunchd && decision.show
        log.write("window at start: \(show ? "yes" : "no") (\(byLaunchd ? "started by launchd as the agent" : decision.why))")
        if show { showWindow(WindowRequest(), completion: { _ in }) }
    }

    /// Leaves the agent to launchd's job (`LaunchPolicy.FirstStart.leaveToJob`): the wish for the
    /// window goes to the inbox, launchd starts the job, and only then does this process let go of
    /// the lock and leave, before launchd's agent looks for it. Should launchd refuse, this process
    /// is the agent after all: the wish is taken back, and the window comes as at any start.
    private func leaveToJob(askForWindow: Bool, how: String, waited: String) {
        var asked: CLIRequest?
        if askForWindow {
            let request = CLIRequest(id: UUID().uuidString, createdAt: Date().timeIntervalSince1970, command: .showWindow(page: nil))
            if (try? store.submit(request)) != nil { asked = request }
            // A person opened the app: the job's agent may come to the front with its window. It
            // does not run yet, so it is named by its bundle.
            if let identifier = Bundle.main.bundleIdentifier {
                NSApplication.shared.yieldActivation(toApplicationWithBundleIdentifier: identifier)
            }
        }
        guard CommandLineTool.kickstartAgentJob() else {
            if let request = asked { store.withdraw(id: request.id) }
            log.write("process \(getpid()), \(how): launchd did not start its job; this process is the agent")
            return
        }
        store.releaseLock()
        var leaves = "process \(getpid()), \(how), leaves after \(waited) s: launchd's job runs the agent"
        if askForWindow { leaves += asked != nil ? "; asked it for its window" : "; could not ask it for its window" }
        log.write(leaves)
        exit(0)
    }

    // MARK: The window

    /// Opens the app while it runs: from the Finder, the Dock or Launchpad.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow(WindowRequest(), completion: { _ in })
        return false
    }

    /// The agent goes on working in the menu bar when its window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func showWindow(_ request: WindowRequest, completion: @escaping (String) -> Void) {
        if request.close {
            mainWindow.close()
        } else {
            windowDriver.apply(request)
            // Gone again two seconds after the window is up; see `windowMark`.
            _ = FileManager.default.createFile(atPath: windowMark.path, contents: nil, attributes: [.posixPermissions: 0o600])
            mainWindow.show(dark: request.wantsFacts ? request.dark : nil)
            let mark = windowMark
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { try? FileManager.default.removeItem(at: mark) }
        }
        guard request.wantsFacts else { return completion("") }
        // The answer waits until the window has drawn itself (or has gone from the screen).
        let name = [request.sample ?? "real", windowDriver.model.content.page.rawValue, request.language == .zhHans ? "zh" : "en",
                    request.dark ? "dark" : "light"].joined(separator: "-")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            MainActor.assumeIsolated {
                let item: [String: Any] = self?.statusMenu?.facts ?? [:]
                completion(self?.mainWindow.facts(name: name, extra: ["statusItem": item]) ?? "{}")
            }
        }
    }

    /// "Quit ZoneCloak" in the app's own menu: the window asks first, as its own button does.
    @objc private func quitFromMenu(_ sender: Any?) {
        showWindow(WindowRequest(page: .settings), completion: { _ in })
        windowDriver.askToQuit()
    }

    private static func reason(_ outcome: Store.StartOutcome) -> String {
        switch outcome {
        case .run: return "it runs"
        case .nothingToAnswer: return "no command is waiting for an answer"
        case .appAlreadyRuns(let pid): return "the agent is already running as process \(pid)"
        case .lockBusy: return "the state directory stayed in use"
        }
    }

    // MARK: What the system reports

    private func observe() {
        let workspace = NSWorkspace.shared.notificationCenter
        // Apps that start: hints for the helper, which stops a protected one at once while its
        // lock holds (only the pid goes; the helper looks at the process itself).
        observers.append(workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                guard let pid = pid else { return }
                self?.agent.notice(.appLaunched(pid))
            }
        })
        // A logout, restart or shut down was asked for: nothing is frozen while the session ends
        // (a stopped app cannot answer the request to quit).
        observers.append(workspace.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.logoutAnnouncedAt = Date()
                self?.agent.notice(.sessionEnding)
            }
        })
        // The user came back to this session (fast user switching): it goes on.
        observers.append(workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.logoutAnnouncedAt = nil
                self?.agent.notice(.sessionResumed)
            }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.agent.notice(.woke) }
        })
        network = NetworkWatch { [weak self] in
            MainActor.assumeIsolated { self?.agent.notice(.networkChanged) }
        }
        watcher = DirectoryWatcher(directory: store.inboxURL) { [weak self] in
            MainActor.assumeIsolated { self?.agent.pollInbox() }
        }
        // The inbox is looked at now and then in case a change notification was missed.
        let sweeper = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.agent.pollInbox() }
        }
        RunLoop.main.add(sweeper, forMode: .common)
        timers.append(sweeper)
        // launchctl bootout, a shutdown: what the agent stopped itself goes on before it ends, and
        // when the session is ending the helper hears so before this process goes.
        for number in [SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self = self else { exit(0) }
                    if self.sessionIsEnding { self.agent.endWithSession() } else { self.agent.endNow() }
                    exit(0)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: Ending

    /// A logout, restart or shut down was announced, and not longer ago than the agent and the
    /// helper keep a session "ending": a logout that was called off does not make every later end
    /// of this process (an update, an uninstall) suspend the lock again for that long.
    private var sessionIsEnding: Bool {
        logoutAnnouncedAt.map { Date().timeIntervalSince($0) < ProtectionAgent.sessionEndingLimit } ?? false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if gate.mayTerminate { return .terminateNow }
        gate.beginDeciding()
        if sessionIsEnding {
            // The session is ending: do not hold it up for longer than the helper takes to hear
            // that it does (two seconds at most), which lets the protected apps go on so that
            // they can answer the request to quit.
            agent.endWithSession()
            _ = gate.decide(quitFinished: true)
            return .terminateNow
        }
        agent.beginQuit(handover: false) {}
        _ = gate.decide(quitFinished: true)
        return .terminateNow
    }

    /// Every answer is written: the process may go.
    private func finishTermination() {
        switch gate.finished() {
        case .nothing: break
        case .reply: NSApplication.shared.reply(toApplicationShouldTerminate: true)
        case .terminate: NSApplication.shared.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        agent?.endNow()
        // An orderly end inside the two seconds after a window came up is not a window that
        // failed (a process that dies never gets here).
        if store != nil { try? FileManager.default.removeItem(at: windowMark) }
    }
}

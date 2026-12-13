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
///   the window, and leaves (`LaunchPolicy.firstStart`). An agent that launchd did not start does
///   the same once it finds that job set up while it runs: a copy opened from the download, with
///   the installer run since (`AgentService.lookAtJob`).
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
    /// "About ZoneCloak" (0.4.2), and the language a test asked it in (`nil`: the agent's).
    private var aboutWindow: AboutWindowController!
    private var aboutLanguage: Language?
    /// 0.4.0: the user's notifications, the updater (its host is held here: the coordinator holds
    /// it unowned) and what the agent does by itself.
    private var notifier: Notifier!
    private var updateHost: AgentUpdateHost!
    private var updates: UpdateCoordinator?
    private var automation: AgentAutomation!
    /// The helper's public folder, where the result of an installed update appears; `nil` while
    /// that folder is not there (looked for again by the sweep).
    private var resultWatcher: DirectoryWatcher?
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
        // launchd's job is looked at before the state directory is taken, not while it is held:
        // the look runs launchctl twice, and launchd's own start, finding the directory held by a
        // live app that long, would leave again (review INSTALL-1).
        let job = byLaunchd ? AgentJob.notInstalled : CommandLineTool.agentJob()
        var outcome = store.beginAppStart(origin: origin, now: { Date().timeIntervalSince1970 })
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
        // A start outside launchd that found the state directory free leaves the agent to
        // launchd's job when that job runs one for this directory: next to it this process would
        // hold the lock, launchd's agent would leave and come back every ten seconds, and the window
        // would ask for a login item that is there (field review INST-3, RT-2).
        var wishWaits = false
        if outcome == .run, !byLaunchd {
            let jobRuns = LaunchPolicy.jobRunsTheAgent(job, stateHome: store.home, homeDirectory: NSHomeDirectory())
            if case .leaveToJob(let askForWindow) = LaunchPolicy.firstStart(startedByLaunchd: byLaunchd, origin: origin, facts,
                                                                            jobRunsTheAgent: jobRuns, loginGrace: grace) {
                // The wish for the window, the lock let go, then launchd: `LaunchPolicy.leaveToJob`.
                switch LaunchPolicy.leaveToJob(store: store, job: job, askForWindow: askForWindow, origin: origin,
                                               kickstart: { CommandLineTool.kickstartAgentJob() },
                                               bootstrap: { CommandLineTool.bootstrapAgentJob() }) {
                case .left(let asked):
                    var leaves = "process \(getpid()), \(how), leaves after \(waited) s: launchd's job runs the agent"
                    if askForWindow { leaves += asked ? "; asked it for its window" : "; could not ask it for its window" }
                    log.write(leaves)
                    endForJob(askedForWindow: asked)
                case .stays:
                    // The window comes as at any start: the wish was taken back.
                    log.write("process \(getpid()), \(how): launchd did not start its job; this process is the agent")
                case .lost(let found, let asked):
                    // An agent came up after all: this start goes on as one that found it running.
                    outcome = found
                    wishWaits = asked
                }
            }
        }
        guard outcome == .run else {
            var leaves = "process \(getpid()), \(how), leaves after \(waited) s: \(AppDelegate.reason(outcome))"
            // A person opened the app while the agent runs: the agent shows its window. launchd's
            // own start of a second agent asks for nothing.
            if !byLaunchd, case .askRunningAppForWindow(let pid) = LaunchPolicy.secondStart(origin: origin, outcome: outcome, facts, loginGrace: grace) {
                let request = CLIRequest(id: UUID().uuidString, createdAt: Date().timeIntervalSince1970, command: .showWindow(page: nil))
                // (A wish left for launchd's job waits in the inbox already.)
                let asked = wishWaits || (try? store.submit(request)) != nil
                if let running = NSRunningApplication(processIdentifier: pid) {
                    NSApplication.shared.yieldActivation(to: running)
                    running.activate()
                }
                leaves += asked ? "; asked process \(pid) for its window" : "; could not ask process \(pid) for its window"
            }
            log.write(leaves)
            exit(0)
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
        aboutWindow = AboutWindowController(content: aboutContent(), home: store.home)
        aboutWindow.onCheckForUpdates = { [weak self] in self?.checkForUpdatesFromAbout() }
        windowDriver.onShowAbout = { [weak self] in self?.showAbout(WindowRequest(about: true), completion: { _ in }) }
        // Coming back to the window after a while: what it shows may be stale.
        // The window in front or gone: what may be notified changes with it (`NotificationPolicy`).
        mainWindow.onFocus = { [weak self] in
            self?.windowDriver.prepareToShow()
            self?.automation?.changed()
            // 0.4.1: what the window says of launchd's job is measured again now.
            self?.agent?.windowShown()
        }
        mainWindow.onClose = { [weak self] in
            self?.windowDriver.windowClosed()
            self?.automation?.changed()
        }
        statusMenu = StatusMenu(state: { bridge.state() })
        statusMenu.onOpenWindow = { [weak self] in self?.showWindow(WindowRequest(), completion: { _ in }) }
        statusMenu.onQuit = { [weak self] in
            self?.agent.quitForThisSession { [weak self] code, text in
                if code != CLIExit.ok { self?.statusMenu.show(text: text) }
            }
        }
        statusMenu.onShowAbout = { [weak self] in self?.showAbout(WindowRequest(about: true), completion: { _ in }) }
        // 0.4.3: an Issue opens the window at the Overview, where it is listed; Settings… at
        // Settings. "Check Now" and "Turn On Protection" are the window's own controls, clicked
        // on its behalf; "Turn Off Protection…" opens the window first, where it asks.
        statusMenu.onOpenIssue = { [weak self] _ in self?.showWindow(WindowRequest(page: .overview), completion: { _ in }) }
        statusMenu.onOpenSettings = { [weak self] in self?.showWindow(WindowRequest(page: .settings), completion: { _ in }) }
        // 0.4.4: a check that cannot start now opens the Overview, where the window says why.
        statusMenu.onCheckNow = { [weak self] in
            let outcome = MenuModel.checkNowOutcome(bridge.state())
            self?.clickFromMenu([.checkExitNow], showing: outcome == .started ? nil : .overview)
        }
        statusMenu.onSetProtection = { [weak self] on in
            // Turning protection off asks first, on the Overview.
            self?.clickFromMenu([.setEnabled(on)], showing: on ? nil : .overview)
        }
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
        host.onWindowIsOpen = { [weak self] in
            MainActor.assumeIsolated { () -> Bool in self?.mainWindow.isVisible ?? false }
        }
        host.onLeaveToJob = { [weak self] askedForWindow in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.endForJob(askedForWindow: askedForWindow)
            }
        }
        setUpAutomation(bridge: bridge)
        agent.onChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.statusMenu.refresh()
                if self.mainWindow.isVisible { self.windowDriver.refresh() }
                if self.aboutWindow.isVisible { self.aboutWindow.update(self.aboutContent(language: self.aboutLanguage)) }
                self.automation.changed()
                self.applyAppearance()
            }
        }
        MainMenu.install(language: agent.language, target: self, quit: #selector(quitFromMenu(_:)), about: #selector(aboutFromMenu(_:)),
                         updates: #selector(updatesFromMenu(_:)), settings: #selector(settingsFromMenu(_:)))

        observe()
        log.write("\(how), version \(version), process \(getpid()), waited \(waited) s for the state directory")
        // The mark of a window that never came up has been read (into `facts`); the next start is
        // a fresh try. Taken away before the first look at the inbox: a request waiting there may
        // show the window, and that window's own mark has to stay.
        try? FileManager.default.removeItem(at: windowMark)
        agent.start()
        applyAppearance()
        statusMenu.refresh()
        // The updater's first look (it decides itself whether a check is due), and the agent's
        // own plans for what it may tell and restart.
        wakeUpdates()
        automation.changed()

        let decision = LaunchPolicy.windowAtLaunch(facts, loginGrace: grace)
        let show = !byLaunchd && decision.show
        log.write("window at start: \(show ? "yes" : "no") (\(byLaunchd ? "started by launchd as the agent" : decision.why))")
        if show { showWindow(WindowRequest(), completion: { _ in }) }
    }

    /// The appearance last given to the app, so that it is set again only when the user changes it.
    private var appliedAppearance: AppearanceChoice?

    /// 0.4.4: the appearance chosen in Settings (`AgentState.display`), for the whole app: the
    /// window, the About window and the menus. `nil` follows the system. A window a test showed in
    /// a set appearance keeps it only for that picture (`MainWindowController.show(dark:)`).
    private func applyAppearance() {
        let chosen = agent.state.display.appearance
        guard chosen != appliedAppearance else { return }
        appliedAppearance = chosen
        switch chosen {
        case .system: NSApplication.shared.appearance = nil
        case .light: NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case .dark: NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        }
    }

    /// 0.4.0: notifications, the updater and the agent's own restarts, wired to the agent. The
    /// updater has a channel only in a packaged app that states its repository.
    private func setUpAutomation(bridge: AgentWindow) {
        let fileLog: FileLog = log
        let write: (String) -> Void = { fileLog.write($0) }
        notifier = Notifier(log: write)
        let appHost: AppHost = host
        updateHost = AgentUpdateHost(store: store, userHome: NSHomeDirectory(), send: { [weak appHost] request, completion in
            guard let appHost = appHost else { return completion(nil) }
            appHost.send(request, completion: completion)
        }, log: write)
        automation = AgentAutomation(agent: agent, state: { bridge.state() }, windowFrontmost: { [weak self] in
            guard let self = self else { return false }
            return NSApplication.shared.isActive && self.mainWindow.isVisible
        }, notifier: notifier, log: write)
        // The protected apps as the helper last reported them, else as kept.
        let protectedApps: () -> [ProtectedApp] = { [weak self] in
            MainActor.assumeIsolated { () -> [ProtectedApp] in
                guard let agent = self?.agent?.agent else { return [] }
                return agent.helper?.protectedApps ?? agent.persisted.protectedApps
            }
        }
        host.protectedApps = protectedApps
        updateHost.protectedApps = protectedApps
        updateHost.sessionEnding = { [weak self] in
            MainActor.assumeIsolated { () -> Bool in self?.sessionIsEnding ?? false }
        }
        // The helper's word on a DNS server on this Mac, for the updater's DNS gate (0.4.1).
        updateHost.helperWord = { [weak self] in
            MainActor.assumeIsolated { () -> (status: HelperStatus?, reachable: Bool) in
                guard let self = self, let service = self.agent else { return (nil, false) }
                let agent = service.agent
                return (agent.helper, agent.helperReachable(at: self.host.now()))
            }
        }
        updateHost.onChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.statusMenu.refresh()
                if self.mainWindow.isVisible { self.windowDriver.refresh() }
                if self.aboutWindow.isVisible { self.aboutWindow.update(self.aboutContent(language: self.aboutLanguage)) }
            }
        }
        updateHost.onNotice = { [weak self] notice in
            MainActor.assumeIsolated { self?.automation.updateNotice(notice, repository: CommandLineTool.repository) }
        }
        updateHost.onWake = { [weak self] in
            MainActor.assumeIsolated { self?.updates?.wake() }
        }
        let coordinator = UpdateCoordinator(host: updateHost, fetcher: UpdateTransport(userHome: NSHomeDirectory()),
                                            repository: CommandLineTool.repository, userHome: NSHomeDirectory(),
                                            kept: store.loadUpdate(), startedAt: Date().timeIntervalSince1970,
                                            jitter: Double.random(in: 0..<1))
        updates = coordinator
        agent.updates = coordinator
    }

    /// The updater looks again: something it decides by (the network, a protected app, the
    /// session, a result of the helper's) may have changed.
    private func wakeUpdates() {
        // The network may have changed (a wake, a change of routes or DNS): DNS is read again.
        updateHost?.networkChanged()
        updates?.wake()
    }

    /// Watches the helper's public folder for the result of an installed update, once it is there.
    private func watchResults() {
        guard resultWatcher == nil else { return }
        resultWatcher = DirectoryWatcher(directory: URL(fileURLWithPath: HelperNames.publicDirectory)) { [weak self] in
            MainActor.assumeIsolated { self?.wakeUpdates() }
        }
    }

    /// Ends this process, which has left the agent to launchd's job and let go of the state
    /// directory (`LaunchPolicy.leaveToJob`): at a start outside launchd, or while it ran as the
    /// agent and found the job set up (`AgentService.lookAtJob`). Nothing is saved or answered on
    /// the way out: the directory is the job's agent's.
    ///
    /// When that agent was asked for its window it is brought to the front first, as a second
    /// start brings the agent that runs to the front: this process waits a moment for it to take
    /// the state directory, then yields its place to it and activates it. Yielding to an app that
    /// does not run yet and leaving at once would not do: an app that has left has no place to
    /// yield, and the window would open behind whatever became active (review INSTALL-2).
    private func endForJob(askedForWindow: Bool) -> Never {
        if askedForWindow {
            // This process's own window, if it has one, goes now: the job's agent opens its own.
            mainWindow?.close()
            // Until the agent is there it can only be named by its bundle.
            if let identifier = Bundle.main.bundleIdentifier {
                NSApplication.shared.yieldActivation(toApplicationWithBundleIdentifier: identifier)
            }
            if let pid = LaunchPolicy.agentThatTookOver(store: store, waitingUpTo: LaunchPolicy.takeOverWait),
               let running = NSRunningApplication(processIdentifier: pid) {
                NSApplication.shared.yieldActivation(to: running)
                running.activate()
            }
        }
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
        // `debug about` (0.4.2): the About window, not the main one.
        if request.about { return showAbout(request, completion: completion) }
        if request.close {
            mainWindow.close()
        } else {
            windowDriver.apply(request)
            // 0.4.1: what the window says of launchd's job is measured again now (also when the
            // window does not become the key window, as in a start in the background).
            agent?.windowShown()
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

    // MARK: About ZoneCloak (0.4.2)

    /// What the About window says now: in the language asked for (the agent's otherwise), and
    /// whether a check for updates can start.
    private func aboutContent(language: Language? = nil) -> AboutContent {
        let state = bridge.state()
        return AboutContent.build(language: language ?? state.language, version: CommandLineTool.version,
                                  build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                                  repository: CommandLineTool.repository, canCheckForUpdates: WindowModel.offersUpdateCheck(state))
    }

    /// Shows (or closes) the About window. A test (`debug about`) names a language and an
    /// appearance and gets the facts of what is on the screen; a person gets the agent's language
    /// and the system's appearance.
    private func showAbout(_ request: WindowRequest, completion: @escaping (String) -> Void) {
        aboutLanguage = request.wantsFacts ? request.language : nil
        if request.close {
            aboutWindow.close()
        } else {
            aboutWindow.show(aboutContent(language: aboutLanguage), dark: request.wantsFacts ? request.dark : nil)
        }
        guard request.wantsFacts else { return completion("") }
        // The pictures are named as the gallery names its shots: about-<lang>[-dark].
        let name = "about-" + ((aboutLanguage ?? agent.language) == .zhHans ? "zh" : "en") + (request.dark ? "-dark" : "")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            MainActor.assumeIsolated {
                completion(self?.aboutWindow.facts(name: name) ?? "{}")
            }
        }
    }

    /// "Check for Updates" in the About window: the Settings page's own check, which asks first
    /// when the request would go out without the VPN (`AboutContent.windowActions(for:)`).
    private func checkForUpdatesFromAbout() {
        clickFromMenu(AboutContent.windowActions(for: .checkForUpdates), showing: .settings)
    }

    /// A choice in a menu that is a click in the window on the user's behalf. With a question open
    /// in the window, the window comes forward on that question and nothing else happens: the
    /// question is answered first (`WindowDriver.hasOpenQuestion`), and a choice that did nothing
    /// without showing why would look broken.
    private func clickFromMenu(_ actions: [WindowAction], showing page: WindowPage? = nil) {
        if windowDriver.hasOpenQuestion {
            showWindow(WindowRequest(), completion: { _ in })
            return
        }
        if let page = page { showWindow(WindowRequest(page: page), completion: { _ in }) }
        windowDriver.click(actions)
    }

    /// "About ZoneCloak" in the app's own menu.
    @objc private func aboutFromMenu(_ sender: Any?) {
        showAbout(WindowRequest(about: true), completion: { _ in })
    }

    /// "Check for Updates…" in the app's own menu: as the About window's command.
    @objc private func updatesFromMenu(_ sender: Any?) {
        checkForUpdatesFromAbout()
    }

    /// "Quit ZoneCloak" in the app's own menu: the window asks first, as its own button does.
    @objc private func quitFromMenu(_ sender: Any?) {
        clickFromMenu([.quit], showing: .settings)
    }

    /// "Settings…" (⌘,) in the app's own menu: the shortcut the menu-bar menu shows also works
    /// while the window is in front (0.4.3).
    @objc private func settingsFromMenu(_ sender: Any?) {
        showWindow(WindowRequest(page: .settings), completion: { _ in })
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
                // A protected app that runs holds an update back.
                self?.wakeUpdates()
            }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wakeUpdates() }
        })
        // A logout, restart or shut down was asked for: nothing is frozen while the session ends
        // (a stopped app cannot answer the request to quit).
        observers.append(workspace.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.logoutAnnouncedAt = Date()
                self?.agent.notice(.sessionEnding)
                self?.putAwayQuestionsAndSheets()
                self?.wakeUpdates()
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
            MainActor.assumeIsolated {
                self?.agent.notice(.woke)
                self?.wakeUpdates()
            }
        })
        network = NetworkWatch { [weak self] in
            MainActor.assumeIsolated {
                self?.agent.notice(.networkChanged)
                // Whether the tunnel is the default route decides whether the updater may fetch.
                self?.wakeUpdates()
            }
        }
        watchResults()
        watcher = DirectoryWatcher(directory: store.inboxURL) { [weak self] in
            MainActor.assumeIsolated { self?.agent.pollInbox() }
        }
        // The inbox is looked at now and then in case a change notification was missed.
        let sweeper = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.agent.pollInbox() }
        }
        RunLoop.main.add(sweeper, forMode: .common)
        timers.append(sweeper)
        // The updater now and then, in case a change went unnoticed (the user's input that went
        // quiet, a result whose folder appeared after the start).
        let updateSweep = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.watchResults()
                self?.wakeUpdates()
            }
        }
        RunLoop.main.add(updateSweep, forMode: .common)
        timers.append(updateSweep)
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
        agent.quitForThisSession { [weak self] code, _ in
            guard code != CLIExit.ok, let self = self else { return }
            if self.gate.refuse() == .refuse {
                NSApplication.shared.reply(toApplicationShouldTerminate: false)
            }
        }
        switch gate.decide(quitFinished: false) {
        case .now: return .terminateNow
        case .later: return .terminateLater
        case .cancel: return .terminateCancel
        }
    }

    /// Every answer is written: the process may go.
    private func finishTermination() {
        switch gate.finished() {
        case .nothing: break
        case .reply: NSApplication.shared.reply(toApplicationShouldTerminate: true)
        case .refuse: NSApplication.shared.reply(toApplicationShouldTerminate: false)
        case .terminate: terminateOnceSheetsAreGone()
        }
    }

    /// AppKit does not end an app while one of its windows has a sheet attached, and says nothing
    /// when it declines. Since 0.4.3 the window's questions are the system's alerts, which are
    /// sheets, and "Quit" is confirmed by a button of one: its action runs while the alert is
    /// still on the window. So the sheets are ended first and the request is made on the next turn
    /// of the run loop. Should the process still be there a few seconds later, it ends as it does
    /// on SIGTERM: everything has been answered and saved by now, and an agent that has said
    /// "quitting" and stays would refuse every later quit as one already under way.
    private func terminateOnceSheetsAreGone() {
        endSheets()
        DispatchQueue.main.async { NSApplication.shared.terminate(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + AppDelegate.terminationGrace) { [weak self] in
            MainActor.assumeIsolated {
                guard let self = self else { exit(0) }
                self.host?.log("still running \(Int(AppDelegate.terminationGrace)) s after quitting: the process ends itself")
                self.agent?.endNow()
                if self.store != nil { try? FileManager.default.removeItem(at: self.windowMark) }
                exit(0)
            }
        }
    }

    /// How long the process may take to end once every answer is written.
    static let terminationGrace: Double = 5

    /// Ends every sheet the app's windows have.
    private func endSheets() {
        for window in NSApplication.shared.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
    }

    /// The session is ending (logout, restart, shutdown): a question left open in the window, or a
    /// sheet, would make AppKit decline the system's request to quit and interrupt the logout. The
    /// window forgets them as it does when it is closed, so SwiftUI does not show them again, and
    /// the sheets still up are ended. [Not yet seen on a Mac: the decline is known from the agent's
    /// own quit.]
    private func putAwayQuestionsAndSheets() {
        windowDriver.windowClosed()
        endSheets()
    }

    func applicationWillTerminate(_ notification: Notification) {
        agent?.endNow()
        // An orderly end inside the two seconds after a window came up is not a window that
        // failed (a process that dies never gets here).
        if store != nil { try? FileManager.default.removeItem(at: windowMark) }
    }
}

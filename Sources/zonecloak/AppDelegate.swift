import AppKit
import ZCCore
import ZCMac

/// The menu-bar app: wires the service to macOS and to the menu, and decides how the process ends.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: Store!
    private var platform: MacPlatform!
    private let host = AppHost()
    private var service: Service!
    private var statusMenu: StatusMenu!
    private var doctor: DoctorRunner!
    private var windowDriver: WindowDriver!
    private var mainWindow: MainWindowController!
    /// A file that is there while a window is being brought up. Found at a start, it says that
    /// the process ended in the middle of that, and the window is then not opened unasked.
    private var windowMark: URL { store.home.appendingPathComponent("window-opening") }
    private var watcher: DirectoryWatcher?
    private var timers: [Timer] = []
    private var observers: [NSObjectProtocol] = []
    private var runningApps: NSKeyValueObservation?
    /// When the system last announced a logout or shutdown.
    private var logoutAnnouncedAt: Date?
    /// The order of answer and reply when the system asks whether the process may end.
    private var gate = TerminationGate()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The tool's own environment must never decide what it reads as the system zone or hands on.
        unsetenv("TZ")
        unsetenv("TZFILE")
        NSTimeZone.resetSystemTimeZone()

        let environment = ProcessInfo.processInfo.environment
        // An app the command line started is there to answer a command. The mark is not handed
        // on to anything this process starts.
        let forCommand = environment[CommandLineTool.startedByVariable] == CommandLineTool.startedByCommandLine
        unsetenv(CommandLineTool.startedByVariable)
        store = Store(home: Store.defaultHome(environment: environment, homeDirectory: NSHomeDirectory()))
        do {
            try store.prepare()
        } catch {
            exit(1)
        }
        let log = FileLog(directory: store.logsURL)
        // One process per state directory, and never a second app: see Store.beginAppStart.
        let began = Date()
        let origin: Store.StartOrigin = forCommand ? .commandLine : .plain
        let outcome = store.beginAppStart(origin: origin, now: { Date().timeIntervalSince1970 })
        let waited = String(format: "%.1f", Date().timeIntervalSince(began))
        let how = forCommand ? "started for a command" : "started"
        // What is known about this start, for the question whether it shows the window.
        let loginTime = MacPlatform.sessionLoginTime()
        let opened = NSAppleEventManager.shared().currentAppleEvent
        let facts = LaunchFacts(
            startedForCommand: forCommand,
            markedAsLoginItemStart: opened?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem,
            secondsSinceLogin: loginTime.map { began.timeIntervalSince1970 - $0 },
            loginItemRegistered: LoginItem.isEnabled,
            lastWindowOpenCrashed: FileManager.default.fileExists(atPath: windowMark.path))
        let grace = Timing().loginGrace
        guard outcome == .run else {
            var leaves = "process \(getpid()), \(how), leaves after \(waited) s: \(AppDelegate.reason(outcome))"
            if case .askRunningAppForWindow(let pid) = LaunchPolicy.secondStart(origin: origin, outcome: outcome, facts, loginGrace: grace) {
                // Somebody opened the app while it runs: the instance that runs shows its window.
                let request = CLIRequest(id: UUID().uuidString, createdAt: Date().timeIntervalSince1970, command: .showWindow(page: nil))
                let asked = (try? store.submit(request)) != nil
                // This process is the one the system is bringing to the front; it passes that on.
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
        platform = MacPlatform(log: log)
        platform.forceUnreadable = environment["ZC_DEBUG_ENV_UNREADABLE"] == "1"
        service = Service(store: store, platform: platform, host: host,
                          catalog: ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers),
                          version: version, language: CommandLineTool.language(environment))
        doctor = DoctorRunner(store: store, version: version, log: { log.write($0) })
        doctor.beginSessionProbe = { [weak self] zone in
            MainActor.assumeIsolated { self?.service.beginSessionProbe(zone) ?? .failed }
        }
        doctor.endSessionProbe = { [weak self] in
            MainActor.assumeIsolated { self?.service.endSessionProbe() }
        }
        doctor.checking = { [weak self] bundle, running in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                if running { self.platform.underCheck.insert(bundle) } else { self.platform.underCheck.remove(bundle) }
            }
        }
        // The session's zone variable changes in one place, the host, whoever asked for it: the
        // self-check, or the reconciliation at start that takes back what a run that died left.
        host.onSessionZone = { [weak self] zone in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.platform.sessionZone = zone
                // In this version the only zone the tool itself puts into the session is the
                // self-check's, which is gone again in seconds.
                self.platform.sessionZoneIsTransient = zone != nil
                self.service.driver.send(.carrierChanged(zone.map { .sessionSet($0) } ?? .sessionUnset))
            }
        }
        // A variable that a run which died during the self-check left: the start below takes
        // it back; until then the engine knows that it is not there to stay.
        platform.sessionZoneIsTransient = service.sessionZoneIsOurs
        host.doctor = doctor
        statusMenu = StatusMenu(service: service)
        // The window is there to be asked for before the first look at the inbox (in `start`):
        // a command line may have started this process for no other reason than to show it.
        windowDriver = WindowDriver(service: service, zones: ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers))
        mainWindow = MainWindowController(model: windowDriver.model, home: store.home, log: { log.write($0) })
        windowDriver.window = { [weak self] in self?.mainWindow.nsWindow }
        // Coming back to the window after a while: what it shows may be stale.
        mainWindow.onFocus = { [weak self] in self?.windowDriver.prepareToShow() }
        mainWindow.onClose = { [weak self] in self?.windowDriver.windowClosed() }
        host.onShowWindow = { [weak self] request, completion in
            MainActor.assumeIsolated {
                guard let self = self else { return completion("") }
                self.showWindow(request, completion: completion)
            }
        }
        host.onWindowText = { [weak self] request in
            MainActor.assumeIsolated { () -> String in
                self?.windowDriver.text(request) ?? ""
            }
        }
        host.onPressControl = { [weak self] id in
            MainActor.assumeIsolated { () -> String? in
                guard let self = self else { return "there is no window" }
                guard self.mainWindow.isVisible else { return "the window is not open" }
                return self.windowDriver.press(id)
            }
        }
        statusMenu.onOpenWindow = { [weak self] in self?.showWindow(WindowRequest(), completion: { _ in }) }
        MainMenu.install(language: service.language, target: self, quit: #selector(quitFromMenu(_:)))

        platform.onWake = { [weak self] in
            MainActor.assumeIsolated { self?.service.driver.wake() }
        }
        host.onShowMenu = { [weak self] seconds in
            MainActor.assumeIsolated { self?.statusMenu.show(holdSeconds: seconds) }
        }
        host.onTerminate = { [weak self] in
            MainActor.assumeIsolated { self?.finishTermination() }
        }
        service.onChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.statusMenu.refresh()
                if self.mainWindow.isVisible { self.windowDriver.refresh() }
            }
        }
        service.onMessage = { [weak self] text in
            MainActor.assumeIsolated { self?.statusMenu.show(text: text) }
        }
        statusMenu.onOpenDoctor = { [weak self] in self?.runDoctorFromMenu() }

        observe()
        log.write("\(how), version \(version), process \(getpid()), waited \(waited) s for the state directory")
        // The mark of a window that never came up has been read (into `facts`); the next start is
        // a fresh try. Taken away before the first look at the inbox: a request waiting there
        // may show the window, and that window's own mark has to stay.
        try? FileManager.default.removeItem(at: windowMark)
        service.start()
        statusMenu.refresh()

        let decision = LaunchPolicy.windowAtLaunch(facts, loginGrace: grace)
        let since = facts.secondsSinceLogin.map { String(format: "%.0f s after the login", $0) } ?? "login time unknown"
        log.write("window at start: \(decision.show ? "yes" : "no") (\(decision.why)); \(since), login item "
            + "\(LoginItem.statusText), marked as a login-item start: \(facts.markedAsLoginItemStart), "
            + "opened by event \(opened.map { AppDelegate.fourCharacters($0.eventID) } ?? "none")")
        if decision.show { showWindow(WindowRequest(), completion: { _ in }) }
    }

    private static func fourCharacters(_ code: OSType) -> String {
        let bytes = [UInt8((code >> 24) & 0xff), UInt8((code >> 16) & 0xff), UInt8((code >> 8) & 0xff), UInt8(code & 0xff)]
        return String(bytes: bytes.map { (32...126).contains($0) ? $0 : 63 }, encoding: .ascii) ?? "????"
    }

    // MARK: The window

    /// Opens the app while it runs: from the Finder, the Dock or Launchpad.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow(WindowRequest(), completion: { _ in })
        return false
    }

    /// The tool goes on working in the menu bar when its window is closed.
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
            MainActor.assumeIsolated { completion(self?.mainWindow.facts(name: name) ?? "{}") }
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
        case .appAlreadyRuns(let pid): return "the app is already running as process \(pid)"
        case .lockBusy: return "the state directory stayed in use"
        }
    }

    private func observe() {
        let workspace = NSWorkspace.shared.notificationCenter
        // The list of running apps is watched directly: the workspace's launch and quit
        // notifications below leave out apps without a Dock icon (menu-bar apps), and a rule
        // can be about one of those. The notifications stay as a second source for ordinary apps.
        runningApps = NSWorkspace.shared.observe(\.runningApplications, options: []) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.service.driver.send(.procsChanged) }
            }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.service.driver.send(.procsChanged) }
            })
        }
        observers.append(workspace.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.logoutAnnouncedAt = Date()
                self?.service.noteLogoutAnnounced()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.service.driver.refresh() }
        })
        watcher = DirectoryWatcher(directory: store.inboxURL) { [weak self] in
            MainActor.assumeIsolated { self?.service.pollInbox() }
        }
        // Deadlines of pending answers are met even when nothing else happens, and the inbox is
        // looked at now and then in case a change notification was missed.
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self, self.service.hasWaiters else { return }
                self.service.tick()
            }
        }
        let sweeper = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.service.pollInbox() }
        }
        for timer in [ticker, sweeper] {
            RunLoop.main.add(timer, forMode: .common)
            timers.append(timer)
        }
    }

    /// The self-check from the menu: what is left when the window cannot be used. It goes
    /// through the service like the window's, so the window shows the same result.
    private func runDoctorFromMenu() {
        // One is under way already (the window's): its page shows it, and its result.
        guard service.check != .running else {
            showWindow(WindowRequest(page: .check), completion: { _ in })
            return
        }
        statusMenu.busy = true
        service.perform(.doctor(session: false, browsers: false)) { [weak self] _, report in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.statusMenu.busy = false
                self.statusMenu.show(text: report)
            }
        }
    }

    // MARK: Ending

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if gate.mayTerminate { return .terminateNow }
        // From here to the return the question is being answered. The service may finish inside
        // one of the calls below and say so through `finishTermination`; a reply, or a request
        // to be ended, is not given in the middle of answering (see TerminationGate).
        gate.beginDeciding()
        if let announced = logoutAnnouncedAt, Date().timeIntervalSince(announced) < 300 {
            // The session is ending: do not hold it up.
            service.quitForLogout()
            doctor.cleanUp(ending: true)
            _ = gate.decide(quitFinished: true)
            return .terminateNow
        }
        // Somebody asked the app to quit: restarts that are under way are finished first.
        service.beginQuit(handover: false, completion: {})
        switch gate.decide(quitFinished: service.quitFinished) {
        case .now:
            doctor.cleanUp(ending: true)
            return .terminateNow
        case .later:
            // The system now waits for the reply inside its own call. Should a look at the
            // inbox be on the stack underneath, it cannot end before that reply.
            service.systemAwaitsReply = true
            platform.log("asked to quit by the system while a restart is under way: answered \"later\"")
            return .terminateLater
        }
    }

    /// Everything is on disk and every answer is written: the process may go.
    private func finishTermination() {
        doctor.cleanUp(ending: true)
        switch gate.finished() {
        case .nothing: break
        case .reply: NSApplication.shared.reply(toApplicationShouldTerminate: true)
        case .terminate: NSApplication.shared.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        doctor?.cleanUp(ending: true)
        // An orderly end inside the two seconds after a window came up is not a window that
        // failed (a process that dies never gets here).
        if store != nil { try? FileManager.default.removeItem(at: windowMark) }
    }
}

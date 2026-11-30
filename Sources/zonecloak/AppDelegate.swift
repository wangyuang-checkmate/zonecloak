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
        let outcome = store.beginAppStart(origin: forCommand ? .commandLine : .plain, now: { Date().timeIntervalSince1970 })
        let waited = String(format: "%.1f", Date().timeIntervalSince(began))
        let how = forCommand ? "started for a command" : "started"
        guard outcome == .run else {
            log.write("process \(getpid()), \(how), leaves after \(waited) s: \(AppDelegate.reason(outcome))")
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
            MainActor.assumeIsolated { self?.statusMenu.refresh() }
        }
        service.onMessage = { [weak self] text in
            MainActor.assumeIsolated { self?.statusMenu.show(text: text) }
        }
        statusMenu.onOpenDoctor = { [weak self] in self?.runDoctorFromMenu() }

        observe()
        log.write("\(how), version \(version), process \(getpid()), waited \(waited) s for the state directory")
        service.start()
        statusMenu.refresh()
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

    private func runDoctorFromMenu() {
        statusMenu.busy = true
        host.runDoctor(DoctorOptions()) { [weak self] report in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.statusMenu.busy = false
                var full = report
                full.owned = self.service.ownedNames()
                self.statusMenu.show(text: full.render(self.service.language))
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
    }
}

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
    private var terminationPending = false
    private var mayTerminate = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The tool's own environment must never decide what it reads as the system zone or hands on.
        unsetenv("TZ")
        unsetenv("TZFILE")
        NSTimeZone.resetSystemTimeZone()

        let environment = ProcessInfo.processInfo.environment
        store = Store(home: Store.defaultHome(environment: environment, homeDirectory: NSHomeDirectory()))
        do {
            try store.prepare()
        } catch {
            exit(1)
        }
        // One process per state directory. A command line that is restoring gets time to finish;
        // a momentary holder (a command line checking whether the app runs) is simply waited out.
        let patience: Double = store.lockHolder()?.role == .restore ? 30 : 3
        guard store.acquireLock(role: .app, waitingUpTo: patience) else { exit(0) }

        let log = FileLog(directory: store.logsURL)
        let version = CommandLineTool.version
        platform = MacPlatform(log: log)
        platform.forceUnreadable = environment["ZC_DEBUG_ENV_UNREADABLE"] == "1"
        service = Service(store: store, platform: platform, host: host,
                          catalog: ZoneCatalog(names: TimeZone.knownTimeZoneIdentifiers),
                          version: version, language: CommandLineTool.language(environment))
        doctor = DoctorRunner(store: store, version: version, log: { log.write($0) })
        doctor.onSessionVariable = { [weak self] zone in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.platform.sessionZone = zone
                self.service.driver.send(.carrierChanged(zone.map { .sessionSet($0) } ?? .sessionUnset))
            }
        }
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
        log.write("started, version \(version)")
        service.start()
        statusMenu.refresh()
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
                full.owned = self.service.manifest.entries.map(\.target.displayName).sorted()
                self.statusMenu.show(text: full.render(self.service.language))
            }
        }
    }

    // MARK: Ending

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if mayTerminate { return .terminateNow }
        if let announced = logoutAnnouncedAt, Date().timeIntervalSince(announced) < 300 {
            // The session is ending: do not hold it up.
            service.quitForLogout()
            doctor.cleanUp()
            return .terminateNow
        }
        // Somebody asked the app to quit: restarts that are under way are finished first.
        terminationPending = true
        service.beginQuit(handover: false, completion: {})
        return .terminateLater
    }

    /// Everything is on disk and every answer is written: the process may go.
    private func finishTermination() {
        doctor.cleanUp()
        mayTerminate = true
        if terminationPending {
            NSApplication.shared.reply(toApplicationShouldTerminate: true)
        } else {
            NSApplication.shared.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        doctor?.cleanUp()
    }
}

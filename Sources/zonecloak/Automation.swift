import AppKit
import ZCCore
import ZCMac

/// What the agent does by itself while nobody looks (0.4.0): it tells the user what they should
/// know (`NotificationPolicy`), and it restarts, the graceful way, the protected apps that keep the
/// zone they started with (`RestartPolicy`, carried out by `AppRelauncher` through the agent).
/// Every decision is the portable side's; this gathers the facts, carries out the plans and keeps
/// the timers the plans name. On the main thread.
@MainActor
final class AgentAutomation {
    private let agent: AgentService
    private let state: () -> WindowInput03
    private let windowFrontmost: () -> Bool
    private let notifier: Notifier
    private let log: (String) -> Void

    private var notifications = NotificationState()
    private var notificationTimer: Timer?
    private var restartTimer: Timer?
    /// A restart the plan asked for is under way (the relauncher waits up to 20 s for each app).
    private var relaunching = false
    /// When each app (lower-cased bundle identifier) last left the front, on the wall clock.
    private var lastLeft: [String: Timestamp] = [:]
    private let startedAt = Date().timeIntervalSince1970
    /// Kept for the life of the process, as the app delegate's own observers are.
    private var observers: [NSObjectProtocol] = []

    init(agent: AgentService, state: @escaping () -> WindowInput03, windowFrontmost: @escaping () -> Bool, notifier: Notifier,
         log: @escaping (String) -> Void) {
        self.agent = agent
        self.state = state
        self.windowFrontmost = windowFrontmost
        self.notifier = notifier
        self.log = log
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let left = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier?.lowercased()
            MainActor.assumeIsolated {
                guard let self = self else { return }
                if let left = left { self.lastLeft[left] = Date().timeIntervalSince1970 }
                // Another app in front: one that waited for the user to leave it may be due.
                self.planRestarts()
            }
        })
    }

    /// What the window and the menu show may have changed (the agent's `onChange`), or the window
    /// came to the front or left it.
    func changed() {
        stepNotifications(event: nil)
        planRestarts()
    }

    /// A notice of the updater's (`UpdateHost.post`).
    func updateNotice(_ notice: UpdateNotice, repository: String?) {
        if let event = NotificationPolicy.event(for: notice) { return stepNotifications(event: event) }
        guard case .available(let version) = notice else { return }
        // Said once per release by the updater itself; held to the same switches as the rest.
        let input = state()
        guard input.automation.notifications, !windowFrontmost(), ProtectionHeadline(input) != .sessionEnding,
              !(input.protection.sessionEnding || input.protection.agentSessionEnding) else { return }
        notifier.post(NotificationPolicy.availableNotification(version, repository: repository, language: input.language))
    }

    // MARK: Notifications

    private func stepNotifications(event: NotificationEvent?) {
        let input = state()
        let now = ProcessInfo.processInfo.systemUptime
        let made = NotificationPolicy.step(&notifications, NotificationFacts(input, windowFrontmost: windowFrontmost(), now: now),
                                           event: event)
        notifier.withdraw(notifications.withdrawn)
        if let made = made { notifier.post(made) }
        notificationTimer?.invalidate()
        notificationTimer = nil
        guard let at = NotificationPolicy.wake(notifications, now: now) else { return }
        let timer = Timer(timeInterval: max(0.5, at - now), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.stepNotifications(event: nil) }
        }
        RunLoop.main.add(timer, forMode: .common)
        notificationTimer = timer
    }

    // MARK: Automatic restarts

    private func planRestarts() {
        guard !relaunching else { return }
        let input = state()
        let now = Date().timeIntervalSince1970
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let candidates = RestartPolicy.candidates(needing: agent.appsToRestart, frontmost: front, lastLeft: lastLeft, since: startedAt,
                                                  now: now)
        var memory = agent.state.restarts
        let change = RestartPolicy.change(zoneChangedAt: agent.state.zoneChangedAt, firstSwitchAt: agent.state.firstSwitchAt)
        let plan = RestartPolicy.plan(&memory, candidates: candidates, headline: ProtectionHeadline(input), settings: input.automation,
                                      change: change, now: now)
        // Kept before anything is done: an app gets one restart per change, also across runs.
        agent.noteRestarts(memory)
        restartTimer?.invalidate()
        restartTimer = nil
        if let wake = plan.wake {
            let timer = Timer(timeInterval: max(1, wake - now), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.planRestarts() }
            }
            RunLoop.main.add(timer, forMode: .common)
            restartTimer = timer
        }
        if !plan.announce.isEmpty { stepNotifications(event: .appsAwaitRestart(AgentAutomation.names(plan.announce))) }
        guard !plan.restart.isEmpty else { return }
        relaunching = true
        let names = AgentAutomation.names(plan.restart)
        log("restarting \(plan.restart.count) protected app(s) by themselves, the graceful way")
        agent.relaunch(plan.restart) { [weak self] done in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.relaunching = false
                self.log(done ? "the protected apps restarted by themselves are back" : "a protected app did not quit: it waits for the user")
                // The relauncher answers for all of them together: only when every one came back
                // are they named as restarted; one that did not quit shows as waiting.
                if done, let event = RestartPolicy.finished(restarted: names) { self.stepNotifications(event: event) }
                self.planRestarts()
            }
        }
    }

    /// The names the window shows for these apps: the running app's own, else the bundle's.
    static func names(_ apps: [BundleID]) -> [String] {
        apps.map { app in
            if let name = NSRunningApplication.runningApplications(withBundleIdentifier: app).first?.localizedName, !name.isEmpty {
                return name
            }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
                return url.deletingPathExtension().lastPathComponent
            }
            return app
        }
    }
}

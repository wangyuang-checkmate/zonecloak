import AppKit
import ZCCore
import ZCMac

/// One browser, started with a zone and pointed at the verify page, until the page has reported
/// or time is up. Afterwards the instance is asked to quit — only if this run started it, and
/// only by a graceful request.
///
/// Used from the main thread only; the hops back to it are explicit.
final class BrowserRun: @unchecked Sendable {
    struct Outcome {
        var result: Data?
        /// Why there is no result, or what was unusual about the instance.
        var facts: [String]
    }

    private enum Phase {
        /// For the page's result.
        case waiting
        /// The waiting is over; the instance gets a moment to finish starting before it is asked to quit.
        case settling(until: Date, Outcome)
        case quitting(since: Date, askedAgain: Bool, Outcome)
        case done
    }

    /// How long the instance may take to quit. Measured: Safari 27 can need more than ten
    /// seconds when it is asked right after it started.
    static let quitSeconds = 20.0
    /// How long after the system called a launch failed the instance may still turn up.
    /// Measured: an Edge that was reported as not started was showing its window moments later.
    static let lateStartSeconds = 12.0

    private let browser: VerifyBrowser
    private let appURL: URL
    private let environment: [String: String]
    private let scratch: URL
    private let limit: Double
    private let log: (String) -> Void

    private var phase = Phase.waiting
    private var server: VerifyServer?
    private var profile: URL?
    private var before: Set<pid_t> = []
    private var started = Date()
    private var app: NSRunningApplication?
    private var launchAnswered = false
    private var launchProblemAt: Date?
    private var result: Data?
    private var resultAt: Date?
    private var goneAt: Date?
    private var timer: Timer?
    private var completion: ((Outcome) -> Void)?

    /// `scratch` is where the instance's profile directory is made; `limit` is how long to wait for the page.
    init(browser: VerifyBrowser, appURL: URL, environment: [String: String], scratch: URL, limit: Double,
         log: @escaping (String) -> Void) {
        self.browser = browser
        self.appURL = appURL
        self.environment = environment
        self.scratch = scratch
        self.limit = limit
        self.log = log
    }

    func start(page: Data, completion: @escaping (Outcome) -> Void) {
        self.completion = completion
        before = Set(NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).map(\.processIdentifier))

        // The server calls back on its own threads; both callbacks come over to this one.
        let log = self.log
        let server = VerifyServer(page: page, log: { line in DispatchQueue.main.async { log(line) } }) { [weak self] data in
            DispatchQueue.main.async { self?.received(data) }
        }
        guard let site = server.start() else {
            finish(Outcome(result: nil, facts: ["verify-server=unavailable"]))
            return
        }
        self.server = server
        let address = site.pageURL(run: "doctor", lastModified: Int(Date().timeIntervalSince1970))
        guard let url = URL(string: address) else {
            server.stop()
            finish(Outcome(result: nil, facts: ["verify-server=unavailable"]))
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.environment = environment
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false

        let name = browser.name
        let handler: @Sendable (NSRunningApplication?, Error?) -> Void = { [weak self] running, error in
            let pid = running?.processIdentifier
            let reason = error.map { ($0 as NSError).domain + " \(($0 as NSError).code)" }
            DispatchQueue.main.async { self?.launchAnswer(pid, reason, name) }
        }

        if browser.hasOwnProfile {
            let directory = scratch.appendingPathComponent("browser-" + UUID().uuidString, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                for (file, text) in browser.profileFiles {
                    try Data(text.utf8).write(to: directory.appendingPathComponent(file))
                }
            } catch {
                server.stop()
                finish(Outcome(result: nil, facts: ["profile=not-created"]))
                return
            }
            profile = directory
            // A new instance with a profile of its own takes the address as an argument: nothing
            // has to be delivered to it once it runs.
            configuration.arguments = browser.arguments(profile: directory.path) + [address]
            configuration.createsNewApplicationInstance = true
            started = Date()
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration, completionHandler: handler)
        } else {
            started = Date()
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration, completionHandler: handler)
        }

        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The tool is about to end in the middle of this run. Nobody will be there to ask the
    /// instance to quit when the page has reported, so it is asked now, once and politely, if
    /// it is this run's own. Its profile directory stays for a later self-check to clear away.
    func abandon() {
        if case .done = phase { return }
        server?.stop()
        discover()
        if let app = app, ownsInstance, !BrowserRun.isGone(app) {
            let sent = app.terminate()
            log("self-check: \(browser.name): the tool is ending; its instance was asked to quit "
                + "(finished starting: \(app.isFinishedLaunching), request sent: \(sent))")
        }
        phase = .done
        timer?.invalidate()
        timer = nil
        completion = nil
    }

    private func received(_ data: Data) {
        guard result == nil else { return }
        result = data
        resultAt = Date()
    }

    private func launchAnswer(_ pid: pid_t?, _ reason: String?, _ name: String) {
        launchAnswered = true
        guard let pid = pid, pid > 0, let running = NSRunningApplication(processIdentifier: pid) else {
            // Not final: the instance has been seen to come up after such an answer.
            launchProblemAt = Date()
            log("self-check: \(name): the system answered the launch with \(reason ?? "no application")")
            return
        }
        if app == nil { app = running }
        // An answer that comes after the run has given up still leaves an instance behind: ask it to go.
        if case .done = phase, ownsInstance { _ = running.terminate() }
    }

    /// Whether a process is the instance this run asked for: it was not there before, it was
    /// born after the request and, where the browser was given a profile directory, it was
    /// started with exactly that directory.
    private func isOurs(_ pid: pid_t) -> Bool {
        guard !before.contains(pid), let born = ProcProbe.facts(pid: pid)?.start,
              born >= started.timeIntervalSince1970 - 2 else { return false }
        guard let profile = profile else { return true }
        guard let buffer = ProcProbe.argumentsBuffer(pid: pid), let parsed = ProcArgs.parse(buffer) else { return false }
        return parsed.extraArgs.contains { $0.hasSuffix(profile.path) }
    }

    private var ownsInstance: Bool {
        app.map { isOurs($0.processIdentifier) } ?? false
    }

    /// Looks for the instance when the system has not named it.
    private func discover() {
        guard app == nil else { return }
        app = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID)
            .first { isOurs($0.processIdentifier) }
    }

    private func tick() {
        let now = Date()
        switch phase {
        case .done:
            return
        case .waiting:
            discover()
            if let result = result {
                // The page has reported. Wait a moment to learn which instance to quit.
                if app != nil || now.timeIntervalSince(resultAt ?? now) > 5 { end(Outcome(result: result, facts: [])) }
            } else if let app = app, BrowserRun.isGone(app) {
                if goneAt == nil { goneAt = now }
                if now.timeIntervalSince(goneAt ?? now) > 3 { end(Outcome(result: nil, facts: ["instance=exited-early"])) }
            } else if app == nil, let problem = launchProblemAt, now.timeIntervalSince(problem) > BrowserRun.lateStartSeconds {
                end(Outcome(result: nil, facts: ["launch=failed"]))
            } else if now.timeIntervalSince(started) > limit {
                end(Outcome(result: nil, facts: [launchAnswered ? "page=no-result" : "launch=no-answer"]))
            }
        case .settling(let until, var outcome):
            guard let app = app, !BrowserRun.isGone(app) else {
                removeProfile()
                finish(outcome)
                return
            }
            guard (app.isFinishedLaunching && now >= until) || now >= until.addingTimeInterval(5) else { return }
            if app.terminate() {
                phase = .quitting(since: now, askedAgain: false, outcome)
            } else {
                outcome.facts.append("quit=refused")
                finish(outcome)
            }
        case .quitting(let since, let askedAgain, var outcome):
            let elapsed = now.timeIntervalSince(since)
            if app.map(BrowserRun.isGone) ?? true {
                if elapsed > 5 { outcome.facts.append("quit=\(Int(elapsed))s") }
                removeProfile()
                finish(outcome)
            } else if elapsed >= BrowserRun.quitSeconds {
                // Never forced. What is left is a browser window the user can close.
                outcome.facts.append("instance=left-running")
                finish(outcome)
            } else if !askedAgain, elapsed >= BrowserRun.quitSeconds / 2 {
                // Asked once more, just as politely: a request can get lost in an app that is still busy starting.
                _ = app?.terminate()
                outcome.facts.append("quit=asked-twice")
                phase = .quitting(since: since, askedAgain: true, outcome)
            }
        }
    }

    /// Whether the instance has ended: by what the system says of it, or because its process
    /// is no more (the first was seen to lag far behind the second on macOS 27).
    private static func isGone(_ app: NSRunningApplication) -> Bool {
        app.isTerminated || ProcProbe.isGone(pid: app.processIdentifier)
    }

    private func removeProfile() {
        if let profile = profile { try? FileManager.default.removeItem(at: profile) }
    }

    /// The waiting is over: stop serving, and get ready to ask the instance to quit if it is this run's own.
    private func end(_ outcome: Outcome) {
        var outcome = outcome
        server?.stop()
        discover()
        guard let app = app else {
            // No instance is known. If one was started after all, its profile directory is
            // cleared away by a later self-check.
            finish(outcome)
            return
        }
        guard !BrowserRun.isGone(app) else {
            removeProfile()
            finish(outcome)
            return
        }
        guard ownsInstance else {
            // The request ended up with an instance that was already there. It is not this run's to quit.
            outcome.facts.append("instance=not-started-by-this-check")
            finish(outcome)
            return
        }
        // Whether this browser's environment can be read from outside decides which evidence the
        // engine has for it later, so the report says it.
        if let seen = ProcProbe.proc(pid: app.processIdentifier, bundleID: browser.bundleID, bundlePath: "", isRegularApp: true) {
            switch seen.env {
            case .unreadable:
                outcome.facts.append("environment=unreadable")
            case .readable(let zone, _):
                outcome.facts.append(zone == environment["TZ"] ? "environment=readable" : "environment=readable-without-the-zone")
            }
        }
        phase = .settling(until: Date().addingTimeInterval(1), outcome)
    }

    private func finish(_ outcome: Outcome) {
        phase = .done
        timer?.invalidate()
        timer = nil
        let report = completion
        completion = nil
        report?(outcome)
    }
}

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
        case waiting
        case quitting(until: Date, Outcome)
        case done
    }

    static let quitSeconds = 10.0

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
    private var launchFailed = false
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
        guard let url = URL(string: site.pageURL(run: "doctor", lastModified: Int(Date().timeIntervalSince1970))) else {
            server.stop()
            finish(Outcome(result: nil, facts: ["verify-server=unavailable"]))
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.environment = environment
        if browser.hasOwnProfile {
            let directory = scratch.appendingPathComponent("browser-" + UUID().uuidString, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                for (name, text) in browser.profileFiles {
                    try Data(text.utf8).write(to: directory.appendingPathComponent(name))
                }
            } catch {
                server.stop()
                finish(Outcome(result: nil, facts: ["profile=not-created"]))
                return
            }
            profile = directory
            configuration.arguments = browser.arguments(profile: directory.path)
            configuration.createsNewApplicationInstance = true
        }
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false

        started = Date()
        let handler: @Sendable (NSRunningApplication?, Error?) -> Void = { [weak self] running, _ in
            let pid = running?.processIdentifier
            DispatchQueue.main.async { self?.launchAnswer(pid) }
        }
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration, completionHandler: handler)

        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func received(_ data: Data) {
        guard result == nil else { return }
        result = data
        resultAt = Date()
    }

    private func launchAnswer(_ pid: pid_t?) {
        launchAnswered = true
        guard let pid = pid, pid > 0, let running = NSRunningApplication(processIdentifier: pid) else {
            launchFailed = true
            return
        }
        app = running
        // An answer that comes after the run has given up still leaves an instance behind: ask it to go.
        if case .done = phase, ownsInstance { _ = running.terminate() }
    }

    /// The instance is this run's own: it was not there before, and it was born after the request.
    private var ownsInstance: Bool {
        guard let app = app, !before.contains(app.processIdentifier),
              let born = ProcProbe.facts(pid: app.processIdentifier)?.start else { return false }
        return born >= started.timeIntervalSince1970 - 2
    }

    private func tick() {
        let now = Date()
        switch phase {
        case .done:
            return
        case .quitting(let until, var outcome):
            if app?.isTerminated ?? true {
                if let profile = profile { try? FileManager.default.removeItem(at: profile) }
                finish(outcome)
            } else if now >= until {
                // Never forced. What is left is a browser window the user can close.
                outcome.facts.append("instance=left-running")
                finish(outcome)
            }
        case .waiting:
            if let result = result {
                // The page has reported. Give the launch a moment to be answered, to know which instance to quit.
                if launchAnswered || now.timeIntervalSince(resultAt ?? now) > 5 { end(Outcome(result: result, facts: [])) }
            } else if launchFailed {
                end(Outcome(result: nil, facts: ["launch=failed"]))
            } else if let app = app, app.isTerminated {
                if goneAt == nil { goneAt = now }
                if now.timeIntervalSince(goneAt ?? now) > 3 { end(Outcome(result: nil, facts: ["instance=exited-early"])) }
            } else if now.timeIntervalSince(started) > limit {
                end(Outcome(result: nil, facts: [launchAnswered ? "page=no-result" : "launch=no-answer"]))
            }
        }
    }

    /// The waiting is over: stop serving, and ask the instance to quit if it is this run's own.
    private func end(_ outcome: Outcome) {
        var outcome = outcome
        server?.stop()
        guard let app = app, !app.isTerminated else {
            if app != nil, let profile = profile { try? FileManager.default.removeItem(at: profile) }
            finish(outcome)
            return
        }
        guard ownsInstance else {
            // The request ended up with an instance that was already there. It is not this run's to quit.
            outcome.facts.append("instance=not-started-by-this-check")
            finish(outcome)
            return
        }
        guard app.terminate() else {
            outcome.facts.append("quit=refused")
            finish(outcome)
            return
        }
        phase = .quitting(until: Date().addingTimeInterval(BrowserRun.quitSeconds), outcome)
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

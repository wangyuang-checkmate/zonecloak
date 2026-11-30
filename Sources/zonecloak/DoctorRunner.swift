import AppKit
import ZCCore
import ZCMac

/// Runs the self-check on this Mac: starts the bundled canary the way the tool starts apps and
/// compares what it reports with what was asked for. It never quits or starts any app of the
/// user's; the only things it launches are its own canary and, when asked, throw-away browser instances.
///
/// The judging and the wording live in ZCCore (`DoctorEvaluator`, `DoctorReport`); this class only
/// collects the observations. Main thread only.
final class DoctorRunner {
    private let store: Store
    private let version: String
    private let log: (String) -> Void
    private var running = false
    private var pollers: [Timer] = []
    private var browserRun: BrowserRun?
    /// Set while the session-variable test has variables in place, so that they are removed whatever happens.
    private(set) var sessionVariablesSet = false
    /// Puts the test's variables into the login session and takes them back. Both go through the
    /// service, which journals a change outside the tool's files before it makes it: a tool that
    /// dies with the variables in place leaves a record, and its next start, a restore or the
    /// uninstaller takes them back. Nothing here sets a session variable directly.
    var beginSessionProbe: ((ZoneID) -> Service.SessionProbeStart)?
    var endSessionProbe: (() -> Void)?
    /// Tells the engine that this check runs an instance of an app itself, and when that is
    /// over. A browser that cannot be given a profile of its own (Safari) is started the way
    /// a user starts it; under a rule with automatic repair the engine would take it for a
    /// cold start outside the tool, quit it and open the browser again.
    var checking: ((BundleID, Bool) -> Void)?
    private var underCheck: BundleID?

    static let probeBundleID = "app.zonecloak.ZCProbe"

    init(store: Store, version: String, log: @escaping (String) -> Void) {
        self.store = store
        self.version = version
        self.log = log
    }

    static func unavailableReport() -> DoctorReport {
        DoctorReport(toolVersion: CommandLineTool.version, osVersion: SystemFacts.osVersionText(), osBuild: SystemFacts.osBuild(),
                     architecture: SystemFacts.architecture(), sip: .unknown, aboveTested: false,
                     checks: [DoctorCheck(.launchZone, .inconclusive, facts: ["self-check=unavailable"])])
    }

    private var probeURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ZCProbe.app", isDirectory: true)
    }

    private func offset(_ zone: ZoneID) -> Int? {
        TimeZone(identifier: zone)?.secondsFromGMT()
    }

    /// Removes session variables a test left behind. Safe to call at any time. With `ending`
    /// the tool itself is about to go: a browser instance the self-check is still looking at
    /// is asked to quit as well, since no report will say that it was left running.
    func cleanUp(ending: Bool = false) {
        if ending {
            browserRun?.abandon()
            browserRun = nil
        }
        if let bundle = underCheck {
            underCheck = nil
            checking?(bundle, false)
        }
        guard sessionVariablesSet else { return }
        endSessionProbe?()
        sessionVariablesSet = false
    }

    // MARK: Running

    func run(_ options: DoctorOptions, completion: @escaping (DoctorReport) -> Void) {
        let real = SystemFacts.systemZone()
        var report = DoctorReport(toolVersion: version, osVersion: SystemFacts.osVersionText(), osBuild: SystemFacts.osBuild(),
                                  architecture: SystemFacts.architecture(), sip: SystemFacts.sip(),
                                  aboveTested: Compatibility.isAbove(SystemFacts.osVersion(), Compatibility.highestTestedOS),
                                  checks: [])
        func finish() {
            running = false
            report.checks.append(DoctorCheck(.loginItem, .info, facts: ["status=" + LoginItem.statusText]))
            let inApplications = Bundle.main.bundlePath.hasPrefix("/Applications/")
                || Bundle.main.bundlePath.hasPrefix(NSHomeDirectory() + "/Applications/")
            report.checks.append(DoctorCheck(.location, .info, facts: ["in-applications-folder=" + (inApplications ? "yes" : "no")]))
            completion(report)
        }

        guard !running else {
            report.checks.append(DoctorCheck(.launchZone, .inconclusive, facts: ["self-check=already-running"]))
            completion(report)
            return
        }
        guard FileManager.default.fileExists(atPath: probeURL.path) else {
            report.checks.append(DoctorCheck(.launchZone, .inconclusive, facts: ["canary=missing"]))
            completion(report)
            return
        }
        // A zone that cannot be mistaken for the real one; without one nothing can be concluded.
        guard let target = DoctorEvaluator.pickTestZone(real: real, offsetSeconds: offset),
              let targetOffset = offset(target) else {
            report.checks.append(DoctorCheck(.launchZone, .inconclusive, facts: ["test-zone=none"]))
            completion(report)
            return
        }
        if SystemFacts.isQuarantined(probeURL.path) {
            // The system would ask before starting it; nobody is watching for that dialog here.
            report.checks.append(DoctorCheck(.launchZone, .inconclusive, facts: ["canary=quarantined"]))
            completion(report)
            return
        }
        running = true
        sweepScratch()
        let zoned = ["TZ": target, "__XPC_TZ": target]
        // Browsers are only started while there is time left to wait for them.
        let browsersBefore = Date().addingTimeInterval(DoctorRunner.browserStartWindow)

        // 1. Without a zone, 2. with one: what does the canary read?
        canaryReport(environment: [:], web: true) { control in
            self.canaryReport(environment: zoned, web: true) { withZone in
                report.checks.append(DoctorEvaluator.launchZone(withZone, control: control, target: target,
                                                                targetOffset: targetOffset, real: real))
                report.checks.append(DoctorEvaluator.launchControl(control, target: target, real: real))
                report.checks.append(DoctorEvaluator.webZone(withZone, control: control, target: target,
                                                             targetOffset: targetOffset, real: real))
                // 3. Can its environment be read back from outside, and 4. does it quit when asked?
                self.stayingCanary(environment: zoned) { pid in
                    let own = pid.flatMap { ProcProbe.proc(pid: $0, bundleID: DoctorRunner.probeBundleID, bundlePath: "", isRegularApp: false) }
                    report.checks.append(DoctorEvaluator.readBack(.readBack, own?.env, target: target, real: real, expectTarget: true))
                    let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
                    let other = finder.flatMap {
                        ProcProbe.proc(pid: $0.processIdentifier, bundleID: "com.apple.finder", bundlePath: "", isRegularApp: true)
                    }
                    report.checks.append(DoctorEvaluator.readBack(.readBackOther, other?.env, target: target, real: real, expectTarget: false))
                    self.quit(pid) { accepted, seconds in
                        report.checks.append(DoctorEvaluator.quit(accepted: accepted, exitedAfter: seconds, limit: 10))
                        let afterSession = {
                            guard options.browsers else { finish(); return }
                            self.browserChecks(environment: zoned, target: target, targetOffset: targetOffset, real: real,
                                               startBefore: browsersBefore) { checks in
                                report.checks.append(contentsOf: checks)
                                finish()
                            }
                        }
                        guard options.session else { afterSession(); return }
                        self.sessionTest(target: target, real: real, offset: self.offset) { check in
                            report.checks.append(check)
                            afterSession()
                        }
                    }
                }
            }
        }
    }

    // MARK: Browsers

    /// A browser is started only this long after the self-check began, so that the whole
    /// check ends before whoever asked for it stops waiting.
    static let browserStartWindow = 150.0
    static let browserSeconds = 40.0

    /// One check per known browser, one after the other. Chrome, Edge and Firefox get an instance
    /// with a profile directory of its own, next to whatever the user has open; Safari has no
    /// such thing and is only looked at while it is not running. Each instance is asked to quit
    /// afterwards; nothing the user had open is touched.
    private func browserChecks(environment: [String: String], target: ZoneID, targetOffset: Int, real: ZoneID,
                               startBefore: Date, completion: @escaping ([DoctorCheck]) -> Void) {
        let pagePath = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/verify.html").path
        guard let page = FileManager.default.contents(atPath: pagePath) else {
            completion([DoctorCheck(.browser, .inconclusive, facts: ["verify-page=missing"], subject: "browsers")])
            return
        }
        var remaining = VerifyBrowser.all
        var checks: [DoctorCheck] = []
        func next() {
            guard !remaining.isEmpty else {
                browserRun = nil
                completion(checks)
                return
            }
            let browser = remaining.removeFirst()
            func skip(_ fact: String) {
                checks.append(DoctorCheck(.browser, .skipped, facts: [fact], subject: browser.name))
                next()
            }
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) else {
                skip("not-installed")
                return
            }
            if !browser.hasOwnProfile, !NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).isEmpty {
                skip("running")
                return
            }
            guard Date() < startBefore else {
                skip("out-of-time")
                return
            }
            let run = BrowserRun(browser: browser, appURL: appURL, environment: environment, scratch: store.canaryURL,
                                 limit: DoctorRunner.browserSeconds, log: log)
            browserRun = run
            if !browser.hasOwnProfile {
                self.underCheck = browser.bundleID
                self.checking?(browser.bundleID, true)
            }
            run.start(page: page) { outcome in
                if self.underCheck == browser.bundleID {
                    self.underCheck = nil
                    self.checking?(browser.bundleID, false)
                }
                var check = VerifyEvaluator.browserCheck(name: browser.name, result: outcome.result, target: target,
                                                         targetOffsetSeconds: targetOffset, real: real)
                if outcome.result == nil, !outcome.facts.isEmpty {
                    check.facts = outcome.facts
                } else {
                    check.facts += outcome.facts
                }
                checks.append(check)
                next()
            }
        }
        next()
    }

    /// Removes what an earlier self-check could not: result files nobody collected and profile
    /// directories of instances that were still running when it ended.
    private func sweepScratch() {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: store.canaryURL, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let old = Date().addingTimeInterval(-600)
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified = modified, modified < old { try? manager.removeItem(at: entry) }
        }
    }

    // MARK: Pieces

    private func resultFile() -> URL {
        store.canaryURL.appendingPathComponent(UUID().uuidString + ".json")
    }

    /// Starts the canary through LaunchServices, as a new instance, in the background.
    private func launchProbe(arguments: [String], environment: [String: String], completion: @escaping (pid_t?) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        if !environment.isEmpty { configuration.environment = environment }
        configuration.arguments = arguments
        configuration.activates = false
        configuration.hides = true
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        let handler: @Sendable (NSRunningApplication?, Error?) -> Void = { running, _ in
            let pid = running?.processIdentifier
            DispatchQueue.main.async { completion(pid) }
        }
        NSWorkspace.shared.openApplication(at: probeURL, configuration: configuration, completionHandler: handler)
    }

    /// Waits for a file to appear and be non-empty; gives up after `seconds`.
    private func waitForFile(_ url: URL, seconds: Double, completion: @escaping (Data?) -> Void) {
        let deadline = Date().addingTimeInterval(seconds)
        var timer: Timer?
        timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            let data = FileManager.default.contents(atPath: url.path)
            let done = (data?.isEmpty == false) || Date() >= deadline
            guard done else { return }
            timer?.invalidate()
            self?.pollers.removeAll { $0 === timer }
            try? FileManager.default.removeItem(at: url)
            completion(data?.isEmpty == false ? data : nil)
        }
        if let timer = timer {
            pollers.append(timer)
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    /// One canary run that reports and exits.
    private func canaryReport(environment: [String: String], web: Bool, completion: @escaping (CanaryReport?) -> Void) {
        let file = resultFile()
        var arguments = ["report"]
        if !web { arguments.append("--no-web") }
        arguments += ["--out", file.path]
        launchProbe(arguments: arguments, environment: environment) { [weak self] pid in
            guard let self = self, pid != nil else { completion(nil); return }
            self.waitForFile(file, seconds: 30) { data in
                completion(data.flatMap(CanaryReport.decode))
            }
        }
    }

    /// A canary that stays alive for a while, as a target for reading its environment and for a quit.
    private func stayingCanary(environment: [String: String], completion: @escaping (pid_t?) -> Void) {
        let file = resultFile()
        launchProbe(arguments: ["stay", "--seconds", "40", "--out", file.path], environment: environment) { [weak self] pid in
            guard let self = self, let pid = pid else { completion(nil); return }
            self.waitForFile(file, seconds: 20) { data in
                completion(data == nil ? nil : pid)
            }
        }
    }

    /// Asks the canary to quit, the way the tool asks apps, and measures how long it takes.
    private func quit(_ pid: pid_t?, completion: @escaping (Bool?, Double?) -> Void) {
        guard let pid = pid, let app = NSRunningApplication(processIdentifier: pid) else { completion(nil, nil); return }
        let started = Date()
        let accepted = app.terminate()
        guard accepted else { completion(false, nil); return }
        var timer: Timer?
        timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            let elapsed = Date().timeIntervalSince(started)
            let gone = app.isTerminated || ProcProbe.isGone(pid: pid)
            guard gone || elapsed >= 10 else { return }
            timer?.invalidate()
            self?.pollers.removeAll { $0 === timer }
            completion(true, gone ? elapsed : nil)
        }
        if let timer = timer {
            pollers.append(timer)
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    /// Scope B's premise: a variable in the login session reaches apps started afterwards, an
    /// explicit value still wins, and nothing is left after removing it. The variables are in
    /// place for a few seconds only; anything else started in that window inherits them.
    private func sessionTest(target: ZoneID, real: ZoneID, offset: @escaping (ZoneID) -> Int?,
                             completion: @escaping (DoctorCheck) -> Void) {
        guard SystemFacts.sessionVariable("TZ") == nil, SystemFacts.sessionVariable("__XPC_TZ") == nil else {
            completion(DoctorCheck(.session, .inconclusive, facts: ["session-already-has-TZ"]))
            return
        }
        let other = DoctorEvaluator.pickTestZone(real: real, offsetSeconds: offset,
                                                 candidates: ["America/New_York", "Europe/Berlin", "Asia/Tokyo"].filter { $0 != target })
        guard let other = other else {
            completion(DoctorCheck(.session, .inconclusive, facts: ["no-second-test-zone"]))
            return
        }
        switch beginSessionProbe?(target) ?? .failed {
        case .started:
            sessionVariablesSet = true
        case .occupied:
            // Somebody set one of the two between the look above and now: theirs is left alone.
            completion(DoctorCheck(.session, .inconclusive, facts: ["session-already-has-TZ"]))
            return
        case .failed:
            completion(DoctorEvaluator.session(setSucceeded: false, inherited: nil, explicit: nil, after: nil,
                                               target: target, other: other, real: real))
            return
        }
        canaryReport(environment: [:], web: true) { inherited in
            self.canaryReport(environment: ["TZ": other, "__XPC_TZ": other], web: false) { explicit in
                self.cleanUp()
                self.canaryReport(environment: [:], web: false) { after in
                    completion(DoctorEvaluator.session(setSucceeded: true, inherited: inherited, explicit: explicit, after: after,
                                                       target: target, other: other, real: real))
                }
            }
        }
    }
}

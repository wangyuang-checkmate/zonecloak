import AppKit
import WebKit

/// Reads the time zone that JavaScript sees inside a `WKWebView`. The page runs in a separate
/// WebContent process, an XPC service, which is the case `__XPC_TZ` exists for.
@MainActor
final class WebProbe: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var window: NSWindow?
    private var completion: (([String: Any]) -> Void)?
    private var timeout: Timer?

    func start(completion: @escaping ([String: Any]) -> Void) {
        self.completion = completion
        let frame = NSRect(x: 0, y: 0, width: 320, height: 200)
        // Nothing of the page is to stay on disk: the canary runs on every self-check, and an
        // uninstall must find nothing of it left.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: frame, configuration: configuration)
        view.navigationDelegate = self
        // The window is never put on screen; it only gives the view a normal home.
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        self.window = window
        self.webView = view
        _ = view.loadHTMLString("<!doctype html><html><body>probe</body></html>", baseURL: nil)
        timeout = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finish(["error": "timeout"])
            }
        }
    }

    private func finish(_ result: [String: Any]) {
        guard let completion = completion else { return }
        self.completion = nil
        timeout?.invalidate()
        completion(result)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let script = """
        JSON.stringify({zone: Intl.DateTimeFormat().resolvedOptions().timeZone, \
        offsetMinutes: new Date().getTimezoneOffset(), date: String(new Date()), \
        languages: Array.from(navigator.languages || []).slice(0, 8)})
        """
        webView.evaluateJavaScript(script) { [weak self] value, error in
            if let text = value as? String, let data = text.data(using: .utf8),
               let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                self?.finish(object)
            } else {
                self?.finish(["error": error.map { String(describing: $0) } ?? "no value"])
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(["error": "navigation failed: \(error.localizedDescription)"])
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(["error": "provisional navigation failed: \(error.localizedDescription)"])
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(["error": "web content process terminated"])
    }
}

/// Parses the probe's arguments and carries out one command.
@MainActor
final class ProbeDelegate: NSObject, NSApplicationDelegate {
    private let arguments: [String]
    private var outPath: String?
    private var webProbe: WebProbe?
    private var timers: [Timer] = []
    private var terminateTargets: [NSRunningApplication] = []
    private var terminateEntries: [[String: Any]] = []
    private var terminateStarted = Date()
    private var terminateTimeout: Double = 20
    private var terminateAllGoneAt: Double?
    private var terminateBundle = ""

    init(arguments: [String]) {
        self.arguments = arguments
        super.init()
    }

    // MARK: Arguments

    /// The probe's own arguments: everything except the values handed on to the app it launches
    /// (`--arg X`), which may well look like flags of the probe itself.
    private var ownArguments: [String] {
        var out: [String] = []
        var index = 0
        while index < arguments.count {
            if arguments[index] == "--arg" {
                index += 2
            } else {
                out.append(arguments[index])
                index += 1
            }
        }
        return out
    }

    private func value(_ flag: String) -> String? {
        let own = ownArguments
        guard let index = own.firstIndex(of: flag), index + 1 < own.count else { return nil }
        return own[index + 1]
    }

    private func values(_ flag: String) -> [String] {
        var out: [String] = []
        var index = 0
        while index < arguments.count {
            if arguments[index] == flag, index + 1 < arguments.count {
                out.append(arguments[index + 1])
                index += 2
            } else {
                index += 1
            }
        }
        return out
    }

    private func has(_ flag: String) -> Bool { ownArguments.contains(flag) }

    private func finish(_ object: [String: Any], code: Int32 = 0) -> Never {
        if let path = outPath {
            _ = writeResult(object, to: path)
        }
        exit(code)
    }

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        outPath = value("--out")
        var command = arguments.first ?? ""
        var seconds = Double(value("--seconds") ?? "") ?? 30

        // A start with no arguments at all looks like an ordinary launch from the Dock. What the
        // probe does then is configured through its preferences, so that a faulty instance used
        // in tests still has a plain argv.
        if arguments.isEmpty {
            let defaults = UserDefaults.standard
            guard defaults.string(forKey: "plainMode") == "stay" else { exit(0) }
            command = "stay"
            seconds = defaults.double(forKey: "plainSeconds") > 0 ? defaults.double(forKey: "plainSeconds") : 30
            outPath = defaults.string(forKey: "plainOut")
        }

        switch command {
        case "report": report()
        case "launch": launch()
        case "terminate": terminate()
        case "procenv": procenv()
        case "list": list()
        case "session-env": sessionEnvironment()
        case "zones": zones()
        case "stay": stay(seconds: seconds)
        default:
            FileHandle.standardError.write(Data("zcprobe: unknown command '\(command)'\n".utf8))
            finish(["error": "unknown command", "command": command], code: 2)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "refuseQuit") {
            return .terminateCancel
        }
        if defaults.bool(forKey: "respawnClean") {
            // Come back through LaunchServices with no extra environment and a plain argv.
            _ = runTool("/usr/bin/open", ["-n", "-g", Bundle.main.bundlePath])
        }
        return .terminateNow
    }

    // MARK: Commands

    /// What this process sees, including the zone inside a web view.
    private func report() {
        var result = selfReport()
        if has("--no-web") {
            finish(result)
        }
        let web = WebProbe()
        webProbe = web
        web.start { webResult in
            result["webkit"] = webResult
            self.finish(result)
        }
    }

    /// Starts another app the way the tool will: an NSWorkspace open with an explicit configuration.
    private func launch() {
        guard let appPath = value("--app") else { finish(["error": "--app is required"], code: 2) }
        var environment: [String: String] = [:]
        for pair in values("--env") {
            guard let equals = pair.firstIndex(of: "=") else { continue }
            environment[String(pair[..<equals])] = String(pair[pair.index(after: equals)...])
        }
        let urls = values("--url").compactMap { text -> URL? in
            text.hasPrefix("/") ? URL(fileURLWithPath: text) : URL(string: text)
        }

        let configuration = NSWorkspace.OpenConfiguration()
        if !environment.isEmpty { configuration.environment = environment }
        let launchArguments = values("--arg")
        if !launchArguments.isEmpty { configuration.arguments = launchArguments }
        configuration.hides = has("--hide")
        configuration.activates = !has("--hide") && !has("--no-activate")
        configuration.createsNewApplicationInstance = has("--new-instance")
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false

        let bundleIdentifier = Bundle(path: appPath)?.bundleIdentifier ?? ""
        let before = bundleIdentifier.isEmpty ? [] :
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).map { Int($0.processIdentifier) }
        let requestedAt = Date().timeIntervalSince1970
        let newInstance = configuration.createsNewApplicationInstance

        let completion: @Sendable (NSRunningApplication?, Error?) -> Void = { running, error in
            let pid = running?.processIdentifier
            let hidden = running?.isHidden
            let active = running?.isActive
            let description = error.map { String(describing: $0) }
            let code = (error as NSError?)?.code
            let domain = (error as NSError?)?.domain
            DispatchQueue.main.async {
              MainActor.assumeIsolated {
                var result: [String: Any] = [
                    "requestedAt": requestedAt,
                    "returnedAfterSeconds": Date().timeIntervalSince1970 - requestedAt,
                    "pidsBefore": before,
                    "bundleIdentifier": bundleIdentifier,
                    "newInstanceRequested": newInstance,
                ]
                if let pid = pid {
                    result["ok"] = true
                    result["pid"] = Int(pid)
                    result["wasAlreadyRunning"] = before.contains(Int(pid))
                    result["hidden"] = hidden ?? false
                    result["active"] = active ?? false
                    for (key, fact) in launchFacts(pid: pid) where key != "pid" { result[key] = fact }
                } else {
                    result["ok"] = false
                    result["error"] = description ?? "no application returned"
                    result["errorCode"] = code ?? 0
                    result["errorDomain"] = domain ?? ""
                }
                self.finish(result, code: pid == nil ? 1 : 0)
              }
            }
        }

        let appURL = URL(fileURLWithPath: appPath)
        if urls.isEmpty {
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration, completionHandler: completion)
        } else {
            NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: configuration, completionHandler: completion)
        }
    }

    /// Asks every instance of an app to quit gracefully and measures what happens.
    private func terminate() {
        guard let bundleIdentifier = value("--bundle-id") else { finish(["error": "--bundle-id is required"], code: 2) }
        terminateBundle = bundleIdentifier
        terminateTimeout = Double(value("--timeout") ?? "") ?? 20
        terminateTargets = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        terminateStarted = Date()
        terminateEntries = []
        for app in terminateTargets {
            let accepted = app.terminate()
            terminateEntries.append(["pid": Int(app.processIdentifier), "accepted": accepted, "exitedAfterSeconds": NSNull(),
                                     "goneAfterSeconds": NSNull()])
        }
        if terminateTargets.isEmpty {
            finish(["bundleIdentifier": bundleIdentifier, "instances": terminateEntries, "allExited": true])
        }
        timers.append(Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollTermination()
            }
        })
    }

    private func pollTermination() {
        let elapsed = Date().timeIntervalSince(terminateStarted)
        // Two readings, kept apart: what the system says of the app ("exited"), and whether a
        // process with that pid still exists ("gone"). The first was seen to stay false long
        // after the second was true.
        for (index, app) in terminateTargets.enumerated() {
            if app.isTerminated, terminateEntries[index]["exitedAfterSeconds"] is NSNull {
                terminateEntries[index]["exitedAfterSeconds"] = elapsed
            }
            let pid = app.processIdentifier
            if terminateEntries[index]["goneAfterSeconds"] is NSNull, pid > 0, kill(pid, 0) == -1, errno == ESRCH {
                terminateEntries[index]["goneAfterSeconds"] = elapsed
            }
        }
        let allExited = terminateTargets.allSatisfy { $0.isTerminated }
        let allGone = terminateEntries.allSatisfy { !($0["goneAfterSeconds"] is NSNull) }
        if allGone, terminateAllGoneAt == nil { terminateAllGoneAt = elapsed }
        // Once every process is gone, the system's own word gets three more seconds.
        let waitedForTheSystem = terminateAllGoneAt.map { elapsed - $0 >= 3 } ?? false
        if allExited || waitedForTheSystem || elapsed >= terminateTimeout {
            finish(["bundleIdentifier": terminateBundle, "instances": terminateEntries, "allExited": allExited,
                    "allGone": allGone, "timeoutSeconds": terminateTimeout])
        }
    }

    /// Reads back argv and the environment of another process.
    private func procenv() {
        guard let text = value("--pid"), let pid = Int32(text) else { finish(["error": "--pid is required"], code: 2) }
        finish(launchFacts(pid: pid))
    }

    private func list() {
        guard let bundleIdentifier = value("--bundle-id") else { finish(["error": "--bundle-id is required"], code: 2) }
        let instances: [[String: Any]] = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).map { app in
            var entry = launchFacts(pid: app.processIdentifier)
            entry["hidden"] = app.isHidden
            entry["active"] = app.isActive
            entry["activationPolicy"] = app.activationPolicy.rawValue
            entry["launchDate"] = app.launchDate?.timeIntervalSince1970 ?? NSNull()
            return entry
        }
        finish(["bundleIdentifier": bundleIdentifier, "instances": instances])
    }

    /// Which of the given zone names this system knows, and what Foundation calls them.
    private func zones() {
        let known = Set(TimeZone.knownTimeZoneIdentifiers)
        var out: [String: Any] = [:]
        for name in values("--name") {
            let zone = TimeZone(identifier: name)
            out[name] = ["known": known.contains(name), "resolves": zone != nil, "identifier": zone.map { $0.identifier as Any } ?? NSNull()]
        }
        finish(["zones": out, "knownCount": known.count, "system": TimeZone.current.identifier])
    }

    /// `launchctl setenv / unsetenv / getenv`, issued by a process that LaunchServices started.
    private func sessionEnvironment() {
        guard arguments.count >= 3 else { finish(["error": "usage: session-env set NAME VALUE | unset NAME | get NAME"], code: 2) }
        let action = arguments[1]
        let name = arguments[2]
        let result: (status: Int32, output: String)
        switch action {
        case "set":
            guard arguments.count >= 4 else { finish(["error": "set needs a value"], code: 2) }
            result = runTool("/bin/launchctl", ["setenv", name, arguments[3]])
        case "unset":
            result = runTool("/bin/launchctl", ["unsetenv", name])
        case "get":
            result = runTool("/bin/launchctl", ["getenv", name])
        default:
            finish(["error": "unknown action", "action": action], code: 2)
        }
        finish(["action": action, "name": name, "status": Int(result.status), "output": result.output],
               code: result.status == 0 ? 0 : 1)
    }

    /// Stays alive as a target for `terminate`, rewriting its report so that a later zone change can be seen.
    private func stay(seconds: Double) {
        var result = selfReport()
        result["staying"] = true
        if let path = outPath { _ = writeResult(result, to: path) }
        if let every = Double(value("--report-every") ?? ""), every > 0, let path = outPath {
            timers.append(Timer.scheduledTimer(withTimeInterval: every, repeats: true) { _ in
                var update = selfReport()
                update["staying"] = true
                update["updatedAt"] = Date().timeIntervalSince1970
                _ = writeResult(update, to: path)
            })
        }
        timers.append(Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
            exit(0)
        })
    }
}

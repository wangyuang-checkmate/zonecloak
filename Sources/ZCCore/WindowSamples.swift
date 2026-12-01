import Foundation

/// Named states of the window, made up, for the tests and for the pictures the test scripts take:
/// every page can be looked at in every state without bringing real apps into that state.
public enum WindowSamples {
    /// The names `debug window --sample` and `debug dump --sample` take.
    public static let names: [String] = [
        "fresh", "configured", "needsRestart", "waitingQuit", "paused", "question", "confirm",
        "zoneSearch", "pickingZone", "checkRunning", "checkPassed", "checkFailed",
        "environmentRunning", "environmentFound", "environmentClean",
        "loginNeedsApproval", "off", "notices", "manyApps", "longNames",
    ]

    /// One made-up state: what the tool would report, what the user is doing, the apps on the Mac.
    public struct Sample: Equatable, Sendable {
        public var input: WindowInput
        public var ui: WindowUIState
        public var candidates: [AppCandidate]
    }

    /// A moment in January, so that no zone used here is on summer time.
    public static let now: Timestamp = 1_800_000_000
    /// The zones the samples are shown with, whatever the machine that draws them has.
    public static let zones = ZoneCatalog(names: ZoneCatalog.commonZones + [
        "America/Toronto", "Europe/Stockholm", "Europe/Kyiv", "America/Argentina/Buenos_Aires", "Asia/Ho_Chi_Minh",
    ])

    static let chrome = "com.google.Chrome"
    static let edge = "com.microsoft.edgemac"
    static let firefox = "org.mozilla.firefox"
    static let safari = "com.apple.Safari"
    static let word = "com.microsoft.Word"
    static let slack = "com.tinyspeck.slackmacgap"

    static let installed: [AppCandidate] = [
        AppCandidate(bundleID: chrome, name: "Google Chrome", path: "/Applications/Google Chrome.app", isRunning: true),
        AppCandidate(bundleID: edge, name: "Microsoft Edge", path: "/Applications/Microsoft Edge.app"),
        AppCandidate(bundleID: firefox, name: "Firefox", path: "/Applications/Firefox.app"),
        AppCandidate(bundleID: safari, name: "Safari", path: "/Applications/Safari.app", isRunning: true),
        AppCandidate(bundleID: word, name: "Microsoft Word", path: "/Applications/Microsoft Word.app"),
        AppCandidate(bundleID: slack, name: "Slack", path: "/Applications/Slack.app", isRunning: true),
        AppCandidate(bundleID: "com.apple.Notes", name: "Notes", path: "/System/Applications/Notes.app"),
        AppCandidate(bundleID: "com.apple.mail", name: "Mail", path: "/System/Applications/Mail.app"),
        AppCandidate(bundleID: "com.tencent.xinWeChat", name: "微信", path: "/Applications/WeChat.app"),
        AppCandidate(bundleID: "com.openai.chat", name: "ChatGPT", path: "/Applications/ChatGPT.app"),
        AppCandidate(bundleID: "com.apple.Terminal", name: "Terminal", path: "/System/Applications/Utilities/Terminal.app"),
        AppCandidate(bundleID: "com.apple.finder", name: "Finder", path: "/System/Library/CoreServices/Finder.app", isRunning: true),
        AppCandidate(bundleID: "app.zonecloak.ZoneCloak", name: "ZoneCloak", path: "/Applications/ZoneCloak.app", isAgent: true, isRunning: true),
    ]

    private static func state(rows: [AppRow] = [], rules: [BundleID: Rule] = [:], enabled: Bool = true, zoneChosen: Bool = true,
                              login: LoginItemState = .on, names: [BundleID: String] = [:]) -> WindowInput {
        var appNames = Dictionary(uniqueKeysWithValues: installed.compactMap { app in app.bundleID.map { ($0, app.name) } })
        appNames.merge(names) { _, new in new }
        var paths = Dictionary(uniqueKeysWithValues: installed.compactMap { app in app.bundleID.map { ($0, app.path) } })
        for app in names.keys where paths[app] == nil { paths[app] = "/Applications/\(names[app] ?? app).app" }
        let zone = zoneChosen ? "Asia/Tokyo" : "Asia/Shanghai"
        let menu = MenuInput(enabled: enabled, activeZone: zone, utcOffsetSeconds: zoneChosen ? 32400 : 28800, following: false,
                             attention: login == .on ? [] : [.noLoginProtection], rows: rows, appNames: appNames, features: .standard,
                             startAtLogin: login != .off, zoneChosen: zoneChosen)
        return WindowInput(menu: menu, systemZone: "Asia/Shanghai", rules: rules, appPaths: paths, loginItem: login,
                           version: "0.2.0", installedInApplications: true, releasesURL: "https://example.com/zonecloak/releases", now: now)
    }

    private static let usualRules: [BundleID: Rule] = [
        chrome: Rule(mode: .follow, enforce: .ask),
        safari: Rule(mode: .follow, enforce: .auto),
        firefox: Rule(mode: .fixed("Europe/Berlin"), enforce: .ask),
        word: Rule(mode: .real, enforce: .ask),
    ]

    private static func usualRows(chrome status: AppStatus = .active(.verified)) -> [AppRow] {
        [
            AppRow(bundleID: chrome, status: status, target: "Asia/Tokyo"),
            AppRow(bundleID: safari, status: .active(.injected), target: "Asia/Tokyo"),
            AppRow(bundleID: firefox, status: .notRunning, target: "Europe/Berlin"),
            AppRow(bundleID: word, status: .active(.native), target: "Asia/Shanghai"),
        ]
    }

    private static func report(failing: Bool) -> DoctorReport {
        var checks = [
            DoctorCheck(.launchZone, .pass, facts: ["libc=target", "foundation=target"]),
            DoctorCheck(.launchControl, .pass, facts: ["libc=real"]),
            DoctorCheck(.webZone, failing ? .fail : .pass, facts: [failing ? "webkit=real" : "webkit=target"]),
            DoctorCheck(.readBack, failing ? .inconclusive : .pass, facts: failing ? ["environment=unreadable"] : ["tz=target"]),
            DoctorCheck(.quit, .pass, facts: ["accepted", "gone=0.4s"]),
            DoctorCheck(.browser, .pass, facts: ["main=target", "workers=target"], subject: "Chrome"),
            DoctorCheck(.browser, failing ? .skipped : .pass, facts: failing ? ["not-installed"] : ["main=target"], subject: "Firefox"),
            DoctorCheck(.browser, .pass, facts: ["main=target", "native=target"], subject: "Safari"),
            DoctorCheck(.loginItem, .info, facts: ["enabled"]),
        ]
        if !failing { checks.insert(DoctorCheck(.session, .pass, facts: ["inherited", "revoked"]), at: 5) }
        return DoctorReport(toolVersion: "0.2.0", osVersion: "27.3", osBuild: "26D5031c", architecture: "arm64", sip: .enabled,
                            aboveTested: true, checks: checks, owned: ["login item"])
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    public static func sample(_ name: String) -> Sample? {
        var input = state(rows: usualRows(), rules: usualRules)
        var ui = WindowUIState()
        switch name {
        case "fresh":
            input = state(zoneChosen: false, login: .off)
        case "configured":
            break
        case "needsRestart":
            var rules = usualRules
            rules[slack] = Rule(mode: .follow, enforce: .ask)
            input = state(rows: usualRows(chrome: .needsRelaunch) + [AppRow(bundleID: slack, status: .needsRelaunch, target: "Asia/Tokyo")],
                          rules: rules)
        case "waitingQuit":
            input = state(rows: usualRows(chrome: .waitingQuit), rules: usualRules)
        case "paused":
            var rules = usualRules
            rules[edge] = Rule(mode: .follow, enforce: .auto)
            input = state(rows: usualRows(chrome: .paused) + [AppRow(bundleID: edge, status: .active(.injected), pendingInstances: 1,
                                                                    externalInstances: 1, target: "Asia/Tokyo")], rules: rules)
            input.autoState = [safari: .needsProof, edge: .demoted]
            ui.page = .apps
        case "question":
            input = state(rows: usualRows(chrome: .needsRelaunch), rules: usualRules)
            input.awaiting = [chrome]
        case "confirm":
            input = state(rows: usualRows(chrome: .needsRelaunch), rules: usualRules)
            ui.pending = .relaunch(chrome)
        case "zoneSearch":
            ui.page = .zone
            ui.zoneQuery = "to"
        case "pickingZone":
            ui.page = .zone
            ui.fixedZoneFor = firefox
        case "checkRunning":
            input.check = .running
            ui.page = .check
            ui.checkBrowsers = true
        case "checkPassed":
            input.check = .finished(report(failing: false))
            ui.page = .check
            ui.checkBrowsers = true
            ui.checkSession = true
        case "checkFailed":
            input.check = .finished(report(failing: true))
            ui.page = .check
        case "environmentRunning":
            input.environment = .running
            ui.page = .check
        case "environmentFound":
            input.environment = .finished(environmentFound, target: "Asia/Tokyo")
            ui.page = .check
        case "environmentClean":
            input.environment = .finished(environmentClean, target: "Asia/Tokyo")
            ui.page = .check
        case "loginNeedsApproval":
            input = state(rows: usualRows(), rules: usualRules, login: .needsApproval)
            ui.page = .settings
        case "off":
            // As the engine reports it while the switch is off: no rule has a zone to give, so
            // what still runs with one is stale and the rest is not managed.
            input = state(rows: [
                AppRow(bundleID: chrome, status: .stale),
                AppRow(bundleID: safari, status: .stale),
                AppRow(bundleID: firefox, status: .notRunning),
                AppRow(bundleID: word, status: .unmanaged),
            ], rules: usualRules, enabled: false)
        case "notices":
            input.notices = [Strings.text(.noticeFileReset, .en, ["file": "state.json"])]
            input.installedInApplications = false
        case "manyApps":
            var rules: [BundleID: Rule] = [:]
            var rows: [AppRow] = []
            var names: [BundleID: String] = [:]
            let states: [AppStatus] = [.active(.verified), .needsRelaunch, .notRunning, .active(.presumed), .ineffective, .relaunching]
            for index in 0..<12 {
                let app = "com.example.app\(index)"
                names[app] = "Example App \(index + 1)"
                rules[app] = Rule(mode: index % 3 == 0 ? .fixed("Europe/London") : .follow, enforce: index % 2 == 0 ? .auto : .ask)
                rows.append(AppRow(bundleID: app, status: states[index % states.count], target: "Asia/Tokyo"))
            }
            input = state(rows: rows, rules: rules, names: names)
            ui.page = .apps
        case "longNames":
            let app = "com.example.remote-desktop.internal-preview"
            let names = [app: "Example Remote Desktop Connection Manager (Internal Preview Build)"]
            input = state(rows: [AppRow(bundleID: app, status: .needsRelaunch, pendingInstances: 2, externalInstances: 3,
                                        target: "America/Argentina/Buenos_Aires")],
                          rules: [app: Rule(mode: .fixed("America/Argentina/Buenos_Aires"), enforce: .auto)], names: names)
            input.autoState = [app: .needsProof]
            ui.page = .apps
            ui.message = WindowUIState.Message(text: Strings.text(.cliStartStalled, .en, ["app": names[app] ?? app, "seconds": "20"]), tone: .problem)
        default:
            return nil
        }
        return Sample(input: input, ui: ui, candidates: installed)
    }

    /// What the environment check finds on a Mac in the state 0.2 leaves it: the VPN carries
    /// IPv4, and nearly everything else still points at the real place.
    public static let environmentFound = EnvironmentFacts(
        os: "27.3 (26D5031c)", sip: .enabled, systemZone: "Asia/Shanghai", storedCityZones: ["Asia/Shanghai"],
        locationServices: true, automaticZone: nil, proxy: .none, ipv4: .tunnel, ipv6: .physical, dns: [.physical],
        globalIPv6OnPhysical: true, computerNameLooksPersonal: true)

    /// And on one set up as the check advises.
    public static let environmentClean = EnvironmentFacts(
        os: "27.3 (26D5031c)", sip: .enabled, systemZone: "Asia/Tokyo", storedCityZones: [], locationServices: false,
        automaticZone: true, proxy: .none, ipv4: .tunnel, ipv6: .none, dns: [.tunnel], fakeIPDNS: true,
        globalIPv6OnPhysical: false, computerNameLooksPersonal: false)

    /// The window as it would look in that state, on the page the sample is about or another one.
    public static func content(_ name: String, page: WindowPage? = nil, language: Language) -> WindowContent? {
        guard var made = sample(name) else { return nil }
        if let page = page { made.ui.page = page }
        var content = WindowModel.build(made.input, candidates: made.candidates, zones: zones, ui: made.ui, language: language)
        content.windowTitle = title(name)
        return content
    }

    /// What a window that shows a made-up state is called: nobody who sees it takes it for the
    /// state of the tool.
    public static func title(_ name: String) -> String {
        "ZoneCloak — sample: \(name)"
    }
}

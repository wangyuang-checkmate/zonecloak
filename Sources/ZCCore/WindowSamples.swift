import Foundation

/// Named states of the window, made up, for the tests and for the pictures the test scripts take:
/// every page can be looked at in every state without bringing real apps into that state.
public enum WindowSamples {
    /// The names `debug window --sample` and `debug dump --sample` take.
    public static let names: [String] = [
        "fresh", "configured", "needsRestart", "waitingQuit", "paused", "question", "confirm",
        "zoneSearch", "pickingZone", "checkRunning", "checkPassed", "checkFailed",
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
        case "loginNeedsApproval":
            input = state(rows: usualRows(), rules: usualRules, login: .needsApproval)
            ui.page = .settings
        case "off":
            input = state(rows: usualRows(chrome: .stale), rules: usualRules, enabled: false)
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

    /// The window as it would look in that state, on the page the sample is about or another one.
    public static func content(_ name: String, page: WindowPage? = nil, language: Language) -> WindowContent? {
        guard var made = sample(name) else { return nil }
        if let page = page { made.ui.page = page }
        return WindowModel.build(made.input, candidates: made.candidates, zones: zones, ui: made.ui, language: language)
    }
}

// A hand-made window with one of every kind of row, for the first look at the real window on a
// Mac. It goes when the pages are built from the state of the tool.
extension WindowSamples {
    // swiftlint:disable:next function_body_length
    public static func kitchenSink(page: WindowPage, language: Language, confirming: Bool = false) -> WindowContent {
        func say(_ zh: String, _ en: String) -> String { language == .zhHans ? zh : en }
        let chrome = "com.google.Chrome"
        let navigation = [
            NavItem(id: "nav.overview", page: .overview, title: say("概览", "Overview"), badge: "2", selected: page == .overview),
            NavItem(id: "nav.apps", page: .apps, title: say("应用", "Apps"), selected: page == .apps),
            NavItem(id: "nav.zone", page: .zone, title: say("时区", "Time Zone"), selected: page == .zone),
            NavItem(id: "nav.check", page: .check, title: say("自检", "Self-check"), selected: page == .check),
            NavItem(id: "nav.settings", page: .settings, title: say("设置", "Settings"), selected: page == .settings),
        ]
        let mode = ChoiceItem(id: "apps.row.\(chrome).mode", title: say("时区", "Zone"), options: [
            ChoiceOption(id: "apps.row.\(chrome).mode.follow", title: say("跟随目标时区（Asia/Tokyo）", "Follow the target zone (Asia/Tokyo)"),
                         action: .setMode(chrome, "follow")),
            ChoiceOption(id: "apps.row.\(chrome).mode.real", title: say("保持真实时区", "Keep the real zone"), action: .setMode(chrome, "real")),
            ChoiceOption(id: "apps.row.\(chrome).mode.other", title: say("固定为某个时区…", "Always one zone…"), action: .chooseFixedZone(chrome)),
        ], selected: "apps.row.\(chrome).mode.follow")
        let enforce = ChoiceItem(id: "apps.row.\(chrome).enforce", title: say("在 ZoneCloak 之外启动时", "When started outside ZoneCloak"), options: [
            ChoiceOption(id: "apps.row.\(chrome).enforce.ask", title: say("只提示", "Only say so"), action: .setEnforce(chrome, auto: false)),
            ChoiceOption(id: "apps.row.\(chrome).enforce.auto", title: say("自动重启一次", "Restart it once"), action: .setEnforce(chrome, auto: true)),
        ], selected: "apps.row.\(chrome).enforce.ask")
        let apps: [WindowRow] = [
            .app(AppItem(id: "apps.row.\(chrome)", bundleID: chrome, name: "Google Chrome", path: "/Applications/Google Chrome.app",
                         status: say("待重启", "Needs a restart"), tone: .attention,
                         detail: say("它是在 ZoneCloak 之外启动的，仍在使用本机时区 Asia/Shanghai。", "It was started outside ZoneCloak and still runs in this Mac's zone, Asia/Shanghai."),
                         mode: mode, enforce: enforce,
                         actions: [ActionItem(id: "apps.row.\(chrome).restart", title: say("重启", "Restart"), action: .relaunch(chrome), style: .prominent),
                                   ActionItem(id: "apps.row.\(chrome).remove", title: say("移除", "Remove"), action: .removeRule(chrome))])),
            .app(AppItem(id: "apps.row.com.apple.Safari", bundleID: "com.apple.Safari", name: "Safari", path: "/Applications/Safari.app",
                         status: say("已生效 · 已验证", "Active · verified"), tone: .good,
                         actions: [ActionItem(id: "apps.row.com.apple.Safari.remove", title: say("移除", "Remove"), action: .removeRule("com.apple.Safari"))])),
            .app(AppItem(id: "apps.row.org.mozilla.firefox", bundleID: "org.mozilla.firefox", name: "Firefox", path: nil,
                         status: say("未运行", "Not running"), tone: .neutral,
                         actions: [ActionItem(id: "apps.row.org.mozilla.firefox.launch", title: say("以该时区启动", "Start with this zone"),
                                              action: .launch("org.mozilla.firefox"))])),
        ]
        var sections: [WindowSection] = []
        switch page {
        case .overview:
            sections = [
                WindowSection(id: "overview.status", rows: [
                    .toggle(ToggleItem(id: "overview.switch", title: say("保护已开启", "Protection is on"),
                                       detail: say("受管应用启动时带着目标时区。", "Managed apps are started with the target zone."),
                                       isOn: true, turnOn: .setEnabled(true), turnOff: .setEnabled(false))),
                    .value(ValueItem(id: "overview.zone", label: say("目标时区", "Target zone"), value: "Asia/Tokyo · UTC+9",
                                     action: ActionItem(id: "overview.zone.change", title: say("更改…", "Change…"), action: .go(.zone)))),
                    .value(ValueItem(id: "overview.system", label: say("本机时区", "This Mac"), value: "Asia/Shanghai · UTC+8")),
                ]),
                WindowSection(id: "overview.attention", title: say("需要处理", "Needs attention"), rows: [
                    .note(NoteItem(id: "overview.attention.restart", tone: .attention, title: say("Google Chrome 待重启", "Google Chrome needs a restart"),
                                   text: say("它是在 ZoneCloak 之外启动的，仍在使用本机时区。重启会关闭它的窗口，隐私窗口和未提交的表单会丢失。",
                                             "It was started outside ZoneCloak and still runs in this Mac's zone. A restart closes its windows; private windows and unsent forms are lost."),
                                   actions: [ActionItem(id: "overview.attention.restart.go", title: say("重启", "Restart"), action: .relaunch(chrome), style: .prominent)])),
                    .note(NoteItem(id: "overview.attention.login", tone: .problem, title: say("开机后不会自动保护", "No protection after a restart of the Mac"),
                                   text: say("ZoneCloak 没有设为登录时启动。", "ZoneCloak is not set to start at login."),
                                   actions: [ActionItem(id: "overview.attention.login.on", title: say("开启登录时启动", "Start at login"), action: .setStartAtLogin(true))])),
                ]),
                WindowSection(id: "overview.steps", title: say("开始使用", "Getting started"), rows: [
                    .check(CheckLine(id: "overview.steps.zone", mark: .done, markText: say("已完成", "Done"), text: say("选择目标时区", "Choose the target zone"))),
                    .check(CheckLine(id: "overview.steps.check", mark: .todo, markText: say("待办", "To do"), text: say("运行一次自检", "Run the self-check once"),
                                     action: ActionItem(id: "overview.steps.check.go", title: say("打开自检", "Open Self-check"), action: .go(.check)))),
                ]),
            ]
        case .apps:
            sections = [
                WindowSection(id: "apps.managed", title: say("受管的应用", "Managed apps"), rows: apps),
                WindowSection(id: "apps.add", title: say("添加应用", "Add an app"), rows: [
                    .search(SearchItem(id: "apps.search", field: .app, placeholder: say("搜索已安装的应用", "Search installed apps"), text: "")),
                    .actions(id: "apps.add.buttons", [ActionItem(id: "apps.add.edge", title: say("添加 Microsoft Edge", "Add Microsoft Edge"), action: .addApp("com.microsoft.edgemac")),
                                                      ActionItem(id: "apps.other", title: say("其他…", "Other…"), action: .pickOtherApp)]),
                ], footnote: say("规则只对之后的启动生效；已在运行的应用需要重启一次。", "A rule applies to later starts; an app that is running needs one restart.")),
            ]
        case .zone:
            sections = [
                WindowSection(id: "zone.pick", rows: [
                    .search(SearchItem(id: "zone.search", field: .zone, placeholder: say("按城市或时区名搜索，如 东京、Tokyo", "Search by city or zone, such as Tokyo"), text: "")),
                    .zone(ZoneItem(id: "zone.pick.Asia:Tokyo", title: say("东京", "Tokyo"), detail: "Asia/Tokyo · UTC+9", selected: true, action: .setZone("Asia/Tokyo"))),
                    .zone(ZoneItem(id: "zone.pick.America:New_York", title: say("纽约", "New York"), detail: "America/New_York · UTC-5", action: .setZone("America/New_York"))),
                    .zone(ZoneItem(id: "zone.pick.Europe:Berlin", title: say("柏林", "Berlin"), detail: "Europe/Berlin · UTC+1", action: .setZone("Europe/Berlin"))),
                ]),
            ]
        case .check:
            sections = [
                WindowSection(id: "check.run", rows: [
                    .note(NoteItem(id: "check.about", text: say("自检用 ZoneCloak 自带的小程序实际启动一次，看它读到的时区对不对。不会退出或重启你的应用。",
                                                              "The self-check starts ZoneCloak's own small helper once and looks at the zone it reads. It never quits or restarts your apps."))),
                    .toggle(ToggleItem(id: "check.browsers", title: say("同时检查已安装的浏览器", "Also check the installed browsers"),
                                       detail: say("每个浏览器用临时配置打开几秒。", "Each is opened for a few seconds with a throw-away profile."),
                                       isOn: false, turnOn: .setCheckOption(.browsers, true), turnOff: .setCheckOption(.browsers, false))),
                    .actions(id: "check.buttons", [ActionItem(id: "check.go", title: say("运行自检", "Run the self-check"), action: .runCheck, style: .prominent, enabled: false)]),
                    .progress(id: "check.progress", text: say("正在检查…", "Checking…")),
                ]),
                WindowSection(id: "check.result", title: say("上次结果", "Last result"), rows: [
                    .check(CheckLine(id: "check.result.0", mark: .pass, markText: "PASS", text: say("以指定时区启动应用", "Starting an app with a given zone"), detail: "libc=target, foundation=target")),
                    .check(CheckLine(id: "check.result.1", mark: .fail, markText: "FAIL", text: say("网页进程的时区", "The zone inside a web view"), detail: "webkit=real")),
                    .check(CheckLine(id: "check.result.2", mark: .unknown, markText: say("未判定", "INCONCLUSIVE"), text: say("读回另一个进程的环境", "Reading back another process"))),
                    .check(CheckLine(id: "check.result.3", mark: .skipped, markText: say("跳过", "SKIPPED"), text: "Firefox")),
                    .check(CheckLine(id: "check.result.4", mark: .info, markText: say("信息", "INFO"), text: say("登录时启动：未开启", "Start at login: off"))),
                    .text(TextItem(id: "check.report", text: "ZoneCloak 0.2.0 self-check\nmacOS 27.0.1 (26A434), arm64, SIP disabled\n\n[PASS] starting an app with a given zone  (libc=target)")),
                    .actions(id: "check.result.buttons", [ActionItem(id: "check.copy", title: say("拷贝报告", "Copy the report"), action: .copyReport)]),
                ]),
            ]
        case .settings:
            sections = [
                WindowSection(id: "settings.start", title: say("启动", "Starting"), rows: [
                    .toggle(ToggleItem(id: "settings.login", title: say("登录时启动 ZoneCloak", "Start ZoneCloak at login"),
                                       detail: say("需要在“系统设置 > 通用 > 登录项”里批准。", "Needs approval in System Settings > General > Login Items."),
                                       isOn: true, enabled: false, turnOn: .setStartAtLogin(true), turnOff: .setStartAtLogin(false))),
                    .choice(ChoiceItem(id: "settings.sample", title: say("示例选项", "A sample choice"), options: [
                        ChoiceOption(id: "settings.sample.a", title: say("第一项", "First"), action: .dismissMessage),
                        ChoiceOption(id: "settings.sample.b", title: say("第二项", "Second"), action: .dismissMessage),
                    ], selected: "settings.sample.b")),
                ]),
                WindowSection(id: "settings.about", title: say("关于", "About"), rows: [
                    .value(ValueItem(id: "settings.version", label: say("版本", "Version"), value: "0.2.0")),
                    .actions(id: "settings.buttons", [ActionItem(id: "settings.restore", title: say("全部还原…", "Restore Everything…"), action: .restoreAll, style: .destructive),
                                                      ActionItem(id: "settings.quit", title: say("退出 ZoneCloak", "Quit ZoneCloak"), action: .quit)]),
                ]),
            ]
        }
        let headings: [WindowPage: String] = [.overview: say("概览", "Overview"), .apps: say("应用", "Apps"), .zone: say("时区", "Time Zone"),
                                              .check: say("自检", "Self-check"), .settings: say("设置", "Settings")]
        return WindowContent(
            page: page, navigation: navigation, heading: headings[page] ?? "",
            subheading: page == .zone ? say("受管应用启动时使用的时区。", "The zone managed apps are started with.") : nil,
            banners: page == .overview ? [NoteItem(id: "banner.location", tone: .attention,
                                                   text: say("ZoneCloak 不在“应用程序”文件夹里运行。登录时启动和自检可能不可靠。",
                                                             "ZoneCloak is not running from the Applications folder. Starting at login and the self-check may be unreliable."))] : [],
            sections: sections,
            message: page == .apps ? MessageItem(text: say("已为 Google Chrome 设置规则。", "A rule for Google Chrome is set."), tone: .good,
                                                 dismiss: ActionItem(id: "message.dismiss", title: say("好", "OK"), action: .dismissMessage)) : nil,
            confirmation: confirming ? ConfirmationItem(
                title: say("重启 Google Chrome？", "Restart Google Chrome?"),
                text: say("它的窗口会关闭再打开。隐私窗口、未提交的表单、进行中的下载和通话会丢失。",
                          "Its windows close and open again. Private windows, unsent forms, downloads and calls in progress are lost."),
                confirm: ActionItem(id: "confirm.ok", title: say("重启", "Restart"), action: .confirm, style: .prominent),
                cancel: ActionItem(id: "confirm.cancel", title: say("取消", "Cancel"), action: .dismissConfirmation)) : nil)
    }
}

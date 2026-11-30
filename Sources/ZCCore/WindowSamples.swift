import Foundation

/// Named states of the window, made up, for the tests and for the pictures the test scripts take:
/// every page can be looked at in every state without bringing real apps into that state.
public enum WindowSamples {
    /// The names `debug window --sample` and `debug dump --sample` take.
    public static let names: [String] = [
        "fresh", "configured", "needsRestart", "waitingQuit", "paused", "question",
        "checkRunning", "checkPassed", "checkFailed", "loginNeedsApproval", "off",
        "notices", "manyApps", "longNames",
    ]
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

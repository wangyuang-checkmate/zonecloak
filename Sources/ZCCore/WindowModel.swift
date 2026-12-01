import Foundation

// The main window as a pure function: `WindowModel.build` turns the state of the tool, the
// apps found on this Mac and what the user is doing in the window into a `WindowContent`, and
// `WindowModel.reduce` says what a click does. Nothing here needs a Mac; the views draw what
// `build` returns and hand every click to `reduce`.

/// Whether "restart it once by itself" is in force for an app whose rule asks for it.
public enum AutoState: String, Equatable, Sendable {
    case on
    /// The system is newer than anything that was tested: one clean restart by hand comes first.
    case needsProof
    /// A request to quit failed: back to "only say so" until a restart by hand succeeds.
    case demoted
}

public enum LoginItemState: String, Equatable, Sendable {
    case off
    case on
    /// Registered, but the user still has to allow it in System Settings.
    case needsApproval
}

public enum CheckState: Equatable, Sendable {
    case never
    case running
    case finished(DoctorReport)
    case failed(String)
}

/// Everything about the tool that the window shows. The service makes one of these.
public struct WindowInput: Equatable, Sendable {
    public var menu: MenuInput
    public var systemZone: ZoneID
    public var rules: [BundleID: Rule]
    public var appPaths: [BundleID: String]
    /// Apps the tool quit and never reopened, where it now takes the user's word.
    public var awaiting: Set<BundleID>
    public var autoState: [BundleID: AutoState]
    public var loginItem: LoginItemState
    public var check: CheckState
    public var environment: EnvironmentState
    public var notices: [String]
    public var version: String
    public var installedInApplications: Bool
    /// Where new versions are published; `nil` when the build does not say.
    public var releasesURL: String?
    public var now: Timestamp

    public init(menu: MenuInput, systemZone: ZoneID, rules: [BundleID: Rule] = [:], appPaths: [BundleID: String] = [:],
                awaiting: Set<BundleID> = [], autoState: [BundleID: AutoState] = [:], loginItem: LoginItemState = .off,
                check: CheckState = .never, environment: EnvironmentState = .never, notices: [String] = [], version: String = "",
                installedInApplications: Bool = true,
                releasesURL: String? = nil, now: Timestamp = 0) {
        self.menu = menu
        self.systemZone = systemZone
        self.rules = rules
        self.appPaths = appPaths
        self.awaiting = awaiting
        self.autoState = autoState
        self.loginItem = loginItem
        self.check = check
        self.environment = environment
        self.notices = notices
        self.version = version
        self.installedInApplications = installedInApplications
        self.releasesURL = releasesURL
        self.now = now
    }
}

/// What the user is doing in the window: nothing of it is the tool's state, and none of it is kept.
public struct WindowUIState: Equatable, Sendable {
    public var page: WindowPage = .overview
    public var zoneQuery = ""
    public var appQuery = ""
    /// The app whose fixed zone is being chosen on the zone page.
    public var fixedZoneFor: BundleID?
    public var checkSession = false
    public var checkBrowsers = false
    /// An action that waits for the user's "yes".
    public var pending: WindowAction?
    public var message: Message?

    public struct Message: Equatable, Sendable {
        public var text: String
        public var tone: Tone

        public init(text: String, tone: Tone) {
            self.text = text
            self.tone = tone
        }
    }

    public init() {}
}

public enum WindowModel {
    /// How many apps are offered before anything is typed, and how many zones a search shows.
    static let candidateLimit = 8
    static let zoneLimit = 12

    // MARK: Building

    // swiftlint:disable:next function_body_length
    public static func build(_ input: WindowInput, candidates: [AppCandidate], zones: ZoneCatalog,
                             ui: WindowUIState, language: Language) -> WindowContent {
        let context = Context(input: input, candidates: candidates, zones: zones, ui: ui, language: language)
        let page = ui.page
        let sections: [WindowSection]
        let heading: String
        var subheading: String?
        var banners: [NoteItem] = []
        switch page {
        case .overview:
            heading = context.t(.wNavOverview)
            sections = context.overview()
            if !input.installedInApplications {
                banners.append(NoteItem(id: "banner.location", tone: .attention, text: context.t(.wNotInApplications)))
            }
            for (index, notice) in input.notices.enumerated() {
                banners.append(NoteItem(id: "banner.notice.\(index)", tone: .attention, text: notice))
            }
            // What 0.2 cannot do, said where it is seen first, with the check of what to do meanwhile.
            banners.append(NoteItem(id: "banner.limits", tone: .attention, text: context.t(.wLimitsBanner),
                                    actions: [ActionItem(id: "banner.limits.check", title: context.t(.wLimitsCheck),
                                                         action: .runEnvironmentCheck,
                                                         enabled: input.environment != .running)]))
        case .apps:
            heading = context.t(.wNavApps)
            subheading = context.t(.wAppsSub)
            sections = context.apps()
            if !input.menu.enabled {
                // Nothing on this page works while the switch is off; the switch is on another page.
                banners.append(NoteItem(id: "banner.off", tone: .attention, text: context.t(.wAppsProtectionOff),
                                        actions: [ActionItem(id: "apps.protection.on", title: context.t(.wSwitchOnButton),
                                                             action: .setEnabled(true))]))
            }
        case .zone:
            heading = context.t(.wNavZone)
            // While the zone of one app is being chosen, the line above the list says so instead.
            subheading = ui.fixedZoneFor == nil ? context.t(.wZoneSub) : nil
            sections = context.zone()
            if let app = ui.fixedZoneFor {
                banners.append(NoteItem(id: "banner.picking", tone: .busy, text: context.t(.wZonePickingFor, ["app": context.name(app)]),
                                        actions: [ActionItem(id: "zone.cancel", title: context.t(.actionCancel), action: .cancelChoosingZone)]))
            }
        case .check:
            heading = context.t(.wNavCheck)
            subheading = context.t(.wCheckSub)
            sections = context.check()
        case .settings:
            heading = context.t(.wNavSettings)
            sections = context.settings()
        }
        let message = ui.message.map {
            MessageItem(text: $0.text, tone: $0.tone,
                        dismiss: ActionItem(id: "message.dismiss", title: context.t(.buttonOK), action: .dismissMessage))
        }
        return WindowContent(page: page, navigation: context.navigation(), heading: heading, subheading: subheading,
                             banners: banners, sections: sections, message: message,
                             confirmation: ui.pending.flatMap { context.confirmation(for: $0) })
    }

    /// The page new versions are published on, from what the build says about where it came
    /// from ("owner/name"). `nil` for anything that is not exactly that: the address is opened
    /// in a browser, so nothing but the two names may end up in it.
    public static func releasesAddress(repository: String?) -> String? {
        guard let repository = repository else { return nil }
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        for part in parts {
            guard !part.isEmpty, part.count <= 100, part != ".", part != ".." else { return nil }
            let plain = part.unicodeScalars.allSatisfy { scalar in
                scalar == "." || scalar == "-" || scalar == "_" || (scalar.value >= 48 && scalar.value <= 57)
                    || (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
            }
            guard plain else { return nil }
        }
        return "https://github.com/\(repository)/releases"
    }

    /// A zone as part of a control's identifier.
    static func zoneKey(_ zone: ZoneID) -> String {
        zone.replacingOccurrences(of: "/", with: ":").replacingOccurrences(of: "+", with: "_p_")
    }

    // MARK: What a click does

    /// Whether the action is carried out only after the user said yes to a question.
    static func needsConfirmation(_ action: WindowAction, _ input: WindowInput) -> Bool {
        switch action {
        case .relaunch(let app):
            // Reopening an app that is not running loses nothing.
            guard !input.awaiting.contains(app), let row = input.menu.rows.first(where: { $0.bundleID == app }) else { return false }
            return row.status != .notRunning
        case .relaunchAll, .restoreAll, .quit:
            return true
        default:
            return false
        }
    }

    /// The window has gone from the screen. Closing it answers an open question with "no", and
    /// nothing that was only being looked at is kept for the next time: a question, the choice
    /// of a zone for one app and an old answer would otherwise be the first things shown then.
    public static func closed(_ ui: inout WindowUIState) {
        ui.pending = nil
        ui.message = nil
        if ui.fixedZoneFor != nil {
            ui.fixedZoneFor = nil
            ui.zoneQuery = ""
            ui.page = .apps
        }
    }

    /// Carries the action out as far as the window itself is concerned and returns what has to
    /// happen outside it.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    public static func reduce(_ ui: inout WindowUIState, _ action: WindowAction, input: WindowInput, language: Language) -> [WindowEffect] {
        switch action {
        case .confirm:
            guard let pending = ui.pending else { return [] }
            ui.pending = nil
            return perform(&ui, pending, input: input, language: language)
        case .dismissConfirmation:
            ui.pending = nil
            return []
        default:
            // While a question is open nothing else is taken.
            guard ui.pending == nil else { return [] }
            if needsConfirmation(action, input) {
                ui.pending = action
                return []
            }
            return perform(&ui, action, input: input, language: language)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func perform(_ ui: inout WindowUIState, _ action: WindowAction, input: WindowInput, language: Language) -> [WindowEffect] {
        func enforce(_ app: BundleID) -> String { (input.rules[app]?.enforce ?? .ask).rawValue }
        func mode(_ app: BundleID) -> String { input.rules[app]?.mode.text ?? "follow" }
        switch action {
        case .confirm, .dismissConfirmation:
            return []
        case .go(let page):
            ui.page = page
            if page != .zone { ui.fixedZoneFor = nil }
            return []
        case .setQuery(let field, let text):
            switch field {
            case .zone: ui.zoneQuery = text
            case .app: ui.appQuery = text
            }
            return []
        case .dismissMessage:
            ui.message = nil
            return []
        case .setEnabled(let on):
            return [.service(.setEnabled(on))]
        case .setZone(let zone):
            ui.zoneQuery = ""
            return [.service(.setZone(zone))]
        case .addApp(let app):
            ui.appQuery = ""
            return [.service(.setRule(app: app, mode: "follow", enforce: "ask"))]
        case .pickOtherApp:
            return [.pickApp]
        case .setMode(let app, let chosen):
            if ui.fixedZoneFor == app {
                ui.fixedZoneFor = nil
                ui.zoneQuery = ""
                ui.page = .apps
            }
            return [.service(.setRule(app: app, mode: chosen, enforce: enforce(app)))]
        case .chooseFixedZone(let app):
            ui.fixedZoneFor = app
            ui.zoneQuery = ""
            ui.page = .zone
            return []
        case .cancelChoosingZone:
            ui.fixedZoneFor = nil
            ui.zoneQuery = ""
            ui.page = .apps
            return []
        case .setEnforce(let app, let auto):
            return [.service(.setRule(app: app, mode: mode(app), enforce: auto ? "auto" : "ask"))]
        case .removeRule(let app):
            return [.service(.removeRule(app: app))]
        case .launch(let app):
            return [.service(.open(app: app, urls: [], restart: false))]
        case .relaunch(let app):
            return [.service(.relaunch(app: app))]
        case .relaunchAll:
            return [.service(.relaunchAll)]
        case .cancelRelaunch(let app):
            return [.service(.cancel(app: app))]
        case .resume(let app):
            return [.service(.resume(app: app))]
        case .setCheckOption(let option, let on):
            switch option {
            case .session: ui.checkSession = on
            case .browsers: ui.checkBrowsers = on
            }
            return []
        case .runCheck:
            guard input.check != .running else { return [] }
            return [.service(.doctor(session: ui.checkSession, browsers: ui.checkBrowsers))]
        case .copyReport:
            guard case .finished(let report) = input.check else { return [] }
            ui.message = WindowUIState.Message(text: Strings.text(.wReportCopied, language), tone: .good)
            return [.copyTransient(report.render(language))]
        case .runEnvironmentCheck:
            // The button is also on the overview: the result is shown on the check page.
            ui.page = .check
            guard input.environment != .running else { return [] }
            return [.service(.environment(json: false))]
        case .copyEnvironmentReport:
            guard case .finished(let facts) = input.environment else { return [] }
            ui.message = WindowUIState.Message(text: Strings.text(.wReportCopied, language), tone: .good)
            let lines = EnvironmentCheck.assess(facts, target: environmentTarget(input), language: language)
            return [.copyTransient(EnvironmentCheck.render(lines, version: input.version, os: facts.os, language: language))]
        case .setStartAtLogin(let on):
            return [.service(.setStartAtLogin(on))]
        case .openLoginItemsSettings:
            return [.openLoginItemsSettings]
        case .restoreAll:
            return [.service(.restore)]
        case .openURL(let address):
            return [.openURL(address)]
        case .copy(let text):
            return [.copy(text)]
        case .quit:
            // A restart that is under way is finished first, which takes seconds: the click was taken.
            ui.message = WindowUIState.Message(text: Strings.text(.wQuitting, language), tone: .busy)
            return [.service(.quit(handover: false))]
        }
    }

    /// The zone the environment check compares with: the target as it is now, once one is chosen.
    static func environmentTarget(_ input: WindowInput) -> ZoneID? {
        input.menu.zoneChosen ? input.menu.activeZone : nil
    }

    /// The service has answered a command the window sent: what it said is shown at the bottom.
    /// The self-check has a page of its own for its result, and a tool that quits says nothing.
    public static func received(_ ui: inout WindowUIState, exitCode: Int32, output: String, for command: CLICommand) {
        switch command {
        case .doctor, .environment, .quit, .status, .version, .showWindow, .debugWindow, .debugDump, .debugPress, .debugShowMenu:
            return
        default:
            break
        }
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        ui.message = WindowUIState.Message(text: text, tone: exitCode == CLIExit.ok ? .good : .problem)
    }
}

// MARK: The pages

private struct Context {
    let input: WindowInput
    let candidates: [AppCandidate]
    let zones: ZoneCatalog
    let ui: WindowUIState
    let language: Language

    func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String {
        Strings.text(key, language, parameters)
    }

    func name(_ app: BundleID) -> String {
        input.menu.appNames[app] ?? candidates.first { $0.bundleID == app }?.name ?? app
    }

    func offset(_ zone: ZoneID) -> String {
        guard let seconds = TimeZone(identifier: zone)?.secondsFromGMT(for: Date(timeIntervalSince1970: input.now)) else { return "" }
        return ZoneCatalog.offsetLabel(seconds: seconds)
    }

    /// "Asia/Tokyo · UTC+9"; a zone that is its own offset ("UTC") is written once.
    func zoneLine(_ zone: ZoneID) -> String {
        let label = offset(zone)
        return label.isEmpty || label == zone ? zone : "\(zone) · \(label)"
    }

    /// "Tokyo — Asia/Tokyo · UTC+9"
    func zoneFull(_ zone: ZoneID) -> String {
        "\(ZoneCatalog.label(for: zone, language: language)) — \(zoneLine(zone))"
    }

    var target: ZoneID { input.menu.activeZone }

    /// The rows of the managed apps, by name: the engine's rows, and a row for every rule the
    /// engine has nothing to say about yet.
    var managed: [AppRow] {
        var rows = input.menu.rows.filter { input.rules[$0.bundleID] != nil }
        for app in input.rules.keys where !rows.contains(where: { $0.bundleID == app }) {
            rows.append(AppRow(bundleID: app, status: .notRunning))
        }
        return rows.sorted { a, b in
            let (na, nb) = (ZoneCatalog.fold(name(a.bundleID)), ZoneCatalog.fold(name(b.bundleID)))
            return na != nb ? na < nb : a.bundleID < b.bundleID
        }
    }

    /// Apps without a rule that still run with a zone the tool gave them.
    var stale: [AppRow] {
        input.menu.rows.filter { input.rules[$0.bundleID] == nil && $0.status == .stale }
    }

    /// What "restart all" acts on: the same apps the engine restarts for it (`Planner.pendingRelaunch`).
    var restartAll: [AppRow] {
        input.menu.rows.filter { $0.status == .needsRelaunch || $0.status == .paused || $0.pendingInstances > 0 }
    }

    func isAwaiting(_ row: AppRow) -> Bool { input.awaiting.contains(row.bundleID) }

    /// Why an app still runs with a zone no rule gives it: its rule is gone, or protection is
    /// off (a rule that is still there has no zone to give then).
    func staleText(_ app: BundleID) -> String {
        t(input.rules[app] == nil ? .wStaleText : .wStaleOffText)
    }

    func tone(_ row: AppRow) -> Tone {
        if isAwaiting(row) { return .attention }
        switch row.status {
        case .active: return row.pendingInstances > 0 ? .attention : .good
        case .needsRelaunch, .stale, .paused: return .attention
        case .ineffective: return .problem
        case .waitingQuit, .relaunching: return .busy
        case .notRunning, .unmanaged: return .neutral
        }
    }

    func status(_ row: AppRow) -> String {
        if isAwaiting(row) { return t(.wAwaitingStatus) }
        var text = MenuModel.stateText(row.status, language)
        if row.pendingInstances > 0 { text += " · " + t(.morePending, ["count": String(row.pendingInstances)]) }
        if row.externalInstances > 0 { text += " · " + t(.externalInstances, ["count": String(row.externalInstances)]) }
        return text
    }

    func navigation() -> [NavItem] {
        let waiting = attention().count
        func item(_ page: WindowPage, _ key: StringKey, badge: String? = nil) -> NavItem {
            NavItem(id: "nav.\(page.rawValue)", page: page, title: t(key), badge: badge, selected: ui.page == page)
        }
        return [
            item(.overview, .wNavOverview, badge: waiting > 0 ? String(waiting) : nil),
            item(.apps, .wNavApps),
            item(.zone, .wNavZone),
            item(.check, .wNavCheck),
            item(.settings, .wNavSettings),
        ]
    }

    // MARK: Overview

    /// What wants the user's attention, most pressing first. Every entry says what it is about
    /// and carries the button that deals with it.
    // swiftlint:disable:next function_body_length
    func attention() -> [NoteItem] {
        var notes: [NoteItem] = []
        func button(_ id: String, _ key: StringKey, _ action: WindowAction, prominent: Bool = false) -> ActionItem {
            ActionItem(id: id, title: t(key), action: action, style: prominent ? .prominent : .normal)
        }
        let rows = input.menu.rows.sorted { name($0.bundleID) < name($1.bundleID) }
        for row in rows where isAwaiting(row) {
            let app = row.bundleID
            notes.append(NoteItem(id: "overview.attention.\(app).ask", tone: .attention,
                                  title: t(.wAskReopenTitle, ["app": name(app)]), text: t(.wAskReopenText),
                                  actions: [button("overview.attention.\(app).reopen", .wReopen, .relaunch(app), prominent: true),
                                            button("overview.attention.\(app).leave", .wLeaveClosed, .cancelRelaunch(app))]))
        }
        for row in rows where !isAwaiting(row) {
            let app = row.bundleID
            let base = "overview.attention.\(app)"
            switch row.status {
            case .needsRelaunch:
                notes.append(NoteItem(id: base + ".needs", tone: .attention, title: t(.wNeedsRestartTitle, ["app": name(app)]),
                                      text: t(.wNeedsRestartText),
                                      actions: [button(base + ".restart", .actionRestart, .relaunch(app), prominent: true)]))
            case .stale:
                notes.append(NoteItem(id: base + ".needs", tone: .attention, title: t(.wNeedsRestartTitle, ["app": name(app)]),
                                      text: staleText(app),
                                      actions: [button(base + ".restart", .actionRestart, .relaunch(app), prominent: true)]))
            case .paused:
                notes.append(NoteItem(id: base + ".paused", tone: .attention, title: t(.wPausedTitle, ["app": name(app)]),
                                      text: t(.wPausedText),
                                      actions: [button(base + ".restart", .actionRestart, .relaunch(app), prominent: true),
                                                button(base + ".resume", .wResume, .resume(app))]))
            case .waitingQuit:
                notes.append(NoteItem(id: base + ".waiting", tone: .busy, title: t(.wWaitingTitle, ["app": name(app)]),
                                      text: t(.wWaitingText),
                                      actions: [button(base + ".cancel", .actionCancel, .cancelRelaunch(app))]))
            case .ineffective:
                notes.append(NoteItem(id: base + ".ineffective", tone: .problem, title: t(.wIneffectiveTitle, ["app": name(app)]),
                                      text: t(.wIneffectiveText),
                                      actions: [button(base + ".check", .wOpenCheck, .go(.check))]))
            case .active, .relaunching, .notRunning, .unmanaged:
                if row.pendingInstances > 0 {
                    notes.append(NoteItem(id: base + ".needs", tone: .attention, title: t(.wNeedsRestartTitle, ["app": name(app)]),
                                          text: t(.morePending, ["count": String(row.pendingInstances)]),
                                          actions: [button(base + ".restart", .actionRestart, .relaunch(app), prominent: true)]))
                }
            }
        }
        // While the first steps are still listed, starting at login is one of them and is not
        // said twice.
        if !showsSteps {
            switch input.loginItem {
            case .off:
                notes.append(NoteItem(id: "overview.attention.login", tone: .attention, title: t(.wNoLoginTitle), text: t(.wNoLoginText),
                                      actions: [button("overview.attention.login.on", .wTurnOnLogin, .setStartAtLogin(true))]))
            case .needsApproval:
                notes.append(NoteItem(id: "overview.attention.login", tone: .attention, title: t(.wLoginApprovalTitle),
                                      text: t(.wLoginApprovalText),
                                      actions: [button("overview.attention.login.settings", .wOpenLoginSettings, .openLoginItemsSettings)]))
            case .on:
                break
            }
        }
        return notes
    }

    /// The first steps are listed until a zone is chosen and an app is managed: before that the
    /// tool does nothing for anybody.
    var showsSteps: Bool { !(input.menu.zoneChosen && !input.rules.isEmpty) }

    // swiftlint:disable:next function_body_length
    func overview() -> [WindowSection] {
        var sections: [WindowSection] = []
        let enabled = input.menu.enabled
        let chosen = input.menu.zoneChosen
        sections.append(WindowSection(id: "overview.status", rows: [
            .toggle(ToggleItem(id: "overview.enabled", title: t(enabled ? .wSwitchOn : .wSwitchOff),
                               detail: t(enabled ? .wSwitchOnDetail : .wSwitchOffDetail), isOn: enabled,
                               turnOn: .setEnabled(true), turnOff: .setEnabled(false))),
            .value(ValueItem(id: "overview.zone", label: t(.wTargetZone), value: chosen ? zoneFull(target) : t(.wZoneNotChosen),
                             action: ActionItem(id: "overview.zone.change", title: t(chosen ? .wChange : .wChoose), action: .go(.zone),
                                                style: chosen ? .normal : .prominent))),
            .value(ValueItem(id: "overview.system", label: t(.wThisMac), value: zoneLine(input.systemZone))),
        ]))

        var notes = attention().map { WindowRow.note($0) }
        let pending = restartAll.count
        if pending > 1 {
            notes.append(.actions(id: "overview.attention.all", [
                ActionItem(id: "overview.restartAll", title: t(.actionRestartAll, ["count": String(pending)]), action: .relaunchAll),
            ]))
        }
        if !notes.isEmpty {
            sections.append(WindowSection(id: "overview.attention", title: t(.wAttention), rows: notes))
        }

        let hasRules = !input.rules.isEmpty
        let loginDone = input.loginItem == .on
        if showsSteps {
            func step(_ id: String, _ done: Bool, _ key: StringKey, _ button: ActionItem) -> WindowRow {
                .check(CheckLine(id: id, mark: done ? .done : .todo, markText: t(done ? .wDone : .wTodo), text: t(key),
                                 action: done ? nil : button))
            }
            let loginButton = input.loginItem == .needsApproval
                ? ActionItem(id: "overview.steps.login.settings", title: t(.wOpenLoginSettings), action: .openLoginItemsSettings)
                : ActionItem(id: "overview.steps.login.on", title: t(.wTurnOnLogin), action: .setStartAtLogin(true))
            var checked = false
            if case .finished = input.check { checked = true }
            sections.append(WindowSection(id: "overview.steps", title: t(.wSteps), rows: [
                step("overview.steps.zone", chosen, .wStepZone,
                     ActionItem(id: "overview.steps.zone.go", title: t(.wChoose), action: .go(.zone))),
                step("overview.steps.apps", hasRules, .wStepApps,
                     ActionItem(id: "overview.steps.apps.go", title: t(.wAddApps), action: .go(.apps))),
                step("overview.steps.login", loginDone, .wStepLogin, loginButton),
                step("overview.steps.check", checked, .wStepCheck,
                     ActionItem(id: "overview.steps.check.go", title: t(.wOpenCheck), action: .go(.check))),
            ]))
        }

        if hasRules {
            var rows: [WindowRow] = managed.map { row in
                .app(AppItem(id: "overview.apps.\(row.bundleID)", bundleID: row.bundleID, name: name(row.bundleID),
                             path: input.appPaths[row.bundleID], status: status(row), tone: tone(row)))
            }
            rows.append(.actions(id: "overview.apps.buttons", [
                ActionItem(id: "overview.apps.manage", title: t(.wManageApps), action: .go(.apps)),
            ]))
            sections.append(WindowSection(id: "overview.apps", title: t(.wManaged), rows: rows))
        }
        return sections
    }

    // MARK: Apps

    /// The buttons of a managed app: what its state calls for, and "remove" last.
    func actions(_ row: AppRow, base: String) -> [ActionItem] {
        let app = row.bundleID
        var items: [ActionItem] = []
        if isAwaiting(row) {
            items.append(ActionItem(id: base + ".reopen", title: t(.wReopen), action: .relaunch(app), style: .prominent))
            items.append(ActionItem(id: base + ".leave", title: t(.wLeaveClosed), action: .cancelRelaunch(app)))
        } else {
            switch row.status {
            case .needsRelaunch, .stale:
                items.append(ActionItem(id: base + ".restart", title: t(.actionRestart), action: .relaunch(app), style: .prominent))
            case .paused:
                items.append(ActionItem(id: base + ".restart", title: t(.actionRestart), action: .relaunch(app), style: .prominent))
                items.append(ActionItem(id: base + ".resume", title: t(.wResume), action: .resume(app)))
            case .waitingQuit:
                items.append(ActionItem(id: base + ".cancel", title: t(.actionCancel), action: .cancelRelaunch(app)))
            case .notRunning:
                // With protection off no rule has a zone, so nothing can be started "with this
                // zone" (the status menu withholds the same start).
                if input.menu.enabled {
                    items.append(ActionItem(id: base + ".launch", title: t(.actionLaunch), action: .launch(app)))
                }
            case .active, .ineffective, .relaunching, .unmanaged:
                if row.pendingInstances > 0 {
                    items.append(ActionItem(id: base + ".restart", title: t(.actionRestart), action: .relaunch(app), style: .prominent))
                }
            }
        }
        items.append(ActionItem(id: base + ".remove", title: t(.wRemove), action: .removeRule(app)))
        return items
    }

    func detail(_ row: AppRow) -> String? {
        if isAwaiting(row) { return t(.wAskReopenText) }
        switch row.status {
        case .needsRelaunch: return t(.wNeedsRestartText)
        case .stale: return staleText(row.bundleID)
        case .paused: return t(.wPausedText)
        case .waitingQuit: return t(.wWaitingText)
        case .ineffective: return t(.wIneffectiveText)
        case .active(let evidence):
            // The word after "active" says how much is known; here is what it means.
            switch evidence {
            case .verified: return t(.wEvidenceVerified)
            case .injected: return t(.wEvidenceInjected)
            case .presumed: return t(.wEvidencePresumed)
            case .native: return t(.wEvidenceNative)
            }
        case .relaunching, .notRunning, .unmanaged:
            return row.externalInstances > 0 ? t(.wExternalText) : nil
        }
    }

    // swiftlint:disable:next function_body_length
    func apps() -> [WindowSection] {
        var rows: [WindowRow] = []
        for row in managed {
            let app = row.bundleID
            guard let rule = input.rules[app] else { continue }
            let base = "apps.row.\(app)"
            var options = [
                ChoiceOption(id: base + ".mode.follow", title: t(.wModeFollow, ["zone": target]), action: .setMode(app, "follow")),
                ChoiceOption(id: base + ".mode.real", title: t(.wModeReal, ["zone": input.systemZone]), action: .setMode(app, "real")),
            ]
            var selected = base + ".mode.follow"
            switch rule.mode {
            case .follow: break
            case .real: selected = base + ".mode.real"
            case .fixed(let zone):
                selected = base + ".mode.fixed"
                options.append(ChoiceOption(id: selected, title: t(.wModeFixed, ["zone": zoneLine(zone)]), action: .setMode(app, zone)))
            }
            options.append(ChoiceOption(id: base + ".mode.other", title: t(.wModeOther), action: .chooseFixedZone(app)))
            let mode = ChoiceItem(id: base + ".mode", title: t(.wModeTitle), options: options, selected: selected)
            let enforce = ChoiceItem(id: base + ".enforce", title: t(.wEnforceTitle), options: [
                ChoiceOption(id: base + ".enforce.ask", title: t(.wEnforceAsk), action: .setEnforce(app, auto: false)),
                ChoiceOption(id: base + ".enforce.auto", title: t(.wEnforceAuto), action: .setEnforce(app, auto: true)),
            ], selected: base + (rule.enforce == .auto ? ".enforce.auto" : ".enforce.ask"))
            var note: String?
            if rule.enforce == .auto {
                switch input.autoState[app] ?? .on {
                case .on: break
                case .needsProof: note = t(.wAutoNeedsProof)
                case .demoted: note = t(.wAutoDemoted)
                }
            }
            rows.append(.app(AppItem(id: base, bundleID: app, name: name(app), path: input.appPaths[app], status: status(row),
                                     tone: tone(row), detail: detail(row), mode: mode, enforce: enforce, enforceNote: note,
                                     actions: actions(row, base: base))))
        }
        // An app whose rule was removed while it ran: nothing to set, one thing to do.
        for row in stale.sorted(by: { name($0.bundleID) < name($1.bundleID) }) {
            let base = "apps.row.\(row.bundleID)"
            rows.append(.app(AppItem(id: base, bundleID: row.bundleID, name: name(row.bundleID), path: input.appPaths[row.bundleID],
                                     status: status(row), tone: tone(row), detail: staleText(row.bundleID),
                                     actions: [ActionItem(id: base + ".restart", title: t(.actionRestart), action: .relaunch(row.bundleID),
                                                          style: .prominent)])))
        }
        if rows.isEmpty {
            rows.append(.note(NoteItem(id: "apps.none", text: t(.wNoRules))))
        }

        let offered = AppCatalog.catalogue(candidates, rules: Set(input.rules.keys))
        let matching = AppCatalog.filter(offered, query: ui.appQuery)
        var add: [WindowRow] = [.search(SearchItem(id: "apps.search", field: .app, placeholder: t(.wAppSearch), text: ui.appQuery))]
        for app in matching.prefix(WindowModel.candidateLimit) {
            guard let bundleID = app.bundleID else { continue }
            add.append(.app(AppItem(id: "apps.add.\(bundleID)", bundleID: bundleID, name: app.name, path: app.path,
                                    status: app.isRunning ? t(.wRunning) : "", tone: .neutral,
                                    actions: [ActionItem(id: "apps.add.\(bundleID).add", title: t(.wAdd), action: .addApp(bundleID))])))
        }
        if matching.isEmpty, !ui.appQuery.trimmingCharacters(in: .whitespaces).isEmpty {
            add.append(.note(NoteItem(id: "apps.add.none", text: t(.wNoAppMatch))))
        } else if matching.count > WindowModel.candidateLimit {
            add.append(.note(NoteItem(id: "apps.add.more", text: t(.wMoreApps, ["count": String(matching.count - WindowModel.candidateLimit)]))))
        }
        add.append(.actions(id: "apps.add.buttons", [ActionItem(id: "apps.other", title: t(.wOtherApp), action: .pickOtherApp)]))
        return [
            WindowSection(id: "apps.managed", title: t(.wManaged), rows: rows),
            WindowSection(id: "apps.add", title: t(.wAddSection), rows: add, footnote: t(.wRuleFootnote)),
        ]
    }

    // MARK: Zone

    func zone() -> [WindowSection] {
        var sections: [WindowSection] = []
        let picking = ui.fixedZoneFor
        // What is in force: the target zone, or the zone the app in question is fixed to.
        var current: ZoneID?
        if let app = picking {
            if case .fixed(let zone)? = input.rules[app]?.mode { current = zone }
        } else {
            if input.menu.zoneChosen { current = target }
            sections.append(WindowSection(id: "zone.current", title: t(.wCurrent), rows: [
                .value(ValueItem(id: "zone.target", label: t(.wTargetZone),
                                 value: input.menu.zoneChosen ? zoneFull(target) : t(.wZoneNotChosen))),
                .value(ValueItem(id: "zone.system", label: t(.wThisMac), value: zoneLine(input.systemZone))),
            ]))
        }
        func item(_ zone: ZoneID, _ label: String) -> WindowRow {
            let selected = current.map { ZoneCatalog.equivalent($0, zone) } ?? false
            let action: WindowAction = picking.map { .setMode($0, zone) } ?? .setZone(zone)
            return .zone(ZoneItem(id: "zone.pick.\(WindowModel.zoneKey(zone))", title: label, detail: zoneLine(zone),
                                  selected: selected, action: action))
        }
        let query = ui.zoneQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: [WindowRow] = [.search(SearchItem(id: "zone.search", field: .zone, placeholder: t(.wZoneSearch), text: ui.zoneQuery))]
        if query.isEmpty {
            rows.append(contentsOf: zones.common.map { item($0, ZoneCatalog.label(for: $0, language: language)) })
            sections.append(WindowSection(id: "zone.pick", title: t(.wZoneCommon), rows: rows))
        } else {
            var matches = zones.search(query, limit: WindowModel.zoneLimit)
            // A zone typed out in full is a hit, whatever the place table knows.
            if matches.isEmpty, let exact = zones.canonicalize(query) {
                matches = [ZoneMatch(zone: exact, label: ZoneCatalog.label(for: exact, language: language))]
            }
            if matches.isEmpty {
                rows.append(.note(NoteItem(id: "zone.none", text: t(.wNoZoneMatch, ["query": query]))))
            }
            rows.append(contentsOf: matches.map { item($0.zone, $0.label) })
            sections.append(WindowSection(id: "zone.pick", title: t(.wZoneResults), rows: rows))
        }
        return sections
    }

    // MARK: Self-check

    func check() -> [WindowSection] {
        environmentSections() + selfCheckSections()
    }

    /// The environment check: conclusions only, worked out here from the facts in memory, so
    /// that they come in the window's language.
    func environmentSections() -> [WindowSection] {
        let running = input.environment == .running
        var rows: [WindowRow] = [
            .note(NoteItem(id: "check.env.about", text: t(.wEnvAbout))),
            .actions(id: "check.env.buttons", [ActionItem(id: "check.env.run", title: t(.wEnvRun), action: .runEnvironmentCheck,
                                                          style: .prominent, enabled: !running)]),
        ]
        if running { rows.append(.progress(id: "check.env.progress", text: t(.wEnvRunning))) }
        switch input.environment {
        case .never, .running:
            break
        case .failed(let reason):
            rows.append(.note(NoteItem(id: "check.env.summary", tone: .problem, text: t(.wEnvUnavailable, ["reason": reason]))))
        case .finished(let facts):
            let lines = EnvironmentCheck.assess(facts, target: WindowModel.environmentTarget(input), language: language)
            let problems = lines.filter { $0.verdict == .problem }.count
            let attention = lines.filter { $0.verdict == .attention }.count
            rows.append(.note(NoteItem(id: "check.env.summary", tone: problems > 0 ? .problem : (attention > 0 ? .attention : .good),
                                       text: problems + attention == 0
                                           ? t(.wEnvNothingFound)
                                           : t(.wEnvFound, ["problems": String(problems), "attention": String(attention)]))))
            for line in lines {
                let mark: CheckLine.Mark
                switch line.verdict {
                case .good: mark = .pass
                case .info: mark = .info
                case .attention: mark = .attention
                case .problem: mark = .fail
                }
                rows.append(.check(CheckLine(id: "check.env.\(line.id)", mark: mark, markText: EnvironmentCheck.word(line.verdict, language),
                                             text: line.text, detail: line.advice.map { "→ " + $0 })))
            }
            rows.append(.actions(id: "check.env.result.buttons", [
                ActionItem(id: "check.env.copy", title: t(.wCopyReport), action: .copyEnvironmentReport, style: .prominent),
            ]))
        }
        return [WindowSection(id: "check.env", title: t(.wEnvSection), rows: rows)]
    }

    func selfCheckSections() -> [WindowSection] {
        let running = input.check == .running
        var run: [WindowRow] = [
            .note(NoteItem(id: "check.about", text: t(.wCheckAbout))),
            .toggle(ToggleItem(id: "check.browsers", title: t(.wCheckBrowsers), detail: t(.wCheckBrowsersDetail), isOn: ui.checkBrowsers,
                               enabled: !running, turnOn: .setCheckOption(.browsers, true), turnOff: .setCheckOption(.browsers, false))),
            .toggle(ToggleItem(id: "check.session", title: t(.wCheckSession), detail: t(.wCheckSessionDetail), isOn: ui.checkSession,
                               enabled: !running, turnOn: .setCheckOption(.session, true), turnOff: .setCheckOption(.session, false))),
            .actions(id: "check.buttons", [ActionItem(id: "check.run", title: t(.wCheckRun), action: .runCheck, style: .prominent,
                                                      enabled: !running)]),
        ]
        if running { run.append(.progress(id: "check.progress", text: t(.wCheckRunning))) }
        var sections = [WindowSection(id: "check.run", rows: run)]

        switch input.check {
        case .never, .running:
            break
        case .failed(let reason):
            sections.append(WindowSection(id: "check.result", title: t(.wCheckResult), rows: [
                .note(NoteItem(id: "check.summary", tone: .problem, text: t(.wCheckUnavailable, ["reason": reason]))),
            ]))
        case .finished(let report):
            var rows: [WindowRow] = [
                .note(NoteItem(id: "check.summary", tone: report.passed ? .good : .problem,
                               text: t(report.passed ? .wCheckPassed : .wCheckFailed))),
            ]
            if report.aboveTested {
                let tested = Compatibility.highestTestedOS.map(String.init).joined(separator: ".")
                rows.append(.note(NoteItem(id: "check.above", tone: .attention, text: t(.wCheckAboveTested, ["tested": tested]))))
            }
            for (index, check) in report.checks.enumerated() {
                let mark: CheckLine.Mark
                let word: StringKey
                switch check.verdict {
                case .pass: (mark, word) = (.pass, .verdictPass)
                case .fail: (mark, word) = (.fail, .verdictFail)
                case .inconclusive: (mark, word) = (.unknown, .verdictInconclusive)
                case .skipped: (mark, word) = (.skipped, .verdictSkipped)
                case .info: (mark, word) = (.info, .verdictInfo)
                }
                rows.append(.check(CheckLine(id: "check.result.\(index)", mark: mark, markText: t(word),
                                             text: t(DoctorReport.titleKey(check.id), ["subject": check.subject ?? ""]),
                                             detail: check.facts.isEmpty ? nil : check.facts.joined(separator: ", "))))
            }
            rows.append(.actions(id: "check.result.buttons", [
                ActionItem(id: "check.copy", title: t(.wCopyReport), action: .copyReport, style: .prominent),
            ]))
            sections.append(WindowSection(id: "check.result", title: t(.wCheckResult), rows: rows))
            sections.append(WindowSection(id: "check.report", title: t(.wReport), rows: [
                .text(TextItem(id: "check.report.text", text: report.render(language))),
            ]))
        }
        return sections
    }

    // MARK: Settings

    func settings() -> [WindowSection] {
        var start: [WindowRow] = []
        let detail: StringKey
        switch input.loginItem {
        case .on: detail = .wLoginOnDetail
        case .off: detail = .wLoginOffDetail
        case .needsApproval: detail = .wLoginApprovalText
        }
        start.append(.toggle(ToggleItem(id: "settings.login", title: t(.wLoginToggle), detail: t(detail), isOn: input.loginItem != .off,
                                        turnOn: .setStartAtLogin(true), turnOff: .setStartAtLogin(false))))
        if input.loginItem == .needsApproval {
            start.append(.actions(id: "settings.login.buttons", [
                ActionItem(id: "settings.login.settings", title: t(.wOpenLoginSettings), action: .openLoginItemsSettings, style: .prominent),
            ]))
        }
        var about: [WindowRow] = [
            .value(ValueItem(id: "settings.version", label: t(.wVersion), value: input.version)),
            .note(NoteItem(id: "settings.update", text: t(.wUpdateText))),
        ]
        if let address = input.releasesURL {
            about.append(.actions(id: "settings.about.buttons", [
                ActionItem(id: "settings.releases", title: t(.wOpenReleases), action: .openURL(address)),
            ]))
        }
        return [
            WindowSection(id: "settings.start", title: t(.wSettingsStart), rows: start),
            WindowSection(id: "settings.restore", title: t(.wRestoreSection), rows: [
                .note(NoteItem(id: "settings.restore.about", text: t(.wRestoreText))),
                .actions(id: "settings.restore.buttons", [
                    ActionItem(id: "settings.restore", title: t(.wRestoreButton), action: .restoreAll, style: .destructive),
                ]),
            ]),
            WindowSection(id: "settings.about", title: t(.wAbout), rows: about),
            WindowSection(id: "settings.quit", rows: [
                .actions(id: "settings.quit.buttons", [ActionItem(id: "settings.quit", title: t(.wQuitButton), action: .quit)]),
            ]),
        ]
    }

    // MARK: Questions

    func confirmation(for action: WindowAction) -> ConfirmationItem? {
        let cancel = ActionItem(id: "confirm.cancel", title: t(.actionCancel), action: .dismissConfirmation)
        func ask(_ title: String, _ text: String, _ confirm: String, destructive: Bool = false) -> ConfirmationItem {
            ConfirmationItem(title: title, text: text,
                             confirm: ActionItem(id: "confirm.ok", title: confirm, action: .confirm, style: destructive ? .destructive : .prominent),
                             cancel: cancel)
        }
        switch action {
        case .relaunch(let app):
            return ask(t(.confirmRestartMessage, ["apps": name(app)]), t(.confirmRestartDetail), t(.actionRestart))
        case .relaunchAll:
            let names = restartAll.map { name($0.bundleID) }.sorted().joined(separator: ", ")
            return ask(t(.confirmRestartMessage, ["apps": names]), t(.confirmRestartDetail), t(.actionRestart))
        case .restoreAll:
            return ask(t(.wConfirmRestoreTitle), t(.wConfirmRestoreText), t(.wConfirmRestoreButton), destructive: true)
        case .quit:
            return ask(t(.wConfirmQuitTitle), t(.wConfirmQuitText), t(.menuQuit), destructive: true)
        default:
            return nil
        }
    }
}

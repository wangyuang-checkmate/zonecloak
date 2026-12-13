import Foundation

// The main window as a pure function (0.3.0, spec v2 §4): `WindowModel.build` turns what the agent
// knows (`WindowInput03`) and what the user is doing in the window (`WindowUIState`) into a
// `WindowContent`, and `WindowModel.reduce` says what a click does. Nothing here needs a Mac; the
// views draw what `build` returns and hand every click to `reduce`.
//
// The rules, and why:
// - The protection is said first, in words: protected, frozen (by the helper's lock, or by
//   ZoneCloak itself while the helper is silent), off, or nothing protected yet. Then why, reason
//   by reason grouped by kind, and what the user can do about each, with the one click that does
//   it where there is one (System Settings, the VPN client, an administrator's request).
// - The exit's zone is named on the overview only, and only once the helper composed the exit as
//   confirmed (or an administrator set the zone): a zone the agent measured that the helper did
//   not accept may be the real one. Nothing in the window names the client's node.
// - Everything that changes what is protected or what the system is made to show needs an
//   administrator: such a click becomes `WindowEffect.adminRequest`, and the helper shows the
//   dialog. One request at a time (the next would be built from a list the first may change),
//   none while the helper does not answer, and none from `debug press`: `needsAdministrator` names
//   the controls only a real click may use (spec review: admin-auth-cannot-succeed, fix 4).
// - What loses something asks first: restarting apps, switching protection off, setting the zone
//   by hand, quitting the agent.

/// What the user is doing in the window: nothing of it is the agent's state, and none of it is kept.
public struct WindowUIState: Equatable, Sendable {
    public var page: WindowPage = .overview
    public var zoneQuery = ""
    public var appQuery = ""
    /// An action that waits for the user's "yes".
    public var pending: WindowAction?
    /// The section of the page that is showing as a sheet (0.4.3), by its `id`; `nil` for none.
    public var sheet: String?
    /// A request that needs an administrator is out, and the helper's dialog may be showing. No
    /// second one starts before it is answered: it would be built from a protected list that the
    /// first may be about to change.
    public var awaitingAdministrator = false
    /// The request that is out is one the helper is expected to carry out without an administrator
    /// (`WindowModel.expectsNoPassword`): the window says "working", not "waiting for an administrator".
    public var awaitingWithoutPassword = false
    /// The request that is out turns an opt-in fix off (0.4.4): its answer says so.
    public var fixTurningOff = false
    /// The apps ticked on the Apps page, in the order they were ticked (0.4.0).
    public var picked: [AppPick] = []
    /// The suggested apps the user unticked, by bundle identifier in lower case: a suggestion is
    /// ticked until it is unticked.
    public var unpicked: Set<String> = []
    /// The list of saved Wi‑Fi networks to forget (0.4.5), while its sheet is open: the names are
    /// the user's, kept here only, and gone with the sheet.
    public var savedWiFi: SavedWiFiListState?
    /// The networks ticked in that list, by name.
    public var savedWiFiPicked: Set<String> = []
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

    public static func build(_ input: WindowInput03, ui: WindowUIState) -> WindowContent {
        let page = Page(input: input, ui: ui)
        let heading: String
        var subheading: String?
        var banners: [NoteItem] = []
        var sections: [WindowSection]
        var header: StatusHeader?
        switch ui.page {
        case .overview:
            heading = page.t(.wNavOverview)
            let parts = page.overviewParts()
            (header, banners, sections) = (parts.header, parts.banners, parts.sections)
        case .apps:
            heading = page.t(.wNavApps)
            sections = page.apps()
            if page.headline == .off { banners.append(page.offBanner(id: "banner.off", key: .appsOffBanner)) }
        case .zone:
            heading = page.t(.wNavZone)
            sections = page.zone()
        case .check:
            heading = page.t(.wNavCheck)
            sections = page.check()
        case .settings:
            heading = page.t(.wNavSettings)
            sections = page.settings()
        }
        // The helper proves updates against a test trust root (CI only): said in red, above every page.
        if input.helper?.testTrust == true {
            banners.insert(NoteItem(id: "banner.testtrust", tone: .problem, text: page.t(.updTestTrust)), at: 0)
        }
        // A request that waits for an administrator says so, whatever else was said last.
        let waiting: StringKey = ui.awaitingWithoutPassword ? .msgWorking : .msgWaitingAdmin
        let shown = ui.awaitingAdministrator ? WindowUIState.Message(text: page.t(waiting), tone: .busy) : ui.message
        let message = shown.map {
            MessageItem(text: $0.text, tone: $0.tone,
                        dismiss: ActionItem(id: "message.dismiss", title: page.t(.buttonOK), action: .dismissMessage,
                                            enabled: !ui.awaitingAdministrator))
        }
        // A sheet shows only while the page has it.
        let sheet = ui.sheet.flatMap { id in sections.contains { $0.id == id && $0.sheet } ? id : nil }
        return WindowContent(page: ui.page, navigation: page.navigation(), heading: heading, subheading: subheading,
                             banners: banners, sections: sections, message: message,
                             confirmation: ui.pending.flatMap { page.confirmation(for: $0) }, status: page.statusSummary(),
                             header: header, sheet: sheet)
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

    /// The command that uninstalls this version, as the release notes give it: the uninstaller of
    /// the same release, run in Terminal (it asks for the password once, through sudo). `nil` for a
    /// build that is no release ("0.3.0-dev") or does not say where it came from: there is no such
    /// script to point at, and the window then sends the user to the releases page.
    /// The install command of this version, as the release page gives it; `nil` for a build that
    /// is no release (a version that is not three numbers) or without a repository.
    /// Terminal, where the install and uninstall commands are pasted (in every macOS since 10.15).
    public static let terminalPath = "/System/Applications/Utilities/Terminal.app"

    public static func installCommand(repository: String?, version: String) -> String? {
        uninstallCommand(repository: repository, version: version).map { $0.replacingOccurrences(of: "/uninstall.sh", with: "/install.sh") }
    }

    public static func uninstallCommand(repository: String?, version: String) -> String? {
        guard let releases = releasesAddress(repository: repository) else { return nil }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ part in
            !part.isEmpty && part.count <= 4 && part.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
        }) else { return nil }
        return "curl -fsSL \(releases)/download/v\(version)/uninstall.sh | bash"
    }

    /// Whether an app can go on the protected list, by the helper's own rules: a proper bundle
    /// identifier, not ZoneCloak, not a VPN client and not one of the apps that run the session
    /// (`HelperPolicy.isProtectable`), in /Applications, the user's ~/Applications or one of
    /// Apple's app folders (`HelperPolicy.isApplicationPath`). The window offers nothing the
    /// helper would refuse: one refused app would cost the whole list.
    public static func protectable(bundleID: BundleID, path: String, userHome: String) -> Bool {
        CLIProtocol.isBundleIdentifier(bundleID) && HelperPolicy.isProtectable(bundleID)
            && HelperPolicy.isApplicationPath(path, userHome: userHome)
    }

    /// Whether a path names the copy of an app that is on the list: the bundle as it was
    /// protected, or as the helper resolved it. The freeze goes by exactly these two
    /// (`FreezeScope`), and tells no upper case from lower: another copy of the same app, with
    /// the same identifier, is never stopped. Paths are compared as written, without their "."
    /// and empty parts; nothing is looked up on disk.
    static func isListedCopy(_ path: String, of app: ProtectedApp) -> Bool {
        func plain(_ path: String) -> String? {
            guard path.hasPrefix("/") else { return nil }
            var parts: [Substring] = []
            for part in path.split(separator: "/") where part != "." {
                if part == ".." { _ = parts.popLast() } else { parts.append(part) }
            }
            return "/" + parts.joined(separator: "/").lowercased()
        }
        guard let picked = plain(path) else { return false }
        return [app.bundlePath, app.resolvedBundlePath].contains { $0.flatMap(plain) == picked }
    }

    /// A zone as part of a control's identifier.
    static func zoneKey(_ zone: ZoneID) -> String {
        zone.replacingOccurrences(of: "/", with: ":").replacingOccurrences(of: "+", with: "_p_")
    }

    /// The zone the environment check compares the system zone with: the one the helper set.
    static func environmentTarget(_ input: WindowInput03) -> ZoneID? {
        input.helper?.acceptedZone
    }

    // MARK: What a click does

    /// Whether the action is carried out only after the user said yes to a question.
    static func needsConfirmation(_ action: WindowAction) -> Bool {
        switch action {
        case .restartApps(let apps): return !apps.isEmpty
        case .setEnabled(let on): return !on
        case .setManualZone, .quit, .forgetSavedWiFi: return true
        default: return false
        }
    }

    /// Whether the action asks the helper for something only an administrator may ask for. Such a
    /// control is used by a real click only: `debug press` (any program of the user can send it)
    /// refuses it, so that nothing but the user can bring up the administrator's dialog. A "yes"
    /// counts as the action it answers.
    public static func needsAdministrator(_ action: WindowAction, pending: WindowAction? = nil) -> Bool {
        switch action {
        case .setEnabled, .protect, .unprotect, .setFreezeChildren, .setManualZone, .followExit, .applyFix, .unapplyFix, .protectPicked,
             .forgetSavedWiFi, .applyRecommendedFixes, .pauseTunnelGuard, .resetBrowserCountry:
            // 0.4.6: the tunnel guard's pause and the browser-country reset are an administrator's
            // too: a click in the window sends them, never `debug press`.
            return true
        case .confirm:
            return pending.map { needsAdministrator($0) } ?? false
        default:
            return false
        }
    }

    /// The window has gone from the screen. Closing it answers an open question with "no", and an
    /// old answer is not kept for the next time. A request that waits for an administrator stays
    /// out: the dialog does not go away with the window, and its answer is still to come.
    public static func closed(_ ui: inout WindowUIState) {
        ui.pending = nil
        ui.message = nil
        ui.sheet = nil
        ui.savedWiFi = nil
        ui.savedWiFiPicked = []
    }

    /// Carries the action out as far as the window itself is concerned and returns what has to
    /// happen outside it.
    /// A check for updates can be started from here: the updater is idle, and the Settings page
    /// has the Update section that shows it. A copy that was never installed has no such section
    /// (it has nothing to update), so neither About nor the menu offers a check there.
    public static func offersUpdateCheck(_ input: WindowInput03) -> Bool {
        input.update.canCheck && !Page(input: input, ui: WindowUIState()).notInstalled
    }

    public static func reduce(_ ui: inout WindowUIState, _ action: WindowAction, input: WindowInput03) -> [WindowEffect] {
        switch action {
        case .confirm:
            guard let pending = ui.pending else { return [] }
            ui.pending = nil
            return perform(&ui, pending, input: input)
        case .dismissConfirmation:
            ui.pending = nil
            return []
        default:
            // While a question is open nothing else is taken.
            guard ui.pending == nil else { return [] }
            if needsConfirmation(action) || updateGoesOffVPN(action, input: input) {
                ui.pending = action
                return []
            }
            return perform(&ui, action, input: input)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func perform(_ ui: inout WindowUIState, _ action: WindowAction, input: WindowInput03) -> [WindowEffect] {
        func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String { Strings.text(key, input.language, parameters) }
        /// The list as the helper takes it: the paths it resolved are its own to fill in.
        func asSent(_ apps: [ProtectedApp]) -> [ProtectedApp] {
            apps.map { ProtectedApp(bundleID: $0.bundleID, bundlePath: $0.bundlePath, includeForeignChildren: $0.includeForeignChildren) }
        }
        func admin(_ request: AdminRequest) -> [WindowEffect] {
            guard !ui.awaitingAdministrator else { return [] }
            guard input.helperAnswers else {
                ui.message = WindowUIState.Message(text: t(.msgHelperSilent), tone: .problem)
                return []
            }
            ui.awaitingAdministrator = true
            ui.awaitingWithoutPassword = expectsNoPassword(request, input: input)
            ui.message = nil
            return [.adminRequest(request)]
        }
        let protected = input.protectedApps
        func isListed(_ app: BundleID) -> Bool { protected.contains { $0.bundleID.lowercased() == app.lowercased() } }

        switch action {
        case .confirm, .dismissConfirmation:
            return []
        case .showSheet(let id):
            ui.sheet = id
            // The list of saved networks goes with its sheet.
            if id != Page.savedWiFiSheet { (ui.savedWiFi, ui.savedWiFiPicked) = (nil, []) }
            return []
        case .openSavedWiFi, .pickSavedWiFi, .forgetSavedWiFi:
            let out = performSavedWiFi(&ui, action, input: input)
            return out.request.map(admin) ?? out.effects
        case .go(let page):
            let before = ui.page
            ui.page = page
            if page != before { (ui.sheet, ui.savedWiFi, ui.savedWiFiPicked) = (nil, nil, []) }
            // Coming to a page, not staying on it: its checks run by themselves when what they
            // last found is old (0.4.0).
            return page == before ? [] : pageOpened(page, input: input)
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
            return admin(.setEnabled(on))
        case .protect(let app, let path):
            let name = Page.appName(app, path: path, input: input)
            // The helper's rule on the place comes first: a copy in Downloads or on a disk image
            // cannot be protected, whether its identifier is on the list or not.
            guard protectable(bundleID: app, path: path, userHome: input.userHome) else {
                ui.message = WindowUIState.Message(text: t(.appsCannotProtect, ["app": name]), tone: .problem)
                return []
            }
            if let listed = protected.first(where: { $0.bundleID.lowercased() == app.lowercased() }) {
                if isListedCopy(path, of: listed) {
                    // Picked again through "Other…": it is protected already (field review W7).
                    ui.message = WindowUIState.Message(text: t(.appsAlreadyProtected, ["app": name]), tone: .attention)
                } else {
                    // Another copy of a listed app: the freeze goes by the listed copy's paths and
                    // the helper takes one entry per identifier, so this one is never stopped.
                    // Calling it protected would be a false word on safety (review WINDOW-1).
                    ui.message = WindowUIState.Message(text: t(.appsOtherCopyProtected, ["app": name, "path": listed.bundlePath]),
                                                       tone: .problem)
                }
                return []
            }
            guard protected.count < HelperChannel.maxProtectedApps else {
                ui.message = WindowUIState.Message(text: t(.appsCannotProtect, ["app": name]), tone: .problem)
                return []
            }
            let effects = admin(.setProtected(asSent(protected) + [ProtectedApp(bundleID: app, bundlePath: path)]))
            if !effects.isEmpty { (ui.appQuery, ui.sheet) = ("", nil) }
            return effects
        case .unprotect(let app):
            guard isListed(app) else { return [] }
            return admin(.setProtected(asSent(protected.filter { $0.bundleID.lowercased() != app.lowercased() })))
        case .setFreezeChildren(let app, let on):
            guard isListed(app) else { return [] }
            var list = asSent(protected)
            for index in list.indices where list[index].bundleID.lowercased() == app.lowercased() {
                list[index].includeForeignChildren = on
            }
            return admin(.setProtected(list))
        case .setManualZone(let zone):
            guard let canonical = input.zones.canonicalize(zone) else { return [] }
            let effects = admin(.manualZone(canonical))
            if !effects.isEmpty { ui.zoneQuery = "" }
            return effects
        case .followExit:
            return admin(.manualZone(nil))
        case .applyFix(let fix):
            // 0.4.5: a fix goes only to a helper that knows it (`FixVersions.helperKnows`).
            guard Page.helperFixes.contains(fix), Page(input: input, ui: ui).helperKnows(fix) else { return [] }
            // 0.4.6: Wi‑Fi off is not asked for while the helper says there is no wired network.
            if fix == .wifiOffWhileProtected && !Page(input: input, ui: ui).wiredNetworkMayBeUp { return [] }
            // Every fix wanted so far stays wanted: the request names the whole set.
            let kept: Set<FixStatus> = [.applied, .pending, .cannotOnThisMac]
            let wanted = Page.helperFixes.filter { $0 == fix || input.protection.fixes[$0].map(kept.contains) == true }
            let effects = admin(.applyFixes(wanted))
            if !effects.isEmpty { ui.fixTurningOff = false }
            return effects
        case .unapplyFix(let fix):
            // Only an opt-in fix, or one of 0.4.5's (`HelperFixes.turnOffable`), is turned off
            // here; the whole set goes again, without it.
            guard HelperFixes.turnOffable.contains(fix), Page.helperFixes.contains(fix) else { return [] }
            let kept: Set<FixStatus> = [.applied, .pending, .cannotOnThisMac]
            let wanted = Page.helperFixes.filter { $0 != fix && input.protection.fixes[$0].map(kept.contains) == true }
            let effects = admin(.applyFixes(wanted))
            if !effects.isEmpty { ui.fixTurningOff = true }
            // 0.4.5: a fix the offer turns on, turned off here, is not offered back: the agent
            // settled the offer when the helper first had the fix (`AgentService.settleNewFixesOffer`),
            // and nothing is put away before the administrator has answered.
            return effects
        case .pauseTunnelGuard(let minutes):
            // 0.4.6: only within the bounds the helper takes, and only to a helper that knows it.
            let request = AdminRequest.pauseTunnelGuard(minutes: minutes)
            guard (0...TunnelGuard.maxPauseMinutes).contains(minutes),
                  FixVersions.helperKnowsRequest(request, version: input.helperVersion) else { return [] }
            return admin(request)
        case .resetBrowserCountry(let browser):
            // 0.4.6: only while Chrome is seen closed (it writes its Local State when it quits),
            // and only to a helper that knows the request; the helper looks again.
            let request = AdminRequest.resetBrowserCountry(browser)
            guard input.chromeRunning == false, FixVersions.helperKnowsRequest(request, version: input.helperVersion) else { return [] }
            return admin(request)

        case .pick(let app, let path, let on):
            let key = app.lowercased()
            let suggested = suggestions(input).contains { $0.bundleID?.lowercased() == key }
            if on {
                ui.unpicked.remove(key)
                guard !suggested, !ui.picked.contains(where: { $0.bundleID.lowercased() == key }) else { return [] }
                guard protectable(bundleID: app, path: path, userHome: input.userHome), !isListed(app) else {
                    ui.message = WindowUIState.Message(text: t(.appsCannotProtect, ["app": Page.appName(app, path: path, input: input)]),
                                                       tone: .problem)
                    return []
                }
                ui.picked.append(AppPick(bundleID: app, path: path))
            } else {
                ui.picked.removeAll { $0.bundleID.lowercased() == key }
                if suggested { ui.unpicked.insert(key) }
            }
            return []
        case .protectPicked:
            // Every ticked app in ONE request: the helper resolves the new ones together, and no
            // second request is built from a list the first is about to change.
            let picks = selection(input, ui: ui)
            guard !picks.isEmpty else {
                ui.message = WindowUIState.Message(text: t(.appsPickNone), tone: .attention)
                return []
            }
            guard protected.count + picks.count <= HelperChannel.maxProtectedApps else {
                ui.message = WindowUIState.Message(text: t(.appsPickTooMany, ["count": String(HelperChannel.maxProtectedApps)]),
                                                   tone: .problem)
                return []
            }
            let effects = admin(.setProtected(asSent(protected) + picks.map { ProtectedApp(bundleID: $0.bundleID, bundlePath: $0.path) }))
            if !effects.isEmpty { (ui.appQuery, ui.sheet) = ("", nil) }
            return effects
        case .setNotifications(let on):
            var settings = input.automation
            settings.notifications = on
            return settings == input.automation ? [] : [.setAutomation(settings)]
        case .setAutoRestart(let on):
            var settings = input.automation
            settings.restartApps = on
            return settings == input.automation ? [] : [.setAutomation(settings)]
        case .setAppearance(let appearance):
            return appearance == input.appearance ? [] : [.setAppearance(appearance)]

        case .checkExitNow:
            // 0.4.4: a click that cannot start a check does not vanish: the Overview says why
            // (the menu opens the window there: `MenuModel.checkNowOutcome`). The agent still
            // hears of it and counts it.
            if case .cannotNow(let block) = MenuModel.checkNowOutcome(input) {
                ui.page = .overview
                ui.message = WindowUIState.Message(text: t(.msgCannotCheckNow, ["reason": t(block.reasonKey)]), tone: .attention)
            }
            return [.checkExit]
        case .checkAgentJob:
            return [.checkAgentJob]
        case .restoreAgentJob:
            return [.restoreAgentJob]
        case .restartApps(let apps):
            guard !apps.isEmpty else { return [] }
            // A stopped app cannot answer a request to quit: the restart waits until they run.
            guard !ProtectionHeadline(input).appsStopped else {
                ui.message = WindowUIState.Message(text: t(.msgRestartWhileFrozen), tone: .attention)
                return []
            }
            return [.relaunch(apps)]
        case .runSelfTest:
            guard input.selfTest != .running else { return [] }
            guard input.helperAnswers else {
                ui.message = WindowUIState.Message(text: t(.msgHelperSilent), tone: .problem)
                return []
            }
            return [.runSelfTest]
        case .runEnvironmentCheck:
            // The button is also elsewhere: the result is shown on the check page.
            ui.page = .check
            guard input.environment != .running else { return [] }
            return [.service(.environment(json: false))]
        case .copyEnvironmentReport:
            guard case .finished(let facts) = input.environment else { return [] }
            ui.message = WindowUIState.Message(text: t(.wReportCopied), tone: .good)
            // A VPN with its own daemon has the findings in its words, and a block of its own (`WindowDaemonVPN.swift`).
            let page = Page(input: input, ui: ui)
            let lines = page.daemonEnvironment(EnvironmentCheck.assess(facts, target: environmentTarget(input), exitCountry: input.exitCountry,
                                                                       regionFix: input.fixes[.deviceRegionFollowsExit],
                                                                       language: input.language))
            return [.copyTransient(page.daemonReport(EnvironmentCheck.render(lines, version: input.version, os: facts.os,
                                                                             language: input.language)))]
        case .dismissMigrationNotes:
            return [.dismissMigrationNotes]
        case .applyRecommendedFixes:
            guard let wanted = Page(input: input, ui: ui).recommendedRequest() else { return [] }
            let effects = admin(.applyFixes(wanted))
            if !effects.isEmpty { ui.fixTurningOff = false }
            return effects
        case .declineNewFixes:
            return [.declineNewFixes]
        case .quit:
            ui.message = WindowUIState.Message(text: t(.wQuitting), tone: .busy)
            return [.service(.quit(handover: false))]
        case .setUpdateMode(let mode):
            guard mode != input.update.mode else { return [] }
            return [.setUpdateMode(mode)]
        case .checkForUpdates:
            guard offersUpdateCheck(input) else { return [] }
            // Reached without a question only while the request goes through the VPN.
            return [.update(.check, offTunnelConfirmed: updateGoesOffVPN(action, input: input))]
        case .installUpdate:
            guard input.update.canInstall else { return [] }
            return [.update(.install, offTunnelConfirmed: updateGoesOffVPN(action, input: input))]

        case .pickOtherApp:
            return [.pickApp]
        case .openSettings(let pane):
            return [.openSettings(pane)]
        case .openApp(let path):
            return [.openApp(path: path)]
        case .openURL(let address):
            return [.openURL(address)]
        case .copy(let text):
            return [.copy(text)]
        case .showAbout:
            return [.showAbout]
        case .connectClient(let id):
            // Only a catalogued client of that kind has such a command.
            guard ClientCatalog.daemonVPN(id: id)?.daemon?.command(.connect) != nil else { return [] }
            return [.connectClient(clientID: id)]
        }
    }

    /// The agent has answered something the window asked of it: what it said is shown at the
    /// bottom, in the window's words. The self-test and the environment check have their own
    /// place for their results, and a command that quits says nothing.
    /// - Parameter installCommand: the window shows an install command (`installCommand(repository:version:)`):
    ///   what a restore that failed points to (0.4.2).
    public static func received(_ ui: inout WindowUIState, _ answer: WindowAnswer, for effect: WindowEffect, language: Language,
                                installCommand: Bool = true) {
        func say(_ key: StringKey, _ tone: Tone, _ parameters: [String: String] = [:]) {
            ui.message = WindowUIState.Message(text: Strings.text(key, language, parameters), tone: tone)
        }
        switch effect {
        case .adminRequest(let request):
            ui.awaitingAdministrator = false
            ui.awaitingWithoutPassword = false
            let turningOff = ui.fixTurningOff
            ui.fixTurningOff = false
            switch answer {
            case .done:
                switch request {
                case .setProtected:
                    // What was ticked is on the list now (or the list changed under it).
                    ui.picked = []
                    say(.msgProtectedChanged, .good)
                case .setEnabled(let on): say(on ? .msgProtectionOn : .msgProtectionOff, .good)
                case .manualZone(let zone): say(zone == nil ? .msgFollowing : .msgManualSet, .good)
                case .applyFixes: say(turningOff ? .msgFixTurnedOff : .msgFixApplied, .good)
                case .restoreAll: say(.msgDone, .good)
                case .forgetWiFiNetworks:
                    (ui.sheet, ui.savedWiFi, ui.savedWiFiPicked) = (nil, nil, [])
                    say(.msgDone, .good)
                case .pauseTunnelGuard, .resetBrowserCountry: say(.msgDone, .good)
                }
            case .forgotten(let removed, let failed):
                (ui.sheet, ui.savedWiFi, ui.savedWiFiPicked) = (nil, nil, [])
                if failed == 0 {
                    say(.msgForgotten, .good, ["count": String(removed)])
                } else {
                    say(.msgForgottenSome, .attention, ["count": String(removed), "failed": String(failed)])
                }
            case .savedWiFi: say(.msgRefused, .problem)
            case .refused, .jobRestore, .savedWiFi, .forgotten: say(.msgRefused, .problem)
            case .notAuthorized: say(.msgNotAuthorized, .attention)
            case .unreachable: say(.msgUnreachable, .problem)
            case .text(let code, let output): show(&ui, code, output)
            }
        case .listSavedWiFi:
            receivedSavedWiFi(&ui, answer, language: language)
        case .relaunch:
            // The helper takes no part in a restart: an app that did not quit (a question about
            // unsaved work, a running job) is what stopped it (field review W4).
            switch answer {
            case .done: break
            case .refused, .jobRestore, .savedWiFi, .forgotten: say(.msgRestartNotDone, .attention)
            case .notAuthorized: say(.msgNotAuthorized, .attention)
            case .unreachable: say(.msgRestartNotDone, .attention)
            case .text(let code, let output): show(&ui, code, output)
            }
        case .restoreAgentJob:
            // Review fix of 0.4.2: "back" only when launchd loaded the job and has it; the file back
            // and the job switched off in Login Items says where to switch it on; a failure names
            // the install command only where the window shows one.
            switch answer {
            case .jobRestore(.loaded?): say(.msgJobRestored, .good)
            case .jobRestore(.switchedOff?): say(.msgJobBackSwitchedOff, .attention)
            case .jobRestore(.notLoaded?), .jobRestore(.switchUnread?): say(.msgJobBackNotLoaded, .attention)
            default: say(installCommand ? .msgJobNotRestored : .msgJobNotRestoredNoCommand, .attention)
            }
        case .runSelfTest, .checkExit, .checkAgentJob, .dismissMigrationNotes, .declineNewFixes:
            switch answer {
            case .done: break
            case .refused, .jobRestore, .savedWiFi, .forgotten: say(.msgRefused, .problem)
            case .notAuthorized: say(.msgNotAuthorized, .attention)
            case .unreachable: say(.msgUnreachable, .problem)
            case .text(let code, let output): show(&ui, code, output)
            }
        case .service(let command):
            // The window hands the agent these two only, and names no other command: the command
            // line's set is the agent's to change (0.3.0 retires 0.2's).
            switch command {
            case .environment, .quit:
                return
            default:
                if case .text(let code, let output) = answer { show(&ui, code, output) }
            }
        case .update:
            // Started says nothing: the status line of the section shows what is under way.
            if case .text(let code, let output) = answer { show(&ui, code, output) }
        case .copy, .copyTransient, .openURL, .openSettings, .openApp, .pickApp, .setUpdateMode, .setAutomation, .setAppearance, .showAbout:
            return
        case .connectClient:
            if answer == .done { say(.dvMsgConnectAsked, .good) } else { say(.dvMsgConnectFailed, .attention) }
        }
    }

    // MARK: Less to do by hand (0.4.0)

    /// How long a result of the self-test or of the environment check counts as fresh: opening
    /// the Check page within this time of it runs nothing.
    public static let checkFreshFor: Double = 600

    /// What happens by itself when a page comes to the front: on the Check page, the helper's
    /// self-test and the environment check, each unless it runs or has a result younger than
    /// `checkFreshFor`. Both only read. `reduce` returns this for `.go`; the app calls it itself
    /// when it shows the window on a page without a click (`zonecloak show check`).
    ///
    /// On the overview (0.4.1), the environment check alone, and only while the helper keeps
    /// "IPv6 off" waiting with nothing in its lock about IPv6: its word is what turns that grey
    /// "Waiting" into "Not needed now" (`ipv6NotNeeded`). It only reads this Mac's own tables and
    /// sends nothing.
    public static func pageOpened(_ page: WindowPage, input: WindowInput03) -> [WindowEffect] {
        func fresh(_ at: Timestamp?) -> Bool {
            guard let at = at, at.isFinite, input.now.isFinite, at <= input.now else { return false }
            return input.now - at < checkFreshFor
        }
        if page == .overview {
            let protection = input.protection
            let holding = protection.reasons.flatMap(\.reasons)
            guard input.fixes[.ipv6OffOnPhysical] == .pending, protection.helperReachable, protection.enabled,
                  !holding.contains(.ipv6OutsideTunnel), !holding.contains(.ipv6Unknown),
                  input.environment != .running else { return [] }
            if case .finished = input.environment, fresh(input.environmentAt) { return [] }
            return [.service(.environment(json: false))]
        }
        guard page == .check else { return [] }
        var effects: [WindowEffect] = []
        var hasSelfTest = false
        if case .finished = input.selfTest { hasSelfTest = true }
        if input.helperAnswers, input.selfTest != .running, !(hasSelfTest && fresh(input.selfTestAt)) { effects.append(.runSelfTest) }
        var hasEnvironment = false
        if case .finished = input.environment { hasEnvironment = true }
        if input.environment != .running, !(hasEnvironment && fresh(input.environmentAt)) {
            effects.append(.service(.environment(json: false)))
        }
        return effects
    }

    /// The apps suggested for protection: only while the helper has said that nothing is
    /// protected yet (`AppCatalog.suggested`).
    static func suggestions(_ input: WindowInput03) -> [AppCandidate] {
        guard let helper = input.helper, helper.protectedApps.isEmpty, input.protection.helperInstalled != false else { return [] }
        return AppCatalog.suggested(input.installed, userHome: input.userHome)
    }

    /// The apps that are ticked now, in the order the request names them: the suggestions that
    /// were not unticked, then what the user ticked. Never one that is on the list already, or
    /// that the helper would refuse.
    public static func selection(_ input: WindowInput03, ui: WindowUIState) -> [AppPick] {
        let listed = Set(input.protectedApps.map { $0.bundleID.lowercased() })
        var seen: Set<String> = []
        var picks: [AppPick] = []
        for app in suggestions(input) {
            guard let bundleID = app.bundleID, !ui.unpicked.contains(bundleID.lowercased()) else { continue }
            if seen.insert(bundleID.lowercased()).inserted { picks.append(AppPick(bundleID: bundleID, path: app.path)) }
        }
        for pick in ui.picked where !listed.contains(pick.bundleID.lowercased())
            && protectable(bundleID: pick.bundleID, path: pick.path, userHome: input.userHome) {
            if seen.insert(pick.bundleID.lowercased()).inserted { picks.append(pick) }
        }
        return picks
    }

    /// Whether the helper is expected to carry the request out without an administrator
    /// (`HelperPolicy.classify`, from what the window knows of the helper's record). For what the
    /// window says while it waits, nothing else: the helper decides, on its own record.
    static func expectsNoPassword(_ request: AdminRequest, input: WindowInput03) -> Bool {
        switch request {
        case .setProtected(let apps):
            return HelperPolicy.mergeProtected(recorded: input.protectedApps, requested: apps).addsOnly
        case .setEnabled(let on):
            return on
        case .applyFixes(let fixes):
            let chosen = Page.helperFixes.filter { input.protection.fixes[$0].map { $0 != .notWanted } == true }
            return Set(fixes) == Set(chosen)
        case .manualZone, .restoreAll, .forgetWiFiNetworks, .pauseTunnelGuard, .resetBrowserCountry:
            return false
        }
    }

    private static func show(_ ui: inout WindowUIState, _ code: Int32, _ output: String) {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        ui.message = WindowUIState.Message(text: text, tone: code == CLIExit.ok ? .good : .problem)
    }
}

// MARK: - The pages

/// One page in the making: the input, the user's state, and how things are put in words.
struct Page {
    let input: WindowInput03
    let ui: WindowUIState

    /// The fixes the helper carries out (the region format is the agent's own; the automatic time
    /// zone is no longer done), in the order they are listed.
    /// 0.4.6: the browsers' WebRTC policy has no row here (workstream B's), but it is listed so that
    /// a request made from another row names it while it is wanted, and never drops it.
    static let helperFixes: [FixID] = [.locationServicesOff, .cityKeysRemoved, .genericComputerName, .ipv6OffOnPhysical, .ipconfigVerboseOff,
                                       .systemDNSFollowsVPN, .localNetworkDetailsHidden, .routerAddressQueriesBlocked, .neutralTimeServer, .deviceRegionFollowsExit,
                                       .tunnelOutsideBlocked, .wifiOffWhileProtected, .browserWebRTCPolicy]
    /// Every fix, in the order the overview lists them.
    static let fixOrder: [FixID] = [.locationServicesOff, .cityKeysRemoved, .genericComputerName, .ipv6OffOnPhysical, .regionFollowsExit,
                                    .ipconfigVerboseOff, .systemDNSFollowsVPN, .localNetworkDetailsHidden, .routerAddressQueriesBlocked,
                                    .neutralTimeServer, .deviceRegionFollowsExit, .tunnelOutsideBlocked, .wifiOffWhileProtected, .automaticZoneOff]

    var language: Language { input.language }
    var headline: ProtectionHeadline { ProtectionHeadline(input) }
    /// A request to the helper can be made now.
    var canAsk: Bool { input.helperAnswers && !ui.awaitingAdministrator }
    /// This copy was never installed: there is no system helper, no launchd job, and nothing it
    /// changed on this Mac. No page then waits for a helper to answer or offers what only an
    /// installed copy has (review WINDOW-5). Not while a helper still answers (its pin file went
    /// while it ran): the switch and the uninstall command stay as long as there is one to ask.
    var notInstalled: Bool { headline == .notInstalled && !input.helperAnswers }
    /// The install command of this build, when it is a release that says where it was published.
    var installCommand: String? { WindowModel.installCommand(repository: input.repository, version: input.version) }

    func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String {
        Strings.text(key, language, parameters)
    }

    // MARK: Names

    /// What an app is called: as the window found it on this Mac, else its bundle's name, else
    /// its identifier.
    static func appName(_ app: BundleID, path: String?, input: WindowInput03) -> String {
        if let found = input.installed.first(where: { $0.bundleID?.lowercased() == app.lowercased() }) { return found.name }
        let bundle = path ?? input.protectedApps.first { $0.bundleID.lowercased() == app.lowercased() }?.bundlePath
        if let last = bundle?.split(separator: "/").last, last.hasSuffix(".app"), last.count > 4 { return String(last.dropLast(4)) }
        return app
    }

    func name(_ app: BundleID) -> String { Page.appName(app, path: nil, input: input) }

    /// Names in a row, as each language writes a list.
    func list(_ names: [String]) -> String { names.joined(separator: language == .zhHans ? "、" : ", ") }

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

    // MARK: Navigation

    func navigation() -> [NavItem] {
        let waiting = input.protection.whatToDo.count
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

    /// What every page but the Overview says of a copy that is not installed, once: that it is
    /// not, and where the way to install it is.
    func notInstalledNote(id: String) -> NoteItem {
        NoteItem(id: id, tone: .attention, text: t(.pageNotInstalled),
                 actions: [ActionItem(id: id + ".overview", title: t(.btnOpenOverview), action: .go(.overview))])
    }

    /// "Protection is off", with the administrator's way to switch it on.
    func offBanner(id: String, key: StringKey) -> NoteItem {
        NoteItem(id: id, tone: .attention, text: t(key),
                 actions: [ActionItem(id: id + ".on", title: t(.btnTurnOn), action: .setEnabled(true), enabled: canAsk)])
    }

    // MARK: Overview (the page itself is in WindowOverview.swift)

    static func kindKey(_ kind: LockReasonKind) -> StringKey {
        switch kind {
        case .network: return .kindNetwork
        case .client: return .kindClient
        case .exit: return .kindExit
        case .zone: return .kindZone
        case .systemSetting: return .kindSystemSetting
        case .agent: return .kindAgent
        case .power: return .kindPower
        }
    }

    // swiftlint:disable:next cyclomatic_complexity
    static func reasonKey(_ reason: LockReason) -> StringKey {
        switch reason {
        case .offline: return .rOffline
        case .noTunnel: return .rNoTunnel
        case .proxyOnly: return .rProxyOnly
        case .proxyNotListening: return .rProxyNotListening
        case .automaticProxy: return .rAutomaticProxy
        case .routeUnknown: return .rRouteUnknown
        case .ipv6OutsideTunnel: return .rIPv6OutsideTunnel
        case .ipv6Unknown: return .rIPv6Unknown
        case .dnsOutsideTunnel: return .rDNSOutsideTunnel
        case .dnsUnknown: return .rDNSUnknown
        case .clientNotGlobal: return .rClientNotGlobal
        case .clientTunOff: return .rClientTunOff
        case .exitUnconfirmed: return .rExitUnconfirmed
        case .exitDirect: return .rExitDirect
        case .exitUnstable: return .rExitUnstable
        case .exitStoppedFollowing: return .rExitStoppedFollowing
        case .zoneMismatch: return .rZoneMismatch
        case .zoneChanging: return .rZoneChanging
        case .automaticZoneOn: return .rAutomaticZoneOn
        case .automaticZoneUnreadable: return .rAutomaticZoneUnreadable
        case .locationServicesOn: return .rLocationServicesOn
        case .locationServicesUnreadable: return .rLocationServicesUnreadable
        case .agentSilent: return .rAgentSilent
        case .agentNotRegistered: return .rAgentNotRegistered
        case .sleeping: return .rSleeping
        case .wakeUnverified: return .rWakeUnverified
        }
    }

    /// A short name of the advice for identifiers.
    static func adviceKey(_ advice: Advice) -> String {
        switch advice {
        case .install: return "install"
        case .enableHelperInLoginItems: return "helper"
        case .enableAgentInLoginItems: return "agent"
        case .agentJobNotRunning: return "agentjob"
        case .restoreAgentJob: return "agentjobmissing"
        case .reinstall: return "reinstall"
        case .connectVPN: return "connect"
        case .turnOnTUN: return "tun"
        case .switchClientToGlobal: return "global"
        case .enableFakeIP: return "fakeip"
        case .routeDNSThroughVPN: return "dns"
        case .routeIPv6ThroughVPN: return "ipv6"
        case .pinOneNode: return "node"
        case .chooseAnotherNode: return "another"
        case .exitNotTaken: return "nottaken"
        case .stopZoneChanges: return "zoneguard"
        case .followAgain: return "follow"
        case .turnOffLocationServices: return "location"
        case .restartApps: return "restart"
        case .connectDaemonVPN: return "daemonconnect"
        case .includeInTunnel: return "split"
        case .useDaemonVPNDNS: return "daemondns"
        case .enableDaemonVPNIPv6: return "daemonipv6"
        case .openDaemonVPN: return "daemonopen"
        }
    }

    /// The clients the window may speak of as "the VPN client", by catalogue id, the likeliest
    /// first: the one whose interface was read, then those that run. None when what was read is
    /// a core of no client the agent knows (a mihomo started by hand that the system proxy points
    /// at): what the window then says is about that core, and a client that happens to run beside
    /// it, with its own TUN on, is not the one to name or to open.
    var clientIDs: [String] {
        guard let observation = input.client else { return [] }
        guard case .read(_, _, let clientID, _) = observation.status else { return observation.running }
        return clientID.map { [$0] + observation.running } ?? []
    }

    /// The VPN client the agent recognised, by name, when it recognised one.
    var clientName: String? {
        for id in clientIDs {
            if let known = ClientCatalog.all.first(where: { $0.id == id }) { return known.name }
        }
        return nil
    }

    /// The installed copy of the recognised client, for the button that opens it.
    var clientApp: AppCandidate? {
        for id in clientIDs {
            guard let known = ClientCatalog.all.first(where: { $0.id == id }) else { continue }
            let bundleIDs = Set(known.bundleIDs.map { $0.lowercased() })
            let copies = input.installed.filter { $0.bundleID.map { bundleIDs.contains($0.lowercased()) } ?? false }
            if let copy = copies.first(where: { $0.path.hasPrefix("/Applications/") }) ?? copies.first { return copy }
        }
        return nil
    }

    /// The reasons that say the route to the internet is no tunnel, or cannot be told: one of them
    /// holds whenever it is none (`EnvironmentCheck.conditions`; a test keeps the two in agreement).
    static let routeIsNoTunnel: Set<LockReason> = [.offline, .noTunnel, .proxyOnly, .proxyNotListening, .automaticProxy, .routeUnknown]

    /// The client's TUN is off while a tunnel holds the route, as the helper's lock has it. The
    /// agent sets a core with its TUN off aside there unless the system proxy points at it
    /// (`ClientProbe.examine`): this is the client in proxy mode beside another VPN, and turning
    /// that system proxy off ends the freeze as turning its TUN on does.
    var tunOffBesideAnotherTunnel: Bool {
        let holding = input.protection.reasons.flatMap(\.reasons)
        return holding.contains(.clientTunOff) && Page.routeIsNoTunnel.isDisjoint(with: holding)
    }

    /// One Issue (0.4.3): the fix as the title, one line of why under it, the full advice behind
    /// its ⓘ, and its buttons. What only some of its buttons need (a command to copy when the
    /// one-click way is there) is folded into its Details.
    func advice(_ item: Advice) -> NoteItem {
        let base = "overview.todo.\(Page.adviceKey(item))"
        // A VPN with its own daemon has advice and words of its own (`WindowDaemonVPN.swift`).
        if let note = daemonAdvice(item, base: base) { return note }
        func note(_ title: StringKey, _ text: StringKey, _ actions: [ActionItem] = [], _ parameters: [String: String] = [:]) -> NoteItem {
            // A client nobody recognised is "VPN Client" in a title and "your VPN client" in a sentence.
            var inText = parameters
            if parameters["client"] != nil, clientName == nil { inText["client"] = t(.adYourClientInText) }
            var info = t(text, inText)
            if let first = info.first, first.isLowercase { info = first.uppercased() + info.dropFirst() }
            return NoteItem(id: base, tone: .attention, title: t(title, parameters), text: why(item), actions: actions, info: info)
        }
        let loginItems = ActionItem(id: base + ".settings", title: t(.btnOpenLoginItems), action: .openSettings(.loginItems), style: .prominent)
        // What only the VPN client can change: the button opens it, when it was found.
        var inClient: [ActionItem] = []
        if let app = clientApp {
            inClient = [ActionItem(id: base + ".client", title: t(.btnOpenApp, ["app": app.name]), action: .openApp(path: app.path))]
        }
        let client = ["client": clientName ?? t(.adYourClient)]
        switch item {
        case .install:
            // Without a command there is nothing to copy: the text says what to run instead.
            return NoteItem(id: base, tone: .attention, title: t(.adInstallTitle),
                            text: t(installCommand == nil ? .installCardTextNoCommand : .installCardText), actions: installActions(base))
        case .restoreAgentJob:
            // One click puts it back (0.4.2), as the user, with no Terminal; the install command
            // stays as the way round (the releases page for a build that has none to show), in the
            // Issue's Details. A copy that could never put it back (not /Applications/ZoneCloak.app)
            // is not offered the button, which could only be refused: the way round is the way, in
            // sight (review fix of 0.4.2).
            var other: [ActionItem] = []
            if let command = installCommand {
                other.append(ActionItem(id: base + ".copy", title: t(.btnCopyInstallCommand), action: .copy(command)))
            } else if let address = WindowModel.releasesAddress(repository: input.repository) {
                other.append(ActionItem(id: base + ".releases", title: t(.wOpenReleases), action: .openURL(address)))
            }
            guard input.jobRestorable else {
                return NoteItem(id: base, tone: .attention, title: t(.adJobMissingTitle), text: t(.adJobMissingText), actions: other,
                                info: t(installCommand == nil ? .adJobMissingTextNoCommand : .adJobMissingTextInstall))
            }
            let restore = ActionItem(id: base + ".restore", title: t(.btnRestoreAgentJob), action: .restoreAgentJob, style: .prominent)
            return NoteItem(id: base, tone: .attention, title: t(.adJobMissingTitle), text: t(.adJobMissingText), actions: [restore],
                            details: other.isEmpty ? nil : DisclosureItem(id: base + ".details", title: t(.detailsTitle),
                                                                          rows: [.actions(id: base + ".details.buttons", other)]))
        case .agentJobNotRunning:
            return note(.adJobNotRunningTitle, .adJobNotRunningText, [
                loginItems, ActionItem(id: base + ".check", title: t(.btnCheckAgain), action: .checkAgentJob),
            ])
        case .exitNotTaken:
            // After another node was chosen: a client nobody can read does not tell the agent, and
            // Check Now saves waiting for the next check.
            return note(.adNotTakenTitle, .adNotTakenText,
                        inClient + [ActionItem(id: base + ".check", title: t(.btnCheckNow), action: .checkExitNow, enabled: exitCheckRuns && !manualCheckRunning)],
                        client)
        case .stopZoneChanges:
            return note(.adZoneGuardTitle, .adZoneGuardText)
        case .enableHelperInLoginItems:
            return note(.adHelperTitle, .adHelperText, [loginItems])
        case .enableAgentInLoginItems:
            return note(.adAgentTitle, .adAgentText, [loginItems])
        case .reinstall:
            var actions: [ActionItem] = []
            if let address = WindowModel.releasesAddress(repository: input.repository) {
                actions.append(ActionItem(id: base + ".releases", title: t(.wOpenReleases), action: .openURL(address), style: .prominent))
            }
            return note(.adReinstallTitle, .adReinstallText, actions)
        case .connectVPN:
            return note(.adConnectTitle, .adConnectText, inClient, client)
        case .turnOnTUN:
            return note(.adTUNTitle, tunOffBesideAnotherTunnel ? .adTUNBesideText : .adTUNText, inClient, client)
        case .switchClientToGlobal:
            return note(.adGlobalTitle, .adGlobalText, inClient, client)
        case .enableFakeIP:
            return note(.adFakeIPTitle, .adFakeIPText, inClient, client)
        case .routeDNSThroughVPN:
            return note(.adDNSTitle, .adDNSText, inClient, client)
        case .routeIPv6ThroughVPN:
            return note(.adIPv6Title, .adIPv6Text, inClient, client)
        case .pinOneNode:
            return note(.adNodeTitle, .adNodeText, inClient, client)
        case .chooseAnotherNode:
            // No way to the Zone page: a zone set by hand does not thaw the apps without a
            // measured exit (field review LOCK-3). Check Now asks the services again.
            return note(.adAnotherTitle, .adAnotherText,
                        inClient + [ActionItem(id: base + ".check", title: t(.btnCheckNow), action: .checkExitNow, enabled: exitCheckRuns && !manualCheckRunning)],
                        client)
        case .followAgain:
            return note(.adFollowTitle, .adFollowText, [
                ActionItem(id: base + ".follow", title: t(.btnFollowAgain), action: .followExit, style: .prominent, enabled: canAsk),
            ])
        case .turnOffLocationServices:
            return note(.adLocationTitle, .adLocationText, [
                ActionItem(id: base + ".settings", title: t(.btnOpenLocation), action: .openSettings(.locationServices), style: .prominent),
            ])
        case .restartApps(let apps):
            // The why is the whole story: no ⓘ.
            var made = note(.adRestartTitle, apps.count == 1 ? .adRestartText_one : .adRestartText_other, [
                ActionItem(id: base + ".restart", title: t(.btnRestartApps), action: .restartApps(apps), style: .prominent,
                           enabled: !headline.appsStopped),
            ], ["apps": list(apps.map(name))])
            made.info = nil
            return made
        case .connectDaemonVPN, .includeInTunnel, .useDaemonVPNDNS, .enableDaemonVPNIPv6, .openDaemonVPN:
            // Worded above; this is only reached if that changes.
            return note(.adConnectTitle, .adConnectText, inClient, client)
        }
    }

    /// The buttons that install: copy the install command and open Terminal (when this build has
    /// a command to show), and the releases page.
    func installActions(_ base: String) -> [ActionItem] {
        var actions: [ActionItem] = []
        if let command = installCommand {
            // Copy goes with the command's field; Terminal, where it is pasted, is the step (one
            // click instead of looking for it in Utilities).
            actions.append(ActionItem(id: base + ".copy", title: t(.buttonCopy), action: .copy(command)))
            actions.append(ActionItem(id: base + ".terminal", title: t(.btnOpenTerminal), action: .openApp(path: WindowModel.terminalPath),
                                      style: .prominent))
        }
        if let address = WindowModel.releasesAddress(repository: input.repository) {
            actions.append(ActionItem(id: base + ".releases", title: t(.wOpenReleases), action: .openURL(address),
                                      style: installCommand == nil ? .prominent : .borderless))
        }
        return actions
    }

    /// Whether the agent may measure the exit now, as it decides it itself
    /// (`ExitFollow.requestsAllowed` with the helper's word on the path): while it may not, no
    /// check runs, a check by hand included, and the window says so instead of "being checked"
    /// (field review CI-4, W7).
    var exitCheckRuns: Bool {
        ExitFollow.requestsAllowed(pathClear: input.protection.pathClear, client: input.client)
    }

    /// The exit as the window may show it.
    enum ExitShown: Equatable {
        case confirmed(ZoneID)
        case manual(ZoneID?)
        case checking
        case notChecked
        case failed(ExitFollowStatus.Failure)
        case notAccepted
        case direct
        case unstable
        case stoppedFollowing
        case measuredHelperSilent
    }

    var exitShown: ExitShown {
        let agent = input.protection.exit
        func fromAgent() -> ExitShown {
            switch agent {
            case .unconfirmed: return exitCheckRuns ? .checking : .notChecked
            case .failed(let failure): return .failed(failure)
            case .confirmed: return input.protection.helperReachable ? .notAccepted : .measuredHelperSilent
            case .direct: return .direct
            case .unstable: return .unstable
            case .stoppedFollowing: return .stoppedFollowing
            }
        }
        guard input.protection.helperReachable, let composed = input.protection.helperExit else { return fromAgent() }
        if input.helper?.following == .manual { return .manual(input.helper?.acceptedZone) }
        switch composed {
        // The only zone of an exit the window names: the helper accepted it.
        case .confirmed(let zone): return .confirmed(zone)
        case .unconfirmed: return fromAgent()
        case .direct: return .direct
        case .unstable: return .unstable
        case .stoppedFollowing: return .stoppedFollowing
        }
    }

    static func fixTitleKey(_ fix: FixID) -> StringKey {
        switch fix {
        case .locationServicesOff: return .fxLocation
        case .automaticZoneOff: return .fxAutoZone
        case .cityKeysRemoved: return .fxCity
        case .ipv6OffOnPhysical: return .fxIPv6
        case .genericComputerName: return .fxName
        case .regionFollowsExit: return .fxRegion
        case .ipconfigVerboseOff: return .fxIpconfig
        case .systemDNSFollowsVPN: return .fxDNSFollow
        case .deviceRegionFollowsExit: return .fxDeviceRegion
        case .localNetworkDetailsHidden: return .fxLeasePin
        case .routerAddressQueriesBlocked: return .fxRouterBlock
        case .neutralTimeServer: return .fxTimeServer
        case .tunnelOutsideBlocked: return .fxTunnelGuard
        case .wifiOffWhileProtected: return .fxWiFiOff
        case .browserWebRTCPolicy: return .fxBrowserWebRTC
        }
    }

    static func fixDoneKey(_ fix: FixID) -> StringKey {
        switch fix {
        case .locationServicesOff: return .fdLocation
        case .automaticZoneOff: return .fdAutoZone
        case .cityKeysRemoved: return .fdCity
        case .ipv6OffOnPhysical: return .fdIPv6
        case .genericComputerName: return .fdName
        case .regionFollowsExit: return .fdRegion
        case .ipconfigVerboseOff: return .fdIpconfig
        case .systemDNSFollowsVPN: return .fdDNSFollow
        case .deviceRegionFollowsExit: return .fdDeviceRegion
        case .localNetworkDetailsHidden: return .fdLeasePin
        case .routerAddressQueriesBlocked: return .fdRouterBlock
        case .neutralTimeServer: return .fdTimeServer
        case .tunnelOutsideBlocked: return .fdTunnelGuard
        case .wifiOffWhileProtected: return .fdWiFiOff
        case .browserWebRTCPolicy: return .fdBrowserWebRTC
        }
    }

    /// How to do by hand what the helper could not do on this Mac.
    static func fixByHandKey(_ fix: FixID) -> StringKey {
        switch fix {
        case .locationServicesOff: return .fhLocation
        case .automaticZoneOff: return .fhAutoZone
        case .cityKeysRemoved: return .fhCity
        case .ipv6OffOnPhysical: return .fhIPv6
        case .genericComputerName: return .fhName
        case .regionFollowsExit: return .fhRegion
        case .ipconfigVerboseOff: return .fhIpconfig
        case .systemDNSFollowsVPN: return .fhDNSFollow
        case .deviceRegionFollowsExit: return .fhDeviceRegion
        case .localNetworkDetailsHidden: return .fhLeasePin
        case .routerAddressQueriesBlocked: return .fhRouterBlock
        case .neutralTimeServer: return .fhTimeServer
        case .tunnelOutsideBlocked: return .fhTunnelGuard
        case .wifiOffWhileProtected: return .fhWiFiOff
        case .browserWebRTCPolicy: return .fhBrowserWebRTC
        }
    }

    /// What a fix that is asked for waits for: two of them wait for a moment of their own.
    static func fixPendingKey(_ fix: FixID) -> StringKey {
        switch fix {
        case .ipv6OffOnPhysical: return .fpIPv6
        case .regionFollowsExit: return .fpRegion
        case .systemDNSFollowsVPN: return .fpDNSFollow
        case .deviceRegionFollowsExit: return .fpDeviceRegion
        case .localNetworkDetailsHidden: return .fpLeasePin
        case .routerAddressQueriesBlocked: return .fpRouterBlock
        case .tunnelOutsideBlocked: return .fpTunnelGuard
        case .wifiOffWhileProtected: return .fpWiFiOff
        case .browserWebRTCPolicy: return .fpBrowserWebRTC
        case .locationServicesOff, .automaticZoneOff, .cityKeysRemoved, .genericComputerName, .ipconfigVerboseOff, .neutralTimeServer:
            return .fpPending
        }
    }

    static func fixStatusKey(_ status: FixStatus) -> StringKey {
        switch status {
        case .applied: return .fsApplied
        case .pending: return .fsPending
        case .cannotOnThisMac: return .fsCannot
        case .notWanted: return .fsNotWanted
        }
    }

    /// IPv6 that waits has nothing to wait for: the helper answers, protection is on, its lock
    /// names no IPv6 going around the tunnel nor one it cannot tell, and the environment check, a
    /// fresh one (`checkFreshFor`), found IPv4 on the network and no public IPv6 address on an
    /// interface that is not a tunnel. The helper keeps the fix `pending` in two cases it does not
    /// tell apart on the wire (`FixStatus`, which a 0.4.0 agent decodes as it is): no such address
    /// (`FixPlan.ipv6Decision`, nothing to do), and an IPv6-only network (`ipv6OnlyNetwork`), where
    /// the address is there and cannot be turned off. With a VPN that carries IPv6 the lock names
    /// no IPv6 reason in the second either (review 0.4.1), so the lock alone cannot say "not
    /// needed": without the check's word, or with an old one, the line stays "Waiting".
    var ipv6NotNeeded: Bool {
        let protection = input.protection
        guard protection.helperReachable && protection.enabled else { return false }
        let holding = protection.reasons.flatMap(\.reasons)
        guard !holding.contains(.ipv6OutsideTunnel) && !holding.contains(.ipv6Unknown) else { return false }
        guard case .finished(let facts) = input.environment, let at = input.environmentAt, at.isFinite, input.now.isFinite,
              at <= input.now, input.now - at < WindowModel.checkFreshFor else { return false }
        return Page.ipv6NotNeeded(facts)
    }

    /// The check's part of `ipv6NotNeeded`: IPv4 on the network, and neither a public IPv6 address
    /// nor (0.4.6) a router advertisement on an interface that is not a tunnel, either of which
    /// makes the helper apply the fix (`FixPlan.ipv6Decision`).
    static func ipv6NotNeeded(_ facts: EnvironmentFacts) -> Bool {
        facts.uplinkHasIPv4 && !facts.globalIPv6OutsideTunnel && facts.ipv6RouterAdvertised != true
    }

    /// The row of the system DNS fix (0.4.4): the helper reports it only while it is wanted, so a
    /// helper that reports its fixes and knows this one (`WindowInput03.helperKnowsDNSFollow`) has
    /// it off. Turned on and off from the row, each with an administrator.
    func dnsFollowLine() -> WindowRow? {
        let fix = FixID.systemDNSFollowsVPN
        let id = "overview.fixes.\(fix.rawValue)"
        let reported = input.fixes[fix]
        guard reported != nil || (input.helperKnowsDNSFollow && !input.protection.fixes.isEmpty) else { return nil }
        let (mark, word, detail): (CheckLine.Mark, StringKey, StringKey)
        switch reported ?? .notWanted {
        case .notWanted:
            let action = ActionItem(id: id + ".apply", title: t(.btnTurnOnFix), action: .applyFix(fix), enabled: canAsk)
            return .check(CheckLine(id: id, mark: .skipped, markText: t(.fsDNSOff), text: t(.fxDNSFollow), detail: t(.fnDNSFollowOff),
                                    action: action))
        case .pending where input.dnsFollowDropped: (mark, word, detail) = (.todo, .fsDNSRestored, .fnDNSFollowRestored)
        case .pending: (mark, word, detail) = (.todo, .fsDNSWaiting, .fpDNSFollow)
        case .applied: (mark, word, detail) = (.done, .fsDNSInEffect, .fdDNSFollow)
        case .cannotOnThisMac: (mark, word, detail) = (.attention, .fsCannot, .fhDNSFollow)
        }
        let action = ActionItem(id: id + ".unapply", title: t(.btnTurnOffFix), action: .unapplyFix(fix), enabled: canAsk)
        return .check(CheckLine(id: id, mark: mark, markText: t(word), text: t(.fxDNSFollow), detail: t(detail), action: action))
    }

    func fixLines() -> [WindowRow] {
        let fixes = input.fixes
        return Page.fixOrder.flatMap { fix -> [WindowRow] in
            if fix == .tunnelOutsideBlocked { return tunnelGuardRows() }
            return fixLine(fix, fixes).map { [$0] } ?? []
        }
    }

    private func fixLine(_ fix: FixID, _ fixes: [FixID: FixStatus]) -> WindowRow? {
        if fix == .wifiOffWhileProtected { return wifiOffLine() }
        if fix == .systemDNSFollowsVPN { return dnsFollowLine() }
        if fix == .deviceRegionFollowsExit { return regionFollowLine() }
        if HelperFixes.recommendedNew.contains(fix) { return newFixLine(fix) }
        guard let status = fixes[fix] else { return nil }
        // No longer carried out: listed only while an earlier version's change still stands.
        if fix == .automaticZoneOff && status == .notWanted { return nil }
        let id = "overview.fixes.\(fix.rawValue)"
        let mark: CheckLine.Mark
        let detail: String?
        var action: ActionItem?
        switch status {
        case .applied:
            (mark, detail) = (.done, t(Page.fixDoneKey(fix)))
        case .pending where fix == .ipv6OffOnPhysical && ipv6NotNeeded:
            // Nothing to turn off: a green check, not a grey circle that reads as work left.
            (mark, detail) = (.done, t(.fnIPv6NotNeeded))
        case .pending:
            (mark, detail) = (.todo, t(Page.fixPendingKey(fix)))
        case .cannotOnThisMac:
            (mark, detail) = (.attention, t(Page.fixByHandKey(fix)))
            if fix == .locationServicesOff {
                action = ActionItem(id: id + ".settings", title: t(.btnOpenLocation), action: .openSettings(.locationServices))
            }
        case .notWanted:
            // Only the helper's fixes are applied by an administrator's request; of the agent's
            // own (the region format) there is nothing to apply here, and nothing to say so.
            let helpers = Page.helperFixes.contains(fix)
            (mark, detail) = (.skipped, helpers ? t(.fnNotWanted) : nil)
            if helpers {
                action = ActionItem(id: id + ".apply", title: t(.btnApplyFix), action: .applyFix(fix), enabled: canAsk)
            }
        }
        let word = status == .pending && fix == .ipv6OffOnPhysical && ipv6NotNeeded ? StringKey.fsNotNeeded : Page.fixStatusKey(status)
        return .check(CheckLine(id: id, mark: mark, markText: t(word), text: t(Page.fixTitleKey(fix)),
                                detail: detail, action: action))
    }

    func migrationText(_ note: MigrationNote) -> String {
        switch note {
        case .scopeDropped: return t(.migScope)
        case .wasSwitchedOff: return t(.migWasOff)
        case .chosenZoneReplaced: return t(.migChosenZone)
        case .ownZoneDropped(let app): return t(.migOwnZone, ["app": name(app)])
        case .realZoneDropped(let app): return t(.migRealZone, ["app": name(app)])
        case .notProtected(let app, let reason):
            let key: StringKey
            switch reason {
            case .notInstalled: key = .migNotInstalled
            case .outsideApplications: key = .migOutside
            case .vpnClient: key = .migVPNClient
            case .listFull: key = .migListFull
            }
            return t(key, ["app": name(app)])
        case .unusableRulesDropped(let count): return t(.migUnusable, ["count": String(count)])
        }
    }

    // MARK: Questions

    /// What is said before the agent quits. An installed copy turns protection off and unloads
    /// its LaunchAgent for this login. A copy that is not installed has no
    /// launchd job to start it again and freezes nothing: it is told as it is.
    var quitQuestionText: String { t(notInstalled ? .confirmQuitNotInstalled : .confirmQuitText3) }

    /// Why a request of the updater would leave outside the VPN: no route through it, or (the
    /// route being the tunnel's) DNS answered outside it.
    var updateOffVPNText: StringKey {
        input.update.tunnel && !input.update.dnsThroughTunnel ? .updConfirmDNSOffVPNText : .updConfirmOffVPNText
    }

    func confirmation(for action: WindowAction) -> ConfirmationItem? {
        let cancel = ActionItem(id: "confirm.cancel", title: t(.actionCancel), action: .dismissConfirmation)
        func ask(_ title: String, _ text: String, _ confirm: String, destructive: Bool = false) -> ConfirmationItem {
            ConfirmationItem(title: title, text: text,
                             confirm: ActionItem(id: "confirm.ok", title: confirm, action: .confirm, style: destructive ? .destructive : .prominent),
                             cancel: cancel)
        }
        switch action {
        case .restartApps(let apps):
            // "The app quits…" for one, "The apps quit…" for several (r6-6 §1.11).
            return ask(t(.confirmRestartMessage, ["apps": list(apps.map(name))]),
                       Strings.count(.confirmRestartDetail_one, .confirmRestartDetail_other, apps.count, language), t(.actionRestart))
        case .setEnabled(false):
            return ask(t(.confirmOffTitle), t(.confirmOffText), t(.btnSwitchOff), destructive: true)
        case .setManualZone(let zone):
            let label = input.zones.canonicalize(zone).map { ZoneCatalog.label(for: $0, language: language) } ?? zone
            return ask(t(.confirmManualTitle, ["zone": label]), t(.confirmManualText), t(.btnSetByHand))
        case .quit:
            // Quitting turns protection off and unloads the agent for this login, so it has the
            // same clear destructive treatment as the protection switch.
            return ask(t(.wConfirmQuitTitle), quitQuestionText, t(.menuQuit), destructive: !notInstalled)
        case .checkForUpdates:
            return ask(t(.updConfirmCheckTitle), t(updateOffVPNText), t(.updConfirmContinue))
        case .installUpdate:
            return ask(t(.updConfirmInstallTitle), t(updateOffVPNText), t(.updConfirmContinue))
        case .forgetSavedWiFi:
            let count = Page.savedWiFiPicked(ui).count
            return ask(Strings.count(.wfConfirmTitle_one, .wfConfirmTitle_other, count, language), t(.wfConfirmText), t(.btnForget),
                       destructive: true)
        default:
            return nil
        }
    }
}

// MARK: - What the 0.2 service still reports

// `Service.windowInput()` (0.2's engine, which the 0.3.0 agent retires) still makes these. The
// window no longer shows them; they go with that service.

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

/// Everything about the 0.2 tool that its window showed. The 0.2 service makes one of these.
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

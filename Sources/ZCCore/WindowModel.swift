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
    /// A request that needs an administrator is out, and the helper's dialog may be showing. No
    /// second one starts before it is answered: it would be built from a protected list that the
    /// first may be about to change.
    public var awaitingAdministrator = false
    /// The request that is out is one the helper is expected to carry out without an administrator
    /// (`WindowModel.expectsNoPassword`): the window says "working", not "waiting for an administrator".
    public var awaitingWithoutPassword = false
    /// The apps ticked on the Apps page, in the order they were ticked (0.4.0).
    public var picked: [AppPick] = []
    /// The suggested apps the user unticked, by bundle identifier in lower case: a suggestion is
    /// ticked until it is unticked.
    public var unpicked: Set<String> = []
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
        let sections: [WindowSection]
        switch ui.page {
        case .overview:
            heading = page.t(.wNavOverview)
            sections = page.overview()
        case .apps:
            heading = page.t(.wNavApps)
            subheading = page.t(.appsSubFreeAdds)
            sections = page.apps()
            if page.headline == .off { banners.append(page.offBanner(id: "banner.off", key: .appsOffBanner)) }
        case .zone:
            heading = page.t(.wNavZone)
            subheading = page.t(.zoneSub3)
            sections = page.zone()
        case .check:
            heading = page.t(.wNavCheck)
            subheading = page.t(.checkSub3)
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
        return WindowContent(page: ui.page, navigation: page.navigation(), heading: heading, subheading: subheading,
                             banners: banners, sections: sections, message: message,
                             confirmation: ui.pending.flatMap { page.confirmation(for: $0) }, status: page.statusSummary())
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
        case .setManualZone, .quit: return true
        default: return false
        }
    }

    /// Whether the action asks the helper for something only an administrator may ask for. Such a
    /// control is used by a real click only: `debug press` (any program of the user can send it)
    /// refuses it, so that nothing but the user can bring up the administrator's dialog. A "yes"
    /// counts as the action it answers.
    public static func needsAdministrator(_ action: WindowAction, pending: WindowAction? = nil) -> Bool {
        switch action {
        case .setEnabled, .protect, .unprotect, .setFreezeChildren, .setManualZone, .followExit, .applyFix, .protectPicked:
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
        case .go(let page):
            let before = ui.page
            ui.page = page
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
            if !effects.isEmpty { ui.appQuery = "" }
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
            guard Page.helperFixes.contains(fix) else { return [] }
            // Every fix wanted so far stays wanted: the request names the whole set.
            let kept: Set<FixStatus> = [.applied, .pending, .cannotOnThisMac]
            let wanted = Page.helperFixes.filter { $0 == fix || input.protection.fixes[$0].map(kept.contains) == true }
            return admin(.applyFixes(wanted))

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
            if !effects.isEmpty { ui.appQuery = "" }
            return effects
        case .setNotifications(let on):
            var settings = input.automation
            settings.notifications = on
            return settings == input.automation ? [] : [.setAutomation(settings)]
        case .setAutoRestart(let on):
            var settings = input.automation
            settings.restartApps = on
            return settings == input.automation ? [] : [.setAutomation(settings)]

        case .checkExitNow:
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
            let lines = page.daemonEnvironment(EnvironmentCheck.assess(facts, target: environmentTarget(input), language: input.language))
            return [.copyTransient(page.daemonReport(EnvironmentCheck.render(lines, version: input.version, os: facts.os,
                                                                             language: input.language)))]
        case .dismissMigrationNotes:
            return [.dismissMigrationNotes]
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
            switch answer {
            case .done:
                switch request {
                case .setProtected:
                    // What was ticked is on the list now (or the list changed under it).
                    ui.picked = []
                    say(.msgProtectedChanged, .good)
                case .setEnabled(let on): say(on ? .msgProtectionOn : .msgProtectionOff, .good)
                case .manualZone(let zone): say(zone == nil ? .msgFollowing : .msgManualSet, .good)
                case .applyFixes: say(.msgFixApplied, .good)
                case .restoreAll: say(.msgDone, .good)
                }
            case .refused, .jobRestore: say(.msgRefused, .problem)
            case .notAuthorized: say(.msgNotAuthorized, .attention)
            case .unreachable: say(.msgUnreachable, .problem)
            case .text(let code, let output): show(&ui, code, output)
            }
        case .relaunch:
            // The helper takes no part in a restart: an app that did not quit (a question about
            // unsaved work, a running job) is what stopped it (field review W4).
            switch answer {
            case .done: break
            case .refused, .jobRestore: say(.msgRestartNotDone, .attention)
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
        case .runSelfTest, .checkExit, .checkAgentJob, .dismissMigrationNotes:
            switch answer {
            case .done: break
            case .refused, .jobRestore: say(.msgRefused, .problem)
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
        case .copy, .copyTransient, .openURL, .openSettings, .openApp, .pickApp, .setUpdateMode, .setAutomation, .showAbout:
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
        case .manualZone, .restoreAll:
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
    static let helperFixes: [FixID] = [.locationServicesOff, .cityKeysRemoved, .genericComputerName, .ipv6OffOnPhysical, .ipconfigVerboseOff]
    /// Every fix, in the order the overview lists them.
    static let fixOrder: [FixID] = [.locationServicesOff, .cityKeysRemoved, .genericComputerName, .ipv6OffOnPhysical, .regionFollowsExit,
                                    .ipconfigVerboseOff, .automaticZoneOff]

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

    // MARK: Overview

    func overview() -> [WindowSection] {
        // How the protection stands comes first; what changed with the move from 0.2 right after it,
        // until it has been read.
        var statusRows: [WindowRow] = [.note(status())]
        if headline == .notInstalled, let command = installCommand {
            statusRows.append(.text(TextItem(id: "overview.status.command", text: command)))
        }
        var sections = [WindowSection(id: "overview.status", rows: statusRows, hero: true)]
        if !input.migrationNotes.isEmpty { sections.append(migration()) }
        if let card = updateCard() { sections.append(card) }
        if input.protection.helperReachable && input.protection.enabled && !input.protection.reasons.isEmpty {
            sections.append(WindowSection(id: "overview.reasons", title: t(.reasonsTitle), rows: input.protection.reasons.map { group in
                .note(NoteItem(id: "overview.reasons.\(group.kind.rawValue)", tone: .attention, title: t(Page.kindKey(group.kind)),
                               text: group.reasons.map(reasonText).joined(separator: language == .zhHans ? "" : " ")))
            }))
        }
        if !input.protection.whatToDo.isEmpty {
            sections.append(WindowSection(id: "overview.todo", title: t(.todoTitle), rows: input.protection.whatToDo.map { .note(advice($0)) }))
        }
        sections.append(exit())
        sections.append(client())
        let fixes = fixLines()
        if !fixes.isEmpty { sections.append(WindowSection(id: "overview.fixes", title: t(.fixesTitle), rows: fixes)) }
        return sections
    }

    func status() -> NoteItem {
        let id = "overview.status.note"
        switch headline {
        case .connecting:
            return NoteItem(id: id, tone: .busy, title: t(.hlConnectingTitle), text: t(.hlConnectingText))
        case .off:
            return NoteItem(id: id, tone: .attention, title: t(.hlOffTitle), text: t(.hlOffTextFree),
                            actions: [ActionItem(id: "overview.status.on", title: t(.btnTurnOn), action: .setEnabled(true),
                                                 style: .prominent, enabled: canAsk)])
        case .notInstalled:
            // The command follows as a row of its own; the buttons are those of the advice below.
            // A build that has no command to show (a -dev build, or no repository) does not speak
            // of one (review WINDOW-6).
            return NoteItem(id: id, tone: .problem, title: t(.hlNotInstalledTitle),
                            text: t(installCommand == nil ? .hlNotInstalledTextNoCommand : .hlNotInstalledText))
        case .helperSilent:
            return NoteItem(id: id, tone: .problem, title: t(.hlHelperSilentTitle), text: t(.hlHelperSilentText))
        case .sessionEnding:
            return NoteItem(id: id, tone: .attention, title: t(.hlSessionEndingTitle), text: t(.hlSessionEndingText))
        case .frozenByAgent:
            return NoteItem(id: id, tone: .problem, title: t(.hlAgentTitle), text: t(.hlAgentText))
        case .nothingProtected:
            return NoteItem(id: id, tone: .attention, title: t(.hlNothingTitle), text: t(.hlNothingText),
                            actions: [ActionItem(id: "overview.status.apps", title: t(.wAddApps), action: .go(.apps), style: .prominent)])
        case .frozen:
            // Always a way out: what each reason needs is listed below; switching protection off
            // (an administrator approves it) lets the apps run whatever is wrong (field review W1).
            return NoteItem(id: id, tone: .attention, title: t(.hlFrozenTitle), text: t(.hlFrozenText),
                            actions: [ActionItem(id: "overview.status.off", title: t(.btnSwitchOffEllipsis), action: .setEnabled(false),
                                                 enabled: canAsk)])
        case .thawing:
            return NoteItem(id: id, tone: .busy, title: t(.hlThawingTitle), text: t(.hlThawingText))
        case .protected:
            return NoteItem(id: id, tone: .good, title: t(.hlProtectedTitle), text: t(.hlProtectedText))
        }
    }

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

    func advice(_ item: Advice) -> NoteItem {
        let base = "overview.todo.\(Page.adviceKey(item))"
        // A VPN with its own daemon has advice and words of its own (`WindowDaemonVPN.swift`).
        if let note = daemonAdvice(item, base: base) { return note }
        func note(_ title: StringKey, _ text: StringKey, _ actions: [ActionItem] = [], _ parameters: [String: String] = [:]) -> NoteItem {
            NoteItem(id: base, tone: .attention, title: t(title, parameters), text: t(text, parameters), actions: actions)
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
            return note(.adInstallTitle, installCommand == nil ? .adInstallTextNoCommand : .adInstallText, installActions(base))
        case .restoreAgentJob:
            // One click puts it back (0.4.2), as the user, with no Terminal; the install command
            // stays as the way round (the releases page for a build that has none to show). A copy
            // that could never put it back (not /Applications/ZoneCloak.app) is not offered the
            // button, which could only be refused: the way round is the way (review fix of 0.4.2).
            var actions: [ActionItem] = []
            if input.jobRestorable {
                actions.append(ActionItem(id: base + ".restore", title: t(.btnRestoreAgentJob), action: .restoreAgentJob, style: .prominent))
            }
            let style: ActionItem.Style = actions.isEmpty ? .prominent : .normal
            if let command = installCommand {
                actions.append(ActionItem(id: base + ".copy", title: t(.btnCopyInstallCommand), action: .copy(command), style: style))
            } else if let address = WindowModel.releasesAddress(repository: input.repository) {
                actions.append(ActionItem(id: base + ".releases", title: t(.wOpenReleases), action: .openURL(address), style: style))
            }
            let text: StringKey = input.jobRestorable ? .adJobMissingText
                : installCommand == nil ? .adJobMissingTextNoCommand : .adJobMissingTextInstall
            return note(.adJobMissingTitle, text, actions)
        case .agentJobNotRunning:
            return note(.adJobNotRunningTitle, .adJobNotRunningText, [
                loginItems, ActionItem(id: base + ".check", title: t(.btnCheckAgain), action: .checkAgentJob),
            ])
        case .exitNotTaken:
            // After another node was chosen: a client nobody can read does not tell the agent, and
            // Check Now saves waiting for the next check.
            return note(.adNotTakenTitle, .adNotTakenText,
                        inClient + [ActionItem(id: base + ".check", title: t(.btnCheckNow), action: .checkExitNow, enabled: exitCheckRuns)],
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
                        inClient + [ActionItem(id: base + ".check", title: t(.btnCheckNow), action: .checkExitNow, enabled: exitCheckRuns)],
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
            let names = list(apps.map(name))
            return note(.adRestartTitle, .adRestartText, [
                ActionItem(id: base + ".restart", title: t(.btnRestartApps), action: .restartApps(apps), style: .prominent,
                           enabled: !headline.appsStopped),
            ], ["apps": names])
        case .connectDaemonVPN, .includeInTunnel, .useDaemonVPNDNS, .enableDaemonVPNIPv6, .openDaemonVPN:
            // Worded above; this is only reached if that changes.
            return note(.adConnectTitle, .adConnectText, inClient, client)
        }
    }

    /// The buttons that install: copy the install command and open Terminal (when this build has
    /// a command to show), and the releases page.
    private func installActions(_ base: String) -> [ActionItem] {
        var actions: [ActionItem] = []
        if let command = installCommand {
            actions.append(ActionItem(id: base + ".copy", title: t(.btnCopyCommand), action: .copy(command), style: .prominent))
            // Where the command is pasted: one click instead of looking for it in Utilities.
            actions.append(ActionItem(id: base + ".terminal", title: t(.btnOpenTerminal), action: .openApp(path: WindowModel.terminalPath)))
        }
        if let address = WindowModel.releasesAddress(repository: input.repository) {
            actions.append(ActionItem(id: base + ".releases", title: t(.wOpenReleases), action: .openURL(address)))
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

    func exit() -> WindowSection {
        var rows: [WindowRow] = []
        let shown = exitShown
        // The client's word on the echo belongs to an exit that was measured. While a check runs,
        // failed, or the regions alternate, it would speak for an exit that is not the one shown,
        // and a zone set by hand was not measured at all.
        var measured = false
        let state: StringKey
        switch shown {
        case .confirmed(let zone):
            rows.append(.value(ValueItem(id: "overview.exit.zone", label: t(.exitZoneLabel), value: zoneFull(zone), zone: zone)))
            state = .exConfirmed
            measured = true
        case .manual(let zone):
            if let zone = zone {
                rows.append(.value(ValueItem(id: "overview.exit.zone", label: t(.exitZoneLabel), value: zoneFull(zone), zone: zone)))
            }
            state = .exManual
        case .checking: state = .exChecking
        case .notChecked: state = .exNotChecked
        case .failed(.unreachable): state = .exUnreachable
        case .failed(.noAgreement): state = .exNoAgreement
        case .failed(.exitMoved): state = .exMoved
        case .notAccepted: (state, measured) = (.exNotAccepted, true)
        case .direct: (state, measured) = (.exDirect, true)
        case .unstable: state = .exUnstable
        case .stoppedFollowing: state = .exStopped
        case .measuredHelperSilent: (state, measured) = (.exHelperSilent, true)
        }
        rows.append(.value(ValueItem(id: "overview.exit.state", label: t(.exitStateLabel), value: t(state))))
        if let evidence = input.exitEvidence, measured {
            let key: StringKey
            switch evidence {
            case .throughNode: key = .evThroughNode
            case .unverified: key = .evUnverified
            case .direct: key = .evDirect
            case .daemonExit: key = .dvEvDaemonExit
            }
            rows.append(.value(ValueItem(id: "overview.exit.evidence", label: t(.exitEvidenceLabel), value: t(key))))
        }
        // A check by hand while the agent may measure, and not after following stopped (that is
        // for an administrator to say). With a zone set by hand too: the apps still run only on a
        // measured exit, and a check by hand is what asks the location services again after they
        // disagreed (field review LOCK-3).
        var following = input.helper.map { $0.following != .stopped } ?? true
        if shown == .stoppedFollowing { following = false }
        rows.append(.actions(id: "overview.exit.buttons", [
            ActionItem(id: "overview.exit.check", title: t(.btnCheckNow), action: .checkExitNow, enabled: following && exitCheckRuns),
        ]))
        return WindowSection(id: "overview.exit", title: t(.exitTitle), rows: rows)
    }

    func client() -> WindowSection {
        if let daemon = daemonVPN { return daemonClientSection(daemon) }
        var rows: [WindowRow] = []
        var name = clientName
        if name == nil, let observation = input.client, case .read(_, let core, _, _) = observation.status {
            switch core {
            case .mihomo: name = "mihomo"
            case .singbox: name = "sing-box"
            case .surge: name = "Surge"
            case .otherClash: name = t(.clOtherClash)
            case .daemonVPN: name = nil
            }
        }
        rows.append(.value(ValueItem(id: "overview.client.name", label: t(.clientNameLabel), value: name ?? t(.clNone))))
        let interface: String
        switch input.client?.status {
        case nil: interface = t(.clNotRead)
        case .noInterface?: interface = t(.clNoInterface)
        case .locked?: interface = t(.clLocked)
        case .conflicting?: interface = t(.clConflicting)
        case .read(let state, _, _, _)?:
            // What the client says about its mode and TUN. Never the node: its name is the user's,
            // and often names a place.
            let mode: StringKey
            switch state.mode {
            case .global: mode = state.globalEndsDirect ? .modeGlobalDirect : .modeGlobal
            case .rule: mode = .modeRule
            case .direct: mode = .modeDirect
            case .unknown: mode = .modeUnknown
            }
            let tun: StringKey = state.tunEnabled.map { $0 ? .tunOn : .tunOff } ?? .tunUnsaid
            interface = t(.clRead, ["mode": t(mode), "tun": t(tun)])
        }
        rows.append(.value(ValueItem(id: "overview.client.interface", label: t(.clientInterfaceLabel), value: interface)))
        let fake: StringKey = input.dnsFakeIP.map { $0 ? .fakeYes : .fakeNo } ?? .fakeUnknown
        rows.append(.value(ValueItem(id: "overview.client.fakeip", label: t(.clientFakeIPLabel), value: t(fake))))
        return WindowSection(id: "overview.client", title: t(.clientTitle), rows: rows)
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
        }
    }

    /// What a fix that is asked for waits for: two of them wait for a moment of their own.
    static func fixPendingKey(_ fix: FixID) -> StringKey {
        switch fix {
        case .ipv6OffOnPhysical: return .fpIPv6
        case .regionFollowsExit: return .fpRegion
        case .locationServicesOff, .automaticZoneOff, .cityKeysRemoved, .genericComputerName, .ipconfigVerboseOff: return .fpPending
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
        return facts.uplinkHasIPv4 && !facts.globalIPv6OutsideTunnel
    }

    func fixLines() -> [WindowRow] {
        let fixes = input.fixes
        return Page.fixOrder.compactMap { fix -> WindowRow? in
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
    }

    func migration() -> WindowSection {
        var rows: [WindowRow] = input.migrationNotes.enumerated().map { index, note in
            .note(NoteItem(id: "overview.migration.\(index)", text: migrationText(note)))
        }
        rows.append(.actions(id: "overview.migration.buttons", [
            ActionItem(id: "overview.migration.dismiss", title: t(.btnGotIt), action: .dismissMigrationNotes),
        ]))
        return WindowSection(id: "overview.migration", title: t(.migTitle), rows: rows)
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

    // MARK: Apps

    func apps() -> [WindowSection] {
        // By name, numbers by their value ("App 2" before "App 10").
        let protected = input.protectedApps.sorted { a, b in
            let order = ZoneCatalog.fold(name(a.bundleID)).compare(ZoneCatalog.fold(name(b.bundleID)), options: .numeric)
            return order == .orderedSame ? a.bundleID < b.bundleID : order == .orderedAscending
        }
        var restart: Set<String> = []
        for case .restartApps(let apps) in input.protection.whatToDo { restart.formUnion(apps.map { $0.lowercased() }) }
        let stopped = headline.appsStopped
        var rows: [WindowRow] = []
        if notInstalled {
            rows.append(.note(notInstalledNote(id: "apps.unavailable")))
        } else if input.helper == nil {
            rows.append(.note(NoteItem(id: "apps.unavailable", tone: .attention, text: t(.appsNotYet))))
        } else if !input.helperAnswers {
            rows.append(.note(NoteItem(id: "apps.unavailable", tone: .attention, text: t(.appsUnavailable))))
        }
        if let note = daemonAppsUnverified(id: "apps.split") { rows.append(.note(note)) }
        for app in protected {
            let base = "apps.protected.\(app.bundleID)"
            let restarting = restart.contains(app.bundleID.lowercased())
            var actions: [ActionItem] = []
            if restarting {
                // A stopped app cannot answer a request to quit.
                actions.append(ActionItem(id: base + ".restart", title: t(.btnRestartApps), action: .restartApps([app.bundleID]), style: .prominent,
                                          enabled: !stopped))
            }
            actions.append(ActionItem(id: base + ".remove", title: t(.btnRemoveApp), action: .unprotect(app.bundleID), enabled: canAsk))
            let children = ToggleItem(id: base + ".children", title: t(.appsFreezeChildren), detail: t(.appsFreezeChildrenDetail),
                                      isOn: app.includeForeignChildren, enabled: canAsk,
                                      turnOn: .setFreezeChildren(app.bundleID, true), turnOff: .setFreezeChildren(app.bundleID, false))
            // Excluded from the VPN's tunnel (split tunnelling) goes before "restart it".
            let excluded = daemonAppStatus(app.bundleID)
            rows.append(.app(AppItem(id: base, bundleID: app.bundleID, name: name(app.bundleID), path: app.bundlePath,
                                     status: excluded ?? (restarting ? t(.appsRestartStatus) : ""),
                                     tone: excluded != nil || restarting ? .attention : .neutral,
                                     toggles: [children], actions: actions)))
        }
        if protected.isEmpty && input.helper != nil && !notInstalled {
            rows.append(.note(NoteItem(id: "apps.none", text: t(.appsNone3))))
        }

        let full = protected.count >= HelperChannel.maxProtectedApps
        let canAdd = canAsk && !full
        let listed = Set(protected.map(\.bundleID))
        let offered = AppCatalog.catalogue(input.installed, rules: listed).filter { app in
            guard let bundleID = app.bundleID else { return false }
            return !listed.contains { $0.lowercased() == bundleID.lowercased() }
                && WindowModel.protectable(bundleID: bundleID, path: app.path, userHome: input.userHome)
        }
        // Several at once (0.4.0): every app offered has a tick, and one button sends all that are
        // ticked in one request. While nothing is protected yet the browsers, chat and AI apps
        // installed here are listed first, ticked already.
        let selection = WindowModel.selection(input, ui: ui)
        let ticked = Set(selection.map { $0.bundleID.lowercased() })
        let room = protected.count + selection.count <= HelperChannel.maxProtectedApps
        func tick(_ base: String, _ bundleID: BundleID, _ path: String) -> ToggleItem {
            ToggleItem(id: base + ".pick", title: t(.appsPickToggle), isOn: ticked.contains(bundleID.lowercased()), enabled: canAdd,
                       turnOn: .pick(bundleID, path: path, true), turnOff: .pick(bundleID, path: path, false))
        }
        let suggestions = WindowModel.suggestions(input)
        let suggestedIDs = Set(suggestions.compactMap { $0.bundleID?.lowercased() })
        var suggest: [WindowRow] = []
        if !suggestions.isEmpty {
            suggest.append(.note(NoteItem(id: "apps.suggest.about", text: t(.appsSuggestAbout))))
            for app in suggestions {
                guard let bundleID = app.bundleID else { continue }
                let kind: StringKey
                switch AppCatalog.suggestedKind(bundleID) {
                case .browser?: kind = .appsSuggestBrowser
                case .chat?: kind = .appsSuggestChat
                case .assistant?, nil: kind = .appsSuggestAssistant
                }
                let base = "apps.suggest.\(bundleID)"
                suggest.append(.app(AppItem(id: base, bundleID: bundleID, name: app.name, path: app.path, status: t(kind), tone: .neutral,
                                            toggles: [tick(base, bundleID, app.path)])))
            }
            if !room {
                suggest.append(.note(NoteItem(id: "apps.suggest.full", tone: .attention,
                                              text: t(.appsPickTooMany, ["count": String(HelperChannel.maxProtectedApps)]))))
            }
            suggest.append(.actions(id: "apps.suggest.buttons", [
                ActionItem(id: "apps.suggest.protect", title: t(.btnProtectPicked, ["count": String(selection.count)]), action: .protectPicked,
                           style: .prominent, enabled: canAdd && !selection.isEmpty && room),
            ]))
        }

        // What is ticked stays in sight, whatever is typed; a suggestion is shown above only.
        let others = offered.filter { !suggestedIDs.contains($0.bundleID?.lowercased() ?? "") }
        let matching = AppCatalog.filter(others, query: ui.appQuery)
        let pickedFirst = others.filter { ticked.contains($0.bundleID?.lowercased() ?? "") }
        let unticked = matching.filter { !ticked.contains($0.bundleID?.lowercased() ?? "") }
        var add: [WindowRow] = [.search(SearchItem(id: "apps.search", field: .app, placeholder: t(.wAppSearch), text: ui.appQuery))]
        if full {
            add.append(.note(NoteItem(id: "apps.full", tone: .attention, text: t(.appsFull, ["count": String(HelperChannel.maxProtectedApps)]))))
        }
        for app in pickedFirst + unticked.prefix(WindowModel.candidateLimit) {
            guard let bundleID = app.bundleID else { continue }
            let base = "apps.add.\(bundleID)"
            add.append(.app(AppItem(id: base, bundleID: bundleID, name: app.name, path: app.path,
                                    status: app.isRunning ? t(.wRunning) : "", tone: .neutral, toggles: [tick(base, bundleID, app.path)],
                                    actions: [ActionItem(id: base + ".add", title: t(.btnAddOne),
                                                         action: .protect(bundleID, path: app.path), enabled: canAdd)])))
        }
        if matching.isEmpty, !ui.appQuery.trimmingCharacters(in: .whitespaces).isEmpty {
            add.append(.note(NoteItem(id: "apps.add.none", text: t(.wNoAppMatch))))
        } else if unticked.count > WindowModel.candidateLimit {
            add.append(.note(NoteItem(id: "apps.add.more", text: t(.wMoreApps, ["count": String(unticked.count - WindowModel.candidateLimit)]))))
        }
        var buttons: [ActionItem] = []
        // With suggestions showing, their button sends everything that is ticked.
        if suggestions.isEmpty, !selection.isEmpty {
            if !room {
                add.append(.note(NoteItem(id: "apps.add.toomany", tone: .attention,
                                          text: t(.appsPickTooMany, ["count": String(HelperChannel.maxProtectedApps)]))))
            }
            buttons.append(ActionItem(id: "apps.add.picked", title: t(.btnAddPicked, ["count": String(selection.count)]), action: .protectPicked,
                                      style: .prominent, enabled: canAdd && room))
        }
        buttons.append(ActionItem(id: "apps.other", title: t(.wOtherApp), action: .pickOtherApp, enabled: canAdd))
        add.append(.actions(id: "apps.add.buttons", buttons))
        var sections = [
            // Each switch says what it means right below it; what turning one off takes, once.
            // Switching one on needs no administrator, switching it off does (`mergeProtected`:
            // `.relaxed` is a weakening).
            WindowSection(id: "apps.protected", title: t(.appsProtectedTitle), rows: rows,
                          footnote: protected.isEmpty ? nil : t(.appsSwitchOffNeedsAdmin)),
        ]
        if !suggest.isEmpty { sections.append(WindowSection(id: "apps.suggest", title: t(.appsSuggestTitle), rows: suggest)) }
        sections.append(WindowSection(id: "apps.add", title: t(.wAddSection), rows: add, footnote: t(.appsFootnote3)))
        return sections
    }

    // MARK: Zone

    func zone() -> [WindowSection] {
        let helper = input.helper
        let accepted = helper?.acceptedZone
        var current: [WindowRow] = []
        if notInstalled {
            current.append(.note(notInstalledNote(id: "zone.unavailable")))
        } else if helper == nil {
            current.append(.note(NoteItem(id: "zone.unavailable", tone: .attention, text: t(.zoneUnknown))))
        } else if !input.helperAnswers {
            current.append(.note(NoteItem(id: "zone.unavailable", tone: .attention, text: t(.zoneUnavailable))))
        }
        if let helper = helper {
            current.append(.value(ValueItem(id: "zone.accepted", label: t(.zoneAcceptedLabel),
                                            value: accepted.map(zoneFull) ?? t(.zoneNoneYet), zone: accepted)))
            let how: StringKey
            switch helper.following {
            case .following: how = .zoneFollowing
            case .stopped: how = .zoneStopped
            case .manual: how = .zoneManual
            }
            current.append(.value(ValueItem(id: "zone.how", label: t(.zoneHowLabel), value: t(how))))
            // Since 0.4.0 the helper follows again by itself; the button is the quick way.
            if helper.following == .stopped { current.append(.note(NoteItem(id: "zone.resumes", text: t(.zoneResumesBySelf)))) }
            if helper.following != .following {
                current.append(.actions(id: "zone.current.buttons", [
                    ActionItem(id: "zone.follow", title: t(.btnFollowAgain), action: .followExit, style: .prominent, enabled: canAsk),
                ]))
            }
        }
        var sections = [WindowSection(id: "zone.current", title: t(.wCurrent), rows: current)]

        let manual = helper?.following == .manual ? accepted : nil
        func item(_ zone: ZoneID, _ label: String) -> WindowRow {
            let selected = manual.map { ZoneCatalog.equivalent($0, zone) } ?? false
            return .zone(ZoneItem(id: "zone.pick.\(WindowModel.zoneKey(zone))", title: label, detail: zoneLine(zone),
                                  selected: selected, enabled: canAsk, action: .setManualZone(zone), zone: zone))
        }
        var rows: [WindowRow] = [
            .note(NoteItem(id: "zone.manual.about", text: t(.zoneManualAbout))),
            .search(SearchItem(id: "zone.search", field: .zone, placeholder: t(.wZoneSearch), text: ui.zoneQuery)),
        ]
        let query = ui.zoneQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            rows.append(contentsOf: input.zones.common.map { item($0, ZoneCatalog.label(for: $0, language: language)) })
        } else {
            var matches = input.zones.search(query, limit: WindowModel.zoneLimit)
            // A zone typed out in full is a hit, whatever the place table knows.
            if matches.isEmpty, let exact = input.zones.canonicalize(query) {
                matches = [ZoneMatch(zone: exact, label: ZoneCatalog.label(for: exact, language: language))]
            }
            if matches.isEmpty {
                rows.append(.note(NoteItem(id: "zone.none", text: t(.wNoZoneMatch, ["query": query]))))
            }
            rows.append(contentsOf: matches.map { item($0.zone, $0.label) })
        }
        sections.append(WindowSection(id: "zone.manual", title: t(.zoneManualTitle), rows: rows))
        return sections
    }

    // MARK: Check

    func check() -> [WindowSection] {
        // The environment check needs no helper. A copy that is not installed has no helper to
        // test, and changed nothing on this Mac that could not be hidden.
        if notInstalled {
            return environmentSections() + [WindowSection(id: "check.selftest", title: t(.stTitle),
                                                          rows: [.note(notInstalledNote(id: "check.selftest.unavailable"))])]
        }
        return environmentSections() + [selfTest()] + [daemonDiagnosticsSection()].compactMap { $0 } + [cannotHide()]
    }

    /// The environment check (0.2.1): conclusions only, worked out here from the facts in memory,
    /// against the zone the helper set, so that they come in the window's language.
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
            let lines = daemonEnvironment(EnvironmentCheck.assess(facts, target: WindowModel.environmentTarget(input), language: language))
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

    static func selfTestKeys(_ check: SelfTestCheck) -> (title: StringKey, detail: StringKey) {
        switch check {
        case .systemIntegrity: return (.stSIP, .sdSIP)
        case .zoneList: return (.stZoneList, .sdZoneList)
        case .resolver: return (.stResolver, .sdResolver)
        case .preboot: return (.stPreboot, .sdPreboot)
        case .locationServices: return (.stLocation, .sdLocation)
        case .automaticZone: return (.stAutoZone, .sdAutoZone)
        case .agentSigning: return (.stSigning, .sdSigning)
        }
    }

    func selfTest() -> WindowSection {
        let running = input.selfTest == .running
        var rows: [WindowRow] = [
            .note(NoteItem(id: "check.selftest.about", text: t(.stAbout))),
            .actions(id: "check.selftest.buttons", [ActionItem(id: "check.run", title: t(.stRun), action: .runSelfTest, style: .prominent,
                                                               enabled: !running && input.helperAnswers)]),
        ]
        if running { rows.append(.progress(id: "check.selftest.progress", text: t(.stRunning))) }
        switch input.selfTest {
        case .never, .running:
            break
        case .failed:
            rows.append(.note(NoteItem(id: "check.selftest.summary", tone: .problem, text: t(.stFailed))))
        case .finished(let report):
            let toLook = report.results.values.filter { $0 != .pass }.count
            rows.append(.note(NoteItem(id: "check.selftest.summary", tone: report.passed ? .good : .attention,
                                       text: report.passed ? t(.stPassed) : t(.stFound, ["count": String(toLook)]))))
            for check in SelfTestCheck.allCases {
                guard let verdict = report.results[check] else { continue }
                let keys = Page.selfTestKeys(check)
                let mark: CheckLine.Mark
                let word: StringKey
                switch verdict {
                case .pass: (mark, word) = (.pass, .svPass)
                case .attention: (mark, word) = (.attention, .svAttention)
                case .fail: (mark, word) = (.fail, .svFail)
                case .unknown: (mark, word) = (.unknown, .svUnknown)
                }
                rows.append(.check(CheckLine(id: "check.selftest.\(check.rawValue)", mark: mark, markText: t(word), text: t(keys.title),
                                             detail: verdict == .pass ? nil : t(keys.detail))))
            }
        }
        return WindowSection(id: "check.selftest", title: t(.stTitle), rows: rows)
    }

    static func cannotHideKey(_ item: CannotHide) -> StringKey {
        switch item {
        case .helperVisible: return .chHelperVisible
        case .linkChangeTime: return .chLinkChangeTime
        case .prebootStale: return .chPrebootStale
        case .unifiedLogOffsets: return .chUnifiedLog
        case .cityKeysReturned: return .chCityKeysReturned
        case .locationServicesStillOn: return .chLocationStillOn
        case .webContentNotFrozen: return .chWebContent
        }
    }

    func cannotHide() -> WindowSection {
        var rows: [WindowRow] = [.note(NoteItem(id: "check.cannothide.about", text: t(.chAbout)))]
        for item in input.protection.cannotHide {
            let id = "check.cannothide.\(item.rawValue)"
            var action: ActionItem?
            if item == .locationServicesStillOn {
                action = ActionItem(id: id + ".settings", title: t(.btnOpenLocation), action: .openSettings(.locationServices))
            }
            rows.append(.check(CheckLine(id: id, mark: .info, markText: t(.chWord), text: t(Page.cannotHideKey(item)), action: action)))
        }
        return WindowSection(id: "check.cannothide", title: t(.chTitle), rows: rows)
    }

    // MARK: Settings

    func settings() -> [WindowSection] {
        var about: [WindowRow] = [
            .value(ValueItem(id: "settings.version", label: t(.wVersion), value: input.version)),
        ]
        // "About ZoneCloak…" (0.4.2) beside the version, and the releases page. No way to the
        // downloads while an update was refused as not the published build (`updateSection`).
        var aboutButtons = [ActionItem(id: "settings.about.show", title: t(.abMenuItem), action: .showAbout)]
        if !updateRefusedOnProvenance, let address = WindowModel.releasesAddress(repository: input.repository) {
            aboutButtons.append(ActionItem(id: "settings.releases", title: t(.wOpenReleases), action: .openURL(address)))
        }
        about.append(.actions(id: "settings.about.buttons", aboutButtons))
        let quit: WindowRow = .actions(id: "settings.quit.buttons", [ActionItem(id: "settings.quit", title: t(.wQuitButton), action: .quit)])
        // Not installed: no switch (there is no protection it could show as on), no region that
        // follows the exit (the agent makes none of its fixes), nothing to uninstall, and no word
        // on the system starting ZoneCloak again (no launchd job does).
        if notInstalled {
            return [
                WindowSection(id: "settings.protection", title: t(.protectionTitle), rows: [.note(notInstalledNote(id: "settings.unavailable"))]),
                WindowSection(id: "settings.about", title: t(.wAbout), rows: about),
                WindowSection(id: "settings.quit", rows: [quit]),
            ]
        }

        var protection: [WindowRow] = []
        if !input.helperAnswers {
            protection.append(.note(NoteItem(id: "settings.unavailable", tone: .attention,
                                             text: t(input.helper == nil ? .settingsNotYet : .settingsUnavailable))))
        }
        let on = input.protection.enabled
        protection.append(.toggle(ToggleItem(id: "settings.enabled", title: t(.protectionToggle),
                                             detail: t(on ? .protectionOnDetail : .protectionOffDetailFree), isOn: on, enabled: canAsk,
                                             turnOn: .setEnabled(true), turnOff: .setEnabled(false))))

        // What the agent does by itself: its own switches, no administrator.
        let settings = input.automation
        let automation: [WindowRow] = [
            .toggle(ToggleItem(id: "settings.notify", title: t(.autoNotifyToggle),
                               detail: t(settings.notifications ? .autoNotifyOnDetail : .autoNotifyOffDetail), isOn: settings.notifications,
                               turnOn: .setNotifications(true), turnOff: .setNotifications(false))),
            .toggle(ToggleItem(id: "settings.autorestart", title: t(.autoRestartToggle),
                               detail: t(settings.restartApps ? .autoRestartOnDetail : .autoRestartOffDetail), isOn: settings.restartApps,
                               turnOn: .setAutoRestart(true), turnOff: .setAutoRestart(false))),
        ]

        var region: [WindowRow] = [.note(NoteItem(id: "settings.region.about", text: t(.regionNote)))]
        if let status = input.fixes[.regionFollowsExit] {
            region.append(.value(ValueItem(id: "settings.region.now", label: t(.regionNowLabel), value: t(Page.fixStatusKey(status)))))
        }

        var uninstall: [WindowRow] = []
        if let command = WindowModel.uninstallCommand(repository: input.repository, version: input.version) {
            uninstall.append(.note(NoteItem(id: "settings.uninstall.about", text: t(.uninstallText))))
            uninstall.append(.text(TextItem(id: "settings.uninstall.command", text: command)))
            uninstall.append(.actions(id: "settings.uninstall.buttons", [
                ActionItem(id: "settings.uninstall.copy", title: t(.btnCopyCommand), action: .copy(command)),
            ]))
        } else {
            uninstall.append(.note(NoteItem(id: "settings.uninstall.about", text: t(.uninstallElsewhere))))
        }

        return [
            WindowSection(id: "settings.protection", title: t(.protectionTitle), rows: protection),
            WindowSection(id: "settings.automation", title: t(.autoTitle), rows: automation),
            WindowSection(id: "settings.region", title: t(.regionTitle), rows: region),
            updateSection(),
            WindowSection(id: "settings.about", title: t(.wAbout), rows: about),
            WindowSection(id: "settings.uninstall", title: t(.uninstallTitle), rows: uninstall),
            WindowSection(id: "settings.quit", rows: [.note(NoteItem(id: "settings.quit.about", text: t(.quitAbout))), quit]),
        ]
    }

    // MARK: Questions

    /// What is said before the agent quits. Installed, the system starts it again within
    /// seconds and only the switch stops the protection. A copy that is not installed has no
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
            return ask(t(.confirmRestartMessage, ["apps": list(apps.map(name))]), t(.confirmRestartDetail3), t(.actionRestart))
        case .setEnabled(false):
            return ask(t(.confirmOffTitle), t(.confirmOffText), t(.btnSwitchOff), destructive: true)
        case .setManualZone(let zone):
            let label = input.zones.canonicalize(zone).map { ZoneCatalog.label(for: $0, language: language) } ?? zone
            return ask(t(.confirmManualTitle, ["zone": label]), t(.confirmManualText), t(.btnSetByHand))
        case .quit:
            return ask(t(.wConfirmQuitTitle), quitQuestionText, t(.menuQuit), destructive: true)
        case .checkForUpdates:
            return ask(t(.updConfirmCheckTitle), t(updateOffVPNText), t(.updConfirmContinue))
        case .installUpdate:
            return ask(t(.updConfirmInstallTitle), t(updateOffVPNText), t(.updConfirmContinue))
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

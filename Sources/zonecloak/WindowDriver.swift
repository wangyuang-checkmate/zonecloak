import AppKit
import ServiceManagement
import UniformTypeIdentifiers
import ZCCore
import ZCMac

/// Keeps the window showing what is true and carries out what is clicked in it.
///
/// All deciding is done in ZCCore: `WindowModel.build` says what a page shows, `WindowModel.reduce`
/// what a click does. This class holds what the user is doing in the window (page, search text,
/// an open question, a request that waits for an administrator), asks the app for the agent's
/// state whenever that may have changed, does the few things a click can ask for outside the agent
/// (copy, open a link, a pane of System Settings or the VPN client, let the user pick an app), and
/// hands everything else to the agent.
///
/// What the app gives it: `state`, the agent's state as `WindowInput03` (the window adds the apps
/// it found on this Mac and where the build came from when the app leaves them out), and
/// `perform`, which carries out an effect that is the agent's (`.adminRequest`, `.runSelfTest`,
/// `.checkExit`, `.relaunch`, `.dismissMigrationNotes`, `.service`, and since 0.4.0 `.setAutomation`,
/// `.setUpdateMode`, `.update`, `.connectClient`, since 0.4.1 `.checkAgentJob`, since 0.4.2 `.restoreAgentJob`, since 0.4.4
/// `.setAppearance`) and answers it exactly once.
@MainActor
final class WindowDriver {
    /// The agent's state, as the window shows it.
    typealias State = @MainActor () -> WindowInput03
    /// Carries out what a click asks of the agent and answers once, on the main thread.
    typealias Perform = @MainActor (WindowEffect, @escaping @MainActor (WindowAnswer) -> Void) -> Void

    let model: WindowViewModel
    private let state: State
    private let perform: Perform
    private var ui = WindowUIState()
    private var candidates: [AppCandidate] = []
    private var scannedAt: Date?
    private var scanning = false
    /// A made-up state shown in place of the real one (for pictures of the window); nothing
    /// clicked in it reaches the agent.
    private var sample: WindowSamples.Sample?
    private var sampleName = ""
    /// The language a test asked for; `nil` for the agent's own.
    private var language: Language?
    /// The window, for the panel that picks an app.
    var window: () -> NSWindow? = { nil }
    /// "About ZoneCloak…" on the Settings page (0.4.2).
    var onShowAbout: (() -> Void)?

    init(state: @escaping State, perform: @escaping Perform) {
        self.state = state
        self.perform = perform
        model = WindowViewModel(content: WindowDriver.empty)
        model.onAction = { [weak self] action in self?.clicked(action) }
        refresh()
    }

    private static let empty = WindowContent(page: .overview, navigation: [], heading: "", sections: [])

    /// Where the build came from ("owner/name"): for the releases page and the uninstall command.
    private static var repository: String? {
        Bundle.main.object(forInfoDictionaryKey: "ZCRepository") as? String
    }

    private var input: WindowInput03 {
        var made = sample?.input ?? state()
        if sample == nil {
            // What only the window knows, where the app left it out.
            if made.installed.isEmpty { made.installed = candidates }
            if made.repository == nil { made.repository = WindowDriver.repository }
        }
        if let language = language { made.language = language }
        return made
    }

    private func build(_ input: WindowInput03) -> WindowContent {
        var made = WindowModel.build(input, ui: ui)
        // Said in the window's title: nobody who sees a made-up state takes it for the agent's.
        if sample != nil { made.windowTitle = WindowSamples.title(sampleName) }
        return made
    }

    private func build() -> WindowContent { build(input) }

    /// Shows what is true now. Cheap when nothing changed: the views are only told of a difference.
    /// The window's title is the page's name since 0.4.3, which the views set (`navigationTitle`).
    func refresh() {
        let shown = input
        model.show(build(shown), language: shown.language)
    }

    /// The window is about to be looked at: what it shows may be stale.
    func prepareToShow() {
        // The list of installed apps changes rarely, and reading it means reading every bundle:
        // not on the thread the window is drawn on.
        if sample == nil, !scanning, scannedAt.map({ Date().timeIntervalSince($0) > 20 }) ?? true {
            scanning = true
            let running = InstalledApps.running()
            let finish: @MainActor @Sendable ([AppCandidate]) -> Void = { [weak self] found in
                guard let self = self else { return }
                self.candidates = found
                self.scannedAt = Date()
                self.scanning = false
                self.refresh()
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let found = InstalledApps.scan(running: running)
                DispatchQueue.main.async { MainActor.assumeIsolated { finish(found) } }
            }
        }
        refresh()
    }

    /// Applies what a request to show the window asks for: a page, and for the tests a made-up
    /// state and a language.
    func apply(_ request: WindowRequest) {
        if request.wantsFacts {
            // A test names the made-up state it wants to see, or none for the real one. Going
            // into such a state or out of it starts from that state's own page; a look at the
            // real window leaves it as it is (a question may be open in it).
            let made = request.sample.flatMap { WindowSamples.sample($0) }
            if made != nil || sample != nil {
                sample = made
                sampleName = made == nil ? "" : (request.sample ?? "")
                ui = made?.ui ?? WindowUIState()
            }
            language = request.language
        } else if sample != nil || language != nil {
            // Asked for by a person: the real state, in the agent's language.
            sample = nil
            sampleName = ""
            ui = WindowUIState()
            language = nil
        }
        if let page = request.page { ui.page = page }
        prepareToShow()
        // Shown on a page without a click: what opening that page does by itself (the Check page
        // runs the self-test and the environment check when their results are stale). Never for
        // a made-up state, which has no agent behind it.
        if sample == nil {
            for effect in WindowModel.pageOpened(ui.page, input: input) { carryOut(effect) }
        }
    }

    /// The text of a page: the one that is showing, or the one a test names.
    func text(_ request: WindowRequest) -> String {
        let shown = (ui: ui, sample: sample, name: sampleName, language: language)
        defer { (ui, sample, sampleName, language) = (shown.ui, shown.sample, shown.name, shown.language) }
        if let name = request.sample, let made = WindowSamples.sample(name) {
            sample = made
            sampleName = name
            ui = made.ui
        }
        if let page = request.page { ui.page = page }
        if let wanted = request.language { language = wanted }
        return build().render().joined(separator: "\n")
    }

    /// Does what a click on the control does. `nil` when it did, otherwise why not.
    func press(_ id: String) -> String? {
        guard let control = model.content.control(id) else { return "no control '\(id)' in the window" }
        guard control.enabled else { return "control '\(id)' is disabled" }
        // Any program of the user can send `debug press`: what needs an administrator is started
        // by a real click only, so that nothing but the user brings up the administrator's dialog.
        guard !WindowModel.needsAdministrator(control.action, pending: ui.pending) else {
            return "control '\(id)' needs an administrator: only a click in the window can use it"
        }
        // The same for what runs the VPN's own tool, and for the "yes" to an update that would go
        // out without the VPN (`WindowModel.needsRealClick`).
        guard !WindowModel.needsRealClick(control.action, pending: ui.pending) else {
            return "control '\(id)' needs a real click: only a click in the window can use it"
        }
        clicked(control.action)
        return nil
    }

    /// Clicks made on the window's behalf, as if in it: the About window's "Check for Updates"
    /// (`AboutContent.windowActions(for:)`), with the question it asks outside the VPN.
    func click(_ actions: [WindowAction]) {
        for action in actions { clicked(action) }
    }

    /// Whether a question is open in the window. A choice in a menu leaves it alone (0.4.3): the
    /// question is a system alert, which does not take a new title or button once it is up, while
    /// its "yes" carries out whatever is pending at the moment it is clicked. Swapping one question
    /// for another under it would make "Turn Off" quit the app.
    var hasOpenQuestion: Bool { ui.pending != nil }

    /// The window has gone from the screen: a question nobody answered and an old answer are not
    /// kept for the next time it is opened, and neither is a made-up state.
    func windowClosed() {
        if sample != nil || language != nil {
            sample = nil
            sampleName = ""
            ui = WindowUIState()
            language = nil
        } else {
            WindowModel.closed(&ui)
        }
        refresh()
    }

    // MARK: Clicks

    private func clicked(_ action: WindowAction) {
        let effects = WindowModel.reduce(&ui, action, input: input)
        refresh()
        for effect in effects { carryOut(effect) }
    }

    private func carryOut(_ effect: WindowEffect) {
        switch effect {
        case .copy(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case .copyTransient(let text):
            Clipboard.putForAMoment(text)
        case .openURL(let address):
            // Only what the build itself names is ever opened, and only as a web address.
            guard let url = URL(string: address), url.scheme == "https" else { return }
            NSWorkspace.shared.open(url)
        case .openSettings(let pane):
            open(pane)
        case .openApp(let path):
            // An app the window found on this Mac (the VPN client): a bundle that is there.
            var directory: ObjCBool = false
            guard path.hasSuffix(".app"), FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue else {
                return
            }
            NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
        case .pickApp:
            pickApp()
        case .showAbout:
            onShowAbout?()
        case .adminRequest, .runSelfTest, .checkExit, .checkAgentJob, .restoreAgentJob, .relaunch, .dismissMigrationNotes, .service, .setAutomation,
             .setAppearance, .setUpdateMode, .update, .connectClient, .declineNewFixes, .listSavedWiFi:
            guard sample == nil else {
                // A made-up state has no agent behind it.
                ui.awaitingAdministrator = false
                ui.message = WindowUIState.Message(text: "sample: \(effect)", tone: .neutral)
                refresh()
                return
            }
            let shownIn = input.language
            // Whether the window shows an install command, which a failed restore points to (0.4.2).
            let withCommand = WindowModel.installCommand(repository: input.repository, version: input.version) != nil
            perform(effect) { [weak self] answer in
                guard let self = self else { return }
                WindowModel.received(&self.ui, answer, for: effect, language: shownIn, installCommand: withCommand)
                self.refresh()
            }
            refresh()
        }
    }

    /// The one-click ways into System Settings. Login Items through the system's own call; Location
    /// Services, which has none, by its address.
    private func open(_ pane: SettingsPane) {
        switch pane {
        case .loginItems:
            SMAppService.openSystemSettingsLoginItems()
        case .locationServices:
            guard let address = pane.address, let url = URL(string: address) else { return }
            NSWorkspace.shared.open(url)
        }
    }

    private func pickApp() {
        guard let window = window() else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        // Over the Add Apps sheet when it is up: a second sheet on the window would only be
        // queued until the first one closes.
        panel.beginSheetModal(for: window.attachedSheet ?? window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self = self, response == .OK, let path = panel.url?.path else { return }
                guard let app = InstalledApps.candidate(at: path), let bundleID = app.bundleID else {
                    // What has no usable identifier cannot be protected.
                    let name = panel.url?.deletingPathExtension().lastPathComponent ?? path
                    self.ui.message = WindowUIState.Message(text: Strings.text(.appsCannotProtect, self.input.language, ["app": name]),
                                                            tone: .problem)
                    self.refresh()
                    return
                }
                // Whether the helper would take it is the model's question, as for a listed app.
                self.clicked(.protect(bundleID, path: path))
            }
        }
    }
}

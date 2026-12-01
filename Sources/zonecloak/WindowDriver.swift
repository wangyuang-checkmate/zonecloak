import AppKit
import UniformTypeIdentifiers
import ZCCore
import ZCMac

/// Keeps the window showing what is true and carries out what is clicked in it.
///
/// All deciding is done in ZCCore: `WindowModel.build` says what a page shows, `WindowModel.reduce`
/// what a click does. This class holds what the user is doing in the window (page, search text,
/// an open question), asks the service for the state of the tool whenever that may have changed,
/// and does the few things a click can ask for outside the service: copy, open a link, open
/// System Settings, let the user pick an app.
@MainActor
final class WindowDriver {
    let model: WindowViewModel
    private let service: Service
    private let zones: ZoneCatalog
    private var ui = WindowUIState()
    private var candidates: [AppCandidate] = []
    private var scannedAt: Date?
    private var scanning = false
    /// A made-up state shown in place of the real one (for pictures of the window); nothing
    /// clicked in it reaches the service.
    private var sample: WindowSamples.Sample?
    private var sampleName = ""
    /// The language shown; the tests may ask for the other one.
    private var language: Language
    /// The window, for the panel that picks an app.
    var window: () -> NSWindow? = { nil }

    init(service: Service, zones: ZoneCatalog) {
        self.service = service
        self.zones = zones
        language = service.language
        model = WindowViewModel(content: WindowDriver.empty)
        model.onAction = { [weak self] action in self?.clicked(action) }
        refresh()
    }

    private static let empty = WindowContent(page: .overview, navigation: [], heading: "", sections: [])

    private static var installedInApplications: Bool {
        let path = Bundle.main.bundlePath
        return path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

    /// Where new versions are published: the build says which repository it came from.
    private static var releasesURL: String? {
        WindowModel.releasesAddress(repository: Bundle.main.object(forInfoDictionaryKey: "ZCRepository") as? String)
    }

    private var input: WindowInput {
        if let sample = sample { return sample.input }
        return service.windowInput(installedInApplications: WindowDriver.installedInApplications, releasesURL: WindowDriver.releasesURL)
    }

    private func build() -> WindowContent {
        if let sample = sample {
            var made = WindowModel.build(sample.input, candidates: sample.candidates, zones: WindowSamples.zones, ui: ui, language: language)
            // Said in the title bar: nobody who sees this window takes it for the state of the tool.
            made.windowTitle = WindowSamples.title(sampleName)
            return made
        }
        return WindowModel.build(input, candidates: candidates, zones: zones, ui: ui, language: language)
    }

    /// Shows what is true now. Cheap when nothing changed: the views are only told of a difference.
    func refresh() {
        let content = build()
        model.show(content)
        if let window = window(), window.title != content.windowTitle { window.title = content.windowTitle }
    }

    /// The window is about to be looked at: what it shows may be stale.
    func prepareToShow() {
        if sample == nil {
            service.driver.refresh()
            // The list of installed apps changes rarely, and reading it means reading every
            // bundle: not on the thread the window is drawn on.
            if !scanning, scannedAt.map({ Date().timeIntervalSince($0) > 20 }) ?? true {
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
            language = request.language ?? service.language
        } else if sample != nil {
            // Asked for by a person: the real state, whatever a test showed before.
            sample = nil
            sampleName = ""
            ui = WindowUIState()
            language = service.language
        }
        if let page = request.page {
            ui.page = page
            if page != .zone { ui.fixedZoneFor = nil }
        }
        prepareToShow()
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
        clicked(control.action)
        return nil
    }

    /// The app's own "Quit" menu item: the same question the button in the window asks.
    func askToQuit() {
        // A question that is still open gives way: the newest wish is the one that is asked about.
        clicked(.dismissConfirmation)
        clicked(.quit)
    }

    /// The window has gone from the screen: a question nobody answered, the choice of a zone
    /// for one app and an old answer are not kept for the next time it is opened, and neither
    /// is a made-up state.
    func windowClosed() {
        if sample != nil {
            sample = nil
            sampleName = ""
            ui = WindowUIState()
            language = service.language
        } else {
            WindowModel.closed(&ui)
        }
        refresh()
    }

    // MARK: Clicks

    private func clicked(_ action: WindowAction) {
        let effects = WindowModel.reduce(&ui, action, input: input, language: language)
        refresh()
        for effect in effects { carryOut(effect) }
    }

    private func carryOut(_ effect: WindowEffect) {
        switch effect {
        case .service(let command):
            guard sample == nil else {
                // A made-up state has no tool behind it.
                ui.message = WindowUIState.Message(text: "sample: \(command)", tone: .neutral)
                refresh()
                return
            }
            service.perform(command) { [weak self] code, output in
                MainActor.assumeIsolated {
                    guard let self = self else { return }
                    WindowModel.received(&self.ui, exitCode: code, output: output, for: command)
                    self.refresh()
                }
            }
            refresh()
        case .copy(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case .copyTransient(let text):
            Clipboard.putForAMoment(text)
        case .openLoginItemsSettings:
            LoginItem.openSettings()
        case .openURL(let address):
            // Only what the build itself names is ever opened, and only as a web address.
            guard let url = URL(string: address), url.scheme == "https" else { return }
            NSWorkspace.shared.open(url)
        case .pickApp:
            pickApp()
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
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self = self, response == .OK, let path = panel.url?.path else { return }
                guard let app = InstalledApps.candidate(at: path), let bundleID = app.bundleID, AppCatalog.manageable(app) else {
                    // The system's own apps, ZoneCloak itself and what has no usable identifier.
                    self.ui.message = WindowUIState.Message(text: Strings.text(.wCannotHaveRule, self.language, ["app": panel.url?.lastPathComponent ?? path]),
                                                            tone: .problem)
                    self.refresh()
                    return
                }
                self.clicked(.addApp(bundleID))
            }
        }
    }
}

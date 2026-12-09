import AppKit
import SwiftUI
import ZCCore

// "About ZoneCloak" (0.4.3): a small plain window of its own, as tall as what it shows. What it
// says is decided in ZCCore (`AboutContent`); these views only lay it out, in the system's own
// colours and text styles. The licence and the privacy summary open as sheets with a "Done" button.

/// The licence or the privacy summary, shown as a sheet of the window.
enum AboutPanel: String, Equatable, Identifiable {
    case license
    case privacy

    var id: String { rawValue }
}

/// What the About window shows, for its views to observe.
@MainActor
final class AboutViewModel: ObservableObject {
    @Published private(set) var content: AboutContent
    @Published var panel: AboutPanel?
    /// The licence that ships with the app (`Contents/Resources/LICENSE.txt`); `nil` when it
    /// cannot be read.
    let licenseText: String?
    /// Told what was clicked (all but closing a panel, which the views do themselves).
    var onAction: ((AboutContent.Kind) -> Void)?

    init(content: AboutContent, licenseText: String?) {
        self.content = content
        self.licenseText = licenseText
    }

    func show(_ new: AboutContent) {
        if new != content { content = new }
    }

    func send(_ kind: AboutContent.Kind) {
        onAction?(kind)
    }
}

// MARK: - The window

/// The About window: an ordinary AppKit window around the SwiftUI views. It leaves the app's
/// activation policy alone: the main window decides whether the app has a Dock icon.
@MainActor
final class AboutWindowController: NSObject, NSWindowDelegate {
    /// The window's width; its height follows what it shows.
    static let width: CGFloat = 300

    let model: AboutViewModel
    private var window: NSWindow?
    private let home: URL
    /// "Check for Updates": the Settings page's own check (`AboutContent.windowActions(for:)`).
    var onCheckForUpdates: (() -> Void)?

    init(content: AboutContent, home: URL) {
        let license = Bundle.main.url(forResource: "LICENSE", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        model = AboutViewModel(content: content, licenseText: license)
        self.home = home
        super.init()
        model.onAction = { [weak self] kind in self?.carryOut(kind) }
    }

    var isVisible: Bool { window?.isVisible ?? false }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: AboutRootView(model: model))
        // The views decide the size: 300 wide, as tall as they are.
        hosting.sizingOptions = .preferredContentSize
        let made = NSWindow(contentViewController: hosting)
        made.styleMask = [.titled, .closable]
        // A plain window, as the system's own About panels are: its title is still the window's
        // name (Mission Control, the Window menu, VoiceOver), it is just not drawn.
        made.titlebarAppearsTransparent = true
        made.titleVisibility = .hidden
        made.backgroundColor = .windowBackgroundColor
        made.isMovableByWindowBackground = true
        made.isReleasedWhenClosed = false
        made.isRestorable = false
        made.tabbingMode = .disallowed
        made.center()
        made.delegate = self
        return made
    }

    /// Shows the window with this content. `dark`: the appearance a test asked for; `nil` follows
    /// the system's.
    func show(_ content: AboutContent, dark: Bool?) {
        model.show(content)
        let window = self.window ?? makeWindow()
        self.window = window
        window.title = content.windowTitle
        if let dark = dark {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        } else {
            window.appearance = nil
        }
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
        // Activation is a request the system may turn down; the window is shown regardless.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self = self, let window = self.window, window.isVisible, !NSApplication.shared.isActive else { return }
                window.orderFrontRegardless()
            }
        }
    }

    /// What it shows changed while it is open (the language, whether a check can start).
    func update(_ content: AboutContent) {
        model.show(content)
        if let window = window, window.title != content.windowTitle { window.title = content.windowTitle }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        // Opened again, it starts from its first view.
        model.panel = nil
    }

    private func carryOut(_ kind: AboutContent.Kind) {
        switch kind {
        case .openURL(let address):
            // Only what the build itself names is ever opened, and only as a web address.
            guard let url = URL(string: address), url.scheme == "https" else { return }
            NSWorkspace.shared.open(url)
        case .viewLicense:
            model.panel = .license
        case .showPrivacy:
            model.panel = .privacy
        case .checkForUpdates:
            onCheckForUpdates?()
        }
    }

    // MARK: For the tests

    /// What is on the screen, as JSON, with pictures of the window written next to the state
    /// files (`debug about`), as the main window does it (`MainWindowController.facts`).
    func facts(name: String) -> String {
        var facts: [String: Any] = ["about": true]
        facts["active"] = NSApplication.shared.isActive
        facts["controls"] = model.content.actions.map(\.id)
        facts["panel"] = model.panel?.rawValue ?? ""
        facts["license"] = model.licenseText != nil
        guard let window = window else {
            facts["window"] = 0
            facts["visible"] = false
            return AboutWindowController.json(facts)
        }
        facts["window"] = window.windowNumber
        facts["title"] = window.title
        facts["visible"] = window.isVisible
        facts["key"] = window.isKeyWindow
        facts["onScreen"] = window.occlusionState.contains(.visible)
        facts["resizable"] = window.styleMask.contains(.resizable)
        facts["frame"] = [Double(window.frame.origin.x), Double(window.frame.origin.y), Double(window.frame.width), Double(window.frame.height)]
        facts["scale"] = Double(window.backingScaleFactor)
        facts["dark"] = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if window.isVisible, let content = window.contentView {
            let directory = home.appendingPathComponent("debug", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var pictures: [String: String] = [:]
            let inside = directory.appendingPathComponent("\(name)-content.png")
            if AboutWindowController.picture(of: content, to: inside, behind: window.backgroundColor) { pictures["content"] = inside.path }
            if let frame = content.superview {
                let whole = directory.appendingPathComponent("\(name)-frame.png")
                if AboutWindowController.picture(of: frame, to: whole, behind: nil) { pictures["frame"] = whole.path }
            }
            facts["pictures"] = pictures
        }
        return AboutWindowController.json(facts)
    }

    /// Draws a view into a PNG; `behind` fills what the view leaves transparent (the window's
    /// background, which on the screen the frame draws).
    private static func picture(of view: NSView, to url: URL, behind: NSColor?) -> Bool {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var drawn = bitmap
        if let behind = behind, let image = bitmap.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
           let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            var colour = CGColor(gray: 1, alpha: 1)
            view.effectiveAppearance.performAsCurrentDrawingAppearance { colour = behind.cgColor }
            let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            context.setFillColor(colour)
            context.fill(whole)
            context.draw(image, in: whole)
            if let flat = context.makeImage() {
                let made = NSBitmapImageRep(cgImage: flat)
                made.size = bitmap.size
                drawn = made
            }
        }
        guard let data = drawn.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    private static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Views

/// The window's content, and the licence or the privacy summary as a sheet over it.
private struct AboutRootView: View {
    @ObservedObject var model: AboutViewModel

    var body: some View {
        AboutMainView(content: model.content, send: model.send)
            .frame(width: AboutWindowController.width)
            .sheet(item: $model.panel) { panel in
                AboutSheet(title: title(panel), text: text(panel), monospaced: panel == .license,
                           notices: panel == .license ? notices : nil, done: model.content.done) {
                    model.panel = nil
                }
            }
    }

    /// "Third-Party Notices" and what they say, under the licence.
    private var notices: (title: String, text: String) {
        (model.content.noticesTitle, model.content.acknowledgements)
    }

    private func title(_ panel: AboutPanel) -> String {
        panel == .license ? model.content.licenseTitle : model.content.privacyTitle
    }

    private func text(_ panel: AboutPanel) -> String {
        switch panel {
        case .license: return model.licenseText ?? model.content.licenseMissing
        case .privacy: return model.content.privacy.joined(separator: "\n\n")
        }
    }
}

/// Icon, name, version, tagline, one row of links, and the footer, centred.
private struct AboutMainView: View {
    let content: AboutContent
    let send: @MainActor (AboutContent.Kind) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)
            Text(verbatim: content.name)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.primary)
                .padding(.top, 12)
            Text(verbatim: content.version)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.top, 2)
            Text(verbatim: content.tagline)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 240)
                .padding(.top, 12)
            AboutLinks(actions: content.actions.filter { $0.placement == .link }, send: send)
                .padding(.top, 14)
            Text(verbatim: content.footer)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 20)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
    }
}

/// "Website · License · Privacy": link buttons with a dot between them.
private struct AboutLinks: View {
    let actions: [AboutContent.Action]
    let send: @MainActor (AboutContent.Kind) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                if index > 0 {
                    Text(verbatim: " · ")
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                Button {
                    send(action.kind)
                } label: {
                    Text(verbatim: action.title)
                }
                .buttonStyle(.link)
                .disabled(!action.enabled)
                .accessibilityIdentifier(action.id)
            }
        }
        .font(.system(size: 12))
    }
}

/// The licence or the privacy summary: a title, the text to scroll through, and "Done".
private struct AboutSheet: View {
    let title: String
    let text: String
    let monospaced: Bool
    let notices: (title: String, text: String)?
    let done: String
    let close: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: title)
                .font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    AboutSheetText(text: text, monospaced: monospaced)
                    if let notices = notices {
                        Text(verbatim: notices.title)
                            .font(.headline)
                            .padding(.top, 8)
                        AboutSheetText(text: notices.text, monospaced: false)
                    }
                }
            }
            HStack {
                Spacer()
                Button {
                    close()
                } label: {
                    Text(verbatim: done)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        // As wide as the window it hangs from.
        .frame(width: AboutWindowController.width, height: 420)
    }
}

private struct AboutSheetText: View {
    let text: String
    let monospaced: Bool

    var body: some View {
        Text(verbatim: text)
            .font(monospaced ? .system(.caption, design: .monospaced) : .callout)
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.trailing, 6)
    }
}

import AppKit
import SwiftUI
import ZCCore

// "About ZoneCloak" (0.4.2): a small window of its own, fixed in size. What it says is decided in
// ZCCore (`AboutContent`); these views only lay it out in the brand's colours (`BrandPalette`).
// The licence and the privacy summary open as a panel over the window's content, with a button
// that closes it again.

/// The licence or the privacy summary, shown over the window's content.
enum AboutPanel: String, Equatable {
    case license
    case privacy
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
    static let size = NSSize(width: 440, height: 600)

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
        // The window has one size, and the views are laid out for it.
        hosting.sizingOptions = []
        let made = NSWindow(contentViewController: hosting)
        made.styleMask = [.titled, .closable, .fullSizeContentView]
        // The brand's colours run up under the title bar; the title is still the window's name
        // (Mission Control, the Window menu, VoiceOver), it is just not drawn over them.
        made.titlebarAppearsTransparent = true
        made.titleVisibility = .hidden
        made.isMovableByWindowBackground = true
        made.isReleasedWhenClosed = false
        made.isRestorable = false
        made.tabbingMode = .disallowed
        made.setContentSize(AboutWindowController.size)
        made.contentMinSize = AboutWindowController.size
        made.contentMaxSize = AboutWindowController.size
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

// MARK: - Colours

/// A brand colour: one value, whatever the appearance (`BrandPalette`, "Brand").
private func aboutBrand(_ value: BrandPalette.Color) -> Color {
    Color(.sRGB, red: value.red, green: value.green, blue: value.blue, opacity: value.alpha)
}

private func aboutNSColor(_ value: BrandPalette.Color) -> NSColor {
    NSColor(srgbRed: CGFloat(value.red), green: CGFloat(value.green), blue: CGFloat(value.blue), alpha: CGFloat(value.alpha))
}

/// An interface colour: its light or dark variant, as the view's appearance is drawn.
private func aboutToken(_ token: BrandPalette.Token) -> Color {
    let light = aboutNSColor(token.light)
    let dark = aboutNSColor(token.dark)
    return Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
    })
}

// MARK: - Views

/// The window's content, and the licence or the privacy summary over it.
private struct AboutRootView: View {
    @ObservedObject var model: AboutViewModel

    var body: some View {
        ZStack {
            AboutMainView(content: model.content, send: model.send)
            if let panel = model.panel {
                AboutTextPanel(title: title(panel), text: text(panel), monospaced: panel == .license, done: model.content.done) {
                    model.panel = nil
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

private struct AboutMainView: View {
    let content: AboutContent
    let send: @MainActor (AboutContent.Kind) -> Void

    var body: some View {
        VStack(spacing: 0) {
            AboutHeader()
            AboutDetails(content: content)
                .padding(.top, 14)
                .padding(.horizontal, 36)
            Spacer(minLength: 12)
            AboutButtons(actions: content.actions, send: send)
                .padding(.horizontal, 36)
            AboutFootnote(text: content.acknowledgements)
                .padding(.horizontal, 32)
                .padding(.top, 16)
                .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.container, edges: .top)
    }
}

/// A band in the icon's blues, and the icon itself sitting on its lower edge.
private struct AboutHeader: View {
    private static let band: CGFloat = 150
    private static let icon: CGFloat = 128

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [aboutBrand(BrandPalette.accent), aboutBrand(BrandPalette.accentDeep), aboutBrand(BrandPalette.night)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(height: AboutHeader.band)
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: AboutHeader.icon, height: AboutHeader.icon)
                .shadow(color: aboutBrand(BrandPalette.night).opacity(0.45), radius: 14, x: 0, y: 8)
                .padding(.top, AboutHeader.band - AboutHeader.icon / 2)
                .accessibilityHidden(true)
        }
        .frame(height: AboutHeader.band + AboutHeader.icon / 2, alignment: .top)
    }
}

/// The name, the version and who made it.
private struct AboutDetails: View {
    let content: AboutContent

    var body: some View {
        VStack(spacing: 6) {
            Text(verbatim: content.name)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(aboutToken(BrandPalette.primaryText))
            Text(verbatim: content.version)
                .font(.callout.monospacedDigit())
                .foregroundStyle(aboutToken(BrandPalette.secondaryText))
                .textSelection(.enabled)
            Text(verbatim: content.tagline)
                .font(.body)
                .foregroundStyle(aboutToken(BrandPalette.primaryText))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            AboutCredits(content: content)
                .padding(.top, 10)
        }
    }
}

private struct AboutCredits: View {
    let content: AboutContent

    var body: some View {
        VStack(spacing: 3) {
            Text(verbatim: content.author)
                .font(.callout)
                .foregroundStyle(aboutToken(BrandPalette.secondaryText))
            Text(verbatim: content.copyright)
                .font(.footnote)
                .foregroundStyle(aboutToken(BrandPalette.secondaryText))
            Text(verbatim: content.license)
                .font(.footnote.weight(.medium))
                .foregroundStyle(aboutToken(BrandPalette.accentText))
        }
        .multilineTextAlignment(.center)
    }
}

/// The buttons, two to a row.
private struct AboutButtons: View {
    let actions: [AboutContent.Action]
    let send: @MainActor (AboutContent.Kind) -> Void

    private var rows: [[AboutContent.Action]] {
        stride(from: 0, to: actions.count, by: 2).map { Array(actions[$0..<min($0 + 2, actions.count)]) }
    }

    var body: some View {
        VStack(spacing: 10) {
            ForEach(0..<rows.count, id: \.self) { index in
                HStack(spacing: 10) {
                    ForEach(rows[index], id: \.id) { action in
                        AboutButton(action: action, send: send)
                    }
                }
            }
        }
    }
}

private struct AboutButton: View {
    let action: AboutContent.Action
    let send: @MainActor (AboutContent.Kind) -> Void

    var body: some View {
        // "Check for Updates" is the one button that does something; the others show something.
        if action.kind == .checkForUpdates {
            plain.buttonStyle(.borderedProminent).tint(aboutToken(BrandPalette.accentFill))
        } else {
            plain.buttonStyle(.bordered)
        }
    }

    private var plain: some View {
        Button {
            send(action.kind)
        } label: {
            Text(verbatim: action.title)
                .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .disabled(!action.enabled)
        .accessibilityIdentifier(action.id)
    }
}

private struct AboutFootnote: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(aboutToken(BrandPalette.secondaryText))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The licence or the privacy summary: a title, the text to scroll through, and a way back.
private struct AboutTextPanel: View {
    let title: String
    let text: String
    let monospaced: Bool
    let done: String
    let close: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(aboutToken(BrandPalette.primaryText))
                Spacer()
                Button(done, action: close)
                    .keyboardShortcut(.defaultAction)
            }
            ScrollView {
                AboutPanelText(text: text, monospaced: monospaced)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Over the whole window, the strip under the title bar too.
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
    }
}

private struct AboutPanelText: View {
    let text: String
    let monospaced: Bool

    var body: some View {
        Text(verbatim: text)
            .font(monospaced ? .system(.callout, design: .monospaced) : .body)
            .foregroundStyle(aboutToken(BrandPalette.primaryText))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.trailing, 6)
    }
}

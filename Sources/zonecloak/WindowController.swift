import AppKit
import CoreGraphics
import SwiftUI
import ZCCore

/// What the window shows right now, for the views to observe.
@MainActor
final class WindowViewModel: ObservableObject {
    @Published private(set) var content: WindowContent
    /// The language the content is in: for what the views format themselves (the time, 0.4.3).
    @Published private(set) var language: Language = .en
    /// Told what was clicked.
    var onAction: ((WindowAction) -> Void)?

    init(content: WindowContent) {
        self.content = content
    }

    func send(_ action: WindowAction) {
        onAction?(action)
    }

    /// Replaces what is shown; nothing is redrawn when nothing changed.
    func show(_ new: WindowContent, language: Language) {
        if language != self.language { self.language = language }
        if new != content { content = new }
    }
}

/// The main window: an ordinary AppKit window around the SwiftUI views.
///
/// The app lives in the menu bar and has no Dock icon. While the window is open it is an
/// ordinary app, with a Dock icon and a menu bar of its own, so that the window can be found
/// again; when the window closes it goes back to the menu bar.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    let model: WindowViewModel
    private var window: NSWindow?
    private let home: URL
    private let log: (String) -> Void
    /// Told when the window has gone from the screen.
    var onClose: (() -> Void)?
    /// Told when the window becomes the one that is typed into (it may show something stale).
    var onFocus: (() -> Void)?

    init(model: WindowViewModel, home: URL, log: @escaping (String) -> Void) {
        self.model = model
        self.home = home
        self.log = log
    }

    var isVisible: Bool { window?.isVisible ?? false }

    /// The window itself, once it exists: for a panel that belongs to it.
    var nsWindow: NSWindow? { window }

    private func makeWindow() -> NSWindow {
        // 0.4.4: AppKit's split view controller, as System Settings is built: the sidebar item
        // draws the system's sidebar, and the divider draws nothing (`QuietSplitView`), where
        // `NavigationSplitView` drew a black line between the columns in the dark appearance.
        let sidebar = NSHostingController(rootView: WindowSidebarRoot(model: model))
        sidebar.sizingOptions = []
        let detail = NSHostingController(rootView: WindowDetailRoot(model: model))
        // The window decides its size; the views fill it.
        detail.sizingOptions = []
        // The page's name (`navigationTitle`) becomes the window's title.
        detail.sceneBridgingOptions = [.title]
        let split = NSSplitViewController()
        split.splitView = QuietSplitView()
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = Theme.sidebarMinWidth
        sidebarItem.maximumThickness = 280
        sidebarItem.canCollapse = false
        let detailItem = NSSplitViewItem(viewController: detail)
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(detailItem)
        let made = NSWindow(contentViewController: split)
        // The title until the views name the page (accessibility, the Window menu, the tests' facts).
        made.title = WindowDetailRoot.title(model.content)
        made.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        // A unified toolbar, as System Settings has: the title shown at the start of the content
        // column (the sidebar tracking separator), the sidebar running up to the window's top edge.
        let toolbar = NSToolbar(identifier: "ZoneCloak.main")
        toolbar.delegate = toolbarItems
        toolbar.displayMode = .iconOnly
        made.toolbar = toolbar
        made.toolbarStyle = .unified
        made.titleVisibility = .visible
        // No line under the title bar, and the title bar is the content's own (System Settings
        // draws neither a separator nor a bar of its own colour).
        made.titlebarSeparatorStyle = .none
        made.titlebarAppearsTransparent = true
        made.isReleasedWhenClosed = false
        made.isRestorable = false
        made.tabbingMode = .disallowed
        made.setContentSize(NSSize(width: 880, height: 600))
        made.contentMinSize = NSSize(width: 760, height: 520)
        split.splitView.setPosition(Theme.sidebarWidth, ofDividerAt: 0)
        made.center()
        made.delegate = self
        return made
    }

    private let toolbarItems = SidebarToolbar()

    /// Brings the window to the screen and, where the system lets it, to the front.
    func show(dark: Bool? = nil) {
        let window = self.window ?? makeWindow()
        self.window = window
        // A test's appearance holds for its picture only: shown for a person, the window follows
        // the app's (0.4.4: the user's choice in Settings, or the system's).
        if let dark = dark {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        } else {
            window.appearance = nil
        }
        if NSApplication.shared.activationPolicy() != .regular {
            _ = NSApplication.shared.setActivationPolicy(.regular)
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

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        // The window is still on the screen inside this call; the Dock icon goes once it is not.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.afterClose() }
        }
    }

    private func afterClose() {
        guard !isVisible else { return }
        if NSApplication.shared.activationPolicy() != .accessory {
            _ = NSApplication.shared.setActivationPolicy(.accessory)
        }
        onClose?()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        onFocus?()
    }

    // MARK: For the tests

    private var debugDirectory: URL { home.appendingPathComponent("debug", isDirectory: true) }
    private var iconDrawn = false

    /// Draws a view, with everything in it, into a picture file. Such a picture is transparent
    /// wherever the view drew nothing; `behind` is the colour put there (for the content view the
    /// window's background, which on the screen the window's frame draws, not the view). The
    /// views themselves are left without a background of their own: in the dark appearance the
    /// system tints the window's, and a flat colour on top of it would not follow.
    private func picture(of view: NSView, to url: URL, behind: NSColor? = nil) -> Bool {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var drawn = bitmap
        if let behind = behind, let image = bitmap.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
           let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            // The colour as this window shows it (dark or light), which need not be the app's.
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
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// What is on the screen, as JSON, with pictures of the window written next to the state
    /// files: the scripts that test the window cannot see it any other way.
    func facts(name: String, extra: [String: Any] = [:]) -> String {
        let app = NSApplication.shared
        var facts: [String: Any] = extra
        switch app.activationPolicy() {
        case .regular: facts["policy"] = "regular"
        case .accessory: facts["policy"] = "accessory"
        case .prohibited: facts["policy"] = "prohibited"
        @unknown default: facts["policy"] = "unknown"
        }
        facts["active"] = app.isActive
        facts["frontmost"] = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        facts["page"] = model.content.page.rawValue
        facts["controls"] = model.content.controls.map(\.id)
        if let screen = NSScreen.main {
            facts["screen"] = [Double(screen.frame.width), Double(screen.frame.height)]
            facts["screenVisible"] = [Double(screen.visibleFrame.width), Double(screen.visibleFrame.height)]
            facts["screenScale"] = Double(screen.backingScaleFactor)
        }
        guard let window = window else {
            facts["window"] = 0
            facts["visible"] = false
            return MainWindowController.json(facts)
        }
        facts["window"] = window.windowNumber
        facts["visible"] = window.isVisible
        facts["key"] = window.isKeyWindow
        facts["onScreen"] = window.occlusionState.contains(.visible)
        facts["frame"] = [Double(window.frame.origin.x), Double(window.frame.origin.y), Double(window.frame.width), Double(window.frame.height)]
        facts["scale"] = Double(window.backingScaleFactor)
        facts["dark"] = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if window.isVisible, let content = window.contentView {
            try? FileManager.default.createDirectory(at: debugDirectory, withIntermediateDirectories: true)
            var pictures: [String: String] = [:]
            let inside = debugDirectory.appendingPathComponent("\(name)-content.png")
            if picture(of: content, to: inside, behind: window.backgroundColor) { pictures["content"] = inside.path }
            // The view around the content draws the title bar as well.
            if let frame = content.superview {
                let whole = debugDirectory.appendingPathComponent("\(name)-frame.png")
                if picture(of: frame, to: whole) { pictures["frame"] = whole.path }
            }
            // Once: the app's icon as the system hands it out for the bundle (what the Finder,
            // the Dock and Launchpad show).
            if !iconDrawn {
                iconDrawn = true
                let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
                var area = NSRect(x: 0, y: 0, width: 256, height: 256)
                let file = debugDirectory.appendingPathComponent("app-icon.png")
                if let image = icon.cgImage(forProposedRect: &area, context: nil, hints: nil), Glyph.writePNG(image, to: file) {
                    pictures["icon"] = file.path
                }
            }
            facts["pictures"] = pictures
        }
        return MainWindowController.json(facts)
    }

    private static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// A split view whose divider draws nothing: the sidebar's material and the page's background
/// meet as System Settings' do, with no line between them.
/// A split view with no divider at all: zero wide, so neither the screen nor the app's own
/// picture of the window can show a line between the sidebar and the page (a clear divider
/// still left a one-point gap that came out black in the dark appearance). The sidebar keeps
/// its width; it is not dragged.
final class QuietSplitView: NSSplitView {
    override var dividerThickness: CGFloat { 0 }
    override var dividerColor: NSColor { .clear }
    override func drawDivider(in rect: NSRect) {}
}

/// The main window's toolbar: only the sidebar tracking separator, which puts the title at the
/// start of the page column.
@MainActor
final class SidebarToolbar: NSObject, NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        nil
    }
}

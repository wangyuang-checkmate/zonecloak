import AppKit
import ZCCore

/// The menu-bar item. What the menu contains, the glyph's variant and the word next to it are
/// decided by `MenuModel` in ZCCore from the agent's state (`WindowInput03`); this class only
/// draws them and routes clicks. The menu's items are text only: macOS 27 hides the symbol images
/// of menu items by default.
///
/// What the app gives it: `state`, the same state the window shows; what each command does
/// (`onOpenWindow` and the others); and `onQuit`, called once the user has said yes to the
/// question every way of quitting asks.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let menu = NSMenu(title: "ZoneCloak")
    private let state: @MainActor () -> WindowInput03
    private var commands: [MenuCommand] = []
    /// The glyph's variants, drawn once each.
    private var images: [MenuStatusState: NSImage] = [:]
    private var shownState: MenuStatusState?
    var onOpenWindow: (() -> Void)?
    /// One of the Overview's Issues, by its row's id (0.4.3): the window opens at it.
    var onOpenIssue: ((String) -> Void)?
    /// "Settings…" (⌘,): the window opens at Settings.
    var onOpenSettings: (() -> Void)?
    /// "Check Now": the agent measures the VPN location now.
    var onCheckNow: (() -> Void)?
    /// "Turn Off Protection…" (false) or "Turn On Protection" (true).
    var onSetProtection: ((Bool) -> Void)?
    /// "About ZoneCloak…" (0.4.2).
    var onShowAbout: (() -> Void)?
    /// Quits the agent; the user has said yes.
    var onQuit: (() -> Void)?

    init(state: @escaping @MainActor () -> WindowInput03) {
        self.state = state
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        // A picture the system colours for a light or a dark menu bar; its variant says how the
        // protection stands, and "Paused" is also written next to it.
        item.button?.imagePosition = .imageLeading
        refresh()
    }

    /// Updates the item in the menu bar: the glyph's variant for the state (a dot while
    /// something wants doing, a pause badge and the word while the protected apps are stopped),
    /// dimmed while the helper connects or protection is off. The words are in the tooltip and
    /// what a screen reader says.
    func refresh() {
        let input = state()
        let headline = MenuModel.build(input).first?.title ?? "ZoneCloak"
        let status = MenuModel.statusState(input)
        if status != shownState {
            let image = images[status] ?? Glyph.statusImage(state: status)
            images[status] = image
            item.button?.image = image
            shownState = status
        }
        item.button?.title = MenuModel.statusMark(input)
        item.button?.appearsDisabled = status == .connecting || !input.protection.enabled
        item.button?.toolTip = headline
        // The picture has no words: this is what a screen reader says for the item.
        item.button?.setAccessibilityLabel(headline)
    }

    /// Where the item is, for the scripts that test the app (`debug window`): whether the system
    /// shows it, and where. An item of a process the system cannot place may not be shown at all
    /// (seen on macOS 26 betas), and nothing else would tell.
    var facts: [String: Any] {
        var facts: [String: Any] = ["visible": item.isVisible, "status": shownState?.rawValue ?? ""]
        guard let window = item.button?.window else {
            facts["windowVisible"] = false
            return facts
        }
        facts["windowVisible"] = window.isVisible
        facts["onScreen"] = window.occlusionState.contains(.visible)
        facts["frame"] = [Double(window.frame.origin.x), Double(window.frame.origin.y), Double(window.frame.width), Double(window.frame.height)]
        return facts
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
    }

    private func rebuild() {
        menu.removeAllItems()
        commands = []
        for entry in MenuModel.build(state()) {
            if entry.kind == .separator {
                menu.addItem(NSMenuItem.separator())
                continue
            }
            let command = entry.trailingCommand ?? entry.command
            let title = entry.trailingTitle.map { "\(entry.title)    [\($0)]" } ?? entry.title
            // The first line says how the protection stands: the system's own section header,
            // which is not a button.
            if entry.kind == .header {
                menu.addItem(NSMenuItem.sectionHeader(title: title))
                continue
            }
            let menuItem = NSMenuItem(title: title, action: command == nil ? nil : #selector(clicked(_:)),
                                      keyEquivalent: entry.keyEquivalent ?? "")
            menuItem.target = self
            menuItem.isEnabled = command != nil
            if let command = command {
                menuItem.tag = commands.count
                commands.append(command)
            } else {
                menuItem.tag = -1
            }
            menu.addItem(menuItem)
        }
    }

    @objc private func clicked(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < commands.count else { return }
        switch commands[sender.tag] {
        case .openWindow:
            onOpenWindow?()
        case .openIssue(let id):
            onOpenIssue?(id)
        case .openSettings:
            onOpenSettings?()
        case .checkNow:
            onCheckNow?()
        case .setProtection(let on):
            onSetProtection?(on)
        case .showAbout:
            onShowAbout?()
        case .quit:
            // The question says what quitting does in the state the menu shows: an installed agent
            // is started again by the system, a copy that is not installed stays closed.
            if confirmQuit() { onQuit?() }
        case .toggleEnabled, .relaunch, .cancelRelaunch, .launch, .relaunchAll, .openZone, .openScope,
             .openHardening, .openDoctor, .toggleStartAtLogin, .restoreAll:
            // The 0.4.3 menu offers none of these.
            break
        }
        refresh()
    }

    /// Runs an alert where it can be seen. Activation is a request the system may turn down,
    /// and the modal panel of an app that is not active is not brought to the front; while the
    /// alert is up neither the menu nor the window answers. A timer, not the main queue: a
    /// modal loop entered from a block of the main queue does not run that queue.
    private func run(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApplication.shared.activate()
        let timer = Timer(timeInterval: 0.3, repeats: false) { _ in
            MainActor.assumeIsolated {
                if alert.window.isVisible, !NSApplication.shared.isActive { alert.window.orderFrontRegardless() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        return alert.runModal()
    }

    private func confirmQuit() -> Bool {
        // As the window asks it: a copy that is not installed is not said to start again.
        let question = MenuModel.quitQuestion(state())
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.text
        alert.addButton(withTitle: question.quit)
        alert.addButton(withTitle: question.cancel)
        return run(alert) == .alertFirstButtonReturn
    }

    /// Shows a text the agent has to say outside the window, with a way to copy it.
    func show(text: String) {
        let language = state().language
        let alert = NSAlert()
        alert.messageText = "ZoneCloak"
        alert.informativeText = text
        alert.addButton(withTitle: Strings.text(.buttonOK, language))
        alert.addButton(withTitle: Strings.text(.buttonCopy, language))
        if run(alert) == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    /// For screenshots in tests: opens the menu and closes it again after a while.
    func show(holdSeconds: Double) {
        let timer = Timer(timeInterval: max(0.5, holdSeconds), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.menu.cancelTracking()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        item.button?.performClick(nil)
    }
}

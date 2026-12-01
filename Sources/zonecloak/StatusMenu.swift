import AppKit
import ZCCore

/// The menu-bar item. What the menu contains is decided by `MenuModel` in ZCCore; this class only
/// draws it and routes clicks. States are written out as text: macOS 27 hides the symbol images
/// of menu items by default.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let menu = NSMenu(title: "ZoneCloak")
    private let service: Service
    private var commands: [MenuCommand] = []
    var onOpenDoctor: (() -> Void)?
    var onOpenWindow: (() -> Void)?
    /// While something the user asked for from the menu is under way (the self-check takes a while).
    var busy = false {
        didSet { refresh() }
    }

    init(service: Service) {
        self.service = service
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        // A picture the system colours for a light or a dark menu bar; what needs saying is
        // said by the letters next to it, not by the picture.
        item.button?.image = Glyph.statusImage()
        item.button?.imagePosition = .imageLeading
        // The picture has no words: this is what a screen reader says for the item.
        item.button?.setAccessibilityLabel("ZoneCloak")
        refresh()
    }

    private func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String {
        Strings.text(key, service.language, parameters)
    }

    /// Updates the item in the menu bar. The exclamation mark says that something wants attention.
    func refresh() {
        let input = service.menuInput()
        // A self-check is under way, whoever started it (this menu, the window, the command line).
        let checking = busy || service.check == .running
        item.button?.title = checking ? " …" : (input.attention.isEmpty ? "" : " !")
        item.button?.appearsDisabled = !input.enabled
        item.button?.toolTip = MenuModel.build(input, language: service.language).first?.title
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        service.driver.refresh()
        rebuild()
    }

    private func rebuild() {
        menu.removeAllItems()
        commands = []
        for entry in MenuModel.build(service.menuInput(), language: service.language) {
            if entry.kind == .separator {
                menu.addItem(NSMenuItem.separator())
                continue
            }
            let command = entry.trailingCommand ?? entry.command
            let title = entry.trailingTitle.map { "\(entry.title)    [\($0)]" } ?? entry.title
            let menuItem = NSMenuItem(title: title, action: command == nil ? nil : #selector(clicked(_:)), keyEquivalent: "")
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
        let command = commands[sender.tag]
        switch command {
        case .openWindow:
            onOpenWindow?()
        case .openDoctor:
            onOpenDoctor?()
        case .relaunch(let app):
            if service.menuInput().awaiting.contains(app) {
                // The tool quit it and never reopened it: nothing is open in it to lose.
                service.perform(command)
            } else if confirmRestart([service.driver.appNames[app] ?? app]) {
                // Restarting can lose what is open in the app: say so first.
                service.perform(command)
            }
        case .relaunchAll:
            let pending = Planner.pendingRelaunch(service.driver.state, config: service.driver.config, world: service.driver.world)
            if confirmRestart(pending.map { service.driver.appNames[$0] ?? $0 }) { service.perform(command) }
        case .restoreAll:
            if confirm(t(.wConfirmRestoreTitle), t(.wConfirmRestoreText), yes: t(.wConfirmRestoreButton)) { service.perform(command) }
        default:
            service.perform(command)
        }
        refresh()
    }

    /// Runs an alert where it can be seen. Activation is a request the system may turn down,
    /// and the modal panel of an app that is not active is not brought to the front; while the
    /// alert is up neither the menu nor the window answers. A timer, not the main queue: a
    /// modal loop entered from a block of the main queue does not run that queue (the report
    /// of a self-check whose helper could not be started arrives in such a block).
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

    private func confirm(_ title: String, _ text: String, yes: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: yes)
        alert.addButton(withTitle: t(.actionCancel))
        return run(alert) == .alertFirstButtonReturn
    }

    private func confirmRestart(_ names: [String]) -> Bool {
        guard !names.isEmpty else { return false }
        let alert = NSAlert()
        alert.messageText = t(.confirmRestartMessage, ["apps": names.joined(separator: ", ")])
        alert.informativeText = t(.confirmRestartDetail)
        alert.addButton(withTitle: t(.actionRestart))
        alert.addButton(withTitle: t(.actionCancel))
        return run(alert) == .alertFirstButtonReturn
    }

    /// Shows a text the user asked for (a self-check report, the outcome of "restore everything"), with a way to copy it.
    func show(text: String) {
        let alert = NSAlert()
        alert.messageText = "ZoneCloak"
        alert.informativeText = text
        alert.addButton(withTitle: t(.buttonOK))
        alert.addButton(withTitle: t(.buttonCopy))
        if run(alert) == .alertSecondButtonReturn {
            // A plain copy: these are messages (the outcome of "restore everything" among them),
            // and nothing here says that they would be taken off the clipboard again.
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

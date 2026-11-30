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
        refresh()
    }

    private func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String {
        Strings.text(key, service.language, parameters)
    }

    /// Updates the item in the menu bar. The exclamation mark says that something wants attention.
    func refresh() {
        let input = service.menuInput()
        item.button?.title = busy ? " …" : (input.attention.isEmpty ? "" : " !")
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

    private func confirm(_ title: String, _ text: String, yes: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: yes)
        alert.addButton(withTitle: t(.actionCancel))
        NSApplication.shared.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func confirmRestart(_ names: [String]) -> Bool {
        guard !names.isEmpty else { return false }
        let alert = NSAlert()
        alert.messageText = t(.confirmRestartMessage, ["apps": names.joined(separator: ", ")])
        alert.informativeText = t(.confirmRestartDetail)
        alert.addButton(withTitle: t(.actionRestart))
        alert.addButton(withTitle: t(.actionCancel))
        NSApplication.shared.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Shows a text the user asked for (a self-check report, the outcome of "restore everything"), with a way to copy it.
    func show(text: String) {
        let alert = NSAlert()
        alert.messageText = "ZoneCloak"
        alert.informativeText = text
        alert.addButton(withTitle: t(.buttonOK))
        alert.addButton(withTitle: t(.buttonCopy))
        NSApplication.shared.activate()
        if alert.runModal() == .alertSecondButtonReturn {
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

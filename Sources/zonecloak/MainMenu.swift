import AppKit
import ZCCore

/// The menu bar the app has while its window is open. The app is built without a nib, so the
/// menus every app has are made here: without an Edit menu the keys for copy and paste do
/// nothing in the window's text fields.
@MainActor
enum MainMenu {
    /// - Parameters:
    ///   - quit: what "Quit ZoneCloak" does. Not the application's own terminate: protection is
    ///     switched off and the current login's LaunchAgent is unloaded before it goes.
    ///   - about: what "About ZoneCloak" does (0.4.2): the first item, with a separator under it.
    ///   - updates: what "Check for Updates…" does (0.4.3, under About): the check the About
    ///     window used to have a button for, whose control keeps the id `about.updates`.
    ///   - settings: what "Settings…" (⌘,) does (0.4.3): the shortcut the menu-bar menu shows.
    static func install(language: Language, target: AnyObject, quit: Selector, about: Selector? = nil, updates: Selector? = nil,
                        settings: Selector? = nil) {
        func t(_ key: StringKey) -> String { Strings.text(key, language) }
        let main = NSMenu(title: "ZoneCloak")

        let appItem = NSMenuItem(title: "ZoneCloak", action: nil, keyEquivalent: "")
        let app = NSMenu(title: "ZoneCloak")
        if let about = about {
            let aboutItem = app.addItem(withTitle: t(.abAppMenuItem), action: about, keyEquivalent: "")
            aboutItem.target = target
            if let updates = updates {
                let updatesItem = app.addItem(withTitle: t(.abCheckForUpdates), action: updates, keyEquivalent: "")
                updatesItem.target = target
                updatesItem.identifier = NSUserInterfaceItemIdentifier("about.updates")
            }
            app.addItem(NSMenuItem.separator())
        }
        if let settings = settings {
            let settingsItem = app.addItem(withTitle: t(.menuSettings), action: settings, keyEquivalent: ",")
            settingsItem.target = target
            app.addItem(NSMenuItem.separator())
        }
        app.addItem(withTitle: t(.appMenuHide), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(NSMenuItem.separator())
        let quitItem = app.addItem(withTitle: t(.appMenuQuit), action: quit, keyEquivalent: "q")
        quitItem.target = target
        appItem.submenu = app
        main.addItem(appItem)

        let editItem = NSMenuItem(title: t(.menuEdit), action: nil, keyEquivalent: "")
        let edit = NSMenu(title: t(.menuEdit))
        edit.addItem(withTitle: t(.menuCut), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: t(.menuCopy), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: t(.menuPaste), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: t(.menuSelectAll), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem(title: t(.menuWindow), action: nil, keyEquivalent: "")
        let window = NSMenu(title: t(.menuWindow))
        window.addItem(withTitle: t(.menuMinimize), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: t(.menuCloseWindow), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.addItem(windowItem)

        NSApplication.shared.mainMenu = main
        NSApplication.shared.windowsMenu = window
    }
}

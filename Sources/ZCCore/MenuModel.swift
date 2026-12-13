import Foundation

/// Things the header line calls attention to. They are shown as text, never only as an icon.
public enum AttentionKind: String, Codable, Sendable, CaseIterable {
    case zoneNotExit
    case homeNetwork
    case noLoginProtection
    case ipv6Bypass
    case wrongZoneRunning
}

/// Identifies what a menu item does, so the AppKit layer can route a click without parsing titles.
public enum MenuCommand: Equatable, Sendable {
    /// Bring the main window up.
    case openWindow
    case toggleEnabled
    case relaunch(BundleID)
    case cancelRelaunch(BundleID)
    case launch(BundleID)
    case relaunchAll
    case openZone
    case openScope
    case openHardening
    case openDoctor
    case openSettings
    case toggleStartAtLogin
    case restoreAll
    case quit
    /// "About ZoneCloak…" (0.4.2): the About window.
    case showAbout
    /// One of the Overview's Issues (0.4.3), by its row's id: the window opens at it.
    case openIssue(String)
    /// "Check Now" (0.4.3): the agent measures the VPN location now.
    case checkNow
    /// "Turn Off Protection…" (false; an administrator approves it) or "Turn On Protection" (true).
    case setProtection(Bool)
}

/// How the menu-bar item looks (0.4.3): the glyph's variant for the state. The words go in the
/// tooltip and the accessibility label; only "Paused" is also written next to the glyph.
public enum MenuStatusState: String, Equatable, Sendable, CaseIterable {
    /// All is well, or nothing to say.
    case normal
    /// Something wants doing, nothing is stopped: the glyph with a small dot.
    case attention
    /// The protected apps are stopped: the pause variant, with the word.
    case paused
    /// The helper has not answered yet, or the apps go on in a moment, or a check by hand runs
    /// (0.4.4): the glyph dimmed.
    case connecting
}

/// Which parts of the menu have something behind them in this build.
public struct MenuFeatures: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let zonePicker = MenuFeatures(rawValue: 1 << 0)
    public static let scope = MenuFeatures(rawValue: 1 << 1)
    public static let hardening = MenuFeatures(rawValue: 1 << 2)
    public static let settings = MenuFeatures(rawValue: 1 << 3)
    public static let startAtLogin = MenuFeatures(rawValue: 1 << 4)
    /// The main window exists: the menu offers to open it.
    public static let window = MenuFeatures(rawValue: 1 << 5)

    public static let all: MenuFeatures = [.zonePicker, .scope, .hardening, .settings, .startAtLogin]
    /// The first prerelease: rules and the zone are set from the command line.
    public static let minimal: MenuFeatures = [.startAtLogin]
    /// With the main window: the zone, the apps and the settings are in there, the menu opens it.
    public static let standard: MenuFeatures = [.window, .startAtLogin]
}

public struct MenuItem: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case header
        case appRow
        case action
        case separator
        case note
    }

    public var kind: Kind
    public var title: String
    /// The item's own command, for items that are themselves clickable.
    public var command: MenuCommand?
    /// A second, right-hand action of an app row ("Restart", "Cancel", "Start with this zone").
    public var trailingTitle: String?
    public var trailingCommand: MenuCommand?
    /// The key that chooses it with ⌘ (0.4.3): "," for Settings…, "q" for Quit.
    public var keyEquivalent: String?

    public init(kind: Kind, title: String = "", command: MenuCommand? = nil,
                trailingTitle: String? = nil, trailingCommand: MenuCommand? = nil, keyEquivalent: String? = nil) {
        self.kind = kind
        self.title = title
        self.command = command
        self.trailingTitle = trailingTitle
        self.trailingCommand = trailingCommand
        self.keyEquivalent = keyEquivalent
    }

    public static let separator = MenuItem(kind: .separator)
}

/// Everything the status menu shows, as plain values.
public struct MenuInput: Equatable, Sendable {
    public var enabled: Bool
    public var activeZone: ZoneID
    public var utcOffsetSeconds: Int
    /// Whether the zone follows the exit (sync on) or is the manual value.
    public var following: Bool
    public var attention: [AttentionKind]
    public var rows: [AppRow]
    public var appNames: [BundleID: String]
    public var features: MenuFeatures
    public var startAtLogin: Bool
    /// `false` while no zone has been chosen and the zone shown is simply the system's.
    public var zoneChosen: Bool
    /// Apps the tool quit and has not reopened, where it now waits to be told what to do. Their
    /// rows read "needs restart" in the engine; here they are said to be what they are.
    public var awaiting: Set<BundleID>

    public init(enabled: Bool, activeZone: ZoneID, utcOffsetSeconds: Int, following: Bool,
                attention: [AttentionKind] = [], rows: [AppRow] = [], appNames: [BundleID: String] = [:],
                features: MenuFeatures = [.zonePicker, .scope, .hardening, .settings], startAtLogin: Bool = false,
                zoneChosen: Bool = true, awaiting: Set<BundleID> = []) {
        self.enabled = enabled
        self.activeZone = activeZone
        self.utcOffsetSeconds = utcOffsetSeconds
        self.following = following
        self.attention = attention
        self.rows = rows
        self.appNames = appNames
        self.features = features
        self.startAtLogin = startAtLogin
        self.zoneChosen = zoneChosen
        self.awaiting = awaiting
    }
}

/// The status menu as a pure function of its input. The AppKit layer only draws what this returns,
/// so the whole menu can be tested, and printed by `zonecloak status`, without a Mac.
///
/// The state of a row is always expressed in text: macOS 27 hides menu item symbol images by default.
public enum MenuModel {

    public static func build(_ input: MenuInput, language: Language) -> [MenuItem] {
        func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String {
            Strings.text(key, language, parameters)
        }
        var items: [MenuItem] = []

        let how: StringKey = input.following ? .followingExit : (input.zoneChosen ? .fixedZone : .zoneNotChosen)
        // A zone that is its own offset ("UTC") is written once.
        let offset = ZoneCatalog.offsetLabel(seconds: input.utcOffsetSeconds)
        let zone = offset == input.activeZone ? input.activeZone : "\(input.activeZone) \(offset)"
        let header = "\(t(input.enabled ? .enabled : .disabled))    \(zone) · \(t(how))"
        items.append(MenuItem(kind: .header, title: header, command: .toggleEnabled))
        // One line each: a menu cuts a long title short in the middle, and these must stay readable.
        for kind in input.attention {
            items.append(MenuItem(kind: .note, title: "⚠ " + t(attentionKey(kind))))
        }
        items.append(.separator)

        if input.rows.isEmpty {
            items.append(MenuItem(kind: .note, title: t(.noApps)))
        }
        for row in input.rows {
            let name = input.appNames[row.bundleID] ?? row.bundleID
            if input.awaiting.contains(row.bundleID) {
                // Not running: the tool quit it and never reopened it. One click reopens it.
                items.append(MenuItem(kind: .appRow, title: "\(name)    \(t(.stateAwaitingAnswer))",
                                      trailingTitle: t(.wReopen), trailingCommand: .relaunch(row.bundleID)))
                continue
            }
            var title = "\(name)    \(stateText(row.status, language))"
            if row.pendingInstances > 0 {
                title += " · " + t(.morePending, ["count": String(row.pendingInstances)])
            }
            if row.externalInstances > 0 {
                title += " · " + t(.externalInstances, ["count": String(row.externalInstances)])
            }
            if row.keepWarmPaused {
                title += " · " + t(.keepWarmPaused)
            }
            var item = MenuItem(kind: .appRow, title: title)
            switch row.status {
            case .needsRelaunch, .paused, .stale:
                item.trailingTitle = t(.actionRestart)
                item.trailingCommand = .relaunch(row.bundleID)
            case .waitingQuit:
                item.trailingTitle = t(.actionCancel)
                item.trailingCommand = .cancelRelaunch(row.bundleID)
            case .notRunning:
                // Starting an app only makes sense when it has a rule.
                if row.target != nil {
                    item.trailingTitle = t(.actionLaunch)
                    item.trailingCommand = .launch(row.bundleID)
                }
            case .active, .ineffective, .relaunching, .unmanaged:
                // One instance is right and another is not: the restart is about that other one.
                if row.pendingInstances > 0 {
                    item.trailingTitle = t(.actionRestart)
                    item.trailingCommand = .relaunch(row.bundleID)
                }
            }
            items.append(item)
        }

        let pending = input.rows.filter { $0.status == .needsRelaunch || $0.status == .paused || $0.pendingInstances > 0 }.count
        if pending > 0 {
            items.append(MenuItem(kind: .action, title: t(.actionRestartAll, ["count": String(pending)]), command: .relaunchAll))
        }

        items.append(.separator)
        // Only what has something behind it in this build is offered.
        if input.features.contains(.window) { items.append(MenuItem(kind: .action, title: t(.menuOpenWindow), command: .openWindow)) }
        if input.features.contains(.zonePicker) { items.append(MenuItem(kind: .action, title: t(.menuZone), command: .openZone)) }
        if input.features.contains(.scope) { items.append(MenuItem(kind: .action, title: t(.menuScope), command: .openScope)) }
        if input.features.contains(.hardening) { items.append(MenuItem(kind: .action, title: t(.menuHardening), command: .openHardening)) }
        items.append(MenuItem(kind: .action, title: t(.menuDoctor), command: .openDoctor))
        if input.features.contains(.settings) { items.append(MenuItem(kind: .action, title: t(.menuSettings), command: .openSettings)) }
        if input.features.contains(.startAtLogin) {
            items.append(MenuItem(kind: .action, title: t(input.startAtLogin ? .cliLoginItemOn : .cliLoginItemOff), command: .toggleStartAtLogin))
        }
        items.append(MenuItem(kind: .action, title: t(.menuRestoreAll), command: .restoreAll))
        items.append(MenuItem(kind: .action, title: t(.menuQuit), command: .quit))
        return items
    }

    public static func stateText(_ status: AppStatus, _ language: Language) -> String {
        func t(_ key: StringKey) -> String { Strings.text(key, language) }
        switch status {
        case .notRunning: return t(.stateNotRunning)
        case .active(let evidence): return "\(t(.stateActive)) · \(t(evidenceKey(evidence)))"
        case .ineffective: return t(.stateIneffective)
        case .needsRelaunch: return t(.stateNeedsRelaunch)
        case .waitingQuit: return t(.stateWaitingQuit)
        case .relaunching: return t(.stateRelaunching)
        case .paused: return t(.statePaused)
        case .stale: return t(.stateStale)
        case .unmanaged: return t(.stateUnmanaged)
        }
    }

    static func evidenceKey(_ evidence: Evidence) -> StringKey {
        switch evidence {
        case .verified: return .evidenceVerified
        case .injected: return .evidenceInjected
        case .presumed: return .evidencePresumed
        case .native: return .evidenceNative
        }
    }

    static func attentionKey(_ kind: AttentionKind) -> StringKey {
        switch kind {
        case .zoneNotExit: return .attentionZoneNotExit
        case .homeNetwork: return .attentionHomeNetwork
        case .noLoginProtection: return .attentionNoLoginProtection
        case .ipv6Bypass: return .attentionIPv6Bypass
        case .wrongZoneRunning: return .attentionWrongZoneRunning
        }
    }

    /// The menu as lines of text, for snapshot tests and for `zonecloak status`.
    public static func render(_ items: [MenuItem]) -> [String] {
        items.map { item in
            switch item.kind {
            case .separator: return "---"
            case .header, .note, .action: return item.title + (item.keyEquivalent.map { "    ⌘" + $0.uppercased() } ?? "")
            case .appRow:
                if let trailing = item.trailingTitle { return "\(item.title)    [\(trailing)]" }
                return item.title
            }
        }
    }
}

/// The same information as the menu, for `zonecloak status --json`.
public struct StatusSnapshot: Equatable, Codable, Sendable {
    public struct App: Equatable, Codable, Sendable {
        public var bundleID: BundleID
        public var name: String
        public var state: String
        public var evidence: String?
        public var target: ZoneID?
        public var pendingInstances: Int
        public var externalInstances: Int
    }

    public var version: String
    public var enabled: Bool
    public var activeZone: ZoneID
    public var following: Bool
    public var attention: [AttentionKind]
    public var apps: [App]

    public init(version: String, input: MenuInput) {
        self.version = version
        enabled = input.enabled
        activeZone = input.activeZone
        following = input.following
        attention = input.attention
        apps = input.rows.map { row in
            var evidence: String?
            if case .active(let level) = row.status { evidence = level.rawValue }
            return App(bundleID: row.bundleID, name: input.appNames[row.bundleID] ?? row.bundleID,
                       state: StatusSnapshot.stateName(row.status), evidence: evidence, target: row.target,
                       pendingInstances: row.pendingInstances, externalInstances: row.externalInstances)
        }
    }

    /// Stable machine-readable names, independent of the display language.
    public static func stateName(_ status: AppStatus) -> String {
        switch status {
        case .notRunning: return "notRunning"
        case .active: return "active"
        case .ineffective: return "ineffective"
        case .needsRelaunch: return "needsRelaunch"
        case .waitingQuit: return "waitingQuit"
        case .relaunching: return "relaunching"
        case .paused: return "paused"
        case .stale: return "stale"
        case .unmanaged: return "unmanaged"
        }
    }
}

// MARK: - The 0.3.0 status menu

extension MenuModel {
    /// The most "what to do" lines the menu shows; the rest are in the window.
    static let adviceLines = 3

    /// The status menu (0.4.3): how the protection stands, as a header that is not a button; the
    /// first Issues, each opening the window at it, and how many more there are; Check Now and the
    /// switch; the window, Settings and About; and quitting, which asks first (`quitQuestion`):
    /// it turns protection off and unloads the LaunchAgent for this login. The LaunchAgent starts
    /// again at the next login. No zone is
    /// named here (0.4.2 keeps that).
    public static func build(_ input: WindowInput03) -> [MenuItem] {
        let language = input.language
        func t(_ key: StringKey, _ parameters: [String: String] = [:]) -> String { Strings.text(key, language, parameters) }
        let page = Page(input: input, ui: WindowUIState())
        let headline = ProtectionHeadline(input)
        var items = [MenuItem(kind: .header, title: t(headlineKey(headline))), .separator]
        // An Issue opens the window at it: more follows there, hence the ellipsis.
        let advice = headline == .notInstalled || headline == .nothingProtected ? [] : input.protection.whatToDo
        for item in advice.prefix(adviceLines) {
            let note = page.advice(item)
            items.append(MenuItem(kind: .action, title: (note.title ?? note.text) + "…", command: .openIssue(note.id)))
        }
        if advice.count > adviceLines {
            items.append(MenuItem(kind: .action, title: Strings.count(.menuMoreIssues_one, .menuMoreIssues_other, advice.count - adviceLines, language),
                                  command: .openWindow))
        }
        if !advice.isEmpty { items.append(.separator) }
        // What can be done from here: shown only when it can be.
        var controls: [MenuItem] = []
        // While a check by hand runs (0.4.4), "Checking…" in its place, with no command: drawn disabled.
        if page.menuCanCheck {
            controls.append(page.manualCheckRunning ? MenuItem(kind: .action, title: t(.exCheckingNow))
                                                    : MenuItem(kind: .action, title: t(.btnCheckNow), command: .checkNow))
        }
        if input.helperAnswers && !page.notInstalled {
            controls.append(input.protection.enabled
                ? MenuItem(kind: .action, title: t(.btnSwitchOffEllipsis), command: .setProtection(false))
                : MenuItem(kind: .action, title: t(.menuTurnOn), command: .setProtection(true)))
        }
        if !controls.isEmpty { items += controls + [.separator] }
        items.append(MenuItem(kind: .action, title: t(.menuOpenWindow), command: .openWindow))
        items.append(MenuItem(kind: .action, title: t(.menuSettings), command: .openSettings, keyEquivalent: ","))
        items.append(MenuItem(kind: .action, title: t(.abMenuItem), command: .showAbout))
        items.append(.separator)
        items.append(MenuItem(kind: .action, title: t(.wQuitButton), command: .quit, keyEquivalent: "q"))
        return items
    }

    static func headlineKey(_ headline: ProtectionHeadline) -> StringKey {
        switch headline {
        case .notInstalled: return .menuHeadNotInstalled
        case .helperSilent: return .menuHeadHelperSilent
        case .sessionEnding: return .menuHeadSessionEnding
        case .connecting: return .menuHeadConnecting
        case .off: return .menuHeadOff
        case .frozenByAgent: return .menuHeadAgent
        case .nothingProtected: return .menuHeadNothing
        case .frozen: return .menuHeadFrozen
        case .thawing: return .menuHeadThawing
        case .protected: return .menuHeadProtected
        }
    }

    /// The glyph's variant for the state (0.4.3). A check by hand under way (0.4.4) shows as busy,
    /// with the glyph of `.connecting`; stopped apps still show first.
    public static func statusState(_ input: WindowInput03) -> MenuStatusState {
        let headline = ProtectionHeadline(input)
        if headline.appsStopped { return .paused }
        if headline == .connecting || headline == .thawing || input.protection.manualCheck.running { return .connecting }
        if headline == .notInstalled || headline == .helperSilent { return .attention }
        return input.protection.whatToDo.isEmpty ? .normal : .attention
    }

    /// What the menu bar writes next to the glyph: "Paused" while the protected apps are stopped
    /// (that must be seen at a glance), and nothing else; the other states are the glyph's.
    public static func statusMark(_ input: WindowInput03) -> String {
        statusState(input) == .paused ? " " + Strings.text(.menuMarkFrozen, input.language) : ""
    }

    /// The question before the agent quits, from the menu or the app's own Quit: the same one the
    /// window asks in the same state (a copy that is not installed is not started again by the
    /// system, and is not told that it is).
    public static func quitQuestion(_ input: WindowInput03) -> (title: String, text: String, quit: String, cancel: String) {
        let language = input.language
        return (Strings.text(.wConfirmQuitTitle, language), Page(input: input, ui: WindowUIState()).quitQuestionText,
                Strings.text(.menuQuit, language), Strings.text(.actionCancel, language))
    }

    /// The same question for a caller that knows the language only: as an installed copy is asked.
    public static func quitQuestion(language: Language) -> (title: String, text: String, quit: String, cancel: String) {
        (Strings.text(.wConfirmQuitTitle, language), Strings.text(.confirmQuitText3, language), Strings.text(.menuQuit, language),
         Strings.text(.actionCancel, language))
    }
}

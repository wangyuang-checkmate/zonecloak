import Foundation

// Everything the main window shows, as plain values. `WindowModel` builds a `WindowContent` from
// the state of the tool; the views draw it and nothing else. Every control is one value with a
// stable identifier, a title and an action, so that which button does what is decided, and
// tested, here.

/// How much a line wants to be looked at. Always said in text as well; colour only adds to it.
public enum Tone: String, Equatable, Sendable {
    case neutral
    case good
    case attention
    case problem
    case busy
}

public struct ActionItem: Equatable, Sendable, Identifiable {
    public enum Style: String, Equatable, Sendable {
        case normal
        /// The one thing the page suggests doing.
        case prominent
        /// Loses something: asks first.
        case destructive
    }

    public var id: String
    public var title: String
    public var action: WindowAction
    public var style: Style
    public var enabled: Bool

    public init(id: String, title: String, action: WindowAction, style: Style = .normal, enabled: Bool = true) {
        self.id = id
        self.title = title
        self.action = action
        self.style = style
        self.enabled = enabled
    }
}

public struct ToggleItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var detail: String?
    public var isOn: Bool
    public var enabled: Bool
    /// What switching it on, and off, does.
    public var turnOn: WindowAction
    public var turnOff: WindowAction

    public init(id: String, title: String, detail: String? = nil, isOn: Bool, enabled: Bool = true,
                turnOn: WindowAction, turnOff: WindowAction) {
        self.id = id
        self.title = title
        self.detail = detail
        self.isOn = isOn
        self.enabled = enabled
        self.turnOn = turnOn
        self.turnOff = turnOff
    }

    /// What a click does now.
    public var action: WindowAction { isOn ? turnOff : turnOn }
}

public struct ChoiceOption: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var action: WindowAction

    public init(id: String, title: String, action: WindowAction) {
        self.id = id
        self.title = title
        self.action = action
    }
}

/// One of several, shown as a pop-up menu.
public struct ChoiceItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var options: [ChoiceOption]
    /// The `id` of the option that is in force.
    public var selected: String
    public var enabled: Bool

    public init(id: String, title: String, options: [ChoiceOption], selected: String, enabled: Bool = true) {
        self.id = id
        self.title = title
        self.options = options
        self.selected = selected
        self.enabled = enabled
    }
}

/// A paragraph, possibly with buttons: an explanation, a thing that wants attention, a question.
public struct NoteItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var tone: Tone
    public var title: String?
    public var text: String
    public var actions: [ActionItem]

    public init(id: String, tone: Tone = .neutral, title: String? = nil, text: String, actions: [ActionItem] = []) {
        self.id = id
        self.tone = tone
        self.title = title
        self.text = text
        self.actions = actions
    }
}

/// One app: how it stands, what can be set for it, and what can be done about it.
public struct AppItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var bundleID: BundleID
    public var name: String
    /// Where the app is, for its icon; `nil` when it is not installed.
    public var path: String?
    public var status: String
    public var tone: Tone
    /// A second line: why it is in this state, or what the setting means here.
    public var detail: String?
    /// Settings of this app alone, each a switch.
    public var toggles: [ToggleItem]
    /// Something to know about the app that is not its state ("it cannot be changed now").
    public var note: String?
    public var actions: [ActionItem]

    public init(id: String, bundleID: BundleID, name: String, path: String? = nil, status: String, tone: Tone = .neutral,
                detail: String? = nil, toggles: [ToggleItem] = [], note: String? = nil, actions: [ActionItem] = []) {
        self.id = id
        self.bundleID = bundleID
        self.name = name
        self.path = path
        self.status = status
        self.tone = tone
        self.detail = detail
        self.toggles = toggles
        self.note = note
        self.actions = actions
    }
}

/// A zone that can be chosen with one click.
public struct ZoneItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var detail: String
    public var selected: Bool
    public var enabled: Bool
    public var action: WindowAction
    /// The zone itself, for its local time next to it (0.4.2).
    public var zone: ZoneID?

    public init(id: String, title: String, detail: String, selected: Bool = false, enabled: Bool = true, action: WindowAction,
                zone: ZoneID? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.selected = selected
        self.enabled = enabled
        self.action = action
        self.zone = zone
    }
}

/// One line of a list of things that passed, failed or are still to do.
public struct CheckLine: Equatable, Sendable, Identifiable {
    public enum Mark: String, Equatable, Sendable {
        case pass
        case fail
        case unknown
        case skipped
        case info
        /// Something to look at that is not a failure.
        case attention
        case done
        case todo
    }

    public var id: String
    public var mark: Mark
    /// The mark in words ("PASS"), for the text form and for readers that do not show the symbol.
    public var markText: String
    public var text: String
    public var detail: String?
    public var action: ActionItem?

    public init(id: String, mark: Mark, markText: String, text: String, detail: String? = nil, action: ActionItem? = nil) {
        self.id = id
        self.mark = mark
        self.markText = markText
        self.text = text
        self.detail = detail
        self.action = action
    }
}

public struct SearchItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var field: SearchField
    public var placeholder: String
    public var text: String

    public init(id: String, field: SearchField, placeholder: String, text: String) {
        self.id = id
        self.field = field
        self.placeholder = placeholder
        self.text = text
    }
}

public struct ValueItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var value: String
    public var action: ActionItem?
    /// The zone the value names, if it names one: the window shows its local time with it (0.4.2).
    public var zone: ZoneID?

    public init(id: String, label: String, value: String, action: ActionItem? = nil, zone: ZoneID? = nil) {
        self.id = id
        self.label = label
        self.value = value
        self.action = action
        self.zone = zone
    }
}

/// Text to read and copy as it is (the self-check report).
public struct TextItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

public enum WindowRow: Equatable, Sendable, Identifiable {
    case note(NoteItem)
    case actions(id: String, [ActionItem])
    case toggle(ToggleItem)
    case choice(ChoiceItem)
    case app(AppItem)
    case zone(ZoneItem)
    case check(CheckLine)
    case search(SearchItem)
    case value(ValueItem)
    case text(TextItem)
    /// Something is under way.
    case progress(id: String, text: String)

    public var id: String {
        switch self {
        case .note(let item): return item.id
        case .actions(let id, _): return id
        case .toggle(let item): return item.id
        case .choice(let item): return item.id
        case .app(let item): return item.id
        case .zone(let item): return item.id
        case .check(let item): return item.id
        case .search(let item): return item.id
        case .value(let item): return item.id
        case .text(let item): return item.id
        case .progress(let id, _): return id
        }
    }
}

public struct WindowSection: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String?
    public var rows: [WindowRow]
    public var footnote: String?
    /// The section is the page's status card: drawn as the hero, with `WindowContent.status` (0.4.2).
    public var hero: Bool

    public init(id: String, title: String? = nil, rows: [WindowRow], footnote: String? = nil, hero: Bool = false) {
        self.id = id
        self.title = title
        self.rows = rows
        self.footnote = footnote
        self.hero = hero
    }
}

public struct NavItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var page: WindowPage
    public var title: String
    /// A short mark next to the title ("2", "!") when the page has something waiting.
    public var badge: String?
    public var selected: Bool

    public init(id: String, page: WindowPage, title: String, badge: String? = nil, selected: Bool = false) {
        self.id = id
        self.page = page
        self.title = title
        self.badge = badge
        self.selected = selected
    }
}

/// The outcome of the last thing that was asked for, at the bottom of the window.
public struct MessageItem: Equatable, Sendable {
    public var text: String
    public var tone: Tone
    public var dismiss: ActionItem

    public init(text: String, tone: Tone, dismiss: ActionItem) {
        self.text = text
        self.tone = tone
        self.dismiss = dismiss
    }
}

/// A question that has to be answered before the action is carried out.
public struct ConfirmationItem: Equatable, Sendable {
    public var title: String
    public var text: String
    public var confirm: ActionItem
    public var cancel: ActionItem

    public init(title: String, text: String, confirm: ActionItem, cancel: ActionItem) {
        self.title = title
        self.text = text
        self.confirm = confirm
        self.cancel = cancel
    }
}

public struct WindowContent: Equatable, Sendable {
    public var windowTitle: String
    public var page: WindowPage
    public var navigation: [NavItem]
    public var heading: String
    public var subheading: String?
    /// Above the page, whichever page it is.
    public var banners: [NoteItem]
    public var sections: [WindowSection]
    public var message: MessageItem?
    public var confirmation: ConfirmationItem?
    /// How the protection stands, in short, on every page (the sidebar's pill, the Overview's hero).
    public var status: StatusSummary?

    public init(windowTitle: String = "ZoneCloak", page: WindowPage, navigation: [NavItem], heading: String, subheading: String? = nil,
                banners: [NoteItem] = [], sections: [WindowSection], message: MessageItem? = nil,
                confirmation: ConfirmationItem? = nil, status: StatusSummary? = nil) {
        self.windowTitle = windowTitle
        self.page = page
        self.navigation = navigation
        self.heading = heading
        self.subheading = subheading
        self.banners = banners
        self.sections = sections
        self.message = message
        self.confirmation = confirmation
        self.status = status
    }

    /// One thing in the window that can be clicked.
    public struct Control: Equatable, Sendable {
        public var id: String
        public var title: String
        public var action: WindowAction
        public var enabled: Bool
    }

    /// Every control that can be used right now, in the order of the page. While a confirmation
    /// is showing, only its two buttons can: it covers the rest.
    public var controls: [Control] {
        func control(_ item: ActionItem) -> Control {
            Control(id: item.id, title: item.title, action: item.action, enabled: item.enabled)
        }
        if let question = confirmation { return [control(question.confirm), control(question.cancel)] }
        var found: [Control] = navigation.map { Control(id: $0.id, title: $0.title, action: .go($0.page), enabled: true) }
        func add(_ note: NoteItem) { found.append(contentsOf: note.actions.map(control)) }
        banners.forEach(add)
        for row in sections.flatMap(\.rows) {
            switch row {
            case .note(let note): add(note)
            case .actions(_, let items): found.append(contentsOf: items.map(control))
            case .toggle(let item):
                found.append(Control(id: item.id, title: item.title, action: item.action, enabled: item.enabled))
            case .choice(let item):
                found.append(contentsOf: item.options.map { Control(id: $0.id, title: $0.title, action: $0.action, enabled: item.enabled) })
            case .app(let item):
                for toggle in item.toggles {
                    found.append(Control(id: toggle.id, title: toggle.title, action: toggle.action, enabled: toggle.enabled))
                }
                found.append(contentsOf: item.actions.map(control))
            case .zone(let item):
                found.append(Control(id: item.id, title: item.title, action: item.action, enabled: item.enabled))
            case .check(let item):
                if let action = item.action { found.append(control(action)) }
            case .value(let item):
                if let action = item.action { found.append(control(action)) }
            case .search, .text, .progress:
                break
            }
        }
        if let message = message { found.append(control(message.dismiss)) }
        return found
    }

    public func control(_ id: String) -> Control? {
        controls.first { $0.id == id }
    }

    /// The page as lines of text: what the tests compare, and what `debug dump` prints.
    public func render() -> [String] {
        func button(_ item: ActionItem) -> String { item.enabled ? "[\(item.title)]" : "[\(item.title) —]" }
        func buttons(_ items: [ActionItem]) -> String { items.map(button).joined(separator: " ") }
        func choice(_ item: ChoiceItem) -> String {
            // Every option is named (each can be pressed); the one in force stands in brackets.
            let options = item.options.map { $0.id == item.selected ? "<\($0.title)>" : $0.title }
            return "\(item.title): " + options.joined(separator: " | ") + (item.enabled ? "" : " —")
        }
        func toggle(_ item: ToggleItem) -> String {
            "(\(item.isOn ? "on" : "off")) \(item.title)" + (item.enabled ? "" : " —")
        }
        func note(_ item: NoteItem) -> [String] {
            var lines: [String] = []
            let mark: String
            switch item.tone {
            case .attention: mark = "! "
            case .problem: mark = "!! "
            case .good: mark = "+ "
            case .busy: mark = "… "
            case .neutral: mark = ""
            }
            if let title = item.title { lines.append(mark + title) }
            lines.append((item.title == nil ? mark : "  ") + item.text)
            if !item.actions.isEmpty { lines.append("  " + buttons(item.actions)) }
            return lines
        }

        var lines: [String] = []
        lines.append(navigation.map { item in
            let name = item.badge.map { "\(item.title) (\($0))" } ?? item.title
            return item.selected ? "[\(name)]" : name
        }.joined(separator: " | "))
        lines.append("# " + heading)
        if let subheading = subheading { lines.append(subheading) }
        for banner in banners { lines.append(contentsOf: note(banner)) }
        for section in sections {
            lines.append("")
            if let title = section.title { lines.append("## " + title) }
            if section.hero, let status = status { lines.append(status.rendered) }
            for row in section.rows {
                switch row {
                case .note(let item):
                    lines.append(contentsOf: note(item))
                case .actions(_, let items):
                    lines.append(buttons(items))
                case .toggle(let item):
                    lines.append(toggle(item))
                    if let detail = item.detail { lines.append("  " + detail) }
                case .choice(let item):
                    lines.append(choice(item))
                case .app(let item):
                    lines.append(item.status.isEmpty ? item.name : "\(item.name): \(item.status)")
                    if let detail = item.detail { lines.append("  " + detail) }
                    for switchItem in item.toggles {
                        lines.append("  " + toggle(switchItem))
                        if let detail = switchItem.detail { lines.append("    " + detail) }
                    }
                    if let note = item.note { lines.append("  ! " + note) }
                    if !item.actions.isEmpty { lines.append("  " + buttons(item.actions)) }
                case .zone(let item):
                    lines.append("\(item.selected ? "(•)" : "( )") \(item.title)  \(item.detail)" + (item.enabled ? "" : " —"))
                case .check(let item):
                    var line = "[\(item.markText)] \(item.text)"
                    if let action = item.action { line += "  " + button(action) }
                    lines.append(line)
                    if let detail = item.detail { lines.append("  " + detail) }
                case .search(let item):
                    lines.append("{\(item.text.isEmpty ? item.placeholder : item.text)}")
                case .value(let item):
                    lines.append("\(item.label): \(item.value)" + (item.action.map { "  " + button($0) } ?? ""))
                case .text(let item):
                    lines.append(contentsOf: item.text.split(separator: "\n", omittingEmptySubsequences: false).map { "| " + $0 })
                case .progress(_, let text):
                    lines.append("… " + text)
                }
            }
            if let footnote = section.footnote { lines.append("  (" + footnote + ")") }
        }
        if let message = message {
            lines.append("")
            lines.append("= \(message.text)  " + button(message.dismiss))
        }
        if let question = confirmation {
            lines.append("")
            lines.append("? " + question.title)
            lines.append("  " + question.text)
            lines.append("  " + button(question.confirm) + " " + button(question.cancel))
        }
        return lines
    }
}

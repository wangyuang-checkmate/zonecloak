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
        /// A quiet way out, drawn without a bezel (0.4.3): "Turn Off Protection…" at the end of
        /// the Issues, "Review…" in a banner.
        case borderless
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
    /// Where the view draws it (0.4.3).
    public enum Placement: String, Equatable, Sendable {
        /// A switch at the trailing end of its own row (Settings).
        case row
        /// The leading checkbox of an app row: the app is ticked to be added (the Add Apps sheet,
        /// the Overview's suggestions).
        case checkbox
        /// Inside the ⓘ popover of the row it belongs to, and in that row's context menu, never on
        /// the row itself: a setting of a protected app ("Include helper processes").
        case info
    }

    public var id: String
    public var title: String
    public var detail: String?
    public var isOn: Bool
    public var enabled: Bool
    /// What switching it on, and off, does.
    public var turnOn: WindowAction
    public var turnOff: WindowAction
    /// The longer explanation behind an ⓘ next to it (0.4.3); `nil` for none.
    public var info: String?
    public var placement: Placement
    /// What the text form (`WindowContent.render`, `debug dump`) prints in place of `title`, for a
    /// title that is the user's own and never leaves the window: a saved network's name (0.4.5)
    /// is "Network 1" there. `nil`: the title.
    public var dumpTitle: String?

    public init(id: String, title: String, detail: String? = nil, isOn: Bool, enabled: Bool = true,
                turnOn: WindowAction, turnOff: WindowAction, info: String? = nil, placement: Placement = .row,
                dumpTitle: String? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.isOn = isOn
        self.enabled = enabled
        self.turnOn = turnOn
        self.turnOff = turnOff
        self.info = info
        self.placement = placement
        self.dumpTitle = dumpTitle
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
    /// The longer explanation behind an ⓘ next to it (0.4.3); `nil` for none.
    public var info: String?

    public init(id: String, title: String, options: [ChoiceOption], selected: String, enabled: Bool = true, info: String? = nil) {
        self.id = id
        self.title = title
        self.options = options
        self.selected = selected
        self.enabled = enabled
        self.info = info
    }
}

/// A paragraph, possibly with buttons: an explanation, a thing that wants attention, a question.
public struct NoteItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var tone: Tone
    public var title: String?
    public var text: String
    public var actions: [ActionItem]
    /// The longer explanation behind an ⓘ (0.4.3): the full text of a piece of advice, a path in
    /// System Settings. `nil` for none.
    public var info: String?
    /// More of the same row, folded away (0.4.3): an Issue's secondary buttons ("Copy Install
    /// Command"), the notes of a banner (shown in a sheet). Its controls count as the page's.
    public var details: DisclosureItem?

    public init(id: String, tone: Tone = .neutral, title: String? = nil, text: String, actions: [ActionItem] = [],
                info: String? = nil, details: DisclosureItem? = nil) {
        self.id = id
        self.tone = tone
        self.title = title
        self.text = text
        self.actions = actions
        self.info = info
        self.details = details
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
    /// The longer explanation behind the row's ⓘ (0.4.3); `nil` for none. The row's toggles placed
    /// `.info` are drawn in the same popover, under it.
    public var info: String?
    /// A small secondary mark after the name (0.4.3): "+ helper processes" while the app's
    /// helper processes are paused with it. `nil` for none.
    public var marker: String?

    public init(id: String, bundleID: BundleID, name: String, path: String? = nil, status: String, tone: Tone = .neutral,
                detail: String? = nil, toggles: [ToggleItem] = [], note: String? = nil, actions: [ActionItem] = [], info: String? = nil,
                marker: String? = nil) {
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
        self.info = info
        self.marker = marker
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
    /// The detail and the action are folded behind a disclosure chevron on the line, closed until
    /// opened (0.4.3, the Privacy Check page); otherwise they are shown under the text.
    public var expandable: Bool

    public init(id: String, mark: Mark, markText: String, text: String, detail: String? = nil, action: ActionItem? = nil,
                expandable: Bool = false) {
        self.id = id
        self.mark = mark
        self.markText = markText
        self.text = text
        self.detail = detail
        self.action = action
        self.expandable = expandable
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
    /// The longer explanation behind an ⓘ next to the value (0.4.3); `nil` for none.
    public var info: String?
    /// A second line under the value, smaller and secondary (0.4.3): "Asia/Tokyo · GMT+9" under
    /// the city. `nil` for none.
    public var detail: String?

    public init(id: String, label: String, value: String, action: ActionItem? = nil, zone: ZoneID? = nil, info: String? = nil,
                detail: String? = nil) {
        self.id = id
        self.label = label
        self.value = value
        self.action = action
        self.zone = zone
        self.info = info
        self.detail = detail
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

/// Rows folded under a title (0.4.3): "Details" under the Connection group, the secondary buttons
/// of an Issue, the notes of a banner. The rows are part of the page whether or not they are
/// shown: their controls are in `WindowContent.controls` either way, and the text form lists them.
public struct DisclosureItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var rows: [WindowRow]
    /// Whether it starts open. The view may remember what the user did with it.
    public var expanded: Bool

    public init(id: String, title: String, rows: [WindowRow], expanded: Bool = false) {
        self.id = id
        self.title = title
        self.rows = rows
        self.expanded = expanded
    }
}

/// One line that sums something up and leads to it (0.4.3): "Privacy Fixes · 5 of 6 applied ›".
/// What it leads to is `rows` (shown in place when `expanded`, else behind the chevron: a sheet or
/// a popover), or `action` where it leads elsewhere (another page).
public struct SummaryItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var value: String
    /// How the summed-up things stand, for the symbol next to the value; `.neutral` for none.
    public var tone: Tone
    /// Where a click leads when it leads somewhere else; `nil` when it opens `rows`.
    public var action: ActionItem?
    /// What the line stands for. Their controls are the page's, shown or not.
    public var rows: [WindowRow]
    /// Shown open, in place: something in it wants attention.
    public var expanded: Bool

    public init(id: String, label: String, value: String, tone: Tone = .neutral, action: ActionItem? = nil, rows: [WindowRow] = [],
                expanded: Bool = false) {
        self.id = id
        self.label = label
        self.value = value
        self.tone = tone
        self.action = action
        self.rows = rows
        self.expanded = expanded
    }
}

/// The "+ / −" under a list (0.4.3, the Login Items pattern). "+" is one action; "−" acts on the
/// selected row: `remove` pairs each row that can be removed (by `rowID`, the `AppItem.id`) with
/// the action that removes it, so the view enables "−" only when the selected row has one.
public struct ListFooterItem: Equatable, Sendable, Identifiable {
    public struct Removal: Equatable, Sendable {
        public var rowID: String
        public var action: ActionItem

        public init(rowID: String, action: ActionItem) {
            self.rowID = rowID
            self.action = action
        }
    }

    public var id: String
    public var add: ActionItem?
    public var remove: [Removal]

    public init(id: String, add: ActionItem? = nil, remove: [Removal] = []) {
        self.id = id
        self.add = add
        self.remove = remove
    }

    /// The action "−" carries out for a row, when that row can be removed.
    public func removal(for rowID: String) -> ActionItem? {
        remove.first { $0.rowID == rowID }?.action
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
    /// Rows folded under a title (0.4.3).
    case disclosure(DisclosureItem)
    /// A line that sums something up and leads to it (0.4.3).
    case summary(SummaryItem)
    /// The "+ / −" under a list (0.4.3).
    case listFooter(ListFooterItem)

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
        case .disclosure(let item): return item.id
        case .summary(let item): return item.id
        case .listFooter(let item): return item.id
        }
    }

    /// The row and every row folded inside it, in the order of the page.
    public var flattened: [WindowRow] {
        switch self {
        case .disclosure(let item): return [self] + item.rows.flatMap(\.flattened)
        case .summary(let item): return [self] + item.rows.flatMap(\.flattened)
        case .note(let item): return [self] + (item.details?.rows.flatMap(\.flattened) ?? [])
        default: return [self]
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
    /// The section is drawn in a sheet over the page, not on it (0.4.3): the Add Apps sheet, the
    /// uninstall command. It is shown while `WindowContent.sheet` names it (`WindowAction.showSheet`).
    /// Its controls are the page's either way, shown or not.
    public var sheet: Bool

    public init(id: String, title: String? = nil, rows: [WindowRow], footnote: String? = nil, hero: Bool = false, sheet: Bool = false) {
        self.id = id
        self.title = title
        self.rows = rows
        self.footnote = footnote
        self.hero = hero
        self.sheet = sheet
    }

    /// Every row of the section, folded ones included (`WindowRow.flattened`).
    public var allRows: [WindowRow] { rows.flatMap(\.flattened) }
}

/// The Overview's status header (0.4.3, r6-6 §1.1): one plain header in every state, with no fill.
/// A symbol for `kind`, the title, one line under it, and at its trailing end either one button or,
/// while protected with a verified VPN location, a clock of that zone.
public struct StatusHeader: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable, CaseIterable {
        /// Everything is in order: `checkmark.shield.fill`, green.
        case protected
        /// Protected, with something to do ("Protected · 1 Issue"), or a state that wants a look:
        /// `exclamationmark.triangle.fill`, orange.
        case attention
        /// The protected apps are paused: `pause.circle.fill`, red.
        case paused
        /// Protection is off: `shield.slash`, secondary.
        case off
        /// Something is under way (the helper is being reached, the apps resume): a small spinner.
        case connecting
        /// ZoneCloak cannot protect anything as it stands (not installed, the helper is not
        /// responding): `exclamationmark.triangle.fill`, red.
        case problem
    }

    /// The zone of the clock: its identifier for the local time, and its city in the window's language.
    public struct Clock: Equatable, Sendable {
        public var zone: ZoneID
        public var city: String

        public init(zone: ZoneID, city: String) {
            self.zone = zone
            self.city = city
        }
    }

    public var kind: Kind
    public var title: String
    /// One line.
    public var subtitle: String?
    /// The one button; `nil` for none. Never together with `clock`.
    public var action: ActionItem?
    /// Shown only while protected with a verified VPN location.
    public var clock: Clock?
    /// The longer explanation behind an ⓘ next to the subtitle; `nil` for none.
    public var info: String?

    public init(kind: Kind, title: String, subtitle: String? = nil, action: ActionItem? = nil, clock: Clock? = nil, info: String? = nil) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.action = action
        self.clock = clock
        self.info = info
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
    /// The Overview's status header (0.4.3), above its sections; `nil` on the other pages.
    public var header: StatusHeader?
    /// The `id` of the section (one with `sheet`) that is showing as a sheet now; `nil` for none.
    public var sheet: String?

    public init(windowTitle: String = "ZoneCloak", page: WindowPage, navigation: [NavItem], heading: String, subheading: String? = nil,
                banners: [NoteItem] = [], sections: [WindowSection], message: MessageItem? = nil,
                confirmation: ConfirmationItem? = nil, status: StatusSummary? = nil, header: StatusHeader? = nil, sheet: String? = nil) {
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
        self.header = header
        self.sheet = sheet
    }

    /// Every row of the page, folded ones included, in the order of the page.
    public var allRows: [WindowRow] { sections.flatMap(\.allRows) }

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
        func toggle(_ item: ToggleItem) -> Control {
            Control(id: item.id, title: item.dumpTitle ?? item.title, action: item.action, enabled: item.enabled)
        }
        func add(_ rows: [WindowRow]) {
            for row in rows {
                switch row {
                case .note(let note):
                    found.append(contentsOf: note.actions.map(control))
                    if let details = note.details { add(details.rows) }
                case .actions(_, let items): found.append(contentsOf: items.map(control))
                case .toggle(let item): found.append(toggle(item))
                case .choice(let item):
                    found.append(contentsOf: item.options.map { Control(id: $0.id, title: $0.title, action: $0.action, enabled: item.enabled) })
                case .app(let item):
                    found.append(contentsOf: item.toggles.map(toggle))
                    found.append(contentsOf: item.actions.map(control))
                case .zone(let item):
                    found.append(Control(id: item.id, title: item.title, action: item.action, enabled: item.enabled))
                case .check(let item):
                    if let action = item.action { found.append(control(action)) }
                case .value(let item):
                    if let action = item.action { found.append(control(action)) }
                case .disclosure(let item):
                    add(item.rows)
                case .summary(let item):
                    if let action = item.action { found.append(control(action)) }
                    add(item.rows)
                case .listFooter(let item):
                    if let action = item.add { found.append(control(action)) }
                    found.append(contentsOf: item.remove.map { control($0.action) })
                case .search, .text, .progress:
                    break
                }
            }
        }
        add(banners.map { .note($0) })
        if let action = header?.action { found.append(control(action)) }
        for section in sections { add(section.rows) }
        if let message = message { found.append(control(message.dismiss)) }
        return found
    }

    public func control(_ id: String) -> Control? {
        controls.first { $0.id == id }
    }

    /// The page as lines of text: what the tests compare, and what `debug dump` prints.
    ///
    /// Line by line: "# " the page, "~ " the status header ("~ kind: title", with "  @ city (zone)"
    /// for its clock), "## " a section, "! " / "!! " / "+ " / "… " a note by its tone, "[x]" a
    /// button ("[x —]" disabled), "(on) " / "(off) " a switch, "[Word] " a check line, "> " rows
    /// folded under a title (their lines follow, indented), "label · value ›" a summary line
    /// ("⌄" when shown open), "+ [..]" / "− row: [..]" a list's footer, "(i) " the text behind an
    /// ⓘ, "| " text to copy, "= " the last message, "? " a question.
    public func render() -> [String] {
        func button(_ item: ActionItem) -> String { item.enabled ? "[\(item.title)]" : "[\(item.title) —]" }
        func buttons(_ items: [ActionItem]) -> String { items.map(button).joined(separator: " ") }
        func choice(_ item: ChoiceItem) -> String {
            // Every option is named (each can be pressed); the one in force stands in brackets.
            let options = item.options.map { $0.id == item.selected ? "<\($0.title)>" : $0.title }
            return "\(item.title): " + options.joined(separator: " | ") + (item.enabled ? "" : " —")
        }
        func toggle(_ item: ToggleItem) -> String {
            "(\(item.isOn ? "on" : "off")) \(item.dumpTitle ?? item.title)" + (item.enabled ? "" : " —")
        }
        /// Text of several lines, each under the one before.
        func indented(_ text: String, _ indent: String) -> [String] {
            text.split(separator: "\n", omittingEmptySubsequences: false).map { indent + $0 }
        }
        /// The text behind an ⓘ, under what it belongs to.
        func info(_ text: String?, _ indent: String) -> [String] {
            guard let text = text else { return [] }
            return text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { index, line in
                indent + (index == 0 ? "(i) " : "    ") + line
            }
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
            lines.append(contentsOf: info(item.info, "  "))
            if !item.actions.isEmpty { lines.append("  " + buttons(item.actions)) }
            if let details = item.details { lines.append(contentsOf: disclosure(details).map { "  " + $0 }) }
            return lines
        }
        func disclosure(_ item: DisclosureItem) -> [String] {
            ["> " + item.title] + rendered(item.rows).map { "  " + $0 }
        }
        func rendered(_ list: [WindowRow]) -> [String] {
            var lines: [String] = []
            for row in list {
                switch row {
                case .note(let item):
                    lines.append(contentsOf: note(item))
                case .actions(_, let items):
                    lines.append(buttons(items))
                case .toggle(let item):
                    lines.append(toggle(item))
                    if let detail = item.detail { lines.append("  " + detail) }
                    lines.append(contentsOf: info(item.info, "  "))
                case .choice(let item):
                    lines.append(choice(item))
                    lines.append(contentsOf: info(item.info, "  "))
                case .app(let item):
                    let name = item.name + (item.marker.map { "  " + $0 } ?? "")
                    lines.append(item.status.isEmpty ? name : "\(name): \(item.status)")
                    if let detail = item.detail { lines.append("  " + detail) }
                    lines.append(contentsOf: info(item.info, "  "))
                    // A switch in the ⓘ popover is listed under the popover's text.
                    for switchItem in item.toggles {
                        let indent = switchItem.placement == .info ? "    " : "  "
                        lines.append(indent + toggle(switchItem))
                        if let detail = switchItem.detail { lines.append(indent + "  " + detail) }
                        lines.append(contentsOf: info(switchItem.info, indent + "  "))
                    }
                    if let note = item.note { lines.append("  ! " + note) }
                    if !item.actions.isEmpty { lines.append("  " + buttons(item.actions)) }
                case .zone(let item):
                    lines.append("\(item.selected ? "(•)" : "( )") \(item.title)  \(item.detail)" + (item.enabled ? "" : " —"))
                case .check(let item):
                    var line = "[\(item.markText)] \(item.text)"
                    if let action = item.action { line += "  " + button(action) }
                    lines.append(line)
                    if let detail = item.detail { lines.append(contentsOf: indented(detail, "  ")) }
                case .search(let item):
                    lines.append("{\(item.text.isEmpty ? item.placeholder : item.text)}")
                case .value(let item):
                    lines.append("\(item.label): \(item.value)" + (item.action.map { "  " + button($0) } ?? ""))
                    if let detail = item.detail { lines.append("  " + detail) }
                    lines.append(contentsOf: info(item.info, "  "))
                case .text(let item):
                    lines.append(contentsOf: item.text.split(separator: "\n", omittingEmptySubsequences: false).map { "| " + $0 })
                case .progress(_, let text):
                    lines.append("… " + text)
                case .disclosure(let item):
                    lines.append(contentsOf: disclosure(item))
                case .summary(let item):
                    lines.append(item.label + (item.value.isEmpty ? "" : " · " + item.value) + " " + (item.expanded ? "⌄" : "›")
                                 + (item.action.map { "  " + button($0) } ?? ""))
                    lines.append(contentsOf: rendered(item.rows).map { "  " + $0 })
                case .listFooter(let item):
                    lines.append("+ " + (item.add.map(button) ?? "—"))
                    for removal in item.remove { lines.append("− \(removal.rowID): " + button(removal.action)) }
                }
            }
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
        if let header = header {
            lines.append("")
            lines.append("~ \(header.kind.rawValue): \(header.title)" + (header.clock.map { "  @ \($0.city) (\($0.zone))" } ?? ""))
            if let subtitle = header.subtitle { lines.append("  " + subtitle) }
            lines.append(contentsOf: info(header.info, "  "))
            if let action = header.action { lines.append("  " + button(action)) }
        }
        for section in sections {
            lines.append("")
            if let title = section.title {
                // A sheet is said as one, and whether it is showing.
                let sheet = section.sheet ? (self.sheet == section.id ? " (sheet, open)" : " (sheet)") : ""
                lines.append("## " + title + sheet)
            }
            if section.hero, let status = status { lines.append(status.rendered) }
            lines.append(contentsOf: rendered(section.rows))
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

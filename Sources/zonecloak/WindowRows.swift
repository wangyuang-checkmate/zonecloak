import AppKit
import SwiftUI
import ZCCore

// The rows of a group (0.4.3), one view per kind of `WindowRow`. Labels on the left in the label
// colour, values on the right in the secondary colour, controls at the end; second lines are
// captions. A state is a 14-point symbol in its colour, aligned to the title's first baseline,
// and a word only where the symbol alone would be ambiguous.

struct RowView: View {
    let row: WindowRow
    /// The button that copies a command, drawn in the command's row.
    var copy: ActionItem? = nil
    /// Buttons that sit at the end of a value's row.
    var trailing: [ActionItem] = []
    /// What "−" does for this row (an app of the protected list), for its context menu.
    var removal: ActionItem? = nil
    let send: Send

    var body: some View {
        switch row {
        case .note(let item):
            if EmptyStateView.handles(item) {
                EmptyStateView(item: item, send: send)
                    .rowPadding()
            } else {
                NoteRow(item: item, send: send)
                    .rowPadding()
            }
        case .actions(_, let items):
            ActionsRow(items: items, send: send)
                .rowPadding()
        case .toggle(let item):
            ToggleRow(item: item, send: send)
                .rowPadding()
        case .choice(let item):
            ChoiceRow(item: item, send: send)
                .rowPadding()
        case .app(let item):
            if let pick = item.isPicked {
                PickAppRow(item: item, pick: pick, send: send)
                    .rowPadding()
            } else {
                AppRow(item: item, removal: removal, send: send)
                    .rowPadding()
            }
        case .zone(let item):
            ZoneRow(item: item, send: send)
                .rowPadding()
        case .check(let item):
            CheckRow(item: item, send: send)
                .rowPadding()
        case .search(let item):
            SearchRow(item: item, send: send)
                .rowPadding()
        case .value(let item):
            ValueRow(item: item, trailing: trailing, send: send)
                .rowPadding()
        case .text(let item):
            CommandBox(item: item, copy: copy, send: send)
                .rowPadding()
        case .progress(_, let text):
            ProgressRow(text: text)
                .rowPadding()
        case .disclosure(let item):
            FoldRow(id: item.id, label: item.title, value: "", tone: .neutral, rows: item.rows, startsOpen: item.expanded,
                    action: nil, send: send)
        case .summary(let item):
            FoldRow(id: item.id, label: item.label, value: item.value, tone: item.tone, rows: item.rows, startsOpen: item.expanded,
                    action: item.action, send: send)
        case .listFooter(let item):
            // Normally taken out of the rows and drawn as the group's last line (`SectionLayout`).
            ListFooterBar(footer: item, selection: nil, send: send)
        }
    }
}

// MARK: Notes

/// A note in a group: an Issue (symbol, the fix as its title, one line of why, its buttons at the
/// end), a result's summary ("4 issues, 4 warnings · Last run 2 h ago"), or a line of text.
private struct NoteRow: View {
    let item: NoteItem
    let send: Send

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                if item.tone != .neutral {
                    ToneSymbol(tone: item.tone)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let title = item.title {
                        Text(verbatim: title)
                            .font(Theme.Typo.bodyEmphasis)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    noteText
                    if let details = item.details {
                        NoteDetails(details: details, send: send)
                            .padding(.top, Theme.Space.xs)
                    }
                }
                .frame(maxWidth: Theme.textWidth, alignment: .leading)
            }
            Spacer(minLength: Theme.Space.s)
            if let info = item.info {
                InfoButton(text: info, send: send)
            }
            if !item.actions.isEmpty {
                HStack(spacing: Theme.Space.s) {
                    ForEach(item.actions) { action in
                        ActionButton(item: action, send: send)
                    }
                }
                .fixedSize()
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var noteText: some View {
        if item.title != nil {
            // An Issue's why, a summary's second line.
            Text(verbatim: item.text)
                .font(Theme.Typo.description)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if item.tone == .neutral {
            // A line that explains, between other rows.
            Text(verbatim: item.text)
                .font(Theme.Typo.description)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            // A state said in a sentence, after its symbol.
            Text(verbatim: item.text)
                .font(Theme.Typo.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What a note folds away (an Issue's secondary buttons): closed until opened.
private struct NoteDetails: View {
    let details: DisclosureItem
    let send: Send
    @State private var open: Bool

    init(details: DisclosureItem, send: @escaping Send) {
        self.details = details
        self.send = send
        _open = State(initialValue: details.expanded)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $open, content: {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                ForEach(details.rows) { row in
                    NestedRow(row: row, send: send)
                }
            }
            .padding(.top, Theme.Space.xs)
        }, label: {
            Text(verbatim: details.title)
                .font(Theme.Typo.description)
                .foregroundStyle(.secondary)
        })
        .accessibilityIdentifier(details.id)
    }
}

/// A row folded inside a note: drawn without a row's own padding.
private struct NestedRow: View {
    let row: WindowRow
    let send: Send

    var body: some View {
        switch row {
        case .actions(_, let items):
            HStack(spacing: Theme.Space.s) {
                ForEach(items) { action in
                    ActionButton(item: action, send: send)
                }
                Spacer(minLength: 0)
            }
        case .note(let note):
            Text(verbatim: note.text)
                .font(Theme.Typo.description)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .text(let item):
            CommandBox(item: item, copy: nil, send: send)
        default:
            RowView(row: row, send: send)
        }
    }
}

/// A list with nothing in it yet, or a check that has never run: a large symbol, what it is, and
/// the one thing to do.
struct EmptyStateView: View {
    let item: NoteItem
    let send: Send

    /// The notes drawn this way, by their ids, with their symbols.
    nonisolated private static let symbols: [String: String] = [
        "apps.none": "app.badge.checkmark",
        "check.env.empty": "checkmark.shield",
    ]

    nonisolated static func handles(_ note: NoteItem) -> Bool { symbols[note.id] != nil }

    var body: some View {
        VStack(spacing: Theme.Space.s) {
            Image(systemName: EmptyStateView.symbols[item.id] ?? "info.circle")
                .font(Theme.Typo.emptySymbol)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if let title = item.title {
                Text(verbatim: title)
                    .font(Theme.Typo.sectionHeader)
                    .multilineTextAlignment(.center)
            }
            Text(verbatim: item.text)
                .font(Theme.Typo.description)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            if !item.actions.isEmpty {
                HStack(spacing: Theme.Space.s) {
                    ForEach(item.actions) { action in
                        ActionButton(item: action, send: send)
                    }
                }
                .padding(.top, Theme.Space.xs)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Space.l)
        .accessibilityElement(children: .contain)
    }
}

// MARK: Settings

/// A label with its caption and a lock when turning it off asks for an administrator, the ⓘ, and
/// the switch (or the checkbox) at the end.
private struct ToggleRow: View {
    let item: ToggleItem
    let send: Send

    private var locked: Bool { item.isOn && WindowModel.needsAdministrator(item.turnOff) }

    var body: some View {
        if item.placement == .checkbox {
            CheckboxControl(item: item, send: send) {
                Text(verbatim: item.title)
            }
        } else {
            HStack(alignment: .center, spacing: Theme.Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.title)
                        .font(Theme.Typo.body)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = item.detail {
                        Text(verbatim: detail)
                            .font(Theme.Typo.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let info = item.info {
                    InfoButton(text: info, send: send)
                }
                if locked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                SwitchControl(item: item, send: send)
            }
            .frame(minHeight: item.detail == nil ? 0 : Theme.captionRowHeight - 2 * Theme.Space.s)
        }
    }
}

/// One of several, as a pop-up menu at the end of the row.
private struct ChoiceRow: View {
    let item: ChoiceItem
    let send: Send

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            Text(verbatim: item.title)
                .font(Theme.Typo.body)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let info = item.info {
                InfoButton(text: info, send: send)
            }
            Picker(selection: Binding(get: { item.selected }, set: { @MainActor chosen in
                if let option = item.options.first(where: { $0.id == chosen }) { send(option.action) }
            }), content: {
                ForEach(item.options) { option in
                    Text(verbatim: option.title).tag(option.id)
                }
            }, label: {
                Text(verbatim: item.title)
            })
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .disabled(!item.enabled)
            .accessibilityIdentifier(item.id)
        }
    }
}

// MARK: Apps

/// A protected app (impl-brief decision 1): its icon and name, "+ helper processes" when that is
/// on, an orange second line with Restart when it wants one, its state at the end, and an ⓘ with
/// the explanation and the helper-processes switch. No switch on the row: being on the list is
/// the state. The context menu has the switch, Restart and Remove.
private struct AppRow: View {
    let item: AppItem
    let removal: ActionItem?
    let send: Send

    private var infoToggles: [ToggleItem] { item.toggles.filter { $0.placement == .info } }
    private var rowToggles: [ToggleItem] { item.toggles.filter { $0.placement == .row } }

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            AppIcon(path: item.path, size: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: item.name)
                        .font(Theme.Typo.body)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let marker = item.marker {
                        Text(verbatim: marker)
                            .font(Theme.Typo.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let detail = item.detail {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                        if item.tone == .neutral {
                            Text(verbatim: detail)
                                .font(Theme.Typo.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(verbatim: detail)
                                .font(Theme.Typo.caption)
                                .foregroundStyle(Theme.color(item.tone))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(item.actions) { action in
                            ActionButton(item: action, send: send)
                                .controlSize(.small)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.detail == nil {
                ForEach(item.actions) { action in
                    ActionButton(item: action, send: send)
                }
            }
            if let note = item.note {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(Theme.Typo.rowSymbol)
                    .foregroundStyle(Theme.color(Tone.attention))
                    .help(note)
                    .accessibilityLabel(Text(verbatim: note))
            }
            if !item.status.isEmpty {
                Text(verbatim: item.status)
                    .font(Theme.Typo.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if item.info != nil || !infoToggles.isEmpty {
                InfoButton(text: item.info, toggles: infoToggles, send: send)
            }
            ForEach(rowToggles) { toggle in
                SwitchControl(item: toggle, send: send)
            }
        }
        .contextMenu {
            ForEach(infoToggles) { toggle in
                Toggle(isOn: Binding(get: { toggle.isOn }, set: { @MainActor _ in send(toggle.action) }), label: {
                    Text(verbatim: toggle.title)
                })
                .disabled(!toggle.enabled)
            }
            ForEach(item.actions) { action in
                Button(action: { send(action.action) }, label: {
                    Text(verbatim: action.title)
                })
                .disabled(!action.enabled)
            }
            if let removal = removal {
                Divider()
                Button(action: { send(removal.action) }, label: {
                    Text(verbatim: removal.title)
                })
                .disabled(!removal.enabled)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// An app offered to be added: a checkbox with its icon and name, and what kind of app it is.
private struct PickAppRow: View {
    let item: AppItem
    let pick: ToggleItem
    let send: Send

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            PickLabel(item: item, pick: pick, send: send)
            Spacer(minLength: Theme.Space.s)
            if !item.status.isEmpty {
                Text(verbatim: item.status)
                    .font(Theme.Typo.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct PickLabel: View {
    let item: AppItem
    let pick: ToggleItem
    let send: Send

    var body: some View {
        CheckboxControl(item: pick, send: send) {
            HStack(alignment: .center, spacing: Theme.Space.s) {
                AppIcon(path: item.path, size: 20)
                Text(verbatim: item.name)
                    .font(Theme.Typo.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

/// Apps offered to be added on a page (the Overview's suggestions): two to a line.
struct CheckboxGrid: View {
    let apps: [AppItem]
    let send: Send

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                  alignment: .leading, spacing: Theme.Space.s) {
            ForEach(apps) { app in
                if let pick = app.isPicked {
                    // Its kind (Browser, Chat, AI app) as in the list of fewer apps.
                    HStack(spacing: Theme.Space.s) {
                        PickLabel(item: app, pick: pick, send: send)
                        if !app.status.isEmpty {
                            Text(verbatim: app.status)
                                .font(Theme.Typo.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }
}

// MARK: Time zones

/// A zone that can be chosen with one click: the city and its offset, the time there, and a
/// checkmark on the chosen one.
private struct ZoneRow: View {
    let item: ZoneItem
    let send: Send

    var body: some View {
        Button(action: { send(item.action) }, label: {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                Text(verbatim: item.title)
                    .font(Theme.Typo.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(verbatim: item.detail)
                    .font(Theme.Typo.description)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: Theme.Space.s)
                if let zone = item.zone {
                    ZoneTime(zone: zone)
                        .font(Theme.Typo.body)
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(item.selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        })
        .buttonStyle(.plain)
        .disabled(!item.enabled)
        .accessibilityIdentifier(item.id)
        .accessibilityAddTraits(item.selected ? .isSelected : [])
    }
}

// MARK: Checks

/// One line of a check: its symbol and short title, the state word where the symbol is ambiguous,
/// and the explanation and its button, behind a chevron when the model folds them.
private struct CheckRow: View {
    let item: CheckLine
    let send: Send
    @State private var open = false

    /// The state in a word, only where the symbol alone does not say it.
    private var showsWord: Bool {
        switch item.mark {
        case .unknown, .skipped, .todo: return true
        case .pass, .fail, .attention, .info, .done: return false
        }
    }

    private var folds: Bool { item.expandable && (item.detail != nil || item.action != nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if folds {
                Button(action: { withAnimation(.easeInOut(duration: 0.15)) { open.toggle() } }, label: {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                        title
                        Spacer(minLength: Theme.Space.s)
                        word
                        Chevron(open: open)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                })
                .buttonStyle(.plain)
                .accessibilityIdentifier(item.id)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    title
                    Spacer(minLength: Theme.Space.s)
                    word
                    if let action = item.action {
                        ActionButton(item: action, send: send)
                            .fixedSize()
                    }
                }
            }
            if !folds || open {
                if let detail = item.detail {
                    Text(verbatim: detail)
                        .font(Theme.Typo.description)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: Theme.textWidth, alignment: .leading)
                        .padding(.leading, Theme.symbolColumn + Theme.Space.s)
                }
            }
            if folds && open, let action = item.action {
                ActionButton(item: action, send: send)
                    .fixedSize()
                    .padding(.leading, Theme.symbolColumn + Theme.Space.s)
            }
        }
    }

    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            Image(systemName: Theme.symbol(item.mark))
                .font(Theme.Typo.rowSymbol)
                .foregroundStyle(Theme.color(Theme.tone(item.mark)))
                .frame(width: Theme.symbolColumn)
            Text(verbatim: item.text)
                .font(Theme.Typo.body)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(item.markText): \(item.text)"))
    }

    @ViewBuilder
    private var word: some View {
        if showsWord {
            Text(verbatim: item.markText)
                .font(Theme.Typo.description)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}

/// The chevron of a row that folds something away: right when closed, down when open.
struct Chevron: View {
    let open: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(open ? 90 : 0))
            .accessibilityHidden(true)
    }
}

// MARK: Search, values, progress

private struct SearchRow: View {
    let item: SearchItem
    let send: Send
    /// What is in the field. Kept here while it is typed, so that a text being composed (Chinese
    /// input) is never replaced from outside in the middle; the model hears of every change.
    @State private var text: String

    init(item: SearchItem, send: @escaping Send) {
        self.item = item
        self.send = send
        _text = State(initialValue: item.text)
    }

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(item.placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier(item.id)
            if !text.isEmpty {
                Button(action: { text = "" }, label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                })
                .buttonStyle(.borderless)
                .accessibilityHidden(true)
            }
        }
        .onChange(of: text) {
            if text != item.text { send(.setQuery(item.field, text)) }
        }
        .onChange(of: item.text) {
            // The model emptied or replaced the query (after a choice was made).
            if text != item.text { text = item.text }
        }
    }
}

/// A label and its value, as System Settings shows them: the label on the left, the value (and
/// its second line) on the right, then its ⓘ and its buttons.
private struct ValueRow: View {
    let item: ValueItem
    let trailing: [ActionItem]
    let send: Send

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            Text(verbatim: item.label)
                .font(Theme.Typo.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Spacer(minLength: Theme.Space.m)
            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: item.value)
                    .font(Theme.Typo.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = item.detail {
                    Text(verbatim: detail)
                        .font(Theme.Typo.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let info = item.info {
                InfoButton(text: info, send: send)
            }
            if let action = item.action {
                ActionButton(item: action, send: send)
                    .fixedSize()
            }
            if !trailing.isEmpty {
                HStack(spacing: Theme.Space.s) {
                    ForEach(trailing) { action in
                        ActionButton(item: action, send: send)
                    }
                }
                .fixedSize()
            }
        }
    }
}

private struct ProgressRow: View {
    let text: String

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            ProgressView()
                .controlSize(.small)
                .frame(width: Theme.symbolColumn)
            Text(verbatim: text)
                .font(Theme.Typo.body)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: Folded rows

/// A line that folds rows away (the Overview's Details, "Privacy Fixes · 5 of 6 applied", "7
/// checks passed", What ZoneCloak Can't Hide): its label, its value and a chevron; a click opens
/// the rows in place, in the same group, or does the line's action where it leads elsewhere. It
/// starts as the model says (open when something in it wants attention) and follows it when that
/// changes.
private struct FoldRow: View {
    let id: String
    let label: String
    let value: String
    let tone: Tone
    let rows: [WindowRow]
    let startsOpen: Bool
    let action: ActionItem?
    let send: Send
    @State private var open: Bool

    init(id: String, label: String, value: String, tone: Tone, rows: [WindowRow], startsOpen: Bool, action: ActionItem?,
         send: @escaping Send) {
        self.id = id
        self.label = label
        self.value = value
        self.tone = tone
        self.rows = rows
        self.startsOpen = startsOpen
        self.action = action
        self.send = send
        _open = State(initialValue: startsOpen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: {
                if let action = action {
                    send(action.action)
                } else {
                    withAnimation(.easeInOut(duration: 0.15)) { open.toggle() }
                }
            }, label: {
                HStack(alignment: .center, spacing: Theme.Space.s) {
                    if tone != .neutral {
                        ToneSymbol(tone: tone)
                    }
                    Text(verbatim: label)
                        .font(Theme.Typo.body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Theme.Space.s)
                    if !value.isEmpty {
                        Text(verbatim: value)
                            .font(Theme.Typo.body)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    Chevron(open: open && action == nil)
                }
                .rowPadding()
                .contentShape(Rectangle())
            })
            .buttonStyle(.plain)
            .disabled(action.map { !$0.enabled } ?? false)
            .accessibilityIdentifier(action?.id ?? id)
            if open && action == nil {
                ForEach(rows) { row in
                    Divider()
                        .padding(.leading, Theme.Space.m)
                    RowView(row: row, send: send)
                }
            }
        }
        .onChange(of: startsOpen) {
            open = startsOpen
        }
    }
}

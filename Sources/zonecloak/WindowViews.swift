import AppKit
import SwiftUI
import ZCCore

// The main window, drawn (0.4.3, r6-6 §3). What it shows is decided in ZCCore (`WindowContent`);
// these views only lay the values out, one kind of view per kind of row, and hand the action of
// whatever was clicked back. Every text comes in as a finished string and is shown as it is.
//
// The layout: AppKit's split view controller with the system's sidebar list in its sidebar item
// and a unified toolbar that carries the page's name (0.4.4: the divider draws no line); each page is a column of grouped sections, as System Settings draws
// them: a section header, a rounded group of rows with hairlines between them, a footer. Exactly
// two left edges per section: the group's edge, and the text edge 12 points in (headers, rows and
// footers alike). The Overview has its status header above its sections. A question is a real
// alert, a result is a row at the top of the page, a sheet section is a real sheet. Colours,
// gaps and fonts come from `Theme`; the rows are in WindowRows.swift, the small parts in
// WindowCards.swift.

/// Hands an action back to whoever owns the window.
typealias Send = @MainActor (WindowAction) -> Void

/// The language the window is shown in, for what the views format themselves (the time).
private struct WindowLanguageKey: EnvironmentKey {
    static let defaultValue: Language = .en
}

extension EnvironmentValues {
    var windowLanguage: Language {
        get { self[WindowLanguageKey.self] }
        set { self[WindowLanguageKey.self] = newValue }
    }
}

/// The sidebar column (0.4.4: the window is AppKit's split view controller, whose divider draws
/// no colour; `NavigationSplitView` drew a black line between the columns in the dark appearance).
struct WindowSidebarRoot: View {
    @ObservedObject var model: WindowViewModel

    var body: some View {
        SidebarList(items: model.content.navigation, page: model.content.page, send: model.send)
            .environment(\.windowLanguage, model.language)
    }
}

/// The page column: the page, its title in the window's title bar, the model's question as an
/// alert and its sheet.
struct WindowDetailRoot: View {
    @ObservedObject var model: WindowViewModel

    /// The window's title: the page's name, or what a sample says instead ("ZoneCloak — sample:
    /// …"), so that nobody takes a made-up state for the agent's.
    static func title(_ content: WindowContent) -> String {
        content.windowTitle == "ZoneCloak" ? content.heading : content.windowTitle
    }

    var body: some View {
        let content = model.content
        let send = model.send
        let sheet = content.sheet.flatMap { id in content.sections.first { $0.sheet && $0.id == id } }
        let sheetShown = sheet != nil
        PageView(content: content, send: send)
            .navigationTitle(Text(verbatim: WindowDetailRoot.title(content)))
            // While a sheet is up the question is asked on the sheet, where it can be seen.
            .modifier(ConfirmationAlert(question: sheetShown ? nil : content.confirmation, send: send))
            .sheet(isPresented: Binding(get: { sheetShown }, set: { @MainActor shown in
                // Closed by the system (Escape): the model hears of it.
                if !shown && sheetShown { send(.showSheet(nil)) }
            })) {
                if let sheet = sheet {
                    SheetView(section: sheet, message: content.message, confirmation: content.confirmation, send: send)
                        .environment(\.windowLanguage, model.language)
                }
            }
            // No bar of the toolbar's own over the page: it runs up to the window's top edge,
            // with no line under the title.
            .toolbarBackground(.hidden, for: .windowToolbar)
            .environment(\.windowLanguage, model.language)
    }
}

// MARK: Sidebar

/// The pages, as the system draws a sidebar: it draws the selection too, and the badge.
private struct SidebarList: View {
    let items: [NavItem]
    let page: WindowPage
    let send: Send

    static func symbol(_ page: WindowPage) -> String {
        switch page {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .apps: return "square.grid.2x2"
        case .zone: return "globe"
        case .check: return "stethoscope"
        case .settings: return "gear"
        }
    }

    var body: some View {
        let current: WindowPage? = page
        // The list shows what the model says; a click only asks for the page.
        List(selection: Binding<WindowPage?>(get: { current }, set: { @MainActor chosen in
            if let chosen = chosen, chosen != current { send(.go(chosen)) }
        })) {
            ForEach(items) { item in
                Label {
                    Text(verbatim: item.title)
                } icon: {
                    Image(systemName: SidebarList.symbol(item.page))
                }
                .badge(item.badge.map { Text(verbatim: $0) })
                // The selection's own type: a tag of `WindowPage?` matches nothing, and the
                // page shown went unmarked (seen on macOS 27).
                .tag(item.page)
                .accessibilityIdentifier(item.id)
            }
        }
        .listStyle(.sidebar)
    }
}

// MARK: Page

private struct PageView: View {
    let content: WindowContent
    let send: Send

    private var sections: [WindowSection] { content.sections.filter { !$0.sheet } }
    /// The sheet the window shows, as the root view finds it.
    private var sheetShown: Bool { content.sheet.map { id in content.sections.contains { $0.sheet && $0.id == id } } ?? false }

    var body: some View {
        let lead = content.subheading
        let banners = content.banners
        // The page is the system's grouped form, as System Settings is (0.4.4): its groups, the
        // hairlines between rows, the insets and the headers follow the system's appearance and
        // its accessibility settings (Increase Contrast) by themselves. The page's own line goes
        // over the first group.
        Form {
            if !banners.isEmpty {
                Section {
                    ForEach(banners) { banner in
                        BannerRow(item: banner, questionOpen: content.confirmation != nil, send: send)
                    }
                } header: {
                    if let lead = lead { LeadText(text: lead) }
                }
            }
            if let header = content.header {
                Section {
                    StatusHeaderView(header: header, send: send)
                } header: {
                    if banners.isEmpty, let lead = lead { LeadText(text: lead) }
                }
            }
            ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                SectionView(section: section, lead: index == 0 && banners.isEmpty && content.header == nil ? lead : nil,
                            send: send)
            }
        }
        .formStyle(.grouped)
        .environment(\.inSystemForm, true)
        // A page of its own scroll position: one that is opened starts at its top.
        .id(content.page)
        // The outcome of the last request: above the page, never over it.
        .safeAreaInset(edge: .top, spacing: 0) {
            // While a sheet covers the page the sheet shows it.
            if let message = content.message, !sheetShown {
                MessageBar(message: message, send: send)
            }
        }
    }
}

/// The outcome of the last thing that was asked for: a row at the top of the page, with a way to
/// dismiss it (`message.dismiss`), which is not offered while it cannot be used.
private struct MessageBar: View {
    let message: MessageItem
    let send: Send

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            ToneSymbol(tone: message.tone)
            Text(verbatim: message.text)
                .font(Theme.Typo.description)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if message.dismiss.enabled {
                Button(action: { send(message.dismiss.action) }, label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                })
                .buttonStyle(.borderless)
                .help(message.dismiss.title)
                .accessibilityLabel(Text(verbatim: message.dismiss.title))
                .accessibilityIdentifier(message.dismiss.id)
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.s)
        .frame(minHeight: Theme.rowHeight)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.group))
        .padding(.horizontal, Theme.Space.l)
        .padding(.top, Theme.Space.m)
        .padding(.bottom, Theme.Space.xs)
        // What scrolls under it does not show through.
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
    }
}

// MARK: Sections

/// Where each row of a section goes.
struct SectionLayout {
    /// One thing in the group: a row, or the ticked apps of a suggestion drawn two to a line.
    enum Item: Identifiable {
        case row(WindowRow)
        case checkboxGrid(id: String, [AppItem])

        var id: String {
            switch self {
            case .row(let row): return row.id
            case .checkboxGrid(let id, _): return id
            }
        }
    }

    /// Untitled plain notes before the first other row: said under the header, not in the group.
    var descriptions: [NoteItem] = []
    var items: [Item] = []
    /// A command followed by a button that copies it: the button goes into the command's row.
    var copies: [String: ActionItem] = [:]
    /// A row of buttons right after a value: the buttons go to the end of the value's row.
    var trailing: [String: [ActionItem]] = [:]
    /// The "+ / −" under the list, drawn as the group's last line.
    var footer: ListFooterItem?
    /// A section that is only a row of buttons (the bottom of Settings): no group, the footnote
    /// beside the buttons.
    var bottomBar: [ActionItem]?
    /// The last row of buttons of a sheet: drawn at the sheet's foot.
    var buttonBar: [ActionItem] = []

    init(_ section: WindowSection, grid: Bool, buttonBar takesButtonBar: Bool) {
        var rows = section.rows
        while let first = rows.first, case .note(let note) = first, SectionLayout.isDescription(note) {
            descriptions.append(note)
            rows.removeFirst()
        }
        rows = SectionLayout.movingCopies(rows, into: &copies)
        if takesButtonBar, let last = rows.last, case .actions(_, let items) = last {
            buttonBar = items
            rows.removeLast()
        }
        if !takesButtonBar, section.title == nil, rows.count == 1, case .actions(_, let items) = rows[0] {
            bottomBar = items
            return
        }
        // The list's footer, wherever the model put it, is the group's last line.
        rows = rows.filter { row in
            if case .listFooter(let item) = row {
                footer = item
                return false
            }
            return true
        }
        // Buttons after a value sit at the end of its row: "Version 0.4.3 … About ZoneCloak".
        var merged: [WindowRow] = []
        for row in rows {
            if case .actions(_, let items) = row, let previous = merged.last, case .value(let value) = previous, value.action == nil,
               trailing[value.id] == nil {
                trailing[value.id] = items
                continue
            }
            merged.append(row)
        }
        // The apps offered with a tick, on a page: two to a line.
        items = SectionLayout.grouped(merged, grid: grid)
    }

    /// The rows as the group's items: on a page (`grid`), four or more apps offered with a tick in
    /// a row are drawn two to a line.
    static func grouped(_ rows: [WindowRow], grid: Bool) -> [Item] {
        var built: [Item] = []
        var pending: [AppItem] = []
        for row in rows {
            if grid, case .app(let app) = row, app.isPicked != nil {
                pending.append(app)
                continue
            }
            built.append(contentsOf: flushed(pending))
            pending = []
            built.append(.row(row))
        }
        built.append(contentsOf: flushed(pending))
        return built
    }

    private static func flushed(_ apps: [AppItem]) -> [Item] {
        guard let first = apps.first else { return [] }
        if apps.count >= 4 { return [.checkboxGrid(id: first.id + ".grid", apps)] }
        return apps.map { .row(.app($0)) }
    }

    /// A note that only explains: no title, no tone, nothing to click, nothing folded.
    static func isDescription(_ note: NoteItem) -> Bool {
        note.title == nil && note.tone == .neutral && note.actions.isEmpty && note.details == nil && !EmptyStateView.handles(note)
    }

    /// Takes the button that copies a command out of the row of buttons right after it; a row
    /// left with no button goes.
    static func movingCopies(_ rows: [WindowRow], into copies: inout [String: ActionItem]) -> [WindowRow] {
        var out: [WindowRow] = []
        var pending: TextItem?
        for row in rows {
            if let command = pending, case .actions(let id, let items) = row,
               let copy = items.first(where: { $0.action == .copy(command.text) }) {
                copies[command.id] = copy
                let rest = items.filter { $0.id != copy.id }
                if !rest.isEmpty { out.append(.actions(id: id, rest)) }
                pending = nil
                continue
            }
            if case .text(let item) = row { pending = item } else { pending = nil }
            out.append(row)
        }
        return out
    }
}

extension AppItem {
    /// The checkbox that ticks the app to be added, if the row is one of those.
    var isPicked: ToggleItem? { toggles.first { $0.placement == .checkbox } }
}

/// The page's own line, over its first group.
private struct LeadText: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(Theme.Typo.description)
            .fontWeight(.regular)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: Theme.textWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, Theme.Space.xs)
    }
}

/// A section of a page, as a section of the system's form: its header with what explains it,
/// its rows (the "+ / −" of a list as the last of them), its footer. A section of buttons only
/// (the bottom of Settings) has no rows: the buttons stand in its footer.
struct SectionView: View {
    let section: WindowSection
    /// The page's own line, when this is the page's first group.
    var lead: String? = nil
    let send: Send
    /// The selected row of a list with a "−" (the protected apps).
    @State private var selection: String? = nil

    var body: some View {
        let layout = SectionLayout(section, grid: true, buttonBar: false)
        Section {
            if layout.bottomBar == nil {
                ForEach(layout.items) { item in
                    GroupItemView(item: item, layout: layout, selection: $selection, send: send)
                }
                if let footer = layout.footer {
                    ListFooterBar(footer: footer, selection: selection, send: send)
                }
            }
        } header: {
            if lead != nil || section.title != nil || !layout.descriptions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if let lead = lead {
                        LeadText(text: lead)
                    }
                    if let title = section.title {
                        SectionHeader(title: title)
                    }
                    ForEach(layout.descriptions) { note in
                        DescriptionText(note: note, send: send)
                    }
                }
            }
        } footer: {
            if let bar = layout.bottomBar {
                BottomBar(footnote: section.footnote, actions: bar, send: send)
            } else if let footnote = section.footnote {
                Footnote(text: footnote)
            }
        }
    }
}

struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(verbatim: title)
            .font(Theme.Typo.sectionHeader)
            .foregroundStyle(.primary)
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textEdge()
    }
}

/// An explanation under a section's header, with its ⓘ when it has a longer one.
private struct DescriptionText: View {
    let note: NoteItem
    let send: Send

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
            Text(verbatim: note.text)
                .font(Theme.Typo.description)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let info = note.info {
                InfoButton(text: info, send: send)
            }
        }
        .frame(maxWidth: Theme.textWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textEdge()
    }
}

struct Footnote: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(Theme.Typo.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: Theme.textWidth, alignment: .leading)
            // The form centres a footer that is narrower than the group: it starts at the text edge.
            .frame(maxWidth: .infinity, alignment: .leading)
            .textEdge()
    }
}

/// The buttons of a section that has nothing else, with its footnote beside them.
private struct BottomBar: View {
    let footnote: String?
    let actions: [ActionItem]
    let send: Send

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            if let footnote = footnote {
                Text(verbatim: footnote)
                    .font(Theme.Typo.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Space.s)
            HStack(spacing: Theme.Space.s) {
                ForEach(actions) { action in
                    ActionButton(item: action, send: send)
                }
            }
            .fixedSize()
        }
        .textEdge()
    }
}

/// The rounded group of a section's rows drawn by us, for a sheet (the pages use the system's
/// form): hairlines between them and, for a list that can be added to, the "+ / −" as its last
/// line.
private struct RowGroup: View {
    let layout: SectionLayout
    @Binding var selection: String?
    let send: Send

    var body: some View {
        let footer = layout.footer
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(layout.items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Divider()
                        .padding(.leading, Theme.Space.m)
                }
                GroupItemView(item: item, layout: layout, selection: $selection, send: send)
            }
            if let footer = footer {
                if !layout.items.isEmpty { Divider() }
                ListFooterBar(footer: footer, selection: selection, send: send)
            }
        }
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.group))
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
    }
}

/// One thing in a group: a row, or the ticked apps of a suggestion two to a line.
private struct GroupItemView: View {
    let item: SectionLayout.Item
    let layout: SectionLayout
    @Binding var selection: String?
    let send: Send
    @Environment(\.inSystemForm) private var inForm

    var body: some View {
        switch item {
        case .row(let row):
            if let footer = layout.footer, case .app(let app) = row {
                // A row of a list with a "−": a click selects it, for "−" to act on.
                let selected = selection == app.id
                RowView(row: row, removal: footer.removal(for: app.id), send: send)
                    .background(selected && !inForm ? Theme.selection : Color.clear)
                    .listRowBackground(selected && inForm ? Theme.selection : nil)
                    .contentShape(Rectangle())
                    .onTapGesture { selection = app.id }
                    .accessibilityAddTraits(selected ? .isSelected : [])
            } else {
                RowView(row: row, copy: layout.copies[row.id], trailing: layout.trailing[row.id] ?? [], send: send)
            }
        case .checkboxGrid(_, let apps):
            CheckboxGrid(apps: apps, send: send)
                .rowPadding()
        }
    }
}

// MARK: Banner

/// A note over the page, whichever page it is (the migration notes): one line, and what it
/// folds away in a sheet of its own.
private struct BannerRow: View {
    let item: NoteItem
    /// A question was asked (0.4.3). The review sheet is local to this row, so the root's alert
    /// does not move onto it the way it moves onto the model's sheets: the sheet goes away and the
    /// question shows at once, where it would otherwise wait unseen behind the sheet and make the
    /// sheet's Done do nothing.
    let questionOpen: Bool
    let send: Send
    @State private var reviewing = false

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            ToneSymbol(tone: item.tone)
            Text(verbatim: item.title ?? item.text)
                .font(Theme.Typo.body)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Theme.Space.s) {
                ForEach(item.actions) { action in
                    ActionButton(item: action, send: send)
                }
                if let details = item.details {
                    Button(action: { reviewing = true }, label: {
                        Text(verbatim: details.title)
                    })
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier(details.id)
                }
            }
            .fixedSize()
        }
        .rowPadding()
        .onChange(of: questionOpen) {
            if questionOpen { reviewing = false }
        }
        .sheet(isPresented: $reviewing) {
            if let details = item.details {
                BannerSheet(title: item.title ?? item.text, details: details, close: { reviewing = false }, send: send)
            }
        }
    }
}

/// What a banner folds away: its notes, one paragraph each, and its buttons at the foot.
private struct BannerSheet: View {
    let title: String
    let details: DisclosureItem
    let close: @MainActor () -> Void
    let send: Send

    private var notes: [NoteItem] {
        details.rows.compactMap { row in
            if case .note(let note) = row { return note }
            return nil
        }
    }

    private var buttons: [ActionItem] {
        details.rows.flatMap { row -> [ActionItem] in
            if case .actions(_, let items) = row { return items }
            return []
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text(verbatim: title)
                .font(Theme.Typo.sectionHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    ForEach(notes) { note in
                        Text(verbatim: note.text)
                            .font(Theme.Typo.body)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 360)
            HStack(spacing: Theme.Space.s) {
                Spacer(minLength: 0)
                ForEach(buttons) { action in
                    ActionButton(item: action, shortcut: action.style == .prominent ? .defaultAction : nil, send: { done in
                        close()
                        send(done)
                    })
                }
            }
        }
        .padding(Theme.Space.l)
        .frame(width: 480)
    }
}

// MARK: Sheet

/// A section drawn as a sheet over the page (Add Apps, the uninstall command): its title, its
/// rows, its footnote, and its last row of buttons at the foot, Cancel and the default one on the
/// trailing side.
private struct SheetView: View {
    let section: WindowSection
    /// What the last request came to, shown on the sheet while it covers the page (a refusal
    /// to add an app is said where it was asked for).
    let message: MessageItem?
    let confirmation: ConfirmationItem?
    let send: Send
    @State private var selection: String? = nil

    var body: some View {
        let layout = SectionLayout(section, grid: false, buttonBar: true)
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if let title = section.title {
                Text(verbatim: title)
                    .font(Theme.Typo.sectionHeader)
                    .accessibilityAddTraits(.isHeader)
            }
            if let message = message {
                MessageBar(message: message, send: send)
            }
            ForEach(layout.descriptions) { note in
                Text(verbatim: note.text)
                    .font(Theme.Typo.description)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if layout.items.count > 6 {
                ScrollView {
                    groupAndFootnote(layout)
                }
                .frame(height: 360)
            } else {
                groupAndFootnote(layout)
            }
            SheetButtonBar(actions: layout.buttonBar, send: send)
        }
        .padding(Theme.Space.l)
        .frame(width: 520)
        .modifier(ConfirmationAlert(question: confirmation, send: send))
    }

    @ViewBuilder
    private func groupAndFootnote(_ layout: SectionLayout) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !layout.items.isEmpty || layout.footer != nil {
                RowGroup(layout: layout, selection: $selection, send: send)
            }
            if let footnote = section.footnote {
                Footnote(text: footnote)
            }
        }
    }
}

/// The buttons at a sheet's foot. What closes the sheet (`showSheet(nil)`) is Cancel, or the
/// default button when nothing else is; the prominent one is the default; the rest stand on the
/// leading side ("Choose Other App…").
private struct SheetButtonBar: View {
    let actions: [ActionItem]
    let send: Send

    private static func closes(_ item: ActionItem) -> Bool { item.action == .showSheet(nil) }

    var body: some View {
        let leading = actions.filter { !SheetButtonBar.closes($0) && $0.style != .prominent }
        let closing = actions.filter { SheetButtonBar.closes($0) }
        let prominent = actions.filter { !SheetButtonBar.closes($0) && $0.style == .prominent }
        HStack(spacing: Theme.Space.s) {
            ForEach(leading) { action in
                ActionButton(item: action, send: send)
            }
            Spacer(minLength: Theme.Space.s)
            ForEach(closing) { action in
                ActionButton(item: action, shortcut: prominent.isEmpty ? .defaultAction : .cancelAction, send: send)
            }
            ForEach(prominent) { action in
                ActionButton(item: action, shortcut: .defaultAction, send: send)
            }
        }
    }
}

// MARK: Confirmation

/// The model's question as the system's alert. Its confirming button is marked destructive only
/// when the model says so (Turn Off Protection); either answer goes to the model, which takes the
/// question away.
struct ConfirmationAlert: ViewModifier {
    let question: ConfirmationItem?
    let send: Send

    func body(content: Content) -> some View {
        let shown = question != nil
        content.alert(Text(verbatim: question?.title ?? ""), isPresented: Binding(get: { shown }, set: { @MainActor _ in
            // The alert closes itself after either button; the model has been told by the button.
        }), presenting: question) { question in
            Button(role: question.confirm.style == .destructive ? ButtonRole.destructive : nil, action: {
                send(question.confirm.action)
            }, label: {
                Text(verbatim: question.confirm.title)
            })
            .keyboardShortcut(question.confirm.style == .destructive ? nil : KeyboardShortcut.defaultAction)
            .disabled(!question.confirm.enabled)
            .accessibilityIdentifier(question.confirm.id)
            Button(role: .cancel, action: {
                send(question.cancel.action)
            }, label: {
                Text(verbatim: question.cancel.title)
            })
            .accessibilityIdentifier(question.cancel.id)
        } message: { question in
            Text(verbatim: question.text)
        }
    }
}

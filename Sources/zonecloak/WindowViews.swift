import AppKit
import SwiftUI
import ZCCore

// The main window, drawn. What it shows is decided in ZCCore (`WindowContent`); these views
// only lay the values out, one kind of view per kind of row, and hand the action of whatever
// was clicked back. Every text comes in as a finished string and is shown as it is.
//
// The layout (0.4.2): a sidebar on the system's sidebar material with the app, a status pill and
// the pages; a page with a large title, the Overview's status as a hero card, what wants doing as
// cards, and everything else as grouped inset lists, as in System Settings. Colours, gaps, radii
// and fonts come from `Theme`. The cards and the rows are in WindowCards.swift and WindowRows.swift.

/// Hands an action back to whoever owns the window.
typealias Send = @MainActor (WindowAction) -> Void

struct WindowRootView: View {
    @ObservedObject var model: WindowViewModel

    var body: some View {
        ZStack {
            MainArea(content: model.content, send: model.send)
                .disabled(model.content.confirmation != nil)
                .accessibilityHidden(model.content.confirmation != nil)
            if let question = model.content.confirmation {
                ConfirmationView(question: question, send: model.send)
                    .accessibilityAddTraits(.isModal)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The window's content runs under its transparent title bar (full-size content view):
        // the sidebar's material reaches the top edge, and each part keeps clear of the
        // traffic lights by its own padding.
        .ignoresSafeArea()
    }
}

private struct MainArea: View {
    let content: WindowContent
    let send: Send

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(items: content.navigation, status: content.status, send: send)
                .frame(width: Theme.sidebarWidth)
            Divider()
            ZStack(alignment: .bottom) {
                PageView(content: content, send: send)
                if let message = content.message {
                    MessageToast(message: message, send: send)
                        .padding(.horizontal, Theme.Space.xxl)
                        .padding(.bottom, Theme.Space.m)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.page)
        }
    }
}

// MARK: Sidebar

/// The system's sidebar material behind the sidebar (`NSVisualEffectView`, macOS 10.10+): it
/// takes the desktop's tint and follows the window's active state as Finder's sidebar does.
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct SidebarView: View {
    let items: [NavItem]
    let status: StatusSummary?
    let send: Send

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SidebarHeader(status: status)
                .padding(.top, Theme.titleBarClearance + Theme.Space.xs)
                .padding(.bottom, Theme.Space.m)
            ForEach(items) { item in
                SidebarRow(item: item, send: send)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.s - 2)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(SidebarMaterial())
    }
}

private struct SidebarHeader: View {
    let status: StatusSummary?

    var body: some View {
        HStack(spacing: Theme.Space.s - 2) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "ZoneCloak")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                if let status = status {
                    StatusPill(status: status)
                }
            }
        }
        .padding(.horizontal, Theme.Space.xs)
        .accessibilityElement(children: .combine)
    }
}

/// How the protection stands, as a word or two on a tinted capsule.
struct StatusPill: View {
    let status: StatusSummary

    var body: some View {
        let colors = Theme.tone(status.emblem)
        HStack(spacing: 5) {
            Circle()
                .fill(colors.symbol)
                .frame(width: 6, height: 6)
            Text(verbatim: status.label)
                .font(Theme.Typo.captionEmphasis)
                .foregroundStyle(colors.text)
                .lineLimit(1)
        }
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .padding(.vertical, 2)
        .background(Capsule().fill(colors.fill))
    }
}

private struct SidebarRow: View {
    let item: NavItem
    let send: Send

    private var symbol: String {
        switch item.page {
        case .overview: return "house"
        case .apps: return "square.grid.2x2"
        case .zone: return "globe"
        case .check: return "checkmark.shield"
        case .settings: return "gearshape"
        }
    }

    private var foreground: Color { item.selected ? Theme.onAccent : Theme.text }
    private var iconColor: Color { item.selected ? Theme.onAccent : Theme.accentText }

    var body: some View {
        Button(action: { send(.go(item.page)) }, label: {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(iconColor)
                    .frame(width: 18)
                Text(verbatim: item.title)
                    .font(item.selected ? Theme.Typo.bodyEmphasis : Theme.Typo.body)
                    .foregroundStyle(foreground)
                Spacer(minLength: 4)
                if let badge = item.badge {
                    SidebarBadge(text: badge, selected: item.selected)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        })
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.small).fill(item.selected ? Theme.accent : Color.clear))
        .accessibilityIdentifier(item.id)
        .accessibilityAddTraits(item.selected ? .isSelected : [])
    }
}

private struct SidebarBadge: View {
    let text: String
    let selected: Bool

    var body: some View {
        Text(verbatim: text)
            .font(Theme.Typo.captionEmphasis)
            .foregroundStyle(Color.white)
            .padding(.horizontal, 6)
            .frame(minWidth: 18, minHeight: 18)
            .background(Capsule().fill(selected ? Color.white.opacity(0.28) : Color.orange))
    }
}

// MARK: Page

private struct PageView: View {
    let content: WindowContent
    let send: Send

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(heading: content.heading, subheading: content.subheading)
                    .padding(.bottom, Theme.Space.l)
                ForEach(content.banners) { banner in
                    NoteCard(item: banner, primary: banner.tone != .neutral, send: send)
                        .padding(.bottom, Theme.Space.s)
                }
                if let header = content.header {
                    // 0.4.3: the status header, drawn as a card until its own view takes over.
                    NoteCard(item: Self.note(header), primary: true, send: send)
                        .padding(.bottom, Theme.Space.xl)
                }
                ForEach(Array(content.sections.enumerated()), id: \.element.id) { index, section in
                    SectionView(section: section, status: content.status, send: send)
                        .padding(.top, index == 0 ? 0 : Theme.Space.xl)
                }
            }
            .padding(.horizontal, Theme.Space.xxl)
            .padding(.top, Theme.titleBarClearance + Theme.Space.xxs)
            // Room for the message at the foot of the page, so that it never covers the last row.
            .padding(.bottom, content.message == nil ? Theme.Space.xxl : 88)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A page of its own scroll position: one that is opened starts at its top.
        .id(content.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static func note(_ header: StatusHeader) -> NoteItem {
        let tone: Tone
        switch header.kind {
        case .protected: tone = .good
        case .attention: tone = .attention
        case .paused, .problem: tone = .problem
        case .off: tone = .neutral
        case .connecting: tone = .busy
        }
        return NoteItem(id: "overview.header", tone: tone, title: header.title, text: header.subtitle ?? "",
                        actions: header.action.map { [$0] } ?? [], info: header.info)
    }
}

private struct PageHeader: View {
    let heading: String
    let subheading: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            Text(verbatim: heading)
                .font(Theme.Typo.pageTitle)
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            if let subheading = subheading {
                Text(verbatim: subheading)
                    .font(Theme.Typo.body)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 600, alignment: .leading)
            }
        }
    }
}

// MARK: Sections

/// How a section is drawn, from what is in it: the status card, a stack of cards (what wants
/// doing, why the apps are frozen), or a grouped list.
private struct SectionView: View {
    let section: WindowSection
    let status: StatusSummary?
    let send: Send

    /// Every row a note with a title and a tone: each is a thing of its own, so each is a card.
    private var isCardStack: Bool {
        !section.rows.isEmpty && section.rows.allSatisfy { row in
            if case .note(let note) = row { return note.title != nil && note.tone != .neutral }
            return false
        }
    }

    var body: some View {
        if section.hero {
            HeroCard(section: section, status: status, send: send)
        } else if isCardStack {
            CardStack(section: section, send: send)
        } else {
            GroupedSection(section: section, send: send)
        }
    }
}

/// A section's title, with the buttons that act on the whole section at its end.
struct SectionTitle: View {
    let title: String
    var actions: [ActionItem] = []
    let send: Send

    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            Text(verbatim: title)
                .font(Theme.Typo.sectionTitle)
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Theme.Space.xs)
            ForEach(actions) { action in
                ActionButton(item: action, send: send)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, Theme.Space.xxs)
        .frame(minHeight: 22)
    }
}

private struct CardStack: View {
    let section: WindowSection
    let send: Send

    private var notes: [NoteItem] {
        section.rows.compactMap { row in
            if case .note(let note) = row { return note }
            return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if let title = section.title {
                SectionTitle(title: title, send: send)
            }
            // The first card's first action is the page's primary one; the others are plain, so
            // that one button stands out.
            ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                NoteCard(item: note, primary: index == 0, send: send)
            }
            if let footnote = section.footnote {
                Footnote(text: footnote)
            }
        }
    }
}

/// A grouped inset list: the title above, explanations under it, the rows in a rounded group
/// with hairlines between them, and the footnote below.
private struct GroupedSection: View {
    let section: WindowSection
    let send: Send

    private var layout: SectionLayout { SectionLayout(section) }

    var body: some View {
        let layout = self.layout
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if let title = section.title {
                SectionTitle(title: title, actions: layout.headerActions, send: send)
            }
            ForEach(layout.descriptions) { note in
                Text(verbatim: note.text)
                    .font(Theme.Typo.description)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 620, alignment: .leading)
                    .padding(.horizontal, Theme.Space.xxs)
            }
            if !layout.rows.isEmpty {
                RowGroup(rows: layout.rows, checks: layout.checks, copies: layout.copies, send: send)
            }
            if let shared = layout.sharedToggleDetail {
                Footnote(text: shared)
            }
            if let footnote = section.footnote {
                Footnote(text: footnote)
            }
        }
    }
}

/// Where each row of a grouped section goes.
struct SectionLayout {
    /// Untitled plain notes before the first other row: said under the title, not in the group.
    var descriptions: [NoteItem] = []
    /// A last row of buttons in a section of values: the buttons go to the title's end.
    var headerActions: [ActionItem] = []
    var rows: [WindowRow] = []
    /// The marks of the section's check lines, for the summary.
    var checks: [CheckLine] = []
    /// The detail that every app's switch in the section shares: said once, under the group.
    var sharedToggleDetail: String?
    /// A command followed by a button that copies it: the button goes into the command's box.
    var copies: [String: ActionItem] = [:]

    init(_ section: WindowSection) {
        var rows = section.rows
        while let first = rows.first, case .note(let note) = first, note.title == nil, note.tone == .neutral, note.actions.isEmpty {
            descriptions.append(note)
            rows.removeFirst()
        }
        let hasValues = rows.contains { if case .value = $0 { return true } else { return false } }
        if section.title != nil, hasValues, let last = rows.last, case .actions(_, let items) = last {
            headerActions = items
            rows.removeLast()
        }
        checks = rows.compactMap { if case .check(let line) = $0 { return line } else { return nil } }
        rows = SectionLayout.movingCopies(rows, into: &copies)
        let details = rows.flatMap { row -> [String?] in
            if case .app(let app) = row { return app.toggles.map(\.detail) }
            return []
        }
        if details.count > 1, let first = details.first, let detail = first, details.allSatisfy({ $0 == detail }) {
            sharedToggleDetail = detail
        }
        self.rows = rows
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

private struct RowGroup: View {
    let rows: [WindowRow]
    let checks: [CheckLine]
    let copies: [String: ActionItem]
    let send: Send

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 {
                    Divider()
                        .padding(.leading, Theme.Space.m)
                }
                RowView(row: row, checks: checks, copies: copies, send: send)
                    .padding(.horizontal, Theme.Space.m)
                    .padding(.vertical, Theme.Space.s - 2)
                    .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            }
        }
        .background(GroupBackground())
    }
}

/// The rounded fill of a group, with a hairline edge.
struct GroupBackground: View {
    var radius: CGFloat = Theme.Radius.medium

    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(Theme.group)
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(Theme.groupEdge, lineWidth: 1))
    }
}

struct Footnote: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(Theme.Typo.caption)
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, Theme.Space.xxs)
    }
}

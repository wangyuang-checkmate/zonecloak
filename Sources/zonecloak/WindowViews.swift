import AppKit
import SwiftUI
import ZCCore

// The main window, drawn. What it shows is decided in ZCCore (`WindowContent`); these views
// only lay the values out, one kind of view per kind of row, and hand the action of whatever
// was clicked back. Every text comes in as a finished string and is shown as it is.

/// Hands an action back to whoever owns the window.
typealias Send = @MainActor (WindowAction) -> Void

private func toneColor(_ tone: Tone) -> Color {
    switch tone {
    case .neutral: return .secondary
    case .good: return .green
    case .attention: return .orange
    case .problem: return .red
    case .busy: return .blue
    }
}

private func toneSymbol(_ tone: Tone) -> String {
    switch tone {
    case .neutral: return "info.circle"
    case .good: return "checkmark.circle.fill"
    case .attention: return "exclamationmark.triangle.fill"
    case .problem: return "exclamationmark.octagon.fill"
    case .busy: return "clock"
    }
}

struct WindowRootView: View {
    @ObservedObject var model: WindowViewModel

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                SidebarView(items: model.content.navigation, send: model.send)
                    .frame(width: 190)
                Divider()
                VStack(spacing: 0) {
                    PageView(content: model.content, send: model.send)
                    if let message = model.content.message {
                        Divider()
                        MessageBar(message: message, send: model.send)
                    }
                }
            }
            .disabled(model.content.confirmation != nil)
            .accessibilityHidden(model.content.confirmation != nil)
            if let question = model.content.confirmation {
                ConfirmationView(question: question, send: model.send)
                    .accessibilityAddTraits(.isModal)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Sidebar

private struct SidebarView: View {
    let items: [NavItem]
    let send: Send

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 30, height: 30)
                Text(verbatim: "ZoneCloak")
                    .font(.headline)
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 10)
            ForEach(items) { item in
                SidebarRow(item: item, send: send)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.primary.opacity(0.04))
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

    var body: some View {
        Button(action: { send(.go(item.page)) }, label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .frame(width: 18)
                Text(verbatim: item.title)
                Spacer(minLength: 4)
                if let badge = item.badge {
                    Text(verbatim: badge)
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange.opacity(0.85)))
                        .foregroundStyle(Color.white)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        })
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 6).fill(item.selected ? Color.accentColor.opacity(0.22) : Color.clear))
        .accessibilityIdentifier(item.id)
        .accessibilityAddTraits(item.selected ? .isSelected : [])
    }
}

// MARK: Page

private struct PageView: View {
    let content: WindowContent
    let send: Send

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: content.heading)
                        .font(.title2)
                        .fontWeight(.semibold)
                    if let subheading = content.subheading {
                        Text(verbatim: subheading)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(content.banners) { banner in
                    NoteView(item: banner, send: send)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(toneColor(banner.tone).opacity(0.12)))
                }
                ForEach(content.sections) { section in
                    SectionView(section: section, send: send)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A page of its own scroll position: one that is opened starts at its top.
        .id(content.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SectionView: View {
    let section: WindowSection
    let send: Send

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title = section.title {
                Text(verbatim: title)
                    .font(.headline)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Divider()
                    }
                    RowView(row: row, send: send)
                        .padding(.vertical, 9)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1), lineWidth: 1))
            if let footnote = section.footnote {
                Text(verbatim: footnote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct RowView: View {
    let row: WindowRow
    let send: Send

    var body: some View {
        switch row {
        case .note(let item):
            NoteView(item: item, send: send)
        case .actions(_, let items):
            ActionsView(items: items, send: send)
        case .toggle(let item):
            ToggleRow(item: item, send: send)
        case .choice(let item):
            HStack {
                ChoiceView(item: item, send: send)
                Spacer(minLength: 0)
            }
        case .app(let item):
            AppRow(item: item, send: send)
        case .zone(let item):
            ZoneRow(item: item, send: send)
        case .check(let item):
            CheckRow(item: item, send: send)
        case .search(let item):
            SearchRow(item: item, send: send)
        case .value(let item):
            ValueRow(item: item, send: send)
        case .text(let item):
            Text(verbatim: item.text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .progress(_, let text):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(verbatim: text)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Rows

struct ActionButton: View {
    let item: ActionItem
    let send: Send

    var body: some View {
        switch item.style {
        case .prominent:
            plain.buttonStyle(.borderedProminent)
        case .destructive:
            plain.buttonStyle(.bordered).tint(.red)
        case .normal:
            plain.buttonStyle(.bordered)
        }
    }

    private var plain: some View {
        Button(action: { send(item.action) }, label: {
            Text(verbatim: item.title)
        })
        .disabled(!item.enabled)
        .accessibilityIdentifier(item.id)
    }
}

private struct ActionsView: View {
    let items: [ActionItem]
    let send: Send

    var body: some View {
        HStack(spacing: 8) {
            ForEach(items) { item in
                ActionButton(item: item, send: send)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct NoteView: View {
    let item: NoteItem
    let send: Send

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if item.tone != .neutral {
                Image(systemName: toneSymbol(item.tone))
                    .foregroundStyle(toneColor(item.tone))
                    .frame(width: 18)
            }
            VStack(alignment: .leading, spacing: 5) {
                if let title = item.title {
                    Text(verbatim: title)
                        .fontWeight(.medium)
                }
                Text(verbatim: item.text)
                    .foregroundStyle(item.title == nil ? Color.primary : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !item.actions.isEmpty {
                    ActionsView(items: item.actions, send: send)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct ToggleRow: View {
    let item: ToggleItem
    let send: Send

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: item.title)
                if let detail = item.detail {
                    Text(verbatim: detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            // The switch shows what the model says; a click only asks for the change.
            Toggle(isOn: Binding(get: { item.isOn }, set: { @MainActor _ in send(item.action) }), label: {
                Text(verbatim: item.title)
            })
            .labelsHidden()
            .toggleStyle(.switch)
            .disabled(!item.enabled)
            .accessibilityIdentifier(item.id)
        }
    }
}

private struct ChoiceView: View {
    let item: ChoiceItem
    let send: Send

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: item.title)
                .foregroundStyle(.secondary)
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

/// Icons of apps by where the app is; asking the system for one is not free, and a list is drawn often.
@MainActor
private enum AppIcons {
    private static var known: [String: NSImage] = [:]

    /// `nil` when nothing is at that path (the system would hand out the icon of a blank document).
    static func icon(_ path: String) -> NSImage? {
        if let image = known[path] { return image }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        // Of the app itself: for a path that is a link (Safari's in the Applications folder) the
        // system draws the arrow of an alias on the icon.
        let image = NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
        known[path] = image
        return image
    }
}

private struct AppRow: View {
    let item: AppItem
    let send: Send

    /// A row with nothing to set and nothing to explain (an app in a list) is one line, its
    /// buttons at the end of it.
    private var isPlain: Bool {
        item.mode == nil && item.enforce == nil && item.detail == nil && item.enforceNote == nil
    }

    var body: some View {
        if isPlain {
            HStack(alignment: .center, spacing: 10) {
                icon
                    .frame(width: 28, height: 28)
                Text(verbatim: item.name)
                    .fontWeight(.medium)
                if !item.status.isEmpty {
                    Text(verbatim: item.status)
                        .font(.callout)
                        .foregroundStyle(toneColor(item.tone))
                }
                Spacer(minLength: 8)
                ForEach(item.actions) { action in
                    ActionButton(item: action, send: send)
                }
            }
        } else {
            full
        }
    }

    private var full: some View {
        HStack(alignment: .top, spacing: 10) {
            icon
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(verbatim: item.name)
                        .fontWeight(.medium)
                    if !item.status.isEmpty {
                        Text(verbatim: item.status)
                            .font(.callout)
                            .foregroundStyle(toneColor(item.tone))
                    }
                    Spacer(minLength: 0)
                }
                if let detail = item.detail {
                    Text(verbatim: detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let mode = item.mode {
                    ChoiceView(item: mode, send: send)
                }
                if let enforce = item.enforce {
                    ChoiceView(item: enforce, send: send)
                }
                if let note = item.enforceNote {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.orange)
                        Text(verbatim: note)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !item.actions.isEmpty {
                    ActionsView(items: item.actions, send: send)
                }
            }
        }
    }

    @ViewBuilder private var icon: some View {
        if let path = item.path, let image = AppIcons.icon(path) {
            Image(nsImage: image)
                .resizable()
        } else {
            Image(systemName: "app.dashed")
                .resizable()
                .foregroundStyle(.secondary)
        }
    }
}

private struct ZoneRow: View {
    let item: ZoneItem
    let send: Send

    var body: some View {
        Button(action: { send(item.action) }, label: {
            HStack(spacing: 8) {
                Image(systemName: item.selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(item.selected ? Color.accentColor : Color.secondary)
                    .frame(width: 18)
                Text(verbatim: item.title)
                    .fontWeight(item.selected ? .semibold : .regular)
                Spacer(minLength: 8)
                Text(verbatim: item.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        })
        .buttonStyle(.plain)
        .accessibilityIdentifier(item.id)
        .accessibilityAddTraits(item.selected ? .isSelected : [])
    }
}

private struct CheckRow: View {
    let item: CheckLine
    let send: Send

    private var symbol: String {
        switch item.mark {
        case .pass, .done: return "checkmark.circle.fill"
        case .fail: return "xmark.octagon.fill"
        case .unknown: return "questionmark.circle"
        case .skipped: return "minus.circle"
        case .info: return "info.circle"
        case .attention: return "exclamationmark.triangle.fill"
        case .todo: return "circle"
        }
    }

    private var color: Color {
        switch item.mark {
        case .pass, .done: return .green
        case .fail: return .red
        case .unknown, .attention: return .orange
        case .skipped, .info, .todo: return .secondary
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: item.markText)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(color)
                    Text(verbatim: item.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let detail = item.detail {
                    Text(verbatim: detail)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let action = item.action {
                ActionButton(item: action, send: send)
            }
        }
    }
}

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
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(item.placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier(item.id)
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

private struct ValueRow: View {
    let item: ValueItem
    let send: Send

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: item.label)
                .foregroundStyle(.secondary)
                .frame(width: 120, alignment: .leading)
            Text(verbatim: item.value)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            if let action = item.action {
                ActionButton(item: action, send: send)
            }
        }
    }
}

// MARK: Message and confirmation

private struct MessageBar: View {
    let message: MessageItem
    let send: Send

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: toneSymbol(message.tone))
                .foregroundStyle(toneColor(message.tone))
            Text(verbatim: message.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            ActionButton(item: message.dismiss, send: send)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(toneColor(message.tone).opacity(0.1))
    }
}

private struct ConfirmationView: View {
    let question: ConfirmationItem
    let send: Send

    var body: some View {
        ZStack {
            // Covers the window: nothing behind it can be clicked while the question is open.
            Color.black.opacity(0.3)
                .contentShape(Rectangle())
                .onTapGesture {}
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: question.title)
                    .font(.headline)
                Text(verbatim: question.text)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    ActionButton(item: question.cancel, send: send)
                        .keyboardShortcut(.cancelAction)
                    ActionButton(item: question.confirm, send: send)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 420)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.15), lineWidth: 1))
            .shadow(radius: 20)
        }
    }
}

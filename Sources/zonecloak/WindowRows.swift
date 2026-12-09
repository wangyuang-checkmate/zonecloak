import AppKit
import SwiftUI
import ZCCore

// The rows of a grouped section (0.4.2), one view per kind of `WindowRow`. Labels sit on the
// left in the primary text colour, values and states on the right, controls at the end; second
// lines are captions in the secondary colour. States are pills: a word on its tone's tint.

struct RowView: View {
    let row: WindowRow
    /// The section's check lines, for the summary a toned note above them carries.
    var checks: [CheckLine] = []
    /// Copy buttons that belong in a command's box, by the command's row.
    var copies: [String: ActionItem] = [:]
    let send: Send

    var body: some View {
        switch row {
        case .note(let item):
            if item.tone != .neutral, item.title == nil, checks.count > 1 {
                CheckSummaryRow(item: item, checks: checks, send: send)
            } else {
                NoteRow(item: item, send: send)
            }
        case .actions(_, let items):
            ActionsRow(items: items, send: send)
        case .toggle(let item):
            ToggleRow(item: item, showsDetail: true, send: send)
        case .choice(let item):
            ChoiceRow(item: item, send: send)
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
            CommandBox(item: item, copy: copies[item.id], send: send)
        case .progress(_, let text):
            ProgressRow(text: text)
        case .disclosure(let item):
            // 0.4.3 rows: drawn plainly until the redesigned views take them over.
            DisclosureGroup(item.title) {
                ForEach(item.rows) { nested in RowView(row: nested, send: send) }
            }
        case .summary(let item):
            DisclosureGroup(isExpanded: .constant(item.expanded)) {
                ForEach(item.rows) { nested in RowView(row: nested, send: send) }
            } label: {
                LabeledContent(item.label, value: item.value)
            }
        case .listFooter(let item):
            HStack {
                if let add = item.add { ActionButton(item: add, send: send) }
            }
        }
    }
}

// MARK: Small parts

/// A state in a word, on its tone's tint.
struct StatusTag: View {
    let text: String
    let tone: Tone

    var body: some View {
        let colors = Theme.tone(tone)
        Text(verbatim: text)
            .font(Theme.Typo.captionEmphasis)
            .foregroundStyle(colors.text)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(Capsule().fill(colors.fill))
    }
}

/// A row's first line and its caption.
private struct TitleAndCaption: View {
    let title: String
    let caption: String?
    var emphasized = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(emphasized ? Theme.Typo.bodyEmphasis : Theme.Typo.body)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            if let caption = caption {
                Text(verbatim: caption)
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: Rows

private struct NoteRow: View {
    let item: NoteItem
    let send: Send

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s - 2) {
            if item.tone != .neutral {
                Image(systemName: Theme.symbol(item.tone))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Theme.tone(item.tone).symbol)
                    .frame(width: 18)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                if let title = item.title {
                    Text(verbatim: title)
                        .font(Theme.Typo.bodyEmphasis)
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(verbatim: item.text)
                    .font(item.title == nil ? Theme.Typo.body : Theme.Typo.description)
                    .foregroundStyle(item.title == nil ? Theme.text : Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if !item.actions.isEmpty {
                    ActionsRow(items: item.actions, send: send)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A finished check's outcome above its lines: a large symbol, the sentence, and how many lines
/// are in each state, in the lines' own words ("5 OK", "1 Problem").
private struct CheckSummaryRow: View {
    let item: NoteItem
    let checks: [CheckLine]
    let send: Send

    struct Count: Identifiable {
        let text: String
        let tone: Tone
        var id: String { text }
    }

    /// Each mark's word with its count, in the order the lines first use it.
    private var counts: [Count] {
        var order: [String] = []
        var number: [String: Int] = [:]
        var tones: [String: Tone] = [:]
        for line in checks where line.mark != .info && line.mark != .todo {
            if number[line.markText] == nil { order.append(line.markText) }
            number[line.markText, default: 0] += 1
            tones[line.markText] = CheckRow.tone(line.mark)
        }
        return order.map { Count(text: "\(number[$0] ?? 0) \($0)", tone: tones[$0] ?? .neutral) }
    }

    var body: some View {
        let colors = Theme.tone(item.tone)
        HStack(alignment: .center, spacing: Theme.Space.s) {
            Image(systemName: Theme.symbol(item.tone))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(colors.symbol)
                .frame(width: 34, height: 34)
                .background(Circle().fill(colors.fill))
                .accessibilityHidden(true)
            Text(verbatim: item.text)
                .font(Theme.Typo.bodyEmphasis)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Theme.Space.xs)
            ForEach(counts) { count in
                StatusTag(text: count.text, tone: count.tone)
            }
        }
        .padding(.vertical, 2)
    }
}

struct ToggleRow: View {
    let item: ToggleItem
    let showsDetail: Bool
    let send: Send

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            TitleAndCaption(title: item.title, caption: showsDetail ? item.detail : nil)
                .frame(maxWidth: .infinity, alignment: .leading)
            // The switch shows what the model says; a click only asks for the change.
            Toggle(isOn: Binding(get: { item.isOn }, set: { @MainActor _ in send(item.action) }), label: {
                Text(verbatim: item.title)
            })
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(Theme.accent)
            .disabled(!item.enabled)
            .accessibilityIdentifier(item.id)
        }
    }
}

private struct ChoiceRow: View {
    let item: ChoiceItem
    let send: Send

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Text(verbatim: item.title)
                .font(Theme.Typo.body)
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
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

private struct AppIcon: View {
    let path: String?

    var body: some View {
        if let path = path, let image = AppIcons.icon(path) {
            Image(nsImage: image)
                .resizable()
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
        }
    }
}

/// One app: its icon, its name and state, then what can be set and done for it, aligned at the end.
private struct AppRow: View {
    let item: AppItem
    let send: Send

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            AppIcon(path: item.path)
            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                AppNameLine(item: item, send: send)
                if let detail = item.detail {
                    Text(verbatim: detail)
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(item.toggles) { toggle in
                    AppToggleLine(item: toggle, send: send)
                }
                if let note = item.note {
                    AppNoteLine(text: note)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The name, the state, and the app's buttons on the same line.
private struct AppNameLine: View {
    let item: AppItem
    let send: Send

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.xs) {
            Text(verbatim: item.name)
                .font(Theme.Typo.bodyEmphasis)
                .foregroundStyle(Theme.text)
                .lineLimit(2)
            if !item.status.isEmpty {
                StatusTag(text: item.status, tone: item.tone)
            }
            Spacer(minLength: Theme.Space.xs)
            ForEach(item.actions) { action in
                ActionButton(item: action, send: send)
                    .controlSize(.small)
            }
        }
        .frame(minHeight: 32)
    }
}

/// A switch of the app's own: its title as a caption and the switch at the end. Its detail, the
/// same for every app, is said once under the list (`SectionLayout.sharedToggleDetail`), or here
/// when it differs.
private struct AppToggleLine: View {
    let item: ToggleItem
    let send: Send

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            Text(verbatim: item.title)
                .font(Theme.Typo.description)
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(item.detail ?? "")
            Toggle(isOn: Binding(get: { item.isOn }, set: { @MainActor _ in send(item.action) }), label: {
                Text(verbatim: item.title)
            })
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(Theme.accent)
            .disabled(!item.enabled)
            .accessibilityIdentifier(item.id)
        }
    }
}

private struct AppNoteLine: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.attention.symbol)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A zone that can be chosen with one click: a radio mark, the city, the zone and its offset, and
/// the time there now.
private struct ZoneRow: View {
    let item: ZoneItem
    let send: Send

    var body: some View {
        Button(action: { send(item.action) }, label: {
            HStack(spacing: Theme.Space.s - 2) {
                Image(systemName: item.selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(item.selected ? Theme.accent : Theme.secondaryText)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(verbatim: item.title)
                    .font(item.selected ? Theme.Typo.bodyEmphasis : Theme.Typo.body)
                    .foregroundStyle(Theme.text)
                Text(verbatim: item.detail)
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: Theme.Space.xs)
                if let zone = item.zone {
                    ZoneTime(zone: zone, font: Theme.Typo.clockSmall)
                        .foregroundStyle(Theme.text)
                }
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

private struct CheckRow: View {
    let item: CheckLine
    let send: Send

    static func tone(_ mark: CheckLine.Mark) -> Tone {
        switch mark {
        case .pass, .done: return .good
        case .fail: return .problem
        case .unknown, .attention: return .attention
        case .skipped, .info, .todo: return .neutral
        }
    }

    private var symbol: String {
        switch item.mark {
        case .pass, .done: return "checkmark.circle.fill"
        case .fail: return "xmark.octagon.fill"
        case .unknown: return "questionmark.circle.fill"
        case .skipped: return "minus.circle"
        case .info: return "info.circle"
        case .attention: return "exclamationmark.triangle.fill"
        case .todo: return "clock"
        }
    }

    var body: some View {
        let tone = CheckRow.tone(item.mark)
        HStack(alignment: .top, spacing: Theme.Space.s - 2) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(Theme.tone(tone).symbol)
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            TitleAndCaption(title: item.text, caption: item.detail)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            // The mark in words: a note needs none (its symbol says it), every other line has one.
            if item.mark != .info {
                StatusTag(text: item.markText, tone: tone)
            }
            if let action = item.action {
                ActionButton(item: action, send: send)
                    .controlSize(.small)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(item.markText): \(item.text)"))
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
        HStack(spacing: Theme.Space.xs) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
            TextField(item.placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(Theme.Typo.body)
                .accessibilityIdentifier(item.id)
        }
        .padding(.horizontal, Theme.Space.s - 2)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.small).fill(Theme.inset))
        .onChange(of: text) {
            if text != item.text { send(.setQuery(item.field, text)) }
        }
        .onChange(of: item.text) {
            // The model emptied or replaced the query (after a choice was made).
            if text != item.text { text = item.text }
        }
    }
}

/// A label and its value, as System Settings shows them: the label on the left, the value on
/// the right; a value that names a zone has the time there beside it.
private struct ValueRow: View {
    let item: ValueItem
    let send: Send

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            Text(verbatim: item.label)
                .font(Theme.Typo.body)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: Theme.Space.m)
            Text(verbatim: item.value)
                .font(Theme.Typo.body)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let zone = item.zone {
                ZoneTime(zone: zone, font: Theme.Typo.clockSmall)
                    .foregroundStyle(Theme.text)
            }
            if let action = item.action {
                ActionButton(item: action, send: send)
                    .controlSize(.small)
            }
        }
    }
}

private struct ProgressRow: View {
    let text: String

    var body: some View {
        HStack(spacing: Theme.Space.s - 2) {
            ProgressView()
                .controlSize(.small)
            Text(verbatim: text)
                .font(Theme.Typo.body)
                .foregroundStyle(Theme.secondaryText)
        }
        .frame(minHeight: 28)
    }
}

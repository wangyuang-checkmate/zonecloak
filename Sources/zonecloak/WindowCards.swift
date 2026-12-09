import AppKit
import SwiftUI
import ZCCore

// The window's small parts (0.4.3): buttons, the state symbol, the ⓘ popover, the time in a zone,
// the Overview's status header, the command well, app icons and the "+ / −" under a list. Each is
// drawn from ZCCore values only, in the system's colours and text styles (`Theme`).

/// Whether the views are inside the system's grouped form (0.4.4), which insets its rows and
/// draws the groups, the hairlines and the headers' places itself.
private struct InSystemFormKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var inSystemForm: Bool {
        get { self[InSystemFormKey.self] }
        set { self[InSystemFormKey.self] = newValue }
    }
}

/// A row's padding inside its group. In the system's form (the pages) the form insets the row
/// and the row only keeps its least height; in a group of our own (a sheet) 12 from the group's
/// edge, 8 above and below, at least 36 high.
private struct RowPadding: ViewModifier {
    @Environment(\.inSystemForm) private var inForm

    func body(content: Content) -> some View {
        if inForm {
            content
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, minHeight: Theme.formRowHeight, alignment: .leading)
        } else {
            content
                .padding(.horizontal, Theme.Space.m)
                .padding(.vertical, Theme.Space.s)
                .frame(maxWidth: .infinity, minHeight: Theme.rowHeight, alignment: .leading)
        }
    }
}

/// Text that starts at the rows' text edge: 12 in from a group of our own; in the system's
/// form, where the form places headers and footers, nothing.
private struct TextEdge: ViewModifier {
    @Environment(\.inSystemForm) private var inForm

    func body(content: Content) -> some View {
        content.padding(.horizontal, inForm ? 0 : Theme.Space.m)
    }
}

extension View {
    func rowPadding() -> some View {
        modifier(RowPadding())
    }

    func textEdge() -> some View {
        modifier(TextEdge())
    }
}

// MARK: Buttons

/// One button of the model, in the style it asks for: the prominent one in the accent colour, a
/// quiet one as a link (its title in the accent colour, so that it reads as something to click,
/// not as a dimmed label), everything else a regular push button. `quiet` marks the row of
/// links at the end of the Issues, which stands at the text edge.
struct ActionButton: View {
    let item: ActionItem
    var quiet = false
    var shortcut: KeyboardShortcut? = nil
    let send: Send

    var body: some View {
        switch item.style {
        case .prominent:
            button.buttonStyle(.borderedProminent)
        case .destructive, .normal:
            button.buttonStyle(.bordered)
        case .borderless:
            button.buttonStyle(.link)
        }
    }

    private var button: some View {
        Button(role: item.style == .destructive ? ButtonRole.destructive : nil, action: { send(item.action) }, label: {
            Text(verbatim: item.title)
        })
        .keyboardShortcut(shortcut)
        .disabled(!item.enabled)
        .accessibilityIdentifier(item.id)
    }
}

/// Buttons at the end of a row: in the model's order, the last one rightmost. A row of quiet
/// buttons only stands at the text edge instead.
struct ActionsRow: View {
    let items: [ActionItem]
    let send: Send

    var body: some View {
        let quiet = !items.isEmpty && items.allSatisfy { $0.style == .borderless }
        HStack(spacing: Theme.Space.s) {
            if !quiet { Spacer(minLength: 0) }
            ForEach(items) { item in
                ActionButton(item: item, quiet: quiet, send: send)
            }
            if quiet { Spacer(minLength: 0) }
        }
    }
}

// MARK: State symbol

/// A tone as a 14-point symbol in its colour, in a column of its own so that the titles after it
/// line up; a small spinner while something is under way. No background behind it.
struct ToneSymbol: View {
    let tone: Tone

    var body: some View {
        Group {
            if tone == .busy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: Theme.symbol(tone))
                    .font(Theme.Typo.rowSymbol)
                    .foregroundStyle(Theme.color(tone))
            }
        }
        .frame(width: Theme.symbolColumn)
        .accessibilityHidden(true)
    }
}

// MARK: ⓘ

/// The longer explanation behind an ⓘ, in a popover 320 points wide; settings that belong with it
/// (an app's "Include helper processes") are switches under the text.
struct InfoButton: View {
    let text: String?
    var toggles: [ToggleItem] = []
    let send: Send
    @State private var shown = false

    var body: some View {
        Button(action: { shown.toggle() }, label: {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
        })
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(verbatim: text ?? toggles.first?.title ?? ""))
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                if let text = text {
                    Text(verbatim: text)
                        .font(Theme.Typo.description)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(toggles) { toggle in
                    HStack(alignment: .center, spacing: Theme.Space.s) {
                        Text(verbatim: toggle.title)
                            .font(Theme.Typo.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        SwitchControl(item: toggle, send: send)
                    }
                }
            }
            .padding(16)
            .frame(width: 320, alignment: .leading)
        }
    }
}

/// A switch that shows what the model says; a click only asks for the change.
struct SwitchControl: View {
    let item: ToggleItem
    let send: Send

    var body: some View {
        Toggle(isOn: Binding(get: { item.isOn }, set: { @MainActor _ in send(item.action) }), label: {
            Text(verbatim: item.title)
        })
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.small)
        .disabled(!item.enabled)
        .accessibilityIdentifier(item.id)
    }
}

/// A checkbox with its label, for an app ticked to be added.
struct CheckboxControl<Label: View>: View {
    let item: ToggleItem
    let send: Send
    let label: Label

    init(item: ToggleItem, send: @escaping Send, @ViewBuilder label: () -> Label) {
        self.item = item
        self.send = send
        self.label = label()
    }

    var body: some View {
        Toggle(isOn: Binding(get: { item.isOn }, set: { @MainActor _ in send(item.action) }), label: {
            label
        })
        .toggleStyle(.checkbox)
        .disabled(!item.enabled)
        .accessibilityIdentifier(item.id)
    }
}

// MARK: Time

/// The time in a zone, formatted for the window's language (r6-6 §1.11): 24-hour in Chinese,
/// the region's own way in English ("1:58 PM" in the United States).
@MainActor
enum ZoneClock {
    private static var formatters: [String: DateFormatter] = [:]

    static func formatter(_ zone: ZoneID, _ language: Language) -> DateFormatter? {
        let key = zone + "|" + language.rawValue
        if let known = formatters[key] { return known }
        guard let timeZone = TimeZone(identifier: zone) else { return nil }
        let formatter = DateFormatter()
        let region = Locale.current.region?.identifier ?? "US"
        formatter.locale = Locale(identifier: language == .zhHans ? "zh-Hans" : "en_" + region)
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        formatters[key] = formatter
        return formatter
    }

    static func string(_ zone: ZoneID, _ language: Language, at date: Date) -> String {
        formatter(zone, language)?.string(from: date) ?? ""
    }

    /// The time with its AM/PM marker smaller (`marker`), for the header's clock.
    static func attributed(_ zone: ZoneID, _ language: Language, at date: Date, marker: Font) -> AttributedString {
        guard let formatter = formatter(zone, language) else { return AttributedString("") }
        var text = AttributedString(formatter.string(from: date))
        for symbol in [formatter.amSymbol, formatter.pmSymbol] {
            guard let symbol = symbol, !symbol.isEmpty, let range = text.range(of: symbol) else { continue }
            // Named by its key: AppKit's scope has a font attribute of the same name.
            text[range][AttributeScopes.SwiftUIAttributes.FontAttribute.self] = marker
        }
        return text
    }
}

/// The time now in a zone, kept current: a minute is the finest step anything here shows.
struct ZoneTime: View {
    let zone: ZoneID
    @Environment(\.windowLanguage) private var language

    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(verbatim: ZoneClock.string(zone, language, at: context.date))
                .monospacedDigit()
        }
    }
}

// MARK: Status header

/// The Overview's status (r6-6 §1.1), the same in every state and without a fill: a 28-point
/// symbol, the title and one line under it, and at the trailing end one button or, while
/// protected on a verified VPN location, the clock of that zone with its city.
struct StatusHeaderView: View {
    let header: StatusHeader
    let send: Send
    @Environment(\.windowLanguage) private var language

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.m) {
            Group {
                if header.kind == .connecting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: Theme.symbol(header.kind))
                        .font(Theme.Typo.headerSymbol)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Theme.color(header.kind))
                }
            }
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: header.title)
                    .font(Theme.Typo.statusTitle)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle = header.subtitle {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                        Text(verbatim: subtitle)
                            .font(language == .zhHans ? Theme.Typo.body : Theme.Typo.description)
                            .lineSpacing(language == .zhHans ? 3 : 0)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let info = header.info {
                            InfoButton(text: info, send: send)
                        }
                    }
                }
            }
            .frame(maxWidth: Theme.textWidth, alignment: .leading)
            Spacer(minLength: Theme.Space.m)
            // The model gives one or the other; were it both, the button is what may not go.
            if let action = header.action {
                ActionButton(item: action, send: send)
                    .fixedSize()
            } else if let clock = header.clock {
                HeaderClock(clock: clock)
            }
        }
        .padding(.vertical, Theme.Space.s)
        .accessibilityElement(children: .contain)
    }
}

/// The time in the zone of the VPN location, large and light, with the city under it.
private struct HeaderClock: View {
    let clock: StatusHeader.Clock
    @Environment(\.windowLanguage) private var language

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            TimelineView(.everyMinute) { context in
                Text(ZoneClock.attributed(clock.zone, language, at: context.date, marker: Theme.Typo.clockMarker))
                    .font(Theme.Typo.clock)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            Text(verbatim: clock.city)
                .font(Theme.Typo.caption)
                .foregroundStyle(.secondary)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

// MARK: Command

/// A command to run in Terminal: one line, monospaced and selectable, in a well that scrolls
/// sideways rather than break it, with the button that copies it at its end.
struct CommandBox: View {
    let item: TextItem
    let copy: ActionItem?
    let send: Send

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s) {
            if item.text.contains("\n") {
                Text(verbatim: item.text)
                    .font(Theme.Typo.code)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
                    .padding(.horizontal, Theme.Space.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: Theme.wellRadius).fill(Theme.well))
            } else {
                ScrollView(.horizontal) {
                    Text(verbatim: item.text)
                        .font(Theme.Typo.code)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.vertical, 6)
                        .padding(.horizontal, Theme.Space.s)
                }
                .scrollIndicators(.never)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.wellRadius).fill(Theme.well))
            }
            if let copy = copy {
                ActionButton(item: copy, send: send)
                    .fixedSize()
            }
        }
    }
}

// MARK: App icons

/// Icons of apps by where the app is; asking the system for one is not free, and a list is drawn often.
@MainActor
enum AppIcons {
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

struct AppIcon: View {
    let path: String?
    var size: CGFloat = 20

    var body: some View {
        if let path = path, let image = AppIcons.icon(path) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: size * 0.8, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

// MARK: List footer

/// The "+ / −" under a list (the Login Items pattern): "+" adds, "−" removes the selected row
/// when the model says it can be removed.
struct ListFooterBar: View {
    let footer: ListFooterItem
    let selection: String?
    let send: Send

    var body: some View {
        let removal = selection.flatMap { footer.removal(for: $0) }
        HStack(spacing: 0) {
            if let add = footer.add {
                Button(action: { send(add.action) }, label: {
                    Image(systemName: "plus")
                        .frame(width: 24, height: 20)
                        .contentShape(Rectangle())
                })
                .buttonStyle(.borderless)
                .disabled(!add.enabled)
                .help(add.title)
                .accessibilityLabel(Text(verbatim: add.title))
                .accessibilityIdentifier(add.id)
                Divider()
                    .frame(height: 16)
            }
            Button(action: {
                if let removal = removal { send(removal.action) }
            }, label: {
                Image(systemName: "minus")
                    .frame(width: 24, height: 20)
                    .contentShape(Rectangle())
            })
            .buttonStyle(.borderless)
            .disabled(!(removal?.enabled ?? false))
            .help(removal?.title ?? "")
            .accessibilityLabel(Text(verbatim: removal?.title ?? ""))
            .accessibilityIdentifier(removal?.id ?? footer.id + ".remove")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.s)
        .padding(.vertical, Theme.Space.xs)
    }
}

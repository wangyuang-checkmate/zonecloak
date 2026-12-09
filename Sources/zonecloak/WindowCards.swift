import AppKit
import SwiftUI
import ZCCore

// The window's cards (0.4.2): the Overview's status hero, the cards of what wants doing, the
// command box, the message at the foot of the page and the confirmation that covers the window.
// Each is drawn from ZCCore values only; `Theme` holds their colours, gaps and fonts.

// MARK: Buttons

/// One button of the model. `emphasized` makes a normal action the primary one of its card.
struct ActionButton: View {
    let item: ActionItem
    var emphasized = false
    let send: Send

    var body: some View {
        switch item.style {
        case .prominent:
            plain.buttonStyle(.borderedProminent).tint(Theme.accent)
        case .destructive:
            plain.buttonStyle(.bordered).tint(.red)
        case .borderless:
            plain.buttonStyle(.borderless)
        case .normal:
            if emphasized {
                plain.buttonStyle(.borderedProminent).tint(Theme.accent)
            } else {
                plain.buttonStyle(.bordered)
            }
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

/// Buttons at the end of a row or a card. The first is the most important one and stands
/// rightmost, where a Mac puts the default button.
struct ActionsRow: View {
    let items: [ActionItem]
    var emphasizeFirst = false
    let send: Send

    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            Spacer(minLength: 0)
            ForEach(Array(items.enumerated().reversed()), id: \.element.id) { index, item in
                ActionButton(item: item, emphasized: emphasizeFirst && index == 0 && item.enabled, send: send)
            }
        }
    }
}

// MARK: Hero

/// The Overview's status: the emblem, the headline and its sentence, the zone of the exit with its
/// local time in large numerals, and the actions of the status. The protected state is drawn on
/// the brand's indigo; every other state on a plain card with its tone in the emblem.
struct HeroCard: View {
    let section: WindowSection
    let status: StatusSummary?
    let send: Send

    private var note: NoteItem? {
        for case .note(let item) in section.rows { return item }
        return nil
    }

    private var otherRows: [WindowRow] {
        section.rows.filter { if case .note = $0 { return false } else { return true } }
    }

    private var emblem: StatusSummary.Emblem { status?.emblem ?? .attention }
    private var branded: Bool { emblem == .protected }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(alignment: .center, spacing: 18) {
                HeroEmblem(emblem: emblem, branded: branded)
                if let note = note {
                    HeroText(note: note, branded: branded, send: send)
                }
                Spacer(minLength: 0)
                if let zone = status?.zone {
                    HeroZone(zone: zone, branded: branded)
                }
            }
            ForEach(otherRows) { row in
                RowView(row: row, checks: [], send: send)
            }
        }
        .padding(Theme.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HeroBackground(branded: branded))
        .accessibilityElement(children: .contain)
    }
}

private struct HeroBackground: View {
    let branded: Bool

    var body: some View {
        if branded {
            RoundedRectangle(cornerRadius: Theme.Radius.large)
                .fill(LinearGradient(colors: [Theme.heroTop, Theme.heroBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
        } else {
            GroupBackground(radius: Theme.Radius.large)
        }
    }
}

private struct HeroEmblem: View {
    let emblem: StatusSummary.Emblem
    let branded: Bool

    var body: some View {
        let colors = Theme.tone(emblem)
        Image(systemName: Theme.symbol(emblem))
            .font(.system(size: 30, weight: .semibold))
            .foregroundStyle(branded ? Color.white : colors.symbol)
            .frame(width: 60, height: 60)
            .background(RoundedRectangle(cornerRadius: 18).fill(branded ? Color.white.opacity(0.14) : colors.fill))
            .accessibilityHidden(true)
    }
}

private struct HeroText: View {
    let note: NoteItem
    let branded: Bool
    let send: Send

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            if let title = note.title {
                Text(verbatim: title)
                    .font(Theme.Typo.heroTitle)
                    .foregroundStyle(branded ? Color.white : Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(verbatim: note.text)
                .font(Theme.Typo.description)
                .foregroundStyle(branded ? Color.white.opacity(0.86) : Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if !note.actions.isEmpty {
                HStack(spacing: Theme.Space.xs) {
                    ForEach(note.actions) { action in
                        ActionButton(item: action, send: send)
                    }
                }
                .padding(.top, Theme.Space.xs)
            }
        }
        .frame(maxWidth: 460, alignment: .leading)
    }
}

private struct HeroZone: View {
    let zone: ZoneSummary
    let branded: Bool

    private var secondary: Color { branded ? Color.white.opacity(0.8) : Theme.secondaryText }

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Rectangle()
                .fill(branded ? Color.white.opacity(0.18) : Theme.separator)
                .frame(width: 1, height: 64)
            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: zone.caption)
                    .font(Theme.Typo.captionEmphasis)
                    .foregroundStyle(secondary)
                ZoneTime(zone: zone.zone, font: Theme.Typo.clock)
                    .foregroundStyle(branded ? Color.white : Theme.text)
                Text(verbatim: zone.line)
                    .font(Theme.Typo.description)
                    .foregroundStyle(secondary)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// The time now in a zone, kept current: a minute is the finest step anything here shows.
struct ZoneTime: View {
    let zone: ZoneID
    let font: Font

    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(verbatim: ZoneTime.format(zone, at: context.date))
                .font(font)
                .monospacedDigit()
        }
    }

    /// One formatter per zone: making one is not free, and the time is drawn every minute.
    @MainActor private static var formatters: [ZoneID: DateFormatter] = [:]

    @MainActor static func format(_ zone: ZoneID, at date: Date) -> String {
        if let known = formatters[zone] { return known.string(from: date) }
        guard let timeZone = TimeZone(identifier: zone) else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale.autoupdatingCurrent
        formatter.timeZone = timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        formatters[zone] = formatter
        return formatter.string(from: date)
    }
}

// MARK: Cards

/// A thing of its own: what wants doing, why the apps are frozen, a banner over the page. A
/// tinted badge with the tone's symbol, the title, the text, and the buttons at the end.
struct NoteCard: View {
    let item: NoteItem
    var primary = false
    let send: Send

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            if item.tone != .neutral {
                ToneBadge(tone: item.tone)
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
                    ActionsRow(items: item.actions, emphasizeFirst: primary, send: send)
                        .padding(.top, Theme.Space.xs)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, Theme.Space.m)
        .background(GroupBackground())
        .accessibilityElement(children: .contain)
    }
}

/// A tone's symbol on a small tinted square.
struct ToneBadge: View {
    let tone: Tone

    var body: some View {
        let colors = Theme.tone(tone)
        Image(systemName: Theme.symbol(tone))
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(colors.symbol)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.small).fill(colors.fill))
            .accessibilityHidden(true)
    }
}

/// A command to run in Terminal: monospaced, selectable, in an inset well, with the button that
/// copies it at its end when the model has one for it.
struct CommandBox: View {
    let item: TextItem
    let copy: ActionItem?
    let send: Send

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s - 2) {
            Text(verbatim: item.text)
                .font(Theme.Typo.mono)
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let copy = copy {
                Button(action: { send(copy.action) }, label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 22)
                })
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!copy.enabled)
                .help(copy.title)
                .accessibilityLabel(Text(verbatim: copy.title))
                .accessibilityIdentifier(copy.id)
            }
        }
        .padding(.vertical, Theme.Space.xs)
        .padding(.leading, Theme.Space.s)
        .padding(.trailing, Theme.Space.xs)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.small).fill(Theme.inset))
    }
}

// MARK: Message and confirmation

/// The outcome of the last thing that was asked for: a card that floats at the foot of the page
/// until it is dismissed.
struct MessageToast: View {
    let message: MessageItem
    let send: Send

    var body: some View {
        let colors = Theme.tone(message.tone)
        HStack(alignment: .center, spacing: Theme.Space.s - 2) {
            Image(systemName: Theme.symbol(message.tone))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(colors.symbol)
                .accessibilityHidden(true)
            Text(verbatim: message.text)
                .font(Theme.Typo.description)
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Theme.Space.xs)
            ActionButton(item: message.dismiss, send: send)
                .controlSize(.small)
        }
        .padding(.vertical, Theme.Space.s - 2)
        .padding(.horizontal, Theme.Space.m)
        .frame(maxWidth: 560)
        .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.groupEdge, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.18), radius: 16, x: 0, y: 6)
        .accessibilityElement(children: .contain)
    }
}

/// A question that covers the window, drawn as a Mac's alert: the app's icon, the question, what
/// it means, and the two answers side by side, the one that does it on the right.
struct ConfirmationView: View {
    let question: ConfirmationItem
    let send: Send

    var body: some View {
        ZStack {
            // Covers the window: nothing behind it can be clicked while the question is open.
            Color.black.opacity(0.28)
                .contentShape(Rectangle())
                .onTapGesture {}
            ConfirmationCard(question: question, send: send)
        }
    }
}

private struct ConfirmationCard: View {
    let question: ConfirmationItem
    let send: Send

    var body: some View {
        VStack(spacing: Theme.Space.xs) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
                .accessibilityHidden(true)
            Text(verbatim: question.title)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Theme.Space.xxs)
            Text(verbatim: question.text)
                .font(Theme.Typo.description)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Space.xs) {
                ConfirmationButton(item: question.cancel, isConfirm: false, send: send)
                    .keyboardShortcut(.cancelAction)
                ConfirmationButton(item: question.confirm, isConfirm: true, send: send)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, Theme.Space.s)
        }
        .padding(.top, Theme.Space.xl)
        .padding(.horizontal, Theme.Space.l)
        .padding(.bottom, Theme.Space.l)
        .frame(width: 320)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.large).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.large).stroke(Theme.groupEdge, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.3), radius: 24, x: 0, y: 10)
    }
}

/// One of the two answers, as wide as the other.
private struct ConfirmationButton: View {
    let item: ActionItem
    let isConfirm: Bool
    let send: Send

    private var tint: Color { item.style == .destructive ? Color.red : Theme.accent }

    var body: some View {
        if isConfirm {
            label.buttonStyle(.borderedProminent).tint(tint)
        } else {
            label.buttonStyle(.bordered)
        }
    }

    private var label: some View {
        Button(action: { send(item.action) }, label: {
            Text(verbatim: item.title)
                .frame(maxWidth: .infinity)
        })
        .controlSize(.large)
        .disabled(!item.enabled)
        .accessibilityIdentifier(item.id)
    }
}

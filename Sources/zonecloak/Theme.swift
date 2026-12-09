import AppKit
import SwiftUI
import ZCCore

// The window's design tokens (0.4.3, r6-6 §2): every colour comes from the system, so that the
// user's accent colour, appearance and text size apply by themselves; state is a coloured SF
// Symbol and a word, never a tile, a pill or a gradient. The brand's colours live in the app icon
// only (`BrandPalette` is not used by the views). Type is the system's text styles; the spacing
// is a 4-point scale; every group has the same corner radius.

enum Theme {
    // MARK: Colours

    /// A group of rows: the control background in the light appearance (white, no stroke), a
    /// lifted fill in the dark one (no hairline), as System Settings draws its groups.
    static let group = Color(nsColor: NSColor(name: NSColor.Name("zc.group")) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor.quaternarySystemFill : NSColor.controlBackgroundColor
    })
    /// An inset well inside a group (a command to copy).
    static let well = Color(nsColor: .quinarySystemFill)
    static let separator = Color(nsColor: .separatorColor)
    /// The selected row of a list that is not a sidebar (the protected apps, for "−").
    static let selection = Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
    static let link = Color(nsColor: .linkColor)

    // MARK: State

    /// The colour of a tone's symbol and of its one state word; body text never takes it.
    static func color(_ tone: Tone) -> Color {
        switch tone {
        case .good: return Color(nsColor: .systemGreen)
        case .attention: return Color(nsColor: .systemOrange)
        case .problem: return Color(nsColor: .systemRed)
        case .neutral, .busy: return Color(nsColor: .secondaryLabelColor)
        }
    }

    /// A tone's symbol. `.busy` is drawn as a small spinner instead.
    static func symbol(_ tone: Tone) -> String {
        switch tone {
        case .neutral: return "info.circle"
        case .good: return "checkmark.circle.fill"
        case .attention: return "exclamationmark.triangle.fill"
        case .problem: return "xmark.octagon.fill"
        case .busy: return "clock"
        }
    }

    /// The symbol of a check line's mark.
    static func symbol(_ mark: CheckLine.Mark) -> String {
        switch mark {
        case .pass, .done: return "checkmark.circle.fill"
        case .fail: return "xmark.circle.fill"
        case .attention: return "exclamationmark.triangle.fill"
        case .unknown: return "questionmark.circle"
        case .skipped: return "minus.circle"
        case .info: return "info.circle"
        case .todo: return "clock"
        }
    }

    static func tone(_ mark: CheckLine.Mark) -> Tone {
        switch mark {
        case .pass, .done: return .good
        case .fail: return .problem
        case .attention: return .attention
        case .unknown, .skipped, .info, .todo: return .neutral
        }
    }

    /// The status header's symbol (r6-6 §1.1). `.connecting` is drawn as a spinner instead.
    static func symbol(_ kind: StatusHeader.Kind) -> String {
        switch kind {
        case .protected: return "checkmark.shield.fill"
        case .attention: return "exclamationmark.triangle.fill"
        case .paused: return "pause.circle.fill"
        case .off: return "shield.slash"
        case .connecting: return "arrow.triangle.2.circlepath"
        case .problem: return "exclamationmark.triangle.fill"
        }
    }

    static func color(_ kind: StatusHeader.Kind) -> Color {
        switch kind {
        case .protected: return Color(nsColor: .systemGreen)
        case .attention: return Color(nsColor: .systemOrange)
        case .paused, .problem: return Color(nsColor: .systemRed)
        case .off, .connecting: return Color(nsColor: .secondaryLabelColor)
        }
    }

    // MARK: Spacing, radius

    enum Space {
        /// Icon to text inside a control.
        static let xs: CGFloat = 4
        /// Between lines inside a row, between buttons, a row's vertical padding.
        static let s: CGFloat = 8
        /// A row's horizontal inset: also where section headers and footers start.
        static let m: CGFloat = 12
        /// The page's horizontal padding, and the gap between sections.
        static let l: CGFloat = 20
        /// After the status header.
        static let xl: CGFloat = 28
    }

    /// Every group's corner radius; an inner well's is smaller (concentric).
    static let radius: CGFloat = 10
    static let wellRadius: CGFloat = 6

    /// The column of a row's leading symbol (20) and the gap after it (8), so that titles line up.
    static let symbolColumn: CGFloat = 20
    /// The smallest height of a row of one line, and of one with a caption.
    static let rowHeight: CGFloat = 36
    static let captionRowHeight: CGFloat = 44
    /// A row's least height inside the system's form, which adds its own insets around it.
    static let formRowHeight: CGFloat = 24
    /// How wide a description may run before it wraps.
    static let textWidth: CGFloat = 560

    // MARK: Type

    enum Typo {
        static let statusTitle = Font.title3.weight(.semibold)
        static let sectionHeader = Font.headline
        static let body = Font.body
        static let bodyEmphasis = Font.body.weight(.semibold)
        /// A description, and an Issue's one line of why.
        static let description = Font.callout
        /// A caption, a footer, a second line.
        static let caption = Font.subheadline
        static let code = Font.system(.callout, design: .monospaced)
        /// The header's clock: light numerals, never rounded; its AM/PM marker at 0.6×.
        static let clock = Font.system(size: 28, weight: .light)
        static let clockMarker = Font.system(size: 28 * 0.6, weight: .light)
        /// A row's leading state symbol.
        static let rowSymbol = Font.system(size: 14)
        /// The header's leading symbol.
        static let headerSymbol = Font.system(size: 28)
        /// An empty state's symbol.
        static let emptySymbol = Font.system(size: 40, weight: .light)
    }

    static let sidebarWidth: CGFloat = 200
    static let sidebarMinWidth: CGFloat = 180
}

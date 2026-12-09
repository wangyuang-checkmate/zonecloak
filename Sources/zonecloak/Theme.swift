import AppKit
import SwiftUI
import ZCCore

// The window's design tokens (0.4.2): colours from the brand palette (`BrandPalette`, logo A),
// each with a light and a dark variant, the spacing scale, the corner radii and the type roles.
// The views take every colour, gap, radius and font from here, so that the window reads as one
// design and a change is made in one place.
//
// Colour is used sparingly: the brand accent marks the primary action, the selection and the
// protected state; the tones (green, orange, red) mark states and are always said in words too.
// Every text colour here meets WCAG 2 AA (4.5:1) on the window and on a group's fill in its
// appearance (measured on Linux against the backgrounds `BrandPalette` names; the tones' values
// were chosen by the same formula).

enum Theme {
    // MARK: Colours

    /// A colour that follows the appearance of whatever draws it (the window's, a menu's).
    /// `NSColor(name:dynamicProvider:)` (macOS 10.15) is asked again whenever the appearance changes.
    static func dynamic(_ name: String, light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: NSColor.Name(name), dynamicProvider: { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    static func ns(_ color: BrandPalette.Color, alpha: Double? = nil) -> NSColor {
        NSColor(srgbRed: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue),
                alpha: CGFloat(alpha ?? color.alpha))
    }

    static func ns(_ hex: UInt32, alpha: Double = 1) -> NSColor {
        ns(BrandPalette.Color(hex), alpha: alpha)
    }

    static func token(_ token: BrandPalette.Token) -> Color {
        Color(nsColor: dynamic("zc." + token.name, light: ns(token.light), dark: ns(token.dark)))
    }

    static func pair(_ name: String, _ light: UInt32, _ dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(nsColor: dynamic("zc." + name, light: ns(light, alpha: lightAlpha), dark: ns(dark, alpha: darkAlpha)))
    }

    /// Text, from the icon's ink and porcelain.
    static let text = token(BrandPalette.primaryText)
    static let secondaryText = token(BrandPalette.secondaryText)
    /// The brand accent as text and as a symbol on the window.
    static let accentText = token(BrandPalette.accentText)
    /// The brand accent as a fill: the selection, a primary button, a switch that is on.
    static let accent = token(BrandPalette.accentFill)
    static let onAccent = token(BrandPalette.onAccent)

    /// The page behind the groups, and the groups themselves (white in the light appearance, a
    /// lifted grey in the dark one), as in System Settings.
    static let page = Color(nsColor: .windowBackgroundColor)
    static let group = pair("group", 0xFFFFFF, 0xFFFFFF, darkAlpha: 0.06)
    static let groupEdge = pair("groupEdge", 0x000000, 0xFFFFFF, lightAlpha: 0.07, darkAlpha: 0.07)
    static let separator = Color(nsColor: .separatorColor)
    /// An inset well inside a group: a command, a search field.
    static let inset = pair("inset", 0x161A4F, 0xFFFFFF, lightAlpha: 0.05, darkAlpha: 0.07)

    /// The protected state's card: the icon's tile, from its deep indigo to its night blue.
    static let heroTop = pair("heroTop", 0x2F3CC2, 0x34419F)
    static let heroBottom = pair("heroBottom", 0x161A5C, 0x14174D)

    // MARK: Tones

    /// The colours of a tone: for text, for a symbol, and the tint behind a pill or a badge.
    struct ToneColors {
        let text: Color
        let symbol: Color
        let fill: Color
    }

    static let good = ToneColors(text: pair("goodText", 0x18692C, 0x4ADE80), symbol: pair("goodSymbol", 0x28A745, 0x32D74B),
                                 fill: pair("goodFill", 0x34C759, 0x34C759, lightAlpha: 0.16, darkAlpha: 0.2))
    static let attention = ToneColors(text: pair("attentionText", 0x9A4A06, 0xFBBF24), symbol: pair("attentionSymbol", 0xF59E0B, 0xFF9F0A),
                                      fill: pair("attentionFill", 0xFF9500, 0xFF9F0A, lightAlpha: 0.16, darkAlpha: 0.2))
    static let problem = ToneColors(text: pair("problemText", 0xAE1F27, 0xFF8A80), symbol: pair("problemSymbol", 0xE5484D, 0xFF453A),
                                    fill: pair("problemFill", 0xFF3B30, 0xFF453A, lightAlpha: 0.14, darkAlpha: 0.2))
    static let busy = ToneColors(text: accentText, symbol: accentText, fill: pair("busyFill", 0x3B4BD8, 0x485DF0, lightAlpha: 0.12, darkAlpha: 0.24))
    static let neutral = ToneColors(text: secondaryText, symbol: secondaryText, fill: inset)

    static func tone(_ tone: Tone) -> ToneColors {
        switch tone {
        case .neutral: return neutral
        case .good: return good
        case .attention: return attention
        case .problem: return problem
        case .busy: return busy
        }
    }

    static func tone(_ emblem: StatusSummary.Emblem) -> ToneColors {
        switch emblem {
        case .protected: return good
        case .frozen, .problem: return problem
        case .attention: return attention
        case .working: return busy
        case .off: return neutral
        }
    }

    static func symbol(_ tone: Tone) -> String {
        switch tone {
        case .neutral: return "info.circle"
        case .good: return "checkmark.circle.fill"
        case .attention: return "exclamationmark.triangle.fill"
        case .problem: return "exclamationmark.octagon.fill"
        case .busy: return "clock.fill"
        }
    }

    static func symbol(_ emblem: StatusSummary.Emblem) -> String {
        switch emblem {
        case .protected: return "checkmark.shield.fill"
        case .frozen: return "snowflake"
        case .working: return "arrow.triangle.2.circlepath"
        case .off: return "shield.slash"
        case .attention: return "exclamationmark.triangle.fill"
        case .problem: return "exclamationmark.octagon.fill"
        }
    }

    // MARK: Spacing, radii

    enum Space {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let s: CGFloat = 12
        static let m: CGFloat = 16
        static let l: CGFloat = 20
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
    }

    // MARK: Type

    enum Typo {
        static let pageTitle = Font.system(size: 26, weight: .bold)
        static let heroTitle = Font.system(size: 20, weight: .bold)
        static let sectionTitle = Font.system(size: 13, weight: .semibold)
        static let body = Font.system(size: 13)
        static let bodyEmphasis = Font.system(size: 13, weight: .semibold)
        static let description = Font.system(size: 12)
        static let caption = Font.system(size: 11)
        static let captionEmphasis = Font.system(size: 11, weight: .semibold)
        static let mono = Font.system(size: 11.5, design: .monospaced)
        /// The time in a zone, large: rounded numerals.
        static let clock = Font.system(size: 38, weight: .semibold, design: .rounded)
        static let clockSmall = Font.system(size: 13, weight: .semibold, design: .rounded)
    }

    // MARK: Layout

    /// Where the window's content starts below the transparent title bar.
    static let titleBarClearance: CGFloat = 40
    static let sidebarWidth: CGFloat = 220
}

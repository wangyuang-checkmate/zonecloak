import Foundation

/// ZoneCloak's colours, taken from its icon (logo A, the refined cloak), for the interface.
///
/// Two kinds of token:
/// - Brand tokens are the icon's own colours, one value each, for brand surfaces (an About
///   panel's header, an illustration, the icon itself). They are not meant for text.
/// - Interface tokens have a light and a dark variant, for text and fills in a window of either
///   appearance. Each meets WCAG 2 AA on the window backgrounds below: 4.5:1 for text (the
///   tests check every pair), and 3:1 for a fill against the window.
public enum BrandPalette {
    public typealias Color = IconArt.Color

    // MARK: Brand

    /// The lit top of the tile: a clear periwinkle blue.
    public static let accent = IconArt.Cloak.tileTop
    /// The tile's middle: the deep indigo most of the icon is.
    public static let accentDeep = IconArt.Cloak.tileMiddle
    /// The tile's foot, the darkest blue of the icon.
    public static let night = IconArt.Cloak.tileBottom
    /// The hands and ticks: an ink with indigo in it.
    public static let ink = IconArt.Cloak.ink
    /// The veil's shadow on the dial.
    public static let veil = IconArt.Cloak.veil
    /// The dial: a cool white.
    public static let porcelain = Color(0xF2F4FB)

    // MARK: Interface

    /// A colour for each appearance.
    public struct Token: Equatable, Sendable {
        public var name: String
        public var light: Color
        public var dark: Color

        public init(_ name: String, light: Color, dark: Color) {
            self.name = name
            self.light = light
            self.dark = dark
        }
    }

    /// The window background the interface tokens are measured against. [unverified] Close to
    /// what NSColor.windowBackgroundColor resolves to in the light and the dark appearance on
    /// macOS 15 and 26; the tests also measure against a few backgrounds around these.
    public static let windowBackground = (light: Color(0xECECEC), dark: Color(0x1E1E1E))

    /// Body text: the icon's ink in the light, its porcelain in the dark.
    public static let primaryText = Token("primaryText", light: ink, dark: porcelain)
    /// Secondary text: the ink and the porcelain, quieter, keeping their blue.
    public static let secondaryText = Token("secondaryText", light: Color(0x4F5580), dark: Color(0xA6ACD3))
    /// Links, emphasis and the like: the accent, darkened for the light appearance and lightened
    /// for the dark one until it reads as text.
    public static let accentText = Token("accentText", light: Color(0x3446D0), dark: Color(0x9AABFF))
    /// A filled control in the accent (a default button, a selection), with `onAccent` on it.
    public static let accentFill = Token("accentFill", light: Color(0x3B4BD8), dark: Color(0x485DF0))
    /// Text and symbols on `accentFill`.
    public static let onAccent = Token("onAccent", light: Color(0xFFFFFF), dark: Color(0xFFFFFF))

    /// Every token that is text on a window background.
    public static let text: [Token] = [primaryText, secondaryText, accentText]

    // MARK: Measuring

    /// WCAG 2's relative luminance of an sRGB colour (alpha is not taken into account).
    public static func relativeLuminance(_ color: Color) -> Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }

    /// WCAG 2's contrast ratio of two colours, from 1 to 21, whichever is the lighter.
    public static func contrast(_ one: Color, _ other: Color) -> Double {
        let a = relativeLuminance(one), b = relativeLuminance(other)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// "#RRGGBB", for a style sheet or a design tool.
    public static func hex(_ color: Color) -> String {
        func byte(_ value: Double) -> String {
            let text = String(Int((value * 255).rounded()), radix: 16, uppercase: true)
            return text.count == 1 ? "0" + text : text
        }
        return "#" + byte(color.red) + byte(color.green) + byte(color.blue)
    }
}

import Foundation

/// ZoneCloak's colours, taken from its icon (0.4.3: the tie, a black suit and a white shirt), for
/// the interface. The icon has no accent colour, and neither has the brand: it is black and white.
///
/// Two kinds of token:
/// - Brand tokens are the icon's own colours, one value each, for brand surfaces (an About
///   panel's header, an illustration, the icon itself). They are not meant for text. The names of
///   0.4.2 (logo A, the refined cloak) are kept so that the code using them still builds; the ones
///   marked "icon only" have no role of their own any more and are the suit's colours.
/// - Interface tokens have a light and a dark variant, for text and fills in a window of either
///   appearance. Each meets WCAG 2 AA on the window backgrounds below: 4.5:1 for text (the
///   tests check every pair), and 3:1 for a fill against the window.
public enum BrandPalette {
    public typealias Color = IconArt.Color

    // MARK: Brand

    /// The suit: the tile and the tie (light appearance).
    public static let suit = IconArt.Tie.suit
    /// The shirt (light appearance).
    public static let shirt = IconArt.Tie.shirt
    /// The suit and the shirt as the icon's dark appearance has them.
    public static let suitDark = IconArt.Tie.suitDark
    public static let shirtDark = IconArt.Tie.shirtDark

    /// Icon only: the suit (0.4.2: the lit top of the tile, a periwinkle blue).
    public static let accent = suit
    /// Icon only: the suit (0.4.2: the tile's deep indigo).
    public static let accentDeep = suit
    /// Icon only: the suit of the dark appearance, the darkest colour of the icon.
    public static let night = suitDark
    /// The ink of the mark: the suit.
    public static let ink = suit
    /// Icon only: the suit of the dark appearance (0.4.2: the veil's shadow on the dial).
    public static let veil = suitDark
    /// The light of the mark: the shirt.
    public static let porcelain = shirt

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

    /// Body text: the suit in the light, the shirt in the dark.
    public static let primaryText = Token("primaryText", light: suit, dark: shirt)
    /// Secondary text: the suit and the shirt, quieter, neutral greys with the suit's cool cast.
    public static let secondaryText = Token("secondaryText", light: Color(0x55565B), dark: Color(0xA4A6AC))
    /// Links, emphasis and the like. With no accent in the brand, a charcoal in the light and the
    /// dark appearance's shirt in the dark: emphasis has to be carried by weight or an underline too.
    public static let accentText = Token("accentText", light: Color(0x2C2D33), dark: shirtDark)
    /// A filled control (a default button, a switch that is on, a selection), with `onAccent` on
    /// it: the suit on a light window, a cool mid grey on a dark one. Not the dark shirt: a
    /// prominent button's label and a switch's knob are white whatever the tint, and white on
    /// the shirt is 1.4:1. White (and `onAccent`) on the grey is AA, and the grey stands out from
    /// the dark window at 3:1.
    public static let accentFill = Token("accentFill", light: suit, dark: Color(0x6E6F74))
    /// Text and symbols on `accentFill`: the shirt, in both appearances.
    public static let onAccent = Token("onAccent", light: shirt, dark: shirt)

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

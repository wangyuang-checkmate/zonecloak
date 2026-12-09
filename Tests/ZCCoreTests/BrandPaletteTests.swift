import XCTest
@testable import ZCCore

/// The brand's colours, taken from the icon, for the interface: the fixed brand tokens are the
/// icon's own; the interface tokens have a light and a dark variant that meet WCAG AA.
final class BrandPaletteTests: XCTestCase {
    typealias Color = IconArt.Color

    /// Backgrounds a window of either appearance can have behind text: the window's own and a
    /// plain content area, with some room for what the system actually uses.
    private let lightBackgrounds = [BrandPalette.windowBackground.light, Color(0xFFFFFF), Color(0xF5F5F7)]
    private let darkBackgrounds = [BrandPalette.windowBackground.dark, Color(0x252527), Color(0x2A2A2C)]

    func testTheBrandTokensAreTheIconsColours() {
        XCTAssertEqual(BrandPalette.hex(BrandPalette.suit), "#0B0B0D")
        XCTAssertEqual(BrandPalette.hex(BrandPalette.shirt), "#F4F5F7")
        XCTAssertEqual(BrandPalette.hex(BrandPalette.suitDark), "#000000")
        XCTAssertEqual(BrandPalette.hex(BrandPalette.shirtDark), "#DADCE0")
        XCTAssertEqual(BrandPalette.suit, IconArt.Tie.suit)
        XCTAssertEqual(BrandPalette.shirt, IconArt.Tie.shirt)
        // The names of 0.4.2 stay, with the tie's colours: no colour that is not the icon's.
        let icon = [IconArt.Tie.suit, IconArt.Tie.shirt, IconArt.Tie.suitDark, IconArt.Tie.shirtDark]
        for color in [BrandPalette.accent, BrandPalette.accentDeep, BrandPalette.night, BrandPalette.ink, BrandPalette.veil, BrandPalette.porcelain] {
            XCTAssertTrue(icon.contains(color), BrandPalette.hex(color))
        }
        XCTAssertEqual(BrandPalette.ink, BrandPalette.suit)
        XCTAssertEqual(BrandPalette.porcelain, BrandPalette.shirt)
    }

    func testTheContrastRatioIsWCAGs() {
        // Black on white is 21:1, a colour on itself 1:1, and the order does not matter.
        XCTAssertEqual(BrandPalette.contrast(Color(0x000000), Color(0xFFFFFF)), 21, accuracy: 1e-9)
        XCTAssertEqual(BrandPalette.contrast(Color(0x777777), Color(0x777777)), 1, accuracy: 1e-9)
        XCTAssertEqual(BrandPalette.contrast(Color(0x767676), Color(0xFFFFFF)), 4.54, accuracy: 0.01)
        XCTAssertEqual(BrandPalette.contrast(Color(0xFFFFFF), Color(0x767676)), BrandPalette.contrast(Color(0x767676), Color(0xFFFFFF)))
        XCTAssertEqual(BrandPalette.relativeLuminance(Color(0xFFFFFF)), 1, accuracy: 1e-9)
        XCTAssertEqual(BrandPalette.relativeLuminance(Color(0x000000)), 0, accuracy: 1e-9)
    }

    func testEveryTextTokenMeetsAAOnEveryWindowBackground() {
        let text = BrandPalette.text
        XCTAssertEqual(Set(text.map(\.name)), ["primaryText", "secondaryText", "accentText"])
        for token in text {
            for background in lightBackgrounds {
                XCTAssertGreaterThanOrEqual(BrandPalette.contrast(token.light, background), 4.5, "\(token.name) light on \(background)")
            }
            for background in darkBackgrounds {
                XCTAssertGreaterThanOrEqual(BrandPalette.contrast(token.dark, background), 4.5, "\(token.name) dark on \(background)")
            }
        }
    }

    func testAFillCarriesItsLabelAndStandsOutFromTheWindow() {
        let fill = BrandPalette.accentFill
        let label = BrandPalette.onAccent
        // Its label (normal text) at AA, in both appearances.
        XCTAssertGreaterThanOrEqual(BrandPalette.contrast(label.light, fill.light), 4.5)
        XCTAssertGreaterThanOrEqual(BrandPalette.contrast(label.dark, fill.dark), 4.5)
        // The system's own white (a prominent button's label, a switch's knob) at AA too: the
        // views tint controls with the fill and do not always set the label.
        XCTAssertGreaterThanOrEqual(BrandPalette.contrast(Color(0xFFFFFF), fill.light), 4.5)
        XCTAssertGreaterThanOrEqual(BrandPalette.contrast(Color(0xFFFFFF), fill.dark), 4.5)
        // The fill as a control against the window: AA for non-text, 3:1.
        XCTAssertGreaterThanOrEqual(BrandPalette.contrast(fill.light, BrandPalette.windowBackground.light), 3)
        XCTAssertGreaterThanOrEqual(BrandPalette.contrast(fill.dark, BrandPalette.windowBackground.dark), 3)
    }

    func testTokensHaveDistinctNamesAndHexForms() {
        let all = BrandPalette.text + [BrandPalette.accentFill, BrandPalette.onAccent]
        XCTAssertEqual(Set(all.map(\.name)).count, all.count)
        XCTAssertEqual(BrandPalette.hex(Color(0x5574FF)), "#5574FF")
        XCTAssertEqual(BrandPalette.hex(BrandPalette.accentFill.light), "#0B0B0D")
        XCTAssertEqual(BrandPalette.hex(BrandPalette.accentFill.dark), "#6E6F74")
    }
}

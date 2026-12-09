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
        XCTAssertEqual(BrandPalette.accent, IconArt.Cloak.tileTop)
        XCTAssertEqual(BrandPalette.accentDeep, IconArt.Cloak.tileMiddle)
        XCTAssertEqual(BrandPalette.ink, IconArt.Cloak.ink)
        XCTAssertEqual(BrandPalette.veil, IconArt.Cloak.veil)
        XCTAssertEqual(BrandPalette.porcelain.red, 0xF2 / 255.0, accuracy: 1e-9)
        XCTAssertEqual(BrandPalette.night, IconArt.Cloak.tileBottom)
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
        // The fill as a control against the window: AA for non-text, 3:1.
        XCTAssertGreaterThanOrEqual(BrandPalette.contrast(fill.light, BrandPalette.windowBackground.light), 3)
        XCTAssertGreaterThanOrEqual(BrandPalette.contrast(fill.dark, BrandPalette.windowBackground.dark), 3)
    }

    func testTokensHaveDistinctNamesAndHexForms() {
        let all = BrandPalette.text + [BrandPalette.accentFill, BrandPalette.onAccent]
        XCTAssertEqual(Set(all.map(\.name)).count, all.count)
        XCTAssertEqual(BrandPalette.hex(Color(0x5574FF)), "#5574FF")
        XCTAssertEqual(BrandPalette.hex(BrandPalette.accent), "#5574FF")
    }
}

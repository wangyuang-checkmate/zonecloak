import XCTest
@testable import ZCCore

/// The tie (logo S1, 0.4.3): the chosen drawing at every size, full bleed for the layered icons
/// of macOS 26 and on a plate for macOS 15, the hand-snapped 16 and 32 pixel masters, and the
/// menu-bar template in its states.
final class IconConceptTests: XCTestCase {
    typealias P = IconArt.Point
    private let sizes = [16, 32, 64, 128, 256, 512, 1024]
    private let pt = IconArt.canvas / 18

    /// The corners of a path that is a polygon (moves and lines only).
    private func corners(_ path: IconArt.Path) -> [P] {
        path.resolved.compactMap { segment in
            switch segment {
            case .move(let p), .line(let p): return p
            default: return nil
            }
        }
    }

    private func shirt(_ items: [IconArt.Item]) -> IconArt.Path? {
        for item in items where item.layer == .foreground {
            if case .path(let path) = item.shape { return path }
        }
        return nil
    }

    // MARK: What ships

    func testTheShippedIconIsTheTieOnItsPlate() {
        XCTAssertEqual(IconArt.shipped, .tie)
        XCTAssertEqual(IconArt.Concept.allCases, [.tie])
        XCTAssertEqual(IconArt.Concept(rawValue: "tie"), .tie)
        for pixels in sizes {
            XCTAssertEqual(IconArt.items(.app(pixels: pixels)), IconArt.items(.app(pixels: pixels), concept: .tie, frame: .plate))
        }
        XCTAssertEqual(IconArt.items(.template), IconArt.template(.normal, concept: .tie))
        XCTAssertEqual(IconArt.MakeIconArguments(["make-icon", "--out", "d"])?.concept, .tie)
        XCTAssertEqual(IconArt.Frame(rawValue: "full-bleed"), .fullBleed)
        XCTAssertEqual(IconArt.Frame(rawValue: "plate"), .plate)
    }

    func testTheMasterIsTheChosenDrawing() throws {
        let chosen = try XCTUnwrap(IconArt.Path(svg: "M512 792 L816 0 L540 0 L580 468 L512 568 L444 468 L484 0 L208 0Z"))
        for (appearance, suit, shirt) in [(IconArt.Appearance.light, 0x0B0B0D, 0xF4F5F7), (.dark, 0x000000, 0xDADCE0)] {
            let items = IconArt.items(.app(pixels: 1024), concept: .tie, frame: .fullBleed, appearance: appearance)
            XCTAssertEqual(items, [
                IconArt.Item(IconArt.tile, .solid(IconArt.Color(UInt32(suit))), layer: .background),
                IconArt.Item(.path(chosen), .solid(IconArt.Color(UInt32(shirt)))),
            ], "\(appearance)")
        }
        // Full bleed: the background is the whole canvas, the system rounds it.
        XCTAssertEqual(IconMeasure.extent(IconArt.tile).maxX, IconArt.canvas)
        XCTAssertEqual(IconArt.items(.app(pixels: 64), concept: .tie, frame: .fullBleed),
                       IconArt.items(.app(pixels: 1024), concept: .tie, frame: .fullBleed), "the master from 64 pixels up")
    }

    func testTheTieStaysSkinnyAndTheVBleedsOffTheTop() {
        let master = IconArt.Tie.master
        // Guardrail: the blade no wider than about 14 % of the canvas.
        XCTAssertLessThanOrEqual((master.wide.right - master.wide.left) / IconArt.canvas, 0.14)
        for geometry in [IconArt.Tie.master, IconArt.Tie.thirtyTwo, IconArt.Tie.sixteen] {
            // The tie flares (no straight slit), hangs from the top edge and ends above the apex.
            XCTAssertGreaterThan(geometry.wide.right - geometry.wide.left, geometry.tieTop.right - geometry.tieTop.left)
            XCTAssertLessThan(geometry.tip, geometry.apex)
            XCTAssertLessThan(geometry.v.left, geometry.wide.left)
            XCTAssertGreaterThan(geometry.v.right, geometry.wide.right)
            // The V's corners are on the top edge: the mask, not the V, makes the collar's top.
            XCTAssertEqual(geometry.points.filter { $0.1 == 0 }.count, 4)
        }
    }

    // MARK: Flat

    func testEveryDrawingIsFlat() {
        // Two flat colours: no gradient, sheen, bevel or translucency; the only shadow is the
        // plate's own, under the macOS 15 icon above 64 pixels.
        for frame in IconArt.Frame.allCases {
            for appearance in IconArt.Appearance.allCases {
                for pixels in sizes {
                    let items = IconArt.items(.app(pixels: pixels), concept: .tie, frame: frame, appearance: appearance)
                    let label = "\(frame) \(appearance) \(pixels)"
                    XCTAssertEqual(items.count, 2, label)
                    XCTAssertEqual(items.map(\.layer), [.background, .foreground], label)
                    for item in items {
                        guard case .solid = item.paint else { return XCTFail("\(label): \(item.paint)") }
                        XCTAssertEqual(item.opacity, 1, label)
                        XCTAssertTrue(item.clip.isEmpty, label)
                    }
                    XCTAssertEqual(items[1].shadow, 0, label)
                    XCTAssertEqual(items[0].shadow, frame == .plate && pixels > 64 ? IconArt.plateShadow : 0, label)
                }
            }
        }
    }

    // MARK: Plate (macOS 15)

    func testAboveSixtyFourPixelsTheDrawingSitsOnThePlate() {
        let plate = IconArt.plateOutline
        XCTAssertEqual(plate, IconArt.Path.squircle(x: 100, y: 100, size: 824))
        for pixels in sizes where pixels > 64 {
            let items = IconArt.items(.app(pixels: pixels))
            XCTAssertEqual(items[0].shape, .path(plate), "\(pixels): the plate is the suit")
            XCTAssertEqual(items[1].clipPath, plate, "\(pixels): the plate's outline makes the collar's top")
            for item in items {
                let box = IconMeasure.painted(item)
                XCTAssertGreaterThanOrEqual(box.minX, 100 - 1e-9)
                XCTAssertGreaterThanOrEqual(box.minY, 100 - 1e-9)
                XCTAssertLessThanOrEqual(box.maxX, 924 + 1e-9)
                XCTAssertLessThanOrEqual(box.maxY, 924 + 1e-9)
            }
            // The master made 824/1024 as large around the centre.
            guard let drawn = shirt(items) else { return XCTFail("\(pixels): no shirt") }
            let expected = IconArt.Tie.master.points.map { P(512 + ($0.0 - 512) * 824 / 1024, 512 + ($0.1 - 512) * 824 / 1024) }
            for (a, b) in zip(corners(drawn), expected) {
                XCTAssertEqual(a.x, b.x, accuracy: 1e-9)
                XCTAssertEqual(a.y, b.y, accuracy: 1e-9)
            }
        }
    }

    // MARK: Small sizes

    func testTheSixteenAndThirtyTwoPixelMastersAreCrisp() {
        // Every corner of the shirt and the tie on a pixel corner, in either frame; on the plate
        // the tile is the squircle over the whole picture and the shirt is cut to it.
        for (pixels, geometry) in [(16, IconArt.Tie.sixteen), (32, IconArt.Tie.thirtyTwo)] {
            for frame in IconArt.Frame.allCases {
                let items = IconArt.items(.app(pixels: pixels), concept: .tie, frame: frame)
                let label = "\(pixels) \(frame)"
                guard let drawn = shirt(items) else { return XCTFail(label) }
                let points = corners(drawn).map { P($0.x * Double(pixels) / IconArt.canvas, $0.y * Double(pixels) / IconArt.canvas) }
                XCTAssertEqual(points.count, 8, label)
                for point in points {
                    XCTAssertEqual(point.x, point.x.rounded(), accuracy: 1e-9, label)
                    XCTAssertEqual(point.y, point.y.rounded(), accuracy: 1e-9, label)
                }
                XCTAssertEqual(points.map { [$0.x, $0.y] }, geometry.points.map { [$0.0, $0.1] }, label)
                if frame == .plate {
                    XCTAssertEqual(items[0].shape, .path(IconArt.Tie.smallTile), label)
                    XCTAssertEqual(items[1].clipPath, IconArt.Tie.smallTile, label)
                }
            }
        }
        // The spec's numbers: 16: V x 2–14, apex (8,13), tie 7–9 widening to 6–10 at y 6, tip (8,8).
        XCTAssertEqual(IconArt.Tie.sixteen.points.map { [$0.0, $0.1] }, [[8, 13], [14, 0], [9, 0], [10, 6], [8, 8], [6, 6], [7, 0], [2, 0]])
        XCTAssertEqual(IconArt.Tie.thirtyTwo.points.map { [$0.0, $0.1] }, [[16, 25], [26, 0], [17, 0], [18, 15], [16, 18], [14, 15], [15, 0], [6, 0]])
    }

    func testAPointSizeIsAsLargeAt1xAsAt2x() {
        // The icon set's two pictures of a point size (icon_32x32.png and icon_32x32@2x.png) draw
        // the tile the same size: over the whole picture up to 64 pixels, on the plate above.
        var tiles: [Int: [IconArt.Shape]] = [:]
        for file in IconArt.iconsetFiles {
            let points = Int(file.name.dropFirst("icon_".count).prefix { $0.isNumber })!
            tiles[points, default: []].append(IconArt.items(.app(pixels: file.pixels))[0].shape)
        }
        XCTAssertEqual(tiles.keys.sorted(), [16, 32, 128, 256, 512])
        for (points, shapes) in tiles {
            XCTAssertEqual(shapes.count, 2, "\(points)")
            XCTAssertEqual(shapes[0], shapes[1], "\(points) pt: the tile at 1x and 2x")
        }
        XCTAssertEqual(tiles[32]?.first, .path(IconArt.Tie.smallTile), "16 and 32 pt over the whole picture")
        XCTAssertEqual(tiles[128]?.first, .path(IconArt.plateOutline), "128 pt and up on the plate")
    }

    // MARK: Menu bar

    private func point(_ x: Double, _ y: Double) -> P { P(x * pt, y * pt) }

    func testEveryStateOfTheGlyphIsOneColourWithoutAPlate() {
        for state in IconArt.GlyphState.allCases {
            let items = IconArt.template(state)
            let label = "\(state)"
            XCTAssertTrue(items.allSatisfy { $0.paint == .solid(IconArt.Color(0x000000)) }, "\(label): one colour, the system tints it")
            XCTAssertTrue(items.allSatisfy { $0.opacity == 1 && $0.shadow == 0 && $0.layer == .foreground && !$0.erases }, label)
            XCTAssertFalse(items.contains { if case .roundedRect = $0.shape { return true } else { return false } }, "\(label): no plate")
            // The body is the squircle from (2,2) to (16,16).
            XCTAssertEqual(items[0].shape, .path(IconArt.Path.squircle(x: 2 * pt, y: 2 * pt, size: 14 * pt)), label)
        }
    }

    func testEachStateLooksDifferentAndAttentionHasTheMostInk() {
        let normal = IconArt.template(.normal)
        let attention = IconArt.template(.attention)
        let paused = IconArt.template(.paused)
        XCTAssertNotEqual(normal, attention)
        XCTAssertNotEqual(normal, paused)
        XCTAssertNotEqual(attention, paused)
        // Connecting is the normal picture, shown disabled by the button.
        XCTAssertEqual(IconArt.template(.connecting), normal)
        XCTAssertTrue(IconArt.GlyphState.connecting.drawnDisabled)
        XCTAssertEqual(IconArt.GlyphState.allCases.filter(\.drawnDisabled), [.connecting])

        let ink = [IconArt.GlyphState.normal, .attention, .paused].map { ($0, IconMeasure.ink(IconArt.template($0))) }
        XCTAssertEqual(ink.max { $0.1 < $1.1 }?.0, .attention, "\(ink)")
        XCTAssertLessThan(ink[2].1, ink[0].1, "paused: the tie's ink is more than the bars'")
        // They differ where they should, too.
        func inked(_ state: IconArt.GlyphState, _ x: Double, _ y: Double) -> Bool { IconMeasure.inked(IconArt.template(state), point(x, y)) }
        XCTAssertTrue(inked(.normal, 9, 5), "the tie")
        XCTAssertFalse(inked(.normal, 9, 10.5), "the V below the tie")
        XCTAssertFalse(inked(.normal, 5.5, 3), "the V beside the tie")
        XCTAssertTrue(inked(.normal, 4, 12), "the suit")
        XCTAssertFalse(inked(.paused, 9, 5), "between the bars")
        XCTAssertTrue(inked(.paused, 7.5, 5) && inked(.paused, 10.5, 5), "the bars")
        XCTAssertTrue(inked(.attention, 15, 15), "the dot")
        XCTAssertFalse(inked(.attention, 15 - 3.6, 15), "the clear ring around the dot")
        XCTAssertTrue(inked(.normal, 15 - 3.6, 15))
        XCTAssertFalse(inked(.normal, 17, 17), "nothing beyond the body")
        XCTAssertTrue(inked(.attention, 17, 17), "the dot goes past the body's corner")
    }

    func testThePauseBarsSitInsideTheVOnWholePoints() {
        let bars = IconArt.Tie.pauseBars
        XCTAssertEqual(bars.count, 2)
        // The V: (4,2) and (14,2) to the apex (9,13). Distance inside each side, in points.
        func inside(_ x: Double, _ y: Double) -> Double {
            let length = (5.0 * 5 + 11 * 11).squareRoot()
            let left = (11 * (x - 4) - 5 * (y - 2)) / length
            let right = (11 * (14 - x) - 5 * (y - 2)) / length
            return min(left, right, y - 2)
        }
        for bar in bars {
            for value in [bar.x, bar.y, bar.x + bar.width, bar.y + bar.height] {
                XCTAssertEqual(value, value.rounded(), accuracy: 1e-9, "\(value) is on a whole point: crisp at 1x")
            }
            for (x, y) in [(bar.x, bar.y), (bar.x + bar.width, bar.y), (bar.x, bar.y + bar.height), (bar.x + bar.width, bar.y + bar.height)] {
                XCTAssertGreaterThanOrEqual(inside(x, y), 0.75, "(\(x), \(y)) keeps 0.75 pt (1.5 px at 2x) clear of the V")
            }
        }
        // Symmetric about the middle line, and a gap between them.
        XCTAssertEqual(bars[0].x + bars[1].x + bars[1].width, 18, accuracy: 1e-9)
        XCTAssertGreaterThan(bars[1].x, bars[0].x + bars[0].width)
        // The suit around them is untouched: nothing of the body's ink within 0.75 pt of a bar.
        let paused = IconArt.template(.paused)
        for bar in bars {
            for (x, y) in [(bar.x - 0.7, bar.y + bar.height / 2), (bar.x + bar.width + 0.7, bar.y + bar.height / 2), (bar.x + bar.width / 2, bar.y + bar.height + 0.7)] {
                XCTAssertFalse(IconMeasure.covers(paused[0], point(x, y)), "(\(x), \(y))")
            }
        }
    }

    func testTheGlyphSitsOnTheHalfPointGrid() {
        // The V, the tie and the bars on half points of the 18-point image (whole pixels at 2x).
        for state in IconArt.GlyphState.allCases {
            for item in IconArt.template(state).dropFirst() {
                guard case .path(let path) = item.shape else { continue }
                for corner in corners(path) {
                    XCTAssertEqual(corner.x / pt * 2, (corner.x / pt * 2).rounded(), accuracy: 1e-6, "\(state)")
                    XCTAssertEqual(corner.y / pt * 2, (corner.y / pt * 2).rounded(), accuracy: 1e-6, "\(state)")
                }
            }
        }
        // The spec's glyph: V x 4–14 at y 2, apex (9,13); tie x 8–10 at y 2, 7–11 at y 6.5, tip (9,8.5).
        XCTAssertEqual(IconArt.Tie.glyphV.map { [$0.0, $0.1] }, [[4, 2], [14, 2], [9, 13]])
        XCTAssertEqual(IconArt.Tie.glyphTie.map { [$0.0, $0.1] }, [[8, 2], [10, 2], [11, 6.5], [9, 8.5], [7, 6.5]])
        XCTAssertEqual(IconArt.Tie.dot.radius / pt, 3, accuracy: 1e-9)
        XCTAssertEqual((IconArt.Tie.bite.radius - IconArt.Tie.dot.radius) / pt, 1.25, accuracy: 1e-9)
    }
}

/// `zonecloak make-icon`'s arguments: the packaging script passes only `--out`; a concept and
/// its frame can be asked for to look at one on a Mac.
final class MakeIconArgumentsTests: XCTestCase {
    func testOnlyTheDirectoryGivesTheShippedIconOnItsPlate() {
        let parsed = IconArt.MakeIconArguments(["make-icon", "--out", "/x/y"])
        XCTAssertEqual(parsed, IconArt.MakeIconArguments(out: "/x/y", concept: IconArt.shipped, frame: .plate))
    }

    func testAConceptAndAFrameCanBeChosen() {
        XCTAssertEqual(IconArt.MakeIconArguments(["make-icon", "--concept", "tie", "--out", "d", "--frame", "full-bleed"]),
                       IconArt.MakeIconArguments(out: "d", concept: .tie, frame: .fullBleed))
    }

    func testAnythingElseIsAUsageError() {
        XCTAssertNil(IconArt.MakeIconArguments(["make-icon"]))
        XCTAssertNil(IconArt.MakeIconArguments(["make-icon", "--out"]))
        XCTAssertNil(IconArt.MakeIconArguments(["make-icon", "--out", "d", "--concept", "refined-cloak"]), "the old concepts are gone")
        XCTAssertNil(IconArt.MakeIconArguments(["make-icon", "--out", "d", "--frame"]))
        XCTAssertNil(IconArt.MakeIconArguments(["make-icon", "--out", "d", "--verbose"]))
        XCTAssertNil(IconArt.MakeIconArguments(["make-icon", "--out", "d", "--out", "e"]))
    }
}

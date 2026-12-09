import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import ZCCore

/// The three logo concepts: each one a full set (app icon at every size, full-bleed for the
/// layered icons of macOS 26 and on a plate for macOS 15, and a menu-bar template). The refined
/// cloak (A) is the one that ships.
final class IconConceptTests: XCTestCase {
    typealias Box = (minX: Double, minY: Double, maxX: Double, maxY: Double)

    private let concepts: [IconArt.Concept] = [.refinedCloak, .nightGlobe, .timeShield]
    private let sizes = [16, 32, 64, 128, 256, 512, 1024]

    private func extent(_ shape: IconArt.Shape) -> Box {
        switch shape {
        case .roundedRect(let x, let y, let width, let height, _):
            return (x, y, x + width, y + height)
        case .disc(let circle):
            return (circle.center.x - circle.radius, circle.center.y - circle.radius,
                    circle.center.x + circle.radius, circle.center.y + circle.radius)
        case .ring(let circle, let width):
            let outer = circle.radius + width / 2
            return (circle.center.x - outer, circle.center.y - outer, circle.center.x + outer, circle.center.y + outer)
        case .line(let from, let to, let width):
            return (min(from.x, to.x) - width / 2, min(from.y, to.y) - width / 2,
                    max(from.x, to.x) + width / 2, max(from.y, to.y) + width / 2)
        case .path(let path):
            return path.bounds
        case .stroke(let path, let width):
            let box = path.bounds
            return (box.minX - width / 2, box.minY - width / 2, box.maxX + width / 2, box.maxY + width / 2)
        }
    }

    /// Where an item can paint: its shape, cut down to its clips.
    private func painted(_ item: IconArt.Item) -> Box {
        var box = extent(item.shape)
        var clips = item.clip.map { extent(.disc($0)) }
        if let path = item.clipPath { clips.append(path.bounds) }
        for clip in clips {
            box = (max(box.minX, clip.minX), max(box.minY, clip.minY), min(box.maxX, clip.maxX), min(box.maxY, clip.maxY))
        }
        return box
    }

    private func strokeWidths(_ items: [IconArt.Item]) -> [Double] {
        items.compactMap { item in
            switch item.shape {
            case .ring(_, let width), .line(_, _, let width), .stroke(_, let width): return width
            case .roundedRect, .disc, .path: return nil
            }
        }
    }

    private func gradients(_ paint: IconArt.Paint) -> [IconArt.Stop]? {
        switch paint {
        case .solid, .vertical: return nil
        case .linear(_, _, let stops), .radial(_, _, let stops): return stops
        }
    }

    // MARK: What ships

    func testTheShippedIconIsTheRefinedCloakOnItsPlate() {
        // The user's choice: concept A. The app icon set (.icns, macOS 15) is drawn on the plate,
        // the menu-bar item is A's template, and make-icon draws A when no concept is named.
        XCTAssertEqual(IconArt.shipped, .refinedCloak)
        for pixels in sizes {
            XCTAssertEqual(IconArt.items(.app(pixels: pixels)), IconArt.items(.app(pixels: pixels), concept: .refinedCloak, frame: .plate))
        }
        XCTAssertEqual(IconArt.items(.template), IconArt.items(.template, concept: .refinedCloak))
        for concept in IconArt.Concept.allCases where concept != .refinedCloak {
            XCTAssertNotEqual(IconArt.items(.app(pixels: 1024)), IconArt.items(.app(pixels: 1024), concept: concept, frame: .plate), "\(concept)")
            XCTAssertNotEqual(IconArt.items(.template), IconArt.items(.template, concept: concept), "\(concept)")
        }
        XCTAssertEqual(IconArt.MakeIconArguments(["make-icon", "--out", "d"])?.concept, .refinedCloak)
    }

    func testAConceptIsNamedTheWayACommandLineWouldName() {
        XCTAssertEqual(IconArt.Concept.allCases, [.classic, .refinedCloak, .nightGlobe, .timeShield])
        XCTAssertEqual(IconArt.Concept(rawValue: "refined-cloak"), .refinedCloak)
        XCTAssertEqual(IconArt.Concept(rawValue: "night-globe"), .nightGlobe)
        XCTAssertEqual(IconArt.Concept(rawValue: "time-shield"), .timeShield)
        XCTAssertEqual(IconArt.Frame(rawValue: "full-bleed"), .fullBleed)
        XCTAssertEqual(IconArt.Frame(rawValue: "plate"), .plate)
    }

    // MARK: Full bleed (macOS 26 and later)

    func testFullBleedArtworkFillsTheCanvasAndKeepsTheMarkInTheSafeArea() {
        let safe = IconArt.safeArea
        XCTAssertEqual(safe.min, 102.4, accuracy: 1e-9)
        XCTAssertEqual(safe.max, 921.6, accuracy: 1e-9)
        for concept in concepts {
            for pixels in sizes {
                let items = IconArt.items(.app(pixels: pixels), concept: concept, frame: .fullBleed)
                let label = "\(concept) \(pixels)"
                // The system rounds the tile itself: the background covers every corner.
                guard let first = items.first else { return XCTFail(label) }
                XCTAssertEqual(first.layer, .background, label)
                XCTAssertTrue(first.clip.isEmpty && first.clipPath == nil && first.opacity == 1, label)
                let box = extent(first.shape)
                XCTAssertTrue(box.minX <= 0 && box.minY <= 0 && box.maxX >= IconArt.canvas && box.maxY >= IconArt.canvas, label)
                if case .roundedRect(_, _, _, _, let radius) = first.shape { XCTAssertEqual(radius, 0, label) }
                // Background first, then the mark: two layers, each in one piece.
                let layers = items.map(\.layer)
                let firstForeground = layers.firstIndex(of: .foreground) ?? layers.count
                XCTAssertTrue(layers[firstForeground...].allSatisfy { $0 == .foreground }, label)
                XCTAssertGreaterThan(layers.count, firstForeground, "\(label): there is a mark")
                for item in items where item.layer == .foreground {
                    let drawn = painted(item)
                    XCTAssertGreaterThanOrEqual(drawn.minX, safe.min - 1e-9, "\(label) \(item.shape)")
                    XCTAssertGreaterThanOrEqual(drawn.minY, safe.min - 1e-9, "\(label) \(item.shape)")
                    XCTAssertLessThanOrEqual(drawn.maxX, safe.max + 1e-9, "\(label) \(item.shape)")
                    XCTAssertLessThanOrEqual(drawn.maxY, safe.max + 1e-9, "\(label) \(item.shape)")
                }
            }
        }
    }

    // MARK: Plate (macOS 15)

    func testThePlateIsAContinuousSquircleInsetByAHundred() {
        let plate = IconArt.plateOutline
        XCTAssertEqual(plate, IconArt.Path.squircle(x: 100, y: 100, size: 824))
        for concept in concepts {
            for pixels in sizes {
                let items = IconArt.items(.app(pixels: pixels), concept: concept, frame: .plate)
                let label = "\(concept) \(pixels)"
                for item in items {
                    let drawn = painted(item)
                    XCTAssertGreaterThanOrEqual(drawn.minX, 100 - 1e-9, "\(label) \(item.shape)")
                    XCTAssertGreaterThanOrEqual(drawn.minY, 100 - 1e-9, "\(label) \(item.shape)")
                    XCTAssertLessThanOrEqual(drawn.maxX, 924 + 1e-9, "\(label) \(item.shape)")
                    XCTAssertLessThanOrEqual(drawn.maxY, 924 + 1e-9, "\(label) \(item.shape)")
                    if item.layer == .background {
                        // Either the plate itself (for its shadow) or something cut to it.
                        XCTAssertTrue(item.shape == .path(plate) || item.clipPath == plate, "\(label) \(item.shape)")
                    } else {
                        // The mark is the full-bleed mark made as much smaller as the plate is.
                        let inner = 512 - (512 - IconArt.safeArea.min) * 824 / 1024
                        XCTAssertGreaterThanOrEqual(drawn.minX, inner - 1e-6, label)
                        XCTAssertLessThanOrEqual(drawn.maxY, 1024 - inner + 1e-6, label)
                    }
                }
                XCTAssertEqual(items.filter { $0.layer == .foreground }.count,
                               IconArt.items(.app(pixels: pixels), concept: concept, frame: .fullBleed).filter { $0.layer == .foreground }.count, label)
                XCTAssertEqual(items.contains { $0.shadow > 0 && $0.shape == .path(plate) }, pixels > 32, "\(label): the plate's shadow")
            }
        }
    }

    // MARK: Small sizes

    func testAtSixteenAndThirtyTwoPixelsEveryLineIsWideEnoughToSee() {
        for concept in concepts {
            for frame in IconArt.Frame.allCases {
                for (pixels, least) in [(16, 1.25), (32, 1.5)] {
                    let items = IconArt.items(.app(pixels: pixels), concept: concept, frame: frame)
                    for width in strokeWidths(items) {
                        XCTAssertGreaterThanOrEqual(width * Double(pixels) / IconArt.canvas, least, "\(concept) \(frame) \(pixels)")
                    }
                    // Nothing faint and nothing soft: at this size it is a smudge.
                    for item in items where item.layer == .foreground {
                        XCTAssertGreaterThanOrEqual(item.opacity, 0.3, "\(concept) \(frame) \(pixels) \(item.shape)")
                        XCTAssertEqual(item.shadow, 0, "\(concept) \(frame) \(pixels)")
                    }
                }
            }
        }
    }

    func testSmallSizesAreSimplerThanLargeOnes() {
        for concept in concepts {
            let small = IconArt.items(.app(pixels: 16), concept: concept, frame: .fullBleed).count
            let middle = IconArt.items(.app(pixels: 64), concept: concept, frame: .fullBleed).count
            let large = IconArt.items(.app(pixels: 1024), concept: concept, frame: .fullBleed).count
            XCTAssertLessThan(small, large, "\(concept)")
            XCTAssertLessThanOrEqual(small, middle, "\(concept)")
            XCTAssertLessThanOrEqual(middle, large, "\(concept)")
        }
    }

    // MARK: Menu bar

    func testEachMenuBarTemplateIsOneColourWithoutAPlateAndReadsAtEighteenPixels() {
        for concept in concepts {
            let items = IconArt.items(.template, concept: concept)
            let label = "\(concept)"
            XCTAssertFalse(items.isEmpty, label)
            XCTAssertEqual(Set(items.map { "\($0.paint)" }).count, 1, "\(label): the system tints it")
            XCTAssertTrue(items.allSatisfy { if case .solid = $0.paint { return true } else { return false } }, label)
            XCTAssertTrue(items.allSatisfy { $0.opacity == 1 && $0.shadow == 0 && $0.layer == .foreground }, label)
            XCTAssertFalse(items.contains { if case .roundedRect = $0.shape { return true } else { return false } }, "\(label): no plate")
            for item in items {
                let box = painted(item)
                XCTAssertGreaterThanOrEqual(box.minX, 0, label)
                XCTAssertGreaterThanOrEqual(box.minY, 0, label)
                XCTAssertLessThanOrEqual(box.maxX, IconArt.canvas, label)
                XCTAssertLessThanOrEqual(box.maxY, IconArt.canvas, label)
                // No shape fills the square either: that would be a plate in disguise.
                XCTAssertFalse(box.minX <= 8 && box.minY <= 8 && box.maxX >= IconArt.canvas - 8 && box.maxY >= IconArt.canvas - 8, label)
            }
            for width in strokeWidths(items) {
                XCTAssertGreaterThanOrEqual(width * 18 / IconArt.canvas, 1.4, "\(label): eighteen points high")
            }
            let erasing = items.map(\.erases)
            if let first = erasing.firstIndex(of: true) {
                XCTAssertTrue(erasing[first...].allSatisfy { $0 }, "\(label): erasers come last")
            }
            XCTAssertNotEqual(items, IconArt.items(.template, concept: .classic), "\(label): its own glyph")
        }
    }

    // MARK: A, as shipped

    /// The radius of the first disc an item list draws in the foreground: the dial.
    private func dialRadius(_ items: [IconArt.Item]) -> Double? {
        for item in items where item.layer == .foreground {
            if case .disc(let circle) = item.shape { return circle.radius }
        }
        return nil
    }

    func testAtSixteenAndThirtyTwoPixelsTheDialOnThePlateIsWholePixels() {
        // The centre falls between pixels; a radius of whole pixels puts the dial's left, right,
        // top and bottom on pixel edges, so the outline is crisp where it is straightest.
        for (pixels, radius) in [(16, 5.0), (32, 10.0)] {
            let items = IconArt.items(.app(pixels: pixels), concept: .refinedCloak, frame: .plate)
            guard let dial = dialRadius(items) else { return XCTFail("\(pixels): no dial") }
            XCTAssertEqual(dial * Double(pixels) / IconArt.canvas, radius, accuracy: 1e-6, "\(pixels)")
        }
    }

    func testSmallSizesOfAAreFlatAndKeepTheVeilClearOfTheHand() {
        for pixels in [16, 32] {
            for frame in IconArt.Frame.allCases {
                let items = IconArt.items(.app(pixels: pixels), concept: .refinedCloak, frame: frame)
                let label = "\(pixels) \(frame)"
                for item in items where item.layer == .foreground {
                    // One colour per part: a gradient at this size is a grey smear.
                    if case .solid = item.paint {} else { XCTFail("\(label): \(item.paint)") }
                    XCTAssertEqual(item.opacity, 1, label)
                }
                // The veil is clipped to a circle a pixel inside the dial: a light rim stays all round.
                let dial = dialRadius(items) ?? 0
                let veiled = items.filter { item in
                    if case .solid(let color) = item.paint, color == IconArt.Cloak.veil { return true }
                    return false
                }
                XCTAssertEqual(veiled.count, 1, label)
                let rim = (dial - (veiled.first?.clip.first?.radius ?? dial)) * Double(pixels) / IconArt.canvas
                XCTAssertEqual(rim, frame == .plate ? 1 : IconArt.canvas / 824, accuracy: 1e-6, label)
            }
        }
    }

    func testLargeSizesOfAHaveTheFinish() {
        let items = IconArt.items(.app(pixels: 1024), concept: .refinedCloak, frame: .fullBleed)
        let background = items.filter { $0.layer == .background }
        // The tile's gradient, a sheen and a light along the top edge.
        XCTAssertEqual(background.count, 3)
        guard case .linear(let from, let to, let stops) = background[2].paint else { return XCTFail("no top light") }
        XCTAssertEqual(from.y, 0)
        XCTAssertLessThan(to.y, IconArt.canvas / 2, "the top light is gone before the middle")
        XCTAssertGreaterThan(stops.first!.color.alpha, 0)
        XCTAssertEqual(stops.last!.color.alpha, 0)
        // Twelve ticks: the quarters heavier than the hours between them.
        let ticks = items.compactMap { item -> Double? in
            guard case .line(let a, let b, let width) = item.shape, case .solid = item.paint, item.clip.isEmpty else { return nil }
            let length = ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
            return length < 0.3 * IconArt.canvas / 2 ? width : nil
        }
        XCTAssertEqual(ticks.count, 12)
        XCTAssertEqual(Set(ticks).count, 2)
        // The veil's edge eases out: its gradient ends transparent, with no step in between.
        let veil = items.first { item in
            if case .radial(_, _, let stops) = item.paint, item.clip.count == 1, stops.last?.color.alpha == 0, stops.first!.color.red < 0.2 { return true }
            return false
        }
        guard case .radial(_, _, let veilStops)? = veil?.paint else { return XCTFail("no soft veil") }
        let alphas = veilStops.map(\.color.alpha)
        XCTAssertGreaterThanOrEqual(veilStops.count, 6)
        XCTAssertEqual(alphas, alphas.sorted(by: >), "the veil only fades outwards")
        // The rim is lit from above.
        XCTAssertTrue(items.contains { item in
            if case .ring = item.shape, case .linear(let a, let b, _) = item.paint { return a.y < b.y }
            return false
        })
        // Nothing baked into the foreground layer of a 1024 tile but the dial's own shadow.
        XCTAssertEqual(items.filter { $0.shadow > 0 }.count, 1)
    }

    func testTheMenuBarGlyphOfASitsOnTheEighteenPointGrid() {
        let items = IconArt.items(.template, concept: .refinedCloak)
        let pixel = IconArt.canvas / 18
        // Every line has the same weight, a pixel and a half at 1x (three pixels at 2x).
        let widths = strokeWidths(items)
        XCTAssertEqual(widths.count, 3, "the outline and two hands")
        for width in widths { XCTAssertEqual(width / pixel, 1.5, accuracy: 1e-9) }
        // The outline's outer edge is a whole number of pixels from the centre (8 at 1x).
        guard case .ring(let ring, let width) = items[0].shape else { return XCTFail("the outline comes first") }
        XCTAssertEqual((ring.radius + width / 2) / pixel, 8, accuracy: 1e-9)
        XCTAssertEqual(ring.center, IconArt.Point(512, 512))
        // No eraser: what is kept apart is kept apart by the veil's own clip.
        XCTAssertFalse(items.contains { $0.erases })
        XCTAssertTrue(items.contains { $0.clipPath?.evenOdd == true })
    }

    // MARK: All of it

    func testEveryDrawingIsWellFormed() {
        var variants: [(IconArt.Concept, IconArt.Variant, IconArt.Frame)] = []
        for concept in IconArt.Concept.allCases {
            for frame in IconArt.Frame.allCases {
                variants += sizes.map { (concept, .app(pixels: $0), frame) }
            }
            variants.append((concept, .template, .plate))
        }
        for (concept, variant, frame) in variants {
            let items = IconArt.items(variant, concept: concept, frame: frame)
            let label = "\(concept) \(variant) \(frame)"
            for item in items {
                XCTAssertTrue((0...1).contains(item.opacity), label)
                if let stops = gradients(item.paint) {
                    XCTAssertGreaterThanOrEqual(stops.count, 2, label)
                    XCTAssertEqual(stops.map(\.offset), stops.map(\.offset).sorted(), label)
                    XCTAssertTrue(stops.allSatisfy { (0...1).contains($0.offset) }, label)
                }
            }
            let svg = IconArt.svg(items, size: 128)
            let parser = XMLParser(data: Data(svg.utf8))
            XCTAssertTrue(parser.parse(), "\(label): \(String(describing: parser.parserError))")
            let drawn = ["<rect x=", "<circle cx=", "<line ", "<path d="].map { svg.components(separatedBy: $0).count - 1 }.reduce(0, +)
            let clips = items.map { $0.clip.count + ($0.clipPath == nil ? 0 : 1) }.reduce(0, +)
            XCTAssertEqual(drawn, items.count + clips, label)
        }
    }

    func testTheConceptsLookDifferentFromEachOther() {
        // Not a judgement of looks: only that they do not share a background or a glyph.
        let backgrounds = concepts.map { "\(IconArt.items(.app(pixels: 1024), concept: $0, frame: .fullBleed).first!.paint)" }
        XCTAssertEqual(Set(backgrounds).count, concepts.count)
        let glyphs = concepts.map { IconArt.svg(IconArt.items(.template, concept: $0), size: 18) }
        XCTAssertEqual(Set(glyphs).count, concepts.count)
    }

    /// Not a check: writes every concept to the directory named by ZC_ICON_PREVIEW, to look at.
    func testWriteConceptPreviews() throws {
        guard let directory = ProcessInfo.processInfo.environment["ZC_ICON_PREVIEW"] else { return }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        for concept in IconArt.Concept.allCases {
            let url = root.appendingPathComponent(concept.rawValue, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for frame in IconArt.Frame.allCases {
                for pixels in sizes {
                    try Data(IconArt.svg(IconArt.items(.app(pixels: pixels), concept: concept, frame: frame), size: pixels).utf8)
                        .write(to: url.appendingPathComponent("\(frame.rawValue)-\(pixels).svg"))
                }
            }
            for size in [18, 36, 256] {
                try Data(IconArt.svg(IconArt.items(.template, concept: concept), size: size).utf8)
                    .write(to: url.appendingPathComponent("template-\(size).svg"))
            }
        }
        // The outline the Dock's mask follows, for the preview's mock Dock tile.
        try Data(IconArt.Path.squircle(x: 0, y: 0, size: IconArt.canvas).svg.utf8).write(to: root.appendingPathComponent("tile-mask.txt"))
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
        XCTAssertEqual(IconArt.MakeIconArguments(["make-icon", "--concept", "night-globe", "--out", "d", "--frame", "full-bleed"]),
                       IconArt.MakeIconArguments(out: "d", concept: .nightGlobe, frame: .fullBleed))
    }

    func testAnythingElseIsAUsageError() {
        XCTAssertNil(IconArt.MakeIconArguments(["make-icon"]))
        XCTAssertNil(IconArt.MakeIconArguments(["make-icon", "--out"]))
        XCTAssertNil(IconArt.MakeIconArguments(["make-icon", "--out", "d", "--concept", "sunrise"]))
        XCTAssertNil(IconArt.MakeIconArguments(["make-icon", "--out", "d", "--frame"]))
        XCTAssertNil(IconArt.MakeIconArguments(["make-icon", "--out", "d", "--verbose"]))
        XCTAssertNil(IconArt.MakeIconArguments(["make-icon", "--out", "d", "--out", "e"]))
    }
}

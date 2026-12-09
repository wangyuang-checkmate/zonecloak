import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import ZCCore

/// The drawing vocabulary of `IconArt`: Bezier paths, gradients, opacity and layers, and how
/// they are written out as SVG.
final class IconArtEngineTests: XCTestCase {
    typealias P = IconArt.Point

    // MARK: Paths

    func testPathDataIsParsedIntoSegments() throws {
        let path = try XCTUnwrap(IconArt.Path(svg: "M10 20 L30,40 H50 V-60.5 C1 2 3 4 5 6 Q7 8 9 10 Z"))
        XCTAssertEqual(path.segments, [
            .move(P(10, 20)), .line(P(30, 40)), .horizontal(50), .vertical(-60.5),
            .cubic(P(1, 2), P(3, 4), P(5, 6)), .quad(P(7, 8), P(9, 10)), .close,
        ])
        XCTAssertFalse(path.evenOdd)
    }

    func testRepeatedCoordinatesContinueTheCommandAndAMoveContinuesAsLines() throws {
        let path = try XCTUnwrap(IconArt.Path(svg: "M0 0 10 10 20 0L30 0 40 10H1 2Z"))
        XCTAssertEqual(path.segments, [
            .move(P(0, 0)), .line(P(10, 10)), .line(P(20, 0)), .line(P(30, 0)), .line(P(40, 10)),
            .horizontal(1), .horizontal(2), .close,
        ])
    }

    func testOnlyTheAbsoluteSubsetIsAccepted() {
        XCTAssertNil(IconArt.Path(svg: "m10 10 l5 5"), "relative commands are not in the subset")
        XCTAssertNil(IconArt.Path(svg: "M0 0 A5 5 0 0 1 10 10"), "arcs are not in the subset")
        XCTAssertNil(IconArt.Path(svg: "L10 10"), "a path starts with a move")
        XCTAssertNil(IconArt.Path(svg: "M0 0 C1 2 3 4 5"), "a curve needs three points")
        XCTAssertNil(IconArt.Path(svg: "M0 0 L1 x"))
        XCTAssertNil(IconArt.Path(svg: ""))
    }

    func testPathDataRoundTrips() throws {
        let text = "M512 100 C740 100 924 284 924 512 Q924 924 512 924 L100 512 H120 V140 Z"
        let path = try XCTUnwrap(IconArt.Path(svg: text))
        XCTAssertEqual(IconArt.Path(svg: path.svg), path)
        XCTAssertEqual(path.svg, text)
    }

    func testTheBoundsOfAPathHoldEveryPointItCanReach() {
        let path = IconArt.Path([.move(P(10, 20)), .horizontal(300), .vertical(5), .cubic(P(400, 0), P(0, 600), P(50, 50)), .close])
        let box = path.bounds
        XCTAssertEqual(box.minX, 0)
        XCTAssertEqual(box.minY, 0)
        XCTAssertEqual(box.maxX, 400)
        XCTAssertEqual(box.maxY, 600)
    }

    func testACirclePathStaysOnItsCircle() {
        let circle = IconArt.Path.circle(IconArt.Circle(center: P(512, 512), radius: 300))
        let box = circle.bounds
        XCTAssertEqual(box.minX, 212, accuracy: 0.001)
        XCTAssertEqual(box.maxY, 812, accuracy: 0.001)
        // Four cubic quarters; the classic constant keeps the midpoints within 0.03 % of the radius.
        for point in circle.sampled(perCurve: 16) {
            XCTAssertEqual(hypot(point.x - 512, point.y - 512), 300, accuracy: 0.1)
        }
    }

    func testTheSquircleIsAContinuousCornerNotACircularOne() {
        let plate = IconArt.Path.squircle(x: 100, y: 100, size: 824)
        let box = plate.bounds
        XCTAssertEqual(box.minX, 100, accuracy: 0.001)
        XCTAssertEqual(box.minY, 100, accuracy: 0.001)
        XCTAssertEqual(box.maxX, 924, accuracy: 0.001)
        XCTAssertEqual(box.maxY, 924, accuracy: 0.001)
        XCTAssertTrue(plate.segments.contains { if case .cubic = $0 { return true } else { return false } })
        // A circular corner of the same radius starts bending 0.225 × 824 from the corner; a
        // continuous one starts earlier and bends gently, so its straight part is shorter.
        let radius = 0.225 * 824
        let firstBend = plate.segments.compactMap { segment -> P? in
            if case .line(let point) = segment { return point } else { return nil }
        }
        XCTAssertTrue(firstBend.contains { $0.y == 100 && 924 - $0.x > radius * 1.4 }, "\(firstBend)")
        // And it is still close to the circular corner at its diagonal: the plate looks the size it is.
        let points = plate.sampled(perCurve: 64)
        let diagonal = points.min { hypot($0.x - 924, $0.y - 100) < hypot($1.x - 924, $1.y - 100) }!
        let circular = radius * (sqrt(2) - 1)
        XCTAssertEqual(hypot(diagonal.x - 924, diagonal.y - 100), circular, accuracy: radius * 0.12)
        // Every sample lies inside the square it was made for.
        XCTAssertTrue(points.allSatisfy { $0.x >= 99.999 && $0.x <= 924.001 && $0.y >= 99.999 && $0.y <= 924.001 })
    }

    // MARK: Paint

    func testALinearGradientAtAnAngleRunsThroughTheCentreAndReachesTheCorners() {
        let stops = [IconArt.Stop(0, IconArt.Color(0x000000)), IconArt.Stop(0.4, IconArt.Color(0x808080)),
                     IconArt.Stop(1, IconArt.Color(0xFFFFFF))]
        // CSS's convention: 180 degrees runs from the top down, 90 from left to right.
        guard case .linear(let down, let downEnd, _) = IconArt.Paint.linear(angle: 180, stops: stops),
              case .linear(let right, let rightEnd, _) = IconArt.Paint.linear(angle: 90, stops: stops),
              case .linear(let diagonal, let diagonalEnd, let kept) = IconArt.Paint.linear(angle: 135, stops: stops) else {
            return XCTFail("not a linear gradient")
        }
        XCTAssertEqual(down.x, 512, accuracy: 1e-9)
        XCTAssertEqual(down.y, 0, accuracy: 1e-9)
        XCTAssertEqual(downEnd.y, 1024, accuracy: 1e-9)
        XCTAssertEqual(right.x, 0, accuracy: 1e-9)
        XCTAssertEqual(rightEnd.x, 1024, accuracy: 1e-9)
        // Corner to corner, so that both corners get the end colours.
        XCTAssertEqual(diagonal.x, 0, accuracy: 1e-9)
        XCTAssertEqual(diagonal.y, 0, accuracy: 1e-9)
        XCTAssertEqual(diagonalEnd.x, 1024, accuracy: 1e-9)
        XCTAssertEqual(diagonalEnd.y, 1024, accuracy: 1e-9)
        XCTAssertEqual(kept, stops)
    }

    // MARK: SVG

    private func parses(_ svg: String, file: StaticString = #filePath, line: UInt = #line) {
        let parser = XMLParser(data: Data(svg.utf8))
        XCTAssertTrue(parser.parse(), String(describing: parser.parserError), file: file, line: line)
    }

    func testTheSVGWritesPathsGradientsOpacityAndClipPaths() {
        let star = IconArt.Path(svg: "M100 100 L900 100 L500 900 Z", evenOdd: true)!
        let stops = [IconArt.Stop(0, IconArt.Color(0x112233)), IconArt.Stop(0.5, IconArt.Color(0x445566, alpha: 0.5)),
                     IconArt.Stop(1, IconArt.Color(0x778899))]
        let items = [
            IconArt.Item(.path(star), .linear(angle: 135, stops: stops), layer: .background),
            IconArt.Item(.stroke(star, width: 12), .radial(center: P(512, 400), radius: 300, stops: stops), opacity: 0.4,
                         clipPath: IconArt.Path.circle(IconArt.Circle(center: P(512, 512), radius: 400))),
        ]
        let svg = IconArt.svg(items, size: 128)
        parses(svg)
        XCTAssertTrue(svg.contains("<path d=\"M100 100 L900 100 L500 900 Z\" fill=\"url(#"), svg)
        XCTAssertTrue(svg.contains("fill-rule=\"evenodd\""), svg)
        XCTAssertTrue(svg.contains("<linearGradient id=") && svg.contains("x1=\"0\" y1=\"0\" x2=\"1024\" y2=\"1024\""), svg)
        XCTAssertTrue(svg.contains("<radialGradient id=") && svg.contains("cx=\"512\" cy=\"400\" r=\"300\""), svg)
        XCTAssertEqual(svg.components(separatedBy: "<stop ").count - 1, 6, svg)
        XCTAssertTrue(svg.contains("offset=\"0.5\" stop-color=\"rgba(68,85,102,0.5)\""), svg)
        XCTAssertTrue(svg.contains("fill=\"none\" stroke=\"url(#"), svg)
        XCTAssertTrue(svg.contains("stroke-linejoin=\"round\""), svg)
        XCTAssertTrue(svg.contains("opacity=\"0.4\""), svg)
        XCTAssertTrue(svg.contains("<clipPath id=") && svg.contains("<clipPath id=\"c3\"><path d=\"M912 512 C"), svg)
        // Layers are written out, for a later export as separate layers.
        XCTAssertTrue(svg.contains("data-layer=\"background\""), svg)
        XCTAssertTrue(svg.contains("data-layer=\"foreground\""), svg)
    }

    func testOpacityOneIsNotWrittenAndTheClassicDrawingKeepsItsSVG() {
        let svg = IconArt.svg(IconArt.items(.app(pixels: 1024), concept: .classic), size: 1024)
        XCTAssertFalse(svg.contains(" opacity="), "flood-opacity of the shadow aside")
        XCTAssertFalse(svg.contains("<path"))
    }

    // MARK: Items

    func testEveryItemHasALayerAndTheClassicPlateIsTheBackground() {
        let items = IconArt.items(.app(pixels: 1024), concept: .classic)
        XCTAssertEqual(items.first?.layer, .background)
        XCTAssertEqual(items.filter { $0.layer == .background }.count, 1)
        XCTAssertTrue(IconArt.items(.template).allSatisfy { $0.layer == .foreground })
        XCTAssertTrue(items.allSatisfy { $0.opacity == 1 && $0.clipPath == nil })
    }

    func testScalingAnItemScalesItsGeometryItsPaintAndItsShadow() {
        let item = IconArt.Item(.line(from: P(112, 512), to: P(912, 512), width: 100),
                                .radial(center: P(612, 512), radius: 200, stops: [IconArt.Stop(0, IconArt.white), IconArt.Stop(1, IconArt.night)]),
                                clip: [IconArt.Circle(center: P(512, 512), radius: 400)], shadow: 20,
                                clipPath: .circle(IconArt.Circle(center: P(512, 512), radius: 400)))
        let half = item.scaled(0.5)
        XCTAssertEqual(half.shape, .line(from: P(312, 512), to: P(712, 512), width: 50))
        XCTAssertEqual(half.paint, .radial(center: P(562, 512), radius: 100, stops: [IconArt.Stop(0, IconArt.white), IconArt.Stop(1, IconArt.night)]))
        XCTAssertEqual(half.clip, [IconArt.Circle(center: P(512, 512), radius: 200)])
        XCTAssertEqual(half.shadow, 10)
        XCTAssertEqual(half.clipPath?.bounds.minX ?? 0, 312, accuracy: 1e-9)
        XCTAssertEqual(half.layer, item.layer)
    }
}

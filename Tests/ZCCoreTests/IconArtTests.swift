import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import ZCCore

/// The shipped icon (`IconArt.shipped`, the refined cloak since 0.4.2) as the app draws it.
final class IconArtTests: XCTestCase {

    private func extent(_ shape: IconArt.Shape) -> (minX: Double, minY: Double, maxX: Double, maxY: Double) {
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

    private let variants: [IconArt.Variant] = [.app(pixels: 16), .app(pixels: 32), .app(pixels: 64), .app(pixels: 1024), .template]

    func testEverythingThatIsNotClippedLiesInsideTheCanvas() {
        for variant in variants {
            for item in IconArt.items(variant) where item.clip.isEmpty {
                let box = extent(item.shape)
                XCTAssertGreaterThanOrEqual(box.minX, 0, "\(variant) \(item.shape)")
                XCTAssertGreaterThanOrEqual(box.minY, 0, "\(variant) \(item.shape)")
                XCTAssertLessThanOrEqual(box.maxX, IconArt.canvas, "\(variant) \(item.shape)")
                XCTAssertLessThanOrEqual(box.maxY, IconArt.canvas, "\(variant) \(item.shape)")
            }
        }
    }

    func testWhatErasesComesLast() {
        // Both ways of drawing the list rely on it: an eraser takes away from everything before it.
        for variant in variants {
            let erasing = IconArt.items(variant).map(\.erases)
            if let first = erasing.firstIndex(of: true) {
                XCTAssertTrue(erasing[first...].allSatisfy { $0 }, "\(variant)")
            }
        }
        XCTAssertFalse(IconArt.items(.app(pixels: 1024)).contains { $0.erases }, "the app icon is opaque where it is painted")
        // The classic glyph cuts the hand under the cloak out of the menu-bar image; the shipped
        // one (A) keeps it apart with the veil's clip and needs no eraser.
        XCTAssertTrue(IconArt.items(.template, concept: .classic).contains { $0.erases })
        XCTAssertFalse(IconArt.items(.template).contains { $0.erases })
    }

    func testTheMenuBarImageHasOneColourAndNoPlate() {
        let items = IconArt.items(.template)
        XCTAssertEqual(Set(items.map { "\($0.paint)" }).count, 1, "the system tints it: only coverage matters")
        XCTAssertFalse(items.contains { if case .roundedRect = $0.shape { return true } else { return false } })
        XCTAssertTrue(items.allSatisfy { $0.shadow == 0 })
    }

    func testSmallSizesGetHeavierLinesAndNoShadow() {
        func hand(_ variant: IconArt.Variant) -> Double {
            for item in IconArt.items(variant) {
                if case .line(_, _, let width) = item.shape { return width }
            }
            return 0
        }
        XCTAssertGreaterThan(hand(.app(pixels: 16)), hand(.app(pixels: 256)) * 1.5)
        XCTAssertTrue(IconArt.items(.app(pixels: 32)).allSatisfy { $0.shadow == 0 })
        XCTAssertTrue(IconArt.items(.app(pixels: 256)).contains { $0.shadow > 0 })
        // At sixteen pixels a line much thinner than a pixel and a half is a smudge.
        XCTAssertGreaterThanOrEqual(hand(.app(pixels: 16)) * 16 / IconArt.canvas, 1.3)
        XCTAssertGreaterThanOrEqual(hand(.app(pixels: 32)) * 32 / IconArt.canvas, 1.7)
        XCTAssertGreaterThanOrEqual(hand(.template) * 18 / IconArt.canvas, 1.4, "the menu-bar image is eighteen points high")
    }

    func testTheIconSetHasTheTenFilesTheSystemToolExpects() {
        XCTAssertEqual(IconArt.iconsetFiles.count, 10)
        XCTAssertEqual(Set(IconArt.iconsetFiles.map(\.name)).count, 10)
        for file in IconArt.iconsetFiles {
            // icon_<points>x<points>[@2x].png, and the pixels follow from the name.
            let parts = file.name.dropFirst("icon_".count).dropLast(".png".count).split(separator: "@")
            let points = Int(parts[0].split(separator: "x")[0]) ?? 0
            XCTAssertEqual(file.pixels, parts.count == 2 ? points * 2 : points, file.name)
        }
    }

    func testTheSVGIsWellFormedAndDrawsEveryItem() throws {
        for variant in variants {
            let items = IconArt.items(variant)
            let svg = IconArt.svg(items, size: 256)
            XCTAssertTrue(svg.hasPrefix("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"256\""))
            let parser = XMLParser(data: Data(svg.utf8))
            XCTAssertTrue(parser.parse(), "\(variant): \(String(describing: parser.parserError))")
            let shapes = ["<rect x=", "<circle cx=", "<line ", "<path d="].map { svg.components(separatedBy: $0).count - 1 }.reduce(0, +)
            // Every clip circle is a circle too, and every clip outline a path.
            let clips = items.map { $0.clip.count + ($0.clipPath == nil ? 0 : 1) }.reduce(0, +)
            XCTAssertEqual(shapes, items.count + clips, "\(variant)")
        }
    }

    /// Not a check: writes the drawings to the directory named by ZC_ICON_PREVIEW, to look at them.
    func testWritePreviews() throws {
        guard let directory = ProcessInfo.processInfo.environment["ZC_ICON_PREVIEW"] else { return }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for pixels in [16, 32, 64, 128, 256, 1024] {
            try Data(IconArt.svg(IconArt.items(.app(pixels: pixels)), size: pixels).utf8)
                .write(to: url.appendingPathComponent("app-\(pixels).svg"))
        }
        for size in [18, 36, 256] {
            try Data(IconArt.svg(IconArt.items(.template), size: size).utf8).write(to: url.appendingPathComponent("template-\(size).svg"))
        }
    }
}

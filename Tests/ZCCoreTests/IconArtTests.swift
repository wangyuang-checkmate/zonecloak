import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import ZCCore

/// The shipped icon (`IconArt.shipped`, the tie since 0.4.3) as the app draws it, at every size,
/// in every frame and appearance, and the menu-bar image in every state.
final class IconArtTests: XCTestCase {
    private let sizes = [16, 32, 64, 128, 256, 512, 1024]

    /// Every drawing the app makes of the shipped concept.
    private var drawings: [(label: String, items: [IconArt.Item])] {
        var out: [(String, [IconArt.Item])] = []
        for frame in IconArt.Frame.allCases {
            for appearance in IconArt.Appearance.allCases {
                for pixels in sizes {
                    out.append(("\(frame) \(appearance) \(pixels)",
                                IconArt.items(.app(pixels: pixels), concept: IconArt.shipped, frame: frame, appearance: appearance)))
                }
            }
        }
        for state in IconArt.GlyphState.allCases {
            out.append(("template \(state)", IconArt.template(state)))
        }
        return out
    }

    func testEverythingLiesInsideTheCanvas() {
        for (label, items) in drawings {
            XCTAssertFalse(items.isEmpty, label)
            for item in items {
                let box = IconMeasure.painted(item)
                XCTAssertGreaterThanOrEqual(box.minX, -1e-6, "\(label) \(item.shape)")
                XCTAssertGreaterThanOrEqual(box.minY, -1e-6, "\(label) \(item.shape)")
                XCTAssertLessThanOrEqual(box.maxX, IconArt.canvas + 1e-6, "\(label) \(item.shape)")
                XCTAssertLessThanOrEqual(box.maxY, IconArt.canvas + 1e-6, "\(label) \(item.shape)")
            }
        }
    }

    func testNothingErases() {
        // Both ways of drawing the list could erase; the tie needs no eraser: what is kept apart
        // is kept apart by a clip.
        for (label, items) in drawings {
            XCTAssertFalse(items.contains { $0.erases }, label)
        }
    }

    func testTheMenuBarImageHasOneColourAndNoPlate() {
        let items = IconArt.items(.template)
        XCTAssertEqual(items, IconArt.template(.normal))
        XCTAssertEqual(Set(items.map { "\($0.paint)" }).count, 1, "the system tints it: only coverage matters")
        XCTAssertFalse(items.contains { if case .roundedRect = $0.shape { return true } else { return false } })
        XCTAssertTrue(items.allSatisfy { $0.shadow == 0 })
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
        for (label, items) in drawings {
            let svg = IconArt.svg(items, size: 256)
            XCTAssertTrue(svg.hasPrefix("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"256\""), label)
            let parser = XMLParser(data: Data(svg.utf8))
            XCTAssertTrue(parser.parse(), "\(label): \(String(describing: parser.parserError))")
            let shapes = ["<rect x=", "<circle cx=", "<line ", "<path d="].map { svg.components(separatedBy: $0).count - 1 }.reduce(0, +)
            // Every clip circle is a circle too, and every clip outline a path.
            let clips = items.map { $0.clip.count + ($0.clipPath == nil ? 0 : 1) }.reduce(0, +)
            XCTAssertEqual(shapes, items.count + clips, label)
        }
    }

    /// Not a check: writes the drawings to the directory named by ZC_ICON_PREVIEW, to look at them:
    /// the icon set's drawings on the plate (app-N), full bleed in either appearance (full-N,
    /// full-dark-N), the Icon Composer layers, and the menu-bar image in every state.
    func testWritePreviews() throws {
        guard let directory = ProcessInfo.processInfo.environment["ZC_ICON_PREVIEW"] else { return }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        func write(_ items: [IconArt.Item], _ size: Int, _ name: String) throws {
            try Data(IconArt.svg(items, size: size).utf8).write(to: url.appendingPathComponent(name + ".svg"))
        }
        for pixels in sizes {
            try write(IconArt.items(.app(pixels: pixels)), pixels, "app-\(pixels)")
            try write(IconArt.items(.app(pixels: pixels), concept: IconArt.shipped, frame: .fullBleed), pixels, "full-\(pixels)")
            try write(IconArt.items(.app(pixels: pixels), concept: IconArt.shipped, frame: .fullBleed, appearance: .dark), pixels,
                      "full-dark-\(pixels)")
        }
        for layer in IconComposer.layers() {
            try write(layer.items, IconComposer.pixels, "composer-" + layer.name)
        }
        for state in IconArt.GlyphState.allCases {
            for size in [18, 36, 256] {
                try write(IconArt.template(state), size, "template-\(state.rawValue)-\(size)")
            }
        }
        // The outline the Dock's mask follows, for a preview's mock Dock tile.
        try Data(IconArt.Path.squircle(x: 0, y: 0, size: IconArt.canvas).svg.utf8).write(to: url.appendingPathComponent("tile-mask.txt"))
    }
}

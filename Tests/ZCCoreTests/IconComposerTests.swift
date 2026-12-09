import XCTest
@testable import ZCCore

/// The Icon Composer document (ZoneCloak.icon) that packaging compiles with actool for macOS 26
/// and later: its two layers come from the full-bleed frame's layer tags, and its icon.json names
/// exactly the files make-icon writes next to it.
final class IconComposerTests: XCTestCase {
    private func manifest(_ concept: IconArt.Concept = IconArt.shipped) throws -> [String: Any] {
        let text = IconComposer.manifest(concept: concept)
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try XCTUnwrap(object as? [String: Any])
    }

    func testTheDocumentIsNamedForTheBundlesIconName() {
        // CFBundleIconName in Info.plist and actool's --app-icon are this name without ".icon".
        XCTAssertEqual(IconComposer.iconName, "ZoneCloak")
        XCTAssertEqual(IconComposer.documentName, "ZoneCloak.icon")
        XCTAssertEqual(IconComposer.manifestName, "icon.json")
        XCTAssertEqual(IconComposer.assetsFolder, "Assets")
        XCTAssertEqual(IconComposer.pixels, 1024)
    }

    func testTheLayersAreTheFullBleedFramesLayers() {
        let layers = IconComposer.layers(concept: .refinedCloak)
        XCTAssertEqual(layers.map(\.name), ["foreground", "background"], "front to back")
        XCTAssertEqual(layers.map(\.file), ["foreground.png", "background.png"])
        let full = IconArt.items(.app(pixels: 1024), concept: .refinedCloak, frame: .fullBleed)
        XCTAssertEqual(layers[1].items, full.filter { $0.layer == .background })
        // The system draws each layer's shadow itself: none is baked into the mark.
        var expected = full.filter { $0.layer == .foreground }
        for index in expected.indices { expected[index].shadow = 0 }
        XCTAssertEqual(layers[0].items, expected)
        XCTAssertFalse(layers[0].items.isEmpty)
        XCTAssertTrue(layers.allSatisfy { layer in layer.items.allSatisfy { !$0.erases } })
    }

    func testTheManifestNamesEveryLayerFileAndNothingElse() throws {
        let json = try manifest()
        let groups = try XCTUnwrap(json["groups"] as? [[String: Any]])
        let named = groups.flatMap { group -> [String] in
            let layers = group["layers"] as? [[String: Any]] ?? []
            return layers.compactMap { $0["image-name"] as? String }
        }
        XCTAssertEqual(named, IconComposer.layers().map(\.file), "front group first")
        // The mark is opaque porcelain and ink: no glass or translucency to wash it out.
        for group in groups {
            for layer in group["layers"] as? [[String: Any]] ?? [] {
                XCTAssertEqual(layer["glass"] as? Bool, false)
            }
            let translucency = try XCTUnwrap(group["translucency"] as? [String: Any])
            XCTAssertEqual(translucency["enabled"] as? Bool, false)
        }
        XCTAssertNotNil(json["supported-platforms"])
    }

    func testTheFillBehindTheLayersIsTheTilesMiddleColour() throws {
        let fill = try XCTUnwrap(try manifest()["fill"] as? [String: Any])
        XCTAssertEqual(fill["solid"] as? String, IconComposer.colorString(IconArt.Cloak.tileMiddle))
        XCTAssertEqual(IconComposer.colorString(IconArt.Color(0xFF8000)), "srgb:1.00000,0.50196,0.00000,1.00000")
    }

    func testTheManifestIsTheSameEveryTime() {
        XCTAssertEqual(IconComposer.manifest(), IconComposer.manifest())
        XCTAssertTrue(IconComposer.manifest().hasSuffix("\n"))
        XCTAssertNotEqual(IconComposer.manifest(concept: .refinedCloak), IconComposer.manifest(concept: .nightGlobe),
                          "each concept's own fill")
    }
}

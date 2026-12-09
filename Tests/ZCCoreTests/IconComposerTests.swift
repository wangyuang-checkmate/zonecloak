import XCTest
@testable import ZCCore

/// The Icon Composer document (ZoneCloak.icon) that packaging compiles with actool for macOS 26
/// and later: its two layers come from the full-bleed frame's layer tags, and its icon.json names
/// exactly the files make-icon writes next to it.
final class IconComposerTests: XCTestCase {
    private func manifest(appearances: Bool = true) throws -> [String: Any] {
        let text = IconComposer.manifest(appearances: appearances)
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try XCTUnwrap(object as? [String: Any])
    }

    private func layerEntries(_ json: [String: Any]) throws -> [[String: Any]] {
        let groups = try XCTUnwrap(json["groups"] as? [[String: Any]])
        return groups.flatMap { $0["layers"] as? [[String: Any]] ?? [] }
    }

    func testTheDocumentIsNamedForTheBundlesIconName() {
        // CFBundleIconName in Info.plist and actool's --app-icon are this name without ".icon".
        XCTAssertEqual(IconComposer.iconName, "ZoneCloak")
        XCTAssertEqual(IconComposer.documentName, "ZoneCloak.icon")
        XCTAssertEqual(IconComposer.plainFolder, "plain", "ci/package.sh looks for plain/ZoneCloak.icon")
        XCTAssertEqual(IconComposer.manifestName, "icon.json")
        XCTAssertEqual(IconComposer.assetsFolder, "Assets")
        XCTAssertEqual(IconComposer.pixels, 1024)
    }

    func testTheLayersAreTheShirtAndTheSuit() {
        let layers = IconComposer.layers()
        XCTAssertEqual(layers.map(\.name), ["layer-1", "background"], "front to back")
        XCTAssertEqual(layers.map(\.file), ["layer-1.png", "background.png"])
        let full = IconArt.items(.app(pixels: 1024), concept: .tie, frame: .fullBleed)
        XCTAssertEqual(layers[1].items, full.filter { $0.layer == .background })
        XCTAssertEqual(layers[0].items, full.filter { $0.layer == .foreground })
        XCTAssertEqual(layers.map(\.glass), [true, false], "glass on the shirt only")
        XCTAssertTrue(layers.allSatisfy { layer in layer.items.allSatisfy { !$0.erases && $0.shadow == 0 } })
        XCTAssertEqual(layers[0].fills, [.light: IconArt.Color(0xF4F5F7), .dark: IconArt.Color(0xDADCE0)])
        XCTAssertEqual(layers[1].fills, [.light: IconArt.Color(0x0B0B0D), .dark: IconArt.Color(0x000000)])
    }

    func testTheManifestNamesEveryLayerFileAndNothingElse() throws {
        for appearances in [true, false] {
            let json = try manifest(appearances: appearances)
            let entries = try layerEntries(json)
            XCTAssertEqual(entries.compactMap { $0["image-name"] as? String }, IconComposer.layers().map(\.file), "front group first")
            XCTAssertEqual(entries.compactMap { $0["glass"] as? Bool }, [true, false])
            for group in try XCTUnwrap(json["groups"] as? [[String: Any]]) {
                let translucency = try XCTUnwrap(group["translucency"] as? [String: Any])
                XCTAssertEqual(translucency["enabled"] as? Bool, false, "the suit stays black")
            }
            XCTAssertNotNil(json["supported-platforms"])
        }
    }

    func testTheDarkAppearanceIsInTheFullDocumentOnly() throws {
        let entries = try layerEntries(try manifest())
        for (entry, light, dark) in zip3(entries, [0xF4F5F7, 0x0B0B0D], [0xDADCE0, 0x000000]) {
            let specializations = try XCTUnwrap(entry["fill-specializations"] as? [[String: Any]])
            XCTAssertEqual(specializations.count, 2)
            XCTAssertNil(specializations[0]["appearance"])
            XCTAssertEqual((specializations[0]["value"] as? [String: Any])?["solid"] as? String, IconComposer.colorString(IconArt.Color(UInt32(light))))
            XCTAssertEqual(specializations[1]["appearance"] as? String, "dark")
            XCTAssertEqual((specializations[1]["value"] as? [String: Any])?["solid"] as? String, IconComposer.colorString(IconArt.Color(UInt32(dark))))
        }
        let plain = IconComposer.manifest(appearances: false)
        XCTAssertFalse(plain.contains("specializations"))
        XCTAssertFalse(plain.contains("appearance"))
    }

    private func zip3<A, B, C>(_ a: [A], _ b: [B], _ c: [C]) -> [(A, B, C)] {
        zip(a, zip(b, c)).map { ($0, $1.0, $1.1) }
    }

    func testTheFillBehindTheLayersIsTheSuit() throws {
        let fill = try XCTUnwrap(try manifest()["fill"] as? [String: Any])
        XCTAssertEqual(fill["solid"] as? String, IconComposer.colorString(IconArt.Color(0x0B0B0D)))
        XCTAssertEqual(IconComposer.colorString(IconArt.Color(0xFF8000)), "srgb:1.00000,0.50196,0.00000,1.00000")
    }

    func testTheManifestIsTheSameEveryTime() {
        XCTAssertEqual(IconComposer.manifest(), IconComposer.manifest())
        XCTAssertTrue(IconComposer.manifest().hasSuffix("\n"))
        XCTAssertNotEqual(IconComposer.manifest(), IconComposer.manifest(appearances: false))
    }
}

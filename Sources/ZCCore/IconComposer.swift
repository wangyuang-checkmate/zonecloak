import Foundation

/// The Icon Composer document of the app icon for macOS 26 and later: a directory
/// `ZoneCloak.icon` holding `icon.json` and, in `Assets/`, one picture per layer. `zonecloak
/// make-icon` writes it next to the icon set (the pictures drawn by CoreGraphics from the layers
/// here); packaging compiles it with `xcrun actool` into the bundle's `Assets.car`, which the
/// system finds through `CFBundleIconName`. The layers are the full-bleed frame's, split by their
/// layer tags: the system masks the background to its shape and lays the mark over it.
///
/// Everything about the document's format is in this file, and none of it is verified against
/// Icon Composer or actool here (no Mac): what is assumed is marked [unverified] below. The CI
/// build prints actool's whole output and falls back to the plain .icns if it fails.
public enum IconComposer {
    /// The icon's name: CFBundleIconName, actool's `--app-icon` and the document's base name.
    public static let iconName = "ZoneCloak"
    public static let documentName = iconName + ".icon"
    /// [unverified] The file Icon Composer keeps the document's description in.
    public static let manifestName = "icon.json"
    /// [unverified] The folder, inside the document, that `image-name` is looked up in.
    public static let assetsFolder = "Assets"
    /// Every layer is drawn on a canvas this many pixels square, the size Icon Composer works in.
    public static let pixels = 1024

    public struct Layer: Equatable, Sendable {
        public var name: String
        /// The picture's file name inside `assetsFolder`.
        public var file: String
        public var items: [IconArt.Item]
    }

    /// The layers, front to back: the mark, then the tile's background. The mark carries no
    /// shadow of its own: the system casts one under each group.
    public static func layers(concept: IconArt.Concept = IconArt.shipped) -> [Layer] {
        let full = IconArt.items(.app(pixels: pixels), concept: concept, frame: .fullBleed)
        let mark = full.filter { $0.layer == .foreground }.map { item -> IconArt.Item in
            var flat = item
            flat.shadow = 0
            return flat
        }
        return [
            Layer(name: "foreground", file: "foreground.png", items: mark),
            Layer(name: "background", file: "background.png", items: full.filter { $0.layer == .background }),
        ]
    }

    /// A colour as icon.json writes one. [unverified] "srgb:" then red, green, blue and alpha
    /// from 0 to 1 with five decimals, as seen in documents Icon Composer saved.
    public static func colorString(_ color: IconArt.Color) -> String {
        let parts = [color.red, color.green, color.blue, color.alpha].map { String(format: "%.5f", $0) }
        return "srgb:" + parts.joined(separator: ",")
    }

    /// The text of icon.json, keys sorted so the same drawing gives the same bytes.
    ///
    /// [unverified] The schema, from documents Icon Composer (Xcode 26) saved:
    /// - `fill`: what is behind every group; `{"solid": colour}`. The background layer covers it
    ///   completely; it is the tile's middle colour so that nothing shows if it is not drawn.
    /// - `groups`: front to back, each with its `layers` (front to back, each naming its picture
    ///   by `image-name` and choosing `glass`), its `shadow` (`kind` "neutral" or "none" with an
    ///   `opacity`) and its `translucency` (`enabled`, `value`). The dial is opaque porcelain and
    ///   ink: neither glass nor translucency, so the system's material does not wash it out.
    /// - `supported-platforms`: `{"squares": "shared"}`, the square icons of macOS and iOS.
    public static func manifest(concept: IconArt.Concept = IconArt.shipped) -> String {
        let all = layers(concept: concept)
        func group(_ layer: Layer, shadow: String, opacity: Double) -> [String: Any] {
            [
                "layers": [["image-name": layer.file, "name": layer.name, "glass": false] as [String: Any]],
                "shadow": ["kind": shadow, "opacity": opacity] as [String: Any],
                "translucency": ["enabled": false, "value": 0] as [String: Any],
            ]
        }
        let fill = colorString(fillColor(concept))
        let document: [String: Any] = [
            "fill": ["solid": fill],
            "groups": [group(all[0], shadow: "neutral", opacity: 0.5), group(all[1], shadow: "none", opacity: 0)],
            "supported-platforms": ["squares": "shared"],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}\n" }
        return text + "\n"
    }

    /// The colour behind the layers: the middle stop of the concept's tile gradient.
    static func fillColor(_ concept: IconArt.Concept) -> IconArt.Color {
        let background = layers(concept: concept).last?.items.first?.paint.colors ?? []
        return background.isEmpty ? IconArt.Cloak.tileMiddle : background[background.count / 2]
    }
}

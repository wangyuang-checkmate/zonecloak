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
/// build prints actool's whole output and, if the document is refused, tries the plain one (no
/// appearances), then falls back to the .icns.
public enum IconComposer {
    /// The icon's name: CFBundleIconName, actool's `--app-icon` and the document's base name.
    public static let iconName = "ZoneCloak"
    public static let documentName = iconName + ".icon"
    /// Where make-icon puts the plain document, the one without appearances, beside the full one:
    /// `plain/ZoneCloak.icon`, under the same name, since actool takes the icon's name from it.
    public static let plainFolder = "plain"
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
        /// Drawn in the light appearance's colours.
        public var items: [IconArt.Item]
        /// Whether the system's Liquid Glass material is on the layer.
        public var glass: Bool
        /// The layer's one colour in each appearance; empty for a layer of more than one colour.
        public var fills: [IconArt.Appearance: IconArt.Color]
    }

    /// The layers, front to back: `layer-1`, the shirt with the tie's notch (glass), then the
    /// background, the suit. The mark carries no shadow of its own: the system casts one under
    /// each group.
    public static func layers(concept: IconArt.Concept = IconArt.shipped) -> [Layer] {
        var drawn: [IconArt.Appearance: [IconArt.Item]] = [:]
        for appearance in IconArt.Appearance.allCases {
            drawn[appearance] = IconArt.items(.app(pixels: pixels), concept: concept, frame: .fullBleed, appearance: appearance)
        }
        let light = drawn[.light] ?? []
        func fills(_ layer: IconArt.Layer) -> [IconArt.Appearance: IconArt.Color] {
            var out: [IconArt.Appearance: IconArt.Color] = [:]
            for (appearance, items) in drawn {
                let colors = items.filter { $0.layer == layer }.flatMap { $0.paint.colors }
                // Only a layer of one flat colour can be given another one for an appearance.
                guard let first = colors.first, colors.allSatisfy({ $0 == first }) else { return [:] }
                out[appearance] = first
            }
            return out
        }
        let mark = light.filter { $0.layer == .foreground }.map { item -> IconArt.Item in
            var flat = item
            flat.shadow = 0
            return flat
        }
        return [
            Layer(name: "layer-1", file: "layer-1.png", items: mark, glass: true, fills: fills(.foreground)),
            Layer(name: "background", file: "background.png", items: light.filter { $0.layer == .background }, glass: false,
                  fills: fills(.background)),
        ]
    }

    /// A colour as icon.json writes one. [unverified] "srgb:" then red, green, blue and alpha
    /// from 0 to 1 with five decimals, as seen in documents Icon Composer saved.
    public static func colorString(_ color: IconArt.Color) -> String {
        let parts = [color.red, color.green, color.blue, color.alpha].map { String(format: "%.5f", $0) }
        return "srgb:" + parts.joined(separator: ",")
    }

    /// The text of icon.json, keys sorted so the same drawing gives the same bytes. With
    /// `appearances`, each layer also says its colour in the dark appearance; without, it is the
    /// plain document, which keeps to the keys of the 0.4.2 document.
    ///
    /// [unverified] The schema, from documents Icon Composer (Xcode 26) saved:
    /// - `fill`: what is behind every group; `{"solid": colour}`. The background layer covers it
    ///   completely; it is the suit's colour, so that nothing else shows if it is not drawn.
    /// - `groups`: front to back, each with its `layers` (front to back, each naming its picture
    ///   by `image-name` and choosing `glass`), its `shadow` (`kind` "neutral" or "none" with an
    ///   `opacity`) and its `translucency` (`enabled`, `value`). Glass on the shirt only, and no
    ///   translucency, so that the system's material does not wash the black suit grey.
    /// - `supported-platforms`: `{"squares": "shared"}`, the square icons of macOS and iOS.
    /// - Appearances, less certain still: a layer's `fill-specializations`, a list of
    ///   `{"value": {"solid": colour}}` (every appearance) and `{"appearance": "dark", "value":
    ///   {"solid": colour}}` (the dark one), filling the layer's picture with that colour. If
    ///   actool refuses them, packaging compiles the plain document instead.
    public static func manifest(concept: IconArt.Concept = IconArt.shipped, appearances: Bool = true) -> String {
        let all = layers(concept: concept)
        func group(_ layer: Layer, shadow: String, opacity: Double) -> [String: Any] {
            var entry: [String: Any] = ["image-name": layer.file, "name": layer.name, "glass": layer.glass]
            if appearances, let light = layer.fills[.light], let dark = layer.fills[.dark] {
                entry["fill-specializations"] = [
                    ["value": ["solid": colorString(light)]] as [String: Any],
                    ["appearance": "dark", "value": ["solid": colorString(dark)]] as [String: Any],
                ]
            }
            return [
                "layers": [entry],
                "shadow": ["kind": shadow, "opacity": opacity] as [String: Any],
                "translucency": ["enabled": false, "value": 0] as [String: Any],
            ]
        }
        let document: [String: Any] = [
            "fill": ["solid": colorString(fillColor(concept))],
            "groups": [group(all[0], shadow: "neutral", opacity: 0.5), group(all[1], shadow: "none", opacity: 0)],
            "supported-platforms": ["squares": "shared"],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}\n" }
        return text + "\n"
    }

    /// The colour behind the layers: the background's (the suit's, in the light appearance).
    static func fillColor(_ concept: IconArt.Concept) -> IconArt.Color {
        layers(concept: concept).last?.items.first?.paint.colors.first ?? IconArt.Color(0x000000)
    }
}

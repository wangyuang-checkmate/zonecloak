import AppKit
import CoreGraphics
import ImageIO
import ZCCore

/// Draws the shapes of `IconArt` with CoreGraphics: the app icon at every size of an icon set,
/// and the image in the menu bar. The shapes themselves, and their proportions, are in ZCCore.
enum Glyph {

    /// A square picture `pixels` wide, transparent where nothing is drawn.
    static func image(_ items: [IconArt.Item], pixels: Int) -> CGImage? {
        guard pixels > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let scale = CGFloat(pixels) / CGFloat(IconArt.canvas)
        // The shapes have y pointing down; CoreGraphics has it pointing up.
        context.translateBy(x: 0, y: CGFloat(pixels))
        context.scaleBy(x: scale, y: -scale)
        context.setShouldAntialias(true)
        for item in items { draw(item, in: context, space: space, scale: scale) }
        return context.makeImage()
    }

    private static func color(_ value: IconArt.Color) -> CGColor {
        CGColor(srgbRed: CGFloat(value.red), green: CGFloat(value.green), blue: CGFloat(value.blue), alpha: CGFloat(value.alpha))
    }

    private static func box(_ circle: IconArt.Circle) -> CGRect {
        CGRect(x: circle.center.x - circle.radius, y: circle.center.y - circle.radius, width: circle.radius * 2, height: circle.radius * 2)
    }

    private static func point(_ value: IconArt.Point) -> CGPoint {
        CGPoint(x: value.x, y: value.y)
    }

    /// The outline of an IconArt path (H and V already turned into lines).
    private static func path(_ value: IconArt.Path) -> CGMutablePath {
        let out = CGMutablePath()
        for segment in value.resolved {
            switch segment {
            case .move(let to): out.move(to: point(to))
            case .line(let to): out.addLine(to: point(to))
            case .cubic(let one, let two, let to): out.addCurve(to: point(to), control1: point(one), control2: point(two))
            case .quad(let control, let to): out.addQuadCurve(to: point(to), control: point(control))
            case .close: out.closeSubpath()
            case .horizontal, .vertical: break // not left by `resolved`
            }
        }
        return out
    }

    private static func gradient(_ stops: [IconArt.Stop], space: CGColorSpace) -> CGGradient? {
        let locations = stops.map { CGFloat($0.offset) }
        return CGGradient(colorsSpace: space, colors: stops.map { color($0.color) } as CFArray, locations: locations)
    }

    /// What a shape is to CoreGraphics: an outline, and the width of the line drawn along it
    /// (nil: the outline is filled).
    private static func outline(_ shape: IconArt.Shape) -> (path: CGMutablePath, line: CGFloat?, evenOdd: Bool) {
        switch shape {
        case .roundedRect(let x, let y, let width, let height, let radius):
            let out = CGMutablePath()
            out.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
                               cornerWidth: CGFloat(radius), cornerHeight: CGFloat(radius), transform: nil))
            return (out, nil, false)
        case .disc(let circle):
            let out = CGMutablePath()
            out.addEllipse(in: box(circle))
            return (out, nil, false)
        case .ring(let circle, let width):
            let out = CGMutablePath()
            out.addEllipse(in: box(circle))
            return (out, CGFloat(width), false)
        case .line(let from, let to, let width):
            let out = CGMutablePath()
            out.move(to: point(from))
            out.addLine(to: point(to))
            return (out, CGFloat(width), false)
        case .path(let value):
            return (path(value), nil, value.evenOdd)
        case .stroke(let value, let width):
            return (path(value), CGFloat(width), false)
        }
    }

    private static func draw(_ item: IconArt.Item, in context: CGContext, space: CGColorSpace, scale: CGFloat) {
        context.saveGState()
        defer { context.restoreGState() }
        for circle in item.clip {
            context.addEllipse(in: box(circle))
            context.clip()
        }
        if let clipPath = item.clipPath {
            context.addPath(path(clipPath))
            context.clip(using: clipPath.evenOdd ? .evenOdd : .winding)
        }
        if item.erases { context.setBlendMode(.clear) }
        // Below 1 the item is drawn in a layer of its own that is then laid down at that opacity,
        // as SVG's group opacity does: the shadow fill and the gradient do not add up.
        let layered = item.opacity < 1 && !item.erases
        if layered {
            context.setAlpha(CGFloat(max(item.opacity, 0)))
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        defer { if layered { context.endTransparencyLayer() } }

        let first: CGColor
        var shading: ((CGContext) -> Void)?
        let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        switch item.paint {
        case .solid(let value):
            first = color(value)
        case .vertical(let top, let bottom):
            first = color(top)
            if let gradient = gradient([IconArt.Stop(0, top), IconArt.Stop(1, bottom)], space: space) {
                shading = { $0.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: IconArt.canvas), options: extend) }
            }
        case .linear(let from, let to, let stops):
            first = color(stops.first?.color ?? IconArt.Color(0x000000))
            if let gradient = gradient(stops, space: space) {
                shading = { $0.drawLinearGradient(gradient, start: point(from), end: point(to), options: extend) }
            }
        case .radial(let center, let radius, let stops):
            first = color(stops.first?.color ?? IconArt.Color(0x000000))
            if let gradient = gradient(stops, space: space) {
                shading = {
                    $0.drawRadialGradient(gradient, startCenter: point(center), startRadius: 0,
                                          endCenter: point(center), endRadius: CGFloat(radius), options: extend)
                }
            }
        }
        context.setFillColor(first)
        context.setStrokeColor(first)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if item.shadow > 0 {
            // A shadow is measured in the pixels of the picture, whatever the scale of the drawing.
            context.setShadow(offset: CGSize(width: 0, height: -CGFloat(item.shadow) * 0.6 * scale), blur: CGFloat(item.shadow) * scale,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.3))
        }

        let shape = outline(item.shape)
        if let width = shape.line { context.setLineWidth(width) }
        if shading == nil || item.shadow > 0 {
            // A solid colour, or the shape and its shadow under a gradient.
            context.addPath(shape.path)
            if shape.line != nil {
                context.strokePath()
            } else {
                context.fillPath(using: shape.evenOdd ? .evenOdd : .winding)
            }
        }
        if let shading = shading {
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.addPath(shape.path)
            if shape.line != nil {
                // The area the line covers becomes the clip, so the gradient runs along the line.
                context.replacePathWithStrokedPath()
                context.clip()
            } else {
                context.clip(using: shape.evenOdd ? .evenOdd : .winding)
            }
            shading(context)
        }
    }

    /// The image of the menu-bar item: a template, so the system colours it for a light or a
    /// dark menu bar and dims it when the item is disabled. `state` (0.4.3) picks the variant:
    /// a small dot at the top right while something wants doing, a pause badge at the bottom
    /// right while the protected apps are stopped. "Connecting" is the plain glyph, dimmed by the
    /// item (`appearsDisabled`). The badges are drawn over whatever art the glyph has, so new art
    /// drops in without touching them.
    static func statusImage(points: Int = 18, state: MenuStatusState = .normal) -> NSImage {
        let image = NSImage(size: NSSize(width: points, height: points))
        for factor in [1, 2, 3] {
            let pixels = points * factor
            guard let base = Glyph.image(IconArt.items(.template), pixels: pixels),
                  let picture = badged(base, pixels: pixels, state: state) else { continue }
            let representation = NSBitmapImageRep(cgImage: picture)
            representation.size = NSSize(width: points, height: points)
            image.addRepresentation(representation)
        }
        image.isTemplate = true
        return image
    }

    /// The glyph with the state's badge: the badge's place is cut out of the glyph first (a ring
    /// of clear around it), then the badge is filled in.
    private static func badged(_ base: CGImage, pixels: Int, state: MenuStatusState) -> CGImage? {
        switch state {
        case .normal, .connecting: return base
        case .attention, .paused: break
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let side = CGFloat(pixels)
        let whole = CGRect(x: 0, y: 0, width: side, height: side)
        context.setShouldAntialias(true)
        context.draw(base, in: whole)
        let ink = CGColor(gray: 0, alpha: 1)
        // CoreGraphics has y pointing up: the top right is at the far x and the far y.
        let radius = side * (state == .attention ? 0.17 : 0.25)
        let gap = side * 0.07
        let center = state == .attention
            ? CGPoint(x: side - radius, y: side - radius)
            : CGPoint(x: side - radius, y: radius)
        func circle(_ r: CGFloat) -> CGRect {
            CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        }
        context.setBlendMode(.clear)
        context.fillEllipse(in: circle(radius + gap))
        context.setBlendMode(.normal)
        context.setFillColor(ink)
        context.fillEllipse(in: circle(radius))
        if state == .paused {
            // Two bars knocked out of the disc.
            let bar = CGSize(width: radius * 0.26, height: radius * 0.9)
            let apart = radius * 0.22
            context.setBlendMode(.clear)
            context.fill(CGRect(x: center.x - apart - bar.width, y: center.y - bar.height / 2, width: bar.width, height: bar.height))
            context.fill(CGRect(x: center.x + apart, y: center.y - bar.height / 2, width: bar.width, height: bar.height))
            context.setBlendMode(.normal)
        }
        return context.makeImage()
    }

    static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}

/// `zonecloak make-icon --out DIR [--concept NAME] [--frame plate|full-bleed]`: writes the app
/// icon as an icon set (DIR/ZoneCloak.iconset, for the system's iconutil), the Icon Composer
/// document of macOS 26 and later (DIR/ZoneCloak.icon, for actool: icon.json and one picture per
/// layer of the full-bleed frame) and, next to them, the menu-bar image as pictures to look at.
/// Used when the app is packaged (with `--out` only: the shipped icon), so that no picture has to
/// be kept in the repository; a logo concept can be drawn the same way, to look at it on a Mac.
enum MakeIcon {
    static func run(_ arguments: [String]) -> Never {
        guard let options = IconArt.MakeIconArguments(arguments) else {
            let concepts = IconArt.Concept.allCases.map(\.rawValue).joined(separator: "|")
            FileHandle.standardError.write(Data("usage: zonecloak make-icon --out DIR [--concept \(concepts)] [--frame plate|full-bleed]\n".utf8))
            exit(2)
        }
        let root = URL(fileURLWithPath: options.out, isDirectory: true)
        let set = root.appendingPathComponent("ZoneCloak.iconset", isDirectory: true)
        let preview = root.appendingPathComponent("preview", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: preview, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("cannot create \(root.path)\n".utf8))
            exit(1)
        }
        var failed = false
        for file in IconArt.iconsetFiles {
            let items = IconArt.items(.app(pixels: file.pixels), concept: options.concept, frame: options.frame)
            guard let picture = Glyph.image(items, pixels: file.pixels),
                  Glyph.writePNG(picture, to: set.appendingPathComponent(file.name)) else {
                FileHandle.standardError.write(Data("could not write \(file.name)\n".utf8))
                failed = true
                continue
            }
        }
        // The layered icon: always the full-bleed layers, whatever --frame says (that is the
        // icon set's frame); the system masks and lights them itself.
        let document = root.appendingPathComponent(IconComposer.documentName, isDirectory: true)
        let assets = document.appendingPathComponent(IconComposer.assetsFolder, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
            try Data(IconComposer.manifest(concept: options.concept).utf8).write(to: document.appendingPathComponent(IconComposer.manifestName))
        } catch {
            FileHandle.standardError.write(Data("could not write \(document.path)\n".utf8))
            failed = true
        }
        for layer in IconComposer.layers(concept: options.concept) {
            guard let picture = Glyph.image(layer.items, pixels: IconComposer.pixels),
                  Glyph.writePNG(picture, to: assets.appendingPathComponent(layer.file)) else {
                FileHandle.standardError.write(Data("could not write the layer \(layer.file)\n".utf8))
                failed = true
                continue
            }
        }
        for pixels in [18, 36, 144] {
            if let picture = Glyph.image(IconArt.items(.template, concept: options.concept), pixels: pixels) {
                _ = Glyph.writePNG(picture, to: preview.appendingPathComponent("status-\(pixels).png"))
            }
        }
        exit(failed ? 1 : 0)
    }
}

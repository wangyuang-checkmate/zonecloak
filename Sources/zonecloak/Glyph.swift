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

    private static func draw(_ item: IconArt.Item, in context: CGContext, space: CGColorSpace, scale: CGFloat) {
        context.saveGState()
        defer { context.restoreGState() }
        for circle in item.clip {
            context.addEllipse(in: box(circle))
            context.clip()
        }
        if item.erases { context.setBlendMode(.clear) }

        let first: CGColor
        var gradient: CGGradient?
        switch item.paint {
        case .solid(let value):
            first = color(value)
        case .vertical(let top, let bottom):
            first = color(top)
            let stops: [CGFloat] = [0, 1]
            gradient = CGGradient(colorsSpace: space, colors: [color(top), color(bottom)] as CFArray, locations: stops)
        }
        context.setFillColor(first)
        context.setStrokeColor(first)
        if item.shadow > 0 {
            // A shadow is measured in the pixels of the picture, whatever the scale of the drawing.
            context.setShadow(offset: CGSize(width: 0, height: -CGFloat(item.shadow) * 0.6 * scale), blur: CGFloat(item.shadow) * scale,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.3))
        }

        switch item.shape {
        case .roundedRect(let x, let y, let width, let height, let radius):
            let path = CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
                              cornerWidth: CGFloat(radius), cornerHeight: CGFloat(radius), transform: nil)
            context.addPath(path)
            context.fillPath()
            if let gradient = gradient {
                // The fill above gave the shape and its shadow; the gradient goes inside it.
                context.setShadow(offset: .zero, blur: 0, color: nil)
                context.addPath(path)
                context.clip()
                context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: IconArt.canvas),
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        case .disc(let circle):
            context.fillEllipse(in: box(circle))
        case .ring(let circle, let width):
            context.setLineWidth(CGFloat(width))
            context.strokeEllipse(in: box(circle))
        case .line(let from, let to, let width):
            context.setLineWidth(CGFloat(width))
            context.setLineCap(.round)
            context.move(to: CGPoint(x: from.x, y: from.y))
            context.addLine(to: CGPoint(x: to.x, y: to.y))
            context.strokePath()
        }
    }

    /// The image of the menu-bar item: a template, so the system colours it for a light or a
    /// dark menu bar and dims it when the item is disabled.
    static func statusImage(points: Int = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: points, height: points))
        for factor in [1, 2, 3] {
            guard let picture = Glyph.image(IconArt.items(.template), pixels: points * factor) else { continue }
            let representation = NSBitmapImageRep(cgImage: picture)
            representation.size = NSSize(width: points, height: points)
            image.addRepresentation(representation)
        }
        image.isTemplate = true
        return image
    }

    static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}

/// `zonecloak make-icon --out DIR`: writes the app icon as an icon set (DIR/ZoneCloak.iconset,
/// for the system's iconutil) and, next to it, the menu-bar image as pictures to look at.
/// Used when the app is packaged, so that no picture has to be kept in the repository.
enum MakeIcon {
    static func run(_ arguments: [String]) -> Never {
        guard let flag = arguments.firstIndex(of: "--out"), flag + 1 < arguments.count else {
            FileHandle.standardError.write(Data("usage: zonecloak make-icon --out DIR\n".utf8))
            exit(2)
        }
        let root = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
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
            guard let picture = Glyph.image(IconArt.items(.app(pixels: file.pixels)), pixels: file.pixels),
                  Glyph.writePNG(picture, to: set.appendingPathComponent(file.name)) else {
                FileHandle.standardError.write(Data("could not write \(file.name)\n".utf8))
                failed = true
                continue
            }
        }
        for pixels in [18, 36, 144] {
            if let picture = Glyph.image(IconArt.items(.template), pixels: pixels) {
                _ = Glyph.writePNG(picture, to: preview.appendingPathComponent("status-\(pixels).png"))
            }
        }
        exit(failed ? 1 : 0)
    }
}

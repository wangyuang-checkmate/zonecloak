import Foundation

/// The tool's icon as a list of shapes: a clock face of which the right part is under a cloak.
/// The app icon and the menu-bar image are both drawn from this list (by CoreGraphics on a Mac),
/// and the same list can be written out as SVG, so the drawing can be looked at, and checked,
/// without a Mac. Coordinates are in a square of `IconArt.canvas` units, y pointing down.
public enum IconArt {
    public static let canvas = 1024.0

    public struct Color: Equatable, Sendable {
        public var red: Double
        public var green: Double
        public var blue: Double
        public var alpha: Double

        public init(_ hex: UInt32, alpha: Double = 1) {
            red = Double((hex >> 16) & 0xff) / 255
            green = Double((hex >> 8) & 0xff) / 255
            blue = Double(hex & 0xff) / 255
            self.alpha = alpha
        }

        var css: String {
            func byte(_ value: Double) -> Int { Int((value * 255).rounded()) }
            return "rgba(\(byte(red)),\(byte(green)),\(byte(blue)),\(alpha))"
        }
    }

    public struct Point: Equatable, Sendable {
        public var x: Double
        public var y: Double

        public init(_ x: Double, _ y: Double) {
            self.x = x
            self.y = y
        }
    }

    public struct Circle: Equatable, Sendable {
        public var center: Point
        public var radius: Double

        public init(center: Point, radius: Double) {
            self.center = center
            self.radius = radius
        }
    }

    public enum Paint: Equatable, Sendable {
        case solid(Color)
        /// From the top of the canvas to its bottom.
        case vertical(top: Color, bottom: Color)
    }

    public enum Shape: Equatable, Sendable {
        case roundedRect(x: Double, y: Double, width: Double, height: Double, radius: Double)
        case disc(Circle)
        /// The outline of a circle; the line is centred on it.
        case ring(Circle, width: Double)
        /// A line with round ends.
        case line(from: Point, to: Point, width: Double)
    }

    public struct Item: Equatable, Sendable {
        public var shape: Shape
        public var paint: Paint
        /// Drawn only inside all of these circles.
        public var clip: [Circle]
        /// Takes away what is already there instead of painting over it.
        public var erases: Bool
        /// A soft shadow under the shape (radius of the blur; 0 for none).
        public var shadow: Double

        public init(_ shape: Shape, _ paint: Paint, clip: [Circle] = [], erases: Bool = false, shadow: Double = 0) {
            self.shape = shape
            self.paint = paint
            self.clip = clip
            self.erases = erases
            self.shadow = shadow
        }
    }

    public enum Variant: Equatable, Sendable {
        /// The app icon, for a picture `pixels` wide: small sizes get heavier lines and no shadow.
        case app(pixels: Int)
        /// The menu-bar image: one colour, the system tints it. Only its coverage matters.
        case template
    }

    static let indigo = Color(0x3A3FB8)
    static let teal = Color(0x12A594)
    static let night = Color(0x141A4A)
    static let white = Color(0xFFFFFF)

    public static func items(_ variant: Variant) -> [Item] {
        let centre = Point(canvas / 2, canvas / 2)
        switch variant {
        case .app(let pixels):
            // The plate leaves the margin the system's own icons leave around theirs.
            let plate = Shape.roundedRect(x: 100, y: 100, width: 824, height: 824, radius: 186)
            // The smaller the picture, the larger the face on its plate and the heavier its lines:
            // at sixteen pixels a hand has to be more than a pixel wide to be a hand.
            let radius: Double
            let weight: Double
            switch pixels {
            case ...16: (radius, weight) = (310, 2.6)
            case ...32: (radius, weight) = (300, 1.8)
            case ...64: (radius, weight) = (282, 1.25)
            default: (radius, weight) = (272, 1.0)
            }
            return face(dial: Circle(center: centre, radius: radius), weight: weight, light: white, dark: night, knockout: false,
                        under: [Item(plate, .vertical(top: indigo, bottom: teal), shadow: pixels <= 32 ? 0 : 18)])
        case .template:
            // Nothing around it: the menu bar is the plate.
            let dial = Circle(center: centre, radius: 400)
            return face(dial: dial, weight: 2.1, light: nil, dark: night, knockout: true, under: [])
        }
    }

    /// The face itself. With a light colour the dial is filled and the cloak lies on it; without
    /// one (the menu-bar image) only the outline, the cloak and the hands are there, and the hand
    /// under the cloak is cut out of it.
    private static func face(dial: Circle, weight: Double, light: Color?, dark: Color, knockout: Bool, under: [Item]) -> [Item] {
        let r = dial.radius
        let c = dial.center
        let line = 0.105 * r * weight
        // The cloak: a second circle from the right, so that its edge is a curve just right of the centre.
        let cloak = Circle(center: Point(c.x + 1.32 * r, c.y), radius: 1.22 * r)
        // Ten past ten. Angles are measured clockwise from twelve.
        func tip(_ degrees: Double, _ length: Double) -> Point {
            let radians = degrees * Double.pi / 180
            return Point(c.x + sin(radians) * length * r, c.y - cos(radians) * length * r)
        }
        let hour = Shape.line(from: c, to: tip(305, 0.50), width: line)
        let minute = Shape.line(from: c, to: tip(60, 0.72), width: line)

        var items = under
        if let light = light {
            items.append(Item(.disc(dial), .solid(light)))
            items.append(Item(hour, .solid(dark)))
            items.append(Item(minute, .solid(dark)))
            items.append(Item(.disc(Circle(center: c, radius: line * 0.85)), .solid(dark)))
            items.append(Item(.disc(cloak), .solid(dark), clip: [dial]))
            // What is under the cloak shows through in the light colour.
            items.append(Item(minute, .solid(light), clip: [dial, cloak]))
            items.append(Item(.ring(Circle(center: c, radius: r - line / 2), width: line), .solid(light)))
        } else {
            items.append(Item(.disc(cloak), .solid(dark), clip: [dial]))
            items.append(Item(hour, .solid(dark)))
            items.append(Item(.disc(Circle(center: c, radius: line * 0.8)), .solid(dark)))
            items.append(Item(.ring(Circle(center: c, radius: r - line / 2), width: line), .solid(dark)))
            if knockout {
                items.append(Item(.line(from: tip(60, 0.22), to: tip(60, 0.66), width: line * 0.9), .solid(dark),
                                  clip: [dial, cloak], erases: true))
            }
        }
        return items
    }

    /// The sizes an icon set has: the file name and the width in pixels.
    public static let iconsetFiles: [(name: String, pixels: Int)] = [
        ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32), ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256), ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
    ]

    // MARK: SVG

    /// The same drawing as an SVG document `size` units wide.
    public static func svg(_ items: [Item], size: Int) -> String {
        var defs: [String] = []
        var body: [String] = []
        var erasers: [String] = []
        var counter = 0
        func name(_ prefix: String) -> String {
            counter += 1
            return "\(prefix)\(counter)"
        }
        func number(_ value: Double) -> String {
            let rounded = (value * 100).rounded() / 100
            return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
        }
        func element(_ shape: Shape, fill: String) -> String {
            switch shape {
            case .roundedRect(let x, let y, let width, let height, let radius):
                return "<rect x=\"\(number(x))\" y=\"\(number(y))\" width=\"\(number(width))\" height=\"\(number(height))\" rx=\"\(number(radius))\" fill=\"\(fill)\"/>"
            case .disc(let circle):
                return "<circle cx=\"\(number(circle.center.x))\" cy=\"\(number(circle.center.y))\" r=\"\(number(circle.radius))\" fill=\"\(fill)\"/>"
            case .ring(let circle, let width):
                return "<circle cx=\"\(number(circle.center.x))\" cy=\"\(number(circle.center.y))\" r=\"\(number(circle.radius))\" fill=\"none\" stroke=\"\(fill)\" stroke-width=\"\(number(width))\"/>"
            case .line(let from, let to, let width):
                return "<line x1=\"\(number(from.x))\" y1=\"\(number(from.y))\" x2=\"\(number(to.x))\" y2=\"\(number(to.y))\" stroke=\"\(fill)\" stroke-width=\"\(number(width))\" stroke-linecap=\"round\"/>"
            }
        }
        func clipped(_ inner: String, _ circles: [Circle]) -> String {
            var out = inner
            for circle in circles {
                let id = name("c")
                defs.append("<clipPath id=\"\(id)\"><circle cx=\"\(number(circle.center.x))\" cy=\"\(number(circle.center.y))\" r=\"\(number(circle.radius))\"/></clipPath>")
                out = "<g clip-path=\"url(#\(id))\">\(out)</g>"
            }
            return out
        }
        for item in items {
            if item.erases {
                erasers.append(clipped(element(item.shape, fill: "black"), item.clip))
                continue
            }
            let fill: String
            switch item.paint {
            case .solid(let color):
                fill = color.css
            case .vertical(let top, let bottom):
                let id = name("g")
                defs.append("<linearGradient id=\"\(id)\" gradientUnits=\"userSpaceOnUse\" x1=\"0\" y1=\"0\" x2=\"0\" y2=\"\(number(canvas))\">"
                    + "<stop offset=\"0\" stop-color=\"\(top.css)\"/><stop offset=\"1\" stop-color=\"\(bottom.css)\"/></linearGradient>")
                fill = "url(#\(id))"
            }
            var drawn = clipped(element(item.shape, fill: fill), item.clip)
            if item.shadow > 0 {
                let id = name("s")
                defs.append("<filter id=\"\(id)\" x=\"-20%\" y=\"-20%\" width=\"140%\" height=\"140%\">"
                    + "<feDropShadow dx=\"0\" dy=\"\(number(item.shadow * 0.6))\" stdDeviation=\"\(number(item.shadow / 2))\" flood-color=\"black\" flood-opacity=\"0.3\"/></filter>")
                drawn = "<g filter=\"url(#\(id))\">\(drawn)</g>"
            }
            body.append(drawn)
        }
        var content = body.joined(separator: "\n")
        if !erasers.isEmpty {
            defs.append("<mask id=\"erase\" maskUnits=\"userSpaceOnUse\" x=\"0\" y=\"0\" width=\"\(number(canvas))\" height=\"\(number(canvas))\">"
                + "<rect width=\"\(number(canvas))\" height=\"\(number(canvas))\" fill=\"white\"/>" + erasers.joined() + "</mask>")
            content = "<g mask=\"url(#erase)\">\n\(content)\n</g>"
        }
        return """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(size)" height="\(size)" viewBox="0 0 \(number(canvas)) \(number(canvas))">
        <defs>
        \(defs.joined(separator: "\n"))
        </defs>
        \(content)
        </svg>

        """
    }
}

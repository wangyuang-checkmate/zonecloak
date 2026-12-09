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

    /// One colour of a gradient, at `offset` (0 at its start, 1 at its end).
    public struct Stop: Equatable, Sendable {
        public var offset: Double
        public var color: Color

        public init(_ offset: Double, _ color: Color) {
            self.offset = offset
            self.color = color
        }
    }

    public enum Paint: Equatable, Sendable {
        case solid(Color)
        /// From the top of the canvas to its bottom.
        case vertical(top: Color, bottom: Color)
        /// Along the line from `from` to `to`, constant across it, and the end colours beyond it.
        case linear(from: Point, to: Point, stops: [Stop])
        /// Around `center`, the last colour beyond `radius`.
        case radial(center: Point, radius: Double, stops: [Stop])

        /// A linear gradient across the whole canvas, at an angle as CSS measures it: clockwise
        /// from pointing up, so 180 runs from the top down and 90 from left to right. As in CSS,
        /// the line is long enough for the two corners it points between to get the end colours.
        public static func linear(angle degrees: Double, stops: [Stop]) -> Paint {
            let radians = degrees * Double.pi / 180
            let dx = sin(radians), dy = -cos(radians)
            let half = (abs(dx) * canvas + abs(dy) * canvas) / 2
            let c = canvas / 2
            return .linear(from: Point(c - dx * half, c - dy * half), to: Point(c + dx * half, c + dy * half), stops: stops)
        }

        /// The colours of the paint, in order.
        public var colors: [Color] {
            switch self {
            case .solid(let color): return [color]
            case .vertical(let top, let bottom): return [top, bottom]
            case .linear(_, _, let stops), .radial(_, _, let stops): return stops.map(\.color)
            }
        }
    }

    /// Part of a path, in absolute coordinates, as in SVG's path data.
    public enum Segment: Equatable, Sendable {
        case move(Point)
        case line(Point)
        /// A line to this x, at the same y.
        case horizontal(Double)
        /// A line to this y, at the same x.
        case vertical(Double)
        /// A cubic Bezier curve: two control points, then where it ends.
        case cubic(Point, Point, Point)
        /// A quadratic Bezier curve: the control point, then where it ends.
        case quad(Point, Point)
        case close
    }

    /// An outline made of lines and Bezier curves: the subset M L H V C Q Z of SVG path data,
    /// absolute coordinates only.
    public struct Path: Equatable, Sendable {
        public var segments: [Segment]
        /// Fill rule: with even-odd a shape inside another one is a hole in it.
        public var evenOdd: Bool

        public init(_ segments: [Segment], evenOdd: Bool = false) {
            self.segments = segments
            self.evenOdd = evenOdd
        }

        /// Reads path data; nil for anything outside the subset (relative commands, arcs, a
        /// path that does not start with a move, a missing number).
        public init?(svg text: String, evenOdd: Bool = false) {
            var tokens: [String] = []
            var current = ""
            func flush() {
                if !current.isEmpty { tokens.append(current) }
                current = ""
            }
            for character in text {
                if character.isLetter && character != "e" && character != "E" {
                    flush()
                    tokens.append(String(character))
                } else if character == "," || character.isWhitespace {
                    flush()
                } else if character == "-" && !current.isEmpty && !current.hasSuffix("e") && !current.hasSuffix("E") {
                    flush()
                    current = "-"
                } else {
                    current.append(character)
                }
            }
            flush()
            var segments: [Segment] = []
            var index = 0
            var command: Character?
            func numbers(_ count: Int) -> [Double]? {
                guard index + count <= tokens.count else { return nil }
                var values: [Double] = []
                for token in tokens[index..<(index + count)] {
                    guard let value = Double(token), value.isFinite else { return nil }
                    values.append(value)
                }
                index += count
                return values
            }
            while index < tokens.count {
                let token = tokens[index]
                if token.count == 1, let letter = token.first, letter.isLetter {
                    guard "MLHVCQZ".contains(letter) else { return nil }
                    index += 1
                    if letter == "Z" {
                        guard !segments.isEmpty else { return nil }
                        segments.append(.close)
                        command = nil
                        continue
                    }
                    command = letter
                }
                guard let verb = command else { return nil }
                if segments.isEmpty && verb != "M" { return nil }
                switch verb {
                case "M":
                    guard let v = numbers(2) else { return nil }
                    segments.append(.move(Point(v[0], v[1])))
                    // Further pairs after a move are lines, as in SVG.
                    command = "L"
                case "L":
                    guard let v = numbers(2) else { return nil }
                    segments.append(.line(Point(v[0], v[1])))
                case "H":
                    guard let v = numbers(1) else { return nil }
                    segments.append(.horizontal(v[0]))
                case "V":
                    guard let v = numbers(1) else { return nil }
                    segments.append(.vertical(v[0]))
                case "C":
                    guard let v = numbers(6) else { return nil }
                    segments.append(.cubic(Point(v[0], v[1]), Point(v[2], v[3]), Point(v[4], v[5])))
                case "Q":
                    guard let v = numbers(4) else { return nil }
                    segments.append(.quad(Point(v[0], v[1]), Point(v[2], v[3])))
                default:
                    return nil
                }
            }
            guard !segments.isEmpty else { return nil }
            self.init(segments, evenOdd: evenOdd)
        }

        /// The path data, in the subset `init(svg:)` reads.
        public var svg: String {
            segments.map { segment -> String in
                switch segment {
                case .move(let p): return "M\(number(p.x)) \(number(p.y))"
                case .line(let p): return "L\(number(p.x)) \(number(p.y))"
                case .horizontal(let x): return "H\(number(x))"
                case .vertical(let y): return "V\(number(y))"
                case .cubic(let a, let b, let p):
                    return "C\(number(a.x)) \(number(a.y)) \(number(b.x)) \(number(b.y)) \(number(p.x)) \(number(p.y))"
                case .quad(let a, let p): return "Q\(number(a.x)) \(number(a.y)) \(number(p.x)) \(number(p.y))"
                case .close: return "Z"
                }
            }.joined(separator: " ")
        }

        /// The segments with H and V written as lines to the point they reach, so that every
        /// segment but a close carries its own end point.
        public var resolved: [Segment] {
            var out: [Segment] = []
            var at = Point(0, 0)
            var start = Point(0, 0)
            for segment in segments {
                switch segment {
                case .move(let p): at = p; start = p; out.append(segment)
                case .line(let p): at = p; out.append(segment)
                case .horizontal(let x): at = Point(x, at.y); out.append(.line(at))
                case .vertical(let y): at = Point(at.x, y); out.append(.line(at))
                case .cubic(_, _, let p), .quad(_, let p): at = p; out.append(segment)
                case .close: at = start; out.append(segment)
                }
            }
            return out
        }

        /// The box around every point and control point: a curve never leaves it.
        public var bounds: (minX: Double, minY: Double, maxX: Double, maxY: Double) {
            var points: [Point] = []
            for segment in resolved {
                switch segment {
                case .move(let p), .line(let p): points.append(p)
                case .cubic(let a, let b, let p): points += [a, b, p]
                case .quad(let a, let p): points += [a, p]
                case .horizontal, .vertical, .close: break
                }
            }
            guard let first = points.first else { return (0, 0, 0, 0) }
            return points.reduce((first.x, first.y, first.x, first.y)) {
                (min($0.0, $1.x), min($0.1, $1.y), max($0.2, $1.x), max($0.3, $1.y))
            }
        }

        /// Points along the outline: the end of every segment and, on curves, `perCurve` points.
        public func sampled(perCurve: Int) -> [Point] {
            var out: [Point] = []
            var at = Point(0, 0)
            var start = Point(0, 0)
            let steps = max(perCurve, 1)
            for segment in resolved {
                switch segment {
                case .move(let p): at = p; start = p; out.append(p)
                case .line(let p): at = p; out.append(p)
                case .cubic(let a, let b, let p):
                    for i in 1...steps {
                        let t = Double(i) / Double(steps), u = 1 - t
                        out.append(Point(u * u * u * at.x + 3 * u * u * t * a.x + 3 * u * t * t * b.x + t * t * t * p.x,
                                         u * u * u * at.y + 3 * u * u * t * a.y + 3 * u * t * t * b.y + t * t * t * p.y))
                    }
                    at = p
                case .quad(let a, let p):
                    for i in 1...steps {
                        let t = Double(i) / Double(steps), u = 1 - t
                        out.append(Point(u * u * at.x + 2 * u * t * a.x + t * t * p.x, u * u * at.y + 2 * u * t * a.y + t * t * p.y))
                    }
                    at = p
                case .close: at = start; out.append(start)
                case .horizontal, .vertical: break
                }
            }
            return out
        }

        /// The same path with every point moved by `transform`.
        public func mapped(_ transform: (Point) -> Point) -> Path {
            Path(resolved.map { segment -> Segment in
                switch segment {
                case .move(let p): return .move(transform(p))
                case .line(let p): return .line(transform(p))
                case .cubic(let a, let b, let p): return .cubic(transform(a), transform(b), transform(p))
                case .quad(let a, let p): return .quad(transform(a), transform(p))
                case .horizontal, .vertical, .close: return segment
                }
            }, evenOdd: evenOdd)
        }

        /// Two outlines as one path (filled together, or a hole with even-odd).
        public static func + (left: Path, right: Path) -> Path {
            Path(left.segments + right.segments, evenOdd: left.evenOdd || right.evenOdd)
        }

        /// An ellipse as four cubic quarters, starting at its rightmost point and going clockwise
        /// on the screen (y down). The constant keeps the curve within 0.03 % of the true ellipse.
        public static func ellipse(center c: Point, rx: Double, ry: Double) -> Path {
            let k = 0.5522847498
            return Path([
                .move(Point(c.x + rx, c.y)),
                .cubic(Point(c.x + rx, c.y + k * ry), Point(c.x + k * rx, c.y + ry), Point(c.x, c.y + ry)),
                .cubic(Point(c.x - k * rx, c.y + ry), Point(c.x - rx, c.y + k * ry), Point(c.x - rx, c.y)),
                .cubic(Point(c.x - rx, c.y - k * ry), Point(c.x - k * rx, c.y - ry), Point(c.x, c.y - ry)),
                .cubic(Point(c.x + k * rx, c.y - ry), Point(c.x + rx, c.y - k * ry), Point(c.x + rx, c.y)),
                .close,
            ])
        }

        public static func circle(_ circle: Circle) -> Path {
            ellipse(center: circle.center, rx: circle.radius, ry: circle.radius)
        }

        /// A square with continuous ("squircle") corners, the shape of a macOS app icon's plate.
        /// Each corner bends from 1.528 radii before it, with no jump in curvature where the
        /// straight side meets the curve, and is a little fuller than a circular corner at its
        /// diagonal. Two cubic curves per corner, mirror images of each other: the first one's
        /// control points lie on the side (so its curvature starts at 0) and it ends at 45 degrees.
        /// `radius` is that of the circular corner it stands in for (22.5 % of the side by default).
        public static func squircle(x: Double, y: Double, size: Double, radius: Double? = nil) -> Path {
            let r = radius ?? 0.225 * size
            let a = min(1.528 * r, size / 2), b = min(1.0885 * r, a), m = 0.31 * r
            let left = x, top = y, right = x + size, bottom = y + size
            return Path([
                .move(Point(left + a, top)),
                .line(Point(right - a, top)),
                .cubic(Point(right - b, top), Point(right - 2 * m, top), Point(right - m, top + m)),
                .cubic(Point(right, top + 2 * m), Point(right, top + b), Point(right, top + a)),
                .line(Point(right, bottom - a)),
                .cubic(Point(right, bottom - b), Point(right, bottom - 2 * m), Point(right - m, bottom - m)),
                .cubic(Point(right - 2 * m, bottom), Point(right - b, bottom), Point(right - a, bottom)),
                .line(Point(left + a, bottom)),
                .cubic(Point(left + b, bottom), Point(left + 2 * m, bottom), Point(left + m, bottom - m)),
                .cubic(Point(left, bottom - 2 * m), Point(left, bottom - b), Point(left, bottom - a)),
                .line(Point(left, top + a)),
                .cubic(Point(left, top + b), Point(left, top + 2 * m), Point(left + m, top + m)),
                .cubic(Point(left + 2 * m, top), Point(left + b, top), Point(left + a, top)),
                .close,
            ])
        }
    }

    public enum Shape: Equatable, Sendable {
        case roundedRect(x: Double, y: Double, width: Double, height: Double, radius: Double)
        case disc(Circle)
        /// The outline of a circle; the line is centred on it.
        case ring(Circle, width: Double)
        /// A line with round ends.
        case line(from: Point, to: Point, width: Double)
        /// A filled outline.
        case path(Path)
        /// The outline of a path, with round ends and joins; the line is centred on it.
        case stroke(Path, width: Double)
    }

    /// Which layer of an icon an item belongs to: the background fills the tile, the foreground
    /// is the mark on it. The layered icons of macOS 26 keep the two apart.
    public enum Layer: String, Equatable, Sendable {
        case background
        case foreground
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
        /// How much of the item shows, from 0 to 1.
        public var opacity: Double
        public var layer: Layer
        /// Drawn only inside this outline too.
        public var clipPath: Path?

        public init(_ shape: Shape, _ paint: Paint, clip: [Circle] = [], erases: Bool = false, shadow: Double = 0,
                    opacity: Double = 1, layer: Layer = .foreground, clipPath: Path? = nil) {
            self.shape = shape
            self.paint = paint
            self.clip = clip
            self.erases = erases
            self.shadow = shadow
            self.opacity = opacity
            self.layer = layer
            self.clipPath = clipPath
        }

        /// The item made `factor` times as large around `center`: its shape, line widths,
        /// clips, gradient and shadow alike.
        public func scaled(_ factor: Double, around center: Point = Point(canvas / 2, canvas / 2)) -> Item {
            func p(_ point: Point) -> Point { Point(center.x + (point.x - center.x) * factor, center.y + (point.y - center.y) * factor) }
            func c(_ circle: Circle) -> Circle { Circle(center: p(circle.center), radius: circle.radius * factor) }
            var out = self
            switch shape {
            case .roundedRect(let x, let y, let width, let height, let radius):
                let corner = p(Point(x, y))
                out.shape = .roundedRect(x: corner.x, y: corner.y, width: width * factor, height: height * factor, radius: radius * factor)
            case .disc(let circle): out.shape = .disc(c(circle))
            case .ring(let circle, let width): out.shape = .ring(c(circle), width: width * factor)
            case .line(let from, let to, let width): out.shape = .line(from: p(from), to: p(to), width: width * factor)
            case .path(let path): out.shape = .path(path.mapped(p))
            case .stroke(let path, let width): out.shape = .stroke(path.mapped(p), width: width * factor)
            }
            switch paint {
            case .solid: break
            case .vertical(let top, let bottom):
                // Still from the top of the (scaled) canvas to its bottom.
                out.paint = .linear(from: p(Point(canvas / 2, 0)), to: p(Point(canvas / 2, canvas)), stops: [Stop(0, top), Stop(1, bottom)])
            case .linear(let from, let to, let stops): out.paint = .linear(from: p(from), to: p(to), stops: stops)
            case .radial(let middle, let radius, let stops): out.paint = .radial(center: p(middle), radius: radius * factor, stops: stops)
            }
            out.clip = clip.map(c)
            out.clipPath = clipPath?.mapped(p)
            out.shadow = shadow * factor
            return out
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

    /// The icon of 0.4.1 and earlier (`Concept.classic`), on its plate.
    static func classic(_ variant: Variant) -> [Item] {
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
                        under: [Item(plate, .vertical(top: indigo, bottom: teal), shadow: pixels <= 32 ? 0 : 18, layer: .background)])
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

    /// A coordinate as SVG gets it: two decimals at most, no ".0".
    static func number(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    /// The same drawing as an SVG document `size` units wide. Each run of items of one layer is
    /// a group with a `data-layer` attribute, so the layers can be told apart in the file.
    public static func svg(_ items: [Item], size: Int) -> String {
        var defs: [String] = []
        var body: [String] = []
        var erasers: [String] = []
        var counter = 0
        func name(_ prefix: String) -> String {
            counter += 1
            return "\(prefix)\(counter)"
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
            case .path(let path):
                return "<path d=\"\(path.svg)\" fill=\"\(fill)\"\(path.evenOdd ? " fill-rule=\"evenodd\"" : "")/>"
            case .stroke(let path, let width):
                return "<path d=\"\(path.svg)\" fill=\"none\" stroke=\"\(fill)\" stroke-width=\"\(number(width))\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>"
            }
        }
        func clipped(_ inner: String, _ circles: [Circle], _ path: Path?) -> String {
            var out = inner
            for circle in circles {
                let id = name("c")
                defs.append("<clipPath id=\"\(id)\"><circle cx=\"\(number(circle.center.x))\" cy=\"\(number(circle.center.y))\" r=\"\(number(circle.radius))\"/></clipPath>")
                out = "<g clip-path=\"url(#\(id))\">\(out)</g>"
            }
            if let path = path {
                let id = name("c")
                defs.append("<clipPath id=\"\(id)\"><path d=\"\(path.svg)\"\(path.evenOdd ? " clip-rule=\"evenodd\"" : "")/></clipPath>")
                out = "<g clip-path=\"url(#\(id))\">\(out)</g>"
            }
            return out
        }
        func stops(_ list: [Stop]) -> String {
            list.map { "<stop offset=\"\(number($0.offset))\" stop-color=\"\($0.color.css)\"/>" }.joined()
        }
        var layer: Layer?
        for item in items {
            if item.erases {
                erasers.append(clipped(element(item.shape, fill: "black"), item.clip, item.clipPath))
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
            case .linear(let from, let to, let list):
                let id = name("g")
                defs.append("<linearGradient id=\"\(id)\" gradientUnits=\"userSpaceOnUse\" x1=\"\(number(from.x))\" y1=\"\(number(from.y))\" "
                    + "x2=\"\(number(to.x))\" y2=\"\(number(to.y))\">\(stops(list))</linearGradient>")
                fill = "url(#\(id))"
            case .radial(let center, let radius, let list):
                let id = name("g")
                defs.append("<radialGradient id=\"\(id)\" gradientUnits=\"userSpaceOnUse\" cx=\"\(number(center.x))\" cy=\"\(number(center.y))\" "
                    + "r=\"\(number(radius))\">\(stops(list))</radialGradient>")
                fill = "url(#\(id))"
            }
            var drawn = clipped(element(item.shape, fill: fill), item.clip, item.clipPath)
            if item.shadow > 0 {
                let id = name("s")
                defs.append("<filter id=\"\(id)\" x=\"-20%\" y=\"-20%\" width=\"140%\" height=\"140%\">"
                    + "<feDropShadow dx=\"0\" dy=\"\(number(item.shadow * 0.6))\" stdDeviation=\"\(number(item.shadow / 2))\" flood-color=\"black\" flood-opacity=\"0.3\"/></filter>")
                drawn = "<g filter=\"url(#\(id))\">\(drawn)</g>"
            }
            if item.opacity != 1 {
                drawn = "<g opacity=\"\(number(item.opacity))\">\(drawn)</g>"
            }
            if item.layer != layer {
                if layer != nil { body.append("</g>") }
                body.append("<g data-layer=\"\(item.layer.rawValue)\">")
                layer = item.layer
            }
            body.append(drawn)
        }
        if layer != nil { body.append("</g>") }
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

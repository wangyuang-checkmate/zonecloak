import Foundation

/// The app's logo, drawn from `IconArt`'s shapes: the app icon at every size of an icon set,
/// drawn full bleed for the layered icons of macOS 26 and later (the background fills the canvas,
/// the system rounds it) or on a plate for macOS 15, and a one-colour template for the menu bar,
/// in each of its states. Which concept ships is `IconArt.shipped`.
extension IconArt {

    public enum Concept: String, CaseIterable, Sendable {
        /// 0.4.3: the whole tile is an agent's black suit; a white shirt V opens from the top edge
        /// and a skinny black tie hangs in it. Two flat shapes, no accent, no time element.
        case tie
    }

    public enum Frame: String, CaseIterable, Sendable {
        /// On the squircle plate of macOS 11–15 icons, with its shadow, transparent around it.
        case plate
        /// The whole canvas, for the system to mask (macOS 26 and later).
        case fullBleed = "full-bleed"
    }

    /// The system appearance an icon is drawn for. The menu-bar template has none: the system
    /// tints it.
    public enum Appearance: String, CaseIterable, Sendable {
        case light
        case dark
    }

    /// What the menu-bar item says with its picture alone.
    public enum GlyphState: String, CaseIterable, Sendable {
        /// Protection runs: the drawing.
        case normal
        /// Something wants doing: the drawing with a dot biting its bottom-right corner.
        case attention
        /// Protection is paused: the tie is gone and a pause sign stands in the shirt's V. A
        /// change of shape, not of alpha: macOS dims every status item on an inactive display's
        /// menu bar, where a dimmed state would look like the normal one.
        case paused
        /// On its way: the normal drawing, which the menu-bar button shows disabled
        /// (`appearsDisabled`); no art of its own.
        case connecting

        /// Whether the menu-bar button shows the picture disabled (`appearsDisabled`).
        public var drawnDisabled: Bool { self == .connecting }
    }

    /// The concept the app draws: the app icon on its plate, the menu-bar template and, for
    /// macOS 26 and later, the layers of the Icon Composer document. Changing it is the user's
    /// choice (0.4.3: the tie).
    public static let shipped = Concept.tie

    /// The plate of a macOS 11–15 icon: a continuous-corner square of 824 inset by 100.
    public static let plateOutline = Path.squircle(x: 100, y: 100, size: 824)

    /// The plate's drop shadow (as `Item.shadow` measures it), above 64 pixels only.
    static let plateShadow = 20.0

    /// The shipped icon.
    public static func items(_ variant: Variant) -> [Item] {
        items(variant, concept: shipped, frame: .plate)
    }

    public static func items(_ variant: Variant, concept: Concept, frame: Frame = .plate, appearance: Appearance = .light) -> [Item] {
        guard case .app(let pixels) = variant else { return template(.normal, concept: concept) }
        switch concept {
        case .tie: return Tie.app(pixels: pixels, frame: frame, appearance: appearance)
        }
    }

    /// The menu-bar template of a state: one colour, the system tints it.
    public static func template(_ state: GlyphState, concept: Concept = shipped) -> [Item] {
        switch concept {
        case .tie: return Tie.template(state)
        }
    }

    /// The arguments of `zonecloak make-icon`: `--out DIR`, and optionally `--concept NAME` and
    /// `--frame plate|full-bleed` (the shipped icon on its plate when left out). Nil for anything else.
    public struct MakeIconArguments: Equatable, Sendable {
        public var out: String
        public var concept: Concept
        public var frame: Frame

        public init(out: String, concept: Concept, frame: Frame) {
            self.out = out
            self.concept = concept
            self.frame = frame
        }

        public init?(_ arguments: [String]) {
            var out: String?
            var concept = IconArt.shipped
            var frame = Frame.plate
            var seen: Set<String> = []
            var rest = arguments.first == "make-icon" ? Array(arguments.dropFirst()) : arguments
            while !rest.isEmpty {
                let flag = rest.removeFirst()
                guard !rest.isEmpty, seen.insert(flag).inserted else { return nil }
                let value = rest.removeFirst()
                switch flag {
                case "--out": out = value
                case "--concept":
                    guard let chosen = Concept(rawValue: value) else { return nil }
                    concept = chosen
                case "--frame":
                    guard let chosen = Frame(rawValue: value) else { return nil }
                    frame = chosen
                default: return nil
                }
            }
            guard let directory = out, !directory.isEmpty else { return nil }
            self.init(out: directory, concept: concept, frame: frame)
        }
    }

    static let tile = Shape.roundedRect(x: 0, y: 0, width: canvas, height: canvas, radius: 0)

    /// A closed outline through `points`, each given on a grid `grid` units wide and drawn on the
    /// canvas (so a grid of 16 gives the pixels of a 16-pixel picture).
    static func polygon(_ points: [(Double, Double)], grid: Double) -> Path {
        let unit = canvas / grid
        let scaled = points.map { Point($0.0 * unit, $0.1 * unit) }
        guard let first = scaled.first else { return Path([]) }
        return Path([.move(first)] + scaled.dropFirst().map { .line($0) } + [.close])
    }

    // MARK: The tie

    /// The tie (logo S1, round 3b): the suit is the tile, the shirt is a V bleeding off the top
    /// edge, and the tie is a notch in the V that shows the suit through. No accent, gradient,
    /// sheen, bevel or shadow on the mark; the plate of the macOS 15 icon keeps its drop shadow.
    enum Tie {
        /// The suit (the tile and the tie) and the shirt, in the light appearance.
        static let suit = Color(0x0B0B0D)
        static let shirt = Color(0xF4F5F7)
        /// The same in the dark appearance.
        static let suitDark = Color(0x000000)
        static let shirtDark = Color(0xDADCE0)

        static func colors(_ appearance: Appearance) -> (suit: Color, shirt: Color) {
            appearance == .light ? (suit, shirt) : (suitDark, shirtDark)
        }

        /// The shirt with the tie's notch, on a grid `grid` units wide: the V's apex on the middle
        /// line, its top corners at y 0, and the tie as a five-point kite hanging from y 0 (its
        /// top, its widest line, its tip).
        struct Geometry {
            var grid: Double
            var apex: Double
            var v: (left: Double, right: Double)
            var tieTop: (left: Double, right: Double)
            var wide: (y: Double, left: Double, right: Double)
            var tip: Double

            var points: [(Double, Double)] {
                let middle = grid / 2
                return [(middle, apex), (v.right, 0), (tieTop.right, 0), (wide.right, wide.y), (middle, tip),
                        (wide.left, wide.y), (tieTop.left, 0), (v.left, 0)]
            }

            var path: Path { polygon(points, grid: grid) }
        }

        /// The master, 1024 units: "M512 792 L816 0 L540 0 L580 468 L512 568 L444 468 L484 0 L208 0Z".
        static let master = Geometry(grid: 1024, apex: 792, v: (208, 816), tieTop: (484, 540), wide: (468, 444, 580), tip: 568)
        /// Hand-snapped masters, every point on a pixel corner, the tie still flaring.
        static let thirtyTwo = Geometry(grid: 32, apex: 25, v: (6, 26), tieTop: (15, 17), wide: (15, 14, 18), tip: 18)
        static let sixteen = Geometry(grid: 16, apex: 13, v: (2, 14), tieTop: (7, 9), wide: (6, 6, 10), tip: 8)

        static func geometry(pixels: Int) -> Geometry {
            switch pixels {
            case ...16: return sixteen
            case ...32: return thirtyTwo
            default: return master
            }
        }

        /// The tile of the small sizes drawn for a plate: the squircle over the whole canvas, so
        /// that the snapped points stay on the picture's pixels. Up to 64 pixels, so that a point
        /// size is drawn alike at 1x and 2x: the 32-pixel picture is both 16 points at 2x and 32
        /// points at 1x, and 32 points at 2x (64 pixels, the master) has to match it.
        static let smallTile = Path.squircle(x: 0, y: 0, size: canvas)

        static func app(pixels: Int, frame: Frame, appearance: Appearance) -> [Item] {
            let colors = colors(appearance)
            let shirt = geometry(pixels: pixels).path
            switch frame {
            case .fullBleed:
                return [Item(tile, .solid(colors.suit), layer: .background), Item(.path(shirt), .solid(colors.shirt))]
            case .plate where pixels <= 64:
                return [Item(.path(smallTile), .solid(colors.suit), layer: .background),
                        Item(.path(shirt), .solid(colors.shirt), clipPath: smallTile)]
            case .plate:
                // The full-bleed drawing made as much smaller as the plate is than the canvas, and
                // cut to the plate's outline, which makes the shirt's top edge.
                var cut = Item(.path(shirt), .solid(colors.shirt)).scaled(824 / canvas)
                cut.clipPath = plateOutline
                return [Item(.path(plateOutline), .solid(colors.suit), shadow: plateShadow, layer: .background), cut]
            }
        }

        // MARK: Menu bar

        /// One unit of the 18-point menu-bar image: a pixel at 1x, two at 2x.
        static let point = canvas / 18

        /// The glyph's numbers, on the 18-point grid. Optically compensated, not the master scaled:
        /// the V is wider and its apex a touch higher, the tie higher and wider, so that a pixel of
        /// white stays beside the tie at 1x.
        static let body = Path.squircle(x: 2 * point, y: 2 * point, size: 14 * point)
        static let glyphV: [(Double, Double)] = [(4, 2), (14, 2), (9, 13)]
        static let glyphTie: [(Double, Double)] = [(8, 2), (10, 2), (11, 6.5), (9, 8.5), (7, 6.5)]
        /// The attention dot and the clear ring around it (1.25 points) that bites the corner.
        static let dot = Circle(center: Point(15 * point, 15 * point), radius: 3 * point)
        static let bite = Circle(center: Point(15 * point, 15 * point), radius: 4.25 * point)
        /// The pause sign in the V: bars a point wide, three tall and two apart, every edge on a
        /// whole point (crisp at 1x and 2x), more than 0.75 points inside the V (1.08 at the
        /// bottom corners).
        static let pauseBars: [(x: Double, y: Double, width: Double, height: Double)] = [(7, 3, 1, 3), (10, 3, 1, 3)]

        static func template(_ state: GlyphState) -> [Item] {
            let ink = Color(0x000000)
            // The suit is the body with the V taken out by its clip (and, for attention, the ring
            // around the dot): with even-odd, the shapes inside the square are holes in it.
            var cut = polygon([(0, 0), (18, 0), (18, 18), (0, 18)], grid: 18) + polygon(glyphV, grid: 18)
            if state == .attention { cut = cut + Path.circle(bite) }
            cut.evenOdd = true
            var items = [Item(.path(body), .solid(ink), clipPath: cut)]
            switch state {
            case .normal, .connecting:
                items.append(Item(.path(polygon(glyphTie, grid: 18)), .solid(ink)))
            case .attention:
                items.append(Item(.path(polygon(glyphTie, grid: 18)), .solid(ink)))
                items.append(Item(.disc(dot), .solid(ink)))
            case .paused:
                for bar in pauseBars {
                    let corners = [(bar.x, bar.y), (bar.x + bar.width, bar.y), (bar.x + bar.width, bar.y + bar.height), (bar.x, bar.y + bar.height)]
                    items.append(Item(.path(polygon(corners, grid: 18)), .solid(ink)))
                }
            }
            return items
        }
    }
}

import Foundation

/// Logo concepts beside the shipped icon. Each one is a full set: the app icon at every size of
/// an icon set (simpler at 16 and 32 pixels, so the mark stays legible), drawn full bleed for the
/// layered icons of macOS 26 and later (the background fills the canvas, the system rounds it; the
/// mark keeps to the central 80 %) or on a plate for macOS 15 and earlier, and a one-colour
/// template for the menu bar. Which one ships is `IconArt.shipped`.
extension IconArt {

    public enum Concept: String, CaseIterable, Sendable {
        /// The icon of 0.4.1 and earlier: a clock face with a dark cloak on its right part.
        case classic
        /// A precise dial partly in the soft shadow of a disc passing in front of it.
        case refinedCloak = "refined-cloak"
        /// A globe whose night side hides the hour hand; the terminator is the veil.
        case nightGlobe = "night-globe"
        /// Two clock hands and their hub forming a keyhole in a shield.
        case timeShield = "time-shield"
    }

    public enum Frame: String, CaseIterable, Sendable {
        /// On the squircle plate of macOS 11–15 icons, with its shadow, transparent around it.
        case plate
        /// The whole canvas, for the system to mask (macOS 26 and later).
        case fullBleed = "full-bleed"
    }

    /// The concept the app draws. Changing it is the user's choice.
    public static let shipped = Concept.classic

    /// Where the mark of a full-bleed icon stays: the central 80 % of the canvas.
    public static let safeArea = (min: 0.1 * canvas, max: 0.9 * canvas)

    /// The plate of a macOS 11–15 icon: a continuous-corner square of 824 inset by 100.
    public static let plateOutline = Path.squircle(x: 100, y: 100, size: 824)

    /// The shipped icon.
    public static func items(_ variant: Variant) -> [Item] {
        items(variant, concept: shipped, frame: .plate)
    }

    public static func items(_ variant: Variant, concept: Concept, frame: Frame = .plate) -> [Item] {
        guard case .app(let pixels) = variant else {
            switch concept {
            case .classic: return classic(.template)
            case .refinedCloak: return cloakTemplate()
            case .nightGlobe: return globeTemplate()
            case .timeShield: return shieldTemplate()
            }
        }
        let detail = Detail(pixels)
        let art: Art
        switch concept {
        case .classic:
            if frame == .plate { return classic(variant) }
            // The same face, with the plate's gradient over the whole tile.
            return [Item(tile, .vertical(top: indigo, bottom: teal), layer: .background)] + classic(variant).dropFirst()
        case .refinedCloak: art = refinedCloak(detail)
        case .nightGlobe: art = nightGlobe(detail)
        case .timeShield: art = timeShield(detail)
        }
        switch frame {
        case .fullBleed:
            return art.background + art.foreground
        case .plate:
            // Everything made as much smaller as the plate is than the canvas; the background cut
            // to the plate's outline (none of the backgrounds has an outline of its own to lose).
            let factor = 824 / canvas
            var out: [Item] = []
            if pixels > 32 {
                out.append(Item(.path(plateOutline), .solid(Color(0x000000)), shadow: 20, layer: .background))
            }
            for item in art.background {
                var cut = item.scaled(factor)
                cut.clipPath = plateOutline
                out.append(cut)
            }
            return out + art.foreground.map { $0.scaled(factor) }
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

    // MARK: Parts

    /// How much detail a size can carry.
    enum Detail: Int, Comparable {
        /// 16 pixels: the silhouette and nothing else.
        case tiny
        /// 32 pixels: heavy lines, no shading.
        case small
        /// 64 pixels.
        case medium
        /// 128 pixels and more.
        case full

        init(_ pixels: Int) {
            switch pixels {
            case ...16: self = .tiny
            case ...32: self = .small
            case ...64: self = .medium
            default: self = .full
            }
        }

        static func < (left: Detail, right: Detail) -> Bool { left.rawValue < right.rawValue }

        func pick<T>(tiny: T, small: T, medium: T, full: T) -> T {
            switch self {
            case .tiny: return tiny
            case .small: return small
            case .medium: return medium
            case .full: return full
            }
        }
    }

    struct Art {
        var background: [Item]
        var foreground: [Item]
    }

    static let tile = Shape.roundedRect(x: 0, y: 0, width: canvas, height: canvas, radius: 0)
    static let middle = Point(canvas / 2, canvas / 2)

    /// The point `length` from `center` in the direction of `degrees`, clockwise from twelve.
    static func tip(_ center: Point, _ degrees: Double, _ length: Double) -> Point {
        let radians = degrees * Double.pi / 180
        return Point(center.x + sin(radians) * length, center.y - cos(radians) * length)
    }

    /// `path` turned by `degrees` (clockwise on the screen) around `center`.
    static func turned(_ path: Path, _ degrees: Double, around center: Point) -> Path {
        let radians = degrees * Double.pi / 180
        let c = cos(radians), s = sin(radians)
        return path.mapped { p in
            let x = p.x - center.x, y = p.y - center.y
            return Point(center.x + x * c - y * s, center.y + x * s + y * c)
        }
    }

    /// A soft light from the upper left over the whole tile.
    static func sheen(_ strength: Double) -> Item {
        Item(tile, .radial(center: Point(300, 120), radius: 760,
                           stops: [Stop(0, Color(0xFFFFFF, alpha: strength)), Stop(1, Color(0xFFFFFF, alpha: 0))]), layer: .background)
    }

    // MARK: A. Refined cloak

    static func refinedCloak(_ d: Detail) -> Art {
        let c = middle
        let r = d.pick(tiny: 380.0, small: 368, medium: 350, full: 340)
        let ink = Color(0x161A4F)
        var background = [Item(tile, .linear(angle: 165, stops: [Stop(0, Color(0x4A68FF)), Stop(0.52, Color(0x2B36B5)), Stop(1, Color(0x11134A))]),
                               layer: .background)]
        if d >= .medium { background.append(sheen(0.18)) }

        let dial = Circle(center: c, radius: r)
        var fg: [Item] = []
        fg.append(Item(.disc(dial), .linear(from: Point(c.x, c.y - r), to: Point(c.x, c.y + r),
                                            stops: [Stop(0, Color(0xFFFFFF)), Stop(1, Color(0xDDE3F4))]),
                       shadow: d >= .medium ? 28 : 0))
        if d == .full {
            for hour in 0..<12 {
                let major = hour % 3 == 0
                let degrees = Double(hour) * 30
                fg.append(Item(.line(from: tip(c, degrees, r * (major ? 0.76 : 0.83)), to: tip(c, degrees, r * 0.89),
                                     width: r * (major ? 0.05 : 0.026)), .solid(ink), opacity: major ? 0.9 : 0.55))
            }
        } else if d == .medium {
            for hour in stride(from: 0, to: 12, by: 3) {
                fg.append(Item(.line(from: tip(c, Double(hour) * 30, r * 0.74), to: tip(c, Double(hour) * 30, r * 0.86),
                                     width: r * 0.07), .solid(ink), opacity: 0.9))
            }
        }
        let width = d.pick(tiny: 0.27, small: 0.17, medium: 0.11, full: 0.085) * r
        let hour = Shape.line(from: c, to: tip(c, 305, r * 0.5), width: width * 1.1)
        let minute = Shape.line(from: c, to: tip(c, 60, r * 0.72), width: width)
        fg.append(Item(hour, .solid(ink)))
        fg.append(Item(minute, .solid(ink)))

        // The veil: the shadow of a disc a little smaller than the dial, in front of its right part.
        let veil = Circle(center: Point(c.x + 1.02 * r, c.y - 0.06 * r), radius: 0.92 * r)
        let soft = d.pick(tiny: 0.0, small: 0.0, medium: 0.03, full: 0.06) * r
        let outer = veil.radius + soft
        // Small, a dark veil would melt into the dark tile and leave a white crescent; there it
        // is a mid tone, so the dial stays round.
        let shadow = d <= .small ? Color(0x6F7CD6) : Color(0x0E1240, alpha: 0.9)
        func faded(_ color: Color) -> Color {
            var clear = color
            clear.alpha = 0
            return clear
        }
        fg.append(Item(.disc(Circle(center: veil.center, radius: outer)), .radial(center: veil.center, radius: outer, stops: [
            Stop(0, shadow), Stop((veil.radius - soft) / outer, shadow), Stop(1, soft > 0 ? faded(shadow) : shadow),
        ]), clip: [dial]))
        // Under the veil the minute hand is a ghost of itself: the time is there, not shown.
        if d >= .medium {
            fg.append(Item(minute, .solid(Color(0xFFFFFF)), clip: [dial, Circle(center: veil.center, radius: veil.radius - soft)], opacity: 0.3))
        }
        fg.append(Item(.disc(Circle(center: c, radius: width * 0.95)), .solid(ink)))
        if d >= .medium {
            fg.append(Item(.disc(Circle(center: c, radius: width * 0.38)), .solid(Color(0x5B7BFF))))
            // A fine rim keeps the whole dial round where the veil darkens it.
            fg.append(Item(.ring(Circle(center: c, radius: r - r * 0.012), width: r * 0.024), .solid(Color(0xFFFFFF)), opacity: 0.55))
        }
        return Art(background: background, foreground: fg)
    }

    static func cloakTemplate() -> [Item] {
        let c = middle
        let r = 404.0
        let ink = Color(0x000000)
        let line = 92.0
        let dial = Circle(center: c, radius: r)
        let veil = Circle(center: Point(c.x + 1.02 * r, c.y - 0.06 * r), radius: 0.92 * r)
        return [
            Item(.ring(Circle(center: c, radius: r - line / 2), width: line), .solid(ink)),
            // The minute hand is dark on the open dial and cut out of the veil: one hand, two states.
            Item(.line(from: c, to: tip(c, 60, r * 0.66), width: line * 0.9), .solid(ink)),
            Item(.disc(veil), .solid(ink), clip: [dial]),
            Item(.line(from: c, to: tip(c, 305, r * 0.5), width: line), .solid(ink)),
            Item(.disc(Circle(center: c, radius: line * 0.85)), .solid(ink)),
            Item(.line(from: tip(c, 60, r * 0.30), to: tip(c, 60, r * 0.66), width: line * 0.9), .solid(ink),
                 clip: [dial, veil], erases: true),
        ]
    }

    // MARK: B. Night globe

    /// The night side of a globe, to be clipped to it: everything right of the terminator, half
    /// an ellipse `bulge` right of the axis, tilted by `tilt` degrees. The ellipse is taller than
    /// the globe, so the terminator crosses the rim at an angle instead of running into it in a
    /// hairline sliver at the poles.
    static func nightSide(_ globe: Circle, bulge: Double, tilt: Double) -> Path {
        let c = globe.center, r = globe.radius, k = 0.5522847498
        let e = bulge * r, h = 1.3 * r
        let shape = Path([
            .move(Point(c.x, c.y - h)),
            .line(Point(c.x + 1.6 * r, c.y - h)),
            .line(Point(c.x + 1.6 * r, c.y + h)),
            .line(Point(c.x, c.y + h)),
            .cubic(Point(c.x + k * e, c.y + h), Point(c.x + e, c.y + k * h), Point(c.x + e, c.y)),
            .cubic(Point(c.x + e, c.y - k * h), Point(c.x + k * e, c.y - h), Point(c.x, c.y - h)),
            .close,
        ])
        return turned(shape, tilt, around: c)
    }

    static func nightGlobe(_ d: Detail) -> Art {
        let c = middle
        let r = d.pick(tiny: 384.0, small: 372, medium: 354, full: 344)
        let globe = Circle(center: c, radius: r)
        let navy = Color(0x0B1C46)
        var background = [Item(tile, .linear(angle: 150, stops: [Stop(0, Color(0x2156B0)), Stop(0.5, Color(0x15508F)), Stop(1, Color(0x0E8C8C))]),
                               layer: .background)]
        if d >= .medium { background.append(sheen(0.14)) }

        var fg: [Item] = []
        fg.append(Item(.disc(globe), .radial(center: Point(c.x - 0.35 * r, c.y - 0.4 * r), radius: 1.5 * r,
                                             stops: [Stop(0, Color(0xF4FFFC)), Stop(0.6, Color(0xC9F1EA)), Stop(1, Color(0x8FD9CF))]),
                       shadow: d >= .medium ? 28 : 0))
        // Meridians and parallels, in the sea's colour.
        let grid = Color(0x0F7C84)
        let gridWidth = d.pick(tiny: 0.0, small: 0.0, medium: 0.03, full: 0.022) * r
        var lines: [Shape] = []
        if d >= .medium {
            lines.append(.stroke(.ellipse(center: c, rx: 0.52 * r, ry: r), width: gridWidth))
            lines.append(.line(from: Point(c.x, c.y - r), to: Point(c.x, c.y + r), width: gridWidth))
            for y in [-0.5, 0.0, 0.5] {
                let half = r * (1 - y * y).squareRoot()
                lines.append(.line(from: Point(c.x - half, c.y + y * r), to: Point(c.x + half, c.y + y * r), width: gridWidth))
            }
        }
        fg += lines.map { Item($0, .solid(grid), clip: [globe], opacity: 0.55) }
        let width = d.pick(tiny: 0.27, small: 0.17, medium: 0.11, full: 0.085) * r
        let minute = Shape.line(from: c, to: tip(c, 320, r * 0.7), width: width)
        let hour = Shape.line(from: c, to: tip(c, 128, r * 0.52), width: width * 1.12)
        fg.append(Item(minute, .solid(navy)))
        fg.append(Item(hour, .solid(navy)))
        // The night: it covers the hour hand but for the stub that is still in daylight.
        let night = nightSide(globe, bulge: 0.12, tilt: 16)
        fg.append(Item(.path(night), .linear(from: Point(c.x, c.y - r), to: Point(c.x + r, c.y + r),
                                             stops: [Stop(0, Color(0x0E1F4E)), Stop(1, Color(0x040A1E))]),
                       clip: [globe]))
        // The grid goes on, barely, in the night.
        fg += lines.map { Item($0, .solid(Color(0x7FE6DA)), clip: [globe], opacity: 0.1, clipPath: night) }
        if d >= .medium {
            // In the night the hour hand is only a ghost: the time is there, not shown.
            fg.append(Item(hour, .solid(Color(0x7FE6DA)), clip: [globe], opacity: 0.22, clipPath: night))
            // The atmosphere along the night's edge of the globe.
            fg.append(Item(.ring(Circle(center: c, radius: r - r * 0.012), width: r * 0.024), .solid(Color(0x7FE6DA)),
                           opacity: 0.5, clipPath: night))
        }
        // The pivot stays whole on the terminator.
        fg.append(Item(.disc(Circle(center: c, radius: width * 0.95)), .solid(navy)))
        return Art(background: background, foreground: fg)
    }

    static func globeTemplate() -> [Item] {
        let c = middle
        let r = 404.0
        let ink = Color(0x000000)
        let line = 88.0
        let k = 0.5522847498
        let globe = Circle(center: c, radius: r)
        let inner = Circle(center: c, radius: r - line / 2)
        return [
            Item(.ring(inner, width: line), .solid(ink)),
            Item(.path(nightSide(globe, bulge: 0.12, tilt: 16)), .solid(ink), clip: [globe]),
            // One meridian on the day side: the left half of an ellipse, stopping short of the rim
            // so that it does not run into it at a tangent.
            Item(.stroke(Path([.move(Point(c.x, c.y - r)),
                               .cubic(Point(c.x - k * 0.5 * r, c.y - r), Point(c.x - 0.5 * r, c.y - k * r), Point(c.x - 0.5 * r, c.y)),
                               .cubic(Point(c.x - 0.5 * r, c.y + k * r), Point(c.x - k * 0.5 * r, c.y + r), Point(c.x, c.y + r))]),
                         width: line), .solid(ink), clip: [Circle(center: c, radius: r - line * 1.6)]),
        ]
    }

    // MARK: C. Time shield

    /// A heater shield `width` wide and `height` high whose box is centred on `center`: a gently
    /// arched top with rounded shoulders, straight sides, curving in to a softened point.
    static func shield(center: Point, width: Double, height: Double) -> Path {
        let top = center.y - height / 2
        func p(_ x: Double, _ y: Double) -> Point { Point(center.x + x * width / 2, top + y * height) }
        return Path([
            .move(p(-0.9, 0.03)),
            .quad(p(0, -0.03), p(0.9, 0.03)),
            .cubic(p(0.966, 0.034), p(1, 0.062), p(1, 0.112)),
            .line(p(0.985, 0.47)),
            .cubic(p(0.975, 0.73), p(0.56, 0.9), p(0.075, 0.99)),
            .quad(p(0, 1.004), p(-0.075, 0.99)),
            .cubic(p(-0.56, 0.9), p(-0.975, 0.73), p(-0.985, 0.47)),
            .line(p(-1, 0.112)),
            .cubic(p(-1, 0.062), p(-0.966, 0.034), p(-0.9, 0.03)),
            .close,
        ])
    }

    /// The keyhole of a shield made by `shield(center:width:height:)`: its round bow, where the
    /// dial sits, and the flared slot below it, as one outline; and the bow on its own.
    static func keyhole(center: Point, width: Double, height: Double, bow: Double) -> (outline: Path, bow: Circle) {
        let top = center.y - height / 2
        let unit = width / 2
        func p(_ x: Double, _ y: Double) -> Point { Point(center.x + x * unit, top + y * height) }
        let head = Circle(center: p(0, 0.385), radius: bow * unit)
        let slot = Path([
            .move(p(-0.115, 0.42)),
            .line(p(0.115, 0.42)),
            .line(p(0.205, 0.735)),
            .quad(p(0.222, 0.79), p(0.162, 0.79)),
            .line(p(-0.162, 0.79)),
            .quad(p(-0.222, 0.79), p(-0.205, 0.735)),
            .close,
        ])
        return (Path.circle(head) + slot, head)
    }

    static func timeShield(_ d: Detail) -> Art {
        let c = Point(512, 516)
        let size = d.pick(tiny: 1.06, small: 1.04, medium: 1.0, full: 0.97)
        let width = 640 * size, height = 730 * size
        var background = [Item(tile, .linear(angle: 160, stops: [Stop(0, Color(0x30364F)), Stop(0.6, Color(0x181C2E)), Stop(1, Color(0x0B0D18))]),
                               layer: .background)]
        if d >= .medium { background.append(sheen(0.12)) }

        let outline = shield(center: c, width: width, height: height)
        let ink = Color(0x141729)
        let gold = Color(0xFFC247)
        var fg: [Item] = []
        fg.append(Item(.path(outline), .linear(from: Point(c.x, c.y - height / 2), to: Point(c.x, c.y + height / 2),
                                               stops: [Stop(0, Color(0xFFDA73)), Stop(0.55, Color(0xFFB43A)), Stop(1, Color(0xF2801F))]),
                       shadow: d >= .medium ? 28 : 0))
        if d == .full {
            // Light on the upper half, and a bevel just inside the edge.
            fg.append(Item(.path(outline), .linear(from: Point(c.x, c.y - height / 2), to: Point(c.x, c.y),
                                                   stops: [Stop(0, Color(0xFFFFFF, alpha: 0.32)), Stop(1, Color(0xFFFFFF, alpha: 0))])))
            fg.append(Item(.stroke(outline, width: 16), .linear(from: Point(c.x, c.y - height / 2), to: Point(c.x, c.y + height / 2),
                                                                 stops: [Stop(0, Color(0xFFF4D6)), Stop(1, Color(0xFFB43A, alpha: 0))]),
                           opacity: 0.7, clipPath: outline))
        }
        let key = keyhole(center: c, width: width, height: height, bow: d.pick(tiny: 0.3, small: 0.3, medium: 0.32, full: 0.33))
        fg.append(Item(.path(key.outline), .solid(ink)))
        if d >= .medium {
            // The bow is a dial: two gold hands at ten past ten and their hub.
            let r = key.bow.radius, hub = key.bow.center
            let hand = d.pick(tiny: 0.0, small: 0.0, medium: 0.17, full: 0.13) * r
            fg.append(Item(.line(from: hub, to: tip(hub, 305, r * 0.5), width: hand * 1.1), .solid(gold)))
            fg.append(Item(.line(from: hub, to: tip(hub, 60, r * 0.7), width: hand), .solid(gold)))
            fg.append(Item(.disc(Circle(center: hub, radius: hand * 1.05)), .solid(gold)))
        }
        return Art(background: background, foreground: fg)
    }

    static func shieldTemplate() -> [Item] {
        let c = Point(512, 512)
        let height = 930.0, width = 816.0
        let ink = Color(0x000000)
        let key = keyhole(center: c, width: width, height: height, bow: 0.3)
        return [
            Item(.path(shield(center: c, width: width, height: height)), .solid(ink)),
            Item(.path(key.outline), .solid(ink), erases: true),
        ]
    }
}

import Foundation
@testable import ZCCore

/// What the icon tests measure drawings with, without a Mac: the box a shape or an item can
/// paint in, and whether a point is painted (a plain rasteriser: curves flattened, fill rules and
/// clips honoured), to compare how much ink drawings put down.
enum IconMeasure {
    typealias Box = (minX: Double, minY: Double, maxX: Double, maxY: Double)
    typealias P = IconArt.Point

    static func extent(_ shape: IconArt.Shape) -> Box {
        switch shape {
        case .roundedRect(let x, let y, let width, let height, _):
            return (x, y, x + width, y + height)
        case .disc(let circle):
            return (circle.center.x - circle.radius, circle.center.y - circle.radius,
                    circle.center.x + circle.radius, circle.center.y + circle.radius)
        case .ring(let circle, let width):
            let outer = circle.radius + width / 2
            return (circle.center.x - outer, circle.center.y - outer, circle.center.x + outer, circle.center.y + outer)
        case .line(let from, let to, let width):
            return (min(from.x, to.x) - width / 2, min(from.y, to.y) - width / 2,
                    max(from.x, to.x) + width / 2, max(from.y, to.y) + width / 2)
        case .path(let path):
            return path.bounds
        case .stroke(let path, let width):
            let box = path.bounds
            return (box.minX - width / 2, box.minY - width / 2, box.maxX + width / 2, box.maxY + width / 2)
        }
    }

    /// Where an item can paint: its shape, cut down to its clips.
    static func painted(_ item: IconArt.Item) -> Box {
        var box = extent(item.shape)
        var clips = item.clip.map { extent(.disc($0)) }
        if let path = item.clipPath { clips.append(path.bounds) }
        for clip in clips {
            box = (max(box.minX, clip.minX), max(box.minY, clip.minY), min(box.maxX, clip.maxX), min(box.maxY, clip.maxY))
        }
        return box
    }

    /// The outlines of a path as closed polygons, curves cut into 16 lines each.
    static func polygons(_ path: IconArt.Path) -> [[P]] {
        var out: [[P]] = []
        var current: [P] = []
        var at = P(0, 0)
        for segment in path.resolved {
            switch segment {
            case .move(let p):
                if current.count > 2 { out.append(current) }
                current = [p]
                at = p
            case .line(let p):
                current.append(p)
                at = p
            case .cubic(let a, let b, let p):
                for i in 1...16 {
                    let t = Double(i) / 16, u = 1 - t
                    current.append(P(u * u * u * at.x + 3 * u * u * t * a.x + 3 * u * t * t * b.x + t * t * t * p.x,
                                     u * u * u * at.y + 3 * u * u * t * a.y + 3 * u * t * t * b.y + t * t * t * p.y))
                }
                at = p
            case .quad(let a, let p):
                for i in 1...16 {
                    let t = Double(i) / 16, u = 1 - t
                    current.append(P(u * u * at.x + 2 * u * t * a.x + t * t * p.x, u * u * at.y + 2 * u * t * a.y + t * t * p.y))
                }
                at = p
            case .close:
                if current.count > 2 { out.append(current) }
                current = current.first.map { [$0] } ?? []
                at = current.first ?? at
            case .horizontal, .vertical:
                break
            }
        }
        if current.count > 2 { out.append(current) }
        return out
    }

    static func contains(_ path: IconArt.Path, _ point: P) -> Bool {
        var winding = 0
        var crossings = 0
        for polygon in polygons(path) {
            for index in polygon.indices {
                let a = polygon[index], b = polygon[(index + 1) % polygon.count]
                if (a.y <= point.y) != (b.y <= point.y) {
                    let x = a.x + (point.y - a.y) / (b.y - a.y) * (b.x - a.x)
                    if x > point.x {
                        crossings += 1
                        winding += b.y > a.y ? 1 : -1
                    }
                }
            }
        }
        return path.evenOdd ? crossings % 2 == 1 : winding != 0
    }

    /// Whether an item paints the point. Only filled shapes: the drawings measured have no lines.
    static func covers(_ item: IconArt.Item, _ point: P) -> Bool {
        let inShape: Bool
        switch item.shape {
        case .path(let path): inShape = contains(path, point)
        case .disc(let circle): inShape = hypot(point.x - circle.center.x, point.y - circle.center.y) <= circle.radius
        case .roundedRect(let x, let y, let width, let height, _):
            inShape = point.x >= x && point.x <= x + width && point.y >= y && point.y <= y + height
        case .ring, .line, .stroke:
            preconditionFailure("not measured: \(item.shape)")
        }
        guard inShape else { return false }
        for circle in item.clip where hypot(point.x - circle.center.x, point.y - circle.center.y) > circle.radius { return false }
        if let clip = item.clipPath, !contains(clip, point) { return false }
        return true
    }

    /// Whether a one-colour drawing puts ink on the point (erasers take it away again).
    static func inked(_ items: [IconArt.Item], _ point: P) -> Bool {
        var ink = false
        for item in items where covers(item, point) { ink = !item.erases }
        return ink
    }

    /// How much of the canvas a one-colour drawing covers, from 0 to 1, sampled on a grid.
    static func ink(_ items: [IconArt.Item], samples: Int = 144) -> Double {
        var count = 0
        let step = IconArt.canvas / Double(samples)
        for row in 0..<samples {
            for column in 0..<samples where inked(items, P((Double(column) + 0.5) * step, (Double(row) + 0.5) * step)) {
                count += 1
            }
        }
        return Double(count) / Double(samples * samples)
    }
}

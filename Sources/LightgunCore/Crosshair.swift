import CoreGraphics

/// The designs to pick from. The names in the settings file, so don't rename them.
public enum Crosshair: String, Codable, Sendable, CaseIterable, Identifiable {
    case none, classic, dot, plus, open, ring, segments, bullseye, scope, brackets, diamond, arrows, chevron, tee, cross, chunky
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .none: "None"; case .classic: "Classic"; case .dot: "Dot"; case .plus: "Plus"; case .open: "Open cross"; case .ring: "Ring"; case .segments: "Broken ring"; case .bullseye: "Bullseye"
        case .scope: "Scope"; case .brackets: "Brackets"; case .diamond: "Diamond"; case .arrows: "Arrows"; case .chevron: "Chevron"; case .tee: "Tee"; case .cross: "X"; case .chunky: "Chunky"
        }
    }

    /// Every design fits in a square this wide, with the aim at its middle.
    public static let size = 64.0
    /// Lines to draw at `width`, and shapes to fill. Y goes down, as on a page.
    public struct Drawing { public let lines: CGPath, width: Double, shapes: CGPath }

    /// Nil draws nothing.
    public var drawing: Drawing? {
        let lines = CGMutablePath(), shapes = CGMutablePath(), c = Self.size / 2; var width = 3.0
        func line(_ p: [(Double, Double)], close: Bool = false) { lines.addLines(between: p.map { CGPoint(x: c + $0.0, y: c + $0.1) }); if close { lines.closeSubpath() } }
        func ring(_ r: Double) { lines.addEllipse(in: CGRect(x: c - r, y: c - r, width: 2 * r, height: 2 * r)) }
        func dot(_ r: Double) { shapes.addEllipse(in: CGRect(x: c - r, y: c - r, width: 2 * r, height: 2 * r)) }
        /// The same line pointing out from the middle, at each of these angles. 0 is right and 90 is down.
        func spokes(_ from: Double, _ to: Double, at angles: [Double]) {
            for a in angles { let x = cos(a * .pi / 180), y = sin(a * .pi / 180); line([(x * from, y * from), (x * to, y * to)]) }
        }
        let sides = [0.0, 90, 180, 270], corners = [45.0, 135, 225, 315]
        switch self {
        case .none: return nil
        case .classic: ring(18); spokes(10, 26, at: sides)
        case .dot: dot(6)
        case .plus: spokes(0, 20, at: sides)
        case .open: spokes(8, 24, at: sides)
        case .ring: ring(18); dot(3.5)
        case .segments:
            for a in corners { lines.move(to: CGPoint(x: c + 20 * cos((a - 27) * .pi / 180), y: c + 20 * sin((a - 27) * .pi / 180))); lines.addArc(center: CGPoint(x: c, y: c), radius: 20, startAngle: (a - 27) * .pi / 180, endAngle: (a + 27) * .pi / 180, clockwise: false) }
            dot(3.5)
        case .bullseye: ring(25); ring(15); dot(5.5)
        case .scope: width = 2; ring(26); spokes(5, 26, at: sides); dot(1.8)
        case .brackets:
            for (x, y) in [(1.0, 1.0), (-1, 1), (1, -1), (-1, -1)] { line([(x * 11, y * 21), (x * 21, y * 21), (x * 21, y * 11)]) }
            dot(3.5)
        case .diamond: line([(0, -23), (23, 0), (0, 23), (-23, 0)], close: true); dot(3.5)
        case .arrows:
            for a in sides {
                let x = cos(a * .pi / 180), y = sin(a * .pi / 180)
                shapes.addLines(between: [(7.0, 0.0), (23, -8), (23, 8)].map { CGPoint(x: c + $0.0 * x - $0.1 * y, y: c + $0.0 * y + $0.1 * x) }); shapes.closeSubpath()
            }
        case .chevron: width = 4; line([(-15, 19), (0, 0), (15, 19)])
        case .tee: spokes(8, 25, at: [0, 90, 180]); dot(3)
        case .cross: spokes(8, 25, at: corners)
        case .chunky: width = 7; ring(17); spokes(17, 26, at: sides); dot(5)
        }
        return Drawing(lines: lines, width: width, shapes: shapes)
    }
}

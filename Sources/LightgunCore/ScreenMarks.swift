import AimCore
import CoreGraphics

/// What's drawn on the screens to help the guns find them. The names in the settings file, so don't rename them.
public enum ScreenMarks: String, Codable, Sendable, CaseIterable, Identifiable {
    case none, corners, boxes, edges, targets, codes
    public static let minimumScale = 0.55
    public var id: String { rawValue }
    public var title: String { switch self { case .none: "None"; case .corners: "Corners"; case .edges: "Edges"; case .boxes: "Boxes"; case .targets: "Targets"; case .codes: "Codes" } }
    public var note: String {
        switch self {
        case .none: "Goes by the picture alone, so the screen stays clear."
        case .corners: "Four corner dots. Keep the whole display in view and start at 75% or larger."
        case .edges: "Six dots along the edges. Try 70% for a clear view of your game."
        case .boxes: "Eight small boxes. The gun needs to see about four of them."
        case .targets: "Twelve targets for longer distances or fast movement."
        case .codes: "Eight coded squares for close range. The gun needs to see at least two."
        }
    }
    public var style: MarkStyle { switch self { case .none: MARKS_NONE; case .corners: MARKS_CORNERS; case .edges: MARKS_EDGES; case .boxes: MARKS_BOXES; case .targets: MARKS_TARGETS; case .codes: MARKS_CODES } }

    /// A black or white rectangle, in pixels from the top left.
    public struct Block: Sendable, Equatable {
        public var x: Int, y: Int, width: Int, height: Int, white: Bool
    }
    /// What to draw, in order, on a screen this many pixels in size. `number` says which display it is, counting from 0. There are three sets of marks,
    /// so any more screens than that go without.
    public func blocks(width: Int, height: Int, number: Int = 0, scale: Double = 1) -> [Block] {
        guard number >= 0, number < Int(MARK_SCREENS), width > 0, height > 0 else { return [] }
        var all = [MarkRect](repeating: MarkRect(), count: Int(MARK_MAX_RECTS))
        let n = marks_layout_scaled(style, Int32(number), Int32(width), Int32(height), scale, &all)
        return all.prefix(Int(n)).map { Block(x: Int($0.x), y: Int($0.y), width: Int($0.w), height: Int($0.h), white: $0.white != 0) }
    }
    /// The first mark on its own, for a preview, on a square of `side`.
    public func sample(side: Double) -> [(area: CGRect, white: Bool)] {
        let all = blocks(width: 1920, height: 1080).map { (CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height), $0.white) }
        guard let whole = all.first?.0 else { return [] }
        let k = side / whole.width, move = CGAffineTransform(scaleX: k, y: k).translatedBy(x: -whole.minX, y: -whole.minY)
        return all.filter { whole.contains($0.0) }.map { ($0.0.applying(move), $0.1) }
    }
}

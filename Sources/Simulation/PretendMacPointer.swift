import CoreGraphics
import Foundation
import LightgunCore

/// The Mac's pointer, made up. It does as it's told and keeps a list of it, and a test can move it as a person would.
public final class PretendMacPointer: PointerControl, @unchecked Sendable {
    public enum Step: Equatable, Sendable { case hide, show, move(CGPoint), event(CGEventType, CGPoint) }
    private let lock = NSLock()
    private var done: [Step] = [], at = CGPoint(x: 10, y: 10), hidden = 0, may: Bool, can: Bool
    /// `allowed` is macOS's permission to click. `canHide` is whether this macOS can hide the pointer from behind.
    public init(allowed: Bool = true, canHide: Bool = true) { may = allowed; can = canHide }
    public var steps: [Step] { lock.withLock { done } }
    /// How many times it's been hidden and not shown again.
    public var hides: Int { lock.withLock { hidden } }
    /// Someone uses the mouse.
    public func nudge(to p: CGPoint) { lock.withLock { at = p } }

    public var isAllowed: Bool { lock.withLock { may } }
    public var location: CGPoint? { lock.withLock { at } }
    public func move(to p: CGPoint) { lock.withLock { at = p; done.append(.move(p)) } }
    public func post(_ e: CGEvent) { let p = e.location, t = e.type; lock.withLock { at = p; done.append(.event(t, p)) } }
    public func hide() -> Bool { lock.withLock { if can { hidden += 1; done.append(.hide) }; return can } }
    public func show() { lock.withLock { hidden -= 1; done.append(.show) } }
}

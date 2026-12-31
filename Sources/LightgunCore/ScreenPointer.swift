import CoreGraphics
import Foundation
import os

/// What macOS lets an app do with the pointer. Checks use a pretend one, so they never touch the real one.
public protocol PointerControl: Sendable {
    /// macOS lets the app click with it.
    var isAllowed: Bool { get }
    var location: CGPoint? { get }
    func move(to p: CGPoint)
    func post(_ e: CGEvent)
    /// Hides it over every app. False if that can't be done.
    func hide() -> Bool
    func show()
}

/// The Mac's own pointer.
public struct MacPointer: PointerControl {
    public init() {}
    public var isAllowed: Bool { CGPreflightPostEventAccess() }
    public var location: CGPoint? { CGEvent(source: nil)?.location }
    public func move(to p: CGPoint) {
        CGWarpMouseCursorPosition(p)
        CGAssociateMouseAndMouseCursorPosition(1)   // without this macOS ignores the mouse for a quarter of a second
    }
    public func post(_ e: CGEvent) { e.post(tap: .cghidEventTap) }

    public func hide() -> Bool {
        guard mayHideFromBehind(true) else { return false }
        return CGDisplayHideCursor(CGMainDisplayID()) == .success
    }
    public func show() {
        CGDisplayShowCursor(CGMainDisplayID()); CGAssociateMouseAndMouseCursorPosition(1)
        _ = mayHideFromBehind(false)
    }
    /// Only the app in front may hide the pointer, unless an app asks for this. There's no public call for it, so it's looked up while running.
    /// If a later macOS drops it, the pointer just stays in sight. macOS shows the pointer again by itself if the app quits or crashes.
    private func mayHideFromBehind(_ on: Bool) -> Bool {
        typealias Main = @convention(c) () -> Int32
        typealias Set = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let anywhere = UnsafeMutableRawPointer(bitPattern: -2)      // RTLD_DEFAULT
        guard let main = dlsym(anywhere, "CGSMainConnectionID"), let set = dlsym(anywhere, "CGSSetConnectionProperty") else { return false }
        let me = unsafeBitCast(main, to: Main.self)()
        return unsafeBitCast(set, to: Set.self)(me, me, "SetsCursorInBackground" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse) == 0
    }
}

/// Knows whether the pointer is on a screen, can put it there, and can click or drag at a point on it. Safe to call from any queue.
///
/// Two guns share one pointer, so it would be seen jumping from one gun's shot to the other's and resting on the last. A gun's click hides it,
/// and it's back as soon as anything else moves it.
public final class ScreenPointer: PointerPlace, @unchecked Sendable {
    private struct State {
        var bounds: [UInt32: CGRect] = [:]
        var doubleClick = 0.5
    }
    private let mac: PointerControl
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Keeps down, drag and up events strictly in the order they were requested, off the caller's lock. The rest is only used on it.
    private let queue = DispatchQueue(label: "lightgun.pointer", qos: .userInteractive)
    private var eventNumber: Int64 = 0
    private var active: [ButtonAction.Click: (number: Int64, count: Int64)] = [:]
    private var lastClick: [ButtonAction.Click: (time: Double, point: CGPoint, count: Int64)] = [:]
    private var lastPoint: CGPoint?
    private var lastScreen: UInt32?
    private var rule = HiddenPointerRule()
    /// Watches for someone else moving the pointer. There's one only while it's hidden.
    private var watch: DispatchSourceTimer?, saidItCant = false

    public init(_ mac: PointerControl = MacPointer()) { self.mac = mac }

    /// Where each screen is, by display ID, and how quickly a second click has to follow to be a double click.
    public func use(_ bounds: [UInt32: CGRect], doubleClick: Double) { state.withLock { $0.bounds = bounds; $0.doubleClick = doubleClick } }

    public func isAway(from screen: UInt32) -> Bool {
        guard let b = state.withLock({ $0.bounds.count > 1 ? $0.bounds[screen] : nil }), let p = mac.location else { return false }
        return !b.contains(p)
    }
    public func fetch(x: Double, y: Double, on screen: UInt32) {
        guard let b = state.withLock({ $0.bounds[screen] }) else { return }
        mac.move(to: CGPoint(x: b.minX + min(max(x * b.width, 1), b.width - 2), y: b.minY + min(max(y * b.height, 1), b.height - 2)))
        log.notice("Fetched the pointer from another screen")
    }
    public func click(_ phase: PointerPhase, button: ButtonAction.Click, x: Double, y: Double, on screen: UInt32) {
        queue.async { [self] in post(phase, button: button, x: x, y: y, on: screen) }
    }
    /// Shows it again if it's hidden. For when no gun clicks with it any more.
    public func reveal() { queue.async { [self] in show() } }

    private func hide() {
        guard watch == nil else { return }
        guard mac.hide() else {
            if !saidItCant { saidItCant = true; log.error("This macOS won’t hide the pointer for a gun’s click") }
            return
        }
        log.notice("Hid the pointer for a gun’s click")
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.03, repeating: 0.03, leeway: .milliseconds(10))
        t.setEventHandler { [weak self] in
            guard let self, let p = mac.location, rule.movedAway(p, time: hostTime()) else { return }
            show()
        }
        t.resume(); watch = t
    }
    private func show() {
        guard let t = watch else { return }
        t.cancel(); watch = nil; mac.show(); log.notice("Showed the pointer again")
    }

    private func post(_ phase: PointerPhase, button: ButtonAction.Click, x: Double, y: Double, on screen: UInt32) {
        guard mac.isAllowed else { active = [:]; lastPoint = nil; lastScreen = nil; return }
        let (bounds, doubleClick) = state.withLock { ($0.bounds[screen], $0.doubleClick) }
        guard let b = bounds else { return }
        let pt = CGPoint(x: b.minX + min(max(x * b.width, 0), max(b.width - 1, 0)),
                         y: b.minY + min(max(y * b.height, 0), max(b.height - 1, 0)))
        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0
        let cgButton: CGMouseButton = switch button { case .left: .left; case .right: .right; case .middle: .center }
        rule.clicked(at: hostTime())

        switch phase {
        case .down:
            let now = hostTime()
            let count: Int64 = if let prev = lastClick[button], now - prev.time <= doubleClick, hypot(pt.x - prev.point.x, pt.y - prev.point.y) <= 12 { prev.count + 1 } else { 1 }
            lastClick[button] = (now, pt, count)
            eventNumber += 1
            active[button] = (eventNumber, count)
            hide()      // before it moves
            mac.move(to: pt)
            if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: cgButton) {
                mac.post(move)
            }
            let type: CGEventType = switch button { case .left: .leftMouseDown; case .right: .rightMouseDown; case .middle: .otherMouseDown }
            if let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: pt, mouseButton: cgButton) {
                e.setIntegerValueField(.mouseEventNumber, value: eventNumber)
                e.setIntegerValueField(.mouseEventClickState, value: count)
                if button == .middle { e.setIntegerValueField(.mouseEventButtonNumber, value: 2) }
                mac.post(e)
            }
            lastPoint = pt; lastScreen = screen
        case .drag:
            guard let info = active[button] else { return }
            if lastScreen == screen, let prev = lastPoint, hypot(pt.x - prev.x, pt.y - prev.y) < 1,
               let cur = mac.location, hypot(cur.x - pt.x, cur.y - pt.y) < 1 {
                return
            }
            let dx = lastPoint.map { Int64((pt.x - $0.x).rounded()) } ?? 0
            let dy = lastPoint.map { Int64((pt.y - $0.y).rounded()) } ?? 0
            hide()
            if lastScreen != screen { mac.move(to: pt) }
            let type: CGEventType = switch button { case .left: .leftMouseDragged; case .right: .rightMouseDragged; case .middle: .otherMouseDragged }
            if let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: pt, mouseButton: cgButton) {
                e.setIntegerValueField(.mouseEventNumber, value: info.number)
                e.setIntegerValueField(.mouseEventDeltaX, value: dx)
                e.setIntegerValueField(.mouseEventDeltaY, value: dy)
                if button == .middle { e.setIntegerValueField(.mouseEventButtonNumber, value: 2) }
                mac.post(e)
            }
            lastPoint = pt; lastScreen = screen
        case .up:
            guard let info = active.removeValue(forKey: button) else { return }
            let type: CGEventType = switch button { case .left: .leftMouseUp; case .right: .rightMouseUp; case .middle: .otherMouseUp }
            if let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: pt, mouseButton: cgButton) {
                e.setIntegerValueField(.mouseEventNumber, value: info.number)
                e.setIntegerValueField(.mouseEventClickState, value: info.count)
                if button == .middle { e.setIntegerValueField(.mouseEventButtonNumber, value: 2) }
                mac.post(e)
            }
            if active.isEmpty { lastPoint = nil; lastScreen = nil }
        }
    }
}

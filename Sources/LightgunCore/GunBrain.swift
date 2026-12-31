import Foundation
import SindenGun
import os

/// Two guns share one pointer. The last one to fire has it.
public final class PointerOwner: Sendable {
    private let owner = OSAllocatedUnfairLock<String?>(initialState: nil)
    public init() {}
    public func claim(_ id: String) { owner.withLock { $0 = id } }
    public func release(_ id: String) { owner.withLock { if $0 == id { $0 = nil } } }
    /// Whoever aims first has it until the other gun fires.
    public func owns(_ id: String) -> Bool { owner.withLock { if $0 == nil { $0 = id }; return $0 == id } }
}

public enum PointerPhase: Sendable, Equatable { case down, drag, up }

/// The pointer and the screens it can be on, by display ID.
public protocol PointerPlace: Sendable {
    /// The pointer is on some other screen than this one.
    func isAway(from screen: UInt32) -> Bool
    /// Puts it on this screen, 0 to 1 across and down.
    func fetch(x: Double, y: Double, on screen: UInt32)
    /// Moves the pointer to this spot on `screen` and presses, drags or lets go of a mouse button.
    func click(_ phase: PointerPhase, button: ButtonAction.Click, x: Double, y: Double, on screen: UInt32)
}

/// What one gun should do with each aim and each button. Called from the camera's and the gun's queues.
public final class GunBrain: @unchecked Sendable {
    private let id: String
    private let owner: PointerOwner
    private let connection: GunConnection
    private let pointer: PointerPlace?
    private let press: @Sendable (KeyStroke, _ down: Bool) -> Void
    private let photo: @Sendable (_ time: Double) -> Void
    private let shot: @Sendable (_ x: Double, _ y: Double, _ screen: UInt32) -> Void
    private let lock = NSLock()

    private struct AimSpot { var x: Double, y: Double, screen: UInt32 }
    private var settings: GunSettings
    private var filter: AimFilter, offScreen = OffScreenRule(), pointerRule = PointerRule()
    private var down: Set<GunButton> = [], held: [GunButton: KeyStroke] = [:]
    private var heldClicks: [GunButton: ButtonAction.Click] = [:], clickSpot: [ButtonAction.Click: AimSpot] = [:]
    private var lastAim: AimSpot?, lastScreenAim: AimSpot?, offScreenSince: Double?
    private var swapped = false, paused = false, lostSince: Double?, screen: UInt32?

    /// `shot` hears where on which screen each shot landed.
    public init(id: String, settings: GunSettings, owner: PointerOwner, connection: GunConnection, pointer: PointerPlace? = nil,
                photo: @escaping @Sendable (_ time: Double) -> Void = { _ in }, shot: @escaping @Sendable (_ x: Double, _ y: Double, _ screen: UInt32) -> Void = { _, _, _ in },
                press: @escaping @Sendable (KeyStroke, _ down: Bool) -> Void) {
        self.id = id; self.settings = settings; self.owner = owner; self.connection = connection; self.pointer = pointer; self.photo = photo; self.shot = shot; self.press = press
        filter = AimFilter(settings.smoothing)
    }

    /// Sends the gun everything it needs for these settings. `silent` makes every button do nothing, for the button test
    /// and for a gun that's turned off.
    public func apply(_ s: GunSettings, holdCentre: Bool, silent: Bool = false) {
        lock.lock()
        settings = s; swapped = false; paused = silent || !s.on; filter = AimFilter(s.smoothing)
        lastAim = nil; lastScreenAim = nil; offScreenSince = nil
        let release = Array(held.values); held = [:]
        releaseClicksLocked()
        lock.unlock()
        if !s.mode.movesPointer || silent || !s.on { owner.release(id) }
        release.forEach { press($0, false) }
        var config = s.gunConfig
        if silent || !s.on {
            var quiet = s; quiet.kickOn = false
            if !s.on { quiet.mode = .controller }      // from firmware 1.9 that leaves the pointer alone
            quiet.current.buttons = quiet.current.buttons.map { _ in ButtonSetting(.nothing) }
            config = quiet.gunConfig
        }
        connection.apply(config, slots: s.slots, holdCentre: holdCentre)
    }

    /// For changes the gun itself doesn't need to hear about.
    public func update(_ s: GunSettings) { lock.withLock { settings = s; if filter.smoothing != s.smoothing { filter = AimFilter(s.smoothing) } } }

    /// Returns the smoothed aim, for the crosshair. Nil when there's no aim to trust.
    @discardableResult
    public func handle(_ r: AimReading) -> (x: Double, y: Double)? {
        lock.lock(); defer { lock.unlock() }
        _ = offScreen.update(r); updateSwap()
        guard r.trusted else {
            if lostSince == nil { lostSince = r.time } else if r.time - lostSince! > 0.2 { filter.reset(); lastAim = nil }
            return nil
        }
        lostSince = nil
        if r.screen != screen { screen = r.screen; filter.reset(); pointerRule.changedScreen() }
        let p = filter.update(x: r.x, y: r.y, time: r.time)
        let onScreen = (0...1).contains(p.x) && (0...1).contains(p.y)
        if onScreen {
            offScreenSince = nil
            let spot = AimSpot(x: p.x, y: p.y, screen: r.screen)
            lastAim = spot; lastScreenAim = spot
        } else if offScreen.isOff {
            lastAim = nil
        } else if offScreenSince == nil {
            offScreenSince = r.time
        } else if r.time - offScreenSince! > 0.2 {
            lastAim = nil
        }
        if settings.mode.movesPointer, !paused, owner.owns(id) {
            let x = 0.5 + (p.x - 0.5) * settings.edgeX, y = 0.5 + (p.y - 0.5) * settings.edgeY
            if let pointer, pointer.isAway(from: r.screen) {
                // Until it's fetched, sending the aim would move the pointer about on the wrong screen.
                guard pointerRule.shouldFetch(x: x, y: y) else { return p }
                pointer.fetch(x: x, y: y, on: r.screen)
            } else { pointerRule.onScreen() }
            connection.aim(x: x, y: y)
        } else if settings.mode.clicksFromApp, !paused, !heldClicks.isEmpty, owner.owns(id) {
            let spot = AimSpot(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1), screen: r.screen)
            for btn in ButtonAction.Click.allCases where clickSpot[btn] != nil {
                clickSpot[btn] = spot
                pointer?.click(.drag, button: btn, x: spot.x, y: spot.y, on: spot.screen)
            }
        }
        return p
    }

    public func handle(buttons now: Set<GunButton>) {
        lock.lock()
        var strokes: [(KeyStroke, Bool)] = [], picture: Double?, landed: AimSpot?
        let hadClicks = !heldClicks.isEmpty
        for b in down.subtracting(now) {
            if let k = held.removeValue(forKey: b) { strokes.append((k, false)) }
            if let btn = heldClicks.removeValue(forKey: b), !heldClicks.values.contains(btn),
               let spot = clickSpot.removeValue(forKey: btn) {
                pointer?.click(.up, button: btn, x: spot.x, y: spot.y, on: spot.screen)
            }
        }
        if hadClicks, heldClicks.isEmpty { owner.release(id) }
        let pressed = now.subtracting(down); down = now
        if !paused {
            if pressed.contains(.trigger), settings.mode.movesPointer { owner.claim(id); pointerRule.fired() }
            for b in GunButton.allCases where pressed.contains(b) {
                let isReload = b == .trigger && swapped
                let s = isReload ? settings.current.reload ?? settings.current[b] : settings.current[b]
                if b == .trigger, !isReload, settings.mode.aims, s.action != .nothing { landed = lastAim }
                if settings.mode.clicksFromApp, case .click(let btn) = s.action {
                    if let spot = isReload ? (lastAim ?? lastScreenAim) : lastAim {
                        let alreadyHeld = clickSpot[btn] != nil
                        heldClicks[b] = btn
                        owner.claim(id)
                        if !alreadyHeld {
                            clickSpot[btn] = spot
                            pointer?.click(.down, button: btn, x: spot.x, y: spot.y, on: spot.screen)
                        }
                    }
                } else if case .key(let k) = s.action, s.action.needsApp {
                    held[b] = k; strokes.append((k, true))
                } else if settings.mode.takesPhotos, s.action == .photo { picture = hostTime() }
                if b.isDPad, s.kick, settings.kickOn { connection.kick() }   // the gun can't kick for these by itself
            }
        }
        updateSwap()
        lock.unlock()
        strokes.forEach { press($0.0, $0.1) }
        if let picture { photo(picture) }
        if let landed { shot(landed.x, landed.y, landed.screen) }
    }

    /// Swaps the trigger over to reload while the gun points off the screen, and back again. Never mid-pull.
    private func updateSwap() {
        guard !paused, let reload = settings.current.reload, swapped != offScreen.isOff, !down.contains(.trigger) else { return }
        swapped = offScreen.isOff
        let s = swapped ? reload : settings.current[.trigger]
        connection.swapTrigger(to: settings.gunMapping(for: s), pumpKick: settings.current[.pump].kick)
    }

    /// Stops at once: no aiming, no shortcuts, and any the app is holding down are let go. `apply` starts it again.
    public func stop() {
        lock.lock()
        let release = Array(held.values); held = [:]; paused = true
        lastAim = nil; lastScreenAim = nil; offScreenSince = nil
        releaseClicksLocked()
        lock.unlock()
        release.forEach { press($0, false) }
        owner.release(id)
    }

    private func releaseClicksLocked() {
        guard !clickSpot.isEmpty else { heldClicks = [:]; return }
        for btn in ButtonAction.Click.allCases {
            if let spot = clickSpot.removeValue(forKey: btn) {
                pointer?.click(.up, button: btn, x: spot.x, y: spot.y, on: spot.screen)
            }
        }
        heldClicks = [:]
        owner.release(id)
    }
}

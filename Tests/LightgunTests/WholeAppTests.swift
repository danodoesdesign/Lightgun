import CoreGraphics
import Foundation
import os
import Testing
@testable import LightgunCore
import Simulation

final class Box<T: Sendable>: Sendable {
    private let v: OSAllocatedUnfairLock<T>
    init(_ x: T) { v = .init(initialState: x) }
    var value: T { get { v.withLock { $0 } } set { v.withLock { $0 = newValue } } }
    func change(_ f: @Sendable (inout T) -> Void) { v.withLock { f(&$0) } }
}
func wait(_ seconds: Double = 5, for what: () -> Bool) async -> Bool {
    let end = hostTime() + seconds
    while hostTime() < end { if what() { return true }; try? await Task.sleep(for: .milliseconds(5)) }
    return what()
}

/// A pointer that's on some screen, 99 to begin with.
final class PretendPointer: PointerPlace {
    struct ClickEvent: Sendable, Equatable { var phase: PointerPhase, button: ButtonAction.Click, x: Double, y: Double, screen: UInt32 }
    let on = Box<UInt32>(99), fetched = Box<[CGPoint]>([]), clicks = Box<[ClickEvent]>([])
    func isAway(from screen: UInt32) -> Bool { on.value != screen }
    func fetch(x: Double, y: Double, on screen: UInt32) { fetched.change { $0.append(CGPoint(x: x, y: y)) }; on.value = screen }
    func click(_ phase: PointerPhase, button: ButtonAction.Click, x: Double, y: Double, on screen: UInt32) {
        clicks.change { $0.append(ClickEvent(phase: phase, button: button, x: x, y: y, screen: screen)) }
        self.on.value = screen
    }
}

/// A pretend gun, the real connection code and the real button logic.
final class Rig: Sendable {
    let gun = PretendGun(), brain = Box<GunBrain?>(nil), ready = Box(0), failure = Box<String?>(nil), presses = Box<[String]>([]), photos = Box<[Double]>([]), shots = Box<[String]>([]), info = Box<GunConnection.Info?>(nil), retry = Box(false), down = Box<Set<GunButton>>([])
    let connection: GunConnection
    init(_ settings: GunSettings, owner: PointerOwner = PointerOwner(), id: String = "a", pointer: PointerPlace? = nil) async {
        let (brain, ready, failure, presses, photos, shots, info, retry, down) = (brain, ready, failure, presses, photos, shots, info, retry, down)
        connection = GunConnection(path: gun.path) { e in
            switch e {
            case .identified(let i): info.value = i
            case .ready: ready.change { $0 += 1 }
            case .buttons(let b, _, _): down.value = b; brain.value?.handle(buttons: b)
            case .failed(let why, let canRetry): failure.value = why; retry.value = canRetry
            }
        }
        brain.value = GunBrain(id: id, settings: settings, owner: owner, connection: connection, pointer: pointer, photo: { t in photos.change { $0.append(t) } },
                               shot: { x, y, screen in shots.change { $0.append(String(format: "%.2f %.2f on %d", x, y, screen)) } }) { k, down in presses.change { $0.append((down ? "+" : "-") + k.title) } }
        connection.open(after: 0)
        _ = await wait { info.value != nil || failure.value != nil }
        brain.value?.apply(settings, holdCentre: settings.mode.usesJoystick)
        _ = await wait { ready.value > 0 || failure.value != nil }
    }
}

@Suite(.serialized) struct GunTalk {
    @Test func `greets the gun, reads who it is, and never switches the kick on`() async throws {
        let r = await Rig(GunSettings())
        let info = try #require(r.info.value); #expect(info.id == "0942"); #expect(info.firmware == "1.9"); #expect(abs(info.boreX - 3.29) < 0.001)
        #expect(await wait { r.gun.state.positions.count > 20 })
        let s = r.gun.state
        #expect(s.greeted && s.streaming && s.reports && !s.kickEverOn && s.strength == 0 && !s.frozen && s.bad == 0)
        #expect(s.map[100] == 255); r.gun.unplug()
    }
    @Test func `controller mode holds the centre 60 times a second`() async {
        var s = GunSettings(); s.mode = .controller; let r = await Rig(s)
        r.connection.aim(x: 0.1, y: 0.1); let n = r.gun.state.positions.count
        try? await Task.sleep(for: .seconds(1)); let p = r.gun.state.positions
        #expect((45...75).contains(p.count - n), "\(p.count - n) a second"); #expect(p.allSatisfy { abs($0.x - 0.5) < 0.001 }); #expect(r.gun.state.joystick); r.gun.unplug()
    }
    @Test func `a two modifier shortcut is pressed by the app and let go again`() async {
        var s = GunSettings(); s.mode = .controller; s.controller[.frontLeft].action = .key(.init(1, [.command, .shift])); let r = await Rig(s)
        r.gun.press(1 << 2); #expect(await wait { r.presses.value == ["+⇧⌘S"] })
        r.gun.press(0); #expect(await wait { r.presses.value == ["+⇧⌘S", "-⇧⌘S"] }); r.gun.unplug()
    }
    @Test func `a button let go while the gun is being set up isn't stuck down`() async {
        let r = await Rig(GunSettings()); r.gun.press(1); #expect(await wait { r.down.value == [.trigger] })
        r.brain.value?.apply(GunSettings(), holdCentre: false); try? await Task.sleep(for: .milliseconds(300)); r.gun.press(0)
        #expect(await wait { r.ready.value == 2 }); #expect(await wait(1) { r.down.value.isEmpty }); r.gun.unplug()
    }
    @Test func `the d-pad kicks only when the kick is on`() async {
        var s = GunSettings(); s.mode = .controller; s.controller[.up].kick = true; let r = await Rig(s)
        r.gun.press(0, 1); r.gun.press(0, 0); try? await Task.sleep(for: .milliseconds(100)); #expect(r.gun.state.kicksAsked == 0)
        s.kickOn = true; r.brain.value?.apply(s, holdCentre: true); #expect(await wait { r.ready.value == 2 })
        r.gun.press(0, 1); #expect(await wait { r.gun.state.kicksAsked == 1 })
        #expect(r.gun.state.strength == 60)
        await withCheckedContinuation { c in r.connection.close { c.resume() } }
        #expect(await wait { !r.gun.state.kickOn && r.gun.state.strength == 0 }); r.gun.unplug()
    }
    @Test func `off the screen the trigger becomes reload, and changes back`() async {
        var s = GunSettings(); s.aim.reload = .init(.key(.init(15))); let r = await Rig(s)
        func aim(_ x: Double, _ t: Double) { var a = AimReading(); a.trusted = true; a.state = .following; a.x = x; a.y = 0.5; a.time = t; r.brain.value?.handle(a) }
        aim(1.2, 1); #expect(await wait { r.gun.state.map[100] == UInt8(ascii: "r") && r.gun.state.map[110] == UInt8(ascii: "r") })
        r.gun.press(1); try? await Task.sleep(for: .milliseconds(60)); aim(0.5, 2); try? await Task.sleep(for: .milliseconds(150))
        #expect(r.gun.state.map[100] == UInt8(ascii: "r"), "must not change under a held trigger")
        r.gun.press(0); #expect(await wait { r.gun.state.map[100] == 255 && r.gun.state.map[110] == 255 }); r.gun.unplug()
    }
    @Test func `a frozen gun is reported within a few seconds, and closing it doesn't hang`() async {
        let r = await Rig(GunSettings()); r.gun.freeze(); let t = hostTime()
        #expect(await wait(6) { r.failure.value != nil }); #expect(hostTime() - t < 4, "took \(hostTime() - t) s")
        let c = hostTime(); await withCheckedContinuation { k in r.connection.close { k.resume() } }; #expect(hostTime() - c < 1); r.gun.unplug()
    }
    @Test func `a gun unplugged with the kick on is noticed, and the next one connects with the kick off`() async {
        var s = GunSettings(); s.kickOn = true
        let a = await Rig(s); #expect(await wait { a.gun.state.kickOn }); a.gun.unplug()
        #expect(await wait { a.failure.value != nil }); #expect(a.retry.value)
        let b = await Rig(GunSettings()); #expect(b.failure.value == nil); #expect(await wait { b.gun.state.positions.count > 20 }); #expect(!b.gun.state.kickEverOn); b.gun.unplug()
    }
    @Test func `the pointer comes back from another screen before the gun moves it`() async {
        let pointer = PretendPointer(), r = await Rig(GunSettings(), pointer: pointer); var t = 1.0
        func aim(_ x: Double) { var q = AimReading(); q.trusted = true; q.state = .following; q.x = x; q.y = 0.5; q.time = t; t += 1 / 60.0; r.brain.value?.handle(q) }
        for _ in 0..<30 { aim(0.2) }; try? await Task.sleep(for: .milliseconds(60))
        #expect(pointer.fetched.value.isEmpty); #expect(r.gun.state.positions.allSatisfy { abs($0.x - 0.5) < 0.001 }, "must not move it on the wrong screen")
        for i in 0..<30 { aim(0.2 + Double(i) * 0.005) }
        #expect(pointer.fetched.value.count == 1); #expect(await wait { (r.gun.state.positions.last?.x ?? 0.5) > 0.3 && (r.gun.state.positions.last?.x ?? 0.5) < 0.36 })
        // The mouse takes it away again, any time later.
        pointer.on.value = 99; for i in 0..<30 { aim(0.35 + Double(i) * 0.005) }; #expect(pointer.fetched.value.count == 2)
        r.gun.unplug()
    }
    @Test func `the pointer follows the gun to another screen, but not for a gun that's lying still`() async {
        let pointer = PretendPointer(), r = await Rig(GunSettings(), pointer: pointer); var t = 1.0; pointer.on.value = 1
        func aim(_ x: Double, _ screen: UInt32) { var q = AimReading(); q.trusted = true; q.state = .following; q.x = x; q.y = 0.5; q.time = t; q.screen = screen; t += 1 / 60.0; r.brain.value?.handle(q) }
        for i in 0..<20 { aim(0.5 + Double(i) * 0.02, 1) }; #expect(pointer.fetched.value.isEmpty)
        for i in 0..<10 { aim(0.1 + Double(i) * 0.02, 2) }
        #expect(pointer.on.value == 2 && pointer.fetched.value.count == 1); #expect((pointer.fetched.value.first?.x ?? 9) < 0.2, "no smoothing across from the other screen")
        // Lying still between two screens, with the match going back and forth, leaves the pointer be.
        for i in 0..<60 { aim(i / 5 % 2 == 0 ? 0.99 : 0.01, i / 5 % 2 == 0 ? 1 : 2) }
        #expect(pointer.fetched.value.count == 1); r.gun.unplug()
    }
    @Test func `a gun that's off leaves the pointer and the keyboard alone, and comes back`() async {
        var s = GunSettings(); s.kickOn = true; s.aim[.frontLeft].action = .key(.init(1, [.command, .shift])); let r = await Rig(s)
        func aim(_ x: Double, _ t: Double) { var q = AimReading(); q.trusted = true; q.state = .following; q.x = x; q.y = 0.5; q.time = t; r.brain.value?.handle(q) }
        aim(0.2, 1); #expect(await wait { abs((r.gun.state.positions.last?.x ?? 0) - 0.2) < 0.01 }); #expect(r.gun.state.kickOn && r.gun.state.map[100] == 255)
        r.gun.press(1 << 2); #expect(await wait { r.presses.value == ["+⇧⌘S"] })
        s.on = false; r.brain.value?.stop(); #expect(r.presses.value == ["+⇧⌘S", "-⇧⌘S"], "a held shortcut is let go at once")
        r.brain.value?.apply(s, holdCentre: true); #expect(await wait { r.ready.value == 2 })
        let off = r.gun.state; #expect((100...139).allSatisfy { off.map[$0] == 0 }); #expect(!off.kickOn && off.strength == 0 && off.joystick)
        let n = off.positions.count; aim(0.8, 3); r.gun.press(0); r.gun.press(1 << 2); try? await Task.sleep(for: .milliseconds(150))
        #expect(r.gun.state.positions.dropFirst(n).allSatisfy { abs($0.x - 0.5) < 0.001 }); #expect(r.presses.value.count == 2)
        r.gun.press(0); s.on = true; r.brain.value?.apply(s, holdCentre: false); #expect(await wait { r.ready.value == 3 })
        aim(0.8, 5); #expect(await wait { (r.gun.state.positions.last?.x ?? 0) > 0.7 }); #expect(r.gun.state.map[100] == 255 && r.gun.state.kickOn && !r.gun.state.joystick); r.gun.unplug()
    }
    @Test func `the last gun to fire has the pointer`() async {
        let owner = PointerOwner(); let a = await Rig(GunSettings(), owner: owner, id: "a"), b = await Rig(GunSettings(), owner: owner, id: "b")
        func aim(_ r: Rig, _ x: Double, _ t: Double) { var q = AimReading(); q.trusted = true; q.state = .following; q.x = x; q.y = 0.5; q.time = t; r.brain.value?.handle(q) }
        aim(a, 0.2, 1); aim(b, 0.8, 1); #expect(await wait { abs((a.gun.state.positions.last?.x ?? 0) - 0.2) < 0.01 }); #expect(abs(b.gun.state.positions.last!.x - 0.5) < 0.01)
        b.gun.press(1); #expect(await wait { owner.owns("b") }); aim(b, 0.8, 1.02)
        #expect(await wait { b.gun.state.positions.last!.x > 0.7 }); #expect(!owner.owns("a")); a.gun.unplug(); b.gun.unplug()
    }
    @Test func `pointer on click leaves the cursor alone while aiming, clicks at the crosshair, drags while held, and stops on release`() async throws {
        var s = GunSettings(); s.mode = .pointerOnClick; s.smoothing = .off; s.edgeX = 0.9
        let pointer = PretendPointer(), r = await Rig(s, pointer: pointer)
        func aim(_ x: Double, _ y: Double, _ screen: UInt32, _ t: Double) -> (x: Double, y: Double)? {
            var q = AimReading(); q.trusted = true; q.state = .following; q.x = x; q.y = y; q.screen = screen; q.time = t
            return r.brain.value?.handle(q)
        }
        let first = aim(0.25, 0.4, 1, 1.0)
        #expect(abs((first?.x ?? 0) - 0.25) < 0.001 && abs((first?.y ?? 0) - 0.4) < 0.001)
        let moved = aim(0.35, 0.4, 1, 1.2)
        #expect(abs((moved?.x ?? 0) - 0.35) < 0.001)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(pointer.clicks.value.isEmpty && pointer.fetched.value.isEmpty)
        #expect(r.gun.state.joystick && r.gun.state.map[100] == 0)
        #expect(r.gun.state.positions.allSatisfy { abs($0.x - 0.5) < 0.001 && abs($0.y - 0.5) < 0.001 })

        r.gun.press(1)
        #expect(await wait { pointer.clicks.value.count == 1 })
        let down = try #require(pointer.clicks.value.first)
        #expect(down.phase == .down && down.button == .left && down.screen == 1 && abs(down.x - 0.35) < 0.001 && abs(down.y - 0.4) < 0.001)

        _ = aim(0.6, 0.7, 1, 1.4)
        _ = aim(0.2, 0.3, 2, 1.6)
        #expect(pointer.clicks.value.count == 3)
        #expect(pointer.clicks.value[1].phase == .drag && pointer.clicks.value[1].screen == 1 && abs(pointer.clicks.value[1].x - 0.6) < 0.001)
        #expect(pointer.clicks.value[2].phase == .drag && pointer.clicks.value[2].screen == 2 && abs(pointer.clicks.value[2].x - 0.2) < 0.001)

        r.gun.press(0)
        #expect(await wait { pointer.clicks.value.count == 4 })
        let up = pointer.clicks.value[3]
        #expect(up.phase == .up && up.button == .left && up.screen == 2 && abs(up.x - 0.2) < 0.001 && abs(up.y - 0.3) < 0.001)

        let after = aim(0.8, 0.8, 2, 1.8)
        #expect(abs((after?.x ?? 0) - 0.8) < 0.001 && pointer.clicks.value.count == 4)

        // Right-click button works the same way.
        r.gun.press(1 << 2)
        #expect(await wait { pointer.clicks.value.count == 5 })
        #expect(pointer.clicks.value[4].phase == .down && pointer.clicks.value[4].button == .right && abs(pointer.clicks.value[4].x - 0.8) < 0.001)
        r.gun.press(0)
        #expect(await wait { pointer.clicks.value.count == 6 })
        #expect(pointer.clicks.value[5].phase == .up && pointer.clicks.value[5].button == .right)
        r.gun.unplug()
    }
    @Test func `pointer on click ignores trigger when aim is lost, and releases a held click on stop`() async {
        var s = GunSettings(); s.mode = .pointerOnClick; s.smoothing = .off
        let pointer = PretendPointer(), r = await Rig(s, pointer: pointer)
        func send(_ x: Double, _ y: Double, trusted: Bool, t: Double) {
            var q = AimReading(); q.trusted = trusted; q.state = trusted ? .following : .lost; q.x = x; q.y = y; q.screen = 1; q.time = t
            r.brain.value?.handle(q)
        }
        send(0.5, 0.5, trusted: true, t: 1.0)
        send(0, 0, trusted: false, t: 1.05)
        send(0, 0, trusted: false, t: 1.35)
        r.gun.press(1); try? await Task.sleep(for: .milliseconds(80))
        #expect(pointer.clicks.value.isEmpty, "must not click a stale spot when aim was lost")
        r.gun.press(0); _ = await wait { r.down.value.isEmpty }

        // A brief 1-2 frame drop right as the trigger is pulled still clicks at the crosshair.
        send(0.4, 0.6, trusted: true, t: 2.0)
        send(0, 0, trusted: false, t: 2.05)
        r.gun.press(1)
        #expect(await wait { pointer.clicks.value.count == 1 })
        #expect(pointer.clicks.value[0].phase == .down && abs(pointer.clicks.value[0].x - 0.4) < 0.001 && abs(pointer.clicks.value[0].y - 0.6) < 0.001)

        // Losing aim mid-drag does not drop the drag early, and stopping releases the click.
        send(0, 0, trusted: false, t: 2.4)
        #expect(pointer.clicks.value.count == 1)
        r.brain.value?.stop()
        #expect(pointer.clicks.value.count == 2 && pointer.clicks.value[1].phase == .up && pointer.clicks.value[1].button == .left)
        r.gun.unplug()
    }
    @Test func `pointer on click keeps off-screen reload and releases pointer ownership after each click`() async {
        let owner = PointerOwner(), pointer = PretendPointer()
        var poc = GunSettings(); poc.mode = .pointerOnClick; poc.smoothing = .off; poc.pointerOnClick.reload = .init(.key(.init(15)))
        let a = await Rig(GunSettings(), owner: owner, id: "a"), b = await Rig(poc, owner: owner, id: "b", pointer: pointer)
        func aim(_ r: Rig, _ x: Double, _ t: Double) { var q = AimReading(); q.trusted = true; q.state = .following; q.x = x; q.y = 0.5; q.screen = 1; q.time = t; r.brain.value?.handle(q) }
        aim(a, 0.2, 1.0); aim(b, 0.7, 1.0)
        #expect(owner.owns("a"))
        b.gun.press(1); #expect(await wait { pointer.clicks.value.count == 1 && owner.owns("b") })
        b.gun.press(0); #expect(await wait { pointer.clicks.value.count == 2 })
        #expect(owner.owns("a"), "gun a can own the pointer again once gun b lets go")

        // Aiming off screen swaps gun b's trigger to reload key R and does not synthesize a click.
        aim(b, 1.2, 2.0)
        #expect(await wait { b.gun.state.map[100] == UInt8(ascii: "r") })
        b.gun.press(1); try? await Task.sleep(for: .milliseconds(80))
        #expect(pointer.clicks.value.count == 2)
        b.gun.press(0); _ = await wait { b.down.value.isEmpty }
        aim(b, 0.5, 3.0)
        #expect(await wait { b.gun.state.map[100] == 0 })
        a.gun.unplug(); b.gun.unplug()
    }
}

/// What a gun's click does to the Mac's pointer, tried on a pretend one.
@Suite(.serialized) struct HidingThePointer {
    func pointer(_ mac: PretendMacPointer) -> ScreenPointer {
        let p = ScreenPointer(mac); p.use([1: CGRect(x: 0, y: 0, width: 1000, height: 500), 2: CGRect(x: 1000, y: 0, width: 2000, height: 1000)], doubleClick: 0.5); return p
    }
    func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    @Test func `a click hides it before moving it, and it stays hidden through a drag and after`() async {
        let mac = PretendMacPointer(), p = pointer(mac), a = CGPoint(x: 500, y: 250), b = CGPoint(x: 600, y: 250), c = CGPoint(x: 1200, y: 100)
        p.click(.down, button: .left, x: 0.5, y: 0.5, on: 1); p.click(.drag, button: .left, x: 0.6, y: 0.5, on: 1)
        p.click(.drag, button: .left, x: 0.1, y: 0.1, on: 2); p.click(.up, button: .left, x: 0.1, y: 0.1, on: 2); await pause(500)
        #expect(mac.steps == [.hide, .move(a), .event(.mouseMoved, a), .event(.leftMouseDown, a), .event(.leftMouseDragged, b), .move(c), .event(.leftMouseDragged, c), .event(.leftMouseUp, c)])
    }
    @Test func `two guns firing close together never show it, and each click lands where its own gun aims`() async {
        let mac = PretendMacPointer(), p = pointer(mac), owner = PointerOwner()
        var s = GunSettings(); s.mode = .pointerOnClick; s.smoothing = .off; var other = s; other.pointerOnClick[.trigger].action = .click(.right)
        let a = await Rig(s, owner: owner, id: "a", pointer: p), b = await Rig(other, owner: owner, id: "b", pointer: p)
        func aim(_ r: Rig, _ x: Double, _ t: Double) { var q = AimReading(); q.trusted = true; q.state = .following; q.x = x; q.y = 0.5; q.screen = 1; q.time = t; r.brain.value?.handle(q) }
        func seen(_ t: CGEventType) -> [CGPoint] { mac.steps.compactMap { if case .event(t, let p) = $0 { p } else { nil } } }
        // From the same moment to 40 ms apart, with the guns taking turns to be first.
        for i in 0..<6 {
            aim(a, 0.2, Double(i)); aim(b, 0.8, Double(i)); let (first, second) = i % 2 == 0 ? (a, b) : (b, a)
            first.gun.press(1); await pause(i * 8); second.gun.press(1); #expect(await wait { seen(.leftMouseDown).count == i + 1 && seen(.rightMouseDown).count == i + 1 })
            first.gun.press(0); await pause(i * 8); second.gun.press(0); #expect(await wait { seen(.leftMouseUp).count == i + 1 && seen(.rightMouseUp).count == i + 1 })
        }
        await pause(300)
        for t in [CGEventType.leftMouseDown, .leftMouseUp] { #expect(seen(t) == Array(repeating: CGPoint(x: 200, y: 250), count: 6)) }
        for t in [CGEventType.rightMouseDown, .rightMouseUp] { #expect(seen(t) == Array(repeating: CGPoint(x: 800, y: 250), count: 6)) }
        #expect(mac.steps.first == .hide && mac.steps.filter { $0 == .hide }.count == 1 && !mac.steps.contains(.show))
        a.gun.unplug(); b.gun.unplug()
    }
    @Test func `it's back as soon as someone uses the mouse, and the next shot hides it again`() async {
        let mac = PretendMacPointer(), p = pointer(mac)
        for i in 1...3 {
            p.click(.down, button: .left, x: 0.5, y: 0.5, on: 1); p.click(.up, button: .left, x: 0.5, y: 0.5, on: 1)
            #expect(await wait { mac.hides == 1 }); await pause(250); #expect(mac.hides == 1)
            mac.nudge(to: CGPoint(x: 500 + i * 3, y: 250)); #expect(await wait(0.3) { mac.hides == 0 })
        }
        await pause(100); #expect(mac.steps.filter { $0 == .hide }.count == 3 && mac.steps.filter { $0 == .show }.count == 3)
    }
    @Test func `it's shown once when no gun needs it hidden, and not at all if it never was`() async {
        let mac = PretendMacPointer(), p = pointer(mac); p.reveal(); await pause(50); #expect(mac.steps.isEmpty)
        p.click(.down, button: .left, x: 0.5, y: 0.5, on: 1); p.click(.up, button: .left, x: 0.5, y: 0.5, on: 1); p.reveal(); p.reveal()
        #expect(await wait { mac.hides == 0 && mac.steps.contains(.show) }); await pause(100); #expect(mac.steps.filter { $0 == .show }.count == 1)
    }
    @Test func `clicks still work if it can't be hidden, and nothing happens without permission to click`() async {
        let stuck = PretendMacPointer(canHide: false), p = pointer(stuck), at = CGPoint(x: 500, y: 250)
        p.click(.down, button: .right, x: 0.5, y: 0.5, on: 1); p.click(.up, button: .right, x: 0.5, y: 0.5, on: 1); await pause(200); stuck.nudge(to: .zero); await pause(200)
        #expect(stuck.steps == [.move(at), .event(.mouseMoved, at), .event(.rightMouseDown, at), .event(.rightMouseUp, at)])
        let not = PretendMacPointer(allowed: false), q = pointer(not); q.click(.down, button: .left, x: 0.5, y: 0.5, on: 1); await pause(100); #expect(not.steps.isEmpty)
    }
    @Test(arguments: [GunMode.aim, .pointerOnClick, .controller]) func `a shot is reported once, where the gun aims, and nothing else counts as one`(mode: GunMode) async {
        var s = GunSettings(); s.mode = mode; s.smoothing = .off; s.current.reload = .init(.key(.init(15))); let r = await Rig(s)
        func aim(_ x: Double, _ t: Double, trusted: Bool = true) { var q = AimReading(); q.trusted = trusted; q.state = trusted ? .following : .lost; q.x = x; q.y = 0.4; q.screen = 2; q.time = t; r.brain.value?.handle(q) }
        func press(_ bit: UInt8) async { r.gun.press(bit); #expect(await wait { !r.down.value.isEmpty }); await pause(20); r.gun.press(0); #expect(await wait { r.down.value.isEmpty }) }
        let shots = mode.aims ? ["0.30 0.40 on 2"] : []
        aim(0.3, 1); await press(1); #expect(await wait(0.5) { r.shots.value == shots })
        await press(1 << 1); aim(1.2, 2); await press(1)
        aim(0.5, 3); aim(0, 3.1, trusted: false); aim(0, 3.4, trusted: false); await press(1)
        aim(0.95, 4); aim(0, 4.05, trusted: false); aim(0, 4.2, trusted: false); await press(1)     // it has only just left the screen
        await pause(50); #expect(r.shots.value == shots, "not the pump, a reload, or a gun that can't see the screen"); r.gun.unplug()
    }
}

/// A monitor, and a laptop below and in front of it, leaning back.
@Suite(.serialized) struct SeveralScreens {
    struct Seen { var r: AimReading, truth: [UInt32: (x: Double, y: Double)], cost: Double
        /// In percent of the screen's width. A screen that isn't there is as wrong as can be.
        var miss: Double { truth[r.screen].map { 100 * hypot(r.x - $0.x, (r.y - $0.y) * 0.6) } ?? 999 }
        /// The screen it's really aimed at, if any.
        var real: UInt32? { truth.first { (0.02...0.98).contains($0.value.x) && (0.02...0.98).contains($0.value.y) }?.key }
    }
    /// `cost` is the processor time it took, in milliseconds, which other programs keeping the Mac busy don't change.
    func run(_ first: ScreenPicture, _ second: ScreenPicture, third: ScreenPicture? = nil, frames: Int = 60, hideSecond: Bool = false, _ pose: (Int) -> Scene.Pose) -> [Seen] {
        let got = Box<[AimReading]>([]), w = AimWorker(board: .init(lens: -0.1489, upsideDown: false), onOutput: { o in got.change { $0.append(o.reading) } })
        w.push(first); w.push(second); if let third { w.push(third) }
        let laptop = Scene.Other(second, x: 0.1, y: 1.05, z: -0.35, size: 0.62, lean: 0.35), scene = Scene()
        return (0..<frames).map { i in
            let p = pose(i), picture = scene.draw(first, p, others: hideSecond ? [] : [laptop], seed: UInt64(i + 1))
            let cost = w.queue.sync { () -> Double in
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID); w.process(picture, width: 640, height: 480, stride: 640, time: Double(i) / 60)
                return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
            }
            return Seen(r: got.value.last!, truth: [first.screen: (p.x, p.y), second.screen: scene.aim(p, on: laptop, first: first)!], cost: cost)
        }
    }
    func check(_ all: [Seen], changes: Int, slowest: Int, _ name: String) {
        let ok = all.filter(\.r.trusted), wrong = ok.filter { s in s.r.isOnScreen && s.real != nil && s.real != s.r.screen }
        // How many pictures each change of screen takes.
        var waits: [Int] = [], since: Int?, last: UInt32?
        for (i, s) in all.enumerated() {
            if let real = s.real, real != last { last = real; since = i }
            if let from = since, s.r.trusted, s.r.screen == last { waits.append(i - from); since = nil }
        }
        print("\(name): \(ok.count) of \(all.count) trusted, worst \(ok.map(\.miss).max() ?? -1)%, waits \(waits), slowest picture \(all.map(\.cost).max()!) ms, usual \(all.map(\.cost).sorted()[all.count / 2]) ms")
        #expect(wrong.isEmpty, "said the wrong screen \(wrong.count) times"); #expect(waits.count == changes); #expect((waits.max() ?? 99) <= slowest)
        #expect((ok.filter { $0.r.isOnScreen }.map(\.miss).max() ?? 99) < 1)
    }
    let monitor = TestScreen.page(screen: 1), laptop = TestScreen.list(screen: 2)

    @Test func `the aim goes from one screen to the other and back`() {
        check(run(monitor, laptop, frames: 180) { .init(x: 0.55, y: 1.0 - 0.75 * cos(Double($0) / 90 * 2 * .pi)) }, changes: 5, slowest: 6, "there and back")
    }
    @Test func `the same with the gun turned over`() {
        check(run(monitor, laptop, frames: 180) { .init(x: 0.55, y: 1.0 - 0.75 * cos(Double($0) / 90 * 2 * .pi), roll: 2.6) }, changes: 5, slowest: 6, "turned over")
    }
    @Test(arguments: [0.4, 1.6]) func `two screens showing the same thing aren't mixed up`(y: Double) {
        check(run(TestScreen.page(screen: 1), TestScreen.page(screen: 2, height: 414)) { _ in .init(x: 0.55, y: y) }, changes: 1, slowest: 8, "alike, aimed at \(y)")
    }
    @Test func `with a third screen out of sight, the first answer is still right`() {
        check(run(TestScreen.page(screen: 1), TestScreen.page(screen: 2, height: 414), third: laptopTwin) { _ in .init(x: 0.55, y: 1.6) }, changes: 1, slowest: 8, "three screens")
    }
    private var laptopTwin: ScreenPicture { TestScreen.list(screen: 3, height: 360) }
    /// The same wallpaper on two screens of the same shape. Only the marks can tell which is which.
    @Test(arguments: ScreenMarks.allCases.filter { $0 != .none }) func `two screens showing exactly the same wait for the marks`(marks: ScreenMarks) {
        let got = Box<[AimReading]>([]), w = AimWorker(board: .init(lens: -0.1489, upsideDown: false), onOutput: { o in got.change { $0.append(o.reading) } }); var t = 0.0
        w.use(screens: [1, 2])
        let scale = marks == .edges ? 0.70 : 1.0
        func look(_ n: Int, marked: Bool) -> [AimReading] {
            w.use(marks: marks, scale: scale, visible: marked)
            let a = TestScreen.page(screen: 1, time: t), b = TestScreen.page(screen: 2, time: t), from = got.value.count
            let seen = marked ? (a.with(marks, number: 0, scale: scale), b.with(marks, number: 1, scale: scale)) : (a, b); w.push(seen.0); w.push(seen.1)
            let picture = Scene().draw(seen.0, .init(x: 0.55, y: 1.65), others: [Scene.Other(seen.1, x: 0.1, y: 1.25, z: -0.3, size: 1, lean: 0.2)])
            for _ in 0..<n { w.queue.sync { w.process(picture, width: 640, height: 480, stride: 640, time: t) }; t += 1 / 60.0 }
            return Array(got.value[from...])
        }
        func wrong(_ r: AimReading) -> Bool { r.trusted && r.isOnScreen && r.screen != 2 }
        let before = look(40, marked: false); #expect(!before.contains(where: wrong)); #expect(before.last?.trusted == false && before.last?.plainScore == 0, "has to ask for marks")
        let after = look(30, marked: true); #expect(!after.contains(where: wrong)); #expect(after.dropFirst(6).allSatisfy { $0.trusted && $0.screen == 2 })
        // Once they've settled it, it doesn't need them any more.
        let later = look(60, marked: false); #expect(later.dropFirst(6).allSatisfy { $0.trusted && $0.screen == 2 && $0.plainScore > 0.65 })
    }
    @Test func `screens count as alike only when they show the same thing`() {
        let page = TestScreen.page(), plain = ScreenPicture(width: 640, height: 360, luma: [UInt8](repeating: 200, count: 640 * 360), time: 0)
        #expect(page.looksLike(page) && plain.looksLike(plain)); #expect(page.looksLike(page.with(.codes)))
        #expect(!page.looksLike(TestScreen.list()) && !page.looksLike(plain) && !plain.looksLike(page) && !TestScreen.page(dark: true).looksLike(page))
    }
    @Test func `going between two screens showing the same thing`() {
        check(run(TestScreen.page(screen: 1), TestScreen.page(screen: 2, height: 414), frames: 180) { .init(x: 0.55, y: 1.0 - 0.75 * cos(Double($0) / 90 * 2 * .pi)) }, changes: 5, slowest: 10, "alike, there and back")
    }
    @Test func `a second screen that's out of sight costs next to nothing`() {
        let all = run(monitor, laptop, frames: 120, hideSecond: true) { let a = Double($0) / 60 * 2; return .init(x: 0.5 + 0.4 * cos(a), y: 0.5 + 0.4 * sin(a)) }
        #expect(all.filter(\.r.trusted).count > 113); #expect(all.allSatisfy { !$0.r.trusted || $0.r.screen == 1 })
        let usual = all.map(\.cost).sorted()[60], slow = all.indices.filter { all[$0].cost > usual * 2 }
        print("out of sight: usual \(usual) ms, slow pictures \(slow.map { "\($0): \(Int(all[$0].cost))" })")
        #expect(slow.count <= 8)
    }
    @Test func `only the chosen screen counts when one is chosen`() {
        let got = Box<[AimReading]>([]), w = AimWorker(board: .init(lens: -0.1489, upsideDown: false), onOutput: { o in got.change { $0.append(o.reading) } })
        let other = Scene.Other(laptop, x: 0.1, y: 1.05, z: -0.35, size: 0.62, lean: 0.35), picture = Scene().draw(monitor, .init(x: 0.55, y: 1.6), others: [other]); var t = 0.0
        func look() { for _ in 0..<12 { w.queue.sync { w.process(picture, width: 640, height: 480, stride: 640, time: t) }; t += 1 / 60.0 } }
        w.push(monitor); w.push(laptop); look(); #expect(got.value.last?.screen == 2 && got.value.last?.trusted == true)
        w.use(screens: [1]); w.push(laptop); look(); #expect(got.value.last.map { !$0.trusted || $0.screen == 1 && !$0.isOnScreen } == true)
        w.use(screens: [1, 2]); w.push(laptop); look(); #expect(got.value.last?.screen == 2 && got.value.last?.trusted == true)
    }
    @Test func `a recording keeps both screens, even if they never change`() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".lgrec"); defer { try? FileManager.default.removeItem(at: file) }
        let rec = try Recorder(file: file, info: .init(lens: -0.1489, upsideDown: false, boreX: 0, boreY: 0, camera: "test", exposure: 78))
        let w = AimWorker(board: .init(lens: -0.1489, upsideDown: false), onOutput: { _ in }), picture = Scene().draw(monitor, .init()); w.push(monitor); w.push(laptop)
        func look(_ t: Double) { w.queue.sync { w.process(picture, width: 640, height: 480, stride: 640, time: t) } }
        look(0); w.record(to: rec); look(1); look(2); #expect(try await rec.finish() == 0)
        var reader = try RecordingReader(file: file), screens: [[UInt8]] = []; while let p = try reader.next() { if case .screen(let s) = p { #expect(Int(s.screen) == screens.count); screens.append(s.luma) } }
        #expect(screens == [monitor.luma, laptop.luma])
    }
}

@Suite(.serialized) struct Aiming {
    /// Runs a sweep and returns the misses, in percent of the screen's width.
    func sweep(screen: ScreenPicture, really: ScreenPicture? = nil, marks: ScreenMarks = .none, board: CameraBoard = .init(lens: -0.1489, upsideDown: false), bore: (Double, Double) = (0, 0), frames: Int = 60,
               _ pose: (Int) -> Scene.Pose) async -> (misses: [Double], cost: Double) {
        let got = Box<[AimReading]>([]); let w = AimWorker(board: board, onOutput: { o in got.change { $0.append(o.reading) } })
        w.configure(board: board, boreX: bore.0, boreY: bore.1); w.use(marks: marks); w.push(screen)
        for i in 0..<frames {
            var p = Scene().draw(really ?? screen, pose(i), seed: UInt64(i + 1)); if board.upsideDown { p.reverse() }
            w.queue.sync { w.process(p, width: 640, height: 480, stride: 640, time: Double(i) / 60) }
        }
        let r = got.value; let ok = r.enumerated().filter { $0.element.trusted }
        return (ok.map { i, r in 100 * hypot(r.x - pose(i).x, (r.y - pose(i).y) * Double(screen.height) / Double(screen.width)) }, r.dropFirst(2).map(\.cost).reduce(0, +) / Double(max(r.count - 2, 1)))
    }
    @Test func `follows a moving gun closely`() async {
        let r = await sweep(screen: TestScreen.page()) { let a = Double($0) / 60 * 2; return .init(x: 0.5 + 0.4 * cos(a), y: 0.5 + 0.4 * sin(a), fromX: 0.7, roll: 0.1 * sin(a)) }
        print("simulated sweep: \(r.misses.count) of 60 trusted, worst \(r.misses.max() ?? -1)%, \(r.cost) ms a picture")
        #expect(r.misses.count > 55); #expect((r.misses.max() ?? 99) < 0.5)
    }
    @Test func `an upside down camera gives the same answer`() async {
        let r = await sweep(screen: TestScreen.page(), board: .init(lens: -0.1489, upsideDown: true), frames: 10) { _ in .init(x: 0.3, y: 0.7) }
        #expect(r.misses.count > 7); #expect((r.misses.max() ?? 99) < 0.5)
    }
    @Test(arguments: [-170, -90, -45, 60, 120, 180]) func `finds the screen with the gun turned any way`(degrees: Int) async {
        let r = await sweep(screen: TestScreen.page(), frames: 8) { _ in .init(x: 0.7, y: 0.4, roll: Double(degrees) * .pi / 180) }
        #expect(r.misses.count >= 5); #expect((r.misses.max() ?? 99) < 0.5)
    }
    @Test func `finds the screen from close up, aimed at a corner, nearly upside down`() async {
        let r = await sweep(screen: TestScreen.page(), frames: 8) { _ in .init(x: 0.95, y: 0.9, distance: 2.8, roll: .pi * 0.9) }
        #expect(r.misses.count >= 4); #expect((r.misses.max() ?? 99) < 0.5)
    }
    @Test func `keeps hold while the gun rolls right round`() async {
        let r = await sweep(screen: TestScreen.page(), frames: 120) { .init(x: 0.6, y: 0.4, roll: Double($0) / 120 * 2 * .pi) }
        #expect(r.misses.count > 115); #expect((r.misses.max() ?? 99) < 0.5)
    }
    @Test func `a plain page that looks the same both ways counts as upright`() async {
        let plain = ScreenPicture(width: 640, height: 360, luma: [UInt8](repeating: 200, count: 640 * 360), time: 0)
        let r = await sweep(screen: plain, frames: 8) { _ in .init(x: 0.3, y: 0.7) }
        #expect(r.misses.count >= 4); #expect((r.misses.max() ?? 99) < 1)
    }
    @Test func `sights lined up once stay lined up, even upside down`() async {
        let screen = TestScreen.page(), got = Box<[AimReading]>([]), w = AimWorker(board: .init(lens: -0.1489, upsideDown: false), onOutput: { o in got.change { $0.append(o.reading) } })
        var t = 0.0
        func look(_ p: Scene.Pose) -> AimReading? {
            let picture = Scene().draw(screen, p); w.push(screen)
            for _ in 0..<6 { w.queue.sync { w.process(picture, width: 640, height: 480, stride: 640, time: t) }; t += 1 / 60.0 }
            return got.value.last
        }
        // The sights are on the middle of the screen while the camera looks below and beside it.
        let first = look(.init(x: 0.53, y: 0.62)), spot = first?.middle
        #expect(abs((first?.y ?? 0) - 0.62) < 0.005); #expect((spot?.y ?? 0) < -0.03)
        w.configure(board: .init(lens: -0.1489, upsideDown: false), boreX: Double(spot?.x ?? 0), boreY: Double(spot?.y ?? 0))
        for p in [Scene.Pose(x: 0.53, y: 0.62), .init(x: 0.47, y: 0.38, roll: .pi)] {
            let r = look(p); #expect(r?.trusted == true); #expect(abs((r?.x ?? 9) - 0.5) < 0.006 && abs((r?.y ?? 9) - 0.5) < 0.006, "\(r?.x ?? -1), \(r?.y ?? -1)")
        }
    }
    @Test(arguments: ScreenMarks.allCases.filter { $0 != .none }) func `marks rescue a black screen`(marks: ScreenMarks) async {
        let screen = TestScreen.page(dark: true).with(marks)
        let r = await sweep(screen: screen, marks: marks, frames: 20) { _ in .init(x: 0.4, y: 0.4, roll: 0.05) }
        #expect(r.misses.count > 15); #expect((r.misses.max() ?? 99) < 0.5)
    }
    /// A window with bars, or a row of lamps, can look like two or three marks. They only count if what's round them fits as well.
    /// Codes don't need this: nothing else reads like one.
    @Test(arguments: [(ScreenMarks.targets, 0.9), (.boxes, 0.1)]) func `a few things that look like marks aren't enough on their own`(marks: ScreenMarks, y: Double) async {
        let page = TestScreen.page().with(marks), wall = ScreenPicture(width: 640, height: 360, luma: [UInt8](repeating: 120, count: 640 * 360), time: 0).with(marks)
        let real = await sweep(screen: page, marks: marks, frames: 12) { _ in .init(x: -0.5, y: y, distance: 2.2) }; #expect(real.misses.count > 8)
        let fake = await sweep(screen: page, really: wall, marks: marks, frames: 12) { _ in .init(x: -0.5, y: y, distance: 2.2) }; #expect(fake.misses.isEmpty)
    }
    @Test func `camera to gun, all the way through`() async {
        let r = await Rig(GunSettings()); let brain = r.brain.value!
        let w = AimWorker(board: .init(lens: -0.1489, upsideDown: false), onOutput: { brain.handle($0.reading) }); w.push(TestScreen.page())
        let picture = Scene().draw(TestScreen.page(), .init(x: 0.7, y: 0.3))
        for i in 0..<20 { w.queue.sync { w.process(picture, width: 640, height: 480, stride: 640, time: Double(i) / 60) }; try? await Task.sleep(for: .milliseconds(16)) }
        #expect(await wait { let p = r.gun.state.positions.last!; return abs(p.x - 0.7) < 0.005 && abs(p.y - 0.3) < 0.008 }); r.gun.unplug()
    }
    @Test func `a recording plays back exactly`() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".lgrec"); defer { try? FileManager.default.removeItem(at: file) }
        let info = RecordingInfo(lens: -0.1489, upsideDown: false, boreX: 0, boreY: 0, camera: "test", exposure: 78), rec = try Recorder(file: file, info: info)
        let w = AimWorker(board: .init(lens: -0.1489, upsideDown: false), onOutput: { _ in }), screen = TestScreen.page(), picture = Scene().draw(screen, .init())
        w.record(to: rec); w.push(screen); w.push(screen)
        for i in 0..<5 { w.queue.sync { w.process(picture, width: 640, height: 480, stride: 640, time: Double(i)) } }
        #expect(try await rec.finish() == 0)
        var reader = try RecordingReader(file: file), cameras = 0, screens = 0; #expect(reader.info == info)
        while let p = try reader.next() { switch p { case .camera(let l, _, _, let t): #expect(l == picture); #expect(t == Double(cameras)); cameras += 1; case .screen(let s): #expect(s.luma == screen.luma); screens += 1 } }
        #expect(cameras == 5); #expect(screens == 1)
    }
    /// Makes a file for trying `aimreplay` on. Runs only when LIGHTGUN_SAMPLE says where to put it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LIGHTGUN_SAMPLE"] != nil)) func `make a sample recording`() async throws {
        let file = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LIGHTGUN_SAMPLE"]!)
        let rec = try Recorder(file: file, info: .init(lens: -0.1489, upsideDown: false, boreX: 0, boreY: 0, camera: "made up", exposure: 78))
        let w = AimWorker(board: .init(lens: -0.1489, upsideDown: false), onOutput: { _ in }), screen = TestScreen.page()
        w.record(to: rec); w.push(screen)
        for i in 0..<120 {
            let a = Double(i) / 30, p = Scene().draw(screen, .init(x: 0.5 + 0.4 * cos(a), y: 0.5 + 0.4 * sin(a)), seed: UInt64(i + 1))
            w.queue.sync { w.process(p, width: 640, height: 480, stride: 640, time: Double(i) / 60) }
        }
        #expect(try await rec.finish() == 0)
    }
}

extension ScreenPicture {
    /// The same picture with marks drawn on it.
    func with(_ marks: ScreenMarks, number: Int = 0, scale: Double = 1) -> ScreenPicture {
        var p = luma
        for b in marks.blocks(width: width, height: height, number: number, scale: scale) { for y in b.y..<(b.y + b.height) { for x in b.x..<(b.x + b.width) { p[y * width + x] = b.white ? 255 : 0 } } }
        return ScreenPicture(screen: screen, width: width, height: height, luma: p, time: time)
    }
}

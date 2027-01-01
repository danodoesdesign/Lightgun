import AppKit
import LightgunCore
import MetalKit
import Simulation
import SwiftUI
import Testing
@testable import Lightgun
@testable import LightgunModel

/// The two virtual serial ports speak the normal device protocol. Tests
/// deliver mouse events to the view itself and never to the global queue.
@MainActor @Suite(.serialized) struct DeviceTests {
    private static let slots: [(GunButton, UInt8, UInt8)] = [
        (.trigger, 1, 0), (.pump, 2, 0), (.frontLeft, 4, 0), (.frontRight, 8, 0),
        (.rearLeft, 16, 0), (.rearRight, 32, 0), (.up, 0, 1), (.down, 0, 2),
        (.left, 0, 4), (.right, 0, 8),
    ]

    private func waitFor(_ check: () -> Bool, seconds: Double = 2) async -> Bool {
        let end = hostTime() + seconds
        while !check(), hostTime() < end {
            try? await Task.sleep(for: .milliseconds(12))
        }
        return check()
    }

    @Test func markPreviewIsTemporaryAndShared() async {
        _ = NSApplication.shared
        let model = AppModel(simulated: true)
        let original = model.settings.guns
        model.settings.showMarks = .always
        model.useSmallMarks()
        let settings = model.settings
        #expect(settings.marks == .edges && settings.markScale == 0.70)
        #expect(settings.showMarks == .whenNeeded && settings.guns == original)
        model.previewMarks(true)
        #expect(model.previewingMarks && model.settings == settings)
        model.previewMarks(false)
        #expect(!model.previewingMarks && model.settings == settings)
        model.previewMarks(true)
        model.settings.marks = .none
        #expect(!model.previewingMarks)
        await model.shutDown()
    }

    @Test func twoPlacesRememberIdentityAndSeparateCrosshairs() async throws {
        _ = NSApplication.shared
        let model = AppModel(simulated: true)
        let a = model.guns[0], b = model.guns[1]
        let ready = await waitFor({ a.modelActive && b.modelActive && a.reading.trusted && b.reading.trusted }, seconds: 6)
        #expect(ready)
        #expect(DevicePlace.list(model).map(\.name) == ["Gun 1", "Gun 2"])
        let saved = a.settings.forGun
        a.crosshair = .dot
        a.settings.crosshairScale = 0.4
        b.crosshair = .brackets
        a.showShots = true
        b.showShots = false
        #expect(a.settings.forGun == saved)
        #expect(a.showShots && !b.showShots)
        #expect(a.settings.crosshairScale == 0.4 && b.settings.crosshairScale == 1)
        #expect(model.settings.guns[a.key]?.crosshairOverride == .dot)
        #expect(model.settings.guns[b.key]?.crosshairOverride == .brackets)
        let separate = await waitFor { model.overlay.shown(a.key)?.design == .dot && model.overlay.shown(b.key)?.design == .brackets }
        #expect(separate)
        a.crosshair = .none
        #expect(model.overlay.shown(a.key) == nil)
        #expect(model.overlay.shown(b.key)?.design == .brackets)
        a.settings.name = "Zebra"
        b.settings.name = "Alpha"
        a.settings.on = false
        #expect(!a.modelActive && b.modelActive)
        #expect(DevicePlace.list(model).first?.gun === a)
        model.disconnectPretend(a)
        let places = DevicePlace.list(model)
        #expect(places.count == 2 && places[0].gun == nil && places[1].gun === b)
        #expect(places.map(\.name) == ["Zebra", "Alpha"])
        await model.shutDown()
        let empty = DevicePlace.list(model)
        #expect(empty.count == 2 && empty.allSatisfy { $0.gun == nil })
    }

    @Test func photoShuttersStayWithTheirGunAndRestoreTracking() async throws {
        _ = NSApplication.shared
        let model = AppModel(simulated: true)
        let a = model.guns[0], b = model.guns[1]
        let ready = await waitFor({ a.canEnterBooth && b.canEnterBooth }, seconds: 6)
        #expect(ready)
        let ca = try #require(a.camera as? SimulatedCamera)
        let cb = try #require(b.camera as? SimulatedCamera)
        a.settings.autoExposure = false
        a.settings.exposure = 39
        b.settings.autoExposure = false
        b.settings.exposure = 83
        a.useBooth(true)
        let active = await waitFor({ a.shutterReady && a.rate > 0 }, seconds: 5)
        #expect(active)
        let before = a.settings.forGun
        a.settings.photoExposure = 114
        let applied = await waitFor { ca.exposure == 114 && cb.exposure == 83 }
        #expect(applied && a.shutterReady && b.aims && a.settings.forGun == before)
        #expect(model.settings.guns[a.key]?.photoExposure == 114)
        #expect(b.settings.photoExposure == nil && !a.settings.autoExposure)
        a.settings.photoExposure = 166
        a.useBooth(false)
        b.useBooth(true)
        b.settings.photoExposure = 55
        let restored = await waitFor({ b.shutterReady && ca.exposure == 39 && cb.exposure == 55 }, seconds: 5)
        #expect(restored && a.aims && !a.inBooth)
        a.settings.mode = .photos
        let persistent = await waitFor({ ca.exposure == 166 && a.picture != nil }, seconds: 4)
        #expect(persistent && cb.exposure == 55)
        b.settings.photoExposure = nil
        let resumed = await waitFor { cb.exposure != 55 && b.settings.photoExposure == nil }
        #expect(resumed && ca.exposure == 166)
        b.useBooth(false)
        a.settings.mode = .pointerOnClick
        let aiming = await waitFor({ ca.exposure == 39 && cb.exposure == 83 && a.aims && b.aims }, seconds: 5)
        #expect(aiming)
        await model.shutDown()
    }

    @Test func cameraWindowRestoresOnlyTheSelectedGun() async throws {
        _ = NSApplication.shared
        let model = AppModel(simulated: true)
        let a = model.guns[0], b = model.guns[1]
        let ready = await waitFor({ a.canEnterBooth && b.canEnterBooth }, seconds: 6)
        #expect(ready)
        a.settings.mode = .pointerOnClick
        let saved = a.settings
        let other = b.settings
        a.useBooth(true)
        let live = await waitFor({ a.shutterReady }, seconds: 4)
        #expect(live && a.takesPhotos && !a.aims && !a.clicksFromApp)
        #expect(a.settings == saved && model.settings.guns[a.key] == saved)
        #expect(!b.inBooth && b.aims && b.settings == other)
        #expect(model.pretendState(0).joystick)
        #expect(model.pretendState(0).map[100] == 0)
        a.capturePhoto()
        let first = await waitFor { a.lastPhoto != nil }
        #expect(first)
        await model.pressPretend(0, 1)
        let two = await waitFor { a.recentPhotos.count == 2 }
        #expect(two)
        #expect(Set(a.recentPhotos.map(\.file)).count == 2)
        #expect(a.recentPhotos.allSatisfy { $0.image.width == 640 && $0.image.height == 480 })
        for p in a.recentPhotos where p.file.path.hasPrefix(model.folder.path + "/") {
            try? FileManager.default.removeItem(at: p.file)
        }
        a.useBooth(false)
        let back = await waitFor({ a.reading.trusted && a.state == .ready && a.clicksFromApp }, seconds: 4)
        #expect(back && !a.inBooth && a.aims && a.settings == saved)
        #expect(b.settings == other)
        b.settings.mode = .photos
        b.useBooth(true)
        b.useBooth(false)
        #expect(b.takesPhotos && !b.inBooth && b.settings.mode == .photos)
        b.settings.on = false
        b.useBooth(true)
        #expect(!b.inBooth && !b.takesPhotos)
        a.useBooth(true)
        model.disconnectPretend(a)
        #expect(!a.inBooth && model.settings.guns[a.key] == saved)
        await model.shutDown()
    }

    @Test func simultaneousSerialReports() async throws {
        _ = NSApplication.shared
        let model = AppModel(simulated: true)
        let guns = model.guns
        let connected = await waitFor({ guns.count == 2 && guns.allSatisfy { $0.state == .ready } }, seconds: 6)
        guard connected else {
            await model.shutDown()
            Issue.record("Failed to connect the simulated devices")
            return
        }
        #expect(guns.map(\.settings.name) == ["Gun 1", "Gun 2"])
        #expect(guns.map(\.settings.colour) == [1, 0])
        #expect(model.granted.isEmpty)
        #expect(Set(Self.slots.map(\.0)) == Set(GunButton.allCases))
        for (left, right) in zip(Self.slots, Self.slots.reversed()) {
            model.holdPretend(0, left.1, left.2)
            model.holdPretend(1, right.1, right.2)
            let both = await waitFor { guns[0].inputs.held == [left.0] && guns[1].inputs.held == [right.0] }
            #expect(both, "\(left.0.title) and \(right.0.title) did not appear independently")
            model.holdPretend(0, 0)
            let release = await waitFor { guns[0].down.isEmpty && guns[1].down == [right.0] }
            #expect(release)
        }
        model.holdPretend(0, 0b00100011)
        model.holdPretend(1, 0b00000100, 1)
        let multiple = await waitFor {
            guns[0].down == [.trigger, .pump, .rearRight] && guns[1].down == [.frontLeft, .up]
        }
        #expect(multiple)
        #expect(guns[0].inputs.description == "Trigger + Pump + Rear right")
        #expect(guns[1].inputs.description == "Front left + D-pad up")
        model.holdPretend(0, 0)
        model.holdPretend(1, 0)
        let released = await waitFor { guns.allSatisfy { $0.down.isEmpty } }
        #expect(released)
        for i in [0, 1] { #expect(!model.pretendState(i).kickEverOn) }
        await model.shutDown()
        #expect(guns.allSatisfy { $0.down.isEmpty })
    }

    @Test func demoStopsAndReleasesBothGuns() async {
        _ = NSApplication.shared
        let model = AppModel(simulated: true)
        let connected = await waitFor({ model.guns.allSatisfy { $0.state == .ready } }, seconds: 6)
        #expect(connected)
        model.guns[0].learnButtons(true)
        model.toggleDemo()
        #expect(!model.demoRunning)
        model.guns[0].learnButtons(false)
        #expect(!model.canPlayDemo)
        let ready = await waitFor { model.canPlayDemo }
        #expect(ready)
        model.toggleDemo()
        let started = await waitFor { model.guns[0].down == [.trigger] && model.guns[1].down == [.pump] }
        #expect(started)
        model.stopDemo()
        let stopped = await waitFor { model.guns.allSatisfy { $0.down.isEmpty } }
        #expect(stopped)
        try? await Task.sleep(for: .milliseconds(1150))
        #expect(!model.demoRunning)
        #expect(model.guns.allSatisfy { $0.down.isEmpty })
        model.toggleDemo()
        let restarted = await waitFor { model.guns[0].down == [.trigger] && model.guns[1].down == [.pump] }
        #expect(restarted)
        model.guns[1].settings.mode = .controller
        #expect(!model.demoRunning && !model.canPlayDemo)
        let readyAgain = await waitFor({ model.canPlayDemo && model.guns.allSatisfy { $0.down.isEmpty } }, seconds: 4)
        #expect(readyAgain)
        await model.shutDown()
    }

    @Test func cameraPreviewWorkFollowsVisibility() async {
        _ = NSApplication.shared
        let model = AppModel(simulated: true)
        let gun = model.guns[1]
        let ready = await waitFor({ gun.state == .ready && gun.cameraRunning }, seconds: 6)
        #expect(ready)
        #expect(gun.picture == nil)
        gun.settings.mode = .controller
        #expect(!gun.needsScreen)
        gun.watch(true)
        #expect(gun.needsScreen)
        let preview = await waitFor { gun.picture != nil && gun.pictureReading.corners.count == 4 }
        #expect(preview)
        gun.watch(false)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(gun.picture == nil)
        #expect(!gun.needsScreen)
        gun.settings.mode = .aim
        let aiming = await waitFor({ gun.cameraRunning && gun.aims && gun.reading.trusted }, seconds: 4)
        #expect(aiming)
        #expect(gun.picture == nil)
        await model.shutDown()
    }

    @Test func previewAndLiveInputsAreIndependent() async {
        let control = ModelControls()
        var motion = ModelMotion(), input = GunInputs()
        input.report([.up])
        control.tryButton(.pump)
        #expect(control.preview == .pump)
        control.tryButton(.frontRight)
        #expect(!control.playing)
        #expect(control.preview == .frontRight)
        motion.report(input, preview: control.preview, visible: true)
        for _ in 0..<10 { _ = motion.step(1 / 60) }
        #expect(motion.pose.levels[GunButton.up.rawValue] == 1)
        #expect(motion.pose.levels[GunButton.frontRight.rawValue] == 1)
        let released = await waitFor { control.preview == nil }
        #expect(released)
        motion.report(input, preview: control.preview, visible: true)
        for _ in 0..<10 { _ = motion.step(1 / 60) }
        #expect(motion.pose.levels[GunButton.up.rawValue] == 1)
        #expect(motion.pose.levels[GunButton.frontRight.rawValue] == 0)
    }

    // Explicitly opt in to this check on a Mac with an unlocked desktop.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LIGHTGUN_VERIFY_WINDOWS"] == "1"))
    func inWindow() async throws {
        _ = NSApplication.shared
        let model = AppModel(simulated: true)
        do { try await exerciseViewer(model) }
        catch { await model.shutDown(); throw error }
        await model.shutDown()
    }

    private func exerciseViewer(_ model: AppModel) async throws {
        let ready = await waitFor({ model.guns.allSatisfy { $0.state == .ready } }, seconds: 6)
        try #require(ready)
        let gun = model.guns[0]
        let controls = ModelControls()
        var selections = 0
        let stage = DeviceStage(gun: gun, colour: 1, controls: controls, select: { selections += 1 })
            .frame(width: 480, height: 388).background(.background)
        let host = NSHostingView(rootView: stage)
        // Swift Testing has no NSApplication.run to deliver occlusion
        // notifications. Drive just that signal with order-in/order-out.
        final class ViewerWindow: NSWindow {
            override var occlusionState: NSWindow.OcclusionState { isVisible ? .visible : [] }
            func setPresented(_ visible: Bool) {
                if visible { orderFrontRegardless() } else { orderOut(nil) }
                NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
            }
        }
        let window = ViewerWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 388),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Lightgun Preview"
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.center()
        window.setPresented(true)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        func findCanvas(_ view: NSView) -> ModelCanvas? {
            if let v = view as? ModelCanvas { return v }
            for child in view.subviews {
                if let v = findCanvas(child) { return v }
            }
            return nil
        }
        let draws = await waitFor({ findCanvas(host)?.hasDrawn == true }, seconds: 5)
        let view = try #require(findCanvas(host))
        try #require(draws, "Visible \(window.isVisible), occlusion \(window.occlusionState.rawValue), canvas \(view.visibleRect), GPU \(view.device?.name ?? "none"), active \(view.isAnimating), failed \(controls.unavailable)")
        controls.face(right: false)
        let atRest = await waitFor { !view.motion.playing && !view.isAnimating }
        try #require(atRest)
        let pose = view.motion.pose
        let cam = ModelCamera(pose: pose, size: view.bounds.size)
        func event(_ kind: NSEvent.EventType, at p: CGPoint) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: kind, location: view.convert(p, to: nil),
                                                 modifierFlags: [], timestamp: hostTime(), windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else {
                throw CocoaError(.coderInvalidValue)
            }
            return event
        }
        let trigger = cam.project([32,-4,4.7])
        let local = host.convert(trigger, from: view)
        #expect(host.hitTest(local) === view)
        view.mouseMoved(with: try event(.mouseMoved, at: trigger))
        #expect(controls.hovered == .trigger)
        view.mouseMoved(with: try event(.mouseMoved, at: .zero))
        #expect(controls.hovered == nil)
        let steps = model.pretendPointer?.steps.count
        let before = gun.settings
        view.mouseDown(with: try event(.leftMouseDown, at: trigger))
        #expect(controls.preview == .trigger)
        let held = await waitFor { view.motion.pose.levels[GunButton.trigger.rawValue] == 1 && !view.isAnimating }
        #expect(held)
        view.mouseUp(with: try event(.leftMouseUp, at: trigger))
        let up = await waitFor { view.motion.pose.levels[GunButton.trigger.rawValue] == 0 && !view.isAnimating }
        #expect(up)
        #expect(gun.down.isEmpty)
        #expect(gun.settings == before)
        #expect(model.pretendPointer?.steps.count == steps)
        #expect(model.pretendState(0).kicksAsked == 0)

        view.mouseEntered(with: try event(.mouseMoved, at: trigger))
        view.mouseDown(with: try event(.leftMouseDown, at: trigger))
        #expect(controls.hovered == .trigger && controls.preview == .trigger)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(controls.hovered == nil && controls.preview == nil)
        #expect(!view.motion.hovering)
        let settled = await waitFor { view.motion.pose.levels[GunButton.trigger.rawValue] == 0 && !view.isAnimating }
        #expect(settled)

        let drag = CGPoint(x: trigger.x - 70, y: trigger.y - 50)
        view.mouseDown(with: try event(.leftMouseDown, at: trigger))
        view.mouseDragged(with: try event(.leftMouseDragged, at: drag))
        view.mouseUp(with: try event(.leftMouseUp, at: drag))
        #expect(controls.preview == nil)
        #expect(!controls.playing)
        #expect(view.motion.pose.orientation != pose.orientation)
        let manual = view.motion.pose.orientation
        model.holdPretend(0, 2)
        model.holdPretend(1, 1)
        let pumped = await waitFor {
            view.motion.pose.levels[GunButton.pump.rawValue] == 1
            && view.motion.pose.levels[GunButton.trigger.rawValue] == 0 && !view.isAnimating
        }
        #expect(pumped)
        #expect(view.motion.pose.orientation == manual)
        #expect(model.guns[1].down == [.trigger])
        model.holdPretend(0, 0)
        model.holdPretend(1, 0)
        controls.playing = true
        let running = await waitFor { view.isAnimating }
        #expect(running)
        window.setPresented(false)
        let stopped = await waitFor { !view.isAnimating }
        #expect(stopped)
        try? await Task.sleep(for: .milliseconds(80))
        model.holdPretend(0, 1)
        let fresh = await waitFor { gun.down.contains(.trigger) }
        #expect(fresh)
        #expect(!view.isAnimating)
        window.setPresented(true)
        let awake = await waitFor { view.motion.pose.levels[GunButton.trigger.rawValue] == 1 }
        #expect(awake)
        model.holdPretend(0, 0)
        let restarted = await waitFor { view.isAnimating && view.motion.pose.levels[GunButton.trigger.rawValue] == 0 }
        #expect(restarted)
        #expect(selections == 0, "Model presses and drag gestures must not open configuration")
        let clear = CGPoint(x: 8, y: 8)
        view.mouseDown(with: try event(.leftMouseDown, at: clear))
        view.mouseUp(with: try event(.leftMouseUp, at: clear))
        #expect(selections == 1)
        gun.settings.on = false
        let grey = await waitFor { findCanvas(host)?.hasDrawn == true && findCanvas(host)?.isAnimating == false }
        #expect(grey)
        let inactive = try #require(findCanvas(host))
        #expect(!inactive.motion.playing)
        let poseAtRest = inactive.motion.pose.orientation
        try? await Task.sleep(for: .milliseconds(140))
        #expect(inactive.motion.pose.orientation == poseAtRest)
        gun.settings.on = true
        let reconnected = await waitFor({ findCanvas(host)?.isAnimating == true }, seconds: 4)
        #expect(reconnected)
    }
}

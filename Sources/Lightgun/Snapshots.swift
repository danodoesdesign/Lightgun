import AppKit
import Carbon.HIToolbox
import LightgunCore
import Simulation
import SwiftUI

/// Draws Lightgun Preview’s windows into pictures without putting anything on screen. The parts don't depend on each other, so they can run side by side:
/// pages, devices, booth, click, photos, drawings, sights and shots. With none named it does them all.
@MainActor enum Snapshots {
    static func run(into folder: URL, parts: Set<String>) {
        func wants(_ part: String) -> Bool { parts.isEmpty || parts.contains(part) }
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
        let model = AppModel(simulated: true); model.overlay.hidesCrosshairs = true; model.viewfinders.isHidden = true; model.settings.marks = .none
        Task {
            try? await Task.sleep(for: .seconds(3))
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let size = NSSize(width: 1040, height: 674)
            let gun = model.guns[0]
            let pages: [(String, AnyView)] = [
                ("overview", AnyView(SettingsView(model: model))),
                ("window", AnyView(SettingsView(model: model, selection: gun.id))),
                ("aim", AnyView(SettingsView(model: model, selection: gun.id, tab: .aim))),
                ("camera", AnyView(SettingsView(model: model, selection: gun.id, tab: .camera))),
                ("kick", AnyView(SettingsView(model: model, selection: gun.id, tab: .kick))),
                ("crosshair", AnyView(SettingsView(model: model, selection: gun.id, tab: .crosshair))),
                ("screen", AnyView(GlobalSettings(model: model, page: .screen))),
                ("permissions", AnyView(GlobalSettings(model: model, page: .permissions))),
            ]
            @MainActor func capture(_ name: String, _ view: AnyView, size: NSSize, dark: Bool = false) async {
                let host = NSHostingView(rootView: view.environment(\.modelStills, true).environment(\.colorScheme, dark ? .dark : .light).frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), styleMask: [.titled], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = host; host.frame.size = size; host.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .seconds(0.55)); host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
                window.contentView = nil
            }
            for (name, view) in pages where wants("pages") {
                let size = ["screen", "permissions"].contains(name) ? NSSize(width: 620, height: 604) : size
                if name == "screen" { model.settings.marks = AppSettings().marks }     // what a new user sees, and the pretend guns don't need them
                await capture(name, view, size: size); model.settings.marks = .none
            }
            if wants("pages") {
                model.settings.marks = .edges
                model.settings.markScale = 0.70
                await capture("edge-marks", AnyView(GlobalSettings(model: model, page: .screen)),
                              size: NSSize(width: 620, height: 604))
                model.settings.marks = .none
                model.settings.markScale = 1
            }
            let g = model.guns[0]
            if wants("devices") {
                for (i, session) in model.guns.enumerated() {
                    session.settings.colour = 1 - i
                    session.settings.mode = .pointerOnClick
                    session.settings.pointerOnClick[.trigger].action = .click(i == 0 ? .left : .right)
                }
                try? await Task.sleep(for: .seconds(1.4))
                model.holdPretend(0, 0b0010_0011)
                model.holdPretend(1, 0b0000_0100, 1)
                try? await Task.sleep(for: .milliseconds(90))
                await capture("two-guns", AnyView(SettingsView(model: model)), size: size)
                await capture("buttons", AnyView(SettingsView(model: model, selection: g.id, tab: .buttons)), size: size, dark: true)
                print("live input: \(g.inputs.description) / \(model.guns[1].inputs.description)")
                model.holdPretend(0, 0); model.holdPretend(1, 0)
                await capture("gun", AnyView(SettingsView(model: model, selection: g.id)), size: size)
                await capture("compact", AnyView(SettingsView(model: model, selection: g.id)), size: NSSize(width: 880, height: 595))
                let offline = AppModel(simulated: true)
                try? await Task.sleep(for: .seconds(2.3))
                offline.disconnectPretend(offline.guns[0])
                await capture("one-gun", AnyView(SettingsView(model: offline)), size: size)
                await capture("one-inspector", AnyView(SettingsView(model: offline, selection: offline.guns[0].id)), size: size)
                await offline.shutDown()
                await capture("unplugged", AnyView(SettingsView(model: offline)), size: size, dark: true)
            }
            if wants("booth") {
                let mode = g.settings.mode
                g.useBooth(true)
                for _ in 0..<50 where !g.shutterReady { try? await Task.sleep(for: .milliseconds(100)) }
                g.capturePhoto()
                try? await Task.sleep(for: .milliseconds(400))
                await model.pressPretend(0, 1)
                try? await Task.sleep(for: .seconds(1.6))
                await capture("photo-booth", AnyView(SettingsView(model: model, cameraMode: true)), size: size)
                g.useBooth(true)
                g.settings.photoExposure = 39
                for _ in 0..<50 where !g.shutterReady || g.rate == 0 { try? await Task.sleep(for: .milliseconds(100)) }
                await capture("photo-manual", AnyView(SettingsView(model: model, cameraMode: true)), size: NSSize(width: 880, height: 595))
                g.settings.photoExposure = nil
                print("booth pictures \(g.photos), recent \(g.recentPhotos.count), other gun aiming \(model.guns[1].aims)")
                g.useBooth(false)
                for p in g.recentPhotos where p.file.path.hasPrefix(model.folder.path + "/") {
                    try? FileManager.default.removeItem(at: p.file)
                }
                try? await Task.sleep(for: .seconds(1.5))
                print("booth restored \(g.settings.mode == mode && !g.inBooth), trusted \(g.reading.trusted)")
            }
            if wants("click") {
            g.settings.mode = .pointerOnClick
            try? await Task.sleep(for: .seconds(1.2))
            await capture("gun-pointer-on-click", AnyView(SettingsView(model: model, selection: g.id)), size: size)
            let pocState = model.pretendState(0)
            print("pointer on click: \(g.status), joystick \(pocState.joystick), trigger map \(pocState.map[100] ?? 99), crosshair \(model.overlay.shown(g.key) != nil)")
            }
            // Two pictures, then back to aiming.
            if wants("photos") {
            g.settings.mode = .photos; try? await Task.sleep(for: .seconds(1.2))
            let camera = g.camera as? SimulatedCamera, trigger = model.pretendState(0).map[100] ?? 99
            await model.pressPretend(0, 1); try? await Task.sleep(for: .seconds(0.3)); await capture("viewfinder-taken", AnyView(Viewfinder(gun: g)), size: NSSize(width: 480, height: 360))
            let first = g.lastPhoto?.file; await model.pressPretend(0, 1); try? await Task.sleep(for: .seconds(0.4)); let second = g.lastPhoto?.file
            await capture("gun-photos", AnyView(SettingsView(model: model, selection: g.id, tab: .camera)), size: size)
            await capture("viewfinder", AnyView(Viewfinder(gun: g)), size: NSSize(width: 480, height: 360))
            let size = second.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.map { "\($0.width) by \($0.height), \($0.colorSpace?.model == .rgb ? "in colour" : "grey")" }
            print("pictures: \(g.status), took \(g.photos), files \(first?.lastPathComponent ?? "none"), \(second?.lastPathComponent ?? "none"), \(size ?? "unreadable"), both there \(first != second), trigger map \(trigger), exposure \(camera?.exposure.map(String.init) ?? "the camera’s own"), aims \(g.aims), trusted \(g.reading.trusted)")
            for f in [first, second].compactMap({ $0 }) { try? FileManager.default.removeItem(at: f) }
            g.settings.mode = .aim
            try? await Task.sleep(for: .seconds(1.2))
            print("after pictures: \(g.status), exposure \(camera?.exposure.map(String.init) ?? "the camera’s own"), aims \(g.aims)")
            }
            if wants("drawings") {
            for m in ScreenMarks.allCases where m != .none {
                let overlay = Overlay.drawing(size: CGSize(width: 1920, height: 1080), m, crosshairs: [((0.25, 0.2), .classic, .systemBlue), ((0.7, 0.6), .chevron, .systemRed)])
                try? overlay?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("overlay-\(m.rawValue).png"))
            }
            let target = Overlay.drawing(size: CGSize(width: 1920, height: 1080), .none, target: "Look down the sights at the red dot and pull the trigger. Shot 1 of 3. Any other button cancels.")
            try? target?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("target.png"))
            print("status: \(g.status), firmware \(g.info?.firmware ?? "-"), \(Int(g.rate)) pictures a second, score \(g.reading.score)")
            await crosshairs(model)
            }
            if wants("sights") {
            // Line up the sights with three shots, then start again and cancel with another button.
            model.overlay.hidesTarget = true
            @MainActor func ready() async { try? await Task.sleep(for: .seconds(0.2)); for _ in 0..<100 where g.state != .ready { try? await Task.sleep(for: .seconds(0.1)) } }
            g.lineUpSights(true); await ready()
            for _ in 0..<3 { try? await Task.sleep(for: .seconds(0.4)); await model.pressPretend(0, 1) }
            try? await Task.sleep(for: .seconds(0.3))
            print("three shots: \(g.sightResult ?? "nothing"), still lining up \(g.sighting != nil), sights \(g.settings.sightX), \(g.settings.sightY)")
            await ready(); let kept = g.settings; g.lineUpSights(true); await ready(); await model.pressPretend(0, 2); try? await Task.sleep(for: .seconds(0.3))
            print("other button: \(g.sightResult ?? "nothing"), still lining up \(g.sighting != nil), unchanged \(g.settings == kept)"); await ready(); print("after: \(g.status)")
            // Off and on, by the switch and by the shortcut.
            var pressed = 0; let key = GlobalKey { pressed += 1; model.turnGuns(on: !model.guns.contains { $0.settings.on }) }
            func press() { var e: EventRef?; CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &e); SendEventToEventTarget(e, GetApplicationEventTarget()) }
            g.settings.on = false; try? await Task.sleep(for: .seconds(0.3)); print("one off: \(model.guns.map { "\($0.settings.name) \($0.status), camera \($0.cameraRunning)" })"); await ready()
            press(); await ready(); print("shortcut \(key.works), pressed \(pressed): \(model.guns.map(\.status))")
            press(); await ready(); try? await Task.sleep(for: .seconds(2)); print("pressed \(pressed): \(model.guns.map { "\($0.status), \(Int($0.rate)) pictures a second" })")
            }
            if wants("shots") { await shots(model, into: folder) }
            await model.shutDown(); exit(0)
        }
        app.run()
    }

    /// Two guns firing close together in Pointer on click: what's on the screen during and after, first as it comes and then with each shot shown. Then a camera
    /// that stalls, someone using the mouse, and the guns turned off. What happened is kept in a file each, to draw it from.
    private static func shots(_ model: AppModel, into folder: URL) async {
        guard let mac = model.pretendPointer else { return }
        struct Moment: Encodable { var time: Double, crosshairs: [[Double]?], pointer: [Double], hidden: Bool, shots: [[Double]?] }
        final class Log { var all: [Moment] = [], playing = true }
        let guns = model.guns, size = model.screen?.frame.size ?? CGSize(width: 1, height: 1), start = hostTime()
        func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func across(_ p: CGPoint) -> [Double] { [p.x / size.width, 1 - p.y / size.height] }
        func now() -> Moment {
            Moment(time: hostTime() - start, crosshairs: guns.map { model.overlay.shown($0.key).map { across($0.at) } }, pointer: [mac.location!.x / 1920, mac.location!.y / 1080], hidden: mac.hides > 0,
                   shots: guns.map { model.overlay.shotShown($0.key).map { across($0.at) + [$0.age] } })
        }
        func fire(_ gap: Double) async { async let a: Void = model.pressPretend(0, 1); await pause(gap); async let b: Void = model.pressPretend(1, 1); _ = await (a, b) }
        func play(_ name: String) async -> [Moment] {
            let log = Log(); Task { while log.playing { log.all.append(now()); await pause(1 / 30) } }
            await pause(0.4); for gap in [0.02, 0.05, 0.1, 0.15, 0.25] { await fire(gap); await pause(0.85) }
            log.playing = false; try? JSONEncoder().encode(log.all).write(to: folder.appendingPathComponent("shots-\(name).json")); return log.all
        }
        func count(_ s: PretendMacPointer.Step) -> Int { mac.steps.filter { $0 == s }.count }
        func clicks(_ t: CGEventType) -> [CGPoint] { mac.steps.compactMap { if case .event(t, let p) = $0 { p } else { nil } } }
        for (i, g) in guns.enumerated() { g.settings.mode = .pointerOnClick; g.settings.colour = i; g.settings.pointerOnClick[.trigger].action = .click(i == 0 ? .left : .right) }
        await pause(1.5)
        let off = await play("off")
        print("as it comes: \(clicks(.leftMouseDown).count) left and \(clicks(.rightMouseDown).count) right clicks, starts with \(mac.steps.first.map { "\($0)" } ?? "nothing"), pointer hidden \(count(.hide)) and shown \(count(.show)) times, shots marked \(off.flatMap(\.shots).compactMap { $0 }.count)")
        model.settings.showShots = true; let on = await play("on"), marks = on.flatMap(\.shots).compactMap { $0 }
        print("shots shown: \(marks.count) sightings, oldest \(String(format: "%.2f", marks.map { $0[2] }.max() ?? 0)) s, both at once \(on.contains { !$0.shots.contains { $0 == nil } }), left at the end \(on.last!.shots.compactMap { $0 }.count), pointer still hidden \(count(.hide)) and shown \(count(.show)) times")
        model.settings.crosshair = .none; await pause(0.2); await fire(0.03); let m = now(), at = [clicks(.leftMouseDown).last!, clicks(.rightMouseDown).last!]
        let off1 = zip(m.shots, at).map { s, p in s.map { hypot($0[0] * 1920 - p.x, $0[1] * 1080 - p.y) } ?? 999 }; await pause(0.7)
        print("with no crosshair: drawn \(m.crosshairs.compactMap { $0 }.count), marks \(off1.map { String(format: "%.1f", $0) }) points from their clicks, left after \(now().shots.compactMap { $0 }.count)")
        model.settings.showShots = false; model.settings.crosshair = .classic; await pause(0.2); await fire(0.03); print("turned off again: marks \(now().shots.compactMap { $0 }.count)")
        let camera = guns[0].camera as? SimulatedCamera; camera?.stalled = true; await pause(0.3); let stalled = now().crosshairs.map { $0 != nil }; camera?.stalled = false; await pause(0.3)
        print("one camera stalls: crosshairs \(stalled), then \(now().crosshairs.map { $0 != nil })")
        mac.nudge(to: CGPoint(x: 5, y: 5)); await pause(0.2); let mouse = mac.hides; await fire(0.03); let again = mac.hides; model.turnGuns(on: false); await pause(0.3)
        print("the mouse moves: hidden \(mouse), next shots \(again), guns off \(mac.hides), crosshairs \(now().crosshairs.compactMap { $0 }.count)")
        // Each on white and on black, so it can be cut out.
        let both = [(0.0, 0), (0.5, 0), (0.0, 1), (0.5, 1)].map { x, i in (at: (x: x + 0.125 + Double(i) * 0.25, y: 0.5), colour: GunSession.colour(i)) }
        for (name, r) in [("crosshairs", Overlay.drawing(size: CGSize(width: 800, height: 200), .none, crosshairs: both.map { ($0.at, .classic, $0.colour) })), ("marks", Overlay.drawing(size: CGSize(width: 800, height: 200), .none, shots: both.map { ($0.at, $0.colour, 0) }))] {
            try? r?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("shots-\(name).png"))
        }
    }

    /// Every design in every colour, then none. The gun has to go on getting its aim throughout.
    private static func crosshairs(_ model: AppModel) async {
        let g = model.guns[0]; var wrong: [String] = []
        func wait() async { try? await Task.sleep(for: .milliseconds(120)) }
        for (i, c) in Crosshair.allCases.enumerated() {
            model.settings.crosshair = c; g.settings.colour = i % GunSession.colours.count; await wait()
            var want = g.colour.cgColor; NSApp.effectiveAppearance.performAsCurrentDrawingAppearance { want = g.colour.cgColor }
            let s = model.overlay.shown(g.key)
            if c == .none ? s != nil : s?.design != c || s?.colour != want { wrong.append(c.title) }
        }
        print("crosshairs: \(Crosshair.allCases.count - 1) designs, wrong \(wrong)")
        for c in [Crosshair.classic, .none] {
            model.settings.crosshair = c; await wait(); let before = model.pretendState(0); try? await Task.sleep(for: .seconds(1)); let after = model.pretendState(0)
            print("\(c.title): \(after.positions.count - before.positions.count) aims reached the gun in a second, drawn \(model.overlay.shown(g.key) != nil), trigger sends \(after.map[100] ?? 0)")
        }
    }
}

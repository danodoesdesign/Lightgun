import CoreGraphics
import Foundation
import SindenGun
import Testing
@testable import LightgunCore

@Suite struct FindingGuns {
    let first = USBDevice(location: .init(0x08342000), vendor: 0x16C0, product: 0x0F01, name: "SindenLightgun", port: "/dev/cu.usbmodemHIDDO1")
    let firstCamera = USBDevice(location: .init(0x08341000), vendor: 0x32E4, product: 0x9210, name: "SindenCameraJ")
    let second = USBDevice(location: .init(0x08352000), vendor: 0x16C0, product: 0x0F01, name: "SindenLightgun", port: "/dev/cu.usbmodemHIDDO2")
    let secondCamera = USBDevice(location: .init(0x08351000), vendor: 0x32E4, product: 0x9210, name: "SindenCameraJ")

    @Test func `two identical guns each get their own camera`() {
        let found = GunFinder.guns(in: [secondCamera, second, firstCamera, first])
        #expect(found.map(\.camera) == [firstCamera, secondCamera])
    }
    @Test func `the camera ID matches the one seen on a real gun`() { #expect(firstCamera.cameraID == "0x834100032e49210") }
    /// Read off a real gun plugged into a Mac: the gun, its hub, its camera and the other devices.
    static let realGun = USBDevice(location: .init(0x02120000), vendor: 0x16C0, product: 0x0F39, name: "SindenLightgun", port: "/dev/cu.usbmodemHIDLG1")
    static let realCamera = USBDevice(location: .init(0x02110000), vendor: 0x16D0, product: 0x1098, name: "SindenCamD")
    static let realOthers = [USBDevice(location: .init(0x02100000), vendor: 0x0424, product: 0x2512, name: ""),
                             USBDevice(location: .init(0x00200000), vendor: 0x8087, product: 0x0B40, name: "USB3.0 Hub"),
                             USBDevice(location: .init(0x00210000), vendor: 0x059F, product: 0x1108, name: "External drive")]
    @Test func `the real gun gets its real camera`() {
        #expect(GunFinder.guns(in: Self.realOthers + [Self.realGun, Self.realCamera]) == [FoundGun(gun: Self.realGun, port: "/dev/cu.usbmodemHIDLG1", camera: Self.realCamera)])
        #expect(Self.realCamera.cameraID == "0x211000016d01098")
        #expect(CameraBoard(name: Self.realCamera.name) == CameraBoard(lens: -0.18, upsideDown: false))
    }
    @Test func `a camera with a new ID is known by its name, but only on the gun's own hub`() {
        var c = Self.realCamera; c.product = 0x9999
        #expect(GunFinder.guns(in: [Self.realGun, c]).first?.camera == c)
        c.location = .init(0x02200000); #expect(GunFinder.guns(in: [Self.realGun, c]).first?.camera == nil)
    }
    @Test func `a camera that turns up late is found on the next look`() {
        #expect(GunFinder.guns(in: [Self.realGun]).first?.camera == nil)
        #expect(GunFinder.guns(in: [Self.realGun, Self.realCamera]).first?.camera == Self.realCamera)
    }
    @Test func `unplugging, swapping and replugging in the same port are all noticed`() {
        func plugged(_ n: UInt64) -> [FoundGun] { var g = Self.realGun; g.plugIn = n; return GunFinder.guns(in: [g, Self.realCamera]) }
        let place = Self.realGun.location
        #expect(GunFinder.gone(open: [place: 7], now: plugged(7)).isEmpty)
        #expect(GunFinder.gone(open: [place: 7], now: plugged(8)) == [place])
        #expect(GunFinder.gone(open: [place: 7], now: []) == [place])
        #expect(GunFinder.gone(open: [:], now: plugged(7)).isEmpty)
    }
    @Test func `hubs drop one digit`() {
        #expect(USBLocation(0x08342000).hub == USBLocation(0x08340000))
        #expect(USBLocation(0x01100000).hub == USBLocation(0x01000000))
        #expect(USBLocation(0x01000000).hub == USBLocation(0x01000000))
    }
    @Test func `other devices with the shared maker number are ignored`() {
        #expect(GunFinder.guns(in: [USBDevice(location: .init(1), vendor: 0x16C0, product: 0x0F01, name: "Teensy", port: "/dev/cu.x")]).isEmpty)
    }
    @Test func `a gun without its port yet waits`() { var g = first; g.port = nil; #expect(GunFinder.guns(in: [g]).isEmpty) }
}

@Suite struct Settings {
    func button(_ c: SGConfig, _ b: GunButton) -> SGMapping {
        var c = c; return withUnsafeBytes(of: &c.button) { $0.bindMemory(to: SGMapping.self)[b.rawValue] }
    }
    @Test func `the kick starts off`() { #expect(GunSettings().gunConfig.kick_enabled == 0); #expect(GunSettings().kickOn == false) }
    @Test func `one modifier goes to the gun and two need the app`() {
        var s = GunSettings(); s.mode = .controller
        s.controller[.pump].action = .key(.init(6, .command)); s.controller[.up].action = .key(.init(6, [.command, .shift]))
        #expect(button(s.gunConfig, .pump).action == UInt8(ascii: "z")); #expect(button(s.gunConfig, .pump).modifier == 0x83)
        #expect(button(s.gunConfig, .up).action == 0); #expect(s.controller[.up].action.needsApp)
        #expect(s.controller[.up].action.title == "⇧⌘Z"); #expect(s.gunConfig.joystick == 1)
    }
    @Test func `aim mode matches the kit's own defaults`() {
        let mine = GunSettings().gunConfig, kit = sg_default_config()
        for b in GunButton.allCases { #expect(button(mine, b).action == button(kit, b).action, "\(b.title)") }
    }
    @Test func `moving the sights or the smoothing doesn't make the gun set itself up again`() {
        var s = GunSettings(); s.sightX = 0.1; s.sightY = -0.1; s.smoothing = .more; #expect(s.forGun == GunSettings().forGun)
    }
    @Test func `turning a gun off is something the gun has to hear about, and guns start on`() {
        var s = GunSettings(); #expect(s.on); s.on = false; #expect(s.forGun != GunSettings().forGun)
    }
    @Test func `every key has its own gun code`() { #expect(Set(KeyStroke.keys.values.map(\.gun)).count == KeyStroke.keys.count) }
    @Test func `pointer on click masks clicks on the gun, keeps kick and keys, and uses joystick mode`() {
        var s = GunSettings(); s.mode = .pointerOnClick; s.kickOn = true
        let c = s.gunConfig
        #expect(c.joystick == 1)
        #expect(button(c, .trigger).action == 0 && button(c, .trigger).kick == 1)
        #expect(button(c, .frontLeft).action == 0 && button(c, .frontRight).action == 0 && button(c, .pump).action == 0)
        #expect(button(c, .rearLeft).action == UInt8(ascii: "1"))
        #expect(button(c, .up).action == 218)
        #expect(s.forGun != GunSettings().forGun)
    }
    @Test func scaleSettingsPreserveOldProfilesAndClampBadInput() throws {
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"guns":{"test":{}}}"#.utf8))
        #expect(legacy.markScale == 1)
        #expect(legacy.guns["test"]?.crosshairScale == 1)
        var app = legacy
        app.markScale = 0.7
        app.guns["test"]?.crosshairScale = 0.35
        let saved = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(app))
        #expect(saved == app)
        let bad = Data(#"{"markScale":-2,"guns":{"test":{"crosshairScale":2}}}"#.utf8)
        let restored = try JSONDecoder().decode(AppSettings.self, from: bad)
        #expect(restored.markScale == ScreenMarks.minimumScale)
        #expect(restored.guns["test"]?.crosshairScale == 1)
        for m in ScreenMarks.allCases where m != .none {
            let standard = m.blocks(width: 1920, height: 1080)
            #expect(standard == m.blocks(width: 1920, height: 1080, scale: 1))
            let smaller = m.blocks(width: 1920, height: 1080, scale: 0.7)
            #expect(standard.count == smaller.count)
            #expect(smaller.first!.width < standard.first!.width)
            #expect(m.blocks(width: 1920, height: 1080, number: -1).isEmpty)
            #expect(m.blocks(width: 0, height: 1080).isEmpty)
            for k in stride(from: ScreenMarks.minimumScale, through: 1, by: 0.05) {
                let blocks = m.blocks(width: 1920, height: 1080, scale: k)
                #expect(blocks.allSatisfy { $0.x >= 0 && $0.x + $0.width <= 1920 && $0.y >= 0 && $0.y + $0.height <= 1080 })
            }
        }
    }

    @Test func independentCrosshairsAndShotMarks() throws {
        let data = Data(#"{"crosshair":"chevron","showShots":true,"guns":{"1111":{},"2222":{}}}"#.utf8)
        var app = try JSONDecoder().decode(AppSettings.self, from: data)
        let first = try #require(app.guns["1111"])
        #expect((first.crosshairOverride ?? app.crosshair) == .chevron)
        #expect(first.showShotsOverride ?? app.showShots)
        app.guns["1111"]?.crosshairOverride = Crosshair.none
        app.guns["1111"]?.showShotsOverride = false
        let saved = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(app))
        #expect(saved.guns["1111"]?.crosshairOverride == Crosshair.none)
        #expect(saved.guns["1111"]?.showShotsOverride == false)
        #expect(saved.guns["1111"]?.forGun == first.forGun)
        #expect(saved.guns["2222"]?.crosshairOverride == nil)
        #expect(saved.guns["2222"]?.showShotsOverride == nil)
        #expect(saved.crosshair == .chevron && saved.showShots)
    }

    @Test func `settings survive saving, and older files still open`() throws {
        let store = SettingsStore(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var a = AppSettings(); var g = GunSettings(); g.kickOn = true; g.on = false; g.mode = .pointerOnClick; g.pointerOnClick[.frontLeft].action = .key(.init(15)); a.anyScreen = false; g.aim.reload = .init(.key(.init(15)), kick: true); a.guns["0942"] = g; a.marks = .targets; a.showMarks = .always; a.showShots = true; a.guns["0942"]?.autoExposure = false; a.crosshair = .chevron; a.guns["0942"]?.sightY = -0.07; a.guns["0942"]?.smoothing = .more
        try store.save(a); #expect(store.load() == a)
        try Data(#"{"guns":{"1":{"name":"Left","kickOn":"broken"}}}"#.utf8).write(to: store.file)
        #expect(store.load().anyScreen && store.load().guns["1"]?.on == true); #expect(store.load().guns["1"]?.name == "Left"); #expect(store.load().guns["1"]?.kickOn == false); #expect(store.load().guns["1"]?.smoothing == .little); #expect(store.load().guns["1"]?.pointerOnClick == ModeSettings.aimDefault)
        #expect(store.load().crosshair == .classic)
        // Showing where shots land is off unless it was turned on.
        for (file, want) in [("{}", false), (#"{"crosshairs":true}"#, false), (#"{"showShots":"maybe"}"#, false), (#"{"showShots":true}"#, true)] {
            try Data(file.utf8).write(to: store.file); #expect(store.load().showShots == want, "\(file)")
        }
        for (file, want) in [(#"{"crosshairs":false}"#, Crosshair.none), (#"{"crosshairs":true}"#, .classic), (#"{"crosshair":"from a newer version"}"#, .classic), (#"{"crosshairs":true,"crosshair":"none"}"#, .none)] {
            try Data(file.utf8).write(to: store.file); #expect(store.load().crosshair == want, "\(file)")
        }
        // Before there was a choice of marks, there were white blocks: never, when needed or always.
        for (file, marks, show) in [("{}", ScreenMarks.targets, AppSettings.MarkTiming.whenNeeded), (#"{"blocks":"never"}"#, .none, .whenNeeded), (#"{"blocks":"always"}"#, .targets, .always), (#"{"blocks":"never","marks":"boxes"}"#, .boxes, .whenNeeded), (#"{"marks":"from a newer version"}"#, .targets, .whenNeeded)] {
            try Data(file.utf8).write(to: store.file); #expect(store.load().marks == marks && store.load().showMarks == show, "\(file)")
        }
        // The usual exposure became one whole picture of a 120 Hz projector.
        for (had, want) in [(78, 83), (39, 39), (167, 167)] { try Data(#"{"guns":{"1":{"exposure":\#(had)}}}"#.utf8).write(to: store.file); #expect(store.load().guns["1"]?.exposure == want) }
        try Data("nonsense".utf8).write(to: store.file); #expect(store.load() == AppSettings())
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.file.deletingLastPathComponent().path).contains { $0.contains("unreadable") })
    }
}

@Suite struct Crosshairs {
    @Test func `every design is different, sits on the aim and fits its square`() throws {
        var seen: Set<String> = []
        for c in Crosshair.allCases where c != .none {
            let d = try #require(c.drawing), all = CGMutablePath(); if !d.lines.isEmpty { all.addPath(d.lines.copy(strokingWithWidth: d.width + 3, lineCap: .round, lineJoin: .round, miterLimit: 10)) }
            if !d.shapes.isEmpty { all.addPath(d.shapes.copy(strokingWithWidth: 3, lineCap: .round, lineJoin: .round, miterLimit: 10)) }
            let box = all.boundingBoxOfPath
            #expect(CGRect(x: 0, y: 0, width: Crosshair.size, height: Crosshair.size).contains(box), "\(c.title) \(box)")
            #expect(abs(box.midX - Crosshair.size / 2) < 0.01, "\(c.title)")
            if ![.chevron, .tee].contains(c) { #expect(abs(box.midY - Crosshair.size / 2) < 0.01, "\(c.title)") }
            #expect(seen.insert("\(d.lines) \(d.shapes) \(d.width)").inserted, "\(c.title)"); #expect(!c.title.isEmpty)
        }
        #expect(Crosshair.none.drawing == nil)
    }
}

@Suite struct Rules {
    func reading(_ x: Double, _ y: Double, t: Double, trusted: Bool = true, score: Double = 0.9) -> AimReading {
        var r = AimReading(); r.state = trusted ? .following : .lost; r.trusted = trusted; r.x = x; r.y = y; r.time = t; r.score = trusted ? score : 0; return r
    }
    /// How much shake is left of a still hand's, from 0 to 1, and how far behind a steady sweep the pointer ends up, in seconds.
    func trial(_ s: Smoothing) -> (shake: Double, behind: Double) {
        var f = AimFilter(s), raw = 0.0, calm = 0.0, seed = SystemRandomNumberGenerator(), p = (x: 0.0, y: 0.0)
        for i in 0..<1200 {
            let n = Double.random(in: -0.003...0.003, using: &seed); p = f.update(x: 0.5 + n, y: 0.5, time: Double(i) / 60)
            if i > 60 { raw += n * n; calm += (p.x - 0.5) * (p.x - 0.5) }
        }
        f.reset()
        for i in 0..<60 { let t = Double(i) / 60; p = f.update(x: 0.1 + 0.8 * t, y: 0.5, time: t) }
        return ((calm / raw).squareRoot(), (0.1 + 0.8 * 59 / 60 - p.x) / 0.8)
    }
    @Test func `each smoothing step is steadier, and none trails far behind`() {
        let off = trial(.off), little = trial(.little), more = trial(.more)
        #expect(off.shake < 1); #expect(little.shake < off.shake * 0.75); #expect(more.shake < little.shake * 0.8)
        #expect(abs(off.behind) < 0.015); #expect((0...0.02).contains(little.behind)); #expect((0...0.035).contains(more.behind))
    }
    @Test func `lining up goes by the moment before the trigger, and ignores a wild shot`() {
        var c = SightCalibration(), t = 0.0
        func hold(_ x: Double, _ y: Double) { for _ in 0..<20 { var r = reading(0.5, 0.5, t: t); r.middle = CGPoint(x: x, y: y); c.see(r); t += 1 / 60.0 } }
        c.shoot(at: 0); #expect(c.missed && c.count == 0)               // nothing seen yet
        hold(0.01, -0.06); var jerk = reading(0.5, 0.5, t: t); jerk.middle = CGPoint(x: 0.2, y: 0.2); c.see(jerk); c.shoot(at: t + 0.01)
        #expect(!c.missed && c.count == 1)
        t += 1; hold(0.2, 0.1); c.shoot(at: t); #expect(c.result == nil)
        t += 1; hold(0.012, -0.062); c.shoot(at: t)
        #expect(abs((c.result?.x ?? 9) - 0.012) < 1e-9); #expect(abs((c.result?.y ?? 9) + 0.06) < 1e-9)
    }
    @Test func `the pointer is fetched for a moving gun, not one on the desk`() {
        var r = PointerRule(), any = false
        func ask(_ x: Double) -> Bool { r.shouldFetch(x: x, y: 0.5) }
        for i in 0..<600 where ask(0.5 + 0.002 * sin(Double(i))) { any = true }
        #expect(!any); #expect(!ask(1.2)); #expect(ask(0.53))
        r.onScreen(); #expect(!ask(0.53)); r.fired(); #expect(ask(0.53))
        r.onScreen(); #expect(!ask(0.9)); r.changedScreen(); #expect(!ask(0.1)); #expect(ask(0.12))   // another screen starts afresh
    }
    @Test func `a hidden pointer counts as moved only once the gun's own moves have settled, and not for a hair's breadth`() {
        var r = HiddenPointerRule(); r.clicked(at: 5)
        func moved(_ x: Double, _ y: Double, at t: Double) -> Bool { r.movedAway(CGPoint(x: x, y: y), time: t) }
        #expect(!moved(0, 0, at: 5.02)); #expect(!moved(90, 40, at: 5.05), "still on its way")
        #expect(!moved(100, 50, at: 5.12)); #expect(!moved(101, 51, at: 5.2)); #expect(moved(103, 50, at: 5.3))
        r.clicked(at: 6); #expect(!moved(700, 9, at: 6.2), "the next click starts afresh"); #expect(moved(700, 12, at: 6.23))
    }
    @Test func `off the screen is not the same as lost`() {
        var o = OffScreenRule()
        func off(_ x: Double, _ y: Double, t: Double, trusted: Bool = true) -> Bool { o.update(reading(x, y, t: t, trusted: trusted)) }
        #expect(!off(0.5, 0.5, t: 0)); #expect(!off(0, 0, t: 1, trusted: false))       // lost in the middle
        #expect(!off(0.97, 0.5, t: 2)); #expect(off(0, 0, t: 2.3, trusted: false))       // left over the edge
        #expect(!off(0.5, 0.5, t: 3)); #expect(off(1.1, 0.5, t: 3.1))
    }
    @Test func `marks wait, stay, fade, and ignore a gun on the desk`() {
        var c = MarkRule(), t = 0.0
        func run(_ seconds: Double, screen: UInt32?, score: Double = 0, inUse: Bool = true) -> MarkRule.Place {
            var r = AimReading(); r.trusted = screen != nil; r.screen = screen ?? 0; r.plainScore = score; let end = t + seconds
            while t < end { r.time = t; _ = c.update(r, inUse: inUse); t += 1 / 60.0 }
            return c.showing
        }
        #expect(run(0.25, screen: nil) == .nowhere); #expect(run(0.2, screen: nil) == .everywhere)
        #expect(run(0.8, screen: 2, score: 0.9) == .everywhere); #expect(run(1, screen: 2, score: 0.9) == .only(2)); #expect(run(0.4, screen: 2, score: 0.9) == .nowhere)
        #expect(run(0.5, screen: 2, score: 0.5) == .only(2)); #expect(run(5, screen: 2, score: 0.9) == .only(2))   // needed again at once: stays longer
        #expect(run(0.2, screen: nil) == .only(2)); #expect(run(0.2, screen: nil) == .everywhere)                    // a blink doesn't light up the others
        #expect(run(1.2, screen: 3, score: 0.4) == .only(3)); #expect(run(0.1, screen: 2, score: 0.4) == .everywhere)
        #expect(run(20, screen: nil, inUse: false) == .nowhere); #expect(run(20, screen: nil, inUse: false) == .nowhere)
    }
    @Test func `the exposure follows the light, and settles`() {
        /// A screen whose white fills a third of the picture. `white` is its light at 16.7 ms, where 1 is as much as the camera can show.
        func settle(white: Double, from: AutoExposure = AutoExposure(), at start: Double = 0, lamp: Double = 0) -> (AutoExposure, changes: Int, seconds: Double) {
            var a = from, changes = 0, last = start, t = start
            while t < start + 12 {
                let v = Int(16 + 219 * min(1, pow(white * Double(a.exposure) / 167, 1 / 2.2))); var counts = [Int](repeating: 0, count: 256)
                counts[20] = 640; counts[v] += 320; counts[235] += Int(lamp * 960)
                if a.update(Light(counts), time: t) != nil { changes += 1; last = t }
                t += 1 / 6.0
            }
            return (a, changes, last - start)
        }
        #expect(settle(white: 0.7).0.exposure == 83)                  // the desk monitor in the recording from 28 December 2026
        for (white, want) in [(1.5, 83), (3, 39), (6, 19), (20, 19), (0.1, 83), (0.02, 167)] {
            let r = settle(white: white); #expect(r.0.exposure == want, "white \(white) gave \(r.0.exposure)"); #expect(r.changes <= 2)
        }
        // From a dark corner to a bright projector takes about a second, and a lamp in view changes nothing.
        let dark = settle(white: 0.02).0; let bright = settle(white: 4, from: dark, at: 20); #expect(bright.0.exposure == 39 && bright.seconds < 1.6, "\(bright)")
        #expect(settle(white: 0.7, lamp: 0.015).0.exposure == 83)
        #expect(settle(white: 0.7, from: bright.0, at: 40).0.exposure == 83)
    }
    @Test func `the test tries every way, starts each from nothing twice, and keeps the best`() {
        func run(_ finds: (FindingTest.Way) -> Double) -> (FindingTest, seconds: Double, forgets: Int, order: [FindingTest.Way]) {
            var test = FindingTest(), t = 0.0, way = FindingTest.Way(.none, 0), forgets = 0, order: [FindingTest.Way] = [], n = 0
            while t < 60 {
                var r = reading(0.5, 0.5, t: t, trusted: Double(n % 20) < 20 * finds(way), score: 0.8); r.cost = 2; n += 1; t += 1 / 60.0
                switch test.update(r) { case .use(let w): way = w; order.append(w); case .forget: forgets += 1; case .done: return (test, t, forgets, order); case nil: break }
            }
            return (test, t, forgets, order)
        }
        let r = run { $0.marks == .codes ? 1 : $0.marks == .targets && $0.exposure == 167 ? 0.5 : 0 }
        #expect(r.0.best == .init(.codes, 83)); #expect(r.order == FindingTest.ways); #expect(r.forgets == 2 * FindingTest.ways.count); #expect(r.seconds < Double(FindingTest.seconds) + 1)
        #expect(abs((r.0.results[.init(.targets, 167)]?.found ?? 0) - 0.5) < 0.1); #expect(r.0.results.count == FindingTest.ways.count)
        #expect(run { _ in 1 }.0.best == .init(.none, 83)); #expect(run { _ in 0.3 }.0.best == nil)
        // The gun is held on the middle, so somewhere near the edge is wrong, however sure it is.
        var wrong = FindingTest(), t = 0.0; while t < 30 { _ = wrong.update(reading(0.05, 0.5, t: t)); t += 1 / 60.0 }
        #expect(wrong.best == nil)
    }
    @Test func `marks are drawn whole, inside the screen, the same way round every time`() {
        for m in ScreenMarks.allCases where m != .none { for (w, h) in [(1920, 1080), (3840, 2160), (3456, 2234), (1512, 982), (1280, 800)] { for n in 0..<3 {
            let b = m.blocks(width: w, height: h, number: n), area = b.filter(\.white).map { $0.width * $0.height }.max() ?? 0
            #expect(!b.isEmpty && b.count < 500); #expect(b.allSatisfy { $0.x >= 0 && $0.y >= 0 && $0.width > 0 && $0.height > 0 && $0.x + $0.width <= w && $0.y + $0.height <= h })
            #expect(Double(area) < 0.005 * Double(w * h), "\(m) is bigger than it needs to be"); #expect(b == m.blocks(width: w, height: h, number: n))
        }; #expect(m.blocks(width: w, height: h, number: 3).isEmpty, "a fourth screen would be taken for the first") } }
        #expect(ScreenMarks.none.blocks(width: 1920, height: 1080).isEmpty)
        #expect(ScreenMarks.codes.blocks(width: 1920, height: 1080, number: 0) != ScreenMarks.codes.blocks(width: 1920, height: 1080, number: 1))
    }
    @Test func `learning the buttons`() {
        var l = ButtonLearner(); l.update(first: 1, second: 0); #expect(l.slots.isEmpty)     // already held when it began
        for bit in [0, 1, 2, 3, 4, 5, 16, 17, 18, 19] as [UInt8] {
            l.update(first: 0, second: 0); l.update(first: bit < 16 ? 1 << bit : 0, second: bit >= 16 ? 1 << (bit - 16) : 0)
        }
        #expect(l.result == [0, 2, 4, 3, 5, 16, 17, 18, 19, 1])      // the kit's default order
    }
}

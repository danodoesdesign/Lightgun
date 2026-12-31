import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import LightgunCore
import Simulation

/// Taking pictures with the gun.
@Suite(.serialized) struct TakingPictures {
    static func inPhotos(on: Bool = true) -> GunSettings { var s = GunSettings(); s.mode = .photos; s.on = on; return s }
    /// Bright on the left and dark on the right, bluer at the top. `blur` is how far the edge is smeared.
    static func picture(upsideDown: Bool = false, colour: Bool = true, blur: Int = 0, time: Double = 0) -> CameraPicture {
        let w = 640, h = 480, stride = 704                 // a camera's rows can be longer than its picture
        var y = [UInt8](repeating: 0, count: stride * h), c = [UInt8](repeating: 0, count: stride * h / 2)
        for j in 0..<h { for i in 0..<w {
            let x = upsideDown ? w - 1 - i : i, edge = blur == 0 ? (x < 320 ? 0.0 : 1) : min(max(Double(x - 320 + blur) / Double(2 * blur), 0), 1)
            y[j * stride + i] = UInt8(200 - 150 * edge)
        } }
        for j in 0..<h / 2 { let top = (upsideDown ? h / 2 - 1 - j : j) < h / 4; for i in 0..<w / 2 { c[j * stride + 2 * i] = top ? 170 : 90; c[j * stride + 2 * i + 1] = top ? 100 : 160 } }
        return c.withUnsafeBufferPointer { c in CameraPicture(y, width: w, height: h, stride: stride, colour: colour ? c.baseAddress : nil, colourStride: stride, upsideDown: upsideDown, reading: AimReading(), time: time) }
    }
    /// Red, green and blue at a place in a picture.
    static func pixel(_ i: CGImage, _ x: Int, _ y: Int) -> [Int] {
        var p = [UInt8](repeating: 0, count: 4)
        let c = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.draw(i, in: CGRect(x: -x, y: y + 1 - i.height, width: i.width, height: i.height)); return p.prefix(3).map(Int.init)
    }

    @Test func `the trigger takes a picture once for each pull, and only in this mode`() async {
        let r = await Rig(Self.inPhotos()); let s = r.gun.state
        #expect(s.map[100] == 0 && s.joystick, "the gun itself sends nothing, and leaves the pointer alone")
        let before = hostTime(); r.gun.press(1); #expect(await wait { r.photos.value.count == 1 })
        #expect(r.photos.value.first.map { $0 >= before && $0 <= hostTime() } == true)
        try? await Task.sleep(for: .milliseconds(150)); r.gun.press(0); #expect(await wait { r.down.value.isEmpty }); r.gun.press(1 << 2); #expect(await wait { r.down.value == [.frontLeft] })
        r.gun.press(0); _ = await wait { r.down.value.isEmpty }; r.gun.press(1); #expect(await wait { r.photos.value.count == 2 }, "holding it doesn't take more, and nor do other buttons"); r.gun.press(0)
        _ = await wait { r.down.value.isEmpty }; r.brain.value?.apply(Self.inPhotos(on: false), holdCentre: true); r.gun.press(1); #expect(await wait { r.down.value == [.trigger] }); r.gun.press(0); _ = await wait { r.down.value.isEmpty }
        var c = GunSettings(); c.mode = .controller; c.controller[.trigger].action = .photo; r.brain.value?.apply(c, holdCentre: true); r.gun.press(1); #expect(await wait { r.down.value == [.trigger] })
        #expect(r.photos.value.count == 2, "not while it's off, nor in another mode"); #expect(r.presses.value.isEmpty); r.gun.unplug()
    }
    @Test func `the picture kept is the steadiest from just before the trigger`() {
        var roll = PhotoRoll(); #expect(roll.isEmpty && roll.best(at: 1) == nil)
        for (i, blur) in [0, 9, 9, 4, 9, 12, 20, 20].enumerated() { roll.add(Self.picture(blur: blur, time: 1 + Double(i) / 30)) }
        #expect(abs((roll.best(at: 1.235)?.time ?? 0) - 1.1) < 0.001, "the sharpest within a sixth of a second, not the older one that's sharper still")
        #expect(abs((roll.best(at: 3)?.time ?? 0) - (1 + 7 / 30.0)) < 0.001, "the newest, if they're all old")
        for i in 0..<40 { roll.add(Self.picture(time: 2 + Double(i) / 60)) }; #expect(roll.newest?.time ?? 0 > 2.6)
    }
    @Test(arguments: [false, true]) func `pictures are the right way up and in the right colours`(upsideDown: Bool) throws {
        let i = try #require(Self.picture(upsideDown: upsideDown).image); #expect(i.width == 640 && i.height == 480 && i.colorSpace?.model == .rgb)
        let topLeft = Self.pixel(i, 100, 60), topRight = Self.pixel(i, 540, 60), bottomLeft = Self.pixel(i, 100, 420)
        #expect(topLeft[2] > topLeft[0] + 60, "bluer at the top: \(topLeft)"); #expect(bottomLeft[0] > bottomLeft[2] + 60, "redder at the bottom: \(bottomLeft)")
        #expect(topLeft.reduce(0, +) > topRight.reduce(0, +) + 200, "brighter on the left: \(topLeft) \(topRight)")
        let grey = try #require(Self.picture(upsideDown: upsideDown, colour: false).image), p = Self.pixel(grey, 100, 60); #expect(p[0] == p[1] && p[1] == p[2] && p[0] > Self.pixel(grey, 540, 60)[0] + 100)
    }
    @Test func `each picture is saved under its own name, and none is ever replaced`() throws {
        let album = PhotoAlbum(folder: URL.temporaryDirectory.appendingPathComponent("lightgun-\(UUID().uuidString)/Pictures")); defer { try? FileManager.default.removeItem(at: album.folder.deletingLastPathComponent()) }
        let image = try #require(Self.picture().image), when = try Date("2026-12-30T02:03:04Z", strategy: .iso8601)
        let files = try (0..<3).map { _ in try album.save(image, gun: "Gun 1", camera: "SindenCamD", at: when) }, names = files.map(\.lastPathComponent)
        #expect(Set(names).count == 3 && names[0].hasPrefix("Gun 1 2026-12-") && names[0].hasSuffix(".jpg") && names[1].hasSuffix(" 2.jpg") && names[2].hasSuffix(" 3.jpg"), "\(names)")
        let source = try #require(CGImageSourceCreateWithURL(files[2] as CFURL, nil)), back = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)); #expect(back.width == 640 && back.height == 480)
        let about = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], tiff = about?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]; #expect(tiff?[kCGImagePropertyTIFFModel] as? String == "SindenCamD"); #expect(about?[kCGImagePropertyGPSDictionary] == nil)
        #expect(zip(Self.pixel(image, 100, 60), Self.pixel(back, 100, 60)).allSatisfy { abs($0 - $1) < 12 })
        for (gun, name) in [("Left/right: 2", "Left-right- 2"), ("", "Gun"), ("  ", "Gun"), (".secret", "Gun.secret"), ("../../up", "Gun..-..-up"), ("Two\nlines", "Two-lines"), (String(repeating: "x", count: 300), String(repeating: "x", count: 80))] {
            #expect(PhotoAlbum.fileName(gun) == name); #expect(try album.save(image, gun: gun, camera: "", at: when).deletingLastPathComponent().path == album.folder.path)
        }
    }
    @Test func `a folder that can't be written to is reported, not ignored`() throws {
        let file = URL.temporaryDirectory.appendingPathComponent("lightgun-\(UUID().uuidString)"); try Data().write(to: file); defer { try? FileManager.default.removeItem(at: file) }
        let image = try #require(Self.picture().image); #expect(throws: (any Error).self) { try PhotoAlbum(folder: file.appendingPathComponent("Pictures")).save(image, gun: "Gun 1", camera: "") }
    }
    @Test func `while it takes pictures the camera doesn't look for a screen, and afterwards it does again`() async {
        let page = TestScreen.page(screen: 1), got = Box<[AimReading]>([]), live = Box<[CameraPicture]>([]), taken = Box<[CameraPicture?]>([])
        let w = AimWorker(board: .init(lens: -0.1489, upsideDown: false), onOutput: { o in got.change { $0.append(o.reading) } }, onPicture: { p in live.change { $0.append(p) } }); var t = hostTime()
        let picture = Scene().draw(page, .init(x: 0.4, y: 0.6)), colour = [UInt8](repeating: 128, count: 640 * 240); w.push(page)
        func look(_ n: Int) { for _ in 0..<n { w.queue.sync { w.process(picture, width: 640, height: 480, stride: 640, colour: colour, colourStride: 640, time: t) }; t += 1 / 60.0 } }
        look(6); #expect(got.value.last?.trusted == true); #expect(live.value.isEmpty)
        w.takePhoto(at: t) { p in taken.change { $0.append(p) } }; #expect(await wait { taken.value.count == 1 }); #expect(taken.value.first.flatMap { $0 } == nil, "there's no picture to take unless that's what it's doing")
        w.use(for: .photos); let before = got.value.count; look(30); #expect(got.value.dropFirst(before).allSatisfy { !$0.trusted && $0.state == .lost && $0.time > 0 }); #expect(live.value.count == 15 && live.value.allSatisfy { $0.colour != nil })
        w.takePhoto(at: t) { p in taken.change { $0.append(p) } }; #expect(await wait { taken.value.count == 2 }); #expect((taken.value.last.flatMap { $0 }?.colour) != nil)
        w.use(for: .aiming); look(12); #expect(got.value.last?.trusted == true); #expect(abs((got.value.last?.x ?? 0) - 0.4) < 0.005)
        w.use(for: .nothing); look(8); #expect(got.value.last?.trusted == false)
    }
    @Test func `its settings are kept, and files from before it still open`() throws {
        var s = AppSettings(), g = Self.inPhotos(); g.photos[.pump].action = .photo; s.guns["a"] = g
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)); #expect(back == s); #expect(back.guns["a"]?.current[.pump].action == .photo)
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"guns":{"a":{"name":"Mine","mode":"aim"}}}"#.utf8)); #expect(old.guns["a"]?.name == "Mine" && old.guns["a"]?.photos == .photosDefault)
        #expect(ModeSettings.photosDefault[.trigger] == ButtonSetting(.photo, kick: false) && ModeSettings.photosDefault.reload == nil)
        #expect(!GunMode.photos.aims && !GunMode.photos.movesPointer && !GunMode.photos.clicksFromApp && GunMode.photos.usesJoystick && GunMode.allCases.filter(\.takesPhotos) == [.photos])
    }
}

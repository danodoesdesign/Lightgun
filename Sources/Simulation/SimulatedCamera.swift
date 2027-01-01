import Foundation
import LightgunCore

/// Draws what a gun camera would see of a screen, from where the gun is and what the lens does.
/// It only knows what we told it, so it proves the app hangs together, not that a real gun works.
public struct Scene: Sendable {
    public var lens = -0.1489, focal = 1.6         // in half picture widths, about what a real gun has
    public var room: Double = 6, brightness = 0.75, noise = 3.0
    public init() {}

    /// The gun is `distance` screen half widths away from the point (`fromX`, `fromY`) and aims at (`x`, `y`), all across the screen from 0 to 1.
    public struct Pose: Sendable {
        public var x = 0.5, y = 0.5, distance = 4.1, fromX = 0.5, fromY = 0.5, roll = 0.0
        public init(x: Double = 0.5, y: Double = 0.5, distance: Double = 4.1, fromX: Double = 0.5, fromY: Double = 0.5, roll: Double = 0) {
            self.x = x; self.y = y; self.distance = distance; self.fromX = fromX; self.fromY = fromY; self.roll = roll
        }
    }

    /// A screen somewhere else in the room. Its middle is at (`x`, `y`, `z`) from the middle of the first screen, in half widths of that one:
    /// right, down and away from the gun. `size` is its own half width. `lean` tips its top edge away, in radians.
    public struct Other: Sendable {
        public var picture: ScreenPicture, x: Double, y: Double, z: Double, size: Double, lean: Double
        public init(_ picture: ScreenPicture, x: Double, y: Double, z: Double = 0, size: Double, lean: Double = 0) {
            self.picture = picture; self.x = x; self.y = y; self.z = z; self.size = size; self.lean = lean
        }
        var middle: SIMD3<Double> { SIMD3(x, y, z) }
        var down: SIMD3<Double> { SIMD3(0, cos(lean), -sin(lean)) }
        var facing: SIMD3<Double> { SIMD3(0, sin(lean), cos(lean)) }
        /// Where a line from the eye lands on it, 0 to 1 across and down, and how far along that is.
        func hit(_ eye: SIMD3<Double>, _ ray: SIMD3<Double>) -> (x: Double, y: Double, far: Double)? {
            let along = (ray * facing).sum(); guard along > 1e-6 else { return nil }
            let far = ((middle - eye) * facing).sum() / along; guard far > 0 else { return nil }
            let d = eye + ray * far - middle, aspect = Double(picture.height) / Double(picture.width)
            return ((d.x / size + 1) / 2, ((d * down).sum() / size / aspect + 1) / 2, far)
        }
    }
    /// Where on the other screen a gun held like this is aiming.
    public func aim(_ p: Pose, on o: Other, first: ScreenPicture) -> (x: Double, y: Double)? {
        let aspect = Double(first.height) / Double(first.width)
        let eye = SIMD3((p.fromX - 0.5) * 2, (p.fromY - 0.5) * 2 * aspect, -p.distance)
        return o.hit(eye, SIMD3((p.x - 0.5) * 2, (p.y - 0.5) * 2 * aspect, 0) - eye).map { ($0.x, $0.y) }
    }

    public func draw(_ screen: ScreenPicture, _ p: Pose, others: [Other] = [], width: Int = 640, height: Int = 480, seed: UInt64 = 1) -> [UInt8] {
        let aspect = Double(screen.height) / Double(screen.width)
        let eye = SIMD3((p.fromX - 0.5) * 2, (p.fromY - 0.5) * 2 * aspect, -p.distance)
        let target = SIMD3((p.x - 0.5) * 2, (p.y - 0.5) * 2 * aspect, 0)
        func unit(_ v: SIMD3<Double>) -> SIMD3<Double> { v / (v * v).sum().squareRoot() }
        func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> { SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
        let forward = unit(target - eye), side = unit(cross(SIMD3(0, 1, 0), forward)), below = cross(forward, side)
        let c = cos(p.roll), s = sin(p.roll), right = side * c + below * s, down = below * c - side * s
        var random = seed &* 0x9E3779B97F4A7C15 | 1
        var out = [UInt8](repeating: 0, count: width * height)
        let half = Double(width) / 2
        for y in 0..<height { for x in 0..<width {
            let u = (Double(x) + 0.5 - half) / half, v = (Double(y) + 0.5 - Double(height) / 2) / half
            let f = 1 / (1 + lens * (u * u + v * v))
            let ray = right * (u * f / focal) + down * (v * f / focal) + forward
            var value = room, covered = false
            for o in others {       // nearer than the first screen, so they cover it
                guard let h = o.hit(eye, ray), (0..<1).contains(h.x), (0..<1).contains(h.y) else { continue }
                let i = Int(h.y * Double(o.picture.height)) * o.picture.width + Int(h.x * Double(o.picture.width))
                value += 5 + brightness * Double(o.picture.luma[i]); covered = true; break
            }
            if !covered, ray.z > 1e-6 {
                let hit = eye + ray * (-eye.z / ray.z)
                let sx = (hit.x + 1) / 2 * Double(screen.width) - 0.5, sy = (hit.y / aspect + 1) / 2 * Double(screen.height) - 0.5
                if sx > -0.5, sy > -0.5, sx < Double(screen.width) - 0.5, sy < Double(screen.height) - 0.5 {
                    let xi = min(max(Int(sx), 0), screen.width - 2), yi = min(max(Int(sy), 0), screen.height - 2)
                    let fx = min(max(sx - Double(xi), 0), 1), fy = min(max(sy - Double(yi), 0), 1), i = yi * screen.width + xi
                    func l(_ k: Int) -> Double { Double(screen.luma[k]) }
                    value += 5 + brightness * ((l(i) * (1 - fx) + l(i + 1) * fx) * (1 - fy) + (l(i + screen.width) * (1 - fx) + l(i + screen.width + 1) * fx) * fy)
                }
            }
            random ^= random << 13; random ^= random >> 7; random ^= random << 17
            value += (Double(random & 0xFFFF) / 65535 - 0.5) * 2 * noise
            out[y * width + x] = UInt8(min(max(value, 0), 255))
        } }
        return out
    }
}

/// A made-up screen with enough on it to match.
public enum TestScreen {
    /// Another page, for a second screen.
    public static func list(screen: UInt32 = 0, width: Int = 640, height: Int = 414, time: Double = 0) -> ScreenPicture {
        var p = [UInt8](repeating: 40, count: width * height)
        func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ v: UInt8) {
            for j in max(y, 0)..<max(min(y + h, height), max(y, 0)) { for i in max(x, 0)..<min(x + w, width) { p[j * width + i] = v } }
        }
        box(0, 0, 150, height, 90); box(150, 0, width - 150, 26, 120)
        for line in 0..<11 { box(18, 40 + line * 32, 60 + (line * 37) % 60, 9, 200); box(180, 50 + line * 32, 180 + (line * 97) % 240, 14, line % 3 == 0 ? 235 : 150) }
        box(500, 290, 110, 90, 220)
        return ScreenPicture(screen: screen, width: width, height: height, luma: p, time: time)
    }
    public static func page(screen: UInt32 = 0, width: Int = 640, height: Int = 360, time: Double = 0, dark: Bool = false) -> ScreenPicture {
        var p = [UInt8](repeating: dark ? 2 : 225, count: width * height)
        func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ v: UInt8) {
            for j in max(y, 0)..<max(min(y + h, height), max(y, 0)) { for i in max(x, 0)..<min(x + w, width) { p[j * width + i] = v } }
        }
        if !dark {
            box(0, 0, width, 14, 60); box(30, 40, 180, 120, 90); box(240, 50, 90, 60, 20); box(370, 36, 220, 150, 140)
            for line in 0..<14 { box(40 + line % 3 * 12, 190 + line * 11, 120 + (line * 53) % 160, 4, 40) }
            box(420, 230, 150, 90, 70); box(440, 250, 60, 40, 245)
        }
        return ScreenPicture(screen: screen, width: width, height: height, luma: p, time: time)
    }
}

/// Feeds a worker pictures of a gun that slowly sweeps across a made-up screen, bluer to one side and warmer to the other.
public final class SimulatedCamera: CameraSource, @unchecked Sendable {
    public let name = "Pretend camera"
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    /// Nil is the camera’s own choice.
    private var shutter: Int? = 83
    public var exposure: Int? { lock.withLock { shutter } }
    private var quiet = false
    /// Stops sending pictures without a word, as a real one can.
    public var stalled: Bool { get { lock.withLock { quiet } } set { lock.withLock { quiet = newValue } } }
    private static let colour: [UInt8] = {
        var row: [UInt8] = []; for x in 0..<320 { let warm = UInt8(x * 48 / 320); row.append(152 - warm); row.append(104 + warm) }
        return Array(repeating: row, count: 240).flatMap { $0 }
    }()
    public init() {}
    public func start(into worker: AimWorker, onProblem: @escaping @Sendable (String) -> Void) {
        let start = hostTime(), scene = Scene(), screen = TestScreen.page(time: start)
        worker.push(screen)
        let t = DispatchSource.makeTimerSource(queue: worker.queue)
        t.schedule(deadline: .now(), repeating: 1 / 60.0)
        t.setEventHandler { [weak self] in
            guard let self, !self.stalled else { return }
            let now = hostTime(), a = (now - start) * 0.8
            // Simulate the sensor response so the Preview slider changes
            // both the live image and the pictures that reach the album.
            var lit = scene
            let scale = sqrt(Double(self.exposure ?? 83) / 83)
            lit.brightness *= scale
            lit.room *= scale
            let picture = lit.draw(screen, .init(x: 0.5 + 0.35 * cos(a), y: 0.5 + 0.3 * sin(a), roll: 0.05 * sin(a)), seed: UInt64(now * 1000))
            worker.process(picture, width: 640, height: 480, stride: 640, colour: Self.colour, colourStride: 640, time: now)
        }
        t.resume(); lock.withLock { timer = t }
    }
    public func stop() { lock.withLock { timer?.cancel(); timer = nil } }
    public func setExposure(_ tenths: Int?) throws { lock.withLock { shutter = tenths } }
}

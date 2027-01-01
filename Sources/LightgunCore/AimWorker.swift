import AimCore
import Foundation
import os

/// One brightness picture of a screen. `screen` says which, by its display ID.
public final class ScreenPicture: Sendable {
    public let screen: UInt32, width: Int, height: Int, luma: [UInt8], time: Double
    public init(screen: UInt32 = 0, width: Int, height: Int, luma: [UInt8], time: Double) {
        precondition(luma.count == width * height)
        self.screen = screen; self.width = width; self.height = height; self.luma = luma; self.time = time
    }
    /// Whether two screens show much the same thing, such as the same wallpaper, so that it can't tell them apart.
    func looksLike(_ other: ScreenPicture) -> Bool {
        let across = 48, down = 27; var gap = 0.0, sum = 0.0, squares = 0.0
        func at(_ p: ScreenPicture, _ i: Int, _ j: Int) -> Double { Double(p.luma[(2 * j + 1) * p.height / (2 * down) * p.width + (2 * i + 1) * p.width / (2 * across)]) }
        for j in 0..<down { for i in 0..<across { let a = at(self, i, j); gap += abs(a - at(other, i, j)); sum += a; squares += a * a } }
        let n = Double(across * down), spread = max(squares / n - sum / n * sum / n, 0).squareRoot()
        return gap / n < 2 + 0.3 * spread
    }
}

public struct CameraBoard: Sendable, Equatable {
    public var lens: Double, upsideDown: Bool
    public init(lens: Double, upsideDown: Bool) { self.lens = lens; self.upsideDown = upsideDown }
    /// Goes by the board's name. Older boards are mounted upside down and have a different lens.
    public init(name: String) {
        let old = name.hasPrefix("SindenCamera")
        // SindenCamD was measured on a real gun, from a 30 second recording (aimreplay --fit-lens).
        self.init(lens: old ? -0.178 : name.hasPrefix("SindenCamD") ? -0.18 : -0.1489, upsideDown: old)
    }
}

/// Looks for one screen in a gun's camera pictures.
private final class Follower {
    let screen: UInt32
    /// Which of the numbered sets of marks is drawn on it.
    var number = 0
    /// The last picture in which it was searched for.
    var searchedAt = -1000
    private var tracker: OpaquePointer?, latest: ScreenPicture?, waiting: [ScreenPicture] = [], bore = (x: 0.0, y: 0.0)
    /// `run`: how many pictures in a row it's been found in. `lost`: the same for not.
    private(set) var reading = AimReading(), run = 0, lost = 0, lookedAt = 0
    /// Its marks said it's this screen, and it's been in sight since. So whatever else looks like it doesn't matter.
    private(set) var named = false
    /// It has to be found again, by its marks or by a search.
    var isCold: Bool { reading.state == .lost }
    var newest: ScreenPicture? { waiting.last ?? latest }

    init(_ screen: UInt32) { self.screen = screen }
    deinit { aim_destroy(tracker) }

    func add(_ p: ScreenPicture) { waiting.append(p); trim(6) }
    func trim(_ n: Int) { if waiting.count > n { waiting.removeFirst(waiting.count - n) } }
    func aimAlong(_ bore: (x: Double, y: Double)) { self.bore = bore; if let tracker { aim_set_bore(tracker, bore.x, bore.y) } }
    /// It had the wrong screen, or there was nothing to see.
    func letGo() { if let tracker { aim_reset(tracker) }; reading = AimReading(); run = 0; named = false }
    func forgetLosses() { lost = 0 }

    /// Once for each camera picture at most.
    func look(_ eye: OpaquePointer, time: Double, frame: Int, _ effort: AimEffort) {
        for p in waiting {
            if tracker == nil || latest?.width != p.width || latest?.height != p.height {
                aim_destroy(tracker); tracker = aim_create(Int32(p.width), Int32(p.height)); aimAlong(bore)
            }
            p.luma.withUnsafeBufferPointer { aim_push_screen(tracker, $0.baseAddress!, Int32(p.width), p.time) }
            latest = p
        }
        waiting = []; lookedAt = frame
        guard let tracker else { return }
        reading = AimReading(aim_process(tracker, eye, Int32(number), effort), time: time); reading.screen = screen
        var dx = 0.0, dy = 0.0
        if reading.trusted, aim_locate(tracker, eye, 0.5, 0.5, &dx, &dy) != 0 { reading.middle = CGPoint(x: dx, y: dy) }
        lost = isCold ? lost + 1 : 0; run = isCold ? 0 : run + 1; named = lost < 3 && (named || reading.named)
    }
}

/// Matches one gun's camera to the screens, and says which one it's aimed at. Camera pictures come in on `queue`, screen pictures from anywhere.
public final class AimWorker: @unchecked Sendable {
    public struct Output: Sendable {
        public var reading: AimReading, moved: Bool
        /// On the few pictures where it's measured.
        public var light: Light?
        public var job: Job = .aiming
        public var photoLight: PhotoExposure.Sample?
    }
    /// What the camera's pictures are for.
    public enum Job: Sendable { case aiming, photos, nothing }

    public let queue = DispatchQueue(label: "lightgun.camera", qos: .userInteractive)
    private let onOutput: @Sendable (Output) -> Void
    private let onPicture: @Sendable (CameraPicture) -> Void

    private struct Shared {
        var inbox: [ScreenPicture] = [], screens: [UInt32]?, marks = ScreenMarks.none, markScale = 1.0, marksVisible = true, exposure = 0
        var job = Job.aiming, forget = false, wantsPicture = false, recorder: Recorder?
    }
    private let shared = OSAllocatedUnfairLock(initialState: Shared())

    // Only touched on `queue`.
    private var followers: [Follower] = [], current: Follower?, eye: OpaquePointer?, eyeSize = (0, 0)
    /// How many pictures in a row the current screen has held the aim.
    private var held = 0
    /// Another screen fits the same place better, but it isn't certain yet.
    private var waiting = false
    /// Another screen shows the same thing, so only marks can tell which one this is: how many more pictures to give them. Below 0 it has given up.
    private var alike = 0
    /// Pictures to let go by before searching again.
    private var rest = 0
    private var board: CameraBoard, bore = (x: 0.0, y: 0.0)
    private var frames = 0, thumb: [UInt8] = [], still = 0, light = Light(brightest: 255, high: 255, clipped: 0)
    private var roll = PhotoRoll()
    private var lastPhotoMeter: Double?
    private weak var lastRecorder: Recorder?

    public init(board: CameraBoard, onOutput: @escaping @Sendable (Output) -> Void, onPicture: @escaping @Sendable (CameraPicture) -> Void = { _ in }) {
        self.board = board; self.onOutput = onOutput; self.onPicture = onPicture
    }
    deinit { eye_destroy(eye) }

    public func push(_ p: ScreenPicture) {
        shared.withLock { s in
            if let on = s.screens, !on.contains(p.screen) { return }
            s.inbox.append(p)
            // Six of each screen is plenty. One that's busy mustn't push out the only picture of one that's still.
            if s.inbox.lazy.filter({ $0.screen == p.screen }).count > 6, let i = s.inbox.firstIndex(where: { $0.screen == p.screen }) { s.inbox.remove(at: i) }
        }
    }
    /// The screens to look for from now on. Without this it's every screen it's given pictures of. Their order is how the marks on them are numbered.
    public func use(screens: [UInt32]) { shared.withLock { s in s.screens = screens; s.inbox.removeAll { !screens.contains($0.screen) } } }
    /// What's drawn on the screens to look for.
    public func use(marks: ScreenMarks, scale: Double = 1, visible: Bool = true) {
        shared.withLock { s in
            // Reacquire when the geometry changes. A previous pose can
            // otherwise count as evidence for the wrong layout.
            if s.marks != marks || s.markScale != scale && marks != .none { s.forget = true }
            s.marks = marks
            s.markScale = scale
            s.marksVisible = visible
        }
    }
    /// How long the camera takes in light for each picture, in tenths of a millisecond. A moving gun smears it that much. 0 is not known.
    public func use(exposure: Int) { shared.withLock { $0.exposure = exposure } }
    public func use(for job: Job) { shared.withLock { $0.job = job } }
    /// Starts again with no idea where any screen is.
    public func forget() { shared.withLock { $0.forget = true } }
    public func wantPictures(_ on: Bool) { shared.withLock { $0.wantsPicture = on } }
    public func record(to r: Recorder?) { shared.withLock { $0.recorder = r } }
    public func configure(board: CameraBoard, boreX: Double, boreY: Double) {
        queue.async { [self] in
            if board != self.board { followers.forEach { $0.letGo() }; if let eye { eye_set_lens(eye, board.lens) } }
            self.board = board; bore = (boreX, boreY); followers.forEach { $0.aimAlong(bore) }
        }
    }
    /// The trigger was pulled at `time`. Hands over the steadiest picture from just before it, or nil if there's none yet.
    public func takePhoto(at time: Double, done: @escaping @Sendable (CameraPicture?) -> Void) { queue.async { [self] in done(roll.best(at: time)) } }

    /// Call on `queue`. `colour` is blue and red in turn, one pair for each four pixels, if there is any.
    public func process(_ luma: UnsafePointer<UInt8>, width: Int, height: Int, stride: Int, colour: UnsafePointer<UInt8>? = nil, colourStride: Int = 0, time: Double) {
        dispatchPrecondition(condition: .onQueue(queue))
        let now = shared.withLock { s in defer { s.inbox = []; s.forget = false }; return s }, recorder = now.recorder, screens = now.screens
        if let screens {
            followers.removeAll { !screens.contains($0.screen) }
            if let c = current, !screens.contains(c.screen) { change(to: nil) }
        }
        for p in now.inbox {
            if let f = followers.first(where: { $0.screen == p.screen }) { f.add(p) } else { let f = Follower(p.screen); f.aimAlong(bore); f.add(p); followers.append(f) }
        }
        for (i, f) in followers.enumerated() { f.number = screens?.firstIndex(of: f.screen) ?? i }
        if now.forget { followers.forEach { $0.letGo(); $0.forgetLosses() }; change(to: nil); rest = 0 }
        func picture(_ r: AimReading, colour: UnsafePointer<UInt8>?) -> CameraPicture {
            CameraPicture(luma, width: width, height: height, stride: stride, colour: colour, colourStride: colourStride, upsideDown: board.upsideDown, reading: r, time: time)
        }
        var reading = AimReading(); reading.time = time
        if now.job != .photos, !roll.isEmpty { roll = PhotoRoll(); lastPhotoMeter = nil }
        guard now.job == .aiming else {
            followers.forEach { $0.trim(2) }; held = 0; frames += 1
            var output = Output(reading: reading, moved: false, job: now.job)
            if now.job == .photos {
                let frame = picture(reading, colour: colour)
                roll.add(frame)
                // Keep metering independent of camera speed, including in dim light.
                if lastPhotoMeter.map({ time < $0 || time - $0 >= 0.10 }) ?? true {
                    lastPhotoMeter = time
                    output.photoLight = .init(histogram: Self.histogram(luma, width, height, stride, step: 8))
                }
                onOutput(output)
                onPicture(frame)
            } else {
                onOutput(output)
                if now.wantsPicture, frames % 4 == 0 { onPicture(picture(reading, colour: nil)) }
            }
            return
        }
        if let recorder {
            // A still screen may not send another picture, so begin with one of each, the one being aimed at first.
            if recorder !== lastRecorder { ([current].compactMap { $0 } + followers).compactMap(\.newest).forEach(recorder.add(screen:)) }
            now.inbox.forEach(recorder.add(screen:))
            recorder.add(camera: luma, width: width, height: height, stride: stride, time: time)
        }
        lastRecorder = recorder

        if frames % 10 == 0 { light = Light(Self.histogram(luma, width, height, stride, step: 4)) }
        // In plain black there's nothing to find.
        if light.brightest < Self.black { followers.forEach { $0.forgetLosses() }; held = 0 }
        else {
            if eyeSize != (width, height) { eye_destroy(eye); eye = eye_create(Int32(width), Int32(height), board.lens); eyeSize = (width, height); followers.forEach { $0.letGo() } }
            let start = hostTime()
            if let eye {
                var shapes = [Double](repeating: 0.5625, count: min(screens?.count ?? followers.count, Int(MARK_SCREENS)))
                for f in followers where f.number < shapes.count { if let p = f.newest { shapes[f.number] = Double(p.height) / Double(p.width) } }
                // While the overlay is hidden, skip spot detection and
                // matching. Keep the ambiguity check in aim() enabled so
                // identical displays can still request marks to settle it.
                let style = now.marksVisible ? now.marks : .none
                eye_set_marks_scaled(eye, style.style, shapes, Int32(shapes.count), now.markScale)
                eye_set_shutter(eye, Double(now.exposure) / 10_000)
                eye_see(eye, luma, Int32(stride), board.upsideDown ? 1 : 0, time)
                reading = aim(eye, time: time, marked: now.marks != .none, recording: recorder != nil)
            }
            reading.cost = (hostTime() - start) * 1000
        }
        reading.time = time
        // Screens that aren't being followed only need their newest pictures for when they are.
        for f in followers where f.lookedAt != frames { f.trim(2) }
        frames += 1
        let moved = moved(luma, width, height, stride)
        still = moved ? 0 : still + 1
        onOutput(Output(reading: reading, moved: moved, light: frames % 10 == 1 ? light : nil))
        if now.wantsPicture, frames % 4 == 0 { onPicture(picture(reading, colour: nil)) }
    }

    private func change(to f: Follower?) { current = f; held = 0; waiting = false; alike = 0 }

    /// Looks for as few screens as it can, and says where the gun is aiming. `marked`: there are marks to draw on them.
    private func aim(_ eye: OpaquePointer, time: Double, marked: Bool, recording: Bool) -> AimReading {
        guard let first = followers.first else { return AimReading() }
        if current == nil { change(to: first) }
        let c = current ?? first, others = followers.filter { $0 !== c }
        var looked: [Follower] = [], searched = false
        /// Marks are looked for on every screen in one go, a few milliseconds in all. This is how many of a screen's turned up, if that was done.
        func seen(_ f: Follower) -> Int32 { eye_marks(eye, Int32(f.number)) }
        /// Searching goes by what the screen shows as well, which takes about as long as a camera picture lasts.
        func look(_ f: Follower, search: Bool) {
            let wasCold = f.isCold; f.look(eye, time: time, frame: frames, search ? AIM_SEARCH : marked ? AIM_FIND : AIM_FOLLOW); looked.append(f)
            guard search, wasCold || f.reading.state != .following else { return }     // it was where it should be, so there was no need
            searched = true; f.searchedAt = frames
            // Once a screen has been lost a while, while there are marks to go by, or while recording, which needs every picture, search on one in four.
            // For a gun left lying around, one in fifteen.
            if f.isCold { rest = still > 300 ? 14 : recording || marked || f.lost > 30 ? 3 : 0 }
        }
        /// Whose turn it is to be searched for, one in each picture at most. A screen lost a moment ago goes first, then whichever has waited longest.
        func turn(_ cold: [Follower], now: Bool = false) -> Follower? {
            if rest > 0, !now, !looked.contains(where: { (1...2).contains($0.run) }) { rest -= 1; return nil }
            return cold.first { $0 === c && (1...2).contains($0.lost) } ?? cold.min { $0.searchedAt < $1.searchedAt }
        }

        let wasCold = c.isCold; var next = wasCold ? turn(followers.filter(\.isCold)) : nil
        // While it barely matches it may be the wrong place, so it can look elsewhere as well.
        look(c, search: wasCold ? next === c : !marked || c.reading.marks == 0 && c.reading.score < 0.7)
        let holds = c.reading.trusted && c.reading.isOnScreen
        held = holds ? held + 1 : c.lost < 3 && held > 0 ? held : 0
        if c.lost > 2 { alike = 0 }
        if held == 1, marked, !c.named, alike == 0, let p = c.newest, others.contains(where: { !$0.named && $0.newest?.looksLike(p) == true }) { alike = 90 }
        // While the aim is on this screen the others don't matter. But screens can look alike. So when it has only just been found by what it shows,
        // each of the others gets a try, one in each picture, and again once or twice soon after. Marks don't look alike, so they settle it,
        // and another screen's showing clearer is a reason to look too.
        let check = holds && !c.named && (untried(besides: c) || [10, 40].contains { (1...max(others.count, 1)).contains(held - $0) })
        if !holds || waiting || check || others.contains(where: { seen($0) > seen(c) }) {
            if !wasCold, !c.isCold, !searched { next = turn(others.filter(\.isCold), now: check) }
            for f in others where !f.isCold || f === next || seen(f) > 0 { look(f, search: f === next) }
        }
        var r = choose(from: looked.filter { !$0.isCold }, c, marked: marked)
        if let now = current, !now.named, untried(besides: now) { r.trusted = false }
        return r
    }
    /// Whether this screen was only just found, and some other one hasn't had its try lately.
    private func untried(besides c: Follower) -> Bool { held < followers.count && followers.contains { $0 !== c && $0.isCold && frames - $0.searchedAt > 20 } }

    private func choose(from found: [Follower], _ c: Follower, marked: Bool) -> AimReading {
        var c = c, wait = false
        for f in found where f !== c {
            let new = f.reading, old = c.reading
            if !found.contains(where: { $0 === c }) {
                if new.trusted { c = f }                                // the only one in view
            } else if Self.samePlace(new, old) {
                // Both think they're the same patch of the picture. Only one can be right, so go by the marks, or else the better match.
                if marked, !c.named, !f.named, alike == 0, abs(new.score - old.score) < 0.03 { alike = 90 }
                if f.named != c.named ? f.named : new.score > old.score + 0.03 { if new.trusted { c.letGo(); c = f } else { wait = true } }
                else if old.trusted { f.letGo(); rest = max(rest, 3) }
            } else if new.trusted, new.isOnScreen, !(old.trusted && old.isOnScreen) { c = f }
        }
        if c !== current { let still = alike; change(to: c); alike = still }
        waiting = wait
        // Until one is trusted, show whatever there is.
        var r = c.reading.state == .lost || !found.contains { $0 === c } ? found.first { !$0.isCold }?.reading ?? AimReading() : c.reading
        if wait || r.screen != c.screen { r.trusted = false }
        // Say it can't manage without marks, which brings them up. If a second and a half of them doesn't help, the better match will have to do.
        if c.named { alike = 0 } else if alike > 0 { alike -= 1; if alike == 0 { alike = -1 } else { r.trusted = false; r.plainScore = 0 } }
        return r
    }
    /// Whether the middle of either screen is inside the other.
    private static func samePlace(_ a: AimReading, _ b: AimReading) -> Bool {
        func inside(_ p: CGPoint, _ q: [CGPoint]) -> Bool {
            let turns = (0..<4).map { i in let a = q[i], b = q[(i + 1) % 4]; return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) }
            return turns.allSatisfy { $0 > 0 } || turns.allSatisfy { $0 < 0 }
        }
        func middle(_ q: [CGPoint]) -> CGPoint { CGPoint(x: q.map(\.x).reduce(0, +) / 4, y: q.map(\.y).reduce(0, +) / 4) }
        guard a.corners.count == 4, b.corners.count == 4 else { return false }
        return inside(middle(a.corners), b.corners) || inside(middle(b.corners), a.corners)
    }

    /// Below this nothing in the picture can be a screen. The camera's black is 16.
    public static let black: UInt8 = 36
    private static func histogram(_ p: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ stride: Int, step: Int) -> [Int] {
        var counts = [Int](repeating: 0, count: 256)
        for y in Swift.stride(from: step / 2, to: h, by: step) {
            for x in Swift.stride(from: step / 2, to: w, by: step) { counts[Int(p[y * stride + x])] += 1 }
        }
        return counts
    }

    /// Whether the picture changed since a third of a second ago.
    private func moved(_ p: UnsafePointer<UInt8>, _ w: Int, _ h: Int, _ stride: Int) -> Bool {
        guard frames % 20 == 0 else { return false }
        var now: [UInt8] = []; now.reserveCapacity(1200)
        for y in Swift.stride(from: 8, to: h, by: 16) { for x in Swift.stride(from: 8, to: w, by: 16) { now.append(p[y * stride + x]) } }
        defer { thumb = now }
        guard thumb.count == now.count else { return false }
        return zip(now, thumb).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) > 24 ? 1 : 0) } > now.count / 40
    }
}

extension AimReading {
    public init(_ r: AimResult, time: Double) {
        self.init()
        state = r.state == AIM_LOST ? .lost : r.state == AIM_ACQUIRED ? .found : .following
        trusted = r.trusted != 0; x = r.x; y = r.y; score = r.score; plainScore = r.plain; marks = Int(r.marks); named = r.named != 0; self.time = time
        if state != .lost {
            corners = withUnsafeBytes(of: r.corners) { raw in
                let v = raw.bindMemory(to: Double.self); return (0..<4).map { CGPoint(x: v[2 * $0], y: v[2 * $0 + 1]) }
            }
        }
    }
}

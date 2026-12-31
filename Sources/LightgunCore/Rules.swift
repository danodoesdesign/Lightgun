import Foundation

/// One camera frame's result.
public struct AimReading: Sendable, Equatable {
    public enum State: Sendable { case lost, found, following }
    public var state = State.lost
    public var trusted = false
    public var x = 0.5, y = 0.5
    public var score = 0.0
    /// Screen corners in camera pixels: top left, top right, bottom right, bottom left.
    public var corners: [CGPoint] = []
    public var time = 0.0
    /// The display being aimed at.
    public var screen: UInt32 = 0
    public var isOnScreen: Bool { (0...1).contains(x) && (0...1).contains(y) }
    /// How well the picture alone matches, leaving out the marks on the screen. The same as `score` when there are none.
    public var plainScore = 0.0
    /// How many of the screen's marks were seen.
    public var marks = 0
    /// They were clear enough to say that it's this screen, and not another that shows the same.
    public var named = false
    /// Where the middle of the screen is in the picture, as an offset from the picture's middle in fractions of its size.
    public var middle: CGPoint?
    /// Milliseconds spent matching.
    public var cost = 0.0
    public init() {}
}

/// How much the pointer's movement is steadied.
public enum Smoothing: String, Codable, Sendable, CaseIterable, Identifiable {
    case off, little, more
    public var id: String { rawValue }
    public var title: String { switch self { case .off: "Off"; case .little: "A little"; case .more: "More" } }
}

/// Steadies the aim. The numbers were chosen on the recording of a real hand from 28 December 2026.
/// Shake left while aiming slowly, and how far it trails quick movements, on a screen 1920 wide:
/// no filter 3.5 px and 0 ms, off 3.7 px and -4 ms, a little 2.7 px and 14 ms, more 2.2 px and 28 ms.
public struct AimFilter: Sendable {
    public var smoothing: Smoothing
    private var x = (p: 0.0, v: 0.0), y = (p: 0.0, v: 0.0), raw = (x: 0.0, y: 0.0), last: Double?
    public init(_ smoothing: Smoothing = .off) { self.smoothing = smoothing }
    public mutating func reset() { last = nil }

    public mutating func update(x mx: Double, y my: Double, time: Double) -> (x: Double, y: Double) {
        guard let t = last, time > t, time - t < 0.12 else { return start(mx, my, time) }
        let dt = time - t; last = time
        // A big jump is a new aim, not noise to smooth away.
        if hypot(mx - (smoothing == .off ? x.p + x.v * dt : raw.x), my - (smoothing == .off ? y.p + y.v * dt : raw.y)) > 0.2 { return start(mx, my, time) }
        defer { raw = (mx, my) }
        switch smoothing {
        case .off: return quick(mx, my, dt)
        case .little: return steady(mx, my, dt, still: 3, moving: 15)
        case .more: return steady(mx, my, dt, still: 1, moving: 8)
        }
    }
    private mutating func start(_ mx: Double, _ my: Double, _ time: Double) -> (x: Double, y: Double) {
        last = time; x = (mx, 0); y = (my, 0); raw = (mx, my); return (mx, my)
    }
    /// Barely smoothed, and looks a little ahead in quick movements to make up for the camera's delay.
    private mutating func quick(_ mx: Double, _ my: Double, _ dt: Double) -> (x: Double, y: Double) {
        func step(_ s: inout (p: Double, v: Double), _ m: Double) {
            let guess = s.p + s.v * dt, miss = m - guess
            s.p = guess + 0.7 * miss; s.v += 0.1 * miss / dt
        }
        step(&x, mx); step(&y, my)
        // Looking ahead magnifies hand shake, so only do it when the gun is really moving.
        let lead = 0.02 * min(max((speed - 0.3) / 0.9, 0), 1)
        return (x.p + x.v * lead, y.p + y.v * lead)
    }
    /// Steadier the slower the gun moves (a "one euro" filter): `still` and `moving` set how freely it follows.
    private mutating func steady(_ mx: Double, _ my: Double, _ dt: Double, still: Double, moving: Double) -> (x: Double, y: Double) {
        func share(_ rate: Double) -> Double { 1 / (1 + 1 / (2 * .pi * rate * dt)) }
        let k = share(1); x.v += k * ((mx - raw.x) / dt - x.v); y.v += k * ((my - raw.y) / dt - y.v)
        let follow = share(still + moving * speed)
        x.p += follow * (mx - x.p); y.p += follow * (my - y.p); return (x.p, y.p)
    }
    /// In screen widths a second.
    private var speed: Double { hypot(x.v, y.v * 0.5625) }
}

/// Works out where the sights point, from a few shots at the middle of the screen.
public struct SightCalibration: Sendable {
    public static let shots = 3
    private var seen: [(time: Double, at: CGPoint)] = [], hits: [CGPoint] = []
    /// The last pull didn't count, because the screen wasn't in view.
    public private(set) var missed = false
    public init() {}
    public var count: Int { hits.count }

    public mutating func see(_ r: AimReading) {
        if let m = r.middle { seen.append((r.time, m)) }
        seen.removeAll { r.time - $0.time > 0.5 }
    }
    /// The trigger was pulled. Pulling it jerks the gun, so this goes by where it was just before.
    public mutating func shoot(at time: Double) {
        let before = seen.filter { (0.03...0.2).contains(time - $0.time) }.map(\.at)
        missed = before.count < 3
        if !missed, hits.count < Self.shots { hits.append(Self.middle(before)) }
    }
    /// Where the barrel should be taken to point, once there are enough shots. The odd wild shot doesn't matter.
    public var result: CGPoint? { hits.count < Self.shots ? nil : Self.middle(hits) }
    private static func middle(_ p: [CGPoint]) -> CGPoint {
        let x = p.map(\.x).sorted(), y = p.map(\.y).sorted(); return CGPoint(x: x[x.count / 2], y: y[y.count / 2])
    }
}

/// macOS moves a pointer like the gun's on whichever screen the pointer is already on. When that isn't the screen the gun aims at,
/// this says whether to fetch it. A gun lying on the desk mustn't take the pointer from someone using the mouse next door.
public struct PointerRule: Sendable {
    private var from: (x: Double, y: Double)?, wanted = false
    public init() {}
    public mutating func onScreen() { from = nil; wanted = false }
    /// The gun aims at another screen now, so where it was on the last one means nothing.
    public mutating func changedScreen() { from = nil }
    /// The trigger was pulled, so the gun is certainly in use.
    public mutating func fired() { wanted = true }
    /// Call while the pointer is on another screen.
    public mutating func shouldFetch(x: Double, y: Double) -> Bool {
        guard (0...1).contains(x), (0...1).contains(y) else { return false }
        guard let f = from else { from = (x, y); return wanted }
        return wanted || hypot(x - f.x, y - f.y) > 0.015
    }
}

/// The pointer is hidden from a gun's click on. This says when something else has moved it, so it can be shown again.
public struct HiddenPointerRule: Sendable {
    private var clickedAt = 0.0, rest: CGPoint?
    public init() {}
    /// A gun moves or clicks it now.
    public mutating func clicked(at time: Double) { clickedAt = time; rest = nil }
    /// Call every so often with where it is.
    public mutating func movedAway(_ p: CGPoint, time: Double) -> Bool {
        guard time - clickedAt > 0.1 else { return false }      // the gun's own moves can take a moment to arrive
        guard let r = rest else { rest = p; return false }
        return hypot(p.x - r.x, p.y - r.y) > 2
    }
}

/// Decides whether the gun is pointing off the screen, rather than just lost.
public struct OffScreenRule: Sendable {
    private var lastTrusted: (x: Double, y: Double, time: Double)?
    public private(set) var isOff = false
    public init() {}
    public mutating func update(_ r: AimReading) -> Bool {
        if r.trusted {
            lastTrusted = (r.x, r.y, r.time)
            let out = max(-r.x, r.x - 1, -r.y, r.y - 1)
            if out > 0.02 { isOff = true } else if out < 0 { isOff = false }
        } else if let l = lastTrusted, r.state == .lost, r.time - l.time > 0.15 {
            // The screen left the picture. That's off screen only if the aim was heading out over an edge.
            if min(l.x, 1 - l.x, l.y, 1 - l.y) < 0.08 { isOff = true }
        }
        return isOff
    }
}

/// Decides when the marks show, and on which screens.
public struct MarkRule: Sendable {
    public enum Place: Sendable, Equatable { case nowhere, everywhere, only(UInt32) }
    public private(set) var showing = Place.nowhere
    private var badSince: Double?, goodSince: Double?, shownAt = -1e9, hiddenAt = -1e9, hold = 2.0, activeAt = -1e9
    private var on: (screen: UInt32, since: Double, last: Double)?
    public init() {}

    /// `inUse`: the gun moved or a button was pressed. A gun lying on the desk shouldn't light up the screens.
    public mutating func update(_ r: AimReading, inUse: Bool) -> Place {
        let time = r.time; if inUse { activeAt = time }
        // It goes by how well the picture alone matches, as that's all there is once the marks are gone.
        let good = r.trusted && r.plainScore >= 0.65
        if good { badSince = nil; goodSince = goodSince ?? time } else { goodSince = nil; badSince = badSince ?? time }
        if r.trusted { on = (r.screen, on.flatMap { $0.screen == r.screen ? $0.since : nil } ?? time, time) } else if let o = on, time - o.last > 0.3 { on = nil }
        let active = time - activeAt < 15
        if showing == .nowhere, active, let b = badSince, time - b > 0.3 {
            // Needed again straight after fading: this picture needs them, so keep them longer.
            hold = time - hiddenAt < 5 ? min(hold * 4, 60) : 2
            showing = .everywhere; shownAt = time
        } else if showing != .nowhere, (goodSince.map { time - max($0, shownAt) > hold } ?? false) || (!good && !active) {
            showing = .nowhere; hiddenAt = time
        }
        // The other screens don't need them once it has settled on one.
        if showing != .nowhere {
            if let on, time - on.since > 1 { showing = .only(on.screen) } else if on.map({ showing != .only($0.screen) }) ?? true { showing = .everywhere }
        }
        return showing
    }
}

/// How bright a camera picture is. Black is 16 and the brightest it can show is 235.
public struct Light: Sendable, Equatable {
    /// `high` is brighter than all but a fiftieth of the picture, so a lamp doesn't count for much. `clipped` is the share that's as bright as it goes.
    public var brightest: UInt8, high: UInt8, clipped: Double
    public init(brightest: UInt8, high: UInt8, clipped: Double) { self.brightest = brightest; self.high = high; self.clipped = clipped }
    /// From how many spots there are of each brightness.
    init(_ counts: [Int]) {
        let all = counts.reduce(0, +); var left = all / 50, high = 255
        while high > 0, left >= counts[high] { left -= counts[high]; high -= 1 }
        self.init(brightest: UInt8(counts.lastIndex { $0 > 0 } ?? 0), high: UInt8(high), clipped: Double(counts[234...].reduce(0, +)) / Double(max(all, 1)))
    }
}

/// Keeps the camera's exposure right. Too bright is far worse than too dark: pale things all turn the same white, and matching goes by detail.
/// In simulation a screen 20 times too dark still matches at 0.87, while one 2.5 times too bright manages 0.6 and at 4 times it's lost.
public struct AutoExposure: Sendable {
    /// In tenths of a millisecond. A 120 Hz projector draws a whole picture in 8.3 ms, so its colours don't show as bands at the longer two.
    public static let steps = [19, 39, 83, 167], usual = 83
    public private(set) var exposure = Self.usual
    private var changedAt: Double?, brightSince: Double?, darkSince: Double?
    public init() {}

    /// Returns the exposure to change to, when it's time to.
    public mutating func update(_ l: Light, time: Double) -> Int? {
        let changed = changedAt ?? time; changedAt = changed
        guard time - changed > 0.35 else { return nil }        // the camera needs a moment to change
        let i = Self.steps.firstIndex(of: exposure)!, light = pow(max(Double(l.high) - 16, 0) / 219, 2.2)
        func go(_ j: Int) -> Int { exposure = Self.steps[j]; changedAt = time; brightSince = nil; darkSince = nil; return exposure }
        if l.clipped > 0.03, i > 0 { darkSince = nil; let since = brightSince ?? time; brightSince = since; return time - since > 0.15 ? go(i - 1) : nil }
        brightSince = nil
        // Longer only if that leaves plenty of room, and past the usual one only in the dark.
        guard i + 1 < Self.steps.count else { darkSince = nil; return light > 0.15 ? go(i - 1) : nil }
        let next = light * Double(Self.steps[i + 1]) / Double(exposure)
        guard next < (exposure < Self.usual ? 0.5 : 0.06) else { darkSince = nil; return nil }
        let since = darkSince ?? time; darkSince = since; return time - since > 1 ? go(i + 1) : nil
    }
}

/// Tries every kind of mark at every exposure on the real screen, and keeps the one that finds it best.
public struct FindingTest: Sendable {
    public struct Way: Sendable, Hashable {
        public var marks: ScreenMarks, exposure: Int
        public init(_ marks: ScreenMarks, _ exposure: Int) { self.marks = marks; self.exposure = exposure }
    }
    /// `found` is the share of pictures in which it knew where the gun was aiming, starting from nothing twice.
    /// The gun is held on the middle of the screen, so an aim near the edge is a mistake and doesn't count.
    public struct Result: Sendable, Equatable { public var found = 0.0, score = 0.0, cost = 0.0 }
    public enum Step: Sendable, Equatable { case use(Way), forget, done }
    /// In tenths of a millisecond. A 120 Hz projector takes 8.3 ms to draw a picture, colours and all, so shorter can show bands.
    public static let exposures = [39, 83, 167]
    /// The camera is slower to change than the marks, so its exposure changes least often.
    public static let ways = exposures.flatMap { e in ScreenMarks.allCases.map { Way($0, e) } }
    /// Seconds for the camera to change its exposure, for new marks to reach the screen, and to look for it each time.
    private static let camera = 0.6, marks = 0.35, look = 0.45

    private var index = 0, start: Double?, forgot = 0, forgotAt = 0.0, seen = (count: 0, found: 0, score: 0.0, cost: 0.0)
    public private(set) var results: [Way: Result] = [:]
    public init() {}
    /// The way it has just finished with, only at the moment it moves on.
    public var last: (way: Way, result: Result)? { forgot == 0 && index > 0 ? results[Self.ways[index - 1]].map { (Self.ways[index - 1], $0) } : nil }
    public var current: Way? { Self.ways.indices.contains(index) ? Self.ways[index] : nil }
    public var progress: Double { Double(index) / Double(Self.ways.count) }
    public static var seconds: Int {
        Int((Double(exposures.count) * camera + Double(ways.count - exposures.count) * marks + Double(ways.count) * 2 * look).rounded(.up))
    }

    /// Call with every reading. Says what to do next, when it's time to.
    public mutating func update(_ r: AimReading) -> Step? {
        guard let way = current else { return nil }
        guard let start else { start = r.time; return .use(way) }
        let t = r.time - start, settle = index == 0 || Self.ways[index - 1].exposure != way.exposure ? Self.camera : Self.marks
        if forgot < 2, t > settle + Double(forgot) * Self.look { forgot += 1; forgotAt = r.time; return .forget }
        // It's given a tenth of a second to find its feet.
        if forgot > 0, r.time - forgotAt > 0.1 {
            seen.count += 1; seen.cost += r.cost
            if r.trusted, abs(r.x - 0.5) < 0.35, abs(r.y - 0.5) < 0.35 { seen.found += 1; seen.score += r.score }
        }
        guard t > settle + 2 * Self.look else { return nil }
        let n = Double(max(seen.count, 1)); results[way] = Result(found: Double(seen.found) / n, score: seen.score / Double(max(seen.found, 1)), cost: seen.cost / n)
        index += 1; self.start = r.time; forgot = 0; seen = (0, 0, 0, 0)
        return current.map { .use($0) } ?? .done
    }

    /// The best way, if any found the screen at least half the time. When it's close, the one that puts less on the screen wins.
    public var best: Way? {
        guard let top = results.values.map(\.found).max(), top >= 0.5 else { return nil }
        return Self.ways.filter { results[$0].map { $0.found > top - 0.04 } ?? false }
            .min { (ScreenMarks.allCases.firstIndex(of: $0.marks)!, abs($0.exposure - 83)) < (ScreenMarks.allCases.firstIndex(of: $1.marks)!, abs($1.exposure - 83)) }
    }
}

/// Works out this gun's button order from raw reports.
public struct ButtonLearner: Sendable {
    public private(set) var slots: [UInt8] = []
    private var ready = false
    public init() {}
    public var next: GunButton? { slots.count < 10 ? GunButton.display[slots.count] : nil }
    /// In `GunButton` order, once every button has been pressed.
    public var result: [UInt8]? {
        guard slots.count == 10 else { return nil }
        return GunButton.allCases.map { slots[GunButton.display.firstIndex(of: $0)!] }
    }
    public mutating func update(first: UInt8, second: UInt8) {
        let bits = (0..<8).filter { first >> $0 & 1 == 1 }.map { UInt8($0) } + (0..<8).filter { second >> $0 & 1 == 1 }.map { UInt8(16 + $0) }
        if bits.isEmpty { ready = true; return }
        guard ready, bits.count == 1, next != nil, !slots.contains(bits[0]) else { return }
        slots.append(bits[0]); ready = false
    }
}

// Runs a recording through the matching and says how it went. For tuning.
//   aimreplay <file.lgrec> [--lens -0.1489] [--fit-lens] [--csv out.csv] [--pictures folder]
//   aimreplay <file.lgrec> --cold [--every 20] [--turns 0,45,90] [--shift 0,0.2]
//     Forgets the aim before each try, turns the camera picture (and slides it, so part of the screen leaves the view),
//     and checks the answer against the ordinary run. Turning about the middle doesn't change where the middle points.
//   aimreplay <file.lgrec> --spin 90
//     Follows the whole recording while the gun also rolls, by this many degrees a second.
// A recording can hold several screens. These all go by the first one, or add --screen 1 for the second and so on.
//   aimreplay <file.lgrec> --decoy
//     Plays it through the app's own code beside a second screen that isn't really there, and counts how often it's fooled.
import AimCore
import Foundation
import LightgunCore

struct Frame { var luma: [UInt8], w: Int, h: Int, time: Double, screens: Range<Int> }
struct Recorded { var info: RecordingInfo, frames: [Frame] = [], screens: [ScreenPicture] = [] }

func load(_ file: URL, screen whichScreen: UInt32) throws -> Recorded {
    var reader = try RecordingReader(file: file), r = Recorded(info: reader.info), from = 0
    while let packet = try reader.next() {
        switch packet {
        case .screen(let p): if p.screen == whichScreen { r.screens.append(p) }
        case .camera(let l, let w, let h, let t): r.frames.append(Frame(luma: l, w: w, h: h, time: t, screens: from..<r.screens.count)); from = r.screens.count
        }
    }
    return r
}

final class Tracker {
    let t: OpaquePointer, eye: OpaquePointer, upsideDown: Bool
    init(_ r: Recorded, lens: Double?, bore: (Double, Double)? = nil) {
        let f = r.frames[0], p = r.screens[0]
        t = aim_create(Int32(p.width), Int32(p.height)); eye = eye_create(Int32(f.w), Int32(f.h), lens ?? r.info.lens); upsideDown = r.info.upsideDown
        aim_set_bore(t, bore?.0 ?? r.info.boreX, bore?.1 ?? r.info.boreY); eye_set_shutter(eye, Double(r.info.exposure) / 10_000)
    }
    deinit { aim_destroy(t); eye_destroy(eye) }
    func push(_ p: ScreenPicture) { aim_push_screen(t, p.luma, Int32(p.width), p.time) }
    func look(_ luma: [UInt8], _ f: Frame) -> AimResult { eye_see(eye, luma, Int32(f.w), upsideDown ? 1 : 0, f.time); return aim_process(t, eye, 0, AIM_SEARCH) }
}

/// The same picture with the gun rolled by `degrees`, then swung sideways by `shift` half picture widths.
/// It's straightened and bent again on the way, as the real lens would.
func turned(_ f: Frame, _ degrees: Double, shift: Double = 0, lens k: Double) -> [UInt8] {
    if degrees == 0, shift == 0 { return f.luma }
    let a = degrees * .pi / 180, c = cos(a), s = sin(a), half = Double(f.w) / 2, cx = half - 0.5, cy = Double(f.h) / 2 - 0.5
    var out = [UInt8](repeating: 18, count: f.w * f.h)
    for y in 0..<f.h { for x in 0..<f.w {
        var dx = (Double(x) - cx) / half, dy = (Double(y) - cy) / half
        if shift != 0 { let q = 1 / (1 + k * (dx * dx + dy * dy)); dx = dx * q - shift; dy *= q; let b = bend(k, dx * dx + dy * dy); dx *= b; dy *= b }
        let u = (c * dx + s * dy) * half + cx, v = (-s * dx + c * dy) * half + cy
        guard u >= 0, v >= 0, u < Double(f.w - 1), v < Double(f.h - 1) else { continue }
        let i = Int(v) * f.w + Int(u), p = u - floor(u), q = v - floor(v)
        func l(_ k: Int) -> Double { Double(f.luma[k]) }
        out[y * f.w + x] = UInt8((l(i) * (1 - p) + l(i + 1) * p) * (1 - q) + (l(i + f.w) * (1 - p) + l(i + f.w + 1) * p) * q)
    } }
    return out
}
func bend(_ k: Double, _ r2: Double) -> Double { 2 / (1 + max(0, 1 - 4 * k * r2).squareRoot()) }

func at(_ v: [Double], _ q: Double) -> Double { v.isEmpty ? 0 : v.sorted()[min(Int(Double(v.count) * q), v.count - 1)] }
struct Run { var readings: [AimReading] = [], costs: [Double] = []
    var jumps: Int { zip(readings, readings.dropFirst()).filter { $0.trusted && $1.trusted && $1.time - $0.time < 0.04 && hypot($0.x - $1.x, $0.y - $1.y) > 0.05 }.count }
}

func replay(_ r: Recorded, lens: Double? = nil, spin: Double = 0) -> Run {
    let t = Tracker(r, lens: lens); var run = Run()
    for f in r.frames {
        for i in f.screens { t.push(r.screens[i]) }
        let l = turned(f, spin * (f.time - r.frames[0].time), lens: lens ?? r.info.lens), start = hostTime()
        run.readings.append(AimReading(t.look(l, f), time: f.time)); run.costs.append((hostTime() - start) * 1000)
    }
    return run
}
func show(_ s: Run, _ label: String) {
    let scores = s.readings.map(\.score), n = max(s.readings.count, 1)
    print(String(format: "%@: %d pictures, trusted %.1f%%, jumps %d, score median %.3f low %.3f, %.1f ms typical %.1f ms slow",
                 label, s.readings.count, 100 * Double(s.readings.filter(\.trusted).count) / Double(n), s.jumps, at(scores, 0.5), at(scores, 0.05), at(s.costs, 0.5), at(s.costs, 0.95)))
}

let args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? { args.firstIndex(of: name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
guard let path = args.first, !path.hasPrefix("-") else { print("aimreplay <file.lgrec> [options], see the top of its source"); exit(1) }
let file = URL(fileURLWithPath: path), rec = try load(file, screen: option("--screen").flatMap(UInt32.init) ?? 0), lens = option("--lens").flatMap(Double.init)
guard !rec.frames.isEmpty, !rec.screens.isEmpty else { print("Nothing in that recording"); exit(1) }
if args.contains("--decoy") {
    // On both at once: one shows the same picture in a laptop's shape, the other a mirrored copy.
    func same(_ p: ScreenPicture) -> ScreenPicture {
        let h = 414, luma = (0..<h * p.width).map { p.luma[($0 / p.width) * p.height / h * p.width + $0 % p.width] }
        return ScreenPicture(screen: 7, width: p.width, height: h, luma: luma, time: p.time)
    }
    func mirrored(_ p: ScreenPicture) -> ScreenPicture {
        ScreenPicture(screen: 7, width: p.width, height: p.height, luma: (0..<p.luma.count).map { p.luma[$0 / p.width * p.width + p.width - 1 - $0 % p.width] }, time: p.time)
    }
    final class Tally: @unchecked Sendable { var right = 0, fooled = 0, costs: [Double] = [] }
    let tries: [(String, (ScreenPicture) -> ScreenPicture)] = [("mirrored", mirrored), ("same picture, other shape", same)]
    for (name, change) in tries { for decoyFirst in [false, true] {
        let t = Tally(), w = AimWorker(board: .init(lens: lens ?? rec.info.lens, upsideDown: rec.info.upsideDown)) { o in
            if o.reading.trusted { if o.reading.screen == 7 { t.fooled += 1 } else { t.right += 1 } }; t.costs.append(o.reading.cost)
        }
        var last = 0
        for f in rec.frames {
            for i in f.screens { let p = rec.screens[i]; for q in decoyFirst ? [change(p), p] : [p, change(p)] { w.push(q) } }
            w.queue.sync { w.process(f.luma, width: f.w, height: f.h, stride: f.w, time: f.time) }; last += 1
        }
        let c = t.costs.sorted(); print("decoy \(name)\(decoyFirst ? ", seen first" : ""): \(last) pictures, right \(t.right), fooled \(t.fooled), \(String(format: "%.1f ms typical, %.1f ms slow", c[c.count / 2], c[c.count * 95 / 100]))")
    } }
    exit(0)
}
func each(_ n: Int, _ body: @Sendable @escaping (Int) -> Void) { DispatchQueue.concurrentPerform(iterations: n, execute: body) }

if args.contains("--fit-lens") {
    let lenses = stride(from: -0.22, through: -0.08, by: 0.01).map { $0 }, lock = NSLock()
    nonisolated(unsafe) var out = [Run?](repeating: nil, count: lenses.count)
    each(lenses.count) { i in let r = replay(rec, lens: lenses[i]); lock.withLock { out[i] = r } }
    for (l, r) in zip(lenses, out) { show(r!, String(format: "lens %.2f", l)) }
} else if args.contains("--cold") {
    let truth = replay(rec, lens: lens).readings, every = option("--every").flatMap(Int.init) ?? 20
    let turns = (option("--turns") ?? "0,30,60,90,120,150,180,270").split(separator: ",").compactMap { Double($0) }
    let shifts = (option("--shift") ?? "0").split(separator: ",").compactMap { Double($0) }
    let picks = Array(stride(from: 30, to: rec.frames.count - 6, by: every)).filter { truth[$0].trusted }
    for shift in shifts { for turn in turns {
        let lock = NSLock(); nonisolated(unsafe) var found = 0, wrong = 0, tried = 0, miss: [Double] = [], cost: [Double] = [], waits: [Double] = []
        let lanes = 8
        each(lanes) { lane in
            let t = Tracker(rec, lens: lens), base = Tracker(rec, lens: lens)
            for k in stride(from: lane, to: picks.count, by: lanes) {
                let i = picks[k]; aim_reset(t.t); aim_reset(base.t)
                for j in max(0, i - 25)...i { for s in rec.frames[j].screens { t.push(rec.screens[s]); base.push(rec.screens[s]) } }
                // Where the shifted picture's middle really points: aim the barrel at the same spot of the unshifted one.
                let a = turn * .pi / 180, b = shift * bend(lens ?? rec.info.lens, shift * shift) / 2
                aim_set_bore(base.t, -b * cos(a), b * sin(a) * Double(rec.frames[i].w) / Double(rec.frames[i].h))
                var counted = false
                for n in 0..<6 {
                    let f = rec.frames[i + n]
                    if n > 0 { for s in f.screens { t.push(rec.screens[s]); base.push(rec.screens[s]) } }
                    let want = base.look(f.luma, f), l = turned(f, turn, shift: shift, lens: lens ?? rec.info.lens), start = hostTime()
                    let r = t.look(l, f), ms = (hostTime() - start) * 1000
                    if n == 0 { lock.withLock { cost.append(ms) } }
                    let tx = shift == 0 ? truth[i + n].x : want.x, ty = shift == 0 ? truth[i + n].y : want.y
                    // Only aims that are still on the screen count.
                    if !counted, shift == 0 || want.trusted != 0 && (0...1).contains(tx) && (0...1).contains(ty) { counted = true; lock.withLock { tried += 1 } }
                    guard r.trusted != 0 else { continue }
                    guard counted else { continue }
                    let e = 100 * hypot(r.x - tx, (r.y - ty) * 0.5625)
                    lock.withLock { if e < 5 { found += 1; miss.append(e); waits.append(Double(n + 1)) } else { wrong += 1 } }; break
                }
            }
        }
        print(String(format: "turned %3.0f°, slid %.2f: found %3d of %d, wrong %d, miss median %.2f%% worst %.2f%%, after %.0f pictures, search %.0f ms typical %.0f ms slow",
                     turn, shift, found, tried, wrong, at(miss, 0.5), miss.max() ?? 0, at(waits, 0.5), at(cost, 0.5), at(cost, 0.95)))
    } }
} else {
    let spin = option("--spin").flatMap(Double.init) ?? 0, run = replay(rec, lens: lens, spin: spin)
    show(run, file.lastPathComponent)
    if spin != 0 {
        let truth = replay(rec, lens: lens).readings
        let e = zip(run.readings, truth).filter { $0.trusted && $1.trusted }.map { 100 * hypot($0.x - $1.x, ($0.y - $1.y) * 0.5625) }
        print(String(format: "against the unturned run: miss median %.2f%%, slow end %.2f%%, over 5%%: %d", at(e, 0.5), at(e, 0.95), e.filter { $0 > 5 }.count))
    }
    if let out = option("--csv") {
        var s = "time,state,trusted,x,y,score,cost,x0,y0,x1,y1,x2,y2,x3,y3\n"
        for (r, c) in zip(run.readings, run.costs) {
            s += "\(r.time),\(r.state),\(r.trusted ? 1 : 0),\(r.x),\(r.y),\(r.score),\(c)" + r.corners.map { ",\($0.x),\($0.y)" }.joined() + "\n"
        }
        try s.write(toFile: out, atomically: true, encoding: .utf8)
    }
    if let out = option("--pictures") {
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        func save(_ l: [UInt8], _ w: Int, _ h: Int, _ name: String) throws { try (Data("P5 \(w) \(h) 255\n".utf8) + Data(l)).write(to: URL(fileURLWithPath: out + "/" + name)) }
        for i in stride(from: 0, to: rec.frames.count, by: option("--every").flatMap(Int.init) ?? 150) {
            let f = rec.frames[i]; try save(f.luma, f.w, f.h, String(format: "%04d-camera.pgm", i))
            if f.screens.upperBound > 0 { let p = rec.screens[f.screens.upperBound - 1]; try save(p.luma, p.width, p.height, String(format: "%04d-screen.pgm", i)) }
        }
    }
}

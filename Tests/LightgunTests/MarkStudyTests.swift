import Foundation
import LightgunCore
import Simulation
import Testing

/// Optional repeatable detector study. The screen stream, like ScreenFeed,
/// includes the overlay. Timings cover the synchronous worker call, excluding scene generation.
/// Run with LIGHTGUN_MARK_STUDY=1 swift test -c release --filter MarkStudy
@Suite(.serialized) struct MarkStudy {
    enum Treatment {
        case marks(ScreenMarks, Double)
        case oneCode
        case border(white: Bool, double: Bool, width: Int)

        var style: ScreenMarks {
            switch self {
            case .marks(let style, _): style
            // Evaluate these as features of the reference image, with no
            // assumptions about a multi-mark layout that is absent.
            case .oneCode, .border: .none
            }
        }
        var scale: Double {
            if case .marks(_, let k) = self { return k }
            return 1
        }
        var name: String {
            switch self {
            case .marks(let style, let k): "\(style.rawValue)-\(Int((k * 100).rounded()))"
            case .oneCode: "one-code"
            case .border(let white, let double, let w): "\(double ? "both" : white ? "white" : "black")-\(w * 3)px"
            }
        }

        func draw(_ screen: ScreenPicture) -> ScreenPicture {
            let w = screen.width, h = screen.height
            var pixels = screen.luma
            switch self {
            case .marks(let style, let scale): return screen.with(style, scale: scale)
            case .oneCode:
                // Keep a complete coded square and its white surround in
                // the top left. Discard the other seven potential anchors.
                let blocks = ScreenMarks.codes.blocks(width: w, height: h)
                guard let first = blocks.first else { return screen }
                for b in blocks where b.x >= first.x && b.x + b.width <= first.x + first.width
                  && b.y >= first.y && b.y + b.height <= first.y + first.height {
                    for y in b.y..<(b.y + b.height) {
                        for x in b.x..<(b.x + b.width) { pixels[y * w + x] = b.white ? 255 : 0 }
                    }
                }
            case .border(let white, let double, let width):
                for y in 0..<h {
                    for x in 0..<w {
                        let d = min(x, y, w - x - 1, h - y - 1)
                        if d < width { pixels[y * w + x] = white ? 255 : 0 }
                        else if double && d < 2 * width { pixels[y * w + x] = white ? 0 : 255 }
                    }
                }
            }
            return ScreenPicture(screen: screen.screen, width: w, height: h, luma: pixels, time: 0)
        }
    }

    struct Score {
        var errors: [Double] = [], costs: [Double] = []
        var marked = 0
        var good: Int { errors.filter { $0 <= 1 }.count }
        var bad: Int { errors.count - good }
        mutating func sample(_ treatment: Treatment, dark: Bool, distance: Double, frames: Int, roll: Double = 0, dim: Bool = false, noEdge: Bool = false) {
            let screen = treatment.draw(TestScreen.page(dark: dark))
            let result = Box<AimReading>(AimReading())
            let worker = AimWorker(board: .init(lens: -0.1489, upsideDown: false),
                                   onOutput: { output in result.value = output.reading })
            worker.use(marks: treatment.style, scale: treatment.scale)
            worker.use(exposure: 83)
            worker.push(screen)
            var scene = Scene()
            if dim { scene.room = 34; scene.noise = 8; scene.brightness = 0.29 }
            for i in 0..<frames {
                let a = Double(i) * 0.072
                let pose = Scene.Pose(x: 0.51 + 0.32 * sin(a), y: 0.48 - 0.33 * cos(a),
                                      distance: distance, fromX: 0.69, fromY: 0.36, roll: roll + 0.16 * sin(a))
                var picture = scene.draw(screen, pose, seed: UInt64(i + 1))
                // Suppress the small change in black level at the edge of
                // the simulated panel, as on a screen in deep shadow.
                if noEdge {
                    for j in picture.indices where picture[j] < 18 { picture[j] = 8 }
                }
                let start = hostTime()
                worker.queue.sync { worker.process(picture, width: 640, height: 480, stride: 640, time: Double(i) / 60) }
                costs.append((hostTime() - start) * 1000)
                let r = result.value
                if r.trusted {
                    errors.append(100 * hypot(r.x - pose.x, (r.y - pose.y) * Double(screen.height) / Double(screen.width)))
                    if r.marks > 0 { marked += 1 }
                }
            }
        }
    }

    @Test func smallMarksHoldWithNoEdgeAndWhenReversed() {
        for (style, scale, roll, hidden) in [
            (ScreenMarks.edges, 0.70, 0.0, true), (.edges, 0.70, 3.04, false),
            (.corners, 0.75, 3.04, false), (.targets, 0.70, 3.04, false)
        ] {
            var s = Score()
            s.sample(.marks(style, scale), dark: true, distance: hidden ? 4.1 : 3.8,
                     frames: 24, roll: roll, noEdge: hidden)
            #expect(s.bad == 0, "\(style) at \(scale)")
            #expect(s.good >= 20, "\(style) at \(scale)")
        }
    }

    /// Two workers get the same unmarked page and identical camera pixels.
    /// The control does the old redundant scan. Alternate the order to
    /// minimise warm-cache bias. Don't gate CI on wall-clock thresholds.
    private func hiddenCost() {
        let page = TestScreen.page()
        let workers = [true, false].map { scan in
            let result = Box<AimReading>(AimReading())
            let w = AimWorker(board: .init(lens: -0.1489, upsideDown: false),
                              onOutput: { result.value = $0.reading })
            w.use(marks: .targets, visible: scan)
            w.use(exposure: 83)
            w.push(page)
            return (w, result)
        }
        var times = [[Double](), [Double]()], accurate = [0, 0]
        for frame in 0..<264 {
            let a = 0.048 * Double(frame)
            let pose = Scene.Pose(x: 0.53 + 0.32 * sin(a), y: 0.48 - 0.29 * cos(a),
                                  distance: 4.1, fromX: 0.69, fromY: 0.36, roll: 0.16 * sin(a))
            let image = Scene().draw(page, pose, seed: UInt64(frame + 1))
            for i in [frame % 2, 1 - frame % 2] {
                let (worker, result) = workers[i]
                worker.queue.sync { worker.process(image, width: 640, height: 480, stride: 640, time: Double(frame) / 60) }
                guard frame >= 24 else { continue }
                let r = result.value
                times[i].append(r.cost)
                if r.trusted && hypot(r.x - pose.x, (r.y - pose.y) * Double(page.height) / Double(page.width)) <= 0.01 {
                    accurate[i] += 1
                }
            }
        }
        for i in times.indices {
            let t = times[i].sorted(), n = t.count
            let ms = [t[n / 2], t[n * 95 / 100]].map { String(format: "%.3f", $0) }
            print("HIDDEN,\(i == 0 ? "scan" : "skip"),\(n),\(accurate[i]),\(ms.joined(separator: ","))")
            #expect(accurate[i] >= n - 3)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LIGHTGUN_MARK_STUDY"] != nil))
    func compare() {
        let patterns: [Treatment] = [
            .marks(.none, 1), .oneCode, .border(white: false, double: false, width: 2),
            .border(white: true, double: false, width: 2), .border(white: true, double: true, width: 2),
            .border(white: true, double: true, width: 4)
        ] + ScreenMarks.allCases.filter { $0 != .none }.flatMap { m in
            [1.0, 0.85, 0.70, 0.55].map { Treatment.marks(m, $0) }
        }
        if ProcessInfo.processInfo.environment["LIGHTGUN_STRESS"] != nil {
            let selected = patterns.filter {
                return $0.style == .none || $0.scale == 1 || $0.scale == 0.7 || $0.scale == 0.55
            }
            for t in selected {
                for (name, d, roll, dim, black) in [
                    ("no-edge", 4.1, 0.0, false, true), ("close", 2.2, 0.12, false, false),
                    ("dim", 4.1, 0.2, true, false), ("rolled", 3.8, 1.7, false, false),
                    ("reversed", 3.8, 3.04, false, false), ("far", 6.6, 0.0, false, false)
                ] {
                    var s = Score()
                    s.sample(t, dark: true, distance: d, frames: 64, roll: roll, dim: dim, noEdge: black)
                    let metrics = [s.costs.sorted()[32], s.costs.sorted()[60], s.errors.max() ?? -1].map { String(format: "%.3f", $0) }
                    print("STUDY,\(t.name),\(name),\(d),64,\(s.good),\(s.bad),\(s.marked),\(metrics.joined(separator: ","))")
                }
            }
            return
        }
        hiddenCost()
        print("STUDY,pattern,scene,distance,frames,accurate,wrong,marked,median-ms,p95-ms,worst-error")
        for t in patterns {
            for dark in [true, false] {
                for distance in [2.9, 4.1, 5.5] {
                    var s = Score()
                    s.sample(t, dark: dark, distance: distance, frames: 48)
                    let costs = s.costs.sorted(), n = costs.count
                    let metrics = [costs[n / 2], costs[n * 95 / 100], s.errors.max() ?? -1].map { String(format: "%.3f", $0) }
                    print("STUDY,\(t.name),\(dark ? "dark" : "page"),\(distance),\(n),\(s.good),\(s.bad),\(s.marked),\(metrics.joined(separator: ","))")
                }
            }
        }
    }
}

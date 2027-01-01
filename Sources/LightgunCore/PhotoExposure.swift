import Foundation

/// Photo mode meters the room. Aiming has a different job and its own
/// exposure settings, biased towards keeping detail on a bright display.
public struct PhotoExposure: Sendable {
    /// UVC units are 0.1 ms. Stay within a single 60 Hz frame even in the dark.
    public static let range = 10...166
    public static func bounded(_ value: Int) -> Int { min(range.upperBound, max(range.lowerBound, value)) }

    public struct Sample: Sendable {
        let midtone: Int, highlight: Int
        let clipped: Double

        /// Meter the upper midtones, leaving room for bright detail. Ignore
        /// the brightest 2% so one small lamp doesn't darken the whole room.
        init(histogram: [Int]) {
            let count = histogram.reduce(0, +)
            var above = 0, mid = 0, high = 0
            for value in histogram.indices.reversed() {
                above += histogram[value]
                if above > count / 50 && high == 0 { high = value }
                if above > count / 4 { mid = value; break }
            }
            midtone = mid
            highlight = high
            clipped = Double(histogram[234...].reduce(0, +)) / Double(max(count, 1))
        }
    }

    public private(set) var exposure: Int
    private var changedAt: Double?
    private var direction = 0

    public init(start: Int = AutoExposure.usual) { exposure = Self.bounded(start) }

    /// Wait for a change to reach the sensor and for two readings to agree.
    /// Luma is video-range (black 16, white 235), not linear light.
    public mutating func update(_ sample: Sample, time: Double) -> Int? {
        guard time.isFinite else { return nil }
        if let last = changedAt, time < last { changedAt = nil; direction = 0 }
        if changedAt == nil { changedAt = time }
        guard time - (changedAt ?? time) >= 0.25 else { return nil }

        let middle = 124 / Double(max(1, sample.midtone - 16))
        let headroom = 198 / Double(max(1, sample.highlight - 16))
        var scale = pow(min(middle, headroom), 1.6)
        if sample.clipped > 0.03 { scale = min(scale, sample.clipped > 0.15 ? 0.50 : 0.76) }
        let next = Self.bounded(Int((Double(exposure) * min(2, max(0.5, scale))).rounded()))
        guard next != exposure, scale < 0.86 || scale > 1.16 else { direction = 0; return nil }
        let sign = next > exposure ? 1 : -1
        guard direction == sign else { direction = sign; return nil }
        direction = 0
        changedAt = time
        exposure = next
        return next
    }
}

import Foundation

/// A recording of matching camera and screen pictures, for tuning. It holds whatever was on screen, so it stays on this Mac.
///
/// "LGREC1\n", one line of JSON, then packets: kind (1 camera, 2 the first screen, 3 the second and so on), time (Double), width, height, size (UInt32), LZ4 data.
public struct RecordingInfo: Codable, Sendable, Equatable {
    public var lens: Double, upsideDown: Bool, boreX: Double, boreY: Double, camera: String, exposure: Int
    public init(lens: Double, upsideDown: Bool, boreX: Double, boreY: Double, camera: String, exposure: Int) {
        self.lens = lens; self.upsideDown = upsideDown; self.boreX = boreX; self.boreY = boreY; self.camera = camera; self.exposure = exposure
    }
}

public final class Recorder: @unchecked Sendable {
    public let file: URL
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "lightgun.recorder", qos: .utility)
    private let lock = NSLock()
    private var waiting = 0, skippedCount = 0, open = true, failure: Error?
    private var lastScreens: [ScreenPicture] = []

    public init(file: URL, info: RecordingInfo) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var head = Data("LGREC1\n".utf8); head += try JSONEncoder().encode(info); head.append(10)
        try head.write(to: file)
        self.file = file; handle = try FileHandle(forWritingTo: file); try handle.seekToEnd()
    }
    func add(camera p: UnsafePointer<UInt8>, width: Int, height: Int, stride: Int, time: Double) {
        var d = Data(capacity: width * height)
        for y in 0..<height { d.append(p + y * stride, count: width) }
        add(kind: 1, d, width, height, time)
    }
    func add(screen p: ScreenPicture) {
        let i = lastScreens.firstIndex { $0.screen == p.screen } ?? lastScreens.count
        if i == lastScreens.count { guard i < 200 else { return }; lastScreens.append(p) } else if lastScreens[i].luma == p.luma { return }
        lastScreens[i] = p; add(kind: UInt8(2 + i), Data(p.luma), p.width, p.height, p.time)
    }
    private func add(kind: UInt8, _ d: Data, _ w: Int, _ h: Int, _ time: Double) {
        lock.lock(); defer { lock.unlock() }
        guard open else { return }
        guard waiting < 150 else { skippedCount += 1; return }
        waiting += 1
        queue.async { [self] in
            defer { lock.lock(); waiting -= 1; lock.unlock() }
            do {
                let packed = try (d as NSData).compressed(using: .lz4) as Data
                var out = Data([kind])
                withUnsafeBytes(of: time.bitPattern.littleEndian) { out.append(contentsOf: $0) }
                for v in [w, h, packed.count] { withUnsafeBytes(of: UInt32(v).littleEndian) { out.append(contentsOf: $0) } }
                try handle.write(contentsOf: out + packed)
            } catch { lock.lock(); failure = error; open = false; lock.unlock() }
        }
    }
    /// Waits for the last pictures to be written. Returns how many were skipped.
    public func finish() async throws -> Int {
        lock.withLock { open = false }
        return try await withCheckedThrowingContinuation { c in
            queue.async { [self] in
                try? handle.close()
                let (f, n) = lock.withLock { (failure, skippedCount) }
                if let f { c.resume(throwing: f) } else { c.resume(returning: n) }
            }
        }
    }
}

public struct RecordingReader {
    public enum Packet { case camera([UInt8], width: Int, height: Int, time: Double), screen(ScreenPicture) }
    public struct Damaged: Error { public init() {} }
    public let info: RecordingInfo
    private let data: Data
    private var at: Int

    public init(file: URL) throws {
        data = try Data(contentsOf: file, options: .mappedIfSafe)
        let magic = Data("LGREC1\n".utf8)
        guard data.prefix(magic.count) == magic, let end = data[magic.count...].firstIndex(of: 10) else { throw Damaged() }
        info = try JSONDecoder().decode(RecordingInfo.self, from: data[magic.count..<end]); at = end + 1
    }
    public mutating func next() throws -> Packet? {
        guard at + 21 <= data.count else { return nil }
        func u32(_ o: Int) -> Int { (0..<4).reduce(0) { $0 | Int(data[at + o + $1]) << (8 * $1) } }
        let kind = data[at], bits = (0..<8).reduce(UInt64(0)) { $0 | UInt64(data[at + 1 + $1]) << (8 * $1) }
        let w = u32(9), h = u32(13), size = u32(17), start = at + 21
        guard w > 0, h > 0, w <= 4096, h <= 4096, start + size <= data.count else { return nil }   // cut short
        at = start + size
        let raw = [UInt8](try (Data(data[start..<at]) as NSData).decompressed(using: .lz4) as Data)
        guard raw.count == w * h else { throw Damaged() }
        let time = Double(bitPattern: bits)
        switch kind {
        case 1: return .camera(raw, width: w, height: h, time: time)
        case 2...: return .screen(ScreenPicture(screen: UInt32(kind - 2), width: w, height: h, luma: raw, time: time))
        default: throw Damaged()
        }
    }
}

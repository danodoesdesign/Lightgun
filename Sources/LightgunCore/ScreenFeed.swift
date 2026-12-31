import CoreMedia
import Foundation
import ScreenCaptureKit
import os

/// Small brightness pictures of each display being aimed at, 60 a second, for every gun.
public final class ScreenFeed: @unchecked Sendable {
    /// One display's stream.
    private final class Tap: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
        let display: UInt32, feed: ScreenFeed
        var stream: SCStream?
        init(_ display: UInt32, _ feed: ScreenFeed) { self.display = display; self.feed = feed }
        func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) { if type == .screen { feed.take(sample, from: display) } }
        func stream(_ stream: SCStream, didStopWithError error: Error) { feed.stopped(self, error) }
    }
    private struct Shared { var workers: [String: AimWorker] = [:], taps: [Tap] = [], displays: [UInt32] = [] }

    private let queue = DispatchQueue(label: "lightgun.screen", qos: .userInteractive)
    private let shared = OSAllocatedUnfairLock(uncheckedState: Shared())
    private let onStop: @Sendable (String) -> Void
    private var latest: [UInt32: ScreenPicture] = [:]      // on `queue`
    /// Brightness arrives as 16 to 235. The matching wants true black at 0.
    private static let stretch: [UInt8] = (0..<256).map { UInt8(min(max((Double($0) - 16) * 255 / 219, 0), 255).rounded()) }

    public init(onStop: @escaping @Sendable (String) -> Void) { self.onStop = onStop }

    public func add(_ w: AimWorker, id: String) {
        let displays = shared.withLock { $0.workers[id] = w; return $0.displays }
        if !displays.isEmpty { w.use(screens: displays) }
        queue.async { [self] in latest.values.forEach(w.push) }   // a still screen may not send another
    }
    public func remove(id: String) { shared.withLock { _ = $0.workers.removeValue(forKey: id) } }

    /// Fails only if none of them can be watched. Returns any that can't.
    public func start(displays ids: [CGDirectDisplayID]) async throws -> [CGDirectDisplayID] {
        await stop()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let workers = shared.withLock { $0.displays = ids; return Array($0.workers.values) }
        workers.forEach { $0.use(screens: ids) }
        var problem: Error?, failed: [CGDirectDisplayID] = []
        for id in ids {
            do { try await start(id, content) }
            catch { problem = error; failed.append(id); log.error("Can’t watch display \(id): \(error.localizedDescription, privacy: .public)") }
        }
        if failed.count == ids.count, let problem { throw problem }
        return failed
    }
    private func start(_ id: CGDirectDisplayID, _ content: SCShareableContent) async throws {
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CameraProblem("That display isn’t connected.") }
        // Leave nothing out, this app's crosshairs and marks included: the camera sees them too.
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let c = SCStreamConfiguration()
        c.width = 640; c.height = Self.height(for: display.frame.size)
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        c.showsCursor = true; c.queueDepth = 5
        let tap = Tap(id, self), s = SCStream(filter: filter, configuration: c, delegate: tap)
        tap.stream = s
        try s.addStreamOutput(tap, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        shared.withLock { $0.taps.append(tap) }
    }
    public static func height(for size: CGSize) -> Int { max(2, Int((640 * size.height / max(size.width, 1) / 2).rounded()) * 2) }

    public func stop() async {
        let taps = shared.withLock { s in defer { s.taps = [] }; return s.taps }
        for t in taps { try? await t.stream?.stopCapture() }
        queue.async { [self] in latest = [:] }
    }

    private func take(_ sample: CMSampleBuffer, from display: UInt32) {
        guard let picture = CMSampleBufferGetImageBuffer(sample) else { return }
        CVPixelBufferLockBaseAddress(picture, .readOnly); defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(picture, 0)?.assumingMemoryBound(to: UInt8.self) else { return }
        let w = CVPixelBufferGetWidthOfPlane(picture, 0), h = CVPixelBufferGetHeightOfPlane(picture, 0), row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        let luma = [UInt8](unsafeUninitializedCapacity: w * h) { out, n in
            Self.stretch.withUnsafeBufferPointer { t in
                for y in 0..<h { for x in 0..<w { out[y * w + x] = t[Int(base[y * row + x])] } }
            }
            n = w * h
        }
        let p = ScreenPicture(screen: display, width: w, height: h, luma: luma, time: CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        latest[display] = p
        for worker in shared.withLock({ Array($0.workers.values) }) { worker.push(p) }
    }
    private func stopped(_ tap: Tap, _ error: Error) {
        guard shared.withLock({ $0.taps.contains { $0 === tap } }) else { return }
        onStop(error.localizedDescription)
    }
}

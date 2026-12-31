@preconcurrency import AVFoundation
import CameraControl
import Foundation

public protocol CameraSource: AnyObject, Sendable {
    var name: String { get }
    /// Starts sending pictures to the worker. `onProblem` is called from any queue.
    func start(into worker: AimWorker, onProblem: @escaping @Sendable (String) -> Void)
    func stop()
    /// In tenths of a millisecond, or nil to leave it to the camera.
    func setExposure(_ tenths: Int?) throws
}

public struct CameraProblem: LocalizedError {
    public var errorDescription: String?
    public init(_ s: String) { errorDescription = s }
}

/// One gun's camera, 640 by 480 at 60 pictures a second.
public final class GunCamera: NSObject, CameraSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public let name: String
    private let device: USBDevice
    private let session = AVCaptureSession()
    private let control = DispatchQueue(label: "lightgun.camera.control", qos: .userInitiated)
    private var worker: AimWorker?
    private var observer: NSObjectProtocol?

    public init(_ device: USBDevice) { self.device = device; name = device.name }

    public func start(into worker: AimWorker, onProblem: @escaping @Sendable (String) -> Void) {
        control.async { [self] in
            self.worker = worker
            do { try setUp(worker) } catch { onProblem(error.localizedDescription); return }
            observer = NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { note in
                let e = note.userInfo?[AVCaptureSessionErrorKey] as? Error
                onProblem("The camera stopped. " + (e?.localizedDescription ?? ""))
            }
        }
    }

    private func setUp(_ worker: AimWorker) throws {
        guard let camera = AVCaptureDevice(uniqueID: device.cameraID) else { throw CameraProblem("macOS doesn’t see this gun’s camera yet. Unplug the gun and plug it back in.") }
        let fits = camera.formats.filter {
            let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return d.width == 640 && d.height == 480 && CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        guard let (format, range) = fits.flatMap({ f in f.videoSupportedFrameRateRanges.map { (f, $0) } }).max(by: { $0.1.maxFrameRate < $1.1.maxFrameRate })
        else { throw CameraProblem("This camera doesn’t offer the picture size the app needs.") }

        let input = try AVCaptureDeviceInput(device: camera)
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: worker.queue)
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput); session.outputs.forEach(session.removeOutput)   // left over from a try that failed
        guard session.canAddInput(input) else { session.commitConfiguration(); throw CameraProblem("Another app is using this camera.") }
        session.addInput(input)
        // Set the format after adding the input and stay locked until it runs, or the session picks its own.
        try camera.lockForConfiguration(); defer { camera.unlockForConfiguration() }
        camera.activeFormat = format
        camera.activeVideoMinFrameDuration = range.minFrameDuration
        camera.activeVideoMaxFrameDuration = range.minFrameDuration
        guard session.canAddOutput(output) else { session.commitConfiguration(); throw CameraProblem("The camera couldn’t be set up.") }
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
    }

    public func stop() {
        control.async { [self] in
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil; session.stopRunning(); worker = nil
        }
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let worker, let picture = CMSampleBufferGetImageBuffer(sample) else { return }
        CVPixelBufferLockBaseAddress(picture, .readOnly); defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(picture, 0), CVPixelBufferGetWidthOfPlane(picture, 0) == 640,
              CVPixelBufferGetHeightOfPlane(picture, 0) == 480 else { return }
        worker.process(base.assumingMemoryBound(to: UInt8.self), width: 640, height: 480, stride: CVPixelBufferGetBytesPerRowOfPlane(picture, 0),
                       colour: CVPixelBufferGetBaseAddressOfPlane(picture, 1)?.assumingMemoryBound(to: UInt8.self), colourStride: CVPixelBufferGetBytesPerRowOfPlane(picture, 1),
                       time: CMSampleBufferGetPresentationTimeStamp(sample).seconds)
    }

    /// Found by where it's plugged in, so the other gun's camera is never the one that changes.
    public func setExposure(_ tenths: Int?) throws { try Self.setExposure(tenths, at: device.location) }

    public static func setExposure(_ tenths: Int?, at location: USBLocation) throws {
        var c: OpaquePointer?
        let opened = cc_open(location.raw, &c); defer { cc_close(c) }
        guard opened == CC_OK, let c else { throw CameraProblem("The camera’s exposure can’t be reached (\(opened.rawValue)).") }
        guard let tenths else {
            guard cc_auto_exposure(c) == CC_OK else { throw CameraProblem("The camera wouldn’t set its own exposure.") }
            return log.notice("The camera sets its own exposure now")
        }
        guard cc_set_exposure(c, Int32(tenths)) == CC_OK else { throw CameraProblem("The camera refused the exposure.") }
        var now: Int32 = 0, manual: Int32 = 0
        if cc_get_exposure(c, &now, &manual) == CC_OK, manual == 0 || abs(Int(now) - tenths) > 2 {
            throw CameraProblem("The camera kept its own exposure (\(Double(now) / 10) ms).")
        }
        // The camera chooses its own gain. It isn't changed here, but it explains a picture that's brighter or grainier than expected.
        var gain: Int32 = 0, most: Int32 = 0
        if cc_get_gain(c, &gain, &most) == CC_OK { log.notice("Exposure \(tenths) tenths of a millisecond, gain \(gain) of \(most)") }
    }
}

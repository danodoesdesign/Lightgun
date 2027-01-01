import AppKit
import Foundation
import Simulation
import Testing
@testable import LightgunCore
@testable import Lightgun

@Suite struct PhotoExposureTests {
    private func sample(_ level: Int, lamp: Int = 0) -> PhotoExposure.Sample {
        var histogram = [Int](repeating: 0, count: 256)
        histogram[level] = 1000 - lamp
        histogram[235] += lamp
        return .init(histogram: histogram)
    }

    @Test func meterFollowsRoomLightAndSettlesWithinOneFrame() {
        var meter = PhotoExposure()
        var time = 0.0
        for light in [0.02, 0.45, 3.0, 0.16, 0.001, 10.0] {
            var writes = 0, tail = 0
            for frame in 0..<50 {
                let value = min(1.0, light * Double(meter.exposure) / 83)
                let brightness = 16 + Int(219 * pow(value, 1 / 2.2))
                if let v = meter.update(sample(brightness, lamp: 15), time: time) {
                    #expect(PhotoExposure.range.contains(v))
                    writes += 1
                    if frame >= 35 { tail += 1 }
                }
                time += 0.1
            }
            #expect(tail == 0, "Repeated adjustments after a stable scene")
            #expect(writes <= 6)
            if light <= 0.02 { #expect(meter.exposure == 166) }
            else if light >= 3 { #expect(meter.exposure == 10) }
            else { #expect((11...165).contains(meter.exposure)) }
        }
    }

    @Test func smallLampSingleFlashAndNoiseDoNotPumpTheShutter() {
        var meter = PhotoExposure()
        for i in 0..<70 {
            let v = i == 12 ? 235 : (i.isMultiple(of: 2) ? 136 : 144)
            #expect(meter.update(sample(v, lamp: 19), time: Double(i) / 10) == nil)
        }
        #expect(meter.exposure == 83)
        #expect(meter.update(sample(235), time: 7) == nil)
        #expect(meter.update(sample(235), time: 7.2) == 42)
        #expect(meter.update(sample(16), time: 7.3) == nil)
        #expect(meter.update(sample(16), time: .nan) == nil)
        #expect(meter.update(sample(16), time: 0) == nil)
        #expect(meter.update(sample(16), time: 0.35) == nil)
        #expect(meter.update(sample(16), time: 0.5) == 84)
    }

    @Test func oldProfilesDefaultToAutoAndManualDoesNotChangeAimOrFirmware() throws {
        let decoder = JSONDecoder()
        let old = try decoder.decode(GunSettings.self, from: Data(#"{"autoExposure":false,"exposure":39}"#.utf8))
        #expect(old.photoExposure == nil)
        var manual = old
        manual.photoExposure = 120
        #expect(manual.forGun == old.forGun)
        let saved = try decoder.decode(GunSettings.self, from: JSONEncoder().encode(manual))
        #expect(saved == manual)
        #expect(!saved.autoExposure && saved.exposure == 39)
        for (value, expected) in [("-5", 10), ("999999", 166), ("null", nil), ("false", nil), ("93", 93)] {
            let settings = try decoder.decode(GunSettings.self, from: Data("{\"photoExposure\":\(value)}".utf8))
            #expect(settings.photoExposure == expected)
        }
    }

    @Test func slowAndFastCamerasSendEveryPreviewAndMeterByTime() {
        for fps in [12, 30, 60] {
            let samples = Box<[Int]>([]), pictures = Box<[Double]>([])
            let worker = AimWorker(board: .init(name: "Pretend"), onOutput: { output in
                if let sample = output.photoLight {
                    samples.change { $0.append(sample.midtone) }
                }
            }, onPicture: { picture in pictures.change { $0.append(picture.time) } })
            worker.use(for: .photos)
            let bytes = (0..<48).flatMap { _ in [UInt8](repeating: 95, count: 64) + [UInt8](repeating: 235, count: 64) }
            worker.queue.sync {
                for i in 0..<fps {
                    worker.process(bytes, width: 64, height: 48, stride: 128, time: Double(i) / Double(fps))
                }
            }
            #expect(pictures.value == (0..<fps).map { Double($0) / Double(fps) })
            #expect((5...10).contains(samples.value.count))
            #expect(samples.value.allSatisfy { $0 == 95 })
        }
    }

    @Test func aBusyWindowTakesOnlyTheNewestPictureWithItsOwnReading() throws {
        let preview = PreviewFrames()
        let cs = CGColorSpaceCreateDeviceGray()
        let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: cs, bitmapInfo: 0))
        let first = try #require(context.makeImage())
        let last = try #require(context.makeImage())
        var reading = AimReading()
        #expect(preview.offer(first, reading: reading))
        for n in 1...120 {
            reading.time = Double(n)
            #expect(!preview.offer(last, reading: reading))
        }
        let newest = try #require(preview.take())
        #expect(newest.image === last && newest.reading.time == 120)
        #expect(preview.take() == nil)
        #expect(preview.offer(first, reading: reading))
    }

    private final class USBStub: CameraSource {
        let name = "Exposure test camera"
        let requests = Box<[Int?]>([])
        let refusesManual: Bool
        let refusesAuto: Bool
        init(manual: Bool = false, auto: Bool = false) { refusesManual = manual; refusesAuto = auto }
        func start(into worker: AimWorker, onProblem: @escaping @Sendable (String) -> Void) {}
        func stop() {}
        func setExposure(_ shutter: Int?) throws {
            requests.change { $0.append(shutter) }
            if shutter == nil ? refusesAuto : refusesManual { throw CameraProblem("Rejected") }
        }
    }

    @Test func refusesManualShutterFallsBackOnlyInPhotoMode() async {
        for photos in [true, false] {
            for fails in [true, false] {
                let writer = ExposureWriter(), camera = USBStub(manual: true, auto: fails)
                let result = Box<ExposureWriter.Result?>(nil)
                writer.set(83, on: camera, photos: photos) { result.value = $0 }
                #expect(await wait { result.value != nil })
                #expect(camera.requests.value == (photos ? [83, nil] : [83]))
                #expect(result.value == (photos && !fails ? .cameraAuto : .failed("Rejected")))
            }
        }
    }

    @Test func draggingAppliesIntermediateChangesAndFinishesOnTheLastValue() async {
        let writer = ExposureWriter(), camera = USBStub()
        for n in 11...45 {
            writer.set(n, on: camera, photos: true, adjusting: true) { _ in }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(!camera.requests.value.isEmpty)
        #expect(await wait { camera.requests.value.last == 45 })
        #expect(camera.requests.value.count < 35)
    }

    @Test func closingOrSwitchingModesCancelsOldUSBRequests() async {
        let writer = ExposureWriter(), camera = USBStub(), finished = Box<[Int]>([])
        for n in 10...166 {
            writer.set(n, on: camera, photos: true, adjusting: true) { _ in finished.change { $0.append(n) } }
        }
        writer.set(39, on: camera, photos: false) { _ in finished.change { $0.append(39) } }
        #expect(await wait { !finished.value.isEmpty })
        writer.set(166, on: camera, photos: true, adjusting: true) { _ in finished.change { $0.append(166) } }
        writer.cancel()
        try? await Task.sleep(for: .milliseconds(90))
        #expect(camera.requests.value == [39])
        #expect(finished.value == [39])
    }
}

import Foundation
import LightgunCore
import os

/// One writer per USB camera. Sliding past a dozen shutter times shouldn't
/// leave a dozen slow USB requests in front of the setting we actually want.
final class ExposureWriter: Sendable {
    enum Result: Equatable {
        case applied
        case cameraAuto
        case failed(String)
    }

    private let queue = DispatchQueue(label: "lightgun.exposure", qos: .userInitiated)
    private let generation = OSAllocatedUnfairLock(initialState: 0)
    private let pending = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    func cancel() { generation.withLock { $0 &+= 1 } }

    func set(_ shutter: Int, on camera: CameraSource, photos: Bool, adjusting: Bool = false,
             completion: @escaping @MainActor @Sendable (Result) -> Void) {
        let id = generation.withLock { $0 &+= 1; return $0 }
        let work: @Sendable () -> Void = { [generation] in
            guard generation.withLock({ $0 == id }) else { return }
            let result: Result
            do {
                try camera.setExposure(shutter)
                result = .applied
            } catch {
                guard generation.withLock({ $0 == id }) else { return }
                if photos, (try? camera.setExposure(nil)) != nil { result = .cameraAuto }
                else { result = .failed(error.localizedDescription) }
            }
            DispatchQueue.main.async {
                guard generation.withLock({ $0 == id }) else { return }
                completion(result)
            }
        }
        guard adjusting else { queue.async(execute: work); return }
        // One USB write per 40 ms while dragging, including the last value.
        // Restarting the delay on every event would freeze a continuous drag.
        let schedule = pending.withLock { slot in
            defer { slot = work }
            return slot == nil
        }
        if schedule {
            queue.asyncAfter(deadline: .now() + .milliseconds(40)) { [pending] in
                let latest = pending.withLock { slot in
                    defer { slot = nil }
                    return slot
                }
                latest?()
            }
        }
    }
}

import Foundation
import LightgunCore
import simd

/// Source for both the vertex shader and picking. Layout in Model/build.py.
struct ModelMesh: Sendable {
    enum MeshError: Error { case missing, invalid }

    static let stride = 20

    static func resource(_ name: String, _ ext: String) throws -> URL {
        // The signed application has its own copy of each resource. Never
        // reach back into an unrelated developer build from a shipped app.
        let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
        guard let url = bundle.url(forResource: name, withExtension: ext) else { throw MeshError.missing }
        return url
    }

    static func load() throws -> ModelMesh {
        let url = try resource("Sinden", "mesh")
        return try ModelMesh(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    let data: Data
    let vertexCount: Int
    let indexCount: Int
    var indexOffset: Int { 16 + vertexCount * Self.stride }
    let points: [SIMD3<Float>]
    /// Index runs in button order, then the rest of the shell.
    let ranges: [Range<Int>]
    private let bounds: [Bounds]

    private struct Bounds: Sendable {
        var low = SIMD3<Float>(repeating: .infinity)
        var high = SIMD3<Float>(repeating: -.infinity)

        mutating func include(_ point: SIMD3<Float>) {
            low = min(low, point)
            high = max(high, point)
        }

        func intersects(_ origin: SIMD3<Float>, _ ray: SIMD3<Float>) -> Bool {
            var near: Float = 0, far = Float.infinity
            for axis in 0..<3 {
                if abs(ray[axis]) < 1e-6 {
                    if origin[axis] < low[axis] || origin[axis] > high[axis] { return false }
                } else {
                    let t0 = (low[axis] - origin[axis]) / ray[axis]
                    let t1 = (high[axis] - origin[axis]) / ray[axis]
                    near = max(near, min(t0, t1))
                    far = min(far, max(t0, t1))
                    if near > far { return false }
                }
            }
            return true
        }
    }

    init(data: Data) throws {
        guard data.count >= 16, data.prefix(4) == Data("LG3D".utf8) else { throw MeshError.invalid }
        func uint(_ at: Int) -> Int {
            Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) })
        }
        let n = uint(8), count = uint(12)
        let start = 16 + n * Self.stride
        guard uint(4) == 2, n > 0, count > 0, count % 3 == 0,
              data.count == start + count * 4 else { throw MeshError.invalid }
        let last = GunButton.allCases.count
        var positions: [SIMD3<Float>] = [], sizes = Array(repeating: 0, count: last + 1)
        var boxes = Array(repeating: Bounds(), count: last + 1)
        positions.reserveCapacity(n)
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for i in 0..<n {
                let offset = 16 + i * Self.stride
                func coordinate(_ d: Int) -> Float {
                    Float(bytes.loadUnaligned(fromByteOffset: offset + d, as: Int16.self)) * 0.01
                }
                positions.append(SIMD3(coordinate(0), coordinate(2), coordinate(4)))
            }
            var previous = 0
            for i in 0..<count {
                let index = Int(bytes.loadUnaligned(fromByteOffset: start + i * 4, as: UInt32.self))
                guard index < n else { throw MeshError.invalid }
                let code = Int(bytes[16 + index * Self.stride + 13])
                let part = code == 255 ? last : code
                guard code == 255 || code < last, part >= previous,
                      part == previous || i % 3 == 0 else { throw MeshError.invalid }
                boxes[part].include(positions[index])
                sizes[part] += 1
                previous = part
            }
        }
        guard sizes.allSatisfy({ $0 > 0 }) else { throw MeshError.invalid }
        self.data = data
        vertexCount = n
        indexCount = count
        points = positions
        bounds = boxes
        var cursor = 0
        ranges = sizes.map { length in
            defer { cursor += length }
            return cursor..<(cursor + length)
        }
    }

    /// Use one ray per hover or press. Reject the ten moving parts by
    /// bounding box first, then check the housing only for a real hit.
    func hit(at point: CGPoint, camera: ModelCamera, pose: ModelPose) -> GunButton? {
        let (eye, ray) = camera.ray(at: point)
        var best = Float.infinity
        var result: GunButton?
        data.withUnsafeBytes { bytes in
            let indices = UnsafeRawBufferPointer(rebasing: bytes[indexOffset...]).bindMemory(to: UInt32.self)
            for (part, run) in ranges.enumerated() {
                let button = GunButton(rawValue: part)
                if button == nil && result == nil { return }
                let inv = button.map { pose.transform($0).inverse } ?? matrix_identity_float4x4
                let origin = inv.point(eye), direction = inv.point(eye + ray) - origin
                guard bounds[part].intersects(origin, direction) else { continue }
                for k in Swift.stride(from: run.lowerBound, to: run.upperBound, by: 3) {
                    let a = points[Int(indices[k])]
                    let e1 = points[Int(indices[k+1])] - a, e2 = points[Int(indices[k+2])] - a
                    let p = simd_cross(direction, e2), det = simd_dot(e1, p)
                    guard abs(det) > 1e-7 else { continue }
                    let delta = origin - a, u = simd_dot(delta, p) / det
                    guard u >= 0 && u <= 1 else { continue }
                    let q = simd_cross(delta, e1), v = simd_dot(direction, q) / det
                    guard v >= 0 && u + v <= 1 else { continue }
                    let distance = simd_dot(e2, q) / det
                    if distance > 0 && distance < best {
                        best = distance
                        result = button
                        if button == nil { return }
                    }
                }
            }
        }
        return result
    }
}

struct ModelCamera {
    static let distance: Float = 2100
    let size: SIMD2<Float>
    let orientation: simd_quatf
    let scale: SIMD2<Float>
    let offset: SIMD2<Float>

    /// Fit the swept volume once, independent of which side is facing us.
    /// The outermost vertex is 146 units from the pivot. The extra margin
    /// covers perspective and the small vertical float, even in portrait.
    static let orbitDiameter: Float = 308

    init(pose: ModelPose, size: CGSize) {
        let s = SIMD2(max(1, Float(size.width)), max(1, Float(size.height)))
        self.size = s
        orientation = pose.orientation
        let zoom = min(s.x, s.y) / Self.orbitDiameter
        scale = 2 * zoom / s
        offset = SIMD2(0, 2 * pose.lift * min(s.x, s.y) / s.y)
    }

    /// AppKit coordinates, with y increasing upwards.
    func ray(at point: CGPoint) -> (SIMD3<Float>, SIMD3<Float>) {
        let ndc = SIMD2(Float(point.x), Float(point.y)) * 2 / size - 1
        let onPlane = (ndc - offset) / scale
        return (orientation.inverse.act(SIMD3(0, 0, Self.distance)),
                orientation.inverse.act(SIMD3(onPlane.x, onPlane.y, -Self.distance)))
    }

    func project(_ p: SIMD3<Float>) -> CGPoint {
        let view = orientation.act(p)
        let clip = SIMD2(view.x, view.y) * scale / (1 - view.z / Self.distance) + offset
        let xy = (clip + 1) * 0.5 * size
        return CGPoint(x: CGFloat(xy.x), y: CGFloat(xy.y))
    }
}

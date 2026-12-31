import AppKit
import LightgunCore
import Metal
import QuartzCore
import Testing
import simd
@testable import LightgunModel

@Suite struct ModelTests {
    @Test func meshIntegrity() throws {
        let mesh = try ModelMesh.load()
        #expect(mesh.ranges.count == 11)
        #expect(mesh.vertexCount < 100_000)
        #expect(mesh.indexCount < 300_000)
        #expect(mesh.ranges.allSatisfy { !$0.isEmpty && $0.count % 3 == 0 })
        #expect(throws: ModelMesh.MeshError.self) { try ModelMesh(data: mesh.data.dropLast()) }
        var bytes = mesh.data
        bytes[mesh.indexOffset + 3] = 0xff
        #expect(throws: ModelMesh.MeshError.self) { try ModelMesh(data: bytes) }
    }

    @Test func everyControlCanBeClickedOnItsOwnSide() throws {
        let mesh = try ModelMesh.load()
        let points: [GunButton: SIMD3<Float>] = [
            .frontLeft: [-74.54,19.9,17], .frontRight: [-74.54,19.9,-17],
            .rearLeft: [-46.1,19.9,17], .rearRight: [-46.1,19.9,-17],
            .trigger: [32,-4,4.7], .pump: [-50,-11,18],
            .up: [-7.77,25.7,17], .down: [-7.77,11,17],
            .left: [-15,18.2,17], .right: [-0.4,18.2,17],
        ]
        for b in GunButton.allCases {
            let point = try #require(points[b])
            let pose = ModelPose(orientation: point.z < 0 ? ModelPose.reverse : ModelPose.home)
            let stages: [(CGSize, Float)] = [
                (CGSize(width: 420, height: 320), 0),
                (CGSize(width: 142, height: 168), .pi / 10),
                (CGSize(width: 292, height: 168), .pi / 10)
            ]
            for (size, angle) in stages {
                let shown = pose.raised(by: angle)
                let camera = ModelCamera(pose: shown, size: size)
                let pick = camera.project(point)
                #expect(mesh.hit(at: pick, camera: camera, pose: shown) == b, "\(b.title) at \(size)")
                #expect(mesh.hit(at: .zero, camera: camera, pose: shown) == nil)
            }
        }
        let back = ModelPose(orientation: ModelPose.reverse)
        let camera = ModelCamera(pose: back, size: CGSize(width: 420, height: 320))
        let hidden = camera.project(points[.up]!)
        #expect(mesh.hit(at: hidden, camera: camera, pose: back) != .up)
    }

    @Test func travelAndReturn() {
        let home = ModelPose()
        for b in GunButton.allCases {
            let pose = ModelPose(held: [b])
            for other in GunButton.allCases {
                #expect((pose.transform(other) != home.transform(other)) == (other == b))
            }
        }
        let pose = ModelPose(held: [.trigger,.pump])
        #expect(pose.transform(.pump).point(.zero) == SIMD3(9.4, 0, 0))
        #expect(pose.transform(.trigger).point(SIMD3(25,-10,0)).x > 30)
        #expect(pose.transform(.frontLeft) == matrix_identity_float4x4)
    }

    @Test func rapidTapsAndSimultaneousHolds() {
        var a = GunInputs(), b = GunInputs()
        var m = ModelMotion()
        m.play(false)
        a.report([.pump, .trigger])
        a.report([.pump])
        a.report([.pump, .up])
        b.report([.frontLeft])
        m.report(a, preview: nil, visible: true)
        for _ in 0..<4 { _ = m.step(1 / 60) }
        #expect(m.pose.levels[GunButton.trigger.rawValue] == 1)
        #expect(m.pose.levels[GunButton.pump.rawValue] == 1)
        #expect(m.pose.levels[GunButton.up.rawValue] == 1)
        #expect(m.pose.levels[GunButton.frontLeft.rawValue] == 0)
        #expect(b.description == "Front left")
        for _ in 0..<12 { _ = m.step(1 / 60) }
        #expect(m.pose.levels[GunButton.trigger.rawValue] == 0)
        let waiting = m.step(1 / 60)
        #expect(!waiting)
        #expect(m.pose.levels[GunButton.pump.rawValue] == 1)
        a.report([])
        m.report(a, preview: nil, visible: true)
        for _ in 0..<12 { _ = m.step(1 / 60) }
        let idle = m.step(1 / 60)
        #expect(!idle)
        #expect(m.pose.levels.allSatisfy { $0 == 0 })
    }

    @Test func motionPreferencesAndFreeRotation() {
        var m = ModelMotion()
        m.reduced = true
        let reduced = m.step(0.04)
        #expect(!reduced)
        let initial = m.pose.orientation
        var input = GunInputs()
        input.report([.pump])
        m.report(input, preview: nil, visible: true)
        _ = m.step(0.03)
        #expect(m.pose.orientation == initial)
        #expect(m.pose.transform(.pump) == matrix_identity_float4x4)
        #expect(m.pose.levels[GunButton.pump.rawValue] == 1)
        m.drag(dx: 120, dy: -144, diameter: 200)
        #expect(m.pose.orientation != initial)
        #expect(!m.playing)
        for _ in 0..<1000 { m.drag(dx: 4, dy: 9, diameter: 280) }
        #expect(abs(simd_length(m.pose.orientation) - 1) < 0.00001)
        m.turn(to: .init(angle: 0, axis: ModelPose.y), play: false)
        #expect(m.pose.orientation.real == 1)
        m.reduced = false
        m.play(true)
        let resumed = m.step(1 / 60)
        #expect(resumed)
    }

    @Test func fixedCameraThroughoutTheEntireOrbit() {
        for size in [CGSize(width: 142, height: 168), CGSize(width: 292, height: 168),
                     CGSize(width: 215, height: 268), CGSize(width: 488, height: 290), CGSize(width: 416, height: 418)] {
            let start = ModelCamera(pose: ModelPose(), size: size)
            for degree in 0...360 {
                let pose = ModelPose(orientation: ModelPose.display(yaw: Float(degree) * .pi / 180))
                let camera = ModelCamera(pose: pose, size: size)
                #expect(camera.scale == start.scale)
                #expect(camera.offset == start.offset)
            }
        }
    }

    @Test func menuOrbitFitsBothShelfWidths() throws {
        let mesh = try ModelMesh.load()
        for size in [CGSize(width: 142, height: 168), CGSize(width: 292, height: 168)] {
            let scale = ModelCamera(pose: ModelPose(), size: size).scale
            for degree in stride(from: 0, to: 360, by: 5) {
                let angle = Float(degree) * .pi / 180
                var pose = ModelPose(orientation: ModelPose.display(yaw: angle)).raised(by: .pi / 10)
                pose.lift = 0.012 * sin(angle * 4)
                let camera = ModelCamera(pose: pose, size: size)
                #expect(camera.scale == scale)
                let frame = CGRect(origin: .zero, size: size)
                for j in stride(from: 0, to: mesh.points.count, by: 101) {
                    if !frame.contains(camera.project(mesh.points[j])) {
                        Issue.record("Clipped at \(degree) degrees on the \(size) menu shelf")
                        return
                    }
                }
            }
        }
    }

    @Test func controllerStaysInsideViewport() throws {
        let mesh = try ModelMesh.load()
        for i in 0..<86 {
            let orientation = simd_quatf(angle: Float(i) * 0.45, axis: simd_normalize(SIMD3<Float>(1,2,3)))
            let pose = ModelPose(orientation: orientation)
            let camera = ModelCamera(pose: pose, size: CGSize(width: 380, height: 266))
            for j in stride(from: 0, to: mesh.points.count, by: 151) {
                let p = camera.project(mesh.points[j])
                if p.x < 0 || p.y < 0 || p.x > 380 || p.y > 266 {
                    Issue.record("Clipped at \(p), orientation \(i)")
                    return
                }
            }
        }
    }

    @Test func inactiveFinishIsNeutralForEveryPart() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = try ModelRenderer()
        for dark in [true, false] {
            let still = try #require(renderer.still(pose: ModelPose(), colour: 1, dark: dark,
                                                    active: false, width: 500, height: 430))
            let bytes = try #require(still.dataProvider?.data) as Data
            var visible = 0, coloured = 0
            for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i + 3] > 240 {
                visible += 1
                if bytes[i] != bytes[i + 1] || bytes[i + 2] != bytes[i + 1] { coloured += 1 }
            }
            #expect(visible > 25_000)
            #expect(coloured == 0)
        }
    }

    @Test func metalRendersBothFinishes() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = try ModelRenderer()
        let poses: [(String, Int, ModelPose)] = [
            ("blue", 0, ModelPose()),
            ("red", 1, ModelPose(orientation: ModelPose.reverse)),
            ("active", 0, ModelPose(held: [.pump, .trigger, .up, .rearRight])),
            ("lens", 1, ModelPose(orientation: ModelPose.display(yaw: 1.34))),
        ]
        var first: Data?
        for (name, colour, pose) in poses {
            let image = try #require(renderer.still(pose: pose, colour: colour, dark: false, width: 1130, height: 820))
            let data = try #require(image.dataProvider?.data) as Data
            let occupied = stride(from: 3, to: data.count, by: 4).filter { data[$0] > 200 }.count
            #expect(occupied > 70_000 && occupied < 750_000)
            if let first { #expect(first != data) } else { first = data }
            if let path = ProcessInfo.processInfo.environment["LIGHTGUN_STILLS"] {
                let file = URL(fileURLWithPath: path).appendingPathComponent(name + ".png")
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
            }
        }
    }

    @Test func triggerIsVisibleFromBothEnds() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = try ModelRenderer()
        for yaw in [Float.pi / 2, -Float.pi / 2] {
            let view = simd_quatf(angle: yaw, axis: ModelPose.y)
            func colouredPixels(_ buttons: Set<GunButton>) throws -> Int {
                let pose = ModelPose(orientation: view, held: buttons)
                let image = try #require(renderer.still(pose: pose, colour: 0, dark: false, width: 800, height: 628))
                let pixels = try #require(image.dataProvider?.data) as Data
                // Gold stripes. The orange lens collar is darker green.
                return stride(from: 0, to: pixels.count, by: 4).filter {
                    pixels[$0 + 2] > 240 && pixels[$0 + 1] > 219 && pixels[$0] < 188
                }.count
            }
            let plain = try colouredPixels([])
            let held = try colouredPixels([.trigger])
            #expect(held > plain + 50)
        }
    }

    @Test func pauseResumesAtSameAngle() {
        var motion = ModelMotion()
        for _ in 0..<111 { _ = motion.step(1 / 30) }
        let atPause = motion.pose.orientation
        motion.play(false)
        for _ in 0..<15 { _ = motion.step(1 / 30) }
        #expect(motion.pose.orientation == atPause)
        motion.play(true)
        _ = motion.step(1 / 30)
        let resumed = motion.pose.orientation
        #expect(resumed != atPause)
        #expect(simd_length(resumed.vector - atPause.vector) < 0.02)
    }

    @Test func invisibleTapsAreNotReplayed() {
        var inputs = GunInputs(), motion = ModelMotion()
        motion.play(false)
        inputs.report([.trigger])
        inputs.report([.rearLeft])
        motion.report(inputs, preview: nil, visible: false)
        motion.report(inputs, preview: nil, visible: true)
        let moving = motion.step(1 / 60)
        #expect(!moving)
        #expect(motion.pose.levels[GunButton.trigger.rawValue] == 0)
        #expect(motion.pose.levels[GunButton.rearLeft.rawValue] == 1)
    }

    /// The opt-in benchmark submits two Retina-sized surfaces to Metal
    /// together. Measure GPU work after warm-up, excluding presentation.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LIGHTGUN_BENCHMARK"] == "1"))
    func twoDeviceRenderingCost() throws {
        let renderer = try ModelRenderer()
        let width = 760, height = 800
        let size = CGSize(width: width, height: height)
        func texture(_ format: MTLPixelFormat, samples: Int) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.sampleCount = samples
            descriptor.storageMode = .private
            descriptor.textureType = samples == 1 ? .type2D : .type2DMultisample
            descriptor.usage = .renderTarget
            return try #require(renderer.gpu.makeTexture(descriptor: descriptor))
        }
        func surface() throws -> MTLRenderPassDescriptor {
            let pass = MTLRenderPassDescriptor()
            let colour = pass.colorAttachments[0]!
            colour.texture = try texture(ModelRenderer.format, samples: renderer.samples)
            colour.loadAction = .clear
            if renderer.samples > 1 {
                colour.resolveTexture = try texture(ModelRenderer.format, samples: 1)
                colour.storeAction = .multisampleResolve
            } else {
                colour.storeAction = .store
            }
            pass.depthAttachment.texture = try texture(ModelRenderer.depth, samples: renderer.samples)
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .dontCare
            return pass
        }
        let passes = try [surface(), surface()]
        var gpu: [Double] = [], cpu: [Double] = []
        for i in -10..<160 {
            try autoreleasepool {
                let start = CACurrentMediaTime()
                let commands = try #require(renderer.queue.makeCommandBuffer())
                for n in 0...1 {
                    let yaw = Float(i) * 2 * .pi / 160 + Float(n) * .pi
                    let pose = ModelPose(orientation: ModelPose.display(yaw: yaw),
                                         held: i % 24 < 12 ? [.trigger, .pump, .frontLeft, .rearRight] : [])
                    let ok = renderer.encode(pose: pose, colour: n, dark: false, size: size,
                                             pass: passes[n], commands: commands)
                    if !ok { throw ModelRenderer.Failure.pipeline }
                }
                commands.commit()
                let encoded = CACurrentMediaTime() - start
                commands.waitUntilCompleted()
                try #require(commands.status == .completed)
                if i >= 0 {
                    gpu.append(1000 * (commands.gpuEndTime - commands.gpuStartTime))
                    cpu.append(1000 * encoded)
                }
            }
        }
        print("\(renderer.gpu.name), two \(width) × \(height) surfaces, \(renderer.samples)× MSAA, \(gpu.count) frames")
        for (label, times) in [("GPU", gpu), ("CPU encode", cpu)] {
            let sorted = times.sorted()
            #expect(sorted[80] > 0)
            print(String(format: "%@ median %.3f ms, p95 %.3f ms", label, sorted[80], sorted[151]))
        }
    }
}

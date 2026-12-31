import CoreGraphics
import Foundation
import LightgunCore
import MetalKit
import os
import simd

/// Immutable after construction. The two windows and both colours use the
/// same pipeline, mesh, index buffer and queue. Per-frame data stays below 1 KB.
public final class ModelRenderer: @unchecked Sendable {
    public static let shared: ModelRenderer? = {
        do { return try ModelRenderer() }
        catch {
            Logger(subsystem: "design.dano.lightgun", category: "model")
                .error("3D preview unavailable. \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }()

    enum Failure: Error { case device, pipeline, buffers }
    static let format = MTLPixelFormat.bgra8Unorm_srgb
    static let depth = MTLPixelFormat.depth32Float
    let gpu: MTLDevice
    let queue: MTLCommandQueue
    let mesh: ModelMesh
    private let occlusion: MTLTexture
    let samples: Int
    private let buffer: MTLBuffer
    private let pipeline: MTLRenderPipelineState
    private let solid, through: MTLDepthStencilState

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw Failure.device
        }
        gpu = device
        self.queue = queue
        mesh = try ModelMesh.load()
        let atlas = try ModelMesh.resource("SindenOcclusion", "png")
        occlusion = try MTKTextureLoader(device: device).newTexture(URL: atlas, options: [
            .SRGB: false, .generateMipmaps: true, .origin: MTKTextureLoader.Origin.topLeft,
        ])
        let data = mesh.data
        guard let bytes = data.withUnsafeBytes({ raw in
            device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
        }) else { throw Failure.buffers }
        buffer = bytes
        samples = device.supportsTextureSampleCount(4) ? 4 : 1
        let lib = try device.makeLibrary(source: StudioShader.source, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = lib.makeFunction(name: "modelVertex")
        desc.fragmentFunction = lib.makeFunction(name: "modelPixel")
        desc.colorAttachments[0].pixelFormat = Self.format
        desc.depthAttachmentPixelFormat = Self.depth
        desc.rasterSampleCount = samples
        pipeline = try device.makeRenderPipelineState(descriptor: desc)
        let depth = MTLDepthStencilDescriptor()
        depth.isDepthWriteEnabled = true
        depth.depthCompareFunction = .less
        guard let opaque = device.makeDepthStencilState(descriptor: depth) else { throw Failure.pipeline }
        solid = opaque
        depth.isDepthWriteEnabled = false
        depth.depthCompareFunction = .greater
        guard let xray = device.makeDepthStencilState(descriptor: depth) else { throw Failure.pipeline }
        through = xray
    }

    private struct Frame {
        var rotation: simd_float4x4
        var projection: SIMD4<Float>
        var paint: SIMD4<Float>
        var options: SIMD4<Float>
    }

    /// Diffuse shell reflectances, in linear sRGB.
    static let finishes: [SIMD4<Float>] = [
        SIMD4(0.006, 0.175, 0.871, 1), SIMD4(0.877, 0.009, 0.014, 1),
        SIMD4(0.009, 0.416, 0.155, 1), SIMD4(0.946, 0.235, 0.009, 1),
        SIMD4(0.349, 0.069, 0.799, 1), SIMD4(0.948, 0.56, 0.011, 1),
    ]

    @discardableResult
    func encode(pose: ModelPose, colour: Int, dark: Bool, active: Bool = true, size: CGSize,
                pass: MTLRenderPassDescriptor, commands: MTLCommandBuffer) -> Bool {
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        let camera = ModelCamera(pose: pose, size: size)
        var frame = Frame(rotation: simd_float4x4(camera.orientation),
                          projection: SIMD4(camera.scale.x, camera.scale.y, camera.offset.x, camera.offset.y),
                          paint: active ? Self.finishes[abs(colour % Self.finishes.count)] : SIMD4(0.35, 0.35, 0.35, 1),
                          options: SIMD4(ModelCamera.distance, dark ? 1 : 0, 0, active ? 0 : 1))
        let matrices = GunButton.allCases.map { b in
            var m = pose.transform(b)
            m.columns.3.w = pose.levels[b.rawValue]
            return m
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(occlusion, index: 0)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(.back)
        encoder.setDepthStencilState(solid)
        encoder.setVertexBuffer(buffer, offset: 16, index: 0)
        encoder.setVertexBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
        matrices.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 2) }
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                      indexBuffer: buffer, indexBufferOffset: mesh.indexOffset)
        // A front or rear view can hide the trigger behind the grip
        // or pump. From underneath, even the near-side caps disappear.
        let side = pose.orientation.act(ModelPose.z).z
        let edgeOn = abs(side) < 0.36
        for b in GunButton.allCases where active && pose.levels[b.rawValue] >= 0.5 {
            let showThrough: Bool = switch b {
            case .frontLeft, .rearLeft, .up, .down, .left, .right: side < 0 || edgeOn
            case .frontRight, .rearRight: side > 0 || edgeOn
            case .trigger: abs(side) < 0.56
            case .pump: edgeOn
            }
            guard showThrough else { continue }
            frame.options.z = 1
            encoder.setDepthStencilState(through)
            encoder.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
            let run = mesh.ranges[b.rawValue]
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: run.count, indexType: .uint32,
                                          indexBuffer: buffer, indexBufferOffset: mesh.indexOffset + run.lowerBound * 4)
        }
        encoder.endEncoding()
        return true
    }

    /// Off-screen verification only. The live view never reads pixels back
    /// from the GPU and never waits for a command buffer to complete.
    public func still(pose: ModelPose, colour: Int, dark: Bool, active: Bool = true, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        func texture(_ format: MTLPixelFormat, samples: Int, read: Bool = false) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.usage = .renderTarget
            d.textureType = samples == 1 ? .type2D : .type2DMultisample
            d.sampleCount = samples
            d.storageMode = read ? .shared : .private
            return gpu.makeTexture(descriptor: d)
        }
        guard let output = texture(Self.format, samples: 1, read: true),
              let depth = texture(Self.depth, samples: samples),
              let commands = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        let colourPass = pass.colorAttachments[0]!
        if samples == 1 {
            colourPass.texture = output
            colourPass.storeAction = .store
        } else {
            guard let target = texture(Self.format, samples: samples) else { return nil }
            colourPass.texture = target
            colourPass.resolveTexture = output
            colourPass.storeAction = .multisampleResolve
        }
        colourPass.clearColor = MTLClearColorMake(0, 0, 0, 0)
        colourPass.loadAction = .clear
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        let size = CGSize(width: width, height: height)
        guard encode(pose: pose, colour: colour, dark: dark, active: active, size: size, pass: pass, commands: commands) else { return nil }
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes {
            output.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: pixels as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width*4,
                       space: space, bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

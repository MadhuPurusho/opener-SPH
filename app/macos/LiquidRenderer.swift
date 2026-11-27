import CoreGraphics
import ImageIO
import Metal
import simd

enum ParticleRendering: String, CaseIterable {
    case surface = "Surface"
    case particles = "Particles"
    case liquid = "Liquid Raymarch"
}

enum PlanetTexture: String, CaseIterable {
    case mercury = "Mercury", venus = "Venus", earth = "Earth", mars = "Mars"
    case jupiter = "Jupiter", saturn = "Saturn", uranus = "Uranus", neptune = "Neptune"
    case pluto = "Pluto", moon = "Moon"
}

struct MappedBody: Equatable {
    let center: SIMD4<Float>
    let idLayer: SIMD4<UInt32>
}

@MainActor
final class PlanetMaps {
    let storage: MTLTexture
    private var layers: [PlanetTexture: UInt32] = [:]

    init?(device: MTLDevice) {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type2DArray
        descriptor.pixelFormat = .rgba8Unorm
        descriptor.width = 1024
        descriptor.height = 512
        descriptor.arrayLength = PlanetTexture.allCases.count
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        storage = texture
    }

    func layer(for map: PlanetTexture) -> UInt32? {
        if let layer = layers[map] { return layer }
        guard let url = Bundle.main.url(forResource: map.rawValue.lowercased(), withExtension: "jpg",
                                        subdirectory: "PlanetTextures"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let bitmap = CGContext(data: nil, width: storage.width, height: storage.height,
                                     bitsPerComponent: 8, bytesPerRow: storage.width * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                         CGBitmapInfo.byteOrder32Big.rawValue),
              let pixels = bitmap.data else { return nil }
        let layer = layers.count
        bitmap.interpolationQuality = .high
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: storage.width, height: storage.height))
        storage.replace(region: MTLRegionMake2D(0, 0, storage.width, storage.height),
                        mipmapLevel: 0, slice: layer, withBytes: pixels,
                        bytesPerRow: storage.width * 4, bytesPerImage: storage.width * storage.height * 4)
        layers[map] = UInt32(layer)
        return UInt32(layer)
    }
}

@MainActor
final class LiquidRenderer {
    struct Uniforms {
        var originCell: SIMD4<Float>
        var eyeSupport: SIMD4<Float>
        var rayRight: SIMD4<Float>
        var rayUp: SIMD4<Float>
        var rayForward: SIMD4<Float>
        var sizeCount: SIMD4<UInt32>
    }

    private let device: MTLDevice
    private let deposit: MTLComputePipelineState
    private let resolve: MTLComputePipelineState
    let pipeline: MTLRenderPipelineState
    private var volume: MTLTexture?
    private var accumulators: MTLBuffer?
    private var lastParticles: MTLBuffer?
    private var lastSupport: Float?
    private var lastOriginCell = SIMD4<Float>.zero
    private var lastSize = SIMD4<UInt32>.zero
    private var lastMaps: [MappedBody] = []
    private var lastSelection = SIMD4<UInt32>.zero

    init(device: MTLDevice, library: MTLLibrary, descriptor: MTLRenderPipelineDescriptor) throws {
        self.device = device
        guard let depositFunction = library.makeFunction(name: "depositParticles"),
              let resolveFunction = library.makeFunction(name: "resolveDensity"),
              let vertex = library.makeFunction(name: "fullScreen"),
              let fragment = library.makeFunction(name: "liquidSurface") else {
            throw CocoaError(.featureUnsupported)
        }
        deposit = try device.makeComputePipelineState(function: depositFunction)
        resolve = try device.makeComputePipelineState(function: resolveFunction)
        let pass = MTLRenderPipelineDescriptor()
        pass.colorAttachments[0].pixelFormat = descriptor.colorAttachments[0].pixelFormat
        pass.depthAttachmentPixelFormat = descriptor.depthAttachmentPixelFormat
        pass.vertexFunction = vertex
        pass.fragmentFunction = fragment
        pass.colorAttachments[0].isBlendingEnabled = false
        pipeline = try device.makeRenderPipelineState(descriptor: pass)
    }

    func prepare(command: MTLCommandBuffer, particles: MTLBuffer, uniforms: Uniforms,
                 maps: [MappedBody], atlas: MTLTexture, selection: SIMD4<UInt32>) -> MTLTexture? {
        if lastParticles === particles, lastSupport == uniforms.eyeSupport.w,
           lastOriginCell == uniforms.originCell, lastSize == uniforms.sizeCount, lastMaps == maps,
           lastSelection == selection, let volume { return volume }

        let width = Int(uniforms.sizeCount.x), height = Int(uniforms.sizeCount.y), depth = Int(uniforms.sizeCount.z)
        let count = width * height * depth
        let bytes = count * MemoryLayout<SIMD4<UInt32>>.stride
        if accumulators?.length ?? 0 < bytes {
            accumulators = device.makeBuffer(length: bytes, options: .storageModePrivate)
        }
        if volume?.width != width || volume?.height != height || volume?.depth != depth {
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = .type3D
            descriptor.pixelFormat = .rgba16Float
            descriptor.width = width
            descriptor.height = height
            descriptor.depth = depth
            descriptor.storageMode = .private
            descriptor.usage = [.shaderRead, .shaderWrite]
            volume = device.makeTexture(descriptor: descriptor)
        }
        guard let volume, let accumulators, let clear = command.makeBlitCommandEncoder() else { return nil }
        clear.fill(buffer: accumulators, range: 0..<bytes, value: 0)
        clear.endEncoding()
        guard let scatter = command.makeComputeCommandEncoder() else { return nil }
        var uniforms = uniforms
        var selection = selection
        scatter.setComputePipelineState(deposit)
        scatter.setBuffer(particles, offset: 0, index: 0)
        scatter.setBuffer(accumulators, offset: 0, index: 1)
        scatter.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
        scatter.setBytes(&selection, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 3)
        maps.withUnsafeBytes { data in
            if let address = data.baseAddress, !maps.isEmpty {
                scatter.setBytes(address, length: data.count, index: 4)
            } else {
                var empty = MappedBody(center: .zero, idLayer: .zero)
                scatter.setBytes(&empty, length: MemoryLayout<MappedBody>.stride, index: 4)
            }
        }
        scatter.setTexture(atlas, index: 0)
        dispatch(scatter, deposit, count: Int(uniforms.sizeCount.w))
        scatter.endEncoding()

        guard let convert = command.makeComputeCommandEncoder() else { return nil }
        convert.setComputePipelineState(resolve)
        convert.setBuffer(accumulators, offset: 0, index: 0)
        convert.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        convert.setTexture(volume, index: 0)
        dispatch(convert, resolve, count: count)
        convert.endEncoding()
        lastParticles = particles
        lastSupport = uniforms.eyeSupport.w
        lastOriginCell = uniforms.originCell
        lastSize = uniforms.sizeCount
        lastMaps = maps
        lastSelection = selection
        return volume
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, _ state: MTLComputePipelineState, count: Int) {
        let width = min(128, state.maxTotalThreadsPerThreadgroup)
        encoder.dispatchThreadgroups(MTLSize(width: (count + width - 1) / width, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
    }
}

import Foundation
import Metal
import simd

/// Draws one frame of Rocky with Metal ray tracing.
///
/// Everything it needs is allocated once: a frame rewrites the instance buffers and rebuilds the top
/// acceleration structure in place. `render` waits for the GPU, so nothing is written while it is read.
final class Tracer {
  /// `Instance` in trace.metal.
  private struct Instance {
    var transform = matrix_identity_float4x4
    var rotation = matrix_identity_float3x3
    var firstVertex: UInt32 = 0
    var firstIndex: UInt32 = 0
    var material: UInt32 = 0
    /// 0 for a loose stone, 1 for his own, 2 for those on top, which get `bodyShadeLight`.
    var isGraded: UInt32 = 0
    var gain = SIMD4<Float>()
    var uvRange = SIMD4<Float>()
  }

  /// The size of `TracedPixel` in trace.metal.
  private static let tracedPixelSize = 32

  /// `Uniforms` in trace.metal.
  private struct Uniforms {
    var eye, right, up, forward: SIMD4<Float>
    var keyDirection, keyColor: SIMD4<Float>
    var focalLength, aperture, focusDistance: Float
    var frame, samples, width, height: UInt32
  }

  /// Where a mesh lies in the shared buffers, and what every instance of it has in common.
  private struct MeshInfo {
    var fromBox: float4x4
    var template: Instance
  }

  private let queue: MTLCommandQueue
  private let tracePipeline: MTLComputePipelineState
  private let resolvePipeline: MTLComputePipelineState
  private let vertices: MTLBuffer
  private let indices: MTLBuffer
  private let colors: MTLTexture
  private let normals: MTLTexture
  private let meshes: [MeshInfo]
  private let meshStructures: [MTLAccelerationStructure]
  private let instances: MTLBuffer
  private let instanceDescriptors: MTLBuffer
  private let sceneDescriptor: MTLInstanceAccelerationStructureDescriptor
  private let sceneStructure: MTLAccelerationStructure
  private let sceneScratch: MTLBuffer
  /// Averages for every pixel, passed from one kernel to the next.
  private var traced: MTLBuffer
  private var picture: MTLBuffer
  /// Rays for every pixel. It may change between frames.
  var samples: Int
  private(set) var width: Int
  private(set) var height: Int
  /// How long the GPU took for the last frame.
  private(set) var gpuSeconds = 0.0

  init(asset: Asset, shaderPath: String, width: Int, height: Int, samples: Int) throws {
    guard let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
      let queue = device.makeCommandQueue()
    else { throw RendererError("this Mac's GPU does not support ray tracing", exitCode: 3) }
    self.queue = queue
    self.samples = samples
    (self.width, self.height) = (width, height)

    guard let source = try? String(contentsOfFile: shaderPath, encoding: .utf8) else {
      throw RendererError("cannot read the shader \(shaderPath)")
    }
    let library = try device.makeLibrary(source: source, options: nil)
    func pipeline(_ name: String) throws -> MTLComputePipelineState {
      guard let function = library.makeFunction(name: name) else {
        throw RendererError("the shader has no function named \(name)")
      }
      return try device.makeComputePipelineState(function: function)
    }
    tracePipeline = try pipeline("trace")
    resolvePipeline = try pipeline("resolve")

    let loader = GPULoader(device: device, queue: queue)
    (vertices, indices, meshes) = try loader.geometry(asset.meshes)
    meshStructures = try loader.meshStructures(asset.meshes, vertices: vertices, indices: indices)
    (colors, normals) = try loader.textures(asset.materials)

    instances = try loader.buffer(Rig.partCount * MemoryLayout<Instance>.stride)
    instanceDescriptors = try loader.buffer(
      Rig.partCount * MemoryLayout<MTLAccelerationStructureInstanceDescriptor>.stride)
    traced = try loader.buffer(width * height * Self.tracedPixelSize, .storageModePrivate)
    picture = try loader.buffer(width * height * 4)

    sceneDescriptor = MTLInstanceAccelerationStructureDescriptor()
    sceneDescriptor.instancedAccelerationStructures = meshStructures
    sceneDescriptor.instanceCount = Rig.partCount
    sceneDescriptor.instanceDescriptorBuffer = instanceDescriptors
    let sizes = device.accelerationStructureSizes(descriptor: sceneDescriptor)
    guard let structure = device.makeAccelerationStructure(size: sizes.accelerationStructureSize)
    else { throw RendererError.outOfMemory }
    sceneStructure = structure
    sceneScratch = try loader.buffer(max(16, sizes.buildScratchBufferSize), .storageModePrivate)
  }

  func resize(width: Int, height: Int) throws {
    guard (width, height) != (self.width, self.height) else { return }
    let loader = GPULoader(device: queue.device, queue: queue)
    traced = try loader.buffer(width * height * Self.tracedPixelSize, .storageModePrivate)
    picture = try loader.buffer(width * height * 4)
    (self.width, self.height) = (width, height)
  }

  /// Draws the parts. The returned RGBA bytes (not premultiplied) stay valid until the next call.
  func render(_ parts: [Part], frame: Int) throws -> UnsafeRawBufferPointer {
    precondition(parts.count == Rig.partCount)
    // Metal hands out autoreleased objects. Without a pool of its own, a loop that never ends would keep all.
    try autoreleasepool {
      place(parts)
      guard let commands = queue.makeCommandBuffer(),
        let build = commands.makeAccelerationStructureCommandEncoder()
      else { throw RendererError.outOfMemory }
      build.useResources(meshStructures, usage: .read)
      build.build(
        accelerationStructure: sceneStructure, descriptor: sceneDescriptor,
        scratchBuffer: sceneScratch, scratchBufferOffset: 0)
      build.endEncoding()

      guard let encoder = commands.makeComputeCommandEncoder() else { throw RendererError.outOfMemory }
      var uniforms = uniforms(frame: frame, focus: Camera.focus(on: parts[Rig.workStonePart].position))
      encoder.setComputePipelineState(tracePipeline)
      encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
      encoder.setAccelerationStructure(sceneStructure, bufferIndex: 1)
      encoder.setBuffer(vertices, offset: 0, index: 2)
      encoder.setBuffer(indices, offset: 0, index: 3)
      encoder.setBuffer(instances, offset: 0, index: 4)
      encoder.setBuffer(traced, offset: 0, index: 5)
      encoder.setBuffer(picture, offset: 0, index: 6)
      encoder.setTexture(colors, index: 0)
      encoder.setTexture(normals, index: 1)
      encoder.useResources(meshStructures, usage: .read)
      let size = MTLSize(width: width, height: height, depth: 1)
      let group = MTLSize(width: 8, height: 8, depth: 1)
      encoder.dispatchThreads(size, threadsPerThreadgroup: group)
      encoder.setComputePipelineState(resolvePipeline)
      encoder.dispatchThreads(size, threadsPerThreadgroup: group)
      encoder.endEncoding()
      commands.commit()
      commands.waitUntilCompleted()
      if let error = commands.error {
        throw RendererError("the GPU gave up on a frame: \(error.localizedDescription)")
      }
      gpuSeconds = commands.gpuEndTime - commands.gpuStartTime
    }
    return UnsafeRawBufferPointer(start: picture.contents(), count: width * height * 4)
  }

  private func place(_ parts: [Part]) {
    let instance = instances.contents().bindMemory(to: Instance.self, capacity: parts.count)
    let descriptor = instanceDescriptors.contents().bindMemory(
      to: MTLAccelerationStructureInstanceDescriptor.self, capacity: parts.count)
    for (i, part) in parts.enumerated() {
      let mesh = meshes[part.mesh]
      let r = part.rotation.columns
      let placement = float4x4(
        SIMD4(r.0, 0), SIMD4(r.1, 0), SIMD4(r.2, 0), SIMD4(part.position, 1))
      instance[i] = mesh.template
      instance[i].transform = placement * mesh.fromBox
      instance[i].rotation = part.rotation

      let m = instance[i].transform.columns
      descriptor[i] = MTLAccelerationStructureInstanceDescriptor()
      descriptor[i].transformationMatrix = MTLPackedFloat4x3(columns: (
        MTLPackedFloat3Make(m.0.x, m.0.y, m.0.z), MTLPackedFloat3Make(m.1.x, m.1.y, m.1.z),
        MTLPackedFloat3Make(m.2.x, m.2.y, m.2.z), MTLPackedFloat3Make(m.3.x, m.3.y, m.3.z)))
      descriptor[i].options = [.opaque, .disableTriangleCulling]
      descriptor[i].mask = 0xFF
      descriptor[i].accelerationStructureIndex = UInt32(part.mesh)
    }
  }

  private func uniforms(frame: Int, focus: Float) -> Uniforms {
    let (forward, right, up) = (Camera.forward, Camera.right, Camera.up)
    let key = normalize(right * -0.66 + Vec3(0, 0.88, 0) - forward * 0.34)
    return Uniforms(
      eye: SIMD4(Camera.eye, 0), right: SIMD4(right, 0), up: SIMD4(up, 0),
      forward: SIMD4(forward, 0),
      keyDirection: SIMD4(key, 0), keyColor: SIMD4(7.6, 6.7, 5.5, 0),
      focalLength: Float(height) * 0.5 / tan(Camera.fieldOfView * 0.5), aperture: 0.075,
      focusDistance: focus,
      frame: UInt32(truncatingIfNeeded: frame), samples: UInt32(samples),
      width: UInt32(width), height: UInt32(height))
  }
}

// MARK: - Loading

extension Tracer {
  /// Moves an asset into GPU memory.
  private struct GPULoader {
    let device: MTLDevice
    let queue: MTLCommandQueue

    func buffer(_ length: Int, _ options: MTLResourceOptions = .storageModeShared) throws -> MTLBuffer {
      guard let buffer = device.makeBuffer(length: length, options: options) else {
        throw RendererError.outOfMemory
      }
      return buffer
    }

    func geometry(
      _ packed: [Asset.PackedMesh]
    ) throws -> (vertices: MTLBuffer, indices: MTLBuffer, meshes: [MeshInfo]) {
      let vertices = try buffer(packed.reduce(0) { $0 + $1.vertices.count })
      let indices = try buffer(packed.reduce(0) { $0 + $1.indices.count })
      var meshes: [MeshInfo] = []
      var (vertexOffset, indexOffset) = (0, 0)
      for (slot, mesh) in packed.enumerated() {
        let isOnTop = slot == MeshSlot.shell || (MeshSlot.upperLimb..<MeshSlot.lowerLimb).contains(slot)
        mesh.vertices.withUnsafeBytes {
          vertices.contents().advanced(by: vertexOffset).copyMemory(
            from: $0.baseAddress!, byteCount: $0.count)
        }
        mesh.indices.withUnsafeBytes {
          indices.contents().advanced(by: indexOffset).copyMemory(
            from: $0.baseAddress!, byteCount: $0.count)
        }
        let size = mesh.boxSize
        meshes.append(
          MeshInfo(
            fromBox: float4x4(
              SIMD4(size.x, 0, 0, 0), SIMD4(0, size.y, 0, 0), SIMD4(0, 0, size.z, 0),
              SIMD4(mesh.boxLow, 1)),
            template: Instance(
              firstVertex: UInt32(vertexOffset / Asset.vertexSize),
              firstIndex: UInt32(indexOffset / 2), material: UInt32(mesh.material),
              isGraded: mesh.isGraded ? (isOnTop ? 2 : 1) : 0, gain: SIMD4(mesh.gain, mesh.saturation),
              uvRange: SIMD4(lowHalf: mesh.uvLow, highHalf: mesh.uvSize))))
        vertexOffset += mesh.vertices.count
        indexOffset += mesh.indices.count
      }
      return (vertices, indices, meshes)
    }

    func meshStructures(
      _ packed: [Asset.PackedMesh], vertices: MTLBuffer, indices: MTLBuffer
    ) throws -> [MTLAccelerationStructure] {
      var (vertexOffset, indexOffset) = (0, 0)
      return try packed.map { mesh in
        let triangles = MTLAccelerationStructureTriangleGeometryDescriptor()
        triangles.vertexBuffer = vertices
        triangles.vertexBufferOffset = vertexOffset
        triangles.vertexStride = Asset.vertexSize
        triangles.vertexFormat = .ushort3Normalized
        triangles.indexBuffer = indices
        triangles.indexBufferOffset = indexOffset
        triangles.indexType = .uint16
        triangles.triangleCount = mesh.indexCount / 3
        vertexOffset += mesh.vertices.count
        indexOffset += mesh.indices.count
        let descriptor = MTLPrimitiveAccelerationStructureDescriptor()
        descriptor.geometryDescriptors = [triangles]
        return try autoreleasepool { try compactStructure(descriptor) }
      }
    }

    /// Builds a structure, then copies it into one without the slack the build needed.
    private func compactStructure(
      _ descriptor: MTLAccelerationStructureDescriptor
    ) throws -> MTLAccelerationStructure {
      let sizes = device.accelerationStructureSizes(descriptor: descriptor)
      let scratch = try buffer(max(16, sizes.buildScratchBufferSize), .storageModePrivate)
      let compactSize = try buffer(MemoryLayout<UInt32>.size)
      guard let loose = device.makeAccelerationStructure(size: sizes.accelerationStructureSize)
      else { throw RendererError.outOfMemory }
      try encode { encoder in
        encoder.build(
          accelerationStructure: loose, descriptor: descriptor, scratchBuffer: scratch,
          scratchBufferOffset: 0)
        encoder.writeCompactedSize(accelerationStructure: loose, buffer: compactSize, offset: 0)
      }
      let size = Int(compactSize.contents().load(as: UInt32.self))
      guard let compact = device.makeAccelerationStructure(size: size) else {
        throw RendererError.outOfMemory
      }
      try encode { $0.copyAndCompact(sourceAccelerationStructure: loose, destinationAccelerationStructure: compact) }
      return compact
    }

    private func encode(_ work: (MTLAccelerationStructureCommandEncoder) -> Void) throws {
      guard let commands = queue.makeCommandBuffer(),
        let encoder = commands.makeAccelerationStructureCommandEncoder()
      else { throw RendererError.outOfMemory }
      work(encoder)
      encoder.endEncoding()
      commands.commit()
      commands.waitUntilCompleted()
      if let error = commands.error {
        throw RendererError("the GPU could not load the meshes: \(error.localizedDescription)")
      }
    }

    /// Two arrays with a slice for every material: colour with roughness in alpha, and normals.
    func textures(_ materials: [Asset.Material]) throws -> (colors: MTLTexture, normals: MTLTexture) {
      let size = Asset.textureSize
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: true)
      descriptor.textureType = .type2DArray
      descriptor.arrayLength = materials.count
      guard let colors = device.makeTexture(descriptor: descriptor),
        let normals = device.makeTexture(descriptor: descriptor)
      else { throw RendererError.outOfMemory }

      func upload(_ pixels: Pixels, to texture: MTLTexture, slice: Int) {
        texture.replace(
          region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, slice: slice,
          withBytes: pixels.bytes, bytesPerRow: size * 4, bytesPerImage: 0)
      }
      for (slice, material) in materials.enumerated() {
        try autoreleasepool {
          var color = try decode(material.color, channels: 4)
          let roughness = try decode(material.roughness, channels: 1)
          for i in roughness.bytes.indices { color.bytes[i * 4 + 3] = roughness.bytes[i] }
          upload(color, to: colors, slice: slice)
          upload(try decode(material.normal, channels: 4), to: normals, slice: slice)
        }
      }

      guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeBlitCommandEncoder()
      else { throw RendererError.outOfMemory }
      encoder.generateMipmaps(for: colors)
      encoder.generateMipmaps(for: normals)
      encoder.endEncoding()
      commands.commit()
      commands.waitUntilCompleted()
      if let error = commands.error {
        throw RendererError("the GPU could not load the textures: \(error.localizedDescription)")
      }
      return (colors, normals)
    }

    private func decode(_ jpeg: Data, channels: Int) throws -> Pixels {
      try Pixels(jpeg: jpeg, channels: channels, size: Asset.textureSize)
    }
  }
}

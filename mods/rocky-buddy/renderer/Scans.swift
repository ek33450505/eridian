import Foundation

/// Reads the Poly Haven scans (glTF with JPEG textures). Only `bake` needs them.
final class ScanLibrary {
  struct Textures {
    var color: Pixels
    var normal: Pixels
    /// Occlusion, roughness and metalness, one per channel.
    var surface: Pixels
  }

  /// The part of glTF these scans use.
  private struct Document: Decodable {
    struct Resource: Decodable { var uri: String }
    struct View: Decodable {
      var byteOffset: Int?
      var byteStride: Int?
    }
    struct Accessor: Decodable {
      var bufferView: Int
      var byteOffset: Int?
      var componentType: Int
      var count: Int
    }
    struct Primitive: Decodable {
      var attributes: [String: Int]
      var indices: Int
    }
    struct MeshEntry: Decodable { var primitives: [Primitive] }
    struct TextureEntry: Decodable { var source: Int }
    struct TextureReference: Decodable { var index: Int }
    struct Material: Decodable {
      struct Surface: Decodable {
        var baseColorTexture: TextureReference
        var metallicRoughnessTexture: TextureReference
      }
      var pbrMetallicRoughness: Surface
      var normalTexture: TextureReference
    }
    var buffers: [Resource]
    var bufferViews: [View]
    var accessors: [Accessor]
    var meshes: [MeshEntry]
    var materials: [Material]
    var textures: [TextureEntry]
    var images: [Resource]
  }

  private struct Scan {
    var document: Document
    var bytes: Data
    var folder: URL

    /// The glTF files name paths from the original download; here every file sits next to the document.
    func file(_ uri: String) -> URL {
      folder.appendingPathComponent((uri as NSString).lastPathComponent)
    }
  }

  private static let unsignedInt = 5125
  private static let unsignedShort = 5123

  private let folder: URL
  private var scans: [String: Scan] = [:]
  private var meshes: [ScanMesh: Mesh] = [:]

  init(folder: String) { self.folder = URL(fileURLWithPath: folder) }

  func mesh(_ id: ScanMesh) throws -> Mesh {
    if let known = meshes[id] { return known }
    let scan = try scan(id.scan)
    guard let primitive = scan.document.meshes.at(id.index)?.primitives.first,
      let positions = primitive.attributes["POSITION"],
      let normals = primitive.attributes["NORMAL"],
      let uvs = primitive.attributes["TEXCOORD_0"]
    else { throw RendererError("\(id.scan) has no mesh \(id.index) with normals and texture coordinates") }
    let mesh = Mesh(
      positions: try read(positions, 3, from: scan) { Vec3($0[0], $0[1], $0[2]) },
      normals: try read(normals, 3, from: scan) { Vec3($0[0], $0[1], $0[2]) },
      uvs: try read(uvs, 2, from: scan) { SIMD2($0[0], $0[1]) },
      indices: try readIndices(primitive.indices, from: scan))
    guard mesh.normals.count == mesh.positions.count, mesh.uvs.count == mesh.positions.count,
      mesh.indices.count % 3 == 0, mesh.indices.allSatisfy({ $0 < mesh.positions.count })
    else { throw RendererError("\(id.scan) mesh \(id.index) does not fit together") }
    meshes[id] = mesh
    return mesh
  }

  func textures(_ name: String) throws -> Textures {
    let scan = try scan(name)
    guard let material = scan.document.materials.first else {
      throw RendererError("\(name) has no material")
    }
    func pixels(_ reference: Document.TextureReference) throws -> Pixels {
      guard let texture = scan.document.textures.at(reference.index),
        let image = scan.document.images.at(texture.source)
      else { throw RendererError("\(name) names a texture it does not have") }
      return try Pixels(jpeg: Data(contentsOf: scan.file(image.uri)), channels: 4)
    }
    return Textures(
      color: try pixels(material.pbrMetallicRoughness.baseColorTexture),
      normal: try pixels(material.normalTexture),
      surface: try pixels(material.pbrMetallicRoughness.metallicRoughnessTexture))
  }

  private func scan(_ name: String) throws -> Scan {
    if let known = scans[name] { return known }
    let folder = folder.appendingPathComponent(name)
    let document = try JSONDecoder().decode(
      Document.self, from: Data(contentsOf: folder.appendingPathComponent("m.gltf")))
    guard let buffer = document.buffers.first else { throw RendererError("\(name) has no buffer") }
    var scan = Scan(document: document, bytes: Data(), folder: folder)
    scan.bytes = try Data(contentsOf: scan.file(buffer.uri))
    scans[name] = scan
    return scan
  }

  private func read<T>(
    _ accessor: Int, _ width: Int, from scan: Scan, _ make: ([Float]) -> T
  ) throws -> [T] {
    let (start, stride, count) = try layout(accessor, elementSize: width * 4, in: scan)
    return scan.bytes.withUnsafeBytes { bytes in
      (0..<count).map { i in
        make(
          (0..<width).map {
            bytes.loadUnaligned(fromByteOffset: start + i * stride + $0 * 4, as: Float.self)
          })
      }
    }
  }

  private func readIndices(_ accessor: Int, from scan: Scan) throws -> [UInt32] {
    let type = scan.document.accessors.at(accessor)?.componentType
    guard type == Self.unsignedInt || type == Self.unsignedShort else {
      throw RendererError("unknown index type in \(scan.folder.lastPathComponent)")
    }
    let size = type == Self.unsignedInt ? 4 : 2
    let (start, stride, count) = try layout(accessor, elementSize: size, in: scan)
    return scan.bytes.withUnsafeBytes { bytes in
      (0..<count).map { i in
        let offset = start + i * stride
        return size == 4
          ? bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
          : UInt32(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
      }
    }
  }

  private func layout(
    _ index: Int, elementSize: Int, in scan: Scan
  ) throws -> (start: Int, stride: Int, count: Int) {
    guard let accessor = scan.document.accessors.at(index),
      let view = scan.document.bufferViews.at(accessor.bufferView)
    else { throw RendererError("\(scan.folder.lastPathComponent) names data it does not have") }
    let start = (view.byteOffset ?? 0) + (accessor.byteOffset ?? 0)
    let stride = view.byteStride ?? elementSize
    guard start >= 0, stride >= elementSize, accessor.count > 0,
      start + (accessor.count - 1) * stride + elementSize <= scan.bytes.count
    else { throw RendererError("\(scan.folder.lastPathComponent) is cut short") }
    return (start, stride, accessor.count)
  }
}

extension Array {
  func at(_ index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

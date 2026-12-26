import CryptoKit
import Foundation
import simd

/// The one file `run` and `still` need. Everything is little-endian:
///
///     header     magic "ROCKYBIN", version, texture size, mesh count, material count, file size,
///                SHA-256 of the header up to here and everything after the header
///     meshes     `MeshRecord` for every `MeshSlot`
///     materials  `MaterialRecord` for every scan
///     data       vertices, indices and JPEG pictures, each on a 4-byte border
struct Asset {
  static let magic = Array("ROCKYBIN".utf8)
  static let version: UInt32 = 1
  static let headerSize = 64
  static let digestOffset = 32
  static let textureSize = 1024
  static let maxFileSize = 64 << 20
  static let maxMaterials = 16

  /// 16 bytes: position in the mesh's box (3 x 16 bit), octahedral normal (2 x 8 bit), texture
  /// coordinate in the mesh's range (2 x 16 bit), four masks (8 bit). `PackedVertex` in trace.metal.
  static let vertexSize = 16

  struct Material {
    var color: Data
    var normal: Data
    var roughness: Data
  }

  struct PackedMesh {
    var vertices: Data
    /// 16-bit indices, three for every triangle.
    var indices: Data
    var material: Int
    var isGraded: Bool
    var boxLow: Vec3
    var boxSize: Vec3
    var uvLow: SIMD2<Float>
    var uvSize: SIMD2<Float>
    /// Multiplies the texture's colour.
    var gain: Vec3
    var saturation: Float

    var vertexCount: Int { vertices.count / Asset.vertexSize }
    var indexCount: Int { indices.count / 2 }
  }

  var meshes: [PackedMesh]
  var materials: [Material]
}

// MARK: - Reading

extension Asset {
  /// Reads and checks a file. Nothing in it is trusted: every offset, length and index is checked here, so the
  /// GPU never sees one that points outside its buffer.
  init(contentsOf path: String) throws {
    let handle: FileHandle
    do {
      handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    } catch { throw RendererError("cannot open the asset \(path)") }
    defer { try? handle.close() }
    // Read, not mapped: a mapped file that shrinks while in use would crash the process.
    let file = try handle.read(upToCount: Self.maxFileSize + 1) ?? Data()
    try self.init(file)
  }

  init(_ file: Data) throws {
    var reader = ByteReader(file)
    guard file.count >= Self.headerSize, try reader.bytes(8).elementsEqual(Self.magic) else {
      throw RendererError("the asset is not a Rocky file")
    }
    let version = try reader.u32()
    guard version == Self.version else {
      throw RendererError("the asset has version \(version), this program reads \(Self.version)")
    }
    let textureSize = try reader.u32()
    let meshCount = try reader.u32()
    let materialCount = try reader.u32()
    let fileSize = try reader.u64()
    guard fileSize == file.count else {
      throw RendererError("the asset is cut short or too long: \(file.count) of \(fileSize) bytes")
    }
    let digest = try reader.bytes(32)
    guard digest.elementsEqual(Self.digest(of: file)) else {
      throw RendererError("the asset is corrupt: its checksum does not match")
    }
    guard textureSize == Self.textureSize, meshCount == MeshSlot.count,
      (1...Self.maxMaterials).contains(Int(materialCount))
    else { throw RendererError("the asset has the wrong number of meshes or textures") }

    meshes = try (0..<MeshSlot.count).map { _ in
      try Self.readMesh(&reader, file: file, materialCount: Int(materialCount))
    }
    // Every mesh could name the same bytes, and the GPU would get a copy for each.
    guard meshes.reduce(0, { $0 + $1.vertices.count + $1.indices.count }) <= file.count else {
      throw RendererError("the asset holds more mesh data than fits in it")
    }
    materials = try (0..<Int(materialCount)).map { _ in
      Material(
        color: try reader.section(of: file), normal: try reader.section(of: file),
        roughness: try reader.section(of: file))
    }
  }

  private static func readMesh(
    _ reader: inout ByteReader, file: Data, materialCount: Int
  ) throws -> PackedMesh {
    let mesh = PackedMesh(
      vertices: try reader.section(of: file), indices: try reader.section(of: file),
      material: Int(try reader.u32()), isGraded: try reader.u32() != 0,
      boxLow: try reader.vec3(), boxSize: try reader.vec3(),
      uvLow: try reader.vec2(), uvSize: try reader.vec2(),
      gain: try reader.vec3(), saturation: try reader.float())
    guard mesh.vertices.count % vertexSize == 0, (3...65_536).contains(mesh.vertexCount),
      mesh.indices.count % 6 == 0, !mesh.indices.isEmpty, mesh.material < materialCount,
      mesh.boxSize.min() > 0
    else { throw RendererError("the asset holds a malformed mesh") }
    let limit = mesh.vertexCount
    let isInside = mesh.indices.withUnsafeBytes { bytes in
      stride(from: 0, to: bytes.count, by: 2).allSatisfy {
        Int(bytes.loadUnaligned(fromByteOffset: $0, as: UInt16.self)) < limit
      }
    }
    guard isInside else { throw RendererError("the asset holds a triangle without vertices") }
    return mesh
  }

  /// Covers the header too, except for the digest itself.
  private static func digest(of file: Data) -> SHA256.Digest {
    var hash = SHA256()
    hash.update(data: file.prefix(digestOffset))
    hash.update(data: file.dropFirst(headerSize))
    return hash.finalize()
  }
}

/// Reads numbers from the front of a file and never past its end.
private struct ByteReader {
  private let data: Data
  private var position = 0

  init(_ data: Data) { self.data = data }

  mutating func bytes(_ count: Int) throws -> Data {
    guard count <= data.count - position else { throw RendererError("the asset is cut short") }
    defer { position += count }
    return data.dropFirst(position).prefix(count)
  }

  private mutating func number<T: FixedWidthInteger>(_: T.Type) throws -> T {
    try bytes(MemoryLayout<T>.size).withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: T.self)) }
  }

  mutating func u32() throws -> UInt32 { try number(UInt32.self) }
  mutating func u64() throws -> UInt64 { try number(UInt64.self) }

  mutating func float() throws -> Float {
    let value = Float(bitPattern: try u32())
    guard value.isFinite, abs(value) < 1e6 else { throw RendererError("the asset holds a bad number") }
    return value
  }

  mutating func vec2() throws -> SIMD2<Float> { SIMD2(try float(), try float()) }
  mutating func vec3() throws -> Vec3 { Vec3(try float(), try float(), try float()) }

  /// An offset and a length, and the bytes they point to.
  mutating func section(of file: Data) throws -> Data {
    let offset = Int(try u32())
    let length = Int(try u32())
    guard offset >= Asset.headerSize, offset % 4 == 0, length > 0, offset <= file.count,
      length <= file.count - offset
    else { throw RendererError("the asset points outside itself") }
    return file.dropFirst(offset).prefix(length)
  }
}

// MARK: - Writing

extension Asset {
  func encoded() -> Data {
    let meshRecordSize = 16 + 8 + 14 * 4
    let materialRecordSize = 3 * 8
    var records = Data()
    var body = Data()
    let bodyStart =
      Self.headerSize + meshes.count * meshRecordSize + materials.count * materialRecordSize

    func append(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { records.append(contentsOf: $0) } }
    func append(_ value: Float) { append(value.bitPattern) }
    func append(section: Data) {
      append(UInt32(bodyStart + body.count))
      append(UInt32(section.count))
      body.append(section)
      while body.count % 4 != 0 { body.append(0) }
    }

    for mesh in meshes {
      append(section: mesh.vertices)
      append(section: mesh.indices)
      append(UInt32(mesh.material))
      append(UInt32(mesh.isGraded ? 1 : 0))
      for vector in [mesh.boxLow, mesh.boxSize] { for i in 0..<3 { append(vector[i]) } }
      for vector in [mesh.uvLow, mesh.uvSize] { for i in 0..<2 { append(vector[i]) } }
      for i in 0..<3 { append(mesh.gain[i]) }
      append(mesh.saturation)
    }
    for material in materials {
      for picture in [material.color, material.normal, material.roughness] { append(section: picture) }
    }
    precondition(records.count == bodyStart - Self.headerSize)

    var file = Data(Self.magic)
    let counts = [Self.version, UInt32(Self.textureSize), UInt32(meshes.count), UInt32(materials.count)]
    for value in counts { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
    let size = UInt64(bodyStart + body.count)
    withUnsafeBytes(of: size.littleEndian) { file.append(contentsOf: $0) }
    file.append(Data(count: 32))
    file.append(records)
    file.append(body)
    file.replaceSubrange(Self.digestOffset..<Self.headerSize, with: Data(Self.digest(of: file)))
    return file
  }
}

extension Asset.PackedMesh {
  init(_ mesh: Mesh, material: Int, isGraded: Bool, gain: Vec3, saturation: Float) throws {
    guard (3...65_536).contains(mesh.positions.count) else {
      throw RendererError("a sculpted mesh has \(mesh.positions.count) vertices; 65536 is the limit")
    }
    var low = Vec3(repeating: .infinity)
    var high = -low
    for p in mesh.positions {
      low = min(low, p)
      high = max(high, p)
    }
    var uvLow = SIMD2<Float>(repeating: .infinity)
    var uvHigh = -uvLow
    for uv in mesh.uvs {
      uvLow = min(uvLow, uv)
      uvHigh = max(uvHigh, uv)
    }
    let boxSize = high - low
    let uvSize = max(uvHigh - uvLow, SIMD2(repeating: 1e-6))

    var vertices = Data(capacity: mesh.positions.count * Asset.vertexSize)
    func append<T>(_ value: T) { withUnsafeBytes(of: value) { vertices.append(contentsOf: $0) } }
    for i in mesh.positions.indices {
      let p = ((mesh.positions[i] - low) / boxSize * 65_535).rounded(.toNearestOrEven)
      for axis in 0..<3 { append(UInt16(clamp(p[axis], 0, 65_535)).littleEndian) }
      let n = Self.octahedral(mesh.normals[i])
      for axis in 0..<2 { append(Int8(clamp((n[axis] * 127).rounded(), -127, 127))) }
      let uv = ((mesh.uvs[i] - uvLow) / uvSize * 65_535).rounded(.toNearestOrEven)
      for axis in 0..<2 { append(UInt16(clamp(uv[axis], 0, 65_535)).littleEndian) }
      for mask in 0..<4 { append(UInt8(clamp(mesh.masks[i][mask] * 255, 0, 255).rounded())) }
    }
    var indices = Data(capacity: mesh.indices.count * 2)
    for index in mesh.indices {
      withUnsafeBytes(of: UInt16(index).littleEndian) { indices.append(contentsOf: $0) }
    }
    self.init(
      vertices: vertices, indices: indices, material: material, isGraded: isGraded,
      boxLow: low, boxSize: boxSize, uvLow: uvLow, uvSize: uvSize, gain: gain,
      saturation: saturation)
  }

  /// Folds a unit vector onto a square, so two numbers can hold it.
  private static func octahedral(_ n: Vec3) -> SIMD2<Float> {
    let p = SIMD2(n.x, n.y) / (abs(n.x) + abs(n.y) + abs(n.z))
    guard n.z < 0 else { return p }
    return SIMD2((1 - abs(p.y)) * (p.x < 0 ? -1 : 1), (1 - abs(p.x)) * (p.y < 0 ? -1 : 1))
  }
}

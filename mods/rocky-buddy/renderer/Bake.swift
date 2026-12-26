import Foundation
import UniformTypeIdentifiers
import simd

/// Sculpts Rocky from the scans and writes the one file the renderer loads.
func bake(scansFolder: String, output: String) throws {
  let scans = ScanLibrary(folder: scansFolder)
  let stones = try sculptStones(from: scans)
  let names = stones.map(\.scan).uniqued()

  var materials: [Asset.Material] = []
  var averages: [Vec3] = []
  for name in names {
    let textures = try scans.textures(name)
    averages.append(averageColor(textures.color))
    materials.append(
      Asset.Material(
        color: try jpeg(textures.color, quality: 0.80),
        normal: try jpeg(textures.normal, quality: 0.80),
        // Only the roughness is used, and that is the green channel.
        roughness: try jpeg(textures.surface.channel(1), quality: 0.70)))
  }

  let meshes = try stones.map { stone in
    let material = names.firstIndex(of: stone.scan)!
    let toTarget = stone.targetColor / averages[material]
    return try Asset.PackedMesh(
      stone.mesh, material: material, isGraded: !stone.isLoose,
      gain: stone.isLoose ? toTarget : 1 + (toTarget - 1) * 0.97,
      saturation: stone.isLoose ? 0.40 : 0.80)
  }
  let file = Asset(meshes: meshes, materials: materials).encoded()
  _ = try Asset(file)  // never write a file that `run` would refuse
  try file.write(to: URL(fileURLWithPath: output), options: .atomic)

  let triangles = stones.reduce(0) { $0 + $1.mesh.triangleCount }
  let vertices = stones.reduce(0) { $0 + $1.mesh.positions.count }
  let pictures = materials.reduce(0) { $0 + $1.color.count + $1.normal.count + $1.roughness.count }
  print("\(output): \(file.count) bytes, \(triangles) triangles, \(vertices) vertices, "
    + "\(pictures) bytes of textures")
}

private func jpeg(_ pixels: Pixels, quality: Double) throws -> Data {
  var pixels = pixels
  while pixels.width > Asset.textureSize { pixels = pixels.halved() }
  guard pixels.width == Asset.textureSize, pixels.height == Asset.textureSize else {
    throw RendererError("a texture is \(pixels.width)x\(pixels.height) and does not scale to 1024x1024")
  }
  return try pixels.encoded(as: UTType.jpeg.identifier as CFString, quality: quality)
}

/// The average in linear light, without the black space around the scan's pieces.
private func averageColor(_ pixels: Pixels) -> Vec3 {
  var sum = Vec3.zero
  var count: Float = 0
  // Every 97th pixel is plenty, and an odd step does not line up with the rows.
  for i in stride(from: 0, to: pixels.bytes.count, by: 4 * 97) {
    let color =
      Vec3(Float(pixels.bytes[i]), Float(pixels.bytes[i + 1]), Float(pixels.bytes[i + 2])) / 255
    guard color.sum() > 0.05 else { continue }
    sum += color * color
    count += 1
  }
  return sum / max(1, count)
}

extension Array where Element: Hashable {
  /// Drops repeats and keeps the order.
  fileprivate func uniqued() -> [Element] {
    var seen = Set<Element>()
    return filter { seen.insert($0).inserted }
  }
}

import Foundation
import simd

/// The work stone on its way to a star: every stage is the one before it with some more stone knocked off.
/// Only `bake` cuts them; the renderer just needs to know where the star's front is.

/// How the star stands in the work stone. It leans back a little on two flat feet and faces the camera while the
/// stone lies the way it starts out.
enum StarPose {
  private static let (yaw, lean): (Float, Float) = (0.02, 0.21)
  /// Seen from the front: to the right, up along the star, and out of its front.
  static let axes = float3x3(
    Vec3(cos(yaw), 0, -sin(yaw)),
    Vec3(-sin(yaw) * sin(lean), cos(lean), -cos(yaw) * sin(lean)),
    Vec3(sin(yaw) * cos(lean), sin(lean), cos(yaw) * cos(lean)))
  /// The middle of the star, in the stone's coordinates.
  static let center = Vec3(0.029, -0.028, 0.008)

  /// Where a hand holds stages 1...5 from below, and which way it points, in the stone's coordinates: at the
  /// underside, for the star in the notch between its feet, and a little from behind. The fingertips carry it,
  /// `gripReach` beyond the wrist, so the hand hides next to nothing of the front.
  static let grips: [(point: Vec3, direction: Vec3)] = [0.132, 0.132, 0.116, 0.102, 0.097].map {
    (center - axes.columns.1 * $0, axes * Vec3(0, cos(0.35), sin(0.35)))
  }
  static let gripReach: Float = 0.31
}

/// Cuts the stages after the first out of the finished, still finely meshed work stone.
func carveStages(of stone: Mesh, triangleBudget: Int) -> [Mesh] {
  let block = subdivide(stone)
  var stages: [Mesh] = []
  var cuts: [StarCut] = []
  for cut in starCuts {
    cuts.append(cut)
    stages.append(simplify(carve(block, with: cuts), to: triangleBudget))
  }
  return stages
}

// MARK: - The cuts

/// A rough star, all lengths in the stone's units. With a `notch` close to 1 it is just a block with ten sides.
private struct StarCut {
  var tip: Float
  /// How far the corners between the arms are from the middle, as a part of `tip`.
  var notch: Float
  /// Half the width of the blunt end of an arm.
  var bluntness: Float
  /// How far the front is from the middle: at the centre, at the tips and at the corners between the arms.
  var front: (center: Float, tip: Float, corner: Float)
  var back: (center: Float, edge: Float)
  /// How much narrower the back is than the front.
  var draft: Float
  /// How deep the chisel goes at every blow, and how far apart the blows are.
  var chisel: (depth: Float, spacing: Float)
  var seed: UInt32
  /// Flat splits by a single hard blow: the direction each one faces, and how far it is from the middle.
  var splits: [(normal: Vec3, distance: Float)] = []

  /// How far every arm is off its place in an even star, counterclockwise from the top one. The two feet stand
  /// closer together, where the underside of the block still reaches the ground.
  private static let armTurns: [Float] = [0.02, -0.03, 0.035, -0.045, 0.03]

  /// The same for the corners between the arms, from the one right of the top arm: the farther in, the deeper.
  private static let notchDepths: [Float] = [1.02, 0.97, 1.01, 0.90, 0.98]

  /// The shape as triangles around its middle, in the star's axes.
  func faces() -> [(Vec3, Vec3, Vec3)] {
    func jitter(_ i: Int, _ use: Int32) -> Float { latticeHash(Int32(i), use, 3, seed: 77) * 2 - 1 }
    func place(_ angle: Float, _ radius: Float, _ side: Float, _ depth: Float) -> Vec3 {
      let out = SIMD2(cos(angle), sin(angle))
      let p = out * radius + SIMD2(-out.y, out.x) * side
      return Vec3(p.x, p.y, depth)
    }
    var faces: [(Vec3, Vec3, Vec3)] = []
    let (top, bottom) = (Vec3(0, 0, front.center), Vec3(0, 0, -back.center))
    // Around the star: a corner, then the two edges of the next arm's blunt end, and so on. Front and back.
    var rim: [(front: Vec3, back: Vec3)] = []
    for i in 0..<5 {
      let arm = .pi / 2 + Float(i) * 2 * .pi / 5
      let corner = arm - .pi / 5 + 0.05 * jitter(i, 1)
      let reach = tip * notch * Self.notchDepths[i]
      rim.append(
        (place(corner, reach, 0, front.corner), place(corner, reach * (1 - draft), 0, -back.edge)))
      let angle = arm + Self.armTurns[i]
      let length = tip * (1 + 0.03 * jitter(i, 4))
      for side in [-bluntness, bluntness] {
        rim.append(
          (place(angle, length, side, front.tip), place(angle, length * (1 - draft), side, -back.edge)))
      }
    }
    for (a, b) in zip(rim, rim.dropFirst() + rim.prefix(1)) {
      faces += [
        (top, a.front, b.front), (bottom, b.back, a.back), (a.front, a.back, b.back),
        (a.front, b.back, b.front),
      ]
    }
    return faces
  }
}

private let starCuts = [
  // The front gets flat and the corners come off.
  StarCut(
    tip: 0.228, notch: 0.86, bluntness: 0.050, front: (0.142, 0.108, 0.112), back: (0.15, 0.12),
    draft: 0.05, chisel: (0.018, 0.095), seed: 1),
  StarCut(
    tip: 0.208, notch: 0.82, bluntness: 0.040, front: (0.116, 0.078, 0.088), back: (0.12, 0.10),
    draft: 0.05, chisel: (0.016, 0.08), seed: 2),
  // From here on the arms show.
  StarCut(
    tip: 0.198, notch: 0.74, bluntness: 0.034, front: (0.106, 0.068, 0.070), back: (0.095, 0.085),
    draft: 0.05, chisel: (0.014, 0.07), seed: 3),
  StarCut(
    tip: 0.192, notch: 0.65, bluntness: 0.030, front: (0.102, 0.062, 0.058), back: (0.08, 0.07),
    draft: 0.05, chisel: (0.012, 0.06), seed: 4),
  StarCut(
    tip: 0.190, notch: 0.59, bluntness: 0.030, front: (0.100, 0.048, 0.026), back: (0.068, 0.058),
    draft: 0.05, chisel: (0.008, 0.055), seed: 6,
    // One blow took the ridge off the left arm, one the front of the top arm's end, and a light one the lower
    // corner of the right arm.
    splits: [
      (normalize(Vec3(-0.35, 0.25, 0.90)), 0.091), (normalize(Vec3(0.20, 0.70, 0.69)), 0.132),
      (normalize(Vec3(0.95, -0.20, 0.24)), 0.162),
    ]),
]

/// The flat side all stages rest on. The ground is 0.155 below the stone's middle, see `Rig.workPlace`.
private let restingHeight: Float = -0.157

// MARK: - Cutting

/// A cut made ready for many directions.
private struct Tool {
  private struct Face {
    var corner, edge1, edge2, normal: Vec3
  }
  private let cut: StarCut
  private let faces: [Face]

  init(_ cut: StarCut) {
    self.cut = cut
    faces = cut.faces().map {
      Face(
        corner: $0.0, edge1: $0.1 - $0.0, edge2: $0.2 - $0.0,
        normal: normalize(cross($0.1 - $0.0, $0.2 - $0.0)))
    }
  }

  /// The way from the middle to the surface, and the side it meets there. Without the marks of the chisel.
  func flat(toward direction: Vec3) -> (distance: Float, normal: Vec3) {
    var best: (distance: Float, normal: Vec3) = (0, direction)
    for face in faces {
      let h = cross(direction, face.edge2)
      let det = dot(face.edge1, h)
      guard abs(det) > 1e-9 else { continue }
      let s = -face.corner
      let u = dot(s, h) / det
      let q = cross(s, face.edge1)
      let v = dot(direction, q) / det
      guard u >= -1e-4, v >= -1e-4, u + v <= 1.0002 else { continue }
      let distance = dot(face.edge2, q) / det
      if distance > best.distance {
        best = (distance, dot(face.normal, direction) < 0 ? -face.normal : face.normal)
      }
    }
    return best
  }

  /// The way to the carved surface, with rounded edges and chisel marks, and how deep the chisel went, 0...1.
  func carved(toward direction: Vec3) -> (distance: Float, mark: Float) {
    let side = normalize(cross(direction, abs(direction.y) < 0.9 ? Vec3(0, 1, 0) : Vec3(1, 0, 0)))
    let other = cross(direction, side)
    let hit = flat(toward: direction)
    var sum = hit.distance
    let blur = 0.0035 / hit.distance
    for i in 0..<6 {
      let angle = Float(i) * .pi / 3
      sum += flat(
        toward: normalize(direction + (side * cos(angle) + other * sin(angle)) * blur)
      ).distance
    }
    let distance = sum / 7
    let mark = chiselMark(direction * distance / cut.chisel.spacing, seed: 40 + cut.seed)
    var carved = distance - cut.chisel.depth * mark / max(0.45, dot(hit.normal, direction))
    for split in cut.splits where dot(split.normal, direction) > 0 {
      carved = min(carved, split.distance / dot(split.normal, direction))
    }
    return (carved, mark)
  }
}

/// Every blow leaves a shallow hollow. Where two of them meet there is a ridge: 1 in a hollow, 0 on the ridges.
private func chiselMark(_ p: Vec3, seed: UInt32) -> Float {
  let base = SIMD3<Int32>(p.rounded(.down))
  var nearest: Float = 9
  for z: Int32 in -1...1 {
    for y: Int32 in -1...1 {
      for x: Int32 in -1...1 {
        let cell = base &+ SIMD3(x, y, z)
        let jitter = Vec3(
          latticeHash(cell.x, cell.y, cell.z, seed: seed),
          latticeHash(cell.x, cell.y, cell.z, seed: seed + 50),
          latticeHash(cell.x, cell.y, cell.z, seed: seed + 100))
        nearest = min(nearest, length_squared(Vec3(cell) + jitter - p))
      }
    }
  }
  return max(0, 1 - nearest)
}

/// Moves every point of the block straight toward the star's middle until it is inside all cuts. What no cut
/// reaches keeps its skin.
private func carve(_ block: Mesh, with cuts: [StarCut]) -> Mesh {
  let tools = cuts.map(Tool.init)
  let (axes, center) = (StarPose.axes, StarPose.center)
  let toStar = axes.transpose
  let count = block.positions.count
  var points = block.positions
  var masks = block.masks
  var isCut = [Bool](repeating: false, count: count)
  points.withUnsafeMutableBufferPointer { points in
    masks.withUnsafeMutableBufferPointer { masks in
      isCut.withUnsafeMutableBufferPointer { isCut in
        nonisolated(unsafe) let (points, masks, isCut) = (points, masks, isCut)
        let chunks = 64
        DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
          for i in (count * chunk / chunks)..<(count * (chunk + 1) / chunks) {
            let way = points[i] - center
            let skin = length(way)
            let direction = way / skin
            var (distance, mark) = (skin, Float(1))
            for tool in tools {
              let surface = tool.carved(toward: toStar * direction)
              if surface.distance < distance { (distance, mark) = surface }
            }
            if direction.y < -1e-3 {
              let resting = (restingHeight - center.y) / direction.y
              if resting < distance { (distance, mark) = (resting, 1) }
            }
            isCut[i] = distance < skin
            points[i] = center + direction * distance
            masks[i].y = smoothstep(0, 0.012, skin - distance) * (1 - 0.35 * mark)
          }
        }
      }
    }
  }
  return textured(block, movedTo: points, masks: masks, isCut: isCut, tools: tools)
}

// MARK: - The texture of a cut

/// A cut shows the same scan: every side of it gets a piece from the middle of the stone's largest patch in the
/// texture, instead of the skin that was there, which would be squeezed together.
private enum CutTexture {
  static let patch = SIMD2<Float>(0.238, 0.525)
  /// How much of the texture's width one unit of stone takes. The skin has 0.56.
  static let density: Float = 0.50

  /// `side` is the main axis of the surface there: 0...2, in the star's axes.
  static func place(_ p: Vec3, side: Int) -> SIMD2<Float> {
    switch side {
    case 0: return patch + SIMD2(p.z + 0.02, p.y) * density
    case 1: return patch + SIMD2(p.z - 0.02, p.x) * density
    default: return patch + SIMD2(p.y, p.x) * density
    }
  }
}

private func textured(
  _ block: Mesh, movedTo points: [Vec3], masks: [SIMD4<Float>], isCut: [Bool], tools: [Tool]
) -> Mesh {
  let toStar = StarPose.axes.transpose
  var mesh = Mesh(positions: [], normals: [], uvs: [], indices: [])
  // A point gets one vertex for every side it belongs to; the skin counts as a side.
  var vertices: [Int: UInt32] = [:]
  for t in stride(from: 0, to: block.indices.count, by: 3) {
    let corners = (0..<3).map { Int(block.indices[t + $0]) }
    var side = 3
    if corners.allSatisfy({ isCut[$0] }) {
      let middle = toStar * ((points[corners[0]] + points[corners[1]] + points[corners[2]]) / 3 - StarPose.center)
      let direction = normalize(middle)
      // The innermost cut made this side.
      let hits = tools.map { $0.flat(toward: direction) }
      let normal = abs(hits.min { $0.distance < $1.distance }!.normal)
      side = normal.z >= max(normal.x, normal.y) * 0.8 ? 2 : normal.x > normal.y ? 0 : 1
    }
    for corner in corners {
      let key = corner * 4 + side
      if vertices[key] == nil {
        vertices[key] = UInt32(mesh.positions.count)
        mesh.positions.append(points[corner])
        mesh.masks.append(masks[corner])
        mesh.uvs.append(
          side == 3
            ? block.uvs[corner] : CutTexture.place(toStar * (points[corner] - StarPose.center), side: side))
      }
      mesh.indices.append(vertices[key]!)
    }
  }
  mesh.normals = weldedNormals(mesh)
  // Where a crevice of the scan folds over itself, a cut would face inward and turn black.
  for i in mesh.normals.indices where mesh.masks[i].y > 0 {
    if dot(mesh.normals[i], mesh.positions[i] - StarPose.center) < 0 { mesh.normals[i] = -mesh.normals[i] }
  }
  return mesh
}

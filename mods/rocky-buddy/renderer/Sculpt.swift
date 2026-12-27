import Foundation
import simd

/// Turns scanned rocks into Rocky's stones: fits them to a body part, cuts plates and cracks into them, and
/// paints masks for stains. Only `bake` runs this.

struct Mesh {
  var positions: [Vec3]
  var normals: [Vec3]
  var uvs: [SIMD2<Float>]
  /// Crack, mineral stain, ochre wash and pale dust, each about 0...1.
  var masks: [SIMD4<Float>] = []
  var indices: [UInt32]

  var triangleCount: Int { indices.count / 3 }
}

/// A sculpted stone and what it takes to colour it.
struct Stone {
  var mesh: Mesh
  var scan: String
  /// Loose stones keep their own dark colour; everything else is graded toward Rocky's.
  var isLoose: Bool
  /// The colour the scan is graded toward.
  var targetColor: Vec3
}

// MARK: - The parts list

private struct Recipe {
  var scan: ScanMesh
  var halfSize: Vec3
  var flip = false
  var turn: Float = 0
  var taper: Float = 0
  /// How much narrower the end at the knee is, so that it sits in the joint instead of sticking out of it.
  var elbow: Float = 0
  /// How far the scan is pulled toward a block with flat, split sides. See `SplitBlock`.
  var wrap: Float
  var carving: Carving
  var triangleBudget: Int
}

private struct Carving {
  enum Kind { case shell, limb, small }
  var kind = Kind.small
  var seed: UInt32
  var plateDensity: Float
  var depth: Float
  var stain: Float

  /// Limbs stain most at the end that meets the knee or the shell.
  var stainsAtEnds: Bool { kind == .limb }
}

struct ScanMesh: Hashable {
  var scan: String
  var index = 0

  static let boulder3 = ScanMesh(scan: "namaqualand_boulder_03")
  static let boulder4 = ScanMesh(scan: "namaqualand_boulder_04")
  static let boulder5 = ScanMesh(scan: "namaqualand_boulder_05")
  static let boulder6 = ScanMesh(scan: "namaqualand_boulder_06")
  static let slabA = ScanMesh(scan: "namaqualand_boulders_01", index: 0)
  static let slabB = ScanMesh(scan: "namaqualand_boulders_01", index: 1)
  static let rockA = ScanMesh(scan: "namaqualand_rocks_01", index: 0)
  static let rockB = ScanMesh(scan: "namaqualand_rocks_01", index: 1)
  static let smallRock = ScanMesh(scan: "rock_07")
}

/// Every stone up to the hammer stone, in `MeshSlot` order. `carveStages` makes the others.
private let recipes: [Recipe] = {
  var list = [
    Recipe(
      scan: .boulder4, halfSize: Vec3(0.56, 0.68, 0.52), turn: 5.2, wrap: 0.93,
      carving: Carving(kind: .shell, seed: 4, plateDensity: 1.55, depth: 0.022, stain: 0.16),
      triangleBudget: 72_000)
  ]
  // The seeds are picked by eye: with others the cracks close to rings that look like a face or a letter.
  let upper: [(ScanMesh, flip: Bool, turn: Float)] = [
    (.boulder6, false, 0.3), (.boulder5, false, 1.2), (.boulder3, true, 2.0),
    (.boulder6, true, 2.6), (.boulder5, true, 0.8),
  ]
  for (i, limb) in upper.enumerated() {
    list.append(
      Recipe(
        scan: limb.0, halfSize: Vec3(0.180, 0.42, 0.165), flip: limb.flip, turn: limb.turn,
        taper: -0.02, wrap: 0.88,
        carving: Carving(
          kind: .limb, seed: 25 + UInt32(i), plateDensity: 2.1, depth: 0.015, stain: 0.60),
        triangleBudget: 32_000))
  }
  let lower: [(ScanMesh, flip: Bool, turn: Float, seed: UInt32)] = [
    (.boulder6, false, 2.9, 70), (.boulder6, true, 0.6, 171), (.boulder4, false, 2.2, 172),
    (.boulder5, false, 0.4, 173), (.boulder6, false, 1.9, 174),
  ]
  for limb in lower {
    list.append(
      Recipe(
        scan: limb.0, halfSize: Vec3(0.200, 0.62, 0.170), flip: limb.flip, turn: limb.turn,
        taper: 0.10, elbow: 0.22, wrap: 0.90,
        carving: Carving(
          kind: .limb, seed: limb.seed, plateDensity: 1.9, depth: 0.016, stain: 0.66),
        triangleBudget: 42_000))
  }
  let knuckles: [(ScanMesh, turn: Float)] = [(.slabA, 0.4), (.rockA, 1.5), (.slabB, 2.4)]
  for (i, knuckle) in knuckles.enumerated() {
    list.append(
      Recipe(
        scan: knuckle.0, halfSize: Vec3(0.158, 0.14, 0.142), turn: knuckle.turn, wrap: 0.7,
        carving: Carving(seed: 30 + UInt32(i), plateDensity: 5, depth: 0.012, stain: 0.3),
        triangleBudget: 8_000))
  }
  let near: [(ScanMesh, turn: Float)] = [(.rockB, 0), (.boulder6, 1.0), (.boulder5, 2.0)]
  for (i, finger) in near.enumerated() {
    list.append(
      Recipe(
        scan: finger.0, halfSize: Vec3(0.086, 0.160, 0.082), turn: finger.turn, taper: 0.06,
        wrap: 0.70,
        carving: Carving(seed: 40 + UInt32(i), plateDensity: 2.4, depth: 0.007, stain: 0.2),
        triangleBudget: 8_000))
  }
  let far: [(ScanMesh, turn: Float)] = [(.boulder6, 0.5), (.boulder5, 1.8), (.rockB, 2.6)]
  for (i, finger) in far.enumerated() {
    list.append(
      Recipe(
        scan: finger.0, halfSize: Vec3(0.078, 0.128, 0.074), turn: finger.turn, taper: 0.28,
        wrap: 0.70,
        carving: Carving(seed: 50 + UInt32(i), plateDensity: 2.4, depth: 0.006, stain: 0.2),
        triangleBudget: 8_000))
  }
  list.append(
    Recipe(
      scan: .rockB, halfSize: Vec3(0.20, 0.165, 0.18), turn: 0.9, wrap: 0.55,
      carving: Carving(seed: 60, plateDensity: 4, depth: 0.004, stain: 0),
      triangleBudget: 13_000))
  list.append(
    Recipe(
      scan: .smallRock, halfSize: Vec3(0.105, 0.19, 0.115), taper: 0.12, wrap: 0.55,
      carving: Carving(seed: 61, plateDensity: 4, depth: 0.003, stain: 0),
      triangleBudget: 13_000))
  return list
}()

/// Half the width, height and depth of every stone up to the hammer stone, in `MeshSlot` order.
let stoneHalfSizes = recipes.map(\.halfSize)

/// The flat sides the shell is cut to, in its own coordinates: a point is inside where its dot product with every
/// one of them is below 1. The stone itself stays within a few hundredths of them.
let shellSides: [Vec3] = SplitBlock(recipes[MeshSlot.shell].carving).planes.map {
  $0 / recipes[MeshSlot.shell].halfSize
}

private let rockyColor = Vec3(0.215, 0.168, 0.122)

func sculptStones(from scans: ScanLibrary) throws -> [Stone] {
  // Loading fills the library's cache, so it stays on one thread; the sculpting itself does not.
  let sources = try recipes.map { try scans.mesh($0.scan) }
  var stones = [Stone?](repeating: nil, count: recipes.count)
  var stages: [Mesh] = []
  stones.withUnsafeMutableBufferPointer { buffer in
    nonisolated(unsafe) let buffer = buffer
    nonisolated(unsafe) var block: Mesh?
    DispatchQueue.concurrentPerform(iterations: recipes.count) { slot in
      let recipe = recipes[slot]
      let fitted = fit(sources[slot], recipe)
      let carved = carve(fitted, halfSize: recipe.halfSize, recipe.carving)
      if slot == MeshSlot.workStone { block = carved }
      buffer[slot] = Stone(
        mesh: simplify(carved, to: recipe.triangleBudget),
        scan: recipe.scan.scan,
        isLoose: slot >= MeshSlot.workStone,
        targetColor: slot == MeshSlot.workStone
          ? Vec3(0.080, 0.084, 0.092)
          : slot == MeshSlot.hammerStone ? Vec3(0.125, 0.128, 0.135) : rockyColor)
    }
    stages = carveStages(of: block!, triangleBudget: 9_000)
  }
  let workStone = stones[MeshSlot.workStone]!
  return stones.compactMap { $0 }
    + stages.map {
      var stone = workStone
      stone.mesh = $0
      return stone
    }
}

// MARK: - Fitting

/// Turns a scan so its longest side is y (the shell keeps its own up), and shapes it to `halfSize`.
private func fit(_ source: Mesh, _ recipe: Recipe) -> Mesh {
  var low = Vec3(repeating: .infinity)
  var high = -low
  for p in source.positions {
    low = min(low, p)
    high = max(high, p)
  }
  let size = high - low
  let center = (high + low) / 2
  let isShell = recipe.carving.kind == .shell
  let byLength = [0, 1, 2].sorted { size[$0] > size[$1] }
  let (axisX, axisY, axisZ) = isShell ? (0, 1, 2) : (byLength[1], byLength[0], byLength[2])
  let (cosTurn, sinTurn) = (cos(recipe.turn), sin(recipe.turn))
  let half = recipe.halfSize

  let block = SplitBlock(recipe.carving)
  var mesh = source
  for i in source.positions.indices {
    let unit = (source.positions[i] - center) / (size / 2)
    var p = Vec3(unit[axisX], unit[axisY] * (recipe.flip ? -1 : 1), unit[axisZ])
    p = Vec3(p.x * cosTurn - p.z * sinTurn, p.y, p.x * sinTurn + p.z * cosTurn)

    // Pull it toward a split block, which hides that every limb starts as the same few boulders.
    let distance = max(length(p), 1e-4)
    let direction = p / distance
    p = direction * mix(distance, block.surface(toward: direction), recipe.wrap) * half

    let height = p.y / half.y
    let narrowing = (1 - recipe.taper * height) * (1 - recipe.elbow * smoothstep(0.45, 1.0, -height))
    p.x *= narrowing
    p.z *= narrowing
    mesh.positions[i] = p
  }
  mesh.normals = weldedNormals(mesh)
  return mesh
}

/// A block of stone split along flat planes, about one unit in every direction from its centre.
private struct SplitBlock {
  /// Directions that point away from the centre, divided by how far off the plane is.
  private(set) var planes: [Vec3] = []
  /// How crisp the edges between the planes are.
  private var sharpness: Float

  init(_ carving: Carving) {
    sharpness = carving.kind == .shell ? 55 : 40
    /// A repeatable number in -1...1, another one for every plane and use.
    func jitter(_ plane: Int, _ use: Int32) -> Float {
      latticeHash(Int32(plane), use, 7, seed: carving.seed) * 2 - 1
    }
    switch carving.kind {
    case .shell:
      // Five broad sides that lean out toward the top, five that draw in below, five that slope to the crown.
      for i in 0..<5 {
        let angle = .pi / 2 + Float(i) * 2 * .pi / 5 + 0.10 * jitter(i, 1)
        add(angle, up: 0.10 + 0.08 * jitter(i, 2), distance: 0.93 + 0.03 * jitter(i, 3))
        add(angle, up: -0.52 + 0.08 * jitter(i, 4), distance: 0.86 + 0.03 * jitter(i, 5))
        add(angle + .pi / 5, up: 0.95 + 0.2 * jitter(i, 6), distance: 0.97 + 0.03 * jitter(i, 7))
      }
      add(Vec3(0.06, 1, 0.05), distance: 0.98)
      add(Vec3(0, -1, 0), distance: 0.97)
    case .limb:
      for i in 0..<5 {
        let angle = Float(i) * 2 * .pi / 5 + 0.9 * jitter(9, 1) + 0.28 * jitter(i, 1)
        add(angle, up: 0.10 * jitter(i, 2), distance: 0.90 + 0.07 * jitter(i, 3))
      }
      // Both ends are broken off at three angles.
      for i in 0..<3 {
        let angle = Float(i) * 2 * .pi / 3 + 3 * jitter(8, 1)
        add(angle, up: 1.25, distance: 0.98 + 0.06 * jitter(i, 4))
        add(angle, up: -1.25, distance: 0.98 + 0.06 * jitter(i, 5))
      }
      add(Vec3(0, 1, 0), distance: 0.98)
      add(Vec3(0, -1, 0), distance: 0.98)
    case .small:
      for i in 0..<6 {
        let angle = Float(i) * .pi / 3 + 0.3 * jitter(i, 1)
        add(angle, up: 0.15 * jitter(i, 2), distance: 0.92 + 0.05 * jitter(i, 3))
      }
      for i in 0..<3 {
        let angle = Float(i) * 2 * .pi / 3 + 3 * jitter(8, 1)
        add(angle, up: 1.67, distance: 0.97)
        add(angle, up: -1.67, distance: 0.97)
      }
    }
  }

  private mutating func add(_ angle: Float, up: Float, distance: Float) {
    add(Vec3(cos(angle), up, sin(angle)), distance: distance)
  }

  private mutating func add(_ normal: Vec3, distance: Float) {
    planes.append(normalize(normal) / distance)
  }

  /// From the centre to the surface. The nearest plane decides, and close to an edge the next one takes over.
  func surface(toward direction: Vec3) -> Float {
    var sum: Float = 0
    for plane in planes { sum += powf(max(0, dot(plane, direction)), sharpness) }
    return powf(max(sum, 1e-9), -1 / sharpness)
  }
}

// MARK: - Carving

/// How much of a vertex a feature takes away, and how dark it leaves it.
private struct Cut {
  var depth: Float = 0
  var crack: Float = 0

  mutating func add(depth: Float, crack: Float) {
    self.depth += depth
    self.crack = max(self.crack, crack)
  }
}

private func carve(_ source: Mesh, halfSize: Vec3, _ carving: Carving) -> Mesh {
  // The coarser scans need more vertices before thin cracks can be cut into them.
  let isCoarse = source.triangleCount < 80_000 && carving.kind != .small
  var mesh = relax(isCoarse ? subdivide(source) : source, rounds: 3)
  let normals = weldedNormals(mesh)
  let surface = mesh.positions
  var masks = [SIMD4<Float>](repeating: .zero, count: surface.count)

  let chunks = 64
  mesh.positions.withUnsafeMutableBufferPointer { positions in
    masks.withUnsafeMutableBufferPointer { masks in
      nonisolated(unsafe) let (positions, masks) = (positions, masks)
      DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
        let count = surface.count
        for i in (count * chunk / chunks)..<(count * (chunk + 1) / chunks) {
          let p = surface[i]
          // Halfway between the scan's normal and the plain ellipsoid's: folds would tangle otherwise.
          let smooth = normalize(p / (halfSize * halfSize))
          let direction = normalize(normals[i] * 0.5 + smooth * 0.5)
          // Every stone samples another region of the noise.
          let q = p + Vec3(Float(carving.seed) * 3.7, Float(carving.seed) * 1.3, 0)

          var cut = plates(q, carving)
          switch carving.kind {
          case .limb: cut = addSplits(p, halfHeight: halfSize.y, seed: carving.seed, to: cut)
          case .shell: cut = addVents(p, to: addClefts(p, halfHeight: halfSize.y, to: cut))
          case .small: break
          }
          positions[i] = p + direction * cut.depth
          masks[i] = stains(q, height: p.y / halfSize.y, crack: cut.crack, carving)
        }
      }
    }
  }
  mesh.masks = masks
  mesh.normals = weldedNormals(mesh)
  return mesh
}

/// Broad plates with cracks between them, and finer cracks inside some of the plates. The masks in between
/// leave whole areas uncracked: even cracking looks like a pattern, not like stone.
private func plates(_ q: Vec3, _ carving: Carving) -> Cut {
  let seed = carving.seed
  let warp =
    Vec3(layeredNoise(q * 3.1, seed: 11), layeredNoise(q * 3.1, seed: 12), layeredNoise(q * 3.1, seed: 13))
    * 0.24
  let plateEdge = cellEdge((q * Vec3(1.12, 0.74, 1.12) + warp) * carving.plateDensity, seed: 100 + seed)
  let fineEdge = cellEdge((q + warp * 0.7) * carving.plateDensity * 2.6, seed: 200 + seed)
  let plateMask = smoothstep(-0.30, 0.05, surfaceNoise(q * 2.4, seed: 300 + seed))
  let fineMask = smoothstep(0.0, 0.35, surfaceNoise(q * 2.9, seed: 400 + seed))
  let crackWidth = 0.55 + 0.75 * (surfaceNoise(q * 4.7, seed: 800 + seed) * 0.5 + 0.5)

  let coarse = (1 - smoothstep(0.004, 0.075 * crackWidth, plateEdge)) * plateMask * crackWidth
  let fine = (1 - smoothstep(0.015, 0.10, fineEdge)) * fineMask
  let bulge = 0.30 * (smoothstep(0, 0.5, plateEdge) - 0.5) * plateMask
  let depth =
    carving.depth * (bulge - coarse - 0.42 * fine) + 0.008 * layeredNoise(q * 4.2, seed: 900 + seed)
  return Cut(depth: depth, crack: max(coarse, fine * 0.8))
}

/// Two long splits down a limb.
private func addSplits(_ p: Vec3, halfHeight: Float, seed: UInt32, to base: Cut) -> Cut {
  var cut = base
  for split: Int32 in 0..<2 {
    let start = latticeHash(split, 1, 0, seed: seed) * 6.283
    let middle = latticeHash(split, 2, 0, seed: seed) * 1.4 - 0.7
    let reach = 0.22 + 0.30 * latticeHash(split, 3, 0, seed: seed)
    let along = (p.y / halfHeight - middle) / reach
    guard abs(along) < 1 else { continue }
    var angle =
      atan2(p.z, p.x) - start
      - 0.35 * surfaceNoise(Vec3(p.y * 3, Float(split), 0), seed: seed)
      - 0.12 * surfaceNoise(Vec3(p.y * 17, Float(split), 0), seed: seed)
    angle -= 6.28319 * (angle / 6.28319).rounded()
    let distance = abs(angle) * length(SIMD2(p.x, p.z))
    let strength =
      (1 - smoothstep(0, 0.011 + 0.010 * (1 - along * along), distance))
      * smoothstep(0, 0.3, 1 - abs(along))
    cut.add(depth: -0.030 * strength, crack: strength)
  }
  return cut
}

private struct Cleft {
  var topX: Float
  var bottomX: Float
  /// Where it starts and ends, as fractions of the shell's half height.
  var top: Float
  var bottom: Float
  var width: Float
  var depth: Float
}

/// The deep one runs down from the crown, with two lesser ones beside it.
private let clefts = [
  Cleft(topX: 0.055, bottomX: -0.04, top: 1.2, bottom: -0.10, width: 0.017, depth: 0.085),
  Cleft(topX: -0.20, bottomX: -0.10, top: 0.45, bottom: -0.75, width: 0.010, depth: 0.035),
  Cleft(topX: 0.17, bottomX: 0.27, top: 0.10, bottom: -1.2, width: 0.011, depth: 0.040),
]

private func addClefts(_ p: Vec3, halfHeight: Float, to base: Cut) -> Cut {
  var cut = base
  let y = p.y / halfHeight
  for cleft in clefts {
    let along = (y - cleft.bottom) / (cleft.top - cleft.bottom)
    guard along > 0 && along < 1 && (p.z > -0.05 || y > 0.75) else { continue }
    let channel = cleft.topX * 50
    let center =
      mix(cleft.bottomX, cleft.topX, along)
      + 0.035 * surfaceNoise(Vec3(p.y * 7, 1, channel), seed: 9)
      + 0.012 * surfaceNoise(Vec3(p.y * 24, 2, channel), seed: 9)
    let strength =
      (1 - smoothstep(cleft.width * 0.35, cleft.width * 1.6, abs(p.x - center)))
      * smoothstep(0, 0.18, along)
      * (p.z > 0 ? 1 : smoothstep(-0.25, 0, p.z))
    cut.add(depth: -cleft.depth * strength, crack: strength)
  }
  return cut
}

/// Small vents in a cluster on either flank, laid out like the seeds of a sunflower.
private func addVents(_ p: Vec3, to base: Cut) -> Cut {
  guard abs(p.x) > 0.1 else { return base }
  var cut = base
  for vent in 0..<13 {
    let angle = Float(vent) * 2.4
    let radius = 0.046 * Float(vent).squareRoot()
    let center = SIMD2<Float>(0.10 + radius * sin(angle) * 1.5, 0.27 + radius * cos(angle))
    let strength = 1 - smoothstep(0.011, 0.021, length(SIMD2(p.y, p.z) - center))
    cut.add(depth: -0.03 * strength, crack: strength)
  }
  return cut
}

private func stains(_ q: Vec3, height: Float, crack: Float, _ carving: Carving) -> SIMD4<Float> {
  let seed = carving.seed
  let nearEnd =
    carving.stainsAtEnds
    ? max(smoothstep(0.45, 0.95, -height), 0.55 * smoothstep(0.5, 0.95, height)) : 0.25
  // Copper weathers where water stays: at the joints and in the cracks. The fine noise makes the edges ragged.
  let mineral =
    smoothstep(
      0, 0.42,
      layeredNoise(q * 3.4, seed: 500 + seed) + 0.65 * nearEnd * carving.stain - 0.22 + 0.16 * crack
        + 0.30 * layeredNoise(q * 14, seed: 520 + seed) + 0.12 * surfaceNoise(q * 60, seed: 3))
    * min(1, carving.stain * 2)
  let ochre = smoothstep(0.05, 0.45, layeredNoise(q * 2.7, seed: 600 + seed)) * 0.6
  let dust = smoothstep(-0.1, 0.6, layeredNoise(q * 5, seed: 700 + seed))
  return SIMD4(crack, mineral, ochre, dust)
}

private func layeredNoise(_ p: Vec3, seed: UInt32) -> Float {
  0.55 * surfaceNoise(p, seed: seed)
    + 0.28 * surfaceNoise(p * 2.1 + 3.1, seed: seed + 1)
    + 0.14 * surfaceNoise(p * 4.3 + 7.7, seed: seed + 2)
}

/// Distance to the nearest border between scattered cells: zero on the border, larger inside a cell.
private func cellEdge(_ p: Vec3, seed: UInt32) -> Float {
  let base = SIMD3<Int32>(p.rounded(.down))
  var nearest: Float = 9
  var second: Float = 9
  for z: Int32 in -1...1 {
    for y: Int32 in -1...1 {
      for x: Int32 in -1...1 {
        let cell = base &+ SIMD3(x, y, z)
        let jitter = Vec3(
          latticeHash(cell.x, cell.y, cell.z, seed: seed),
          latticeHash(cell.x, cell.y, cell.z, seed: seed + 1),
          latticeHash(cell.x, cell.y, cell.z, seed: seed + 2))
        let distance = length_squared(Vec3(cell) + jitter - p)
        if distance < nearest {
          second = nearest
          nearest = distance
        } else if distance < second {
          second = distance
        }
      }
    }
  }
  return second.squareRoot() - nearest.squareRoot()
}

// MARK: - Mesh operations

/// Scans repeat a vertex wherever the texture has a seam. This finds the ones that share a place.
/// Returns a group number for every vertex, and the number of groups.
func weldGroups(_ positions: [Vec3]) -> (groups: [Int], count: Int) {
  var known: [SIMD3<Int32>: Int] = [:]
  known.reserveCapacity(positions.count)
  let groups = positions.map { p in
    let key = SIMD3<Int32>((p * 20_000).rounded(.toNearestOrEven))
    if let group = known[key] { return group }
    known[key] = known.count
    return known.count - 1
  }
  return (groups, known.count)
}

/// Splits every triangle in four.
func subdivide(_ source: Mesh) -> Mesh {
  var mesh = source
  var midpoints: [UInt64: UInt32] = [:]
  midpoints.reserveCapacity(source.indices.count)
  func midpoint(_ a: UInt32, _ b: UInt32) -> UInt32 {
    let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
    if let known = midpoints[key] { return known }
    let new = UInt32(mesh.positions.count)
    mesh.positions.append((mesh.positions[Int(a)] + mesh.positions[Int(b)]) / 2)
    mesh.uvs.append((mesh.uvs[Int(a)] + mesh.uvs[Int(b)]) / 2)
    if !source.masks.isEmpty { mesh.masks.append((mesh.masks[Int(a)] + mesh.masks[Int(b)]) / 2) }
    midpoints[key] = new
    return new
  }
  mesh.indices = []
  mesh.indices.reserveCapacity(source.indices.count * 4)
  for t in stride(from: 0, to: source.indices.count, by: 3) {
    let (a, b, c) = (source.indices[t], source.indices[t + 1], source.indices[t + 2])
    let (ab, bc, ca) = (midpoint(a, b), midpoint(b, c), midpoint(c, a))
    mesh.indices += [a, ab, ca, b, bc, ab, c, ca, bc, ab, bc, ca]
  }
  return mesh
}

/// Smooths away folds and spikes. Vertices that share a place move together, so seams stay closed.
private func relax(_ source: Mesh, rounds: Int) -> Mesh {
  let (groups, groupCount) = weldGroups(source.positions)
  var points = [Vec3](repeating: .zero, count: groupCount)
  for i in source.positions.indices.reversed() { points[groups[i]] = source.positions[i] }
  for _ in 0..<rounds {
    var sums = [SIMD4<Float>](repeating: .zero, count: groupCount)
    for t in stride(from: 0, to: source.indices.count, by: 3) {
      let a = groups[Int(source.indices[t])]
      let b = groups[Int(source.indices[t + 1])]
      let c = groups[Int(source.indices[t + 2])]
      let (pa, pb, pc) = (SIMD4(points[a], 1), SIMD4(points[b], 1), SIMD4(points[c], 1))
      sums[a] += pb + pc
      sums[b] += pa + pc
      sums[c] += pa + pb
    }
    for i in points.indices where sums[i].w > 0 {
      let average = Vec3(sums[i].x, sums[i].y, sums[i].z) / sums[i].w
      points[i] = points[i] * 0.4 + average * 0.6
    }
  }
  var mesh = source
  for i in mesh.positions.indices { mesh.positions[i] = points[groups[i]] }
  return mesh
}

/// Area-weighted vertex normals that are smooth across seams and always point outward.
func weldedNormals(_ mesh: Mesh) -> [Vec3] {
  let (groups, groupCount) = weldGroups(mesh.positions)
  var sums = [Vec3](repeating: .zero, count: groupCount)
  var volume: Float = 0
  for t in stride(from: 0, to: mesh.indices.count, by: 3) {
    let (a, b, c) = (Int(mesh.indices[t]), Int(mesh.indices[t + 1]), Int(mesh.indices[t + 2]))
    let area = cross(
      mesh.positions[b] - mesh.positions[a], mesh.positions[c] - mesh.positions[a])
    volume += dot(mesh.positions[a], area)
    for vertex in [a, b, c] { sums[groups[vertex]] += area }
  }
  let sign: Float = volume < 0 ? -1 : 1
  // The tiny offset keeps a vertex without triangles from becoming NaN.
  return groups.map { normalize(sums[$0] * sign + Vec3(1e-14, 0, 0)) }
}

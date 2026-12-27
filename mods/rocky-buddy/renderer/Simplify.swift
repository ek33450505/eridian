import simd

/// Removes the vertices that matter least until a mesh fits its triangle budget. The scans carry far more
/// triangles than a small picture can show; this keeps them around cracks and stain borders.
///
/// Every step moves one vertex onto a neighbour, so the remaining vertices keep their exact place, normal,
/// texture coordinate and masks. Vertices on texture seams never move, so no gap can open there.
func simplify(_ mesh: Mesh, to budget: Int) -> Mesh {
  guard mesh.triangleCount > budget else { return mesh }
  var simplifier = Simplifier(mesh)
  simplifier.run(until: budget)
  return simplifier.result()
}

private struct Simplifier {
  /// A mask change of 1 counts as much as moving the surface this far.
  private static let maskWeight = 0.008
  /// Prefers short edges where the surface is flat, which avoids long thin triangles.
  private static let lengthWeight = 0.02

  private struct Collapse {
    var cost: Double
    var vertex: Int
    var target: Int
    var version: Int
  }

  /// The sum of squared distances to a set of planes, weighted by area.
  private struct Quadric {
    var matrix = simd_double4x4()
    var area = 0.0

    static func += (a: inout Quadric, b: Quadric) {
      a.matrix += b.matrix
      a.area += b.area
    }

    func error(at p: SIMD3<Double>) -> Double {
      let q = SIMD4(p, 1)
      return max(0, dot(q, matrix * q))
    }
  }

  private let mesh: Mesh
  private let points: [SIMD3<Double>]
  private var triangles: [SIMD3<Int>]
  private var isAlive: [Bool]
  private var aliveCount: Int
  /// The triangles around every vertex. May hold dead ones, which are skipped.
  private var fans: [[Int]]
  private var quadrics: [Quadric]
  private var isLocked: [Bool]
  private var versions: [Int]
  private var heap: [Collapse] = []

  init(_ mesh: Mesh) {
    self.mesh = mesh
    points = mesh.positions.map { SIMD3<Double>($0) }
    triangles = stride(from: 0, to: mesh.indices.count, by: 3).map {
      SIMD3(Int(mesh.indices[$0]), Int(mesh.indices[$0 + 1]), Int(mesh.indices[$0 + 2]))
    }
    isAlive = Array(repeating: true, count: triangles.count)
    aliveCount = triangles.count
    fans = Array(repeating: [], count: points.count)
    quadrics = Array(repeating: Quadric(), count: points.count)
    isLocked = Array(repeating: false, count: points.count)
    versions = Array(repeating: 0, count: points.count)

    var edgeUse: [UInt64: Int] = [:]
    edgeUse.reserveCapacity(mesh.indices.count)
    for (t, triangle) in triangles.enumerated() {
      let normal = cross(
        points[triangle.y] - points[triangle.x], points[triangle.z] - points[triangle.x])
      let doubleArea = length(normal)
      var quadric = Quadric()
      if doubleArea > 0 {
        let unit = normal / doubleArea
        let plane = SIMD4(unit, -dot(unit, points[triangle.x]))
        quadric.area = doubleArea / 2
        quadric.matrix = simd_double4x4(columns: (
          plane * plane.x, plane * plane.y, plane * plane.z, plane * plane.w)) * quadric.area
      }
      for corner in 0..<3 {
        let (a, b) = (triangle[corner], triangle[(corner + 1) % 3])
        fans[a].append(t)
        quadrics[a] += quadric
        edgeUse[UInt64(min(a, b)) << 32 | UInt64(max(a, b)), default: 0] += 1
      }
    }
    // An edge without exactly two triangles lies on a texture seam or a border.
    for (edge, use) in edgeUse where use != 2 {
      isLocked[Int(edge >> 32)] = true
      isLocked[Int(edge & 0xffff_ffff)] = true
    }
    for vertex in points.indices { queueBestCollapse(of: vertex) }
  }

  mutating func run(until budget: Int) {
    while aliveCount > budget, let next = popCheapest() {
      guard next.version == versions[next.vertex] else { continue }
      collapse(next.vertex, onto: next.target)
    }
  }

  func result() -> Mesh {
    var newIndex = [UInt32?](repeating: nil, count: points.count)
    var out = Mesh(positions: [], normals: [], uvs: [], indices: [])
    out.indices.reserveCapacity(aliveCount * 3)
    for (t, triangle) in triangles.enumerated() where isAlive[t] {
      for corner in 0..<3 {
        let old = triangle[corner]
        if newIndex[old] == nil {
          newIndex[old] = UInt32(out.positions.count)
          out.positions.append(mesh.positions[old])
          out.normals.append(mesh.normals[old])
          out.uvs.append(mesh.uvs[old])
          out.masks.append(mesh.masks[old])
        }
        out.indices.append(newIndex[old]!)
      }
    }
    return out
  }

  private func neighbours(of vertex: Int) -> [Int] {
    var found: [Int] = []
    for t in fans[vertex] where isAlive[t] {
      for corner in 0..<3 {
        let other = triangles[t][corner]
        if other != vertex && !found.contains(other) { found.append(other) }
      }
    }
    return found
  }

  private mutating func queueBestCollapse(of vertex: Int) {
    versions[vertex] += 1
    guard !isLocked[vertex] else { return }
    let ring = neighbours(of: vertex)
    var best: Collapse?
    for target in ring {
      let cost = cost(of: vertex, onto: target)
      if cost < best?.cost ?? .infinity && isSafe(vertex, onto: target, ring: ring) {
        best = Collapse(cost: cost, vertex: vertex, target: target, version: versions[vertex])
      }
    }
    if let best { push(best) }
  }

  private func cost(of vertex: Int, onto target: Int) -> Double {
    let shape = quadrics[vertex].error(at: points[target]) + quadrics[target].error(at: points[target])
    let maskChange = length(SIMD4<Double>(mesh.masks[vertex] - mesh.masks[target])) * Self.maskWeight
    let stretch = distance(points[vertex], points[target]) * Self.lengthWeight
    return shape + quadrics[vertex].area * (maskChange * maskChange + stretch * stretch)
  }

  private func isSafe(_ vertex: Int, onto target: Int, ring: [Int]) -> Bool {
    // Exactly two shared neighbours, or the surface would pinch.
    let targetRing = neighbours(of: target)
    guard ring.count(where: { targetRing.contains($0) }) == 2 else { return false }
    for t in fans[vertex] where isAlive[t] {
      var triangle = triangles[t]
      if triangle.x == target || triangle.y == target || triangle.z == target { continue }
      let before = areaVector(triangle)
      for corner in 0..<3 where triangle[corner] == vertex { triangle[corner] = target }
      let after = areaVector(triangle)
      if dot(before, after) <= 0.3 * length(before) * length(after) { return false }
    }
    return true
  }

  private func areaVector(_ t: SIMD3<Int>) -> SIMD3<Double> {
    cross(points[t.y] - points[t.x], points[t.z] - points[t.x])
  }

  private mutating func collapse(_ vertex: Int, onto target: Int) {
    for t in fans[vertex] where isAlive[t] {
      let triangle = triangles[t]
      if triangle.x == target || triangle.y == target || triangle.z == target {
        isAlive[t] = false
        aliveCount -= 1
      } else {
        for corner in 0..<3 where triangle[corner] == vertex { triangles[t][corner] = target }
        fans[target].append(t)
      }
    }
    fans[vertex] = []
    versions[vertex] += 1
    quadrics[target] += quadrics[vertex]
    fans[target].removeAll { !isAlive[$0] }
    queueBestCollapse(of: target)
    for neighbour in neighbours(of: target) { queueBestCollapse(of: neighbour) }
  }

  // MARK: - A binary heap, cheapest first

  private mutating func push(_ item: Collapse) {
    heap.append(item)
    var child = heap.count - 1
    while child > 0 {
      let parent = (child - 1) / 2
      guard heap[child].cost < heap[parent].cost else { break }
      heap.swapAt(child, parent)
      child = parent
    }
  }

  private mutating func popCheapest() -> Collapse? {
    guard let first = heap.first, let last = heap.popLast() else { return nil }
    guard !heap.isEmpty else { return first }
    heap[0] = last
    var parent = 0
    while true {
      var smallest = parent
      for child in [2 * parent + 1, 2 * parent + 2]
      where child < heap.count && heap[child].cost < heap[smallest].cost { smallest = child }
      guard smallest != parent else { return first }
      heap.swapAt(parent, smallest)
      parent = smallest
    }
  }
}

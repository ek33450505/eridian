import simd

/// Where the picture is taken from. `Tracer` draws from here, and the rig keeps what would look odd out of sight.
enum Camera {
  static let distance: Float = 8
  static let fieldOfView: Float = 0.405
  private static let (yaw, pitch): (Float, Float) = (0.14, 0.22)
  static let forward = -Vec3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
  static let right = Vec3(cos(yaw), 0, -sin(yaw))
  static let up = cross(right, forward)
  static let eye = Vec3(0, 0.98, 0) - forward * distance

  /// The lens is focused on the front of his body. When he holds the work stone closer to the camera than that, the
  /// focus comes along, but not all the way, so his body stays sharp too.
  static func focus(on stone: Vec3) -> Float {
    clamp(dot(stone - Camera.eye, Camera.forward) + 0.30, Camera.distance - 1.75, Camera.distance - 0.75)
  }
}

/// The space the shell takes up in the world.
struct ShellSpace {
  /// Its flat sides: directions away from it, and how far off the centre they are.
  private static let sides: [(normal: Vec3, distance: Float)] = shellSides.map {
    (normalize($0), 1 / length($0))
  }
  var position: Vec3
  var rotation: float3x3

  /// How far a slice through a stone would have to move to be outside: negative when it is. `across` are the
  /// slice's two half axes; a point has none.
  func depth(of point: Vec3, across: (Vec3, Vec3) = (.zero, .zero)) -> Float {
    let toLocal = rotation.transpose
    let (p, a, b) = (toLocal * (point - position), toLocal * across.0, toLocal * across.1)
    var depth = Float.infinity
    for side in Self.sides {
      let reach = length(SIMD2(dot(a, side.normal), dot(b, side.normal)))
      depth = min(depth, side.distance - dot(p, side.normal) + reach)
    }
    return depth
  }

  /// Whether the camera sees a point past the shell.
  private func shows(_ point: Vec3) -> Bool {
    let toLocal = rotation.transpose
    let (start, way) = (toLocal * (Camera.eye - position), toLocal * (point - Camera.eye))
    var (enter, leave) = (Float(0), Float(1))
    for side in Self.sides {
      let (gap, closing) = (dot(start, side.normal) - side.distance, dot(way, side.normal))
      // Outside of this side until, or from, where the line crosses it.
      if closing < 0 { enter = max(enter, -gap / closing) } else { leave = min(leave, -gap / closing) }
    }
    return enter > leave
  }

  /// How far a point behind the shell sticks out above its outline, as the camera sees it. 0 when the shell hides
  /// it, and when it is beside or below the shell.
  func rise(of point: Vec3) -> Float {
    var (seen, hidden): (Float, Float) = (0, 0)
    while shows(point - Camera.up * hidden) {
      seen = hidden
      hidden += 0.05
      if hidden > 0.8 { return 0 }
    }
    guard hidden > 0 else { return 0 }
    for _ in 0..<6 {
      let middle = (seen + hidden) / 2
      if shows(point - Camera.up * middle) { seen = middle } else { hidden = middle }
    }
    return hidden
  }
}

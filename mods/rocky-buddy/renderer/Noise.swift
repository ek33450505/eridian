import simd

typealias Vec3 = SIMD3<Float>

/// A repeatable random number in 0..<1 for a lattice point. The rig and the sculpting both build on it,
/// so changing it changes how Rocky moves and what he looks like.
func latticeHash(_ x: Int32, _ y: Int32, _ z: Int32, seed: UInt32) -> Float {
  var h =
    UInt32(bitPattern: x) &* 0x8da6_b343
    ^ UInt32(bitPattern: y) &* 0xd816_3841
    ^ UInt32(bitPattern: z) &* 0xcb1a_b31f
    ^ seed &* 0x9e37_79b9
  h ^= h >> 15
  h = h &* 0x2c1b_3c6d
  h ^= h >> 12
  h = h &* 0x297a_2d39
  h ^= h >> 15
  return Float(h >> 8) / 16_777_216
}

/// Smooth noise in -1...1. `fade` eases between lattice points; the rig and the sculpting use different curves.
private func gridNoise(_ p: Vec3, seed: UInt32, fade: (Vec3) -> Vec3) -> Float {
  let base = p.rounded(.down)
  let cell = SIMD3<Int32>(base)
  let t = fade(p - base)
  func corner(_ dx: Int32, _ dy: Int32, _ dz: Int32) -> Float {
    latticeHash(cell.x &+ dx, cell.y &+ dy, cell.z &+ dz, seed: seed)
  }
  let nearLow = mix(corner(0, 0, 0), corner(1, 0, 0), t.x)
  let nearHigh = mix(corner(0, 1, 0), corner(1, 1, 0), t.x)
  let farLow = mix(corner(0, 0, 1), corner(1, 0, 1), t.x)
  let farHigh = mix(corner(0, 1, 1), corner(1, 1, 1), t.x)
  return mix(mix(nearLow, nearHigh, t.y), mix(farLow, farHigh, t.y), t.z) * 2 - 1
}

/// Noise for motion: the quintic curve has no jumps in acceleration.
func motionNoise(_ p: Vec3, seed: UInt32) -> Float {
  gridNoise(p, seed: seed) { t in t * t * t * (t * (t * 6 - 15) + 10) }
}

/// Noise for surfaces: the cheaper cubic curve is enough there.
func surfaceNoise(_ p: Vec3, seed: UInt32) -> Float {
  gridNoise(p, seed: seed) { t in t * t * (3 - 2 * t) }
}

func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

func clamp(_ x: Float, _ low: Float, _ high: Float) -> Float { min(max(x, low), high) }

func smoothstep(_ low: Float, _ high: Float, _ x: Float) -> Float {
  let t = clamp((x - low) / (high - low), 0, 1)
  return t * t * (3 - 2 * t)
}

/// Where the limbs sit around the body, in degrees from the x axis: the hand on the right of the picture, the other
/// hand, then the three that only carry him. Uneven, so that none hides behind another when he faces the camera.
private let limbDegrees: [Float] = [42, 124, 186, 270, 351]

/// The angle of a limb around the body, in radians.
func limbAngle(_ limb: Int) -> Float { limbDegrees[limb] * .pi / 180 }

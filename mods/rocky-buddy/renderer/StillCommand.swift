import Foundation
import UniformTypeIdentifiers
import simd

struct StillOptions {
  struct Shot {
    var mood: Mood
    var seconds: Float
  }

  var assets: String
  var shader: String
  var output: String
  var width: Int
  var height: Int
  var samples: Int
  var shots: [Shot]
  /// Red, green and blue, 0...255.
  var background: [Float]
  /// How far the work stone is carved, see `MeshSlot.workStone(stage:)`, if it is not as far as the script gets it.
  var stage: Int?
  /// Shows the work stone above him, with the star's front toward the camera. For looking at it only.
  var isHeld: Bool

  /// Reads a script such as `idle:0.5;working edit:0.45`: a mood, and how long he has been in it.
  static func parseScript(_ text: String) throws -> [Shot] {
    let shots = try text.split(separator: ";").map { entry in
      let fields = entry.split(separator: ":")
      guard fields.count == 2, let mood = Mood(name: String(fields[0])),
        let seconds = Float(fields[1]), (0...600).contains(seconds)
      else { throw RendererError("--script does not understand \(entry)") }
      return Shot(mood: mood, seconds: seconds)
    }
    guard (1...16).contains(shots.count) else { throw RendererError("--script needs 1 to 16 shots") }
    return shots
  }

  fileprivate func placeWorkStone(in parts: [Part]) -> [Part] {
    guard let stage else { return parts }
    var parts = parts
    parts[Rig.workStonePart].mesh = MeshSlot.workStone(stage: stage)
    if isHeld {
      let position = Vec3(0.1, 2.24, 1.1)
      let toCamera = normalize(Camera.eye - position)
      let right = normalize(cross(Vec3(0, 1, 0), toCamera))
      parts[Rig.workStonePart].position = position
      parts[Rig.workStonePart].rotation =
        float3x3(right, cross(toCamera, right), toCamera) * StarPose.axes.transpose
    }
    return parts
  }
}

/// Draws one picture for every shot, side by side, on a plain background.
func still(_ options: StillOptions) throws {
  let tracer = try Tracer(
    asset: Asset(contentsOf: options.assets), shaderPath: options.shader, width: options.width,
    height: options.height, samples: options.samples)
  let (width, height) = (options.width, options.height)
  let rowWidth = width * options.shots.count
  var row = Pixels(
    width: rowWidth, height: height, channels: 4,
    bytes: Array(repeating: 255, count: rowWidth * height * 4))
  var gpuSeconds = 0.0

  for (i, shot) in options.shots.enumerated() {
    var rig = Rig()
    rig.advance(steps: Int(3 * Rig.stepsPerSecond))  // settles into the idle stance first
    rig.setMood(shot.mood)
    rig.advance(steps: Int((shot.seconds * Rig.stepsPerSecond).rounded()))
    let picture = try tracer.render(options.placeWorkStone(in: rig.parts()), frame: i)
    gpuSeconds += tracer.gpuSeconds
    for y in 0..<height {
      for x in 0..<width {
        let from = (y * width + x) * 4
        let to = (y * rowWidth + i * width + x) * 4
        let alpha = Float(picture[from + 3]) / 255
        for c in 0..<3 {
          row.bytes[to + c] = UInt8(
            Float(picture[from + c]) * alpha + options.background[c] * (1 - alpha))
        }
      }
    }
  }
  try row.encoded(as: UTType.png.identifier as CFString).write(
    to: URL(fileURLWithPath: options.output))
  let milliseconds = gpuSeconds * 1000 / Double(options.shots.count)
  print("\(options.output): \(String(format: "%.1f", milliseconds)) ms of GPU for every picture")
}

import Foundation

/// rocky-renderer: draws Rocky. See `usage` for the commands.

struct RendererError: Error {
  var message: String
  var exitCode: Int32

  init(_ message: String, exitCode: Int32 = 1) {
    self.message = message
    self.exitCode = exitCode
  }

  static let outOfMemory = RendererError("the GPU is out of memory")
}

private let usage = """
  usage: rocky-renderer run --assets <rocky.bin> --shader <trace.metal> --out <dir>
                            [--width 384] [--height 340] [--fps 30]
         rocky-renderer still --assets <rocky.bin> --shader <trace.metal> --out <file.png>
                            [--width 384] [--height 340] [--samples 64] [--script "idle:0.5"] [--bg 262626]
                            [--stone 0 | --held 0]
         rocky-renderer bake --scans <dir> --out <rocky.bin>
         rocky-renderer rig [--smooth]
  """

/// The `--name value` pairs after the command.
private struct Options {
  private var values: [String: String] = [:]

  init(_ arguments: ArraySlice<String>, allowed: Set<String>) throws {
    var rest = arguments
    while let name = rest.popFirst() {
      guard name.hasPrefix("--"), allowed.contains(String(name.dropFirst(2))) else {
        throw RendererError("unknown option \(name)")
      }
      guard let value = rest.popFirst() else { throw RendererError("\(name) needs a value") }
      values[String(name.dropFirst(2))] = value
    }
  }

  func text(_ name: String) throws -> String {
    guard let value = values[name], !value.isEmpty else { throw RendererError("--\(name) is missing") }
    return value
  }

  func text(_ name: String, default fallback: String) -> String { values[name] ?? fallback }

  func number(_ name: String, in range: ClosedRange<Int>, default fallback: Int) throws -> Int {
    guard let value = values[name] else { return fallback }
    guard let number = Int(value), range.contains(number) else {
      throw RendererError("--\(name) must be \(range.lowerBound) to \(range.upperBound)")
    }
    return number
  }
}

private func runCommandLine(_ arguments: [String]) throws {
  let rest = arguments.dropFirst(2)
  switch arguments.count > 1 ? arguments[1] : "" {
  case "run":
    let options = try Options(rest, allowed: ["assets", "shader", "out", "width", "height", "fps"])
    try run(
      RunOptions(
        assets: options.text("assets"), shader: options.text("shader"), output: options.text("out"),
        width: options.number("width", in: RunOptions.sizeRange, default: 384),
        height: options.number("height", in: RunOptions.sizeRange, default: 340),
        fps: options.number("fps", in: RunOptions.fpsRange, default: 30)))
  case "still":
    let options = try Options(
      rest, allowed: ["assets", "shader", "out", "width", "height", "samples", "script", "bg", "stone", "held"])
    let background = options.text("bg", default: "262626")
    guard background.count == 6, let color = UInt32(background, radix: 16) else {
      throw RendererError("--bg must be six hex digits")
    }
    let stages = 0...MeshSlot.lastStage
    let held = try options.number("held", in: stages, default: -1)
    let stage = try options.number("stone", in: stages, default: -1)
    guard held < 0 || stage < 0 else { throw RendererError("--stone and --held exclude each other") }
    try still(
      StillOptions(
        assets: options.text("assets"), shader: options.text("shader"), output: options.text("out"),
        width: options.number("width", in: 64...2048, default: 384),
        height: options.number("height", in: 64...2048, default: 340),
        samples: options.number("samples", in: 1...1024, default: 64),
        shots: StillOptions.parseScript(options.text("script", default: "idle:0.5")),
        background: [16, 8, 0].map { Float((color >> $0) & 255) },
        stage: held < 0 && stage < 0 ? nil : max(held, stage), isHeld: held >= 0))
  case "bake":
    let options = try Options(rest, allowed: ["scans", "out"])
    try bake(scansFolder: options.text("scans"), output: options.text("out"))
  case "rig" where rest.isEmpty:
    printReferenceMotion()
  case "rig" where Array(rest) == ["--smooth"]:
    printLargestSteps()
  default:
    throw RendererError(usage, exitCode: 64)
  }
}

do {
  try runCommandLine(CommandLine.arguments)
} catch {
  let known = error as? RendererError
  var message = known?.message ?? error.localizedDescription
  // One line, so whoever started this can show it as it is. Only the usage text may be longer.
  if known?.exitCode != 64 {
    message = "rocky-renderer: " + message.split(whereSeparator: \.isNewline).joined(separator: " ")
  }
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(known?.exitCode ?? 1)
}

import Foundation

/// The helper the plugin starts: draws Rocky in real time, writes every frame into a small ring of files and
/// takes commands on standard input.

struct RunOptions {
  static let sizeRange = 64...1024
  static let fpsRange = 1...60
  /// More would keep the GPU too busy for a decoration.
  static let maxPixels = 640 * 640

  var assets: String
  var shader: String
  var output: String
  var width: Int
  var height: Int
  var fps: Int

  /// The size to draw for a requested one: the same shape, with at most `maxPixels`.
  static func drawnSize(width: Int, height: Int) -> (width: Int, height: Int) {
    guard width * height > maxPixels else { return (width, height) }
    let scale = (Double(maxPixels) / Double(width * height)).squareRoot()
    return (Int(Double(width) * scale), Int(Double(height) * scale))
  }
}

/// Set by the signal handler, read by the loop.
private var stopRequested: sig_atomic_t = 0

func run(_ options: RunOptions) throws {
  let parent = getppid()
  for number in [SIGTERM, SIGINT, SIGHUP] { signal(number) { _ in stopRequested = 1 } }
  signal(SIGPIPE, SIG_IGN)  // a closed pipe shows up as a failed write instead

  // Nothing here waits for a reader. Others may share standard output, so it gets its old mode back.
  let outputMode = fcntl(STDOUT_FILENO, F_GETFL)
  _ = fcntl(STDOUT_FILENO, F_SETFL, outputMode | O_NONBLOCK)
  defer { _ = fcntl(STDOUT_FILENO, F_SETFL, outputMode) }

  let frames = try FrameFolder(options.output)
  defer { frames.removeFrames() }
  let size = RunOptions.drawnSize(width: options.width, height: options.height)
  let tracer = try Tracer(
    asset: Asset(contentsOf: options.assets), shaderPath: options.shader, width: size.width,
    height: size.height, samples: SampleGovernor().samples)
  var loop = try FrameLoop(tracer: tracer, frames: frames, fps: options.fps, parent: parent)
  try loop.run()
}

private struct FrameLoop {
  /// The longest the loop sleeps, so it soon notices that its parent is gone.
  private static let maxSleep = 0.5
  /// The animation moves at most this far in one frame, or two frames' time if that is longer. After sleep
  /// or a stall he carries on where he was.
  private static let maxStep = 0.1
  /// The most input to read before drawing again.
  private static let maxInput = 64 * 1024

  private enum Outcome { case goOn, stop }

  let tracer: Tracer
  let frames: FrameFolder
  let parent: pid_t
  private var rig = Rig(chipSeed: .random(in: 0...UInt32.max))
  private var commands: CommandReader
  private var governor = SampleGovernor()
  /// The last size asked for. It is applied with the next frame, so a flood of sizes costs nothing.
  private var newSize: (width: Int, height: Int)?
  private var period: Double
  private var isPaused = false
  private var frameNumber = 0
  private var lastFrame = now()
  private var nextFrame = now()
  /// Time that did not fill a whole step of the rig yet.
  private var leftover = 0.0

  init(tracer: Tracer, frames: FrameFolder, fps: Int, parent: pid_t) throws {
    self.tracer = tracer
    self.frames = frames
    self.parent = parent
    period = 1 / Double(fps)
    commands = try CommandReader()
  }

  mutating func run() throws {
    guard writeLine("ready") == .sent else { return }
    lastFrame = Self.now()
    nextFrame = lastFrame
    while stopRequested == 0 && getppid() == parent {
      let wait = nextFrame - Self.now()
      let isDue = !isPaused && wait <= 0
      // Asking for room in standard output only when a frame is due keeps the loop from spinning, and a
      // reader that falls behind gets fewer frames instead of blocking us. macOS tells that the reader left
      // only when asked for something, hence POLLHUP.
      var files = [
        pollfd(fd: commands.file, events: Int16(POLLIN), revents: 0),
        pollfd(fd: STDOUT_FILENO, events: Int16(isDue ? POLLOUT : POLLHUP), revents: 0),
      ]
      let sleep = isDue || isPaused ? Self.maxSleep : min(Self.maxSleep, wait)
      let ready = poll(&files, nfds_t(files.count), Int32((sleep * 1000).rounded(.up)))
      if ready < 0 { continue }  // interrupted by a signal; the loop's condition looks at it

      if files[0].revents != 0, try readCommands() == .stop { return }
      let output = Int32(files[1].revents)
      if output & POLLNVAL != 0 { throw RendererError("standard output must be a pipe or a file") }
      if output & (POLLERR | POLLHUP) != 0 { return }
      if isDue && !isPaused && output & POLLOUT != 0 {
        guard try drawFrame() == .goOn else { return }
      }
    }
  }

  /// Uptime: it stands still while the Mac sleeps.
  private static func now() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1e9
  }

  private mutating func drawFrame() throws -> Outcome {
    let start = Self.now()
    leftover += min(start - lastFrame, max(Self.maxStep, 2 * period))
    lastFrame = start
    let steps = Int(leftover * Double(Rig.stepsPerSecond))
    leftover -= Double(steps) / Double(Rig.stepsPerSecond)
    rig.advance(steps: steps)

    if let size = newSize {
      try tracer.resize(width: size.width, height: size.height)
      governor.restart()
      newSize = nil
    }
    tracer.samples = governor.samples
    let picture = try tracer.render(rig.parts(), frame: frameNumber)
    governor.record(gpuSeconds: tracer.gpuSeconds)
    let slot = frameNumber % FrameFolder.slotCount
    try frames.write(picture, slot: slot)
    let line = "frame \(slot) \(frameNumber) \(tracer.width) \(tracer.height)"
    switch writeLine(line) {
    case .sent: frameNumber += 1
    case .noRoom: break  // the next frame takes this one's place
    case .closed: return .stop
    }

    // Keeps the rhythm, unless a frame took too long; then it starts a new one instead of rushing.
    nextFrame = max(nextFrame + period, Self.now() - period)
    return .goOn
  }

  private mutating func readCommands() throws -> Outcome {
    guard let lines = commands.read(atMost: Self.maxInput) else { return .stop }
    for line in lines {
      let words = line.split(separator: " ").map(String.init)
      switch (words.first, words.count) {
      case ("mood", 2...):
        if let mood = Mood(name: words.dropFirst().joined(separator: " ")) { rig.setMood(mood) }
      case ("fps", 2):
        guard let fps = Int(words[1]), RunOptions.fpsRange.contains(fps) else { continue }
        period = 1 / Double(fps)
        nextFrame = min(nextFrame, Self.now() + period)
      case ("size", 3):
        guard let width = Int(words[1]), let height = Int(words[2]),
          RunOptions.sizeRange.contains(width), RunOptions.sizeRange.contains(height)
        else { continue }
        let size = RunOptions.drawnSize(width: width, height: height)
        // He draws at that size already: nothing to do, and another one that was still waiting is off.
        newSize = size == (tracer.width, tracer.height) ? nil : size
      case ("budget", 2):
        guard let budget = Double(words[1]), SampleGovernor.budgetRange.contains(budget) else {
          continue
        }
        governor.budget = budget
      case ("stats", 1):
        let time = String(format: "%.2f", governor.frameTime)
        // Whoever does not read the answers does not get them.
        guard writeLine("stats \(governor.samples) \(time)") != .closed else { return .stop }
      case ("pause", 1):
        isPaused = true
      case ("resume", 1) where isPaused:
        isPaused = false
        governor.resume()
        lastFrame = Self.now()
        nextFrame = lastFrame
      case ("quit", 1):
        return .stop
      default:
        continue
      }
    }
    return .goOn
  }
}

private enum Delivery { case sent, noRoom, closed }

/// Writes straight to the file descriptor, so no line waits in a buffer. A pipe takes a short line whole or not
/// at all.
private func writeLine(_ line: String) -> Delivery {
  let bytes = Array((line + "\n").utf8)
  while true {
    let count = write(STDOUT_FILENO, bytes, bytes.count)
    if count == bytes.count { return .sent }
    if count >= 0 { return .closed }
    if errno == EAGAIN { return .noRoom }
    if errno != EINTR { return .closed }
  }
}

/// Cuts standard input into lines. A line that is too long is dropped whole.
private struct CommandReader {
  private static let maxLine = 64
  /// Has something to read when a command arrives or standard input closes.
  let file: Int32
  private var line: [UInt8] = []
  private var isTooLong = false

  /// Copies standard input into a pipe of our own, on a thread that may block. On macOS `poll` does not notice
  /// when the last writer of a named pipe goes away; `read` does.
  init() throws {
    var ends: [Int32] = [0, 0]
    guard pipe(&ends) == 0 else { throw RendererError("cannot open a pipe") }
    file = ends[0]
    let copy = ends[1]
    Thread.detachNewThread {
      var buffer = [UInt8](repeating: 0, count: 1024)
      while true {
        let count = Darwin.read(STDIN_FILENO, &buffer, buffer.count)
        if count < 0 && (errno == EAGAIN || errno == EINTR) {
          // Standard input does not wait either when it shares a socket with standard output. Reading again
          // now and then also finds the end that `poll` misses.
          var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
          _ = poll(&input, 1, 500)
          continue
        }
        guard count > 0, write(copy, buffer, count) == count else { break }
      }
      close(copy)
    }
  }

  /// All lines that are waiting, or nil when the input is closed. Call it only when there is something to read.
  mutating func read(atMost limit: Int) -> [String]? {
    var buffer = [UInt8](repeating: 0, count: 4096)
    var lines: [String] = []
    var total = 0
    var next = pollfd(fd: file, events: Int16(POLLIN), revents: 0)
    repeat {
      let count = Darwin.read(file, &buffer, buffer.count)
      if count < 0 && errno == EINTR { continue }
      guard count > 0 else { return nil }
      split(buffer[..<count], into: &lines)
      total += count
    } while total < limit && poll(&next, 1, 0) > 0
    return lines
  }

  private mutating func split(_ bytes: ArraySlice<UInt8>, into lines: inout [String]) {
    for byte in bytes {
      if byte == UInt8(ascii: "\n") {
        if !isTooLong { lines.append(String(decoding: line, as: UTF8.self)) }
        line.removeAll(keepingCapacity: true)
        isTooLong = false
      } else if line.count < Self.maxLine {
        line.append(byte)
      } else {
        isTooLong = true
      }
    }
  }
}

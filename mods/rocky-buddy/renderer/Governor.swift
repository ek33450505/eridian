/// Decides how many samples a pixel gets, in a few fixed steps: as many as the budget allows, and fewer while the
/// GPU is too slow or too busy for that. All times are counted in frames.
struct SampleGovernor {
  static let budgetRange = 2.0...30.0  // milliseconds
  private static let ladder = [12, 16, 20, 24, 32]
  /// A frame may take this many times the budget. With little to do the GPU slows its clock, so a frame can take
  /// longer although there is no more work, and fewer samples would not help.
  private static let tolerance = 1.5
  private static let averagedFrames = 10
  private static let framesUntilDown = 30
  private static let fineFramesLost = 10
  /// How long all must be well before a step up. Every step up that fails doubles it.
  private static let waits = 300...3600
  /// After a start or a pause the clock is still slow.
  private static let ignoredFrames = 10

  /// GPU milliseconds for a frame.
  var budget = 12.0 {
    didSet { if budget != oldValue { restart() } }
  }
  private var step = ladder.count - 1
  /// The newest frames, in milliseconds.
  private var times: [Double] = []
  private var framesToIgnore = ignoredFrames
  /// How many frames in a row were too slow.
  private var slowFrames = 0
  /// How many were not. A slow one takes some of them back, but a single hitch does not start the wait again.
  private var fineFrames = 0
  private var wait = waits.lowerBound
  /// One step up, and not yet fine for long enough to stay.
  private var isTrying = false

  var samples: Int { Self.ladder[step] }
  /// The average GPU milliseconds of the last frames.
  var frameTime: Double { times.isEmpty ? 0 : times.reduce(0, +) / Double(times.count) }

  private var topStep: Int {
    let most = budget >= 12 ? 32 : budget >= 8 ? 20 : 12
    return Self.ladder.lastIndex { $0 <= most }!
  }

  mutating func record(gpuSeconds: Double) {
    guard framesToIgnore == 0 else {
      framesToIgnore -= 1
      return
    }
    times.append(gpuSeconds * 1000)
    if times.count > Self.averagedFrames { times.removeFirst() }
    let isSlow = frameTime > budget * Self.tolerance
    slowFrames = isSlow ? slowFrames + 1 : 0
    fineFrames = isSlow ? max(0, fineFrames - Self.fineFramesLost) : fineFrames + 1

    if isTrying && fineFrames >= Self.waits.lowerBound {
      isTrying = false
      wait = Self.waits.lowerBound
    }
    if slowFrames >= Self.framesUntilDown && step > 0 {
      if isTrying { wait = min(wait * 2, Self.waits.upperBound) }
      isTrying = false
      move(to: step - 1)
    } else if fineFrames >= wait && step < topStep {
      isTrying = true
      move(to: step + 1)
    }
  }

  /// The picture has another size.
  mutating func restart() {
    wait = Self.waits.lowerBound
    isTrying = false
    move(to: topStep)
  }

  mutating func resume() {
    framesToIgnore = Self.ignoredFrames
  }

  private mutating func move(to newStep: Int) {
    step = newStep
    times = []
    slowFrames = 0
    fineFrames = 0
  }
}

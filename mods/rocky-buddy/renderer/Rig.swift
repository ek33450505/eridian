import Foundation
import simd

/// Rocky's body in motion: five equal limbs, any of them a foot or a hand. Springs carry the body over planted
/// feet; a limb that leaves the ground makes a planned trip, slow to start and slow to stop, as heavy stone does.
/// It only decides where every stone is; `Tracer` draws them.

enum Mood: String, CaseIterable {
  case idle, thinking, working, worry, happy, waiting
}

/// Which sculpted mesh a part uses. `Sculpt` makes the meshes in this order.
enum MeshSlot {
  static let shell = 0
  static let upperLimb = 1  // one per limb
  static let lowerLimb = 6  // one per limb
  static let knuckle = 11  // three, shared by the limbs
  static let nearFinger = 14  // one per finger
  static let farFinger = 17  // one per finger
  static let workStone = 20
  static let hammerStone = 21
  static let carvedStone = 22  // five, the work stone's later stages
  static let count = 27

  /// The last stage of the work stone: a star. Stage 0 is the stone he starts with.
  static let lastStage = count - carvedStone

  static func workStone(stage: Int) -> Int { stage == 0 ? workStone : carvedStone + stage - 1 }
}

/// One stone, placed in the world.
struct Part {
  var mesh: Int
  /// The limb it belongs to; -1 for the shell, 9 for the two loose stones and 10 for the chips.
  var limb: Int
  var rotation: float3x3
  var position: Vec3
}

struct Rig {
  static let limbCount = 5
  /// The leg behind his body.
  static let rearLimb = 3
  static let fingerCount = 3
  /// The shell, nine stones for every limb, the two loose stones and the chips. It never changes.
  static let partCount = workStonePart + 1 + chipCount
  /// Where the two loose stones are in `parts()`.
  static let hammerPart = 1 + limbCount * (3 + 2 * fingerCount)
  static let workStonePart = hammerPart + 1
  /// How many chips fly off when a blow changes the work stone's shape.
  private static let chipCount = 4
  static let stepsPerSecond: Float = 120

  private static let stepLength: Float = 1 / stepsPerSecond
  private static let upperLength: Float = 0.66
  private static let lowerLength: Float = 1.00
  private static let wristHeight: Float = 0.30
  /// A hand that comes down hard gives a little, but no trip goes deeper than this.
  private static let lowestWrist: Float = 0.24
  private static let hipRadius: Float = 0.42
  private static let hipHeight: Float = 0.30
  private static let standHeight: Float = 1.30
  private static let stanceRadius: Float = 1.10
  private static let gravity: Float = 9.0
  /// How hard the legs push him off the ground.
  private static let pushStrength: Float = 10
  /// Where the hammer stone stands when nobody holds it, and where the hand is when it picks it up. The stone
  /// is long enough to stick out of the fist.
  private static let hammerRest = Vec3(0.52, 0.19, 1.30)
  private static let hammerReach: Float = 0.30
  private static let hammerGrip = hammerRest - normalize(hammerDirection) * hammerReach
  private static let hammerRestRotation = rotation(yaw: 0.4, pitch: 0, roll: 0)
  /// Where the middle of the work stone is, as long as he does not lift it.
  static let workPlace = Vec3(-0.05, 0.155, 1.26)
  private static let hammerDirection = Vec3(0, -1, 0.08)
  /// After how many hard blows the work stone gets to its next stage.
  private static let stageBlows = [3, 8, 15, 25, 38]
  /// From this stage on it has a front, which faces the camera unless he is just turning it, and he is proud of it.
  private static let firstShownStage = 2
  /// How far he turns the work stone in one go, in radians.
  private static let stoneTurn: Float = 0.6
  /// Where the left hand holds the work stone, seen from the stone, and which way it points there.
  private static let holdPlace = Vec3(-0.35, 0.245, -0.08)
  private static let holdDirection = Vec3(0.80, -0.70, 0.08)
  private static let holdCurl: Float = 0.42
  /// How much closer to the stone's middle that hand gets at every stage, because the stone gets narrower.
  private static let holdSlack: [Float] = [0, 0.040, 0.070, 0.077, 0.083, 0.085]
  /// How the stone turns in the lift, in the plane of the picture: hanging from the hand, and high up. Three
  /// fifths of a turn, so a star stands upright again.
  private static let (hangingRoll, liftedRoll): (Float, Float) = (-0.60, -1.2 * .pi)
  /// From how the stone is turned high up to how it stands on the ground.
  private static let rollBack = simd_quatf(angle: -liftedRoll, axis: StarPose.axes.columns.2)
  /// How he takes the stone to lift it, at every stage from the first carved one: so that the hand is below it
  /// when it is up, see `StarPose.grips`. On the ground that is three fifths of a turn back.
  private static let liftHolds: [(place: Vec3, direction: Vec3, side: Vec3)] = StarPose.grips.map {
    let back = rollBack
    let direction = back.act($0.direction)
    let twist = simd_quatf(angle: 1.05, axis: direction)
    let place = back.act($0.point - StarPose.center) + StarPose.center - direction * StarPose.gripReach
    return (place, direction, twist.act(back.act(StarPose.axes.columns.0)))
  }
  /// How he shows it, once it is up: each foot of the star stands on a fingertip, and the third finger is behind
  /// them. So nothing hides its outline or fills the notch between the feet.
  private static let showHold: (hand: float3x3, wrist: Vec3) = {
    let direction = normalize(Vec3(-0.02, 1, 0.20))
    let hand = simd_quatf(angle: 1.90, axis: direction) * simd_quatf(from: Vec3(0, 1, 0), to: direction)
    let axes = float3x3(rollBack) * StarPose.axes
    return (axes * float3x3(hand), StarPose.center + axes * Vec3(-0.05, -0.485, -0.08))
  }()
  /// Up there it stands square to the camera, but turned a little to the light from the left.
  private static let (showLean, showYaw): (Float, Float) = (0.05, -0.12)
  private static let showCurl: Float = 0.50
  /// How much more than that each finger is curled.
  private static let showFingers = Vec3(0.01, -0.26, 0.22)
  /// Where the middle of the star is when he shows it.
  private static let showPlace = Vec3(-0.90, 2.33, 0.85)
  /// Where the hand is with the stone behind his body, and which way it points there.
  private static let behindPlace = Vec3(-0.61, 0.85, -0.43)
  private static let behindDirection = normalize(Vec3(0.60, 0.38, -0.72))
  /// Where the hand of a thinking Rocky is, in the shell's own coordinates: at its lower front edge, like a hand on a
  /// chin, with the dark underside behind it.
  private static let chinPlace = Vec3(0.175, -0.308, 1.116)
  private static let chinStroke = Vec3(-0.08, 0.02, 0.02)
  private static let chinDirection = Vec3(-0.372, 0.647, -0.657)
  /// The curl of a hand that is open around the hammer stone, and of one that holds it.
  private static let openHand: Float = 0.12
  private static let closedHand: Float = 0.42
  /// How fast a hand or a knuckle, and how fast a knee, may turn around its own limb, in radians per second.
  /// The pose they belong in can jump, when a hand passes the level of its hip for example; the stones may not.
  private static let twistSpeed: Float = 4
  private static let kneeSpeed: Float = 6
  /// How long a limb's speed lives on when it has to turn back.
  private static let carryTime: Float = 0.35
  /// How fast whatever is left of a jump fades out, per second.
  private static let settleRate: Float = 10
  /// Time is a Float, and after some hours it gets too coarse for a 120 Hz step. See `rewindClock`.
  private static let clockLimit: Float = 3600

  /// What a limb is for. A new goal starts a new trip; within a goal the limb follows its place exactly.
  private enum Goal {
    case ground, tapping, shell, hammer, strike, look, workStone, clutch, sky, raised, carry, behind
  }

  /// Where a mood wants a limb instead of on the ground.
  private struct Reach {
    var goal: Goal
    var position: Vec3
    var direction: Vec3
    var curl: Float
    /// The curl on the way there. The fingers take their final shape when the hand arrives.
    var travelCurl: Float
  }

  /// One limb's way from where it is to its goal.
  private struct Trip {
    var from: Vec3
    /// The speed it starts with, and how long that takes to fade: a change of plan never stops a limb dead.
    var velocity: Vec3
    var carryTime: Vec3
    var duration: Float
    var elapsed: Float = 0
    /// How far the path bends up.
    var lift: Float
    /// The part of the trip in which it moves sideways. Before that it only rises, after it only comes down.
    var sideways: ClosedRange<Float>
    /// Above 1 for a fall: slow to start, late to brake.
    var fall: Float = 1
    /// How far it swings past its goal before it settles there.
    var overshoot: Float = 0
    /// How far the path bows out, mostly toward the viewer, so that the elbow passes the shell and not through it.
    var bow = Vec3.zero

    var progress: Float { min(1, elapsed / duration) }
    var isOver: Bool { elapsed >= duration * (overshoot > 0 ? 1.3 : 1) }

    /// Where the limb is by now, on its way to a goal that may move.
    func position(toward goal: Vec3) -> Vec3 {
      let progress = powf(progress, fall)
      let along = Rig.ease(
        clamp((progress - sideways.lowerBound) / (sideways.upperBound - sideways.lowerBound), 0, 1))
      let way = goal - from
      var place = from + way * Vec3(along, Rig.ease(progress), along)
      place.y += lift * Rig.bump(progress)
      place += bow * Rig.bump(progress)
      place += normalize(way + Vec3(0, 1e-4, 0)) * overshoot * Rig.bump((elapsed / duration - 0.7) / 0.6)
      // Starts with slope 1, and ends at zero with slope zero.
      let t = simd_min(Vec3(repeating: 1), elapsed / carryTime)
      let carried = t * (1 - t * t * (6 - t * (8 - 3 * t)))
      return place + velocity * carryTime * carried
    }
  }

  private enum LimbMode {
    case planted
    /// Still on the ground, while the body shifts its weight away: for how long already.
    case unloading(Float)
    case travelling(Trip)
    case holding
  }

  /// A direction across a limb that turns toward where the pose wants it, and speeds up and slows down for it.
  private struct Facing {
    var side = Vec3.zero
    var speed: Float = 0

    /// Carries the direction along as its axis moves, then turns it around the axis toward `wanted`.
    mutating func turn(toward wanted: Vec3, around axis: Vec3, maxSpeed: Float, _ dt: Float) {
      let goal = wanted - axis * dot(wanted, axis)
      guard side != .zero else {
        side = normalize(goal)
        return
      }
      let carried = normalize(side - axis * dot(side, axis))
      var angle: Float = 0
      if length(goal) > 1e-3 { angle = atan2(dot(cross(carried, goal), axis), dot(carried, goal)) }
      // Halfway around, both ways are as good. Goes on the way it already turns.
      if abs(angle) > 2.8 && angle * speed < 0 { angle = -angle }
      let wantedSpeed = clamp(angle * 10, -maxSpeed, maxSpeed)
      let maxChange = maxSpeed * 10 * dt
      speed += clamp(wantedSpeed - speed, -maxChange, maxChange)
      side = carried * cos(speed * dt) + cross(axis, carried) * sin(speed * dt)
    }
  }

  private struct Limb {
    var mode = LimbMode.planted
    var goal = Goal.ground
    var wrist: Vec3
    var velocity = Vec3.zero
    /// Where the pose wanted the wrist in the last step.
    var place = Vec3.zero
    var direction = Vec3(0, -1, 0)
    /// How the direction turns, as an axis times radians per second.
    var spin = Vec3.zero
    var curl = Spring(position: 1)
    var reach: Reach?
    /// What the mood adds to the curl of every finger.
    var wiggle = Vec3.zero
    /// Bridges the gap when a mood starts or stops a wiggle halfway. It fades to zero.
    var wiggleOffset = Vec3.zero
    /// Which way the knee points, and which way the knuckle and the hand face.
    var bend = Facing()
    var knuckleSide = Facing()
    var handSide = Facing()

    var isPlanted: Bool { if case .planted = mode { true } else { false } }

    /// At its goal, though it may still swing there a little.
    var hasArrived: Bool {
      switch mode {
      case .planted, .unloading: false
      case .travelling(let trip): trip.progress >= 1
      case .holding: true
      }
    }
  }

  /// A limb from the hip to the wrist.
  private struct Joints {
    var hip: Vec3
    var wrist: Vec3
    /// From the hip to the wrist.
    var aim: Vec3
    var reach: Float
    /// Away from the body.
    var outward: Vec3
  }

  private struct Spring {
    var position: Float = 0
    var velocity: Float = 0

    mutating func pull(to target: Float, frequency: Float, damping: Float, dt: Float) {
      let acceleration =
        frequency * frequency * (target - position) - 2 * damping * frequency * velocity
      velocity += acceleration * dt
      position += velocity * dt
    }
  }

  private struct Body {
    var x = Spring()
    var y = Spring()
    var z = Spring()
    var yaw = Spring()
    var pitch = Spring()
    var roll = Spring()
  }

  /// What the springs pull toward during one step.
  private struct Target {
    var x: Float = 0
    var y: Float = 0
    var z: Float = 0
    var yaw: Float = 0
    var pitch: Float = 0
    var roll: Float = 0
    var frequency: Float = 7
    var damping: Float = 0.85
    var stanceRadius = Rig.stanceRadius
  }

  private struct Random {
    var state: UInt32

    mutating func unit() -> Float {
      state ^= state << 13
      state ^= state >> 17
      state ^= state << 5
      return Float(state >> 8) / 16_777_216
    }

    mutating func between(_ range: ClosedRange<Float>) -> Float {
      range.lowerBound + (range.upperBound - range.lowerBound) * unit()
    }
  }

  /// The times and the height of one strike.
  private struct Blow {
    /// How high the hand goes: 1 is as far as it gets.
    var top: Float
    /// How long it goes up, hangs there and comes down.
    var raise: Float
    var hang: Float
    var fall: Float

    /// The first strike after he picks up the hammer is a short one.
    static let first = Blow(top: 0.66, raise: 0.33, hang: 0.03, fall: 0.24)

    /// A light tap on a stone that is finished. He takes aim for a while.
    static func tap(pace: Float) -> Blow {
      let top = mix(0.36, 0.46, pace)
      return Blow(top: top, raise: 0.45, hang: mix(0.35, 0.90, pace), fall: 0.30 * top.squareRoot())
    }

    /// A high swing takes its time, and even the shortest one is not hurried. `pace` is from 0 to 1.
    init(pace: Float) {
      top = mix(0.87, 1, pace)
      raise = 0.54 + 0.11 * pace
      hang = 0.03 + 0.10 * pace
      fall = 0.30 * top.squareRoot()
    }

    init(top: Float, raise: Float, hang: Float, fall: Float) {
      (self.top, self.raise, self.hang, self.fall) = (top, raise, hang, fall)
    }

    var contact: Float { raise + hang + fall }
    /// Hard enough to break something off.
    var isHard: Bool { top > 0.8 }
  }

  private(set) var mood = Mood.idle
  private var time: Float = 0
  private var moodTime: Float = 1
  /// Until the limbs have taken notice.
  private var isNewMood = false
  private var body = Body()
  private var limbs: [Limb]
  /// While a mood keeps him low, with his feet drawn in.
  private var isSinking = false
  private var random: Random
  /// For the small variations within a mood. They leave the course of the other moods alone.
  private var variation: Random

  // Idle: once in a while he taps the ground with one front hand, or shifts his weight.
  private enum Fidget: CaseIterable { case tapRight, tapLeft, leanRight, leanLeft }
  private static let fidgetPause: ClosedRange<Float> = 12...25
  private var nextFidget: Float = 0
  private var fidget = Fidget.tapRight
  private var fidgetStart: Float = -9

  // Worry: a small sign of life now and then, never the same one twice in a row. The first one is a shudder.
  private enum Sign: CaseIterable { case shudder, finger, breath }
  private static let signPause: ClosedRange<Float> = 2.8...4.5
  private var nextSign: Float = 0
  private var sign = Sign.breath
  private var signStart: Float = -9
  /// The fingers that the camera sees best, and the one that shifts.
  private static let restlessFingers: [(limb: Int, finger: Int)] = [(0, 0), (0, 2), (1, 0), (1, 1)]
  private var restlessFinger = Rig.restlessFingers[0]

  // Working: strikes, then a look at the stone.
  private enum Hammer {
    case onGround, held
    /// Back in its place, with the hand opening around it: for how long already.
    case lettingGo(Float)
  }
  private var hammer = Hammer.onGround
  private var hammerPosition = Rig.hammerRest
  private var hammerRotation = Rig.hammerRestRotation
  /// How the hammer lies in the hand, from the moment he takes it.
  private var gripRotation: float3x3?
  private var gripOffset = Vec3.zero
  /// 0 while the hammer follows the hand, 1 when it lies in its place again.
  private var hammerSeat: Float = 0
  private var beat: Float = 0
  private var strikesLeft = 3
  private var blow = Blow.first
  /// Where between the shortest and the longest pace the last blow was.
  private var pace: Float = 0
  /// How far the work stone is turned, in radians, and how far it was before he took hold of it this time.
  private var workTurn: Float = 0
  private var workTurnBase: Float = 0
  /// How far the holding hand is around the work stone from its usual place. Negative is toward his body.
  private var holdTurn: Float = 0
  /// How far he turns the stone in this look at it.
  private var lookTurn = Rig.stoneTurn
  private var isLooking = false
  /// Brings the stone's front back when such a look is interrupted.
  private var homeward = Spring()
  /// The next blow gives the stone a front, so it has to lie straight before that.
  private var mustTurnHome: Bool {
    blows == Rig.stageBlows[Rig.firstShownStage - 1] - 1 && abs(workTurn) > 0.01
  }
  private var impact: Float = 0

  // The work stone gets smaller blow by blow. He shows it once, and carves a new one after that.
  /// Hard blows since it was fresh.
  private var blows = 0
  private var stage: Int { Rig.stageBlows.lastIndex { $0 <= blows }.map { $0 + 1 } ?? 0 }
  /// He has shown it and set it down in peace: the next work needs a fresh one.
  private var isShown = false
  /// For how long he has held it high, and how long is enough. When work calls him down, that does not count.
  private var showTime: Float = 0
  private static let shownAfter: Float = 1
  /// What the left hand does with the work stone, other than holding it for the hammer.
  private enum Errand {
    case none
    /// The stone is on the ground: he turns its front back before he lets go of it.
    case turningBack
    /// He takes hold of it to lift it, or to bring it away.
    case takingUp, takingAway
    /// It is in his hand: on the way up and there, behind him, and on the way to its place.
    case lifting, hiding
    case settingDown
    /// It stands, and the hand opens around it: for how long already.
    case lettingGo(Float)
  }
  private var errand = Errand.none
  /// How a hand holds the stone, seen from the stone: how the hand is turned, and where the wrist is.
  private struct Hold {
    var hand: float3x3
    var wrist: Vec3
  }
  /// The work stone's place and turn when it is in the hand, and how he took it.
  private var stonePosition = Rig.workPlace
  private var stoneRotation = matrix_identity_float3x3
  private var stoneGrip: Hold?
  /// 0 while the stone follows the hand, 1 when it stands in its place again.
  private var stoneSeat: Float = 0
  /// How far the stone is turned in the picture's plane, and how far the hand is on its way behind his body.
  private var stoneRoll = Spring()
  private var hiding = Spring()
  private var slack = Spring()
  /// From 0, how he holds the stone for the hammer, to 1, how he holds it to lift it.
  private var regrip = Spring()
  /// When the last chips flew, and at which stage.
  private var chipStart: Float = -99
  private var chipStage = 0

  // Happy: one hop.
  private enum Hop {
    /// For how long already.
    case crouching(Float)
    case pushing
    /// With the speed upward.
    case airborne(Float)
    case over
  }
  private var hop = Hop.over
  /// Since he threw his hands up.
  private var cheerTime: Float = 0

  // Waiting: a small beckoning move, then a long pause.
  private static let beckonPause: Float = 5.6
  /// Since the raised hand arrived, or since it began to beckon again.
  private var beckonTime: Float = 0

  init(seed: UInt32 = 7) {
    random = Random(state: seed | 1)
    variation = Random(state: seed &* 0x9E37_79B9 | 1)
    body.y.position = Rig.standHeight
    nextFidget = random.between(Rig.fidgetPause)
    limbs = (0..<Rig.limbCount).map { Limb(wrist: Rig.home($0, radius: Rig.stanceRadius)) }
    orientLimbs(dt: Rig.stepLength)
  }

  mutating func setMood(_ newMood: Mood) {
    guard newMood != mood else { return }
    mood = newMood
    moodTime = 0
    isNewMood = true
    beat = 0
    strikesLeft = mustTurnHome ? 0 : 3
    // He may have been turning the stone.
    if stage < Rig.firstShownStage {
      workTurnBase = workTurn
      holdTurn = 0
      homeward = Spring()
    }
    nextFidget = time + random.between(Rig.fidgetPause)
    nextSign = time + random.between(1.2...2)
    signStart = -9
    cheerTime = 0
    beckonTime = 0
    // Good news can be back before he has moved: he cannot crouch for it with the stone in his hand.
    if case .lifting = errand { errand = .settingDown }
    if case .airborne = hop { return }  // what goes up lands first
    hop = newMood == .happy ? .crouching(0) : .over
  }

  mutating func advance(steps: Int) {
    for _ in 0..<steps { step() }
  }

  // MARK: - One step

  private mutating func step() {
    let dt = Rig.stepLength
    time += dt
    moodTime += dt
    if time > Rig.clockLimit { rewindClock() }

    var target = restingTarget()
    isLooking = false
    let lastWiggles = limbs.map(\.wiggle)
    for i in limbs.indices {
      limbs[i].reach = nil
      limbs[i].wiggle = .zero
    }
    switch mood {
    case .idle: idle(&target)
    case .thinking: think(&target)
    case .working: work(&target, dt)
    case .worry: worry(&target)
    case .happy: celebrate(&target)
    case .waiting: raiseHand(&target, dt)
    }
    // Whatever comes next, his knees give a little first: he has noticed.
    if moodTime < 0.15 { target.y -= 0.13 }
    if mood != .working { putHammerDown(&target, dt) }
    tendStone(&target, dt)
    if mood == .worry {
      // He sinks no lower than the leg behind him allows. Once it stands well, a hint of it may show.
      target.y += 1.5 * max(0, rearKneeRise - 0.04 * smoothstep(2, 4, moodTime))
    }
    bridgeWiggles(from: lastWiggles, dt)
    leanAwayFromLiftedLimbs(&target)

    moveBody(to: target, isHopping: hopUp(dt), dt)
    impact *= exp(-dt * 17)
    moveLimbs(stanceRadius: target.stanceRadius, dt)
    orientLimbs(dt: dt)
    moveHammer(dt)
    moveStone(dt)
  }

  /// Starts the clock again. The slow drift jumps to another place, and the springs hide that.
  private mutating func rewindClock() {
    nextFidget -= time
    fidgetStart -= time
    nextSign -= time
    signStart -= time
    chipStart -= time
    time = 0
    // Keeps the phase of the 4.2 s thinking loop, and stays past the opening of every mood.
    moodTime = fmod(moodTime, 4.2) + 8.4
  }

  private var breath: Float { sin(time * 6.2832 / 4.6 + 0.8 * drift(0.13, 3)) }

  /// Slow noise in time, for motion that never repeats.
  private func drift(_ speed: Float, _ channel: UInt32) -> Float {
    motionNoise(Vec3(time * speed, Float(channel) * 7.7, 0.5), seed: channel)
  }

  /// He never stands like a table: a little more of him hangs over one side, and that changes slowly.
  private func restingTarget() -> Target {
    Target(
      x: 0.05 + 0.10 * drift(0.21, 1),
      y: Rig.standHeight - 0.03 + 0.018 * breath,
      z: 0.05 * drift(0.17, 2),
      yaw: 0.09 + 0.10 * drift(0.11, 4),
      pitch: 0.03 + 0.02 * drift(0.2, 5) - 0.012 * breath,
      roll: -0.055 + 0.035 * drift(0.19, 6))
  }

  // MARK: - Moods

  /// Breathes and sways, and now and then does one of the `Fidget`s.
  private mutating func idle(_ target: inout Target) {
    if time > nextFidget {
      fidget = Fidget.allCases[Int(random.unit() * 4) % 4]
      fidgetStart = time
      nextFidget = time + random.between(Rig.fidgetPause)
    }
    let elapsed = time - fidgetStart
    switch fidget {
    case .tapRight: if elapsed < 1.9 { tapGround(with: 0, elapsed) }
    case .tapLeft: if elapsed < 1.9 { tapGround(with: 1, elapsed) }
    case .leanRight, .leanLeft:
      let side: Float = fidget == .leanRight ? 1 : -1
      let shift = side * smoothstep(0, 0.9, elapsed) * (1 - smoothstep(2.4, 3.5, elapsed))
      target.x += 0.11 * shift
      target.y -= 0.03 * abs(shift)
      target.roll -= 0.045 * shift
    }
  }

  /// Three taps on the ground, right beside where the hand stood.
  private mutating func tapGround(with limb: Int, _ elapsed: Float) {
    let home = Rig.home(limb, radius: Rig.stanceRadius * 1.03)
    var lifted: Float = 0
    for tap in 0..<3 {
      // Up slowly and down fast.
      let phase = clamp((elapsed - 0.70 - 0.34 * Float(tap)) / 0.30, 0, 1)
      lifted += Rig.bump(phase * phase.squareRoot())
    }
    limbs[limb].reach = Reach(
      goal: .tapping,
      position: home + Vec3(0, 0.02 + 0.09 * lifted, 0),
      direction: Vec3(home.x * 0.30, -1, home.z * 0.30),
      curl: 0.80, travelCurl: 0.70)
    limbs[limb].wiggle = Vec3(repeating: -0.45 * lifted)
  }

  /// Tilts slowly from side to side with one hand at his chin, strokes along the edge there, and rests. The other
  /// four limbs stay planted, and carry a little more or less in turn.
  private mutating func think(_ target: inout Target) {
    target.pitch -= 0.05
    target.roll += 0.09 + 0.065 * sin(time * 0.74)
    target.yaw += 0.12 + 0.06 * sin(time * 0.45)
    target.z -= 0.05
    target.y += 0.02
    target.x += 0.03 * sin(time * 0.61)
    let phase = fmod(moodTime, 4.2)
    let stroke = smoothstep(0.9, 2.1, phase) * (1 - smoothstep(2.3, 3.7, phase))
    // The hand belongs to the shell and tilts with it.
    let shell = Vec3(body.x.position, body.y.position, body.z.position)
    limbs[0].reach = Reach(
      goal: .shell,
      position: shell + bodyRotation * (Rig.chinPlace + Rig.chinStroke * stroke),
      direction: bodyRotation * Rig.chinDirection,
      curl: 0.20, travelCurl: 0.45)
  }

  /// The left hand holds a stone to the ground and the right one strikes it. After a few blows he turns
  /// the stone and looks at it.
  private mutating func work(_ target: inout Target, _ dt: Float) {
    target.pitch += 0.15
    target.z += 0.10
    target.y -= 0.07
    target.x += 0.03
    var holdCurl = Rig.holdCurl
    if case .held = hammer {
      let isWaiting = !isStoneComing
      if !isWaiting { beat += dt }
      let isStriking = strikesLeft > 0 && !isWaiting
      let raised = isWaiting ? 0.38 : isStriking ? strike(&target, dt) : inspect(&target, &holdCurl)
      // Beside the shell and above it at the top, so that the stone shows against the background.
      let position = mix(Vec3(0.03, 0.80, 1.22), Vec3(0.84, Rig.standHeight + 0.66, 0.78), t: raised)
      let tilt = mix(-0.22, 1.75, raised)
      limbs[0].reach = Reach(
        goal: isStriking ? .strike : .look, position: position + Vec3(0.16, 0, 0) * Rig.bump(raised),
        direction: Vec3(sin(tilt), -cos(tilt), 0.07),
        curl: 0.5, travelCurl: 0.5)
    } else {
      reachForHammer()
    }
    limbs[1].reach = holdStone(curl: holdCurl)
  }

  /// The left hand around the work stone in its place.
  private func holdStone(curl: Float) -> Reach {
    let around = Rig.rotation(yaw: holdTurn, pitch: 0, roll: 0)
    let lift = Rig.liftHolds[max(1, stage) - 1]
    let place = mix(
      Rig.holdPlace - normalize(Rig.holdPlace) * slack.position, lift.place, t: regrip.position)
    let direction = mix(normalize(Rig.holdDirection), lift.direction, t: regrip.position)
    return Reach(
      goal: .workStone, position: Rig.workPlace + around * place, direction: around * direction,
      curl: curl, travelCurl: stoneGrip == nil ? 0.15 : curl)
  }

  private mutating func reachForHammer() {
    beat = 0
    strikesLeft = mustTurnHome ? 0 : 3
    blow = stage == MeshSlot.lastStage ? .tap(pace: 0) : .first
    limbs[0].reach = Reach(
      goal: .hammer, position: Rig.hammerGrip, direction: Rig.hammerDirection, curl: Rig.closedHand,
      travelCurl: Rig.openHand)
    // The hand may also be closed still, when he was about to let go.
    let curl = limbs[0].curl
    let isClosed =
      curl.position > 0.9 * Rig.closedHand - 0.02 && curl.velocity > 0
      || abs(curl.position - Rig.closedHand) < 0.02
    if limbs[0].goal == .hammer && isClosed && distance(limbs[0].wrist, Rig.hammerGrip) < 0.01 {
      hammer = .held
    }
  }

  /// A slow lift, a short hang, a fast fall, a dead stop and a small rebound. Returns how high the hand is:
  /// 0 on the stone, 1 at the top.
  private mutating func strike(_ target: inout Target, _ dt: Float) -> Float {
    let (top, contact) = (blow.top, blow.contact)
    let height: Float
    if beat < blow.raise + blow.hang {
      height = top * smoothstep(0, blow.raise, beat)
    } else if beat < contact {
      let fallen = (beat - blow.raise - blow.hang) / blow.fall
      height = top * (1 - fallen * fallen)
    } else {
      height = 0.07 * Rig.bump((beat - contact - 0.04) / 0.18)
    }
    if beat >= contact && beat - dt < contact {
      impact = top
      let force: Float = stage == MeshSlot.lastStage ? 0.4 : 1
      body.y.velocity -= 0.10 * force
      body.pitch.velocity += 0.12 * force
      if blow.isHard {
        let before = stage
        blows += 1
        if stage != before { (chipStart, chipStage) = (time, stage) }
      }
    }
    if beat >= contact + 0.22 {
      beat = 0
      strikesLeft -= 1
      if mustTurnHome { strikesLeft = 0 }
      // Never the same pace twice in a row.
      pace = fmod(pace + variation.between(0.3...0.7), 1)
      blow = stage == MeshSlot.lastStage ? .tap(pace: pace) : Blow(pace: pace)
    }
    target.roll -= 0.07 * height
    target.y += 0.04 * height
    return height
  }

  /// Turns the work stone and looks at it. At first the holding hand opens, reaches further around the stone and
  /// closes again, and then turns back together with it: one look turns it, the next one turns it back. Once the
  /// stone has a front, the hand turns it aside and back in one go. Returns how high the other hand is.
  private mutating func inspect(_ target: inout Target, _ holdCurl: inout Float) -> Float {
    // Right before the blow that gives it a front it has to come back too.
    let isNext = blows == Rig.stageBlows[Rig.firstShownStage - 1] - 1 && abs(workTurnBase) < 0.01
    let hasFront = isNext || stage >= Rig.firstShownStage
    isLooking = true
    if beat <= Rig.stepLength * 1.5 {
      // Which way he turned it last tells which way comes next.
      if hasFront { lookTurn = lookTurn < 0 ? 0.75 * Rig.stoneTurn : -Rig.stoneTurn }
      if !hasFront { lookTurn = abs(workTurnBase) > 0.01 ? -workTurnBase : Rig.stoneTurn }
    }
    let duration: Float = stage == MeshSlot.lastStage ? 3.4 : hasFront ? 2.6 : 2.3
    let progress = beat / duration
    if hasFront {
      let away = Rig.ease(clamp((beat - 0.30) / 0.75, 0, 1))
      let back = Rig.ease(clamp((beat - duration + 0.95) / 0.75, 0, 1))
      holdTurn = lookTurn * (away - back)
      workTurn = holdTurn
    } else {
      let regrip = Rig.ease(clamp((beat - 0.30) / 0.50, 0, 1))
      let turned = Rig.ease(clamp((beat - 1.00) / 0.80, 0, 1))
      holdTurn = lookTurn * (turned - regrip)
      workTurn = workTurnBase + lookTurn * turned
      if beat > 0.15 && beat < 0.72 { holdCurl = 0.20 }
    }
    target.yaw += 0.16 * sin(progress * 3.14159)
    target.pitch += 0.05
    if progress >= 1 {
      beat = 0
      let more = random.unit()
      strikesLeft = stage == MeshSlot.lastStage ? 1 + Int(more * 2) : 2 + Int(more * 3)
      workTurnBase = workTurn
    }
    return 0.38 + 0.02 * sin(time * 2)
  }

  /// Sinks low with the limbs drawn in and both claws clenched on the ground, and is almost still, but for one
  /// small `Sign` of life after the other.
  private mutating func worry(_ target: inout Target) {
    if time > nextSign {
      signStart = time
      nextSign = time + random.between(Rig.signPause)
      let others = Sign.allCases.filter { $0 != sign }
      sign = moodTime < 2.1 ? .shudder : others[variation.unit() < 0.5 ? 0 : 1]
      restlessFinger = Rig.restlessFingers[Int(variation.unit() * 4) % 4]
    }
    let elapsed = time - signStart
    let shudder = sign == .shudder ? Rig.bump(elapsed / 0.7) : 0
    let sigh = sign == .breath ? Rig.bump(elapsed / 2.6) : 0
    target.stanceRadius = Rig.stanceRadius * 0.80
    target.y = Rig.standHeight - 0.50 + 0.012 * breath + 0.055 * sigh
    // So fast that hardly any of it gets past the springs: he trembles by about a pixel.
    target.x += 0.60 * sin(time * 37) * shudder
    target.z -= 0.12
    target.pitch += 0.07 - 0.05 * sigh
    target.roll += 0.30 * sin(time * 33) * shudder
    target.frequency = 4.8
    for (i, side) in [(0, Float(1)), (1, Float(-1))] {
      // Close by the shell on either side, and never in front of it.
      let place = Rig.home(i, radius: Rig.stanceRadius * 0.80)
      limbs[i].reach = Reach(
        goal: .clutch,
        position: Vec3(place.x + side * 0.14, 0.28 + 0.02 * shudder, place.z - 0.10),
        direction: Vec3(-side * 0.18, -1, 0.10),
        curl: 0.52, travelCurl: 0.10)
      for finger in 0..<Rig.fingerCount {
        limbs[i].wiggle[finger] = -0.10 * sin(time * 35 + Float(finger) * 1.7) * shudder
      }
    }
    if sign == .finger {
      let shift = smoothstep(0, 0.35, elapsed) * (1 - smoothstep(0.9, 1.5, elapsed))
      limbs[restlessFinger.limb].wiggle[restlessFinger.finger] = -0.35 * shift
    }
  }

  /// He tenses, crouches and shoots up in one real hop, both hands thrown high with the fingers wriggling. Then
  /// the hands come down heavily and he settles.
  private mutating func celebrate(_ target: inout Target) {
    switch hop {
    case .crouching(let elapsed):
      target.frequency = 15
      target.damping = 0.9
      if elapsed > 0.15 { target.y -= 0.27 }
      if isWorthShowing, case .none = errand { errand = .takingUp }
      // With the hammer in his hand he goes down together with it, and jumps as soon as it stands.
      var isRightHandFree = limbs[0].isPlanted
      switch hammer {
      case .onGround: break
      case .held:
        if limbs[0].wrist.y > 1.2 { return }
      case .lettingGo: isRightHandFree = true
      }
      let isReady = isRightHandFree && (limbs[1].isPlanted || isAboutToLift)
      hop = elapsed > 0.38 && isReady ? .pushing : .crouching(elapsed + Rig.stepLength)
      return
    case .pushing: return
    case .airborne(let speed) where speed > 0.6: return
    case .airborne, .over: break
    }
    cheerTime += Rig.stepLength
    let vigour = 1 - 0.75 * smoothstep(2.0, 3.2, cheerTime)
    target.y += 0.030 * sin(time * 7.5) * vigour
    target.roll += 0.07 * sin(time * 3.75) * vigour
    guard cheerTime < 2.5 else { return }
    target.y += 0.10
    target.pitch -= 0.10
    target.z -= 0.10
    let wriggle = 0.12 + 0.18 * (1 - smoothstep(1.5, 2.1, cheerTime))
    for (i, side) in [(0, Float(1)), (1, Float(-1))] {
      let shoulder = Rig.outward(limbAngle(i)) * Rig.hipRadius
      let swing = 0.10 * sin(time * 7.5 + side) * vigour
      limbs[i].reach = Reach(
        goal: .sky,
        position: Vec3(
          shoulder.x + side * (0.725 + swing),
          Rig.standHeight + Rig.hipHeight + 0.46 + 0.06 * cos(time * 7.5) * vigour, shoulder.z + 0.20),
        direction: Vec3(side * (0.22 + 1.6 * swing), 1, 0.15),
        curl: 0.10, travelCurl: 0.55)
      let isThere = smoothstep(0.5, 0.8, cheerTime)
      for finger in 0..<Rig.fingerCount {
        limbs[i].wiggle[finger] = wriggle * isThere * sin(time * 21 - Float(finger) * 1.9)
      }
    }
  }

  // MARK: - The work stone in the left hand

  private var isWorthShowing: Bool { stage >= Rig.firstShownStage && !isShown }

  /// The hand is closed around the stone in its place, and the stone lies straight.
  private var isGripping: Bool {
    guard limbs[1].goal == .workStone, case .holding = limbs[1].mode else { return false }
    return abs(limbs[1].curl.position - Rig.holdCurl) < 0.05 && abs(slack.velocity) < 0.05
  }
  private var isAboutToLift: Bool {
    if case .takingUp = errand { isGripping && abs(holdTurn) < 0.02 && regrip.position > 0.96 } else { false }
  }
  /// The stone to work on is there, or will be before the hammer comes down.
  private var isStoneComing: Bool {
    switch errand {
    case .none: return !isShown
    case .turningBack, .lettingGo: return !isShown
    case .takingUp, .takingAway, .lifting, .hiding: return false
    case .settingDown:
      guard case .travelling(let trip) = limbs[1].mode, limbs[1].goal == .workStone else { return false }
      return !isShown && trip.progress > 0.6
    }
  }

  /// Everything the left hand does with the work stone except holding it for the hammer. It goes before what the
  /// mood wants of that hand: he never drops the stone.
  private mutating func tendStone(_ target: inout Target, _ dt: Float) {
    startErrand()
    let isHeld = stoneGrip != nil
    var (roll, isHiding) = (Float(0), false)
    var reach: Reach?
    switch errand {
    case .none: break
    case .turningBack:
      reach = holdStone(curl: Rig.holdCurl)
      if abs(holdTurn) < 0.008 { errand = .none }
    case .takingUp:
      reach = holdStone(curl: Rig.holdCurl)
      if case .pushing = hop {
        grabStone()
        errand = .lifting
        // His left shoulder feels it.
        body.roll.velocity += 0.45
      }
    case .takingAway:
      reach = holdStone(curl: Rig.holdCurl)
      if isGripping && regrip.position < 0.04 {
        grabStone()
        errand = .hiding
      }
    case .lifting:
      let isRising: Bool
      switch hop {
      case .pushing: isRising = true
      case .airborne(let speed): isRising = speed > 0.6
      case .crouching, .over: isRising = false
      }
      if gripShift >= 1 { showTime += dt }
      reach = carryStone(high: !isRising)
      roll = isRising ? Rig.hangingRoll : Rig.liftedRoll
      target.roll += 0.05
      if !isRising { target.x += 0.03 }
    case .hiding:
      isHiding = true
      reach = Reach(
        goal: .behind, position: Rig.behindPlace, direction: Rig.behindDirection, curl: Rig.holdCurl,
        travelCurl: Rig.holdCurl)
      if limbs[1].goal == .behind && limbs[1].hasArrived && hiding.position > 0.97 {
        takeFreshStone()
        errand = .settingDown
      }
    case .settingDown:
      reach = holdStone(curl: Rig.holdCurl)
      if let grip = stoneGrip {
        // The hand still turns, so it goes where the stone is over its place, and lower the straighter it stands.
        let turned = min(0.14, 0.40 * abs(stoneRoll.position)) + 0.02 * (1 - stoneSeat)
        reach?.position = Rig.workPlace + Vec3(0, turned, 0) + stoneTurnInHand * shifted(grip).wrist
      }
      // Not as long as the stone is still beside the leg next to it.
      if !isSinking && !isCrouchingToHop && mood != .working && limbs[1].wrist.z > 0.6 {
        target.x -= 0.08
        target.z += 0.16
        target.pitch += 0.08
      }
      if !isHeld { errand = mood == .working ? .none : .lettingGo(0) }
    case .lettingGo(let elapsed):
      reach = holdStone(curl: 0.15)
      errand = elapsed < 0.14 ? .lettingGo(elapsed + dt) : .none
    }
    if let reach {
      limbs[1].reach = reach
      limbs[1].wiggle = Rig.showFingers * gripShift
    }

    stoneRoll.pull(to: roll, frequency: 6, damping: 1, dt: dt)
    hiding.pull(to: isHiding ? 1 : 0, frequency: 7, damping: 1, dt: dt)
    slack.pull(to: Rig.holdSlack[stage], frequency: 12, damping: 1, dt: dt)
    // Once it is in his hand he holds it one way until it stands again.
    if stoneGrip == nil {
      var isForLift = false
      switch errand {
      case .takingUp: isForLift = true
      case .lettingGo: isForLift = regrip.position > 0.5
      default: break
      }
      regrip.pull(to: isForLift ? 1 : 0, frequency: 14, damping: 1, dt: dt)
    }
    // He turns after it with his shoulder.
    target.yaw -= 0.22 * hiding.position
    target.pitch -= 0.10 * hiding.position
    target.x += 0.05 * hiding.position
    if let grip = stoneGrip {
      let hand = stoneTurnInHand * shifted(grip).hand
      let curl = mix(Rig.holdCurl, Rig.showCurl, gripShift)
      limbs[1].reach?.direction = hand.columns.1
      limbs[1].reach?.curl = curl
      limbs[1].reach?.travelCurl = curl
    } else if isLooking {
      homeward = Spring(position: holdTurn, velocity: (holdTurn - homeward.position) / dt)
    } else if stage >= Rig.firstShownStage {
      // Its front comes back before anything else.
      homeward.pull(to: 0, frequency: 13, damping: 1, dt: dt)
      holdTurn = abs(homeward.position) + abs(homeward.velocity) < 0.002 ? 0 : homeward.position
      (workTurn, workTurnBase) = (holdTurn, 0)
    }
  }

  /// What the mood wants of the stone now.
  private mutating func startErrand() {
    switch errand {
    case .none, .turningBack:
      if mood == .working {
        errand = isShown ? .takingAway : .none
      } else if case .none = errand, abs(holdTurn) > 0.008, limbs[1].goal == .workStone {
        errand = .turningBack
      }
    case .takingUp:
      if mood != .happy { errand = abs(holdTurn) > 0.008 ? .turningBack : .none }
    case .takingAway:
      if mood != .working { errand = .none }
    case .lifting:
      if mood == .working { showTime = 0 }
      if mood != .happy || cheerTime >= 2.5 { errand = .settingDown }
    case .hiding:
      if mood != .working { errand = .settingDown }
    case .settingDown:
      if mood == .working { showTime = 0 }
    case .lettingGo: break
    }
  }

  private mutating func grabStone() {
    (stoneSeat, showTime) = (0, 0)
    stoneGrip = Hold(
      hand: stoneRotation.transpose * holdingHand,
      wrist: stoneRotation.transpose * (joints(of: 1).wrist - stonePosition))
    (holdTurn, workTurn, workTurnBase, homeward) = (0, 0, 0, Spring())
  }

  /// Behind his body one stone is as good as another.
  private mutating func takeFreshStone() {
    blows = 0
    isShown = false
    blow = .first
    (slack, regrip) = (Spring(), Spring())
    stoneGrip?.wrist = Rig.holdPlace
  }

  /// How far he has changed his grip, from 0, how he took the stone, to 1, how he shows it. He does it in the
  /// swing, while everything moves fast.
  private var gripShift: Float { smoothstep(0.35, 0.95, stoneRoll.position / Rig.liftedRoll) }
  private func shifted(_ grip: Hold) -> Hold {
    let shift = gripShift
    guard shift > 0 else { return grip }
    let show = Rig.showHold
    let hand = simd_slerp(simd_quatf(grip.hand), simd_quatf(show.hand), shift)
    return Hold(hand: float3x3(hand), wrist: mix(grip.wrist, show.wrist, t: shift))
  }

  private var holdingHand: float3x3 {
    Rig.basis(along: limbs[1].direction, side: limbs[1].handSide.side)
  }

  /// How the stone in his hand is turned, compared to how it stands in its place. In the lift its front keeps
  /// facing the camera, and high up it leans back a little to get more of the light from above.
  private var stoneTurnInHand: float3x3 {
    // Only the usual hold goes there.
    let rest = normalize(Rig.holdDirection)
    let away = simd_quatf(from: rest, to: normalize(mix(rest, Rig.behindDirection, t: hiding.position)))
    return float3x3(away * Rig.stoneTurn(roll: stoneRoll.position))
  }
  private static func stoneTurn(roll: Float) -> simd_quatf {
    let height = clamp(roll / liftedRoll, 0, 1)
    let lean = simd_quatf(angle: showLean * height, axis: StarPose.axes.columns.0)
    let aside = simd_quatf(angle: showYaw * height, axis: StarPose.axes.columns.1)
    return aside * lean * simd_quatf(angle: roll, axis: StarPose.axes.columns.2)
  }

  /// First the stone hangs from the hand while his legs push both up, then the arm swings it out and up. Up there
  /// it has to stay in the picture, so the hand is a little lower than the other one.
  private func carryStone(high: Bool) -> Reach {
    let curl = Rig.holdCurl
    guard high else {
      return Reach(
        goal: .carry, position: Vec3(-0.66, 0.66 + footLift, 1.14), direction: Vec3(0, -1, 0), curl: curl,
        travelCurl: curl)
    }
    let vigour = 1 - 0.75 * smoothstep(2.0, 3.2, cheerTime)
    let sway = Vec3(0.05 * sin(time * 3.75), 0.03 * cos(time * 3.75), 0) * vigour
    let wrist = Rig.stoneTurn(roll: Rig.liftedRoll).act(Rig.showHold.wrist - StarPose.center)
    return Reach(
      goal: .sky, position: Rig.showPlace + sway + wrist,
      direction: Vec3(0, 1, 0), curl: curl, travelCurl: curl)
  }

  /// In the hand the stone moves exactly as he took it, and it stands in its place before he lets go.
  private mutating func moveStone(_ dt: Float) {
    let rest = (
      // A blow knocks it aside a little, less than an eye can follow.
      position: Rig.workPlace + Vec3(-0.008, 0.006, 0) * impact,
      rotation: Rig.rotation(yaw: workTurn, pitch: 0.02 * impact, roll: 0.02 * impact)
    )
    guard let taken = stoneGrip else {
      (stonePosition, stoneRotation) = rest
      return
    }
    let grip = shifted(taken)
    let turn = holdingHand * grip.hand.transpose
    let place = joints(of: 1).wrist - turn * grip.wrist
    var isBack = false
    if case .settingDown = errand, limbs[1].goal == .workStone {
      isBack = distance(place, rest.position) < 0.04 && abs(stoneRoll.position) < 0.08
        && hiding.position < 0.05
    }
    stoneSeat = clamp(stoneSeat + (isBack ? dt : -dt) / 0.15, 0, 1)
    let seat = Rig.ease(stoneSeat)
    stonePosition = mix(place, rest.position, t: seat)
    stoneRotation = float3x3(simd_slerp(simd_quatf(turn), simd_quatf(rest.rotation), seat))
    if stoneSeat >= 1 {
      stoneGrip = nil
      if showTime >= Rig.shownAfter { isShown = true }
      // The ground takes the weight, and he settles.
      body.y.velocity -= 0.12
      body.roll.velocity -= 0.15
    }
  }

  /// Someone is being asked something: he holds one open hand up beside his body, and beckons softly when it
  /// arrives and now and then after that. In between he is almost still.
  private mutating func raiseHand(_ target: inout Target, _ dt: Float) {
    target.pitch -= 0.04
    target.yaw += 0.05
    target.y += 0.02
    if limbs[0].goal == .raised && limbs[0].hasArrived {
      beckonTime = beckonTime < Rig.beckonPause ? beckonTime + dt : 0
    }
    func pull(after delay: Float) -> Float {
      Rig.bump((beckonTime - delay) / 0.60) + 0.8 * Rig.bump((beckonTime - delay - 0.55) / 0.60)
    }
    let nod = pull(after: 0)
    limbs[0].reach = Reach(
      goal: .raised,
      position: Vec3(1.08, Rig.standHeight + 0.50 - 0.05 * nod, 0.62 + 0.07 * nod),
      direction: Vec3(0.12, 1, 0.30 + 0.38 * nod),
      curl: 0.08, travelCurl: 0.55)
    for finger in 0..<Rig.fingerCount {
      limbs[0].wiggle[finger] = 0.42 * pull(after: 0.05 * Float(finger + 1))
    }
  }

  /// The mood changed with the hammer in hand: it goes back to its place, and the hand opens before it leaves.
  private mutating func putHammerDown(_ target: inout Target, _ dt: Float) {
    let curl: Float
    switch hammer {
    case .onGround: return
    case .held:
      curl = Rig.closedHand
      if hammerSeat >= 1 { hammer = .lettingGo(0) }
    case .lettingGo(let elapsed):
      curl = Rig.openHand
      hammer = elapsed < 0.14 ? .lettingGo(elapsed + dt) : .onGround
    }
    // It lies far out: he bends over to it. When he sinks low he is near enough, and his rear knee would come up
    // behind him.
    if isSinking || isCrouchingToHop {
      target.z += 0.05
    } else {
      target.x += 0.10
      target.z += 0.20
      target.pitch += 0.08
    }
    limbs[0].reach = Reach(
      goal: .hammer, position: Rig.hammerGrip, direction: Rig.hammerDirection, curl: curl,
      travelCurl: curl)
    limbs[0].wiggle = .zero
  }

  /// No wiggle moves this far in one step by itself, so a larger change is a cut: carry the old value over.
  private mutating func bridgeWiggles(from last: [Vec3], _ dt: Float) {
    for i in limbs.indices {
      for finger in 0..<Rig.fingerCount {
        let jump = limbs[i].wiggle[finger] - last[i][finger]
        if abs(jump) > 0.07 { limbs[i].wiggleOffset[finger] -= jump }
      }
      limbs[i].wiggleOffset *= exp(-Rig.settleRate * dt)
    }
  }

  // MARK: - Physics

  /// Shifts the weight onto the limbs that still carry him, before a limb leaves the ground and until it is back.
  private func leanAwayFromLiftedLimbs(_ target: inout Target) {
    for i in limbs.indices where limbs[i].reach != nil || !limbs[i].isPlanted {
      let lean = Rig.outward(limbAngle(i)) * 0.115
      target.x -= lean.x
      target.z -= lean.z
    }
  }

  /// How far his rear knee is about to stick out above the shell, as the camera sees it.
  private var rearKneeRise: Float {
    let ahead = min(0, body.y.velocity) * 0.15
    let shell = ShellSpace(
      position: Vec3(body.x.position, body.y.position + ahead, body.z.position), rotation: bodyRotation)
    let knee = knee(joints(of: Rig.rearLimb), bend: limbs[Rig.rearLimb].bend.side)
    return shell.rise(of: knee + Camera.up * 0.24)
  }

  private var isInAir: Bool { if case .airborne = hop { true } else { false } }

  /// How high the feet are off the ground in a hop. They leave it slowly, as the legs stretch.
  private var footLift: Float {
    switch hop {
    case .crouching, .over: return 0
    case .pushing, .airborne:
      let height = max(0, body.y.position - Rig.standHeight)
      return height * height / (height + 0.08)
    }
  }

  /// The legs push him up and the flight is ballistic. Returns false while the springs hold him: they take over
  /// on landing.
  private mutating func hopUp(_ dt: Float) -> Bool {
    switch hop {
    case .crouching, .over: return false
    case .pushing:
      body.y.velocity += Rig.pushStrength * dt
      if body.y.position >= Rig.standHeight { hop = .airborne(body.y.velocity) }
    case .airborne(let speed):
      body.y.velocity = speed
      hop = .airborne(speed - Rig.gravity * dt)
      if speed < 0 && body.y.position <= Rig.standHeight - 0.02 {
        hop = .over
      }
    }
    body.y.position += body.y.velocity * dt
    return true
  }

  private mutating func moveBody(to target: Target, isHopping: Bool, _ dt: Float) {
    let (frequency, damping) = (target.frequency, target.damping)
    body.x.pull(to: target.x, frequency: frequency, damping: damping, dt: dt)
    if !isHopping {
      body.y.pull(to: target.y, frequency: frequency * 0.85, damping: damping, dt: dt)
    }
    body.z.pull(to: target.z, frequency: frequency, damping: damping, dt: dt)
    body.yaw.pull(to: target.yaw, frequency: frequency * 0.8, damping: damping, dt: dt)
    body.pitch.pull(to: target.pitch, frequency: frequency * 0.9, damping: damping, dt: dt)
    body.roll.pull(to: target.roll, frequency: frequency * 0.9, damping: damping, dt: dt)
  }

  private mutating func moveLimbs(stanceRadius: Float, _ dt: Float) {
    var steppingCount = limbs.count { $0.goal == .ground && !$0.isPlanted && $0.reach == nil }
    let maxSteps = limbs[0].reach == nil && limbs[1].reach == nil ? 2 : 1
    // Hops over neighbours, so two limbs side by side do not step together. When he draws his feet in to sink
    // low, the one behind him goes first: its knee would rise above the shell like a horn.
    isSinking = stanceRadius < Rig.stanceRadius
    for i in isSinking ? [Rig.rearLimb, 0, 2, 4, 1] : [0, 2, 4, 1, Rig.rearLimb] {
      var home = Rig.home(i, radius: stanceRadius) + Vec3(body.x.position * 0.2, 0, 0)
      home.y += footLift
      let reach = limbs[i].reach
      let place = reach?.position ?? home
      let last = limbs[i].wrist
      var direction = reach?.direction ?? Vec3(home.x * 0.12, -1, home.z * 0.12)
      var curl = reach?.curl ?? 1
      var turnFrequency: Float = 10

      switch limbs[i].mode {
      case .planted, .unloading:
        let offset = last - home
        let isFarOff = length(SIMD2(offset.x, offset.z)) > 0.20
        let wantsToStep = reach == nil && isFarOff && !isCrouchingToHop
        var waited: Float = 0
        if case .unloading(let elapsed) = limbs[i].mode {
          waited = elapsed
        } else if wantsToStep {
          guard steppingCount < maxSteps else { break }
          steppingCount += 1
        }
        guard reach != nil || wantsToStep else {
          limbs[i].mode = .planted
          break
        }
        // The body leads. The two hands do not leave together, unless he is in the air anyway.
        let lead: Float = isInAir ? 0 : reach == nil ? 0.12 : i == 1 ? 0.24 : 0.17
        if waited < lead {
          limbs[i].mode = .unloading(waited + dt)
        } else {
          startTrip(i, to: place)
        }
      case .travelling, .holding:
        // Two moods can want the same thing at different places. With the stone he just goes on.
        let hasStone = i == 1 && stoneGrip != nil
        let isElsewhere = isNewMood && !hasStone && distance(place, limbs[i].place) > 0.002
        if isElsewhere || limbs[i].goal != reach?.goal ?? .ground { startTrip(i, to: place) }
      }
      limbs[i].place = place

      switch limbs[i].mode {
      case .planted, .unloading:
        limbs[i].wrist.y = home.y
        direction = Vec3(home.x * 0.12, -1, home.z * 0.12)
        curl = isInAir ? 0.75 : 1
      case .holding:
        limbs[i].wrist = place
        // A hand that swings a stone, and one that turns together with the stone it holds.
        if limbs[i].goal == .strike { turnFrequency = 34 }
        if limbs[i].goal == .workStone { turnFrequency = 50 }
      case .travelling(var trip):
        trip.elapsed += dt
        limbs[i].wrist = trip.position(toward: place)
        limbs[i].wrist.y = max(limbs[i].wrist.y, Rig.lowestWrist)
        turnFrequency = max(5.5 / trip.duration, limbs[i].goal == .strike ? 16 : 0)
        if trip.progress < 0.86 { curl = reach?.travelCurl ?? 0.70 }
        limbs[i].mode = .travelling(trip)
        guard trip.isOver else { break }
        limbs[i].mode = reach == nil ? .planted : .holding
        // The whole body feels a foot come down, and more so from high up.
        if reach == nil && !isInAir { body.y.velocity -= 0.20 + 0.35 * max(0, trip.from.y - place.y) }
      }
      // The stone in the hand sets the pace.
      if i == 1 && stoneGrip != nil { turnFrequency = 50 }
      limbs[i].velocity = (limbs[i].wrist - last) / dt
      limbs[i].curl.pull(to: curl, frequency: 17, damping: 1, dt: dt)
      turnHand(i, toward: normalize(direction), frequency: turnFrequency, dt)
    }
    isNewMood = false
  }

  private var isCrouchingToHop: Bool {
    switch hop {
    case .crouching, .pushing: true
    case .airborne, .over: false
    }
  }

  private mutating func startTrip(_ i: Int, to place: Vec3) {
    let limb = limbs[i]
    let goal = limb.reach?.goal ?? .ground
    let (from, velocity) = (limb.wrist, limb.velocity)
    let way = distance(from, place)
    let isLow = from.y < 0.5
    let isFalling = goal == .ground && from.y - place.y > 0.4

    // Something solid stops a limb on its way down: the ground, or the stone he strikes.
    var isOverStone = false
    if case .held = hammer, i == 0, from.y >= 0.80 { isOverStone = true }
    let room = 5 * max(0, from.y - (isOverStone ? 0.80 : Rig.wristHeight)) / max(1e-3, -velocity.y)
    let fall = clamp(room, Rig.stepLength, Rig.carryTime)
    // The stone stops the hammer altogether; along the ground a limb slides on.
    let slide = isOverStone ? fall : Rig.carryTime

    var trip = Trip(
      from: from, velocity: velocity, carryTime: Vec3(slide, fall, slide),
      duration: clamp(0.38 + 0.30 * way, 0.40, 0.92), lift: 0.05 * way, sideways: 0...1)
    switch goal {
    case .ground:
      // Behind a low body the foot shuffles along close to the ground, which keeps the knee out of sight.
      let isLowBody = body.y.position < Rig.standHeight - 0.15
      let highest: Float = i == Rig.rearLimb && (isSinking || isLowBody) ? 0.03 : 0.14
      trip.lift = isLow ? min(highest, 0.03 + 0.5 * way) : 0
      trip.sideways = (isLow ? 0.12 : 0)...0.9
      if isFalling { trip.fall = 1.2 }
    case .hammer:
      // Comes down from above, so the hand does not push the stone away.
      trip.lift = isLow ? 0.26 : 0.10
      trip.sideways = (isLow ? 0.08 : 0)...0.76
      // Happy news: from the top of a swing it comes down a little sooner.
      if mood == .happy { trip.duration = min(trip.duration, 0.76) }
    case .strike:
      trip.duration = 0.38
    case .carry:
      trip.duration = 0.55
      trip.lift = 0
    case .behind:
      trip.duration = 0.72
      trip.lift = 0.10
      trip.sideways = 0.08...1
    case .workStone where stoneGrip != nil:
      // Down from above at the end, or around his side from behind.
      let isBehind = from.z < 0.6
      trip.duration = isBehind ? 0.82 : mood == .happy ? 0.92 : clamp(0.45 + 0.25 * way, 0.45, 0.80)
      trip.lift = isBehind ? 0.14 : 0.05
      trip.sideways = 0...(isBehind ? 0.85 : 0.70)
    default:
      if isLow { trip.sideways = 0.15...1 }
      if goal == .raised { trip.duration *= 1.15 }  // unhurried: he asks, he does not cheer
      if goal != .look { trip.overshoot = min(0.05, 0.05 * way) }
    }
    trip.bow = bow(of: i, for: goal, from: from)
    limbs[i].goal = goal
    limbs[i].mode = .travelling(trip)
  }

  /// The way around the outside for a hand that passes the level of its hip: with the arm too bent there, its
  /// elbow would go through the shell. The left hip sits further in front, so that arm needs more room. Further to
  /// the side the hand would leave the picture.
  private func bow(of i: Int, for goal: Goal, from: Vec3) -> Vec3 {
    let height = smoothstep(0.7, 1.6, from.y)
    switch (i, goal) {
    case (0, .clutch): return Vec3(0.20, 0, 0.20) * height
    case (0, .ground), (0, .tapping): return Vec3(0.20, 0, 0.10) * height
    case (1, .behind): return Vec3(-0.50, -0.16, 0)
    case (1, .workStone) where from.z < 0.6 && stoneGrip != nil:
      // Out from behind him, between his body and the leg next to it, wherever he turns back.
      let isBehind = smoothstep(0.6, -0.2, from.z)
      return Vec3(min(0, -0.90 - 0.5 * from.x) * isBehind, -0.20 * smoothstep(0.4, 0.8, from.y), 0)
    case (1, .clutch): return Vec3(-0.10, 0, 0.50) * height
    case (1, .ground), (1, .tapping), (1, .workStone): return Vec3(-0.10, 0, 0.40) * height
    // Out of a crouch with his feet drawn in he comes further forward.
    case (1, .sky) where limbs[Rig.rearLimb].wrist.z > -1: return Vec3(-0.10, 0, 0.30)
    default: return .zero
    }
  }

  /// Swings the hand's direction around like a weight on a spring.
  private mutating func turnHand(_ i: Int, toward wanted: Vec3, frequency: Float, _ dt: Float) {
    let direction = limbs[i].direction
    let axis = cross(direction, wanted)
    let sine = length(axis)
    let turn = sine > 1e-5 ? axis * (atan2(sine, dot(direction, wanted)) / sine) : .zero
    let spin = limbs[i].spin
    limbs[i].spin += (turn * (frequency * frequency) - spin * (2 * 0.85 * frequency)) * dt
    limbs[i].direction = normalize(direction + cross(limbs[i].spin, direction) * dt)
  }

  /// Turns knees, knuckles and hands toward where the pose wants them.
  private mutating func orientLimbs(dt: Float) {
    for i in limbs.indices {
      let joints = joints(of: i)
      let direction = limbs[i].direction
      // The knee goes up and out, like a spider's; with the hand above the hip it goes down instead. Halfway
      // the limb points outward itself, and the knee swings around on the side away from the other hand.
      let height = joints.wrist.y - joints.hip.y
      let raised = smoothstep(-0.15, 0.30, height)
      let passing = 1.6 * Rig.bump(0.5 + (height - 0.075) * 0.8)
      let aside = joints.outward.x > 0 ? passing : -passing
      var pole = Vec3(aside, mix(0.45, -0.45, raised), 0) + joints.outward * 1.1
      // To swing a stone he keeps the elbow out to the side all the way.
      if limbs[i].goal == .strike || limbs[i].goal == .look { pole = Vec3(1, 0.30, 0) }
      if i == 1 && stoneGrip != nil {
        // To reach behind his body he keeps the elbow low in front.
        let isBehind = smoothstep(0.9, 0.2, joints.wrist.z) * (1 - smoothstep(1.1, 1.6, joints.wrist.y))
        pole = mix(normalize(pole), normalize(Vec3(-0.50, -0.40, 0.77)), t: isBehind)
      }
      limbs[i].bend.turn(toward: normalize(pole), around: joints.aim, maxSpeed: Rig.kneeSpeed, dt)

      let shin = normalize(joints.wrist - knee(joints, bend: limbs[i].bend.side))
      limbs[i].knuckleSide.turn(
        toward: cross(limbs[i].bend.side, joints.aim),
        around: normalize(shin * 0.02 + direction * 0.12), maxSpeed: Rig.twistSpeed, dt)
      let isCarrying = i == 1 && stoneGrip != nil
      var side = abs(direction.y) > 0.8 ? joints.outward : Vec3(0, 1, 0)
      if i == 1, let grip = stoneGrip {
        side = (stoneTurnInHand * shifted(grip).hand).columns.0
      } else if i == 1 && regrip.position > 0.02 {
        side = Rig.liftHolds[max(1, stage) - 1].side
      }
      limbs[i].handSide.turn(
        toward: side, around: direction, maxSpeed: isCarrying ? 8 : Rig.twistSpeed, dt)
    }
  }

  /// The hammer moves with the hand exactly as he took it, and is back in its place before he lets go.
  private mutating func moveHammer(_ dt: Float) {
    guard case .held = hammer else {
      gripRotation = nil
      hammerSeat = 0
      return
    }
    // He never holds it toward the camera, so this side always works.
    let hand = Rig.basis(along: limbs[0].direction, side: Vec3(0, 0, 1))
    let place = limbs[0].wrist + limbs[0].direction * Rig.hammerReach
    if gripRotation == nil { gripOffset = hammerPosition - place }
    let grip = gripRotation ?? hand.transpose * hammerRotation
    gripRotation = grip
    gripOffset *= exp(-Rig.settleRate * dt)

    let isBack = mood != .working && distance(limbs[0].wrist, Rig.hammerGrip) < 0.03
    hammerSeat = clamp(hammerSeat + (isBack ? dt : -dt) / 0.12, 0, 1)
    let seat = Rig.ease(hammerSeat)
    hammerPosition = mix(place + gripOffset, Rig.hammerRest, t: seat)
    hammerRotation = float3x3(
      simd_slerp(simd_quatf(hand * grip), simd_quatf(Rig.hammerRestRotation), seat))
  }

  // MARK: - Where every stone is

  func parts() -> [Part] {
    let position = Vec3(body.x.position, body.y.position, body.z.position)
    var parts = [Part(mesh: MeshSlot.shell, limb: -1, rotation: bodyRotation, position: position)]
    parts.reserveCapacity(Rig.partCount)
    for i in limbs.indices { addLimb(i, to: &parts) }
    parts.append(
      Part(
        mesh: MeshSlot.hammerStone, limb: 9, rotation: hammerRotation, position: hammerPosition))
    parts.append(
      Part(
        mesh: MeshSlot.workStone(stage: stage), limb: 9, rotation: stoneRotation, position: stonePosition))
    addChips(to: &parts)
    return parts
  }

  /// The chips of the last blow that changed the stone. They fly off low, fall, lie there and shrink away. The rest
  /// of the time they are specks inside the stone.
  private func addChips(to parts: inout [Part]) {
    let age = time - chipStart
    for i in 0..<Rig.chipCount {
      func random(_ use: Int32) -> Float { latticeHash(Int32(i), use, Int32(chipStage), seed: 91) }
      let size = mix(0.10, 0.17, random(0)) * (1 - smoothstep(1.1, 1.6, age))
      guard age >= 0 && size > 0.004 else {
        parts.append(
          Part(
            mesh: MeshSlot.workStone(stage: 1), limb: 10, rotation: float3x3(diagonal: Vec3(repeating: 1e-3)),
            position: stonePosition))
        continue
      }
      // To the right and to the front, away from the hand that holds the stone.
      let angle = mix(-0.5, 1.9, (Float(i) + random(1)) / Float(Rig.chipCount))
      let away = Vec3(cos(angle), 0, sin(angle))
      let start = Rig.workPlace + Vec3(0, 0.08, 0) + away * 0.14
      let (speed, rise) = (mix(0.55, 1.0, random(2)), mix(0.5, 1.1, random(3)))
      let floor = 0.13 * size
      let height = start.y - floor
      let landing = (rise + (rise * rise + 2 * Rig.gravity * height).squareRoot()) / Rig.gravity
      let flown = min(age, landing)
      var place = start + away * speed * flown
      // It slides a little further when it hits the ground.
      place += away * speed * 0.06 * (1 - exp(-max(0, age - landing) / 0.06))
      place.y = age < landing ? start.y + rise * flown - Rig.gravity / 2 * flown * flown : floor
      let spin = Rig.rotation(yaw: angle + 5 * flown, pitch: 9 * flown * (random(4) - 0.5), roll: 7 * flown)
      parts.append(
        Part(
          mesh: MeshSlot.workStone(stage: 1), limb: 10, rotation: spin * float3x3(diagonal: Vec3(repeating: size)),
          position: place))
    }
  }

  private var bodyRotation: float3x3 {
    Rig.rotation(yaw: body.yaw.position, pitch: body.pitch.position, roll: body.roll.position)
  }

  private func joints(of i: Int) -> Joints {
    let position = Vec3(body.x.position, body.y.position, body.z.position)
    let rotation = bodyRotation
    let outward = Rig.outward(limbAngle(i))
    let hip = position + rotation * (outward * Rig.hipRadius + Vec3(0, Rig.hipHeight, 0))
    // Keeps the wrist within reach.
    let maxReach = (Rig.upperLength + Rig.lowerLength) * 0.985
    let offset = limbs[i].wrist - hip
    let distance = length(offset)
    let reach = min(distance, maxReach)
    let aim = offset / distance
    return Joints(
      hip: hip, wrist: hip + aim * reach, aim: aim, reach: reach, outward: rotation * outward)
  }

  /// Two-bone inverse kinematics.
  private func knee(_ joints: Joints, bend: Vec3) -> Vec3 {
    let (upper, lower, reach) = (Rig.upperLength, Rig.lowerLength, joints.reach)
    let cosine = clamp(
      (upper * upper + reach * reach - lower * lower) / (2 * upper * reach), -1, 1)
    let sine = (1 - cosine * cosine).squareRoot()
    return joints.hip + joints.aim * (upper * cosine) + bend * (upper * sine)
  }

  private func addLimb(_ i: Int, to parts: inout [Part]) {
    let limb = limbs[i]
    let joints = joints(of: i)
    let (hip, wrist) = (joints.hip, joints.wrist)
    let knee = knee(joints, bend: limb.bend.side)
    let hinge = cross(limb.bend.side, joints.aim)

    func addBone(_ mesh: Int, from start: Vec3, to end: Vec3, side: Vec3) {
      parts.append(
        Part(
          mesh: mesh, limb: i, rotation: Rig.basis(along: end - start, side: side),
          position: (start + end) * 0.5))
    }

    // The stones overlap a little at every joint, so no gap opens when a limb bends.
    let thigh = normalize(knee - hip)
    let shin = normalize(wrist - knee)
    addBone(
      MeshSlot.upperLimb + i, from: hip - thigh * 0.06, to: knee + thigh * 0.12, side: hinge)
    addBone(
      MeshSlot.lowerLimb + i, from: knee - shin * 0.11, to: wrist + shin * 0.13, side: hinge)
    addBone(
      MeshSlot.knuckle + i % 3, from: wrist - shin * 0.02, to: wrist + limb.direction * 0.12,
      side: limb.knuckleSide.side)

    let hand = Rig.basis(along: limb.direction, side: limb.handSide.side)
    for finger in 0..<Rig.fingerCount {
      let angle = Float(finger) * 2.0944
      let radial = hand.columns.0 * cos(angle) + hand.columns.2 * sin(angle)
      let (nearSpread, farSpread) = Rig.fingerSpread(
        curl: clamp(limb.curl.position + limb.wiggle[finger] + limb.wiggleOffset[finger], -0.3, 1.2))
      let root = wrist + limb.direction * 0.02 + radial * 0.082
      let joint = root + (limb.direction * cos(nearSpread) + radial * sin(nearSpread)) * 0.17
      let tip = joint + (limb.direction * cos(farSpread) + radial * sin(farSpread)) * 0.13
      let side = cross(limb.direction, radial)
      addBone(MeshSlot.nearFinger + finger, from: root, to: joint, side: side)
      addBone(MeshSlot.farFinger + finger, from: joint, to: tip, side: side)
    }
  }

  // MARK: - Geometry helpers

  /// How far the two finger bones turn outward: an open hand at 0, a grip at 0.5, a foot at 1.
  private static func fingerSpread(curl: Float) -> (near: Float, far: Float) {
    if curl < 0.5 { return (mix(0.80, 0.62, curl * 2), mix(0.22, -0.46, curl * 2)) }
    return (mix(0.62, 0.05, curl * 2 - 1), mix(-0.46, -0.03, curl * 2 - 1))
  }

  private static func outward(_ angle: Float) -> Vec3 { Vec3(cos(angle), 0, sin(angle)) }

  /// Where a limb's wrist belongs when it stands: a loose stance, no two feet alike. The angle is added to
  /// the hip's.
  private static func home(_ limb: Int, radius: Float) -> Vec3 {
    let stance: [(turn: Float, distance: Float)] = [
      (0.09, 1.03), (-0.10, 0.94), (-0.02, 1.04), (0.14, 0.98), (-0.05, 1.08),
    ]
    let (turn, distance) = stance[limb]
    return outward(limbAngle(limb) + turn) * (radius * distance) + Vec3(0, wristHeight, 0)
  }

  /// From 0 to 1, with no speed and no push at either end.
  private static func ease(_ t: Float) -> Float { t * t * t * (t * (t * 6 - 15) + 10) }

  /// From 0 up to 1 and back to 0, with no speed at either end.
  private static func bump(_ t: Float) -> Float {
    let t = clamp(t, 0, 1)
    return 16 * t * t * (1 - t) * (1 - t)
  }

  /// A rotation with y along `along` and x as near to `side` as it can be.
  private static func basis(along: Vec3, side: Vec3) -> float3x3 {
    let y = normalize(along)
    let z = normalize(cross(side, y))
    return float3x3(cross(y, z), y, z)
  }

  private static func rotation(yaw: Float, pitch: Float, roll: Float) -> float3x3 {
    let (sy, cy) = (sin(yaw), cos(yaw))
    let (sp, cp) = (sin(pitch), cos(pitch))
    let (sr, cr) = (sin(roll), cos(roll))
    let aroundY = float3x3(Vec3(cy, 0, -sy), Vec3(0, 1, 0), Vec3(sy, 0, cy))
    let aroundX = float3x3(Vec3(1, 0, 0), Vec3(0, cp, sp), Vec3(0, -sp, cp))
    let aroundZ = float3x3(Vec3(cr, sr, 0), Vec3(-sr, cr, 0), Vec3(0, 0, 1))
    return aroundY * aroundX * aroundZ
  }
}

// MARK: - Output for tests

/// A fixed script of moods, in seconds.
private let referenceScript: [(Mood, Int)] = [
  (.idle, 6), (.working, 9), (.worry, 4), (.thinking, 6), (.happy, 5), (.working, 4), (.idle, 5),
  (.waiting, 8),
]

/// Prints every stone's place through the script, to check the rig against `testdata/golden.txt`.
func printReferenceMotion() {
  var rig = Rig()
  var frame = 0
  for (mood, seconds) in referenceScript {
    rig.setMood(mood)
    for _ in 0..<seconds * 30 {
      rig.advance(steps: 4)
      frame += 1
      guard frame % 15 == 0 else { continue }
      for (i, part) in rig.parts().prefix(Rig.workStonePart + 1).enumerated() {
        let r = part.rotation.columns
        let numbers: [Float] = [
          part.position.x, part.position.y, part.position.z,
          r.0.x, r.0.y, r.0.z, r.1.x, r.1.y, r.1.z, r.2.x, r.2.y, r.2.z,
        ]
        let text = numbers.map { String(format: "%.4f", $0) }.joined(separator: " ")
        print("\(frame) \(i) \(part.mesh) \(part.limb) \(text)")
      }
    }
  }
}

/// Prints how far each kind of stone moves and turns (in degrees) at most within 1/30 s, through the script and
/// then a minute of work, a lift and more work. A stone that jumps shows up here as a large number.
/// Then how he gets from one mood to another, see `printTransitions`.
func printLargestSteps() {
  let kinds = ["shell", "upper", "lower", "knuckle", "finger", "work", "hammer"]
  func kind(_ part: Part, _ before: Part) -> String {
    let firsts = [
      MeshSlot.shell, MeshSlot.upperLimb, MeshSlot.lowerLimb, MeshSlot.knuckle, MeshSlot.nearFinger,
      MeshSlot.workStone, MeshSlot.hammerStone,
    ]
    if part.limb == 10 { return "chip" }
    if part.limb == 9 && part.mesh != MeshSlot.hammerStone {
      let isInPlace = [part, before].allSatisfy { distance($0.position, Rig.workPlace) < 0.012 }
      return isInPlace ? "work" : "work-held"
    }
    let name = kinds[firsts.lastIndex { $0 <= part.mesh }!]
    // The two front limbs are also his hands, and those move much faster.
    guard (0..<Rig.limbCount).contains(part.limb) else { return name }
    return (part.limb < 2 ? "front-" : "back-") + name
  }
  var rig = Rig()
  var last = rig.parts()
  var largest: [String: (move: Float, turn: Float)] = [:]
  let lift: [(Mood, Int)] = [(.working, 60), (.happy, 6), (.idle, 2), (.working, 4)]
  for (mood, seconds) in referenceScript + lift {
    rig.setMood(mood)
    for _ in 0..<seconds * 30 {
      rig.advance(steps: 4)
      let parts = rig.parts()
      for (part, before) in zip(parts, last) {
        // Behind his body he takes another stone, and unused chips are too small to see.
        if part.limb >= 9 && part.mesh != before.mesh && part.mesh == MeshSlot.workStone { continue }
        if part.limb == 10 && length(before.rotation.columns.0) < 0.01 { continue }
        let turn = simd_quatf(before.rotation.transpose * part.rotation)
        let degrees = 2 * atan2(length(turn.imag), abs(turn.real)) * 180 / .pi
        var entry = largest[kind(part, before)] ?? (0, 0)
        entry.move = max(entry.move, distance(part.position, before.position))
        entry.turn = max(entry.turn, degrees)
        largest[kind(part, before)] = entry
      }
      last = parts
    }
  }
  for (kind, step) in largest.sorted(by: { $0.key < $1.key }) {
    print(kind, String(format: "%.3f %.1f", step.move, step.turn))
  }
  printTransitions()
  printWork()
  printThinking()
  printWorry()
}

/// Prints what two minutes of work look like. `blow-pause` is the shortest time from one blow to the next, and
/// `blow-spread` how much longer the longest is, compared to the average. `soft-jolt` and `hard-jolt` are how far the
/// softest and the hardest blow move the work stone, and `stone-rest` how far off it still is 0.15 s later.
/// `stone-turn` is how far he turns it in one go, in degrees, and `hand-slip` how far the hand that holds it moves on
/// it meanwhile. All that is before the stone is finished; after that `tap-pause` is the average time between taps,
/// and `tap-jolt` how far the hardest one moves the stone, also after a break.
private func printWork() {
  var rig = Rig()
  rig.setMood(.working)
  let (stone, hand) = (Rig.workStonePart, 12..<19)  // the knuckle and the fingers of the left hand
  /// Where the hand is, as the stone sees it.
  func grip(_ parts: [Part]) -> [Vec3] {
    hand.map { parts[stone].rotation.transpose * (parts[$0].position - parts[stone].position) }
  }
  func yaw(_ parts: [Part]) -> Float {
    let side = parts[stone].rotation.columns.0
    return atan2(-side.z, side.x) * 180 / .pi
  }
  let home = rig.parts()[stone].position
  var last = rig.parts()
  var (blows, jolts): ([Int], [Float]) = ([], [])
  var (rest, slip, turned) = (Float(0), Float(0), Float.infinity)
  /// Since the stone began to turn: how the hand held it, and how it lay.
  var turn: (grip: [Vec3], yaw: Float)?
  // Until the stone is finished.
  for step in 0..<150 * Int(Rig.stepsPerSecond) {
    rig.advance(steps: 1)
    let parts = rig.parts()
    if parts[stone].mesh == MeshSlot.workStone(stage: MeshSlot.lastStage) { break }
    let offset = distance(parts[stone].position, home)
    if distance(parts[stone].position, last[stone].position) > 0.004 {
      blows.append(step)
      jolts.append(offset)
    }
    let quiet = step - (blows.last ?? step)
    if quiet == Int(0.15 * Rig.stepsPerSecond) { rest = max(rest, offset) }
    // A blow twists the stone a little too, but that is over by now.
    if quiet > 60 && abs(remainder(yaw(parts) - yaw(last), 360)) > 0.02 {
      let start = turn ?? (grip(last), yaw(last))
      turn = start
      for (now, before) in zip(grip(parts), start.grip) { slip = max(slip, distance(now, before)) }
    } else if let start = turn {
      turned = min(turned, abs(remainder(yaw(parts) - start.yaw, 360)))
      turn = nil
    }
    last = parts
  }
  // A longer pause is a look at the stone.
  let pauses = zip(blows.dropFirst(), blows).map { Float($0 - $1) / Rig.stepsPerSecond }.filter { $0 < 1.8 }
  let average = pauses.reduce(0, +) / Float(max(1, pauses.count))
  // And a minute of finishing it. The first blows are the last ones of the round before.
  rig.advance(steps: Int(8 * Rig.stepsPerSecond))
  var (taps, tapJolt): ([Int], Float) = ([], 0)
  for step in 0..<60 * Int(Rig.stepsPerSecond) {
    let before = rig.parts()[stone].position
    rig.advance(steps: 1)
    let now = rig.parts()[stone].position
    if distance(now, before) > 0.002 { taps.append(step) }
    tapJolt = max(tapJolt, distance(now, home))
  }
  // The first one after a break is as light as the others.
  for (mood, seconds) in [(Mood.idle, Float(2)), (.working, 5)] {
    rig.setMood(mood)
    for _ in 0..<Int(seconds * Rig.stepsPerSecond) {
      rig.advance(steps: 1)
      tapJolt = max(tapJolt, distance(rig.parts()[stone].position, home))
    }
  }
  let tapPause = Float(taps.last! - taps[0]) / Rig.stepsPerSecond / Float(max(1, taps.count - 1))
  let results = [
    ("blow-pause", pauses.min() ?? 0), ("blow-spread", ((pauses.max() ?? 0) - (pauses.min() ?? 0)) / average),
    ("soft-jolt", jolts.min() ?? 0), ("hard-jolt", jolts.max() ?? 0), ("stone-rest", rest),
    ("stone-turn", turned), ("hand-slip", slip), ("tap-pause", tapPause), ("tap-jolt", tapJolt),
  ]
  for (name, value) in results { print(name, String(format: "%.3f", value)) }
}

/// Prints how he strokes his chin, one time after he has settled: `chin-stroke` is how far the hand gets along the
/// shell, and `chin-drift` how far it moves on the shell while it rests between two strokes.
private func printThinking() {
  var rig = Rig()
  rig.setMood(.thinking)
  rig.advance(steps: Int(8.4 * Rig.stepsPerSecond))
  func hand() -> Vec3 {
    let parts = rig.parts()
    return parts[0].rotation.transpose * (parts[3].position - parts[0].position)
  }
  let start = hand()
  var (stroke, drift) = (Float(0), Float(0))
  for step in 0..<Int(4.2 * Rig.stepsPerSecond) {
    let shift = distance(hand(), start)
    stroke = max(stroke, shift)
    if Float(step) / Rig.stepsPerSecond < 0.9 { drift = max(drift, shift) }
    rig.advance(steps: 1)
  }
  print("chin-stroke", String(format: "%.3f", stroke))
  print("chin-drift", String(format: "%.3f", drift))
}

/// Prints what five minutes of worry look like, once he has sunk down. `worry-still` is the longest time without
/// a sign of life: a finger that moves on its hand, or a deep breath that moves the shell's front. `worry-move` is the
/// furthest that any stone gets within a second.
private func printWorry() {
  var rig = Rig()
  rig.setMood(.worry)
  rig.advance(steps: Int(4 * Rig.stepsPerSecond))
  let window = Int(Rig.stepsPerSecond) / 6
  /// How high the front of the shell is.
  func front(_ parts: [Part]) -> Float { parts[0].position.y + 0.8 * parts[0].rotation.columns.2.y }
  var past = [rig.parts()]  // the last second, every sixth of it
  var (still, longest, largest) = (Float(0), Float(0), Float(0))
  for _ in 0..<300 * 6 {
    rig.advance(steps: window)
    let parts = rig.parts()
    let before = past.last!
    let fingers = [0, 1].flatMap { limb in (0..<6).map { (knuckle: 3 + 9 * limb, stone: 4 + 9 * limb + $0) } }
    let shifts = fingers.map {
      distance(
        parts[$0.stone].position - parts[$0.knuckle].position,
        before[$0.stone].position - before[$0.knuckle].position)
    }
    // His usual breath is slower than that.
    let isBreathing = abs(front(parts) - front(past[max(0, past.count - 3)])) > 0.017
    still = shifts.max()! > 0.005 || isBreathing ? 0 : still + 1.0 / 6
    longest = max(longest, still)
    for old in past {
      for (part, before) in zip(parts, old) { largest = max(largest, distance(part.position, before.position)) }
    }
    past = past.suffix(5) + [parts]
  }
  print("worry-still", String(format: "%.3f", longest))
  print("worry-move", String(format: "%.3f", largest))
}

/// Follows his limbs and the hammer stone through a series of moods, looking only at where the stones are.
private struct LimbWatch {
  /// Where to find a stone in `Rig.parts()`: the shell comes first, then nine stones for every limb.
  private static func knuckle(_ limb: Int) -> Int { 1 + limb * (3 + 2 * Rig.fingerCount) + 2 }
  private static let fingertips = (0..<Rig.fingerCount).map { knuckle(0) + 2 + 2 * $0 }
  private static let hammer = Rig.hammerPart
  /// How far along its upper stone a limb may still be in the shell: from -1 at the hip to 1 at the knee.
  private static let joinedPart: Float = 0.1

  private(set) var rig = Rig()
  private var last: [Part]
  private var lastVelocity = [Vec3](repeating: .zero, count: Rig.limbCount)
  private let hammerRest: Float
  private let stoneRest: Vec3
  /// Counts down after a strike may have been cut short.
  private var strikeSteps = 0

  /// Since the mood changed.
  private var moodSteps = 0

  /// The furthest a limb gets within 1/120 s. Nothing is left out, so this one also sees a strike that jumps.
  private(set) var move: Float = 0
  /// In units per second, hammer strikes aside, and how much that changes within 1/120 s.
  private(set) var speed: Float = 0
  private(set) var jolt: Float = 0
  /// How far the hammer stone moves without a closed hand around it.
  private(set) var looseHammer: Float = 0
  /// How deep a limb goes into the shell, past the part of its upper stone that joins them.
  private(set) var depth: Float = 0
  /// How far the leg behind the body sticks out above the shell, as the camera sees it, within 3 s of a new mood.
  /// Once he has settled in his worry a hint of it may show.
  private(set) var horn: Float = 0
  /// How far out to the side a fingertip gets in the picture: 1 is the edge at 384 by 340.
  private(set) var side: Float = 0
  /// Whether the hammer hit the work stone in the last step, which makes that jump.
  private(set) var hasStruck = false

  init() {
    last = rig.parts()
    hammerRest = last[LimbWatch.hammer].position.y
    stoneRest = last[Rig.workStonePart].position
  }

  mutating func show(_ mood: Mood, steps: Int) {
    if mood != rig.mood { moodSteps = 0 }
    rig.setMood(mood)
    for _ in 0..<steps { step() }
  }

  mutating func show(_ mood: Mood, seconds: Float) {
    show(mood, steps: Int(seconds * Rig.stepsPerSecond))
  }

  /// How many seconds it takes until his right hand has come to rest beside the shell's crown, and how far the feet
  /// and the other hand slide until then and for two rounds of beckoning.
  mutating func raiseHand() -> (time: Float, slide: Float) {
    let before = last
    var (arrival, slide) = (Float.infinity, Float(0))
    for step in 1...1600 {
      show(.waiting, steps: 1)
      let isUp = last[LimbWatch.knuckle(0)].position.y > last[0].position.y + 0.45
      if isUp && length(lastVelocity[0]) < 0.3 { arrival = min(arrival, Float(step) / Rig.stepsPerSecond) }
      for limb in 1..<Rig.limbCount {
        let knuckle = LimbWatch.knuckle(limb)
        slide = max(slide, distance(last[knuckle].position, before[knuckle].position))
      }
    }
    return (arrival, slide)
  }

  /// How many seconds of work it takes him to strike.
  mutating func timeToStrike() -> Float {
    var steps = 0
    repeat {
      show(.working, steps: 1)
      steps += 1
    } while !hasStruck && steps < 1200
    return Float(steps) / Rig.stepsPerSecond
  }

  /// How many seconds it takes a happy Rocky until both hands are up, high above the shell.
  mutating func timeToCheer() -> Float {
    var steps = 0
    repeat {
      show(.happy, steps: 1)
      steps += 1
    } while min(last[LimbWatch.knuckle(0)].position.y, last[LimbWatch.knuckle(1)].position.y) < 2 && steps < 1200
    return Float(steps) / Rig.stepsPerSecond
  }

  private mutating func step() {
    rig.advance(steps: 1)
    let parts = rig.parts()
    guard parts.allSatisfy({ $0.isFinite }) else {
      move = .infinity
      return
    }
    let hammer = parts[LimbWatch.hammer].position
    let isLifted = hammer.y > hammerRest + 0.05
    strikeSteps = rig.mood == .working && isLifted ? 40 : max(0, strikeSteps - 1)
    for limb in 0..<Rig.limbCount {
      let knuckle = LimbWatch.knuckle(limb)
      let way = parts[knuckle].position - last[knuckle].position
      let velocity = way * Rig.stepsPerSecond
      move = max(move, length(way))
      if limb > 0 || strikeSteps == 0 {
        speed = max(speed, length(velocity))
        jolt = max(jolt, distance(velocity, lastVelocity[limb]))
      }
      lastVelocity[limb] = velocity
    }

    // Three fingertips far apart make an open hand.
    let tips = LimbWatch.fingertips.map { parts[$0].position }
    let middle = (tips[0] + tips[1] + tips[2]) / 3
    let isClosed = distance(tips[0], middle) < 0.175
    let isNear = distance(parts[LimbWatch.knuckle(0)].position, hammer) < 0.32
    if !(isClosed && isNear) { looseHammer += distance(hammer, last[LimbWatch.hammer].position) }
    // A stone in his hand moves too, but it does not start with a jerk.
    let (stone, before) = (parts[Rig.workStonePart].position, last[Rig.workStonePart].position)
    hasStruck = distance(stone, before) > 0.004 && distance(before, stoneRest) < 0.002
    last = parts
    moodSteps += 1
    if moodSteps % 4 == 0 { lookAtShell(parts) }
  }

  private mutating func lookAtShell(_ parts: [Part]) {
    let shell = ShellSpace(position: parts[0].position, rotation: parts[0].rotation)
    for part in parts where (0..<Rig.limbCount).contains(part.limb) {
      let (half, axes) = (stoneHalfSizes[part.mesh], part.rotation.columns)
      if part.mesh >= MeshSlot.farFinger {
        let tip = part.position + axes.1 * half.y - Camera.eye
        let edge = dot(tip, Camera.forward) * tan(Camera.fieldOfView / 2) * 384 / 340
        side = max(side, abs(dot(tip, Camera.right)) / edge)
      }
      let isUpper = part.mesh < MeshSlot.lowerLimb
      // The stones are broken off at both ends.
      for slice in stride(from: isUpper ? LimbWatch.joinedPart : -0.9, through: 0.91, by: 0.2) {
        let middle = part.position + axes.1 * half.y * slice
        let across = (axes.0 * half.x, axes.2 * half.z)
        depth = max(depth, shell.depth(of: middle, across: across))
        guard part.limb == Rig.rearLimb && part.mesh < MeshSlot.knuckle && moodSteps < 360 else { continue }
        for corner in 0..<8 {
          let angle = Float(corner) * .pi / 4
          horn = max(horn, shell.rise(of: middle + across.0 * cos(angle) + across.1 * sin(angle)))
        }
      }
    }
  }
}

extension Part {
  fileprivate var isFinite: Bool {
    let r = rotation
    return (position + r.columns.0 + r.columns.1 + r.columns.2).sum().isFinite
  }
}

/// Prints how he gets from one mood to another. See `LimbWatch`; `reaction` is how far his fastest stone gets
/// within 0.1 s of a new mood, compared to where it would be without. `first-strike` is the time from a happy
/// Rocky to his first hammer strike, and `late-strike` the longest he takes after an interruption. `limb-in-shell`
/// is how deep a limb gets into the shell, and `raised-in-shell` the same on the way out of waiting. `horn` is how
/// far his rear knee shows above the shell, `sway-horn` the same from other times of his slow sway, and
/// `hasty-horn` when he is interrupted halfway. `picture-side` is how close a hand gets to the picture's edge,
/// which is 1. `hand-up` and `other-limbs` tell how he gets from idle to waiting. `early-cheer` and `late-cheer` are
/// the shortest and the longest time from work to raised hands.
private func printTransitions() {
  var (move, speed, jolt, looseHammer) = (Float(0), Float(0), Float(0), Float(0))
  var (depth, horn, side) = (Float(0), Float(0), Float(0))
  func add(_ watch: LimbWatch) {
    move = max(move, watch.move)
    speed = max(speed, watch.speed)
    jolt = max(jolt, watch.jolt)
    looseHammer = max(looseHammer, watch.looseHammer)
    depth = max(depth, watch.depth)
    horn = max(horn, watch.horn)
    side = max(side, watch.side)
  }
  var reaction = Float.infinity
  for stay in [4.0, 1.7, 0.6] as [Float] {
    for from in Mood.allCases {
      var before = LimbWatch()
      before.show(from, seconds: stay)
      var unchanged = before.rig
      unchanged.advance(steps: Int(0.1 * Rig.stepsPerSecond))
      for to in Mood.allCases where to != from {
        var watch = before
        watch.show(to, seconds: 0.1)
        let moves = zip(watch.rig.parts(), unchanged.parts()).map { distance($0.position, $1.position) }
        reaction = min(reaction, moves.max()!)
        watch.show(to, seconds: 2.4)
        add(watch)
      }
    }
  }
  // Every mood into every other one, after every length of time, as long as it takes him to settle. He sways
  // slowly and never repeats that, so all of it once more from other times. The runs share nothing.
  let starts = ([0, 13, 41, 215] as [Float]).flatMap { idle in Mood.allCases.map { (idle: idle, from: $0) } }
  var runs = [[LimbWatch]](repeating: [], count: starts.count)
  runs.withUnsafeMutableBufferPointer { runs in
    nonisolated(unsafe) let runs = runs
    DispatchQueue.concurrentPerform(iterations: starts.count) { i in
      var before = LimbWatch()
      before.show(.idle, seconds: starts[i].idle)
      for _ in 0..<40 {
        before.show(starts[i].from, steps: 13)
        for to in Mood.allCases where to != starts[i].from {
          var watch = before
          watch.show(to, seconds: 2.6)
          runs[i].append(watch)
        }
      }
    }
  }
  var (raisedDepth, swayHorn) = (Float(0), Float(0))
  for (start, watches) in zip(starts, runs) {
    let lastHorn = horn
    for watch in watches {
      add(watch)
      if start.from == .waiting { raisedDepth = max(raisedDepth, watch.depth) }
      if start.idle > 0 { swayHorn = max(swayHorn, watch.horn) }
    }
    if start.idle > 0 { horn = lastHorn }
  }
  // From here on he is interrupted halfway, and then a little more may show.
  let calmHorn = horn
  horn = 0
  // Moods that change faster than he can follow.
  for pause in [0.2, 0.35, 0.7, 1.1] as [Float] {
    var watch = LimbWatch()
    for i in 0..<200 { watch.show(Mood.allCases[(i * 7 + i / 5) % Mood.allCases.count], seconds: pause) }
    add(watch)
  }

  // Another mood that comes and goes, at every moment of a strike and then for every length of time.
  var lateStrike: Float = 0
  for mood in Mood.allCases {
    var settled = LimbWatch()
    settled.show(mood, seconds: 3)
    for other in Mood.allCases where other != mood {
      var away = settled
      for steps in 0..<200 {
        away.show(steps < 100 ? mood : other, steps: 1)
        var watch = away
        if steps < 100 { watch.show(other, steps: steps % 3) }
        if mood == .working { lateStrike = max(lateStrike, watch.timeToStrike()) }
        if mood != .working { watch.show(mood, seconds: 0.5) }
        add(watch)
      }
    }
  }

  var happy = LimbWatch()
  happy.show(.happy, seconds: 1.8)
  var idle = LimbWatch()
  idle.show(.idle, seconds: 4)
  let raised = idle.raiseHand()
  // Good news at any moment of his work.
  var working = LimbWatch()
  working.show(.working, seconds: 3)
  var cheers: [Float] = []
  for _ in 0..<160 {
    working.show(.working, steps: 6)
    var watch = working
    cheers.append(watch.timeToCheer())
  }
  let results = [
    ("limb-step", move), ("limb-speed", speed), ("limb-jolt", jolt), ("reaction", reaction),
    ("first-strike", happy.timeToStrike()), ("late-strike", lateStrike), ("loose-hammer", looseHammer),
    ("limb-in-shell", depth), ("raised-in-shell", raisedDepth), ("horn", calmHorn),
    ("sway-horn", swayHorn), ("hasty-horn", horn),
    ("picture-side", side), ("hand-up", raised.time), ("other-limbs", raised.slide),
    ("early-cheer", cheers.min()!), ("late-cheer", cheers.max()!),
  ]
  for (name, value) in results { print(name, String(format: "%.3f", value)) }
}

import Foundation
import simd

/// Rocky's body in motion: five equal limbs, any of them a foot or a hand. Springs carry the body over planted
/// feet; a limb that leaves the ground makes a planned trip, slow to start and slow to stop, as heavy stone does.
/// It only decides where every stone is; `Tracer` draws them.

/// What the session is doing, by the names the pane sends. Work comes in four kinds.
enum Mood: String, CaseIterable {
  case idle, done, thinking, worry, nod, happy, waiting
  /// The turn was broken off, and it is the other one's turn. And: a step failed, but he goes on by himself.
  case stopped, stumble
  case read = "working read"
  case search = "working search"
  case edit = "working edit"
  case run = "working run"

  /// Work of an unknown kind, or of none, looks like a command that runs.
  init?(name: String) {
    if let mood = Mood(rawValue: name) {
      self = mood
    } else if name.split(separator: " ").first == "working" {
      self = .run
    } else {
      return nil
    }
  }

  var isWork: Bool {
    switch self {
    case .read, .search, .edit, .run: true
    case .idle, .done, .thinking, .worry, .nod, .happy, .waiting, .stopped, .stumble: false
    }
  }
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
  static let partCount = workStonePart + 1 + chipCount + litterCount
  /// Where the two loose stones are in `parts()`.
  static let hammerPart = 1 + limbCount * (3 + 2 * fingerCount)
  static let workStonePart = hammerPart + 1
  /// Where the old chips are.
  static let litterParts = workStonePart + 1 + chipCount..<partCount
  /// How many chips fly off when a blow changes the work stone's shape.
  private static let chipCount = 4
  /// How many old chips lie on the ground beside the work stone.
  private static let litterCount = 6
  static let stepsPerSecond: Float = 120

  private static let stepLength: Float = 1 / stepsPerSecond
  private static let upperLength: Float = 0.66
  private static let lowerLength: Float = 1.00
  private static let wristHeight: Float = 0.30
  /// A hand that comes down hard gives a little, but no trip goes deeper than this.
  private static let lowestWrist: Float = 0.24
  private static let hipRadius: Float = 0.42
  private static let hipHeight: Float = 0.30
  static let standHeight: Float = 1.30
  private static let stanceRadius: Float = 1.10
  private static let gravity: Float = 9.0
  /// How hard the legs push him off the ground.
  private static let pushStrength: Float = 10
  /// Where the hammer stone stands when nobody holds it, a little in the ground, and where the hand is when it picks
  /// it up. The stone is long enough to stick out of the fist.
  fileprivate static let hammerRest = Vec3(0.60, 0.145, 1.22)
  private static let hammerReach: Float = 0.30
  private static let hammerGrip = hammerRest - normalize(hammerDirection) * hammerReach
  private static let hammerRestRotation = rotation(yaw: 0.4, pitch: 0, roll: 0)
  /// Where the middle of the work stone is, as long as he does not lift it.
  static let workPlace = Vec3(-0.05, 0.145, 1.26)
  /// The rough stone is round below, so it lies deeper in the ground than the carved ones, which have flat feet.
  private static let roughSink: Float = 0.030
  private static let hammerDirection = Vec3(0, -1, 0.08)
  /// After how many hard blows the work stone gets to its next stage.
  private static let stageBlows = [2, 5, 9, 14, 20]
  /// From this stage on it has a front, which faces the camera unless he is just turning it.
  private static let firstFrontStage = 2
  /// From here on the stone is worth a real hop.
  private static let fullCheerStage = 3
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
  /// How far the stone is turned when he holds it in front of him: a fifth of a turn, so the hand is beside it.
  private static let heldRoll: Float = 0.4 * .pi
  /// How he takes the stone off the ground, at every stage: so that the hand is below it when it is high up, see
  /// `StarPose.grips`. On the ground that is three fifths of a turn back.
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
  /// How the stone in his hand leans back and turns aside high up, into the
  /// light that comes from the upper left.
  private static let (showLean, showYaw): (Float, Float) = (0.32, -0.12)
  private static let showCurl: Float = 0.50
  /// How much more than that each finger is curled.
  private static let showFingers = Vec3(0.01, -0.26, 0.22)
  /// Where the middle of the star is when he shows it.
  private static let showPlace = Vec3(-0.87, 2.33, 0.85)
  /// How it lies on top of his shell when he is finished, like the last stone of a cairn, in the shell's own
  /// coordinates. While it is a lump it lies on its broadest side, wide and low: upright it would look like a head.
  /// From the third stage on it stands and shows its front. The crown is almost flat there, and every stage lies in
  /// it a little. The rough one is round below, so it is bedded in deeper, and shows its flat top. The other two are
  /// turned so that the hand holds them from behind: from the front its forearm would hide them.
  private static let perches: [(place: Vec3, turn: float3x3)] =
    [
      (Vec3(0, 0.730, 0.10), rotation(yaw: -0.12, pitch: 0, roll: 0.07)),
      (Vec3(0, 0.787, 0.10), rotation(yaw: -2.35, pitch: 1.60, roll: 0)),
      (Vec3(0, 0.755, 0.10), rotation(yaw: -2.35, pitch: 1.60, roll: 0)),
    ] + Array(repeating: (Vec3(0, 0.811, 0.10), matrix_identity_float3x3), count: 3)
  /// The same when he holds it close in front of him to look at it.
  private static let closePlace = Vec3(0.02, 0.78, 1.36)
  /// Where the hand is with the stone behind his body, and which way it points there.
  private static let behindPlace = Vec3(-0.605, 0.78, -0.44)
  private static let behindDirection = normalize(Vec3(0.66, 0.34, -0.67))
  /// Where the hand of a thinking Rocky is, in the shell's own coordinates: at its lower front edge, like a hand on a
  /// chin, with the dark underside behind it.
  private static let chinPlace = Vec3(0.175, -0.308, 1.116)
  private static let chinStroke = Vec3(-0.08, 0.02, 0.02)
  private static let chinDirection = Vec3(-0.372, 0.647, -0.657)
  /// The curl of a hand that is open around the hammer stone, and of one that holds it.
  private static let openHand: Float = 0.12
  private static let closedHand: Float = 0.42
  private static let fist: Float = 1.15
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
    case low, hanging, close, perch, feel, sift, palm, fold, recoil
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
    /// How long it waits first, for the other arm to get out of its way. What it still moves runs out meanwhile.
    var delay: Float = 0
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
    /// Off at once and at one speed, and not slow at both ends: he starts back.
    var isSudden = false
    /// How fast the hand turns on the way.
    var turn: Float = 5.5

    var progress: Float { clamp((elapsed - delay) / duration, 0, 1) }
    var isOver: Bool { elapsed - delay >= duration * (overshoot > 0 ? 1.3 : 1) }

    /// Where the limb is by now, on its way to a goal that may move.
    func position(toward goal: Vec3) -> Vec3 {
      let progress = powf(progress, fall)
      let ease = isSudden ? Rig.steady : Rig.ease
      let along = ease(
        clamp((progress - sideways.lowerBound) / (sideways.upperBound - sideways.lowerBound), 0, 1))
      let way = goal - from
      var place = from + way * Vec3(along, ease(progress), along)
      place.y += lift * Rig.bump(progress)
      place += bow * Rig.bump(progress)
      place += normalize(way + Vec3(0, 1e-4, 0)) * overshoot * Rig.bump(((elapsed - delay) / duration - 0.7) / 0.6)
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
    /// Where the wrist really was in the last step, no further away than the arm is long, and how fast.
    var end = Vec3.zero
    var endVelocity = Vec3.zero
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

    /// The hand is up at his side, or on its way down from there.
    var isRaised = false
    /// The same, and it comes from out at his side, where he asks something.
    var isOut = false

    var isPlanted: Bool { if case .planted = mode { true } else { false } }

    /// At its goal, though it may still swing there a little.
    var hasArrived: Bool {
      switch mode {
      case .planted, .unloading: false
      case .travelling(let trip): trip.progress >= 1
      case .holding: true
      }
    }
    /// How far it is on its way to its goal, from 0 to 1.
    var tripProgress: Float {
      switch mode {
      case .planted, .unloading: 0
      case .travelling(let trip): trip.progress
      case .holding: 1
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
    static let first = Blow(top: 0.59, raise: 0.37, hang: 0.03, fall: 0.24)

    /// A light tap on a stone that is finished. He takes aim for a while.
    static func tap(pace: Float) -> Blow {
      let top = mix(0.36, 0.46, pace)
      return Blow(top: top, raise: 0.45, hang: mix(0.35, 0.90, pace), fall: 0.30 * top.squareRoot())
    }

    /// A high swing takes its time, and even the shortest one is not hurried. `pace` is from 0 to 1.
    init(pace: Float) {
      top = mix(0.93, 1, pace)
      raise = 0.54 + 0.11 * pace
      hang = 0.03 + 0.10 * pace
      fall = 0.315 * top.squareRoot()
    }

    init(top: Float, raise: Float, hang: Float, fall: Float) {
      (self.top, self.raise, self.hang, self.fall) = (top, raise, hang, fall)
    }

    /// Exactly on a step, so that the last one before the stone is not a short one.
    var contact: Float { ((raise + hang + fall) * Rig.stepsPerSecond).rounded() / Rig.stepsPerSecond }
    /// Hard enough to break something off.
    var isHard: Bool { top > 0.8 }
  }

  /// The last one he was told.
  private(set) var mood = Mood.idle
  /// The kind of work he shows, and for how long. He finishes what he is at before he turns to another kind.
  private(set) var kind = Mood.run
  private var kindTime: Float = 0
  private static let shortestKind: Float = 1.5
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
    /// Dropped from higher up.
    case falling(Fall)
  }
  /// The way of the dropped hammer from the hand to the ground beside him. It lands on its edge, tips over and
  /// comes to rest on its side.
  private struct Fall {
    var from: Vec3
    var velocity: Vec3
    var rotation: float3x3
    /// Until it hits the ground.
    var duration: Float
    var elapsed: Float = 0
  }
  /// How it leans when it hits the ground, how long it takes until it lies, and how long it rocks there.
  private static let landingLean: Float = 0.45
  private static let (tipTime, rockTime): (Float, Float) = (0.30, 0.22)
  /// The hammer is coming down on the stone, or this blow has hit already.
  private var (isLanding, hasLanded) = (false, false)
  /// From 0 to 1, how much the swing leads the hand itself, without its weight.
  private var handDrive: Float = 0
  private var hammer = Hammer.onGround
  private var hammerPosition = Rig.hammerRest
  private var hammerRotation = Rig.hammerRestRotation
  /// The hammer is in his hand, and how far it was from its usual place there when he took it.
  private var isTaken = false
  private var gripOffset = Vec3.zero
  /// How much the hammer was turned from the usual when he took it, and how much of that is left.
  private var gripTurn = simd_quatf(matrix_identity_float3x3)
  private var gripLeft: Float = 1
  /// How the hammer is turned in the hand that takes it from where it stands.
  private static let hammerHold: float3x3 = {
    let direction = normalize(hammerDirection)
    return basis(along: direction, side: hammerSide(along: direction)).transpose * hammerRestRotation
  }()
  /// 0 while the hammer follows the hand, 1 when it lies in its place again.
  private var hammerSeat: Float = 0
  private var beat: Float = 0
  private var strikesLeft = 3
  private var blow = Blow.first
  /// The hand is still a little above the stone from the last blow, and how high that is.
  private var hasRebound = false
  private static let rebound: Float = 0.055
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
    blows == Rig.stageBlows[Rig.firstFrontStage - 1] - 1 && abs(workTurn) > 0.01
  }
  private(set) var impact: Float = 0
  /// Edits: he has struck once since he began, so another kind of work may come.
  private var hasStruck = false

  // The other kinds of work: small gestures with uneven pauses.
  /// How long the current gesture takes already; negative before it starts.
  private var gestureTime: Float = -1
  private var gesture = 0
  /// Where the sifting hand comes from and goes to, seen from above.
  private var sift: (from: Vec3, start: Vec3, end: Vec3) = (.zero, .zero, .zero)
  /// The old chips on the ground: where they lie and how they are turned.
  private var litter: [(place: Vec3, turn: Float)] = Rig.scatter

  /// A running command: how high the next knock starts, and how long he takes to get there.
  private var idleKnock: (top: Float, raise: Float) = (0.28, 2.0)

  // Nod: he offers the stone on his palm, and for how long it has been there.
  private var isOffering = false
  private var offerTime: Float = 0
  /// He was reading, and goes on with it afterward: the stone stays in his hand.
  private var staysInHand = false
  /// Search: how long he waits until the next push.
  private var nextPush: Float = 0

  // The work stone gets smaller blow by blow. Once he has shown a carved one, he takes a new one for the next work.
  /// Hard blows since it was fresh.
  private var blows = 0
  private var stage: Int { Rig.stageBlows.lastIndex { $0 <= blows }.map { $0 + 1 } ?? 0 }
  /// He has shown it in peace: the next work needs a fresh one.
  private var isShown = false
  /// For how long he has held it high, and how long is enough. When work calls him down, that does not count.
  private var showTime: Float = 0
  private static let shownAfter: Float = 1
  private static let farthestFront: Float = 1.75
  private static let turnsFrom: Float = -0.84
  /// What the left hand does with the work stone, other than holding it for the hammer.
  private enum Errand {
    case none
    /// The stone is on the ground: he turns its front back before he lets go of it.
    case turningBack
    /// He takes hold of it to lift it, or to bring it away.
    case takingUp, takingAway
    /// It is in his hand: on the way up and there, in front of him, behind him, and on the way to its place.
    case lifting, holding, hiding
    case settingDown
    /// On the way onto his shell, and he reaches for it there.
    case settingUp, fetching
    /// It stands, and the hand opens around it: for how long already.
    case lettingGo(Float)
  }
  private var errand = Errand.none
  /// The stone stands on his shell, and no hand holds it.
  private(set) var isPerched = false
  /// The left hand is at the top of his shell, or on its way down from there.
  private var isAboveShell = false
  /// How far the stone in his hand is turned the way it lies on his shell: 1 is all the way.
  private var shellLean = Spring()
  /// Which place `stoneSeat` is about. It stays the same until the stone has left that place.
  private var seatsOnShell = false
  /// How a hand holds the stone, seen from the stone as it stands in its place: how the hand is turned, and where the
  /// wrist is.
  private struct Hold {
    var hand: float3x3
    var wrist: Vec3
  }
  /// The work stone's place and turn when it is in the hand, and how he took it.
  private var stonePosition = Rig.workPlace - Vec3(0, Rig.roughSink, 0)
  private var stoneRotation = matrix_identity_float3x3
  private var stoneGrip: Hold?
  /// 0 while the stone follows the hand, 1 when it stands in its place again.
  private var stoneSeat: Float = 0
  /// How high above its place on his shell he brings it, before it goes down there.
  private var clearance = Spring(position: 0.02)
  /// Where the hand was when it let go, seen from where it holds the stone otherwise. It gets there softly.
  private var releaseOffset = Vec3.zero
  private var release = Spring()
  /// He took it for lifting, and can go on to hold it in any other way.
  private var isLiftGrip = false
  /// How far the stone is turned in the picture's plane, how far it leans back and turns aside, and how far the hand
  /// is on its way behind his body.
  private var stoneRoll = Spring()
  private var stoneLean = Spring()
  private var stoneYaw = Spring()
  private var hiding = Spring()
  private var slack = Spring()
  /// How much deeper in the ground its place is, as long as it is rough.
  private var sink = Spring(position: Rig.roughSink)
  /// From 0, how he holds the stone for the hammer, to 1, how he holds it to lift it.
  private var regrip = Spring()
  /// When the last chips flew, and at which stage.
  private var chipStart: Float = -99
  private var chipKey: Int32 = 0
  private var chipRandom: Random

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
  /// How much there is to cheer about: a piece of work, which he lifts and puts on his shell, or a new star.
  private enum Cheer { case proud, full }
  private var cheer = Cheer.full
  /// The stage of the stone that he cheered about last, or showed. A fresh stone begins at 0 again.
  private var cheeredStage = 0
  /// How long he shows the star he holds up.
  private static let showEnd: Float = 2.5
  /// Good news: the stone is on his shell, so that is done. Before that he stops above it, for how long already.
  private var hasPresented = false
  private var proudTime: Float = 0
  private static let (proudStop, proudHeight): (Float, Float) = (0.38, 0.13)

  // Waiting: since both hands arrived or since he shrugged last, and when he does it again.
  private var shrugTime: Float = 0
  private var shrugPause: Float = 7

  /// The chips have a seed of their own: they fly another way every time without changing how he moves.
  init(seed: UInt32 = 7, chipSeed: UInt32 = 7) {
    random = Random(state: seed | 1)
    chipRandom = Random(state: chipSeed | 1)
    variation = Random(state: seed &* 0x9E37_79B9 | 1)
    body.y.position = Rig.standHeight
    nextFidget = random.between(Rig.fidgetPause)
    limbs = (0..<Rig.limbCount).map { Limb(wrist: Rig.home($0, radius: Rig.stanceRadius)) }
    orientLimbs(dt: Rig.stepLength)
  }

  mutating func setMood(_ newMood: Mood) {
    guard newMood != mood else { return }
    let wasWork = mood.isWork
    mood = newMood
    if wasWork && newMood.isWork {
      if kindTime == 0 { kind = newMood }  // nobody has seen the other one
      return
    }
    if newMood.isWork { kind = newMood }
    kindTime = 0
    startOver()
    moodTime = 0
    nextFidget = time + random.between(Rig.fidgetPause)
    nextSign = time + random.between(1.2...2)
    signStart = -9
    cheerTime = 0
    shrugTime = 0
    (offerTime, proudTime, hasPresented) = (0, 0, false)
    // Good news can be back before he has moved: he cannot crouch for it with the stone up there.
    if case .lifting = errand { errand = .settingDown }
    if case .airborne = hop { return }  // what goes up lands first
    hop = .over
    if newMood == .happy {
      cheer = stage > cheeredStage && stage >= Rig.fullCheerStage ? .full : .proud
      if cheer == .full { hop = .crouching(0) }
    }
  }

  /// Forgets what he was in the middle of.
  private mutating func startOver() {
    isNewMood = true
    beat = 0
    strikesLeft = mustTurnHome ? 0 : 3
    (hasStruck, hasRebound) = (false, false)
    gestureTime = -0.4
    // He may have been turning the stone.
    if stage < Rig.firstFrontStage {
      workTurnBase = workTurn
      holdTurn = 0
      homeward = Spring()
    }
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
    (isLanding, handDrive) = (false, 0)
    let lastWiggles = limbs.map(\.wiggle)
    for i in limbs.indices {
      limbs[i].reach = nil
      limbs[i].wiggle = .zero
    }
    switch mood {
    case .idle: idle(&target)
    case .done: present(&target)
    case .thinking: think(&target)
    case .read, .search, .edit, .run: work(&target, dt)
    case .nod: nod(&target, dt)
    case .worry: worry(&target)
    case .stopped: rest(&target)
    case .stumble: stumble(&target)
    case .happy: celebrate(&target)
    case .waiting: shrug(&target, dt)
    }
    // Whatever comes next, his knees give a little first: he has noticed.
    if moodTime < 0.15 && mood != .nod && mood != .stumble { target.y -= 0.13 }
    if !needsHammer { putHammerDown(&target, dt) }
    tendStone(&target, dt)
    if [.worry, .stopped, .stumble].contains(mood) {
      // He sinks no lower than the leg behind him allows. Once it stands well, a hint of it may show.
      target.y += (mood == .stumble ? 3 : 1.5) * max(0, rearKneeRise - (mood == .worry ? 0.04 * smoothstep(2, 4, moodTime) : 0))
    }
    bridgeWiggles(from: lastWiggles, dt)
    leanAwayFromLiftedLimbs(&target)

    moveBody(to: target, isHopping: hopUp(dt), dt)
    impact *= exp(-dt * 28)
    moveLimbs(stanceRadius: target.stanceRadius, dt)
    orientLimbs(dt: dt)
    moveHammer(dt)
    land()
    moveStone(dt)
    moveLitter()
  }

  /// Starts the clock again. The slow drift jumps to another place, and the springs hide that.
  private mutating func rewindClock() {
    nextFidget -= time
    fidgetStart -= time
    nextSign -= time
    signStart -= time
    chipStart -= time
    pushedAt -= time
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
    // A finished stone comes down from his shell first: that is over.
    guard !isPerched && stoneGrip == nil else { return }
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

  /// One of the four kinds of work. The kinds can change faster than he does: he finishes his gesture, stays with a
  /// kind for a while, and then turns to the latest one.
  private mutating func work(_ target: inout Target, _ dt: Float) {
    if mood != kind && kindTime >= Rig.shortestKind && !isInGesture {
      kind = mood
      kindTime = 0
      startOver()
    }
    kindTime += dt
    switch kind {
    case .read: read(&target, dt)
    case .search: search(&target, dt)
    case .edit: edit(&target, dt)
    default: senseCommand(&target, dt)
    }
  }

  private var isInGesture: Bool {
    switch kind {
    case .edit: return isStoneComing && !(hasStruck && beat == 0)
    case .read:
      if case .takingUp = errand { return true }
      return gestureTime >= 0
    default: return gestureTime >= 0
    }
  }

  /// Hammering holds it, and so does waiting for a command. For a nod he keeps what he has in his hand.
  private var needsHammer: Bool {
    switch mood {
    case .nod:
      // With the stone on his shell there is nothing to knock on.
      if case .held = hammer { !isPerched || moodTime < Rig.nodTime } else { false }
    default: mood.isWork && (kind == .edit || kind == .run)
    }
  }

  /// Where the hammer hits the stone, as the place of the hand.
  private var strikePlace: Vec3 { Rig.strikePlace - Vec3(0, sink.position, 0) }
  private static let strikePlace = Vec3(0.03, 0.79, 1.22)
  /// The hammer at rest: low beside the stone, with its end just off the ground.
  private var hammerLow: Reach {
    Reach(
      goal: .low, position: Vec3(0.75, 0.90, 1.20) + Vec3(0.01 * drift(0.3, 7), 0.012 * breath, 0),
      direction: Vec3(-1, -0.30, 0.25), curl: 0.5, travelCurl: 0.5)
  }

  /// An edit. The left hand holds a stone to the ground and the right one strikes it. After a few blows he turns
  /// the stone and looks at it.
  private mutating func edit(_ target: inout Target, _ dt: Float) {
    target.pitch += 0.15
    target.z += 0.10
    target.y -= 0.07
    target.x += 0.03
    var holdCurl = Rig.holdCurl
    if case .held = hammer {
      // Out of his worry he gets up first. A blow that he has begun he finishes, however low it brings him.
      let isWaiting = !isStoneComing || beat == 0 && body.y.position < Rig.standHeight - 0.25
      if !isWaiting { beat += dt }
      let isStriking = strikesLeft > 0 && !isWaiting
      if isWaiting {
        limbs[0].reach = hammerLow
      } else {
        let raised = isStriking ? strike(&target, dt) : inspect(&target, &holdCurl)
        limbs[0].reach = swing(height: raised, goal: isStriking ? .strike : .look)
      }
    } else {
      reachForHammer()
    }
    limbs[1].reach = holdStone(curl: holdCurl)
  }
  /// The hand with the hammer on its way from the stone, at 0, to the top of a swing, at 1. The hammer swings toward
  /// the viewer and up, until it stands upright above his shoulder, clear of his body. The elbow is out at the side.
  private func swing(height: Float, goal: Goal) -> Reach {
    Rig.swing(height: height, goal: goal, from: strikePlace)
  }
  private static func swing(height: Float, goal: Goal, from strikePlace: Vec3) -> Reach {
    // Close to the stone the way is steep, and further up it goes back over the shoulder.
    let left = 1 - height * height
    let back = 1 - left * left
    let position = mix(strikePlace, Vec3(0.50, 1.50, 1.22), t: height) + Rig.swingBack * back
    let tilt = 0.07 + 3.0 * smoothstep(-0.1, 1.05, height)
    return Reach(
      goal: goal, position: position + Vec3(0.10, 0, 0.12) * Rig.bump(height),
      direction: Vec3(-0.20, -cos(tilt), sin(tilt)), curl: 0.5, travelCurl: 0.5)
  }
  private static let swingBack = Vec3(0.10, 0.46, -0.50)
  /// How the hand is turned around the way it points. The hammer swings around this axis and never points along it. On
  /// the way up the hand rolls until the gap between two fingers is on the outside, for the hammer to lean into.
  private static func hammerSide(along direction: Vec3) -> Vec3 {
    let side = cross(normalize(Vec3(-0.80, 0.45, 0.40)), direction)
    return simd_quatf(angle: Rig.cockedRoll * cocked(direction), axis: direction).act(side)
  }
  /// From 0 to 1, how far he has cocked the hammer for a blow, by where the hand points. At the top the hammer leans
  /// back over his shoulder, out of the line of the forearm, and as soon as the blow comes down it tips forward.
  private static func cocked(_ direction: Vec3) -> Float { 1 - smoothstep(0.1, 1.9, acos(clamp(direction.y, -1, 1))) }
  private static let (cockedRoll, cockedLean, cockedSlide): (Float, Float, Float) = (1.00, 0.84, 0.085)

  /// A command runs, maybe for minutes: he knocks on the stone at an easy pace, never quite evenly. He lifts the hammer
  /// slowly and lets it drop, so something moves almost all the time, but nothing breaks off.
  private mutating func senseCommand(_ target: inout Target, _ dt: Float) {
    target.pitch += 0.12 + 0.03 * drift(0.23, 8)
    target.z += 0.08
    target.y -= 0.07
    target.x += 0.02 + 0.03 * drift(0.15, 9)
    target.yaw += 0.06 * drift(0.19, 10)
    target.roll += 0.03 * drift(0.27, 11)
    limbs[1].reach = holdStone(curl: Rig.holdCurl)
    guard case .held = hammer else {
      reachForHammer()
      return
    }
    guard isStoneComing else {
      limbs[0].reach = hammerLow
      return
    }
    if limbs[0].goal == .strike && limbs[0].hasArrived { gestureTime += dt }
    let contact = idleKnock.raise + 0.08 + Rig.idleFall
    let height: Float
    if gestureTime < contact {
      let fallen = clamp((gestureTime - contact) / Rig.idleFall + 1, 0, 1)
      let raised = Rig.steady(clamp(gestureTime / idleKnock.raise, 0, 1))
      height = mix(Rig.rebound, idleKnock.top, raised) * (1 - fallen * fallen)
    } else {
      height = Rig.rebound * smoothstep(0, 0.16, gestureTime - contact)
    }
    if gestureTime >= contact && gestureTime - dt < contact {
      impact = idleKnock.top
      body.y.velocity -= 0.10
      body.pitch.velocity += 0.06
      body.roll.velocity += 0.10
    }
    // His body goes along a little.
    target.y += 0.16 * height
    target.pitch -= 0.10 * height
    target.roll -= 0.10 * height
    limbs[0].reach = swing(height: height, goal: .strike)
    if gestureTime >= contact + 0.16 {
      idleKnock = (variation.between(0.25...0.32), variation.between(2.00...2.60))
      gestureTime = -variation.between(0.10...0.35)
    }
  }
  private static let idleFall: Float = 0.17

  /// He reads: the stone is in his left hand close in front of him, and he turns it slowly. The other hand is on it
  /// too, and now and then its fingers feel along it.
  private mutating func read(_ target: inout Target, _ dt: Float) {
    target.pitch += 0.13
    target.y -= 0.09
    target.z += 0.04
    target.roll += 0.03 * sin(kindTime * 0.8)
    guard case .holding = errand, limbs[1].goal == .close, limbs[1].hasArrived else {
      limbs[1].reach = holdStone(curl: Rig.holdCurl)
      return
    }
    // The hammer has to be out of the hand first.
    guard case .onGround = hammer else { return }
    if limbs[0].goal == .feel && limbs[0].hasArrived { gestureTime += dt }
    // Between two times it just rests there.
    let feeling = max(0, gestureTime)
    let along = 0.5 - 0.5 * cos(feeling * 2.6)
    let angle = mix(0.15, 1.15, along)
    limbs[0].reach = Reach(
      goal: .feel,
      position: stonePosition + Vec3(cos(angle) * 0.44, sin(angle) * 0.44, 0.03),
      direction: Vec3(-cos(angle), -sin(angle), -0.05), curl: 0.42, travelCurl: 0.25)
    for finger in 0..<Rig.fingerCount {
      limbs[0].wiggle[finger] = 0.10 * sin(feeling * 7 - Float(finger) * 1.9) * smoothstep(0, 0.3, feeling)
    }
    if gestureTime >= 2.42 { gestureTime = -variation.between(1.2...3.5) }
  }

  /// He searches: the stone stays on the ground under his left hand, and the right one sifts through the old chips
  /// beside it, with small pushes and pauses.
  private mutating func search(_ target: inout Target, _ dt: Float) {
    target.pitch += 0.17
    target.z += 0.15
    // Lower only when the stone is swapped: his upper arm would hide the forearm behind it.
    target.y -= 0.13 - 0.06 * hiding.position
    target.x += 0.05
    target.yaw -= 0.05
    limbs[1].reach = holdStone(curl: Rig.holdCurl)
    guard case .onGround = hammer else { return }
    let isThere = limbs[0].goal == .sift && limbs[0].hasArrived
    if isThere {
      gestureTime += dt
    } else if limbs[0].goal != .sift {
      planPush()
      sift.from = sift.start
      gestureTime = -0.05
    }
    // Over the chips to the next one, down behind it, a slow push, and up again to see what is there.
    let toStart = Rig.ease(clamp((gestureTime + 0.05) / 0.55, 0, 1))
    let push = Rig.ease(clamp((gestureTime - 0.55) / 0.75, 0, 1))
    let raised = Rig.ease(clamp((gestureTime - 1.30) / 0.45, 0, 1))
    var place = mix(mix(sift.from, sift.start, t: toStart), sift.end, t: push)
    place.y += 0.14 * raised
    place += Vec3(0.05, 0, -0.04) * raised
    limbs[0].reach = Reach(
      goal: .sift, position: place, direction: Vec3(0.02, -1, 0.10), curl: 0.62, travelCurl: 0.45)
    limbs[0].wiggle[gesture % Rig.fingerCount] = -0.25 * Rig.bump((gestureTime - 0.6) / 0.6)
    guard gestureTime >= 1.75 else { return }
    gestureTime = 1.75
    if nextPush <= 0 { nextPush = variation.between(0.10...1.1) }
    nextPush -= dt
    if nextPush <= 0 {
      planPush()
      sift.from = place
      gestureTime = -0.05
    }
  }

  /// Chooses a chip and from where he pushes it, mostly back toward the others.
  private mutating func planPush() {
    gesture = Int(variation.unit() * Float(Rig.nearChips)) % Rig.nearChips
    let chip = litter[gesture].place
    // From one side to the other: that shows best.
    let side: Float = chip.x > Rig.siftPlace.x ? 1 : -1
    let way = normalize(Vec3(-side, 0, clamp((Rig.siftPlace.z - chip.z) * 6, -0.5, 0.5) + variation.between(-0.2...0.2)))
    func inside(_ p: Vec3) -> Vec3 { Vec3(clamp(p.x, 0.12, 0.50), 0.30, clamp(p.z, 1.34, 1.52)) }
    (sift.start, sift.end) = (inside(chip - way * 0.24), inside(chip + way * variation.between(0.02...0.14)))
  }

  /// The hand pushes old chips aside where it touches the ground.
  private mutating func moveLitter() {
    guard limbs[0].goal == .sift, limbs[0].wrist.y < 0.34 else { return }
    for i in litter.indices {
      var away = litter[i].place - limbs[0].wrist
      away.y = 0
      let gap = length(away)
      guard gap < 0.17 && gap > 1e-3 else { continue }
      // Gently, also when the hand comes down on top of one.
      let step = min(0.17 - gap, 0.006)
      let place = litter[i].place + away / gap * step
      // They stay where the picture shows them, and off the stones.
      litter[i].place = Vec3(clamp(place.x, 0.14, 0.50), 0, clamp(place.z, 1.33, 1.54))
      litter[i].turn += step * (i % 2 == 0 ? 7 : -9)
    }
  }
  private static let siftPlace = Vec3(0.31, 0, 1.44)
  private static let scatter: [(place: Vec3, turn: Float)] = [
    (Vec3(0.18, 0, 1.37), 0.4), (Vec3(0.34, 0, 1.52), 2.1), (Vec3(0.24, 0, 1.47), 4.4), (Vec3(0.46, 0, 1.40), 3.2),
    // Two that jumped further away, where he does not search.
    (Vec3(0.06, 0, 1.57), 5.3), (Vec3(-0.42, 0, 1.56), 1.2),
  ]
  private static let nearChips = 4

  /// A step went well. He bends to the stone, rolls it onto his palm and holds it out in front of him, as tall as his
  /// legs get: that is a good piece. The hammer stands on the ground under his other hand. Then he puts the stone down
  /// and goes on with something small. A stone on his shell or behind him stays there.
  private mutating func nod(_ target: inout Target, _ dt: Float) {
    // He decides once: a stone that is on its way somewhere stays out of it.
    if moodTime < 1.5 * dt {
      switch errand {
      case .none, .turningBack, .takingUp, .takingAway, .lettingGo: isOffering = !isPerched
      case .holding: isOffering = true
      default: isOffering = false
      }
      staysInHand = errandIsHolding
    }
    if isOffering && limbs[1].goal == .palm && limbs[1].hasArrived { offerTime += dt }
    if offerTime >= Rig.offerEnd { isOffering = false }
    let isInHand = stoneGrip != nil && !errandIsHolding || isOffering
    if !isInHand && (offerTime > 0 || moodTime > Rig.nodTime) {
      calmDown(&target, dt)
    } else if case .held = hammer {
      limbs[0].reach = hammerDown
    }
    var tall = Rig.ease(clamp(moodTime / 0.15, 0, 1)) * (1 - Rig.ease(clamp((moodTime - Rig.nodTime) / 0.55, 0, 1)))
    if isOffering || offerTime > 0 {
      // The body goes with the stone, up and down.
      let raised = smoothstep(0.35, 0.80, stonePosition.y)
      if isOffering && stoneGrip == nil { target.y -= 0.14 }
      if isOffering && stoneGrip == nil { target.pitch += 0.09 }
      tall = isOffering && offerTime == 0 ? raised : raised * Float(isInHand ? 1 : 0)
    } else if stoneGrip != nil {
      tall = 0
    }
    if tall > 0 { target.frequency = 9 }
    target.y += 0.17 * tall
    // He does not pull up a hand that is on its way down.
    if stoneGrip == nil, limbs[0...1].contains(where: { $0.goal == .ground && !$0.isPlanted }) {
      target.y = min(target.y, Rig.standHeight + 0.03)
    }
    target.pitch -= 0.13 * tall
    target.z -= 0.06 * tall
  }
  /// What he does as long as nothing else comes.
  private mutating func calmDown(_ target: inout Target, _ dt: Float) {
    if case .holding = errand {
      read(&target, dt)
    } else if case .held = hammer {
      senseCommand(&target, dt)
    } else {
      // Soon and often: after good news nobody should think that he is stuck.
      nextFidget = min(nextFidget, max(time, fidgetStart + 4.5))
      idle(&target)
    }
  }
  /// How long he offers it, and how long he stands tall when there is no stone for that.
  private static let offerEnd: Float = 0.90
  private static let nodTime: Float = 1.15
  /// The hammer stands in its place, and he leans on it.
  private var hammerDown: Reach {
    Reach(
      goal: .hanging, position: Rig.hammerGrip, direction: Rig.hammerDirection, curl: Rig.closedHand,
      travelCurl: Rig.closedHand)
  }
  /// The stone on his palm in front of his shell. A carved front stands upright there.
  private func offerStone() -> Reach {
    Reach(
      goal: .palm,
      position: Rig.offerPlace + Vec3(0, 0.012 * breath, 0) + Rig.showWrist(roll: offerRoll, lean: Rig.showLean, yaw: 0),
      direction: Vec3(0, 1, 0), curl: Rig.holdCurl, travelCurl: Rig.holdCurl)
  }
  private static let offerPlace = Vec3(0.02, 1.18, 1.20)
  private var offerRoll: Float { stage >= Rig.firstFrontStage ? 0.8 * .pi : 2.25 }
  private var errandIsHolding: Bool { if case .holding = errand { true } else { false } }

  /// The answer is there: the stone goes on top of his shell, and he stands calmly under it.
  private mutating func present(_ target: inout Target) {
    if case .takingUp = errand {
      // Bends over to the stone to take it.
      target.pitch += 0.10
      target.z += 0.08
      target.y -= 0.05
    } else if case .settingUp = errand {
      // He makes himself level and a little lower for it, but first he stands tall when he is proud of it.
      let proud = mood == .happy ? smoothstep(0.03, 0.12, clearance.position) : 0
      // Lower with the stones his hand is highest on: at his full height it would leave the picture above the shell.
      let isStar = mood == .happy && stage >= Rig.fullCheerStage
      target.y += isStar ? mix(-0.18, -0.10, proud) : mix(-0.06, stage == 1 ? -0.02 : 0.02, proud)
      target.pitch -= 0.06 * proud
      target.roll += 0.04
    }
  }

  /// The left hand around the work stone in its place.
  private func holdStone(curl: Float) -> Reach {
    let around = Rig.rotation(yaw: holdTurn, pitch: 0, roll: 0)
    let offset = releaseOffset * release.position
    let lift = Rig.liftHolds[stage]
    let place = mix(
      Rig.holdPlace - normalize(Rig.holdPlace) * slack.position, lift.place, t: regrip.position)
    let direction = mix(normalize(Rig.holdDirection), lift.direction, t: regrip.position)
    let travelCurl = stoneGrip == nil ? 0.15 : curl
    if isPerched {
      let (stand, turn) = perchPlace
      return Reach(
        goal: .perch, position: stand + turn * around * place + offset, direction: turn * around * direction, curl: curl,
        travelCurl: travelCurl)
    }
    return Reach(
      goal: .workStone, position: stoneRest + joltOffset + around * place + offset, direction: around * direction,
      curl: curl, travelCurl: travelCurl)
  }

  /// Where the stone stands on his shell: it leans and sways with it.
  private var perchPlace: (position: Vec3, rotation: float3x3) {
    let (place, turn) = Rig.perches[stage]
    // Whichever way he left it on the ground, it lies the same way here.
    let straight = Rig.rotation(yaw: -workTurn, pitch: 0, roll: 0)
    return (
      Vec3(body.x.position, body.y.position, body.z.position) + bodyRotation * place, bodyRotation * turn * straight
    )
  }
  /// Where the stone lies between two blows, and how far a blow just moved it.
  var stoneRest: Vec3 { Rig.workPlace - Vec3(0, sink.position, 0) }
  private var joltOffset: Vec3 { Vec3(-0.026, 0.016, 0) * impact }

  var isHammerFalling: Bool { if case .falling = hammer { true } else { false } }

  private mutating func reachForHammer() {
    beat = 0
    hasRebound = false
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
    // One that he dropped he takes as soon as it is down, also when it still tips over.
    var isDown = true
    if case .falling(let fall) = hammer { isDown = fall.elapsed > fall.duration }
    if isDown, limbs[0].goal == .hammer, isClosed,
      distance(limbs[0].wrist, Rig.hammerGrip) < 0.01
    {
      hammer = .held
    }
  }

  /// A slow lift, a short hang, a fast fall, a dead stop and a small rebound. Returns how high the hand is:
  /// 0 on the stone, 1 at the top.
  private mutating func strike(_ target: inout Target, _ dt: Float) -> Float {
    let (top, contact) = (blow.top, blow.contact)
    let height: Float
    if beat < blow.raise + blow.hang {
      height = mix(hasRebound ? Rig.rebound : 0, top, smoothstep(0, blow.raise, beat))
    } else if beat < contact - dt / 2 {
      let fallen = (beat - blow.raise - blow.hang) / (contact - blow.raise - blow.hang)
      height = Rig.fallHeight(from: top, fallen)
      (hasLanded, handDrive) = (false, smoothstep(0, 0.3, fallen))
    } else if !hasLanded {
      // The clock waits until the hammer is really there: `land`.
      beat = contact
      (height, handDrive) = (0, 1)
      isLanding = true
    } else {
      // Bounces off for two or three frames, comes back, and from there it goes up again.
      let bounce = clamp((beat - contact) / 0.10, 0, 1)
      height = 0.14 * top * 4 * bounce * (1 - bounce) + Rig.rebound * smoothstep(0.08, 0.22, beat - contact)
    }
    if beat >= contact + 0.22 {
      beat = 0
      hasRebound = true
      strikesLeft -= 1
      if mustTurnHome { strikesLeft = 0 }
      // Never the same pace twice in a row.
      pace = fmod(pace + variation.between(0.3...0.7), 1)
      blow = stage == MeshSlot.lastStage ? .tap(pace: pace) : Blow(pace: pace)
    }
    target.roll -= 0.07 * height
    // His whole body goes up with the hammer and comes down behind it: there is the force.
    target.y += 0.15 * height
    target.pitch -= 0.08 * height
    if beat > blow.raise + blow.hang && beat < contact - dt / 2 {
      target.y -= 0.24 * top
      target.frequency = 14
    }
    return height
  }

  /// How high the hand is after a part of the fall. The hammer gets faster and faster all the way down to the stone.
  private static func fallHeight(from top: Float, _ fallen: Float) -> Float {
    func way(_ height: Float) -> Float {
      let place = clamp(height, 0, 1) * Float(fallWay.count - 1)
      let i = min(Int(place), fallWay.count - 2)
      return fallWay[i] + (fallWay[i + 1] - fallWay[i]) * (place - Float(i))
    }
    let left = way(top) * (1 - powf(fallen, 1.8))
    var (low, high) = (Float(0), top)
    for _ in 0..<16 {
      let middle = (low + high) / 2
      if way(middle) < left { low = middle } else { high = middle }
    }
    return (low + high) / 2
  }
  /// How far the end of the hammer goes between the stone and a height from 0 to 1.
  private static let fallWay: [Float] = {
    let ends = (0...64).map { i -> Vec3 in
      let reach = swing(height: Float(i) / 64, goal: .strike, from: strikePlace)
      let direction = normalize(reach.direction)
      let (place, hand, lean) = heldHammer(
        wrist: reach.position, direction: direction, side: hammerSide(along: direction))
      let long = float3x3(lean * simd_quatf(hand * hammerHold)).columns.1 * stoneHalfSizes[MeshSlot.hammerStone].y
      return place + (dot(long, direction) > 0 ? long : -long)
    }
    return zip(ends, ends.dropFirst()).reduce(into: [0]) { $0.append($0.last! + distance($1.0, $1.1)) }
  }()

  /// The blow: not when the clock says so, but in the step in which the hammer is on the stone.
  private mutating func land() {
    let end = swing(height: 0, goal: .strike)
    guard isLanding, distance(hammerPosition, end.position + normalize(end.direction) * Rig.hammerReach) < 0.03
    else { return }
    hasLanded = true
    limbs[0].spin = .zero
    impact = blow.top * exp(-Rig.stepLength * 28)  // this step has already passed
    let force: Float = stage == MeshSlot.lastStage ? 0.4 : 1
    // It goes up through his right shoulder.
    body.y.velocity -= 0.16 * force
    body.pitch.velocity += 0.15 * force
    body.roll.velocity += 0.28 * force
    if blow.isHard || stage == MeshSlot.lastStage { hasStruck = true }
    guard blow.isHard else { return }
    let before = stage
    blows += 1
    if stage != before { (chipStart, chipKey) = (time, Int32(chipRandom.unit() * 1e6)) }
  }

  /// Turns the work stone and looks at it. At first the holding hand opens, reaches further around the stone and
  /// closes again, and then turns back together with it: one look turns it, the next one turns it back. Once the
  /// stone has a front, the hand turns it aside and back in one go. Returns how high the other hand is.
  private mutating func inspect(_ target: inout Target, _ holdCurl: inout Float) -> Float {
    // Right before the blow that gives it a front it has to come back too.
    let isNext = blows == Rig.stageBlows[Rig.firstFrontStage - 1] - 1 && abs(workTurnBase) < 0.01
    let hasFront = isNext || stage >= Rig.firstFrontStage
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
      hasRebound = false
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
    // Not before a hand from the top of a swing is down.
    target.y += 0.30 * smoothstep(1.1, 1.7, limbs[0].wrist.y)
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

  /// He was stopped, and it is not his turn: he puts down what he has in his hands, settles on the three legs behind
  /// them, and crosses his arms loosely in front of him. That can last for hours, so he breathes, and now and then a
  /// hand eases its grip or his weight shifts. Never fast: a tapping finger would be impatient.
  private mutating func rest(_ target: inout Target) {
    target.y -= 0.24
    target.frequency = 5
    if time > nextFidget {
      gesture = Int(variation.unit() * 3) % 3
      fidgetStart = time
      nextFidget = time + variation.between(6...12)
    }
    let elapsed = time - fidgetStart
    if gesture == 2 {
      let shift = Rig.bump(elapsed / 3.2)
      target.x += 0.07 * shift
      target.roll -= 0.05 * shift
    }
    // Until then his left hand stays on the stone.
    if limbs[1].goal == .workStone && !isPerched && stoneGrip == nil { limbs[1].reach = holdStone(curl: Rig.holdCurl) }
    // The right arm is the inner one, so it goes first, but not before a stone that the left hand puts down.
    switch hammer {
    case .onGround, .falling: break
    case .held, .lettingGo: return
    }
    guard !isPerched, stoneGrip == nil else { return }
    limbs[0].reach = foldArm(0)
    if gesture == 0 { limbs[0].wiggle[1] = -0.25 * Rig.bump(elapsed / 2.4) }
    guard limbs[0].goal == .fold, limbs[0].tripProgress > Rig.innerLead, body.y.position > Rig.standHeight - 0.35 else { return }
    // Three legs carry him, so he leans back.
    target.z -= 0.13
    target.pitch -= 0.10
    limbs[1].reach = foldArm(1)
    if gesture == 1 { limbs[1].wiggle[1] = -0.25 * Rig.bump(elapsed / 2.4) }
  }
  /// How much of its way the inner arm is ahead of the outer one.
  private static let innerLead: Float = 0.20
  /// One of the crossed arms. They belong to the shell, and breathe with it.
  private func foldArm(_ i: Int) -> Reach {
    let fold = Rig.folds[i]
    return Reach(
      goal: .fold, position: shellPosition + bodyRotation * fold.place, direction: bodyRotation * fold.direction,
      curl: Rig.fist, travelCurl: 0.85)
  }
  /// Where the hands of crossed arms are in the shell's own coordinates, and where the elbows point: the right forearm
  /// lies close before the shell, and the left one higher up and before that, so that both are seen.
  private static let folds: [(place: Vec3, direction: Vec3, elbow: Vec3)] = [
    (Vec3(-0.20, -0.40, 0.74), Vec3(-0.90, -0.05, 0.10), Vec3(1, 0.10, 0.10)),
    (Vec3(0.24, 0.06, 1.10), Vec3(0.80, 0.05, -0.30), Vec3(-1, 0.10, 0.50)),
  ]

  /// A step failed, but he goes on by himself. He starts back from the stone as if it had bitten him: his body rears up
  /// and away from it, and both hands leave it. He stays there for a moment, then he bends down again, and with a hand
  /// on the stone he looks it over until something else comes.
  private mutating func stumble(_ target: inout Target) {
    if moodTime < 1.5 * Rig.stepLength {
      // Not out of a crouch, with his feet drawn in: there he only gets up. And less with the stone in his hand, and
      // hardly with it on his shell. While his stretched arm swings it to one of these places he ducks instead.
      recoilSize = smoothstep(0.85, 1.10, body.y.position)
      ducks = false
      if isPerched {
        recoilSize *= 0.12
      } else if stoneGrip != nil {
        if case .holding = errand, !isAboveShell, stonePosition.y < 1.2 { recoilSize *= 0.75 } else { (recoilSize, ducks) = (0, true) }
      }
      // One push at a time, however often the news comes and goes, or they would add up.
      if recoilSize > 0 && time - pushedAt > Rig.recoilTime {
        pushedAt = time
        // A stone in his hand is heavy, and must not jerk.
        let push = stoneGrip == nil ? recoilSize : 0.3 * recoilSize
        body.y.velocity += 0.5 * push
        body.z.velocity -= 1.3 * push
        body.pitch.velocity -= 1.8 * push
        body.roll.velocity -= 0.9 * push
      }
    }
    let isBack = moodTime < Rig.recoilTime && recoilSize > 0
    let back = recoilSize * (1 - smoothstep(Rig.recoilTime - 0.04, Rig.recoilTime + 0.50, moodTime))
    let look = 1 - back
    startleGoal = back
    // He bends over it only when it lies before him.
    let bent: Float = isPerched || stoneGrip != nil ? 0.3 : 1
    target.x += 0.08 * back
    target.y += mix(-0.13, 0.10, back)
    target.z += mix(0.08 * bent, -0.22, back)
    target.pitch += mix(0.13 * bent, -0.42, back)
    target.roll -= 0.17 * back
    target.yaw += 0.13 * sin(moodTime * 0.9) * look
    target.roll += 0.06 * sin(moodTime * 0.63) * look
    target.frequency = mix(6, 11, back)
    if ducks {
      // Not before a hand from high up is down.
      let highest = max(limbs[0].wrist.y, limbs[1].wrist.y)
      let duck = smoothstep(0, 0.10, moodTime) * (1 - smoothstep(0.55, 1.15, moodTime)) * (1 - smoothstep(0.9, 1.4, highest))
      target.y -= 0.23 * duck
      target.z -= 0.18 * duck
      target.pitch -= 0.12 * duck
      target.frequency = mix(6, 9.5, duck)
    }
    if isBack {
      // What he has in his right hand he drops.
      if case .held = hammer, distance(limbs[0].wrist, Rig.hammerGrip) > 0.30 { dropHammer() }
      // The left one has to fetch the stone if that is on his shell. A hand that was busy too long stays where it is.
      for i in isPerched || isAboveShell ? 0...0 : 0...1 where moodTime < 0.30 || limbs[i].goal == .recoil {
        let recoil = Rig.recoils[i]
        limbs[i].reach = Reach(
          goal: .recoil, position: shellPosition + bodyRotation * recoil.place,
          direction: bodyRotation * recoil.direction, curl: Rig.fist, travelCurl: 0.70)
      }
    }
    if limbs[1].reach?.goal != .recoil && !isPerched && stoneGrip == nil { limbs[1].reach = holdStone(curl: Rig.holdCurl) }
  }
  /// How long he stays back, and how far he starts back this time, from 0 to 1.
  private static let recoilTime: Float = 0.62
  private var recoilSize: Float = 0
  private var pushedAt: Float = -9
  private var ducks = false
  /// How far a stone in his hand comes back with him.
  private var startle = Spring()
  private var startleGoal: Float = 0
  /// Where his hands are then, in the shell's own coordinates, and where the elbows point. The left one was at the stone.
  private static let recoils: [(place: Vec3, direction: Vec3, elbow: Vec3)] = [
    (Vec3(0.62, -0.35, 0.85), Vec3(0.20, -0.30, 0.70), Vec3(1, 0.20, 0.10)),
    (Vec3(-0.62, -0.08, 0.95), Vec3(-0.40, 0.70, 0.40), Vec3(-1, -0.50, 0.10)),
  ]

  /// He tenses, crouches and shoots up in one real hop, both hands thrown high with the fingers wriggling. Then
  /// the hands come down heavily and he settles.
  private mutating func celebrate(_ target: inout Target) {
    if cheer == .proud {
      present(&target)
      return
    }
    switch hop {
    case .crouching(let elapsed):
      target.frequency = 15
      target.damping = 0.9
      if elapsed > 0.15 { target.y -= 0.27 }
      // With the hammer in his hand he goes down together with it, and jumps as soon as it stands.
      var isRightHandFree = limbs[0].isPlanted
      switch hammer {
      case .onGround, .falling: break
      case .held:
        if limbs[0].wrist.y > 1.2 { return }
      case .lettingGo: isRightHandFree = true
      }
      let isReady = isRightHandFree && (isAboutToLift || isHoldingForLift)
      hop = elapsed > 0.38 && isReady ? .pushing : .crouching(elapsed + Rig.stepLength)
      return
    case .pushing: return
    case .airborne(let speed) where speed > 0.6: return
    case .airborne, .over: break
    }
    cheerTime += Rig.stepLength
    if cheerTime > 1 { cheeredStage = stage }
    let vigour = 1 - 0.75 * smoothstep(2.0, 3.2, cheerTime)
    target.y += 0.030 * sin(time * 7.5) * vigour
    target.roll += 0.07 * sin(time * 3.75) * vigour
    guard cheerTime < Rig.showEnd else {
      present(&target)
      return
    }
    target.y += 0.10
    target.pitch -= 0.10
    target.z -= 0.10
    // The star is in the left hand, and the right one goes up closed: an open hand would ask for something.
    let shoulder = Rig.outward(limbAngle(0)) * Rig.hipRadius
    let swing = 0.10 * sin(time * 7.5 + 1) * vigour
    limbs[0].reach = Reach(
      goal: .sky,
      position: Vec3(
        shoulder.x + 0.725 + swing, Rig.standHeight + Rig.hipHeight + 0.46 + 0.06 * cos(time * 7.5) * vigour,
        shoulder.z + 0.20),
      direction: Vec3(0.22 + 1.6 * swing, 1, 0.15), curl: Rig.fist, travelCurl: Rig.fist)
  }

  // MARK: - The work stone in the left hand

  /// The mood wants the stone in his hand: for good news, on its way to his shell, or close to read it.
  private var wantsStone: Bool {
    switch mood {
    case .done: true
    case .happy: true
    case .nod: isOffering || staysInHand
    case .stumble: errandIsHolding
    default: isReading
    }
  }
  /// The stone may stay on his shell. Work needs it, and good news lifts it first.
  private var leavesItUp: Bool {
    switch mood {
    case .done, .worry, .nod, .waiting: true
    case .happy: cheer == .proud ? hasPresented : cheerTime >= Rig.showEnd
    default: false
    }
  }
  /// The stone goes onto his shell without a jump first.
  private var isPresenting: Bool {
    mood == .done || mood == .happy && cheer == .proud
  }
  private var isReading: Bool { mood.isWork && kind == .read && !isShown }
  /// For the tests: the work stone is in his hand and not on the ground.
  var isCarrying: Bool { stoneGrip != nil }
  /// It is in his hand already, and good news can take it up from there.
  private var isHoldingForLift: Bool {
    if case .holding = errand { limbs[1].hasArrived } else { false }
  }

  /// The hand is closed around the stone in its place, and the stone lies straight.
  private var isGripping: Bool {
    guard limbs[1].goal == (isPerched ? .perch : .workStone), case .holding = limbs[1].mode else { return false }
    return abs(limbs[1].curl.position - Rig.holdCurl) < 0.05 && abs(slack.velocity) < 0.05
  }
  private var isAboutToLift: Bool {
    switch errand {
    case .takingUp, .fetching: isGripping && abs(holdTurn) < 0.02 && regrip.position > 0.975
    default: false
    }
  }
  /// The stone to work on is there, or will be before the hammer comes down.
  private var isStoneComing: Bool {
    switch errand {
    case .none, .turningBack, .lettingGo:
      // For the next blow he needs a fresh one. To knock on it after a nod, one that he has shown will do.
      return (!isShown || mood == .nod) && !isPerched
    case .takingUp, .takingAway, .lifting, .holding, .hiding, .settingUp, .fetching: return false
    case .settingDown:
      guard case .travelling(let trip) = limbs[1].mode, limbs[1].goal == .workStone else { return false }
      return !isShown && trip.progress > 0.6
    }
  }

  /// Everything the left hand does with the work stone except holding it for the hammer. It goes before what the
  /// mood wants of that hand: he never drops the stone.
  private mutating func tendStone(_ target: inout Target, _ dt: Float) {
    startErrand()
    startle.pull(to: mood == .stumble ? startleGoal : 0, frequency: 14, damping: 1, dt: dt)
    let isHeld = stoneGrip != nil
    // The same turn of the stone comes back after a full circle: the shorter way, except in the swing of a jump.
    let turned = stoneRoll.position
    var (roll, lean, yaw, isHiding) = (turned < 1.1 * Rig.liftedRoll ? -2 * .pi : Float(0), Float(0), Float(0), false)
    var calm: Float = 6
    var reach: Reach?
    switch errand {
    case .none: break
    case .turningBack:
      reach = holdStone(curl: Rig.holdCurl)
      if abs(holdTurn) < straight { errand = .none }
    case .takingUp:
      reach = holdStone(curl: Rig.holdCurl)
      if mood != .happy || cheer == .proud, isAboutToLift {
        grabStone()
        errand = isPresenting ? .settingUp : .holding
        body.roll.velocity += 0.15
      }
      if case .pushing = hop {
        grabStone()
        errand = .lifting
        // His left shoulder feels it.
        body.roll.velocity += 0.45
      }
    case .fetching:
      reach = holdStone(curl: Rig.holdCurl)
      let isJumping: Bool = if case .pushing = hop { true } else { false }
      if isAboutToLift && (mood != .happy || cheer == .proud || isJumping) {
        grabStone()
        errand = isJumping ? .lifting : isPresenting ? .settingUp : isShown && mood.isWork ? .hiding : isReading ? .holding : .settingDown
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
      if turned > 0.5 * Rig.heldRoll || turned < 1.1 * Rig.liftedRoll {
        // He had it in his hand before the jump.
        reach = isRising ? holdClose() : carryStone(high: true)
        let whole: Float = turned < 0 ? -2 * .pi : 0
        roll = whole + Rig.liftedRoll + 2 * .pi
      } else {
        reach = carryStone(high: !isRising)
        roll = isRising ? Rig.hangingRoll : Rig.liftedRoll
        // From the top of his shell it only goes up.
        if isRising && stonePosition.y > body.y.position + 0.6 {
          reach?.goal = .perch
          reach?.position = perchPlace.position + stoneTurnInHand * (stoneGrip?.wrist ?? .zero)
          roll = 0
        }
      }
      if !isRising { (lean, yaw) = (Rig.showLean, Rig.showYaw) }
      target.roll += 0.05
      if !isRising { target.x += 0.03 }
    case .holding where mood == .nod && isOffering:
      calm = 5.4
      roll = offerRoll - (turned < -1 ? 2 * .pi : 0)
      reach = offerStone()
      lean = Rig.showLean
      target.roll += 0.03
    case .holding:
      calm = 4.2
      roll = Rig.heldRoll - (turned < -1 ? 2 * .pi : 0)
      reach = holdClose()
      (lean, yaw) = readingTurn
      // He carries it with his shoulder.
      target.roll += 0.04
    case .hiding where limbs[1].goal != .behind && limbs[1].wrist.y > 0.95:
      // From high up he comes down in front of him first.
      reach = carryStone(high: false)
    case .hiding:
      isHiding = true
      // Whichever way he holds it, the stone gets to the same place.
      var away = Vec3.zero
      if let grip = stoneGrip, isLiftGrip { away = stoneTurnInHand * (shifted(grip).wrist - Rig.holdPlace) }
      reach = Reach(
        goal: .behind, position: Rig.behindPlace + away, direction: Rig.behindDirection, curl: Rig.holdCurl,
        travelCurl: Rig.holdCurl)
      if limbs[1].goal == .behind && limbs[1].hasArrived && hiding.position > 0.94 {
        takeFreshStone()
        errand = .settingDown
      }
    case .settingDown:
      if mood == .waiting || mood == .thinking { calm = 7 }
      reach = holdStone(curl: Rig.holdCurl)
      if let grip = stoneGrip {
        // The hand still turns, so it goes where the stone is over its place, and lower the straighter it stands.
        // A stone that he has not lifted yet stays down.
        let above = clamp(stonePosition.y - stoneRest.y, 0, 0.02)
        let height = min(0.14, 0.40 * abs(remainder(turned, 2 * .pi))) + above * (1 - stoneSeat)
        reach?.position = stoneRest + Vec3(0, height, 0) + stoneTurnInHand * shifted(grip).wrist
      }
      // Not as long as the stone is still beside the leg next to it.
      if !isSinking && !isCrouchingToHop && !mood.isWork && limbs[1].wrist.z > 0.6 {
        target.x -= 0.08
        target.z += 0.16
        target.pitch += 0.08
      }
      if !isHeld { errand = mood.isWork ? .none : .lettingGo(0) }
    case .settingUp:
      // Unhurried: up in front of him, over the crown, and down onto it.
      calm = mood == .waiting ? 6.2 : 5.6
      // Still out at his side, where he showed it: it turns when there is room for it in the picture.
      if stonePosition.x < -0.70 { target.x += 0.10 }
      if turned < 0.7 * Rig.liftedRoll && limbs[1].wrist.x < Rig.turnsFrom { roll = turned }
      if let grip = stoneGrip {
        // One that he has not lifted off his shell yet rises softly.
        // Good news: he holds it up there for a moment first.
        // As long as a star still turns the hand is high enough.
        let isTurning = stage >= Rig.fullCheerStage && abs(remainder(turned, 2 * .pi)) > 0.1
        let isProud = mood == .happy && cheer == .proud && proudTime < Rig.proudStop && stoneSeat == 0 && !isTurning
        if isProud && limbs[1].goal == .perch && limbs[1].hasArrived { proudTime += dt }
        if isProud || clearance.position > 0.021 {
          clearance.pull(to: isProud ? Rig.proudHeight : 0.02, frequency: 11, damping: 1, dt: dt)
        } else {
          clearance = Spring(position: min(0.02, clearance.position + 0.1 * dt))
        }
        let height = min(0.13, 0.30 * abs(remainder(turned, 2 * .pi))) + clearance.position * (1 - stoneSeat)
        reach = Reach(
          goal: .perch, position: perchPlace.position + Vec3(0, height, 0) + stoneTurnInHand * shifted(grip).wrist,
          direction: .zero, curl: 0, travelCurl: 0)
      } else {
        reach = holdStone(curl: Rig.holdCurl)
        errand = .lettingGo(0)
      }
    case .lettingGo(let elapsed):
      reach = holdStone(curl: 0.15)
      errand = elapsed < (mood == .waiting || isPerched ? 0.06 : 0.14) ? .lettingGo(elapsed + dt) : .none
    }
    if let reach {
      limbs[1].reach = reach
      limbs[1].wiggle = Rig.showFingers * gripShift
    }

    stoneRoll.pull(to: roll, frequency: calm, damping: 1, dt: dt)
    stoneLean.pull(to: lean, frequency: calm, damping: 1, dt: dt)
    stoneYaw.pull(to: yaw, frequency: calm, damping: 1, dt: dt)
    // It turns only where there is room: well above the ground, and clear of his shell.
    var isForShell = shellLean.position > 0.9 && distance(stonePosition, perchPlace.position) < 0.20
    if case .settingUp = errand { isForShell = shellLean.position > 0.5 || stonePosition.y > 1.2 }
    shellLean.pull(to: isForShell ? 1 : 0, frequency: 6.9, damping: 1, dt: dt)
    sink.pull(to: stage == 0 ? Rig.roughSink : 0, frequency: 24, damping: 1, dt: dt)
    hiding.pull(to: isHiding ? 1 : 0, frequency: 7, damping: 1, dt: dt)
    slack.pull(to: Rig.holdSlack[stage], frequency: 12, damping: 1, dt: dt)
    release.pull(to: 0, frequency: 12, damping: 1, dt: dt)
    // Once it is in his hand he holds it one way until it stands again.
    if stoneGrip == nil {
      var isForLift = false
      switch errand {
      case .takingUp, .fetching: isForLift = true
      case .lettingGo: isForLift = regrip.position > 0.5
      default: break
      }
      regrip.pull(to: isForLift ? 1 : 0, frequency: 14, damping: 1, dt: dt)
    }
    // He turns after it with his shoulder.
    target.yaw -= 0.22 * hiding.position
    target.pitch -= 0.10 * hiding.position
    // His body covers the stone behind him.
    target.x += 0.015 * hiding.position
    target.y -= 0.055 * hiding.position
    if let grip = stoneGrip {
      let hand = stoneTurnInHand * shifted(grip).hand
      let curl = mix(Rig.holdCurl, Rig.showCurl, gripShift)
      limbs[1].reach?.direction = hand.columns.1
      limbs[1].reach?.curl = curl
      limbs[1].reach?.travelCurl = curl
    } else if isLooking {
      homeward = Spring(position: holdTurn, velocity: (holdTurn - homeward.position) / dt)
    } else if stage >= Rig.firstFrontStage {
      // Its front comes back before anything else.
      homeward.pull(to: 0, frequency: mood == .stumble ? 18 : 13, damping: 1, dt: dt)
      holdTurn = abs(homeward.position) + abs(homeward.velocity) < 0.002 ? 0 : homeward.position
      (workTurn, workTurnBase) = (holdTurn, 0)
    }
  }

  /// How far from straight a turned stone may be when his hand leaves it. When he starts back that has to be soon, and
  /// the last bit of the turn, less than two degrees, is over before the hand is away.
  private var straight: Float { mood == .stumble ? 0.03 : 0.008 }

  /// What the mood wants of the stone now.
  private mutating func startErrand() {
    switch errand {
    case .none where isPerched:
      if !leavesItUp { errand = .fetching }
    case .fetching:
      if leavesItUp { errand = .lettingGo(0) }
    case .settingUp:
      // When he has to ask something the ground may be nearer.
      let isNearGround = mood == .waiting && stonePosition.y < 1.3
      if stoneGrip == nil || isPresenting || leavesItUp && !isNearGround { break }
      errand = mood == .happy || isReading ? .holding : isShown && mood.isWork ? .hiding : .settingDown
    case .none, .turningBack:
      if mood.isWork && isShown {
        errand = .takingAway
      } else if wantsStone {
        errand = .takingUp
      } else if mood.isWork {
        errand = .none
      } else if case .none = errand, abs(holdTurn) > straight, limbs[1].goal == .workStone {
        errand = .turningBack
      }
    case .takingUp:
      if !wantsStone { errand = !mood.isWork && abs(holdTurn) > straight ? .turningBack : .none }
    case .takingAway:
      if !mood.isWork { errand = .none }
    case .lifting:
      if mood == .happy && cheerTime >= Rig.showEnd {
        isShown = stage > 0
        errand = .settingUp
      } else if mood != .happy {
        errand = mood == .done ? .settingUp : .settingDown
      }
    case .holding:
      if case .pushing = hop {
        showTime = 0
        errand = .lifting
      } else if mood == .happy && cheer == .full && cheerTime > 0 {
        // Good news again, before he landed from the first jump.
        errand = .lifting
      } else if isPresenting {
        errand = .settingUp
      } else if !wantsStone {
        errand = .settingDown
      }
    case .hiding:
      if !mood.isWork { errand = .settingDown }
    case .settingDown:
      // Work that calls him down does not count, unless he had time to show it before.
      if mood.isWork { showTime = 0 }
      // From behind him it first comes out past his side: straight up it would go through his shell.
      let isInFront = limbs[1].wrist.z > 0.6
      if isLiftGrip && wantsStone && stoneSeat == 0 && isInFront { errand = isPresenting ? .settingUp : .holding }
    case .lettingGo: break
    }
  }

  private mutating func grabStone() {
    (stoneSeat, showTime) = (0, 0)
    clearance = Spring(position: isPerched ? 0 : 0.02)
    isLiftGrip = regrip.position > 0.5
    // As if it stood on the ground: his shell leans a little.
    let upright = isPerched ? perchPlace.rotation.transpose : matrix_identity_float3x3
    stoneGrip = Hold(hand: upright * holdingHand, wrist: upright * (joints(of: 1).wrist - stonePosition))
    shellLean = Spring(position: isPerched ? 1 : 0)
    isPerched = false
    // A stone without a front stays turned the way he left it.
    if stage >= Rig.firstFrontStage { (workTurn, workTurnBase) = (0, 0) }
    (holdTurn, homeward) = (0, Spring())
  }

  /// Behind his body one stone is as good as another.
  private mutating func takeFreshStone() {
    (blows, cheeredStage) = (0, 0)
    (workTurn, workTurnBase) = (0, 0)
    isShown = false
    blow = .first
    (slack, regrip) = (Spring(), Spring())
    isLiftGrip = false
    stoneGrip?.wrist = Rig.holdPlace
  }

  /// How far he has changed his grip, from 0, how he took the stone, to 1, how he shows it. He does it in the
  /// swing, while everything moves fast.
  private var gripShift: Float {
    let roll = stoneRoll.position
    if roll < 0 && roll > Rig.liftedRoll { return smoothstep(0.35, 0.95, roll / Rig.liftedRoll) }
    return smoothstep(0.10, 0.95, (roll < 0 ? roll + 2 * .pi : roll) / Rig.heldRoll)
  }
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
    // For his shell it turns the way it lies there.
    let lean = Rig.part(shellLean.position, of: perchTurn)
    return float3x3(
      lean * away * Rig.stoneTurn(roll: stoneRoll.position, lean: stoneLean.position, yaw: stoneYaw.position))
  }
  /// How he turns it for his shell. Some stones turn almost halfway around: with its sign kept it is always the same way.
  private var perchTurn: simd_quatf {
    simd_quatf(bodyRotation) * simd_quatf(Rig.perches[stage].turn) * simd_quatf(Rig.rotation(yaw: -workTurn, pitch: 0, roll: 0))
  }
  /// A part of a turn, on the way that it goes and not on the shorter one.
  private static func part(_ part: Float, of turn: simd_quatf) -> simd_quatf {
    let sine = length(turn.imag)
    guard sine > 1e-5 else { return simd_quatf(matrix_identity_float3x3) }
    return simd_quatf(angle: 2 * atan2(sine, turn.real) * part, axis: turn.imag / sine)
  }
  private static func stoneTurn(roll: Float, lean: Float, yaw: Float) -> simd_quatf {
    simd_quatf(angle: yaw, axis: StarPose.axes.columns.1) * simd_quatf(angle: -lean, axis: StarPose.axes.columns.0)
      * simd_quatf(angle: roll, axis: StarPose.axes.columns.2)
  }

  /// First the stone hangs from the hand while his legs push both up, then the arm swings it out and up. Up there
  /// it has to stay in the picture, so the hand is a little lower than the other one.
  private func carryStone(high: Bool) -> Reach {
    let curl = Rig.holdCurl
    guard high else {
      return Reach(
        goal: .carry, position: Vec3(-0.36, 0.66 + footLift, 1.30), direction: Vec3(0, -1, 0), curl: curl,
        travelCurl: curl)
    }
    let vigour = 1 - 0.75 * smoothstep(2.0, 3.2, cheerTime)
    let sway = Vec3(0.05 * sin(time * 3.75), 0.03 * cos(time * 3.75), 0) * vigour
    return Reach(
      goal: .sky,
      position: Rig.showPlace + sway + Rig.showWrist(roll: Rig.liftedRoll, lean: Rig.showLean, yaw: Rig.showYaw),
      direction: Vec3(0, 1, 0), curl: curl, travelCurl: curl)
  }

  /// Where the hand is when he shows the stone turned like that, seen from the stone's middle.
  private static func showWrist(roll: Float, lean: Float, yaw: Float) -> Vec3 {
    stoneTurn(roll: roll, lean: lean, yaw: yaw).act(showHold.wrist - StarPose.center)
  }

  /// Close in front of him, where he turns it slowly this way and that.
  private func holdClose() -> Reach {
    Reach(
      goal: .close,
      position: Rig.closePlace + Vec3(0, 0.012 * breath + footLift, 0) + 0.6 * joltOffset
        + Vec3(0, 0.10, -0.24) * startle.position
        + Rig.showWrist(roll: Rig.heldRoll, lean: stoneLean.position, yaw: stoneYaw.position),
      direction: Vec3(1, 0, 0), curl: Rig.holdCurl, travelCurl: Rig.holdCurl)
  }
  private var readingTurn: (lean: Float, yaw: Float) {
    (0.45 + 0.22 * sin(time * 0.61 + 1), 0.15 + 0.50 * sin(time * 0.83 + 0.6 * drift(0.1, 16)))
  }

  /// In the hand the stone moves exactly as he took it, and it stands in its place before he lets go.
  private mutating func moveStone(_ dt: Float) {
    var isGoingUp = false
    if case .settingUp = errand { isGoingUp = true }
    // A blow knocks it aside for two frames, together with the hand that holds it.
    var rest = (
      position: stoneRest + joltOffset,
      rotation: Rig.rotation(yaw: workTurn, pitch: 0.05 * impact, roll: 0.07 * impact)
    )
    if stoneSeat == 0 || isPerched { seatsOnShell = isPerched || isGoingUp }
    if seatsOnShell {
      rest = perchPlace
      rest.rotation *= Rig.rotation(yaw: workTurn, pitch: 0, roll: 0)
    }
    guard let taken = stoneGrip else {
      (stonePosition, stoneRotation) = rest
      return
    }
    let grip = shifted(taken)
    let turn = holdingHand * grip.hand.transpose
    let place = joints(of: 1).wrist - turn * grip.wrist
    var isBack = false
    var isAbove = false
    if case .settingDown = errand { isAbove = limbs[1].goal == .workStone }
    if isGoingUp { isAbove = limbs[1].goal == .perch }
    if isGoingUp != seatsOnShell || isGoingUp && shellLean.position < 0.95 { isAbove = false }
    if isAbove {
      isBack = distance(place, rest.position) < (isGoingUp ? 0.05 : 0.04) && abs(remainder(stoneRoll.position, 2 * .pi)) < 0.08
        && abs(stoneLean.position) + abs(stoneYaw.position) < 0.08 && hiding.position < 0.05
    }
    stoneSeat = clamp(stoneSeat + (isBack ? dt : -dt) / 0.15, 0, 1)
    let seat = Rig.ease(stoneSeat)
    stonePosition = mix(place, rest.position, t: seat)
    let turned = turn * Rig.rotation(yaw: workTurn, pitch: 0, roll: 0)
    stoneRotation = float3x3(simd_slerp(simd_quatf(turned), simd_quatf(rest.rotation), seat))
    if stoneSeat >= 1 {
      stoneGrip = nil
      stoneRoll = Spring()
      isPerched = seatsOnShell
      // It stays where it is, also when it was not quite there yet.
      release = Spring()
      releaseOffset = limbs[1].wrist - holdStone(curl: Rig.holdCurl).position
      release.position = 1
      limbs[1].mode = .holding
      if isPerched {
        isShown = stage > 0
        cheeredStage = stage
        hasPresented = true
        // His knees take the weight.
        body.y.velocity -= 0.30
        body.pitch.velocity += 0.06
        return
      }
      if showTime >= Rig.shownAfter && stage > 0 { isShown = true }
      // The ground takes the weight, and he settles.
      body.y.velocity -= 0.12
      body.roll.velocity -= 0.15
    }
  }

  /// Someone is being asked something: he shrugs. Both hands go out to the sides, open and empty, and his body
  /// tilts under them. When they are there he beckons, well?, and again and again as long as it lasts: he lifts
  /// both hands and turns the fingers toward himself.
  private mutating func shrug(_ target: inout Target, _ dt: Float) {
    if limbs[0].goal == .raised && limbs[0].hasArrived && limbs[1].goal == .raised && limbs[1].hasArrived {
      shrugTime += dt
      if shrugTime > shrugPause { (shrugTime, shrugPause) = (0, variation.between(5...7)) }
    }
    let lift = Rig.bump(shrugTime / 0.85)
    // Three legs carry him, so he leans back.
    target.x -= 0.03
    target.y += 0.03 + 0.06 * lift
    // Not as long as a hand is still far out in front.
    target.z -= 0.13 * (stoneGrip == nil ? 1 - smoothstep(0.95, 1.15, limbs[1].wrist.z) : 1)
    target.yaw -= 0.09
    target.pitch -= 0.11
    target.roll += 0.20 + 0.03 * lift
    for (i, side) in [(0, Float(1)), (1, Float(-1))] {
      let life = Vec3(0.012 * drift(0.21, 20 + UInt32(i)), 0.014 * drift(0.27, 22 + UInt32(i)) + 0.28 * lift, 0)
      limbs[i].reach = Reach(
        goal: .raised, position: Vec3(1.05 * side, i == 0 ? 1.32 : 1.45, 0.80) + life,
        // The palms show, with the fingers spread.
        direction: Vec3((0.45 - 0.60 * lift) * side, 0.80, 0.35 - 0.20 * lift),
        curl: -0.10 + 0.30 * lift, travelCurl: 0.35)
    }
  }

  /// The mood changed with the hammer in hand: it goes back to its place, and the hand opens before it leaves.
  private mutating func putHammerDown(_ target: inout Target, _ dt: Float) {
    let curl: Float
    switch hammer {
    case .onGround, .falling: return
    case .held:
      // Someone is being asked something: he does not take the time to lay it down.
      if mood == .waiting && distance(limbs[0].wrist, Rig.hammerGrip) > 0.30 {
        dropHammer()
        return
      }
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

  /// The hand opens, and the hammer falls to its place beside him.
  private mutating func dropHammer() {
    // Not thrown: it takes only a little of the hand's speed with it.
    var velocity = simd_clamp(limbs[0].velocity * 0.5, Vec3(repeating: -1), Vec3(repeating: 1))
    let height = max(0.02, hammerPosition.y - Rig.hammerRest.y)
    // Close to the ground it would slide to its place at once: he tosses it there.
    let way = Rig.hammerRest - hammerPosition
    let shortest = length(SIMD2(way.x, way.z)) / 2.2
    velocity.y = max(velocity.y, Rig.gravity / 2 * shortest - height / max(shortest, 0.01))
    let rise = velocity.y
    hammer = .falling(
      Fall(
        from: hammerPosition, velocity: velocity, rotation: hammerRotation,
        duration: (rise + (rise * rise + 2 * Rig.gravity * height).squareRoot()) / Rig.gravity))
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
      var last = limbs[i].wrist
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
        let lead: Float = isInAir || reach?.goal == .recoil ? 0 : reach == nil ? 0.12 : i == 1 ? (mood == .stopped ? 0.12 : 0.24) : 0.17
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
        // It may begin where a stretched arm really ended. That is no way that the hand has made.
        if trip.elapsed == 0 { last = trip.from }
        trip.elapsed += dt
        limbs[i].wrist = trip.position(toward: place)
        limbs[i].wrist.y = max(limbs[i].wrist.y, Rig.lowestWrist)
        turnFrequency = max(trip.turn / trip.duration, limbs[i].goal == .strike ? 13 : 0)
        if trip.progress < 0.86 { curl = reach?.travelCurl ?? 0.70 }
        // Between the stones there is no room to turn it.
        if limbs[i].goal == .fold && trip.from.y < 0.5 && trip.progress < 0.45 { direction = limbs[i].direction }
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
      // In a blow the hand does not lag behind the arm.
      if i == 0 && limbs[0].goal == .strike && handDrive > 0 {
        limbs[0].direction = normalize(mix(limbs[0].direction, normalize(direction), t: handDrive))
      }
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
    var (from, velocity) = (limb.wrist, limb.velocity)
    if goal == .recoil && distance(limb.end, from) > 1e-3 {
      // The arm was stretched, and his body has already pulled the hand along.
      (from, velocity) = (limb.end, limb.endVelocity)
    }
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
    // With the stone in his hand he does not run on further to the front than his arm reaches.
    var forward = slide
    if i == 1 && stoneGrip != nil && velocity.z > 0 {
      forward = clamp(5 * max(0, Rig.farthestFront - from.z) / velocity.z, Rig.stepLength, slide)
    }

    var trip = Trip(
      from: from, velocity: velocity, carryTime: Vec3(slide, fall, forward),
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
    case .fold:
      // Up first, clear of the stones, and only then in front of him.
      trip.duration = clamp(0.50 + 0.30 * way, 0.60, 0.92)
      trip.lift = 0
      if isLow {
        trip.sideways = 0.40...1
        trip.lift = i == 0 ? 0.16 : 0
        // He may be on the way to the stone.
        trip.carryTime = simd_min(trip.carryTime, Vec3(repeating: 0.12))
      }
    case .recoil:
      trip.duration = clamp(0.21 + 0.21 * way, 0.27, 0.48) + (limb.goal == .fold ? 0.08 : 0)
      trip.lift = 0
      trip.isSudden = true
      trip.carryTime = simd_min(trip.carryTime, Vec3(repeating: 0.16))
    case .carry:
      trip.duration = max(0.55, 0.45 * way)
      trip.lift = 0.07
    case .perch where stoneGrip != nil:
      // From the ground straight up in front of him first, and always down from above at the end.
      let isFromBelow = from.y < 1.6
      trip.duration = isFromBelow ? 1.50 : 1.15
      trip.lift = isFromBelow ? 0.22 : from.y < 2.1 ? 0.15 : 0.04
      trip.sideways = isFromBelow ? 0.46...0.82 : (from.y < 2.1 ? 0.25 : 0.05)...0.76
      // Out at his side the stone turns around the hand, and there is the edge of the picture: inward right away.
      if !isFromBelow && from.x < -0.80 { trip.sideways = 0...0.76 }
    case .perch:
      trip.duration = mood == .stopped ? 0.90 : 0.92
      trip.lift = isLow ? 0.35 : 0.10
      trip.sideways = (isLow ? 0.25 : 0.4)...0.95
    case .close:
      // He carries it with care.
      trip.duration = clamp(0.65 + 0.40 * way, 0.85, 1.25)
      trip.lift = 0.10
      if from.y > 1.5 { trip.lift = 0 }
    case .sky:
      // Up in front of him first and only then out: out at the side the elbow would swing over from one side of the
      // arm to the other.
      trip.duration = max(trip.duration, 0.72)
      trip.sideways = 0.52...1
    case .sift:
      trip.lift = isLow ? 0.12 : 0.05
      trip.sideways = 0...0.85
    case .behind:
      trip.duration = 0.72
      // Low along his side: higher up his shell is wider.
      trip.lift = 0.04
      trip.sideways = 0.08...1
    case .workStone where stoneGrip != nil:
      // Down from above at the end, or around his side from behind.
      let isBehind = from.z < 0.6
      trip.duration = isBehind ? 0.82 : mood == .happy ? 0.92 : clamp(0.45 + 0.25 * way, 0.45, 0.80)
      if mood == .waiting && from.y < 1.5 { trip.duration *= 0.80 }
      if limb.goal == .palm { trip.duration = max(trip.duration, 0.72) }
      trip.lift = isBehind ? 0.14 : 0.05
      trip.sideways = 0...(isBehind ? 0.85 : 0.70)
    default:
      if isLow { trip.sideways = 0.15...1 }
      if ![.look, .low, .hanging].contains(goal) { trip.overshoot = min(0.05, 0.05 * way) }
    }
    let isCrouching = body.y.position < Rig.standHeight - 0.25
    // In a crouch the top of his shell is lower than that.
    let isHighUp = from.y > (stoneGrip == nil ? min(1.7, body.y.position + 0.55) : body.y.position + 0.45)
    if i == 1 && isAboveShell && isHighUp && goal != .perch && goal != .behind {
      // Forward off his shell first, and only then down: close to the shoulder the arm would fold into the shell.
      trip.sideways = 0...0.55
      trip.lift = max(trip.lift, stoneGrip == nil ? 0.20 : 0.30)
      // Out of a crouch his shell comes up below the stone, and below the empty hand too.
      let isRising = isCrouching || stoneGrip == nil && (mood == .nod || body.y.velocity > 0.3)
      // Not for a hand that stays up: it would leave the picture.
      if isRising && goal != .raised && (stoneGrip != nil || mood != .worry && mood != .stopped) {
        trip.lift += max(0, Rig.standHeight - body.y.position)
      }
      // For a nod he stands taller still.
      if stoneGrip == nil && mood == .nod { trip.lift += clamp(2.2 - from.y, 0, 0.20) }
      trip.duration = max(trip.duration, mood == .stopped ? 0.98 : 1.05)
    }
    trip.bow = bow(of: i, for: goal, from: from)
    // A short way back or forth between these two needs no way around.
    if limb.goal == .recoil || goal == .recoil { trip.bow *= smoothstep(0, 0.6, way) }
    if limb.isRaised && ![.sky, .raised, .perch, .behind, .fold, .recoil].contains(goal) && from.y > 1 {
      // In front of him, close to his body, and only then down: see `.sky`.
      trip.sideways = 0...0.48
      // Into a crouch the hand may already be far out in front: straight back from there, and the elbow goes through the
      // shell.
      let least: Float = goal != .clutch ? 0 : i == 0 ? 0.30 : 0.48
      trip.bow = Vec3(i == 0 ? -0.22 : 0.08, 0, max(least, clamp(1.40 - from.z, 0, 0.48)))
      trip.duration = max(trip.duration, 0.92)
    }
    if limb.goal == .fold && goal != .fold {
      // Out of his crossed arms the outer one goes first, and both go forward and aside before they go down.
      switch (i, goal) {
      case (0, .raised): trip.bow = Vec3(0.12, -0.30, 0)
      case (0, .shell): trip.bow = Vec3(0.12, 0, 0.22)
      case (0, _): trip.bow = Vec3(0.12, 0, 0.14)
      case (_, .raised): trip.bow = Vec3(0, 0.25, 0.45)
      default: trip.bow = Vec3(0, 0, 0.30)
      }
      if ![.raised, .sky, .recoil, .shell, .perch].contains(goal) {
        trip.sideways = 0...0.70
        trip.turn = 7.5
        // He may have begun only now, and be over the stone.
        trip.lift = max(trip.lift, 0.80 - from.y)
      }
      if i == 0 && distance(limbs[1].wrist, foldArm(1).position) < 0.45 { trip.delay = goal == .raised ? 0 : 0.20 }
    }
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
    case (0, .hanging), (0, .feel), (0, .low), (0, .sift): return Vec3(0.35, 0, 0.15) * height
    case (0, .ground), (0, .tapping): return Vec3(0.20, 0, 0.10) * height
    case (1, .behind): return Vec3(-0.47, -0.16, 0)
    case (1, .workStone) where stoneGrip != nil && isAboveShell && (from.z >= 0.6 || from.y > 1.5):
      // Off his shell it comes down in front of him, where the arm points to the viewer while the elbow turns over.
      return Vec3(-0.10, 0, 0.52) * height
    case (1, .workStone) where from.z < 0.6 && stoneGrip != nil:
      // Out from behind him, between his body and the leg next to it, wherever he turns back.
      let isBehind = smoothstep(0.6, -0.2, from.z)
      return Vec3(min(0, -0.90 - 0.5 * from.x) * isBehind, -0.20 * smoothstep(0.4, 0.8, from.y), 0)
    case (_, .sky): return Vec3(i == 0 ? -0.08 : 0.10, 0, 0.42) * smoothstep(1.5, 0.6, from.y)
    // From where he started back to, the elbow is still up beside the shell.
    case (_, .raised) where limbs[i].goal == .recoil: return Vec3(i == 0 ? 0.20 : -0.20, 0, 0.45)
    case (0, .raised): return Vec3(0.05, 0, 0.25)
    case (0, .recoil): return Vec3(0.15, 0, 0.40) * smoothstep(0.9, 1.3, from.y)
    case (1, .perch): return Vec3(-0.05, 0, clamp(1.5 - from.z, 0, 0.60)) * smoothstep(1.4, 0.6, from.y)
    case (1, .close): return Vec3(-0.10, 0, 0.24) * smoothstep(1.1, 1.9, from.y)
    case (1, .workStone) where stoneGrip != nil: return Vec3(-0.10, 0, 0.52) * height
    case (1, .clutch): return Vec3(-0.10, 0, 0.50) * height
    case (1, .ground), (1, .tapping), (1, .workStone):
      return Vec3(-0.10, 0, 0.40 + 0.25 * smoothstep(1.9, 2.2, from.y)) * height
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
      (limbs[i].end, limbs[i].endVelocity) = (joints.wrist, (joints.wrist - limbs[i].end) / dt)
      let direction = limbs[i].direction
      // The knee goes up and out, like a spider's; with the hand above the hip it goes down instead. Halfway
      // the limb points outward itself, and the knee swings around on the side away from the other hand.
      let height = joints.wrist.y - joints.hip.y
      let raised = smoothstep(-0.15, 0.30, height)
      let passing = 1.6 * Rig.bump(0.5 + (height - 0.075) * 0.8)
      let aside = joints.outward.x > 0 ? passing : -passing
      var pole = Vec3(aside, mix(0.45, -0.45, raised), 0) + joints.outward * 1.1
      // To swing a stone he lifts the elbow high, out beside him.
      if [.strike, .look, .low, .hanging].contains(limbs[i].goal) {
        pole = mix(Vec3(1, 0.60, 0.20), Vec3(1, 0.05, 0.30), t: smoothstep(1.1, 1.8, joints.wrist.y))
      }
      // Down from there the elbow stays high, instead of turning under and through the shell.
      let isComingDown = ![.strike, .look, .low, .hanging, .raised, .sky].contains(limbs[i].goal)
      if i == 0 && isComingDown && limbs[i].bend.side.y > 0.2 {
        pole = mix(pole, Vec3(0.60, 1, 0.30), t: smoothstep(1.1, 1.8, joints.wrist.y))
      }
      let isUp = limbs[i].goal == .sky || limbs[i].goal == .raised
      limbs[i].isRaised = isUp || limbs[i].isRaised && joints.wrist.y > 0.7 && !(i == 1 && isAboveShell)
      if limbs[i].goal == .sky || limbs[i].goal == .palm || !isUp && limbs[i].isRaised {
        // It stays outside, first above the hand and later below it, while the hand passes in front of him.
        let side: Float = i == 0 ? 1 : -1
        pole = mix(Vec3(side, 0.35, 0.10), Vec3(side, -0.60, 0), t: smoothstep(-0.9, -0.1, height))
      }
      if limbs[i].goal == .raised { limbs[i].isOut = true }
      if limbs[i].goal == .sky || !limbs[i].isRaised { limbs[i].isOut = false }
      if limbs[i].isOut {
        // On its way down it turns only when the hand is in front of him and the arm points to the viewer.
        let isDone = limbs[i].goal == .raised ? 0 : smoothstep(0.90, 1.20, joints.wrist.z)
        pole = mix(
          pole, Vec3(i == 0 ? 0.80 : -0.80, -0.55, 0.35), t: smoothstep(0.6, 1.2, joints.wrist.y) * (1 - isDone))
      }
      if i == 1 && stoneGrip != nil {
        // To reach behind his body he keeps the elbow out at the side, or his forearm would be out of sight.
        let isBehind = smoothstep(0.9, 0.2, joints.wrist.z) * (1 - smoothstep(1.1, 1.6, joints.wrist.y))
        pole = mix(normalize(pole), normalize(Vec3(-1, 0.10, 0.10)), t: isBehind)
      }
      // To the top of his shell and back the arm passes with the elbow out and up.
      if i == 1 && joints.wrist.y < 0.8 { isAboveShell = false }
      if limbs[i].goal == .perch && joints.wrist.y > 1.2 { isAboveShell = true }
      if limbs[i].goal == .perch || i == 1 && isComingDown && stoneGrip == nil && isAboveShell {
        pole = mix(pole, Vec3(-1, 0.15, 0.40), t: smoothstep(0.5, 1.1, joints.wrist.y))
      }
      if limbs[i].goal == .fold { pole = bodyRotation * Rig.folds[i].elbow }
      if limbs[i].goal == .recoil { pole = bodyRotation * Rig.recoils[i].elbow }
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
        side = Rig.liftHolds[stage].side
      }
      // Palm up, with one finger toward his body and two outward, on both sides alike.
      if limbs[i].goal == .raised { side = cross(direction, Vec3(0, 0, i == 0 ? -1 : 1)) }
      if i == 0, limbs[i].goal == .strike || limbs[i].goal == .hammer || isTaken {
        side = Rig.hammerSide(along: direction)
      }
      limbs[i].handSide.turn(
        toward: side, around: direction,
        maxSpeed: isCarrying || limbs[i].goal == .strike ? 8 : Rig.twistSpeed, dt)
    }
  }

  /// Where the dropped hammer is, some time after it hit the ground: it knocks and hops a little, tips over faster and
  /// faster, and rocks once on its side.
  private static func tippedHammer(after elapsed: Float) -> (position: Vec3, rotation: float3x3) {
    let elapsed = max(0, elapsed)
    let part = min(1, elapsed / tipTime)
    let rock = clamp((elapsed - tipTime) / rockTime, 0, 1)
    let lean = mix(landingLean, .pi / 2, part * part) - 0.16 * bump(rock)
    let turn = simd_quatf(angle: lean, axis: cross(Vec3(0, 1, 0), tipDirection))
    let rotation = float3x3(turn) * hammerRestRotation
    // It stands on its lowest edge, and ends up beside him where it always lies.
    var position = Vec3(hammerRest.x, lowestHammer(rotation), hammerRest.z)
    position -= tipDirection * stoneHalfSizes[MeshSlot.hammerStone].y * (1 - sin(lean))
    position.y += 0.035 * bump(elapsed / 0.20)
    return (position, rotation)
  }
  /// How high the hammer is when it touches the ground, turned like this.
  private static func lowestHammer(_ rotation: float3x3) -> Float {
    let half = stoneHalfSizes[MeshSlot.hammerStone]
    let up = rotation.transpose * Vec3(0, 1, 0)
    let flat = length(SIMD2(half.x * up.x, half.z * up.z))
    return powf(powf(flat, 4 / 3) + powf(half.y * abs(up.y), 4 / 3), 0.75) - 0.012
  }
  /// How much deeper it stands in its place, upright.
  private static let hammerDent = lowestHammer(float3x3(hammerRestRotation)) - hammerRest.y
  private static let tipDirection = normalize(Vec3(0.90, 0, 0.44))

  /// Where the hammer is in a hand. It leans around the place between his fingertips.
  private static func heldHammer(
    wrist: Vec3, direction: Vec3, side: Vec3
  ) -> (place: Vec3, hand: float3x3, lean: simd_quatf) {
    let hand = basis(along: direction, side: side)
    let cocked = cocked(direction)
    let lean = simd_quatf(angle: cockedLean * cocked, axis: normalize(cross(hand.columns.0, direction)))
    let pivot = hammerReach - 0.10
    return (wrist + direction * pivot + lean.act(direction) * (0.10 + cockedSlide * cocked), hand, lean)
  }

  /// The hammer moves with the hand exactly as he took it, and is back in its place before he lets go.
  private mutating func moveHammer(_ dt: Float) {
    if case .falling(var fall) = hammer {
      fall.elapsed += dt
      let part = min(1, fall.elapsed / fall.duration)
      let height = fall.from.y + fall.velocity.y * fall.elapsed - Rig.gravity / 2 * fall.elapsed * fall.elapsed
      let tipped = Rig.tippedHammer(after: fall.elapsed - fall.duration)
      hammerPosition = mix(fall.from + fall.velocity * fall.elapsed, tipped.position, t: smoothstep(0, 1, part))
      if part < 1 { hammerPosition.y = max(tipped.position.y, height) }
      hammerRotation = float3x3(simd_slerp(simd_quatf(fall.rotation), simd_quatf(tipped.rotation), part))
      hammerPosition.y = max(hammerPosition.y, Rig.lowestHammer(hammerRotation) - Rig.hammerDent * powf(abs(hammerRotation.columns.1.y), 8))
      hammer = fall.elapsed < fall.duration + Rig.tipTime + Rig.rockTime ? .falling(fall) : .onGround
    }
    guard case .held = hammer else {
      isTaken = false
      gripLeft = 1
      hammerSeat = 0
      return
    }
    let (place, hand, lean) = Rig.heldHammer(
      wrist: limbs[0].wrist, direction: limbs[0].direction, side: limbs[0].handSide.side)
    if !isTaken {
      isTaken = true
      gripOffset = hammerPosition - place
      gripTurn = simd_quatf(hand.transpose * float3x3(lean.inverse) * hammerRotation) * simd_quatf(Rig.hammerHold).inverse
    }
    // One that lay on its side turns upright in the hand.
    let grip = float3x3(simd_slerp(simd_quatf(matrix_identity_float3x3), gripTurn, gripLeft)) * Rig.hammerHold
    gripOffset *= exp(-Rig.settleRate * dt)
    gripLeft *= exp(-Rig.settleRate * dt)

    let isBack = !needsHammer && distance(limbs[0].wrist, Rig.hammerGrip) < 0.03
    hammerSeat = clamp(hammerSeat + (isBack ? dt : -dt) / 0.12, 0, 1)
    let seat = Rig.ease(hammerSeat)
    hammerPosition = mix(place + gripOffset, Rig.hammerRest, t: seat)
    hammerRotation = float3x3(
      simd_slerp(lean * simd_quatf(hand * grip), simd_quatf(Rig.hammerRestRotation), seat))
    // Halfway upright it stands on its edge, higher than the hand has it.
    hammerPosition.y = max(hammerPosition.y, Rig.lowestHammer(hammerRotation) - Rig.hammerDent * powf(abs(hammerRotation.columns.1.y), 8))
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

  /// The chips of the last blow that changed the stone, another handful every time. They shoot off low, fall, and roll
  /// on toward the camera until they are out of the picture. The rest of the time they are specks inside the stone.
  /// Older ones just lie beside it.
  private func addChips(to parts: inout [Part]) {
    let age = time - chipStart
    for i in 0..<Rig.chipCount {
      func random(_ use: Int32) -> Float { latticeHash(Int32(i), use, chipKey, seed: 91) }
      let size = mix(0.12, 0.22, random(0))
      // To the front and to the right, away from the hand that holds the stone.
      let angle = mix(0.45, 1.95, (Float(i) + random(1)) / Float(Rig.chipCount))
      let away = Vec3(cos(angle), 0, sin(angle))
      let start = Rig.workPlace + Vec3(0, 0.08, 0) + away * 0.14
      let (speed, rise) = (mix(1.8, 3.4, random(2)), mix(0.6, 2.2, random(3)))
      let floor = 0.13 * size
      let height = start.y - floor
      let landing = (rise + (rise * rise + 2 * Rig.gravity * height).squareRoot()) / Rig.gravity
      let flown = min(age, landing)
      var place = start + away * speed * flown
      // On the ground it rolls on, slower.
      let rolled = 0.7 * speed * max(0, age - landing)
      place += away * rolled
      place.y = age < landing ? start.y + rise * flown - Rig.gravity / 2 * flown * flown : floor
      let spin = Rig.rotation(yaw: angle + 9 * flown, pitch: 14 * flown * (random(4) - 0.5), roll: 12 * flown + 9 * rolled)
      let seen = place + Camera.up * (1.5 * size) - Camera.eye
      guard age >= 0 && age < 5, dot(seen, Camera.up) > -tan(Camera.fieldOfView / 2) * dot(seen, Camera.forward) else {
        parts.append(
          Part(
            mesh: MeshSlot.workStone(stage: 1), limb: 10, rotation: float3x3(diagonal: Vec3(repeating: 1e-3)),
            position: stonePosition))
        continue
      }
      parts.append(
        Part(
          mesh: MeshSlot.workStone(stage: 1), limb: 10, rotation: spin * float3x3(diagonal: Vec3(repeating: size)),
          position: place))
    }
    for (i, chip) in litter.enumerated() {
      let size = mix(0.17, 0.30, latticeHash(Int32(i), 0, 5, seed: 17))
      let flat = float3x3(diagonal: Vec3(size, size * 0.6, size))
      parts.append(
        Part(
          mesh: MeshSlot.workStone(stage: 1), limb: 10, rotation: Rig.rotation(yaw: chip.turn, pitch: 0, roll: 0) * flat,
          position: chip.place + Vec3(0, 0.07 * size, 0)))
    }
  }

  private var shellPosition: Vec3 { Vec3(body.x.position, body.y.position, body.z.position) }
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

  /// From 0 to 1 at one speed, except for a soft start and a soft end.
  private static func steady(_ t: Float) -> Float {
    let (soft, speed): (Float, Float) = (0.15, 1 / 0.85)
    if t < soft { return speed * t * t / (2 * soft) }
    if t > 1 - soft { return 1 - speed * (1 - t) * (1 - t) / (2 * soft) }
    return speed * (t - soft / 2)
  }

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
  (.idle, 6), (.edit, 9), (.worry, 4), (.thinking, 6), (.happy, 5), (.edit, 4), (.idle, 5),
  (.waiting, 8), (.read, 6), (.search, 6), (.run, 8), (.nod, 2), (.happy, 4), (.done, 4),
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
  func kind(_ part: Part, _ before: Part, _ rig: Rig) -> String {
    let firsts = [
      MeshSlot.shell, MeshSlot.upperLimb, MeshSlot.lowerLimb, MeshSlot.knuckle, MeshSlot.nearFinger,
      MeshSlot.workStone, MeshSlot.hammerStone,
    ]
    if part.limb == 10 { return "chip" }
    if part.limb == 9 && part.mesh != MeshSlot.hammerStone {
      let isInPlace = [part, before].allSatisfy { distance($0.position, rig.stoneRest) < 0.035 }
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
  let lift: [(Mood, Int)] = [(.edit, 60), (.happy, 6), (.idle, 2), (.edit, 4)]
  for (mood, seconds) in referenceScript + lift {
    rig.setMood(mood)
    for _ in 0..<seconds * 30 {
      rig.advance(steps: 4)
      let parts = rig.parts()
      for (part, before) in zip(parts, last) {
        // Behind his body he takes another stone, and unused chips are too small to see.
        if part.limb >= 9 && part.mesh != before.mesh && part.mesh == MeshSlot.workStone { continue }
        if part.limb == 10 && min(length(before.rotation.columns.0), length(part.rotation.columns.0)) < 0.01 { continue }
        let turn = simd_quatf(before.rotation.transpose * part.rotation)
        let degrees = 2 * atan2(length(turn.imag), abs(turn.real)) * 180 / .pi
        var entry = largest[kind(part, before, rig)] ?? (0, 0)
        entry.move = max(entry.move, distance(part.position, before.position))
        entry.turn = max(entry.turn, degrees)
        largest[kind(part, before, rig)] = entry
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
  rig.setMood(.edit)
  let (stone, hand) = (Rig.workStonePart, 12..<19)  // the knuckle and the fingers of the left hand
  /// Where the hand is, as the stone sees it.
  func grip(_ parts: [Part]) -> [Vec3] {
    hand.map { parts[stone].rotation.transpose * (parts[$0].position - parts[stone].position) }
  }
  func yaw(_ parts: [Part]) -> Float {
    let side = parts[stone].rotation.columns.0
    return atan2(-side.z, side.x) * 180 / .pi
  }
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
    let offset = distance(parts[stone].position, rig.stoneRest)
    // The jolt takes a few steps to fade, and a new stage rises a little.
    if offset > 0.004 && distance(parts[stone].position, last[stone].position) > 0.004 && step - (blows.last ?? -100) > 30 {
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
    if distance(now, before) > 0.002 && step - (taps.last ?? -100) > 30 { taps.append(step) }
    tapJolt = max(tapJolt, distance(now, rig.stoneRest))
  }
  // The first one after a break is as light as the others.
  for (mood, seconds) in [(Mood.idle, Float(2)), (.edit, 5)] {
    rig.setMood(mood)
    for _ in 0..<Int(seconds * Rig.stepsPerSecond) {
      rig.advance(steps: 1)
      tapJolt = max(tapJolt, distance(rig.parts()[stone].position, rig.stoneRest))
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
  /// Counts down after a strike may have been cut short.
  private var strikeSteps = 0

  /// Since the mood changed.
  private var moodSteps = 0

  /// The furthest a limb gets within 1/120 s. Nothing is left out, so this one also sees a strike that jumps.
  private(set) var move: Float = 0
  /// In units per second, hammer strikes aside, and how much that changes within 1/120 s.
  private(set) var speed: Float = 0
  private(set) var jolt: Float = 0
  /// How far the hammer stone moves without a closed hand around it, unless he drops it to ask something.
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
  }

  /// Goes on without what it has seen in the shell so far.
  mutating func forgetDepth() { depth = 0 }

  mutating func show(_ mood: Mood, steps: Int) {
    if mood != rig.mood { moodSteps = 0 }
    rig.setMood(mood)
    for _ in 0..<steps { step() }
  }

  mutating func show(_ mood: Mood, seconds: Float) {
    show(mood, steps: Int(seconds * Rig.stepsPerSecond))
  }

  /// How many seconds it takes until both hands have come to rest out at his sides, and how far the feet slide
  /// until then and while he shrugs once more.
  mutating func raiseHands() -> (time: Float, slide: Float) {
    let before = last
    var (arrival, slide) = (Float.infinity, Float(0))
    for step in 1...1600 {
      show(.waiting, steps: 1)
      let (right, left) = (last[LimbWatch.knuckle(0)].position, last[LimbWatch.knuckle(1)].position)
      let areUp = min(right.y, left.y) > 1.2 && min(right.x, -left.x) > 1
      if areUp && max(length(lastVelocity[0]), length(lastVelocity[1])) < 0.6 { arrival = min(arrival, Float(step) / Rig.stepsPerSecond) }
      for limb in 2..<Rig.limbCount {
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
      show(.edit, steps: 1)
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
      // The hand with the stone stays a little lower.
    } while (last[LimbWatch.knuckle(0)].position.y < 2 || last[LimbWatch.knuckle(1)].position.y < 1.75) && steps < 1200
    return Float(steps) / Rig.stepsPerSecond
  }

  private mutating func step() {
    let wasFalling = rig.isHammerFalling
    rig.advance(steps: 1)
    let parts = rig.parts()
    guard parts.allSatisfy({ $0.isFinite }) else {
      move = .infinity
      return
    }
    let hammer = parts[LimbWatch.hammer].position
    let isLifted = hammer.y > hammerRest + 0.05
    strikeSteps = rig.mood.isWork && isLifted ? 40 : max(0, strikeSteps - 1)
    for limb in 0..<Rig.limbCount {
      let knuckle = LimbWatch.knuckle(limb)
      let way = parts[knuckle].position - last[knuckle].position
      let velocity = way * Rig.stepsPerSecond
      move = max(move, length(way))
      // A blow or a knock goes through both hands.
      let isHit = limb < 2 && rig.impact > 0.001
      if !isHit && (limb > 0 || strikeSteps == 0) {
        speed = max(speed, length(velocity))
        jolt = max(jolt, distance(velocity, lastVelocity[limb]))
      }
      lastVelocity[limb] = velocity
    }

    // Three fingertips far apart make an open hand.
    let tips = LimbWatch.fingertips.map { parts[$0].position }
    let middle = (tips[0] + tips[1] + tips[2]) / 3
    let isClosed = distance(tips[0], middle) < 0.175
    // On one that stands on the ground the hand lies further up.
    let isStanding = hammer.y < Rig.hammerRest.y + 0.05
    let isNear = distance(parts[LimbWatch.knuckle(0)].position, hammer) < (isStanding ? 0.44 : 0.32)
    if !(isClosed && isNear) && !wasFalling && !rig.isHammerFalling { looseHammer += distance(hammer, last[LimbWatch.hammer].position) }
    // A stone in his hand moves too, but it does not start with a jerk.
    let (stone, before) = (parts[Rig.workStonePart].position, last[Rig.workStonePart].position)
    hasStruck = !rig.isCarrying && distance(stone, before) > 0.004 && distance(before, rig.stoneRest) < 0.002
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
/// is how deep a limb gets into the shell when moods interrupt each other, `pose-in-shell` how deep once he has
/// settled in a mood, and `raised-in-shell` the same on the way out of waiting. `horn` is how
/// far his rear knee shows above the shell, `sway-horn` the same from other times of his slow sway, and
/// `hasty-horn` when he is interrupted halfway. `picture-side` is how close a hand gets to the picture's edge,
/// which is 1. `hands-up` and `feet` tell how he gets from idle to waiting. `early-cheer` and `late-cheer` are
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
        // One kind of work follows another at its own time.
        if !(from.isWork && to.isWork) { reaction = min(reaction, moves.max()!) }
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
  // Off his shell he fetches every stone in another way.
  var fetches: [(work: Float, cheer: Mood, wait: Float)] = []
  for work in [6, 10, 14, 18] as [Float] {
    for cheer in [Mood.done, .happy] { for wait in [2, 3, 5] as [Float] { fetches.append((work, cheer, wait)) } }
  }
  var fetched = [[LimbWatch]](repeating: [], count: fetches.count)
  fetched.withUnsafeMutableBufferPointer { fetched in
    nonisolated(unsafe) let fetched = fetched
    DispatchQueue.concurrentPerform(iterations: fetches.count) { [fetches] i in
      var before = LimbWatch()
      before.show(.idle, seconds: 2)
      before.show(.edit, seconds: fetches[i].work)
      before.show(fetches[i].cheer, seconds: fetches[i].wait)
      for to in Mood.allCases where to != fetches[i].cheer {
        var watch = before
        watch.show(to, seconds: 2.6)
        fetched[i].append(watch)
      }
    }
  }
  for watch in fetched.joined() { depth = max(depth, watch.depth) }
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
        if mood == .edit && !other.isWork { lateStrike = max(lateStrike, watch.timeToStrike()) }
        if mood != .edit { watch.show(mood, seconds: 0.5) }
        add(watch)
      }
    }
  }

  // And what he does all the time in every mood.
  var poseDepth: Float = 0
  for mood in Mood.allCases {
    var watch = LimbWatch()
    watch.show(mood, seconds: 4)
    watch.forgetDepth()
    watch.show(mood, seconds: 40)
    poseDepth = max(poseDepth, watch.depth)
  }

  var happy = LimbWatch()
  happy.show(.happy, seconds: 1.8)
  var idle = LimbWatch()
  idle.show(.idle, seconds: 4)
  let raised = idle.raiseHands()
  // Good news about a carved stone at any moment of his work.
  var working = LimbWatch()
  working.show(.edit, seconds: 25)
  var cheers: [Float] = []
  for _ in 0..<160 {
    working.show(.edit, steps: 6)
    var watch = working
    cheers.append(watch.timeToCheer())
  }
  let results = [
    ("limb-step", move), ("limb-speed", speed), ("limb-jolt", jolt), ("reaction", reaction),
    ("first-strike", happy.timeToStrike()), ("late-strike", lateStrike), ("loose-hammer", looseHammer),
    ("limb-in-shell", depth), ("pose-in-shell", poseDepth), ("raised-in-shell", raisedDepth), ("horn", calmHorn),
    ("sway-horn", swayHorn), ("hasty-horn", horn),
    ("picture-side", side), ("hands-up", raised.time), ("feet", raised.slide),
    ("early-cheer", cheers.min()!), ("late-cheer", cheers.max()!),
  ]
  for (name, value) in results { print(name, String(format: "%.3f", value)) }
}

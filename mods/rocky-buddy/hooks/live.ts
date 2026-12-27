// The live Rocky: a small native helper (renderer/) draws him, and this file starts it, feeds it and ends it.
//
// The first half is rules, pure functions that need no process, terminal or clock. The second half owns the one
// helper. The pane (register.tsx) calls `wantLive` with every draw and `pulseLive` with every stamp of its ticker;
// the helper runs only while both keep coming, so it cannot outlive the pane.
import { read } from 'claude-code'
import type { Child, EngineInterface, StateDollar, UiBlitArgs, UiBlitResult } from 'claude-code'

import type { HelperMood } from '../types'

// ---- the rules ----------------------------------------------------------------

/** Every number that decides how much power the live Rocky may use. */
export const POWER = {
  /** Something is happening. */
  activeFps: 30,
  idleFps: 15,
  /** A question to the person is news for this long. Left open after that, it costs what idle does. */
  waitingActiveMs: 5000,
  /** So is a command that runs on, but he never rests over that in front of the person: it would look stuck. */
  runningActiveMs: 5000,
  /** The terminal window is not in front. */
  blurredFps: 10,
  /** The most on battery. */
  batteryFps: 15,
  /** GPU milliseconds for a frame: 20 rays for a pixel on a fast Mac. More costs twice the power, and looks the same. */
  budgetMs: 8,
  /** Idle this long with no change: the helper rests, which frees most of its memory. */
  idlePauseMs: 45_000,
  blurredPauseMs: 20_000,
  /** The terminal does not tell its focus, and a turn has had no news for this long: nobody looks on. */
  unknownPauseMs: 30 * 60_000,
  /** How old the answer about the battery may get. */
  batteryCheckMs: 60_000,
} as const

/** How often the helper may be started again after it died. */
export const RESTARTS = { max: 3, windowMs: 5 * 60_000 } as const

/** With reduced motion: how long he gets to reach a new pose, which is then shown as a still picture. */
export const STILL_SETTLE_MS = 1200

/** The budget the helper has until it is told another one. */
const FIRST_BUDGET_MS = 12

type Focus = 'focused' | 'blurred' | 'unknown'
export type Plan = { mood: HelperMood; fps: number; budget: number; paused: boolean }
type Size = { width: number; height: number }

/** What the helper should do now. `quietMs` is the time since Rocky last changed. */
export const planFor = (now: {
  mood: HelperMood
  quietMs: number
  focus: Focus
  battery: boolean
  still: boolean
}): Plan => {
  const blurred = now.focus === 'blurred'
  const isRunning = now.mood === 'working run'
  const calm =
    now.mood === 'idle' ||
    now.mood === 'done' ||
    now.mood === 'stopped' ||
    (now.mood === 'waiting' && now.quietMs >= POWER.waitingActiveMs) ||
    (isRunning && now.quietMs >= POWER.runningActiveMs)
  const fps = blurred ? POWER.blurredFps : calm ? POWER.idleFps : POWER.activeFps
  const longest = now.focus === 'unknown' ? POWER.unknownPauseMs : Infinity
  const rest = blurred ? POWER.blurredPauseMs : isRunning ? longest : POWER.idlePauseMs
  return {
    mood: now.mood,
    fps: now.battery ? Math.min(fps, POWER.batteryFps) : fps,
    budget: POWER.budgetMs,
    // Twice the settling time: the still picture is taken in the second half.
    paused: now.still ? now.quietMs >= 2 * STILL_SETTLE_MS : calm && now.quietMs >= rest,
  }
}

/** The lines that bring the helper from one plan to the next. Where its plan is not known, all are said. */
export const commandsFor = (from: (Plan & Size) | undefined, to: Plan & Size): string =>
  [
    from?.paused !== false && !to.paused && 'resume',
    from?.mood !== to.mood && `mood ${to.mood}`,
    from?.fps !== to.fps && `fps ${to.fps}`,
    from?.budget !== to.budget && `budget ${to.budget}`,
    (from?.width !== to.width || from.height !== to.height) && `size ${to.width} ${to.height}`,
    !from?.paused && to.paused && 'pause',
  ]
    .filter(line => line !== false)
    .map(line => `${line}\n`)
    .join('')

type FrameLine = Size & { slot: number; n: number }

// The helper takes 64 to 1024 pixels a side and draws at most 640 x 640 of them.
const MIN_SIDE = 64
const MAX_SIDE = 1024
const MAX_PIXELS = 640 * 640

const FRAME_LINE = /^frame ([0-5]) (\d{1,10}) (\d{1,4}) (\d{1,4})$/
const LONGEST_LINE = 200

/** Reads what the helper printed. Text comes in pieces, so `rest` is the unfinished line to pass in next time. */
export const readOutput = (rest: string, text: string): { rest: string; frame: FrameLine | undefined } => {
  const lines = (rest + text).split('\n')
  const last = lines.pop() ?? ''
  let frame: FrameLine | undefined
  for (const line of lines) {
    const found = FRAME_LINE.exec(line)
    if (!found) continue
    const [slot = 0, n = 0, width = 0, height = 0] = found.slice(1).map(Number)
    if ([width, height].every(side => side >= 1 && side <= MAX_SIDE)) frame = { slot, n, width, height }
  }
  return { rest: last.length > LONGEST_LINE ? '' : last, frame }
}

/** `crashes` are the times the helper died, the latest included. */
export const mayRestart = (crashes: readonly number[], now: number) =>
  crashes.filter(at => at > now - RESTARTS.windowMs).length <= RESTARTS.max

export const isOnBattery = (pmset: string) => /drawing from 'Battery Power'/.test(pmset)

const USUAL_CELL: Size = { width: 16, height: 34 }

/** The pixels for a box of terminal cells. */
export const pictureSize = (box: { columns: number; rows: number }, cell: Size | undefined): Size => {
  const { width, height } = cell && cell.width > 0 && cell.height > 0 ? cell : USUAL_CELL
  const wide = box.columns * width
  const tall = box.rows * height
  const scale = Math.min(1, Math.sqrt(MAX_PIXELS / (wide * tall)), MAX_SIDE / Math.max(wide, tall))
  const side = (length: number) => Math.max(MIN_SIDE, Math.floor(length * scale))
  return { width: side(wide), height: side(tall) }
}

/** A name for a build, from its sources: two rounds of FNV-1a. Not a protection against anybody. */
export const buildKey = (files: readonly (readonly [name: string, text: string])[]): string => {
  const all = [...files]
    .sort(([a], [b]) => (a < b ? -1 : 1))
    .map(([name, text]) => `${name}\n${text.length}\n${text}`)
    .join('')
  const round = (seed: number) => {
    let hash = seed
    for (let i = 0; i < all.length; i++) hash = Math.imul(hash ^ all.charCodeAt(i), 0x01000193)
    return (hash >>> 0).toString(16).padStart(8, '0')
  }
  return round(0x811c9dc5) + round(0x9e3779b9)
}

/** Whether the option `live` lets a program be built and run: only a plain yes does, or nothing, the default. */
export const isLiveOn = (option: unknown) => option === undefined || option === true

/**
 * Whether a build that ended so would fail again. One that was ended from outside says nothing about the sources:
 * its code is null or 128 and up, or 1 when only the compiler below `swiftc` was killed. No code: it took too long.
 */
export const isSourcesFault = (code: number | null | undefined, complaint: string) =>
  code === undefined || (code !== null && code < 128 && !/due to signal/.test(complaint))

/** A process id as macOS has them. */
const PROCESS_ID = /^[1-9]\d{0,4}$/

/** The frame folders (named by process id) whose process is gone. */
export const deadFolders = (
  entries: readonly { name: string; kind: string }[],
  own: string,
  alive: ReadonlySet<string>,
) =>
  entries
    .filter(({ name, kind }) => kind === 'dir' && PROCESS_ID.test(name) && name !== own && !alive.has(name))
    .map(({ name }) => name)

/** The command without anything of the session's environment: no tokens, and no PATH with another `swiftc`. */
const withOnly = (variables: Readonly<Record<string, string | undefined>>, command: readonly string[]) => [
  '/usr/bin/env',
  '-i',
  ...Object.entries(variables).flatMap(([name, value]) => (value === undefined ? [] : [`${name}=${value}`])),
  ...command,
]

// ---- the helper -----------------------------------------------------------------

/** The words of a refused blit when the pane is closed or being resized. It passes. */
export const NOT_MOUNTED = /\bmounted\b/i
// The first file is refused while the terminal is asked whether it can read files here.
const ASK_AGAIN = /\bblit again\b/i
const MAX_REFUSALS = 8
/** Not drawn for this long (a draw comes with every stamp, about 415 ms): the pane is gone. */
const UNDRAWN_MS = 2000
/** So many frames without a stamp: nobody asks the work guard any more. */
const MAX_UNWATCHED = 300
/** So many stamps in a row that could not tell the helper: it is not listening. */
const MAX_LOSSES = 10

// Claude Code ended the hook that made the call (a draw that a newer one replaced, a turn the person stopped).
const isAborted = (error: unknown) => /\$\.\w[\w.]*(?:\(.*\))? aborted\b/.test(String(error))
/** How long the helper may take to leave by itself. */
const LEAVE_MS = 600
const BUILD_MS = 5 * 60_000
/** How much of what the compiler says is kept. It names the cause at the end. */
const MAX_COMPLAINT = 4000
const DAY_MS = 24 * 60 * 60_000
const NO_GPU = 3
const FRAME_FILES = ['0', '1', '2', '3', '4', '5', 'next'].map(name => `${name}.rgba`)

type Picture = Size & { file: string; format: 'rgba'; generation: number }

export type LiveDollar = StateDollar &
  Pick<EngineInterface, 'process' | 'fs' | 'settings' | 'clock' | 'session' | 'env'> & {
    plugin: { root: string }
    ui: Pick<EngineInterface['ui'], 'log' | 'open' | 'close'> & { blit: (args: UiBlitArgs) => Promise<UiBlitResult> }
  }

type Helper = {
  token: Child
  folder: string
  /** Added to the frame number: no picture of an earlier helper has the same generation. */
  firstGeneration: number
  sent: Plan & Size
  /** A command was lost, so what the helper does is not known. */
  isUnsure: boolean
  /** How many stamps in a row could not tell it. */
  losses: number
  rest: string
  newest?: FrameLine
  /** When the first frame came. Nothing rests before that. */
  startedAt?: number
  isShowing: boolean
  shown?: Picture
  /** The change whose still picture is shown (with reduced motion). */
  stillOf?: number
  refusals: number
  unwatched: number
  gone: Promise<void>
}

/** The plugin's data folder, and the process of this session. */
type Home = { data: string; pid: string }
type Place = Home & { program: string }

/** What a draw of the pane asks for. `change` differs whenever Rocky changed. */
type Wanted = { mood: HelperMood; change: string; size: Size }

/** What the pane does for the helper. */
export type PaneSide = {
  allowed: () => Promise<boolean>
  /** The first live picture is on the screen. */
  onShown: () => void
  /** The live pictures ended, though the pane is still wanted. */
  onLost: () => void
}

/** The keyed Image the pictures go to. */
export const TARGET = { requestId: 'rocky', key: 'rocky' } as const

// What is done with the `$` of the pane's ticker. When a newer draw takes the place of one, Claude Code aborts what
// that one started with its own `$`: a command to the helper, its start, a build. So a draw only says what it wants.
type Lent = {
  start: () => Promise<void>
  send: (token: Child, text: string) => Promise<void>
  close: (token: Child) => Promise<unknown>
  tidy: () => void
}
let lent: Lent | undefined
// Children that could not be closed, because the `$` at hand was aborted. The next ticker does it, or `stopLive`.
const unclosed = new Set<Child>()
let pane: PaneSide | undefined
let off = false // for the rest of the session
let wanted: Wanted | undefined
let helper: Helper | undefined
let starting: Promise<void> | undefined
let leaving: Promise<void> | undefined
let crashes: number[] = []
let aborts: number[] = [] // the starts that were aborted: they wait, but he is not given up for them
let place: Place | undefined
let hasSwept = false
let isTidied = false
let builder: Child | undefined
let stops = 0 // how often `stopLive` was called

let now = 0 // the clock at the last stamp
let isDrawn = false // since the last stamp
let drawnAt = 0
let changes = 0
let changedAt: number | undefined // unknown until the next stamp
let focus: Focus = 'unknown'
let battery = false
let batteryAt = Number.NEGATIVE_INFINITY
let still = false

function giveUp($: LiveDollar, why: string) {
  off = true
  note($, `no live Rocky, ${why}`)
}

// One line in the debug log for what goes wrong without the person noticing.
export function note($: LiveDollar, what: string) {
  $.ui.log(`rocky-buddy: ${what}`, { to: 'debug' })
}

const quietMs = (h: Helper) =>
  changedAt === undefined || h.startedAt === undefined ? 0 : now - Math.max(changedAt, h.startedAt)

// Ends a child. One that is left open would hold the frames' folder, and no new helper could start.
async function close($: LiveDollar, token: Child) {
  try {
    await $.process.close({ token }).catch(error => (lent ? lent.close(token) : Promise.reject(error)))
  } catch {
    unclosed.add(token)
  }
}

// A new helper waits for this.
function closeLeft($: LiveDollar) {
  if (unclosed.size === 0) return
  const left = [...unclosed]
  unclosed.clear()
  leaving = Promise.all([leaving, ...left.map(token => close($, token))]).then(() => {})
}

const withNow = (times: readonly number[]) => [...times, now].slice(-RESTARTS.max - 1)

// Tells the helper what is new. If that is lost, the next stamp tells it everything, as it is by then.
function steer(isStamp = false) {
  const h = helper
  if (!h || !wanted || !lent) return
  const next = { ...planFor({ mood: wanted.mood, quietMs: quietMs(h), focus, battery, still }), ...wanted.size }
  // A helper that takes no more commands is dead, and `listen` hears of that. In case it does not: no more repeating.
  const from = isStamp && h.isUnsure && h.losses < MAX_LOSSES ? undefined : h.sent
  const text = commandsFor(from, next)
  if (text === '') return
  h.sent = next
  if (!from) h.isUnsure = false
  lent.send(h.token, text).then(
    () => {
      h.losses = 0
    },
    () => {
      h.isUnsure = true
      if (isStamp) h.losses++
    },
  )
}

// Shows the newest frame, and then the one that came meanwhile.
async function show($: LiveDollar, h: Helper) {
  if (h.isShowing) return
  h.isShowing = true
  try {
    while (h.newest && h === helper) {
      if (still && (h.stillOf === changes || quietMs(h) < STILL_SETTLE_MS)) return
      const change = changes
      const { slot, n, width, height } = h.newest
      h.newest = undefined
      const picture: Picture = {
        file: `${h.folder}/${slot}.rgba`, format: 'rgba', width, height, generation: h.firstGeneration + n,
      }
      const { deny } = await $.ui.blit({ ...TARGET, source: picture })
      if (h !== helper) return
      if (deny === undefined) {
        const isFirst = h.shown === undefined
        h.refusals = 0
        h.shown = picture
        h.stillOf = change
        if (isFirst) pane?.onShown()
      } else if (!ASK_AGAIN.test(deny) && !NOT_MOUNTED.test(deny) && ++h.refusals >= MAX_REFUSALS) {
        giveUp($, deny)
        await stopLive($)
        pane?.onLost()
      }
    }
  } finally {
    h.isShowing = false
  }
}

// Follows the helper until it ends.
async function listen($: LiveDollar, h: Helper) {
  let code: number | null = null
  let complaint = ''
  try {
    for (;;) {
      const piece = await $.process.read({ token: h.token })
      if ('exit' in piece) {
        code = piece.exit.code
        break
      }
      if (!('text' in piece)) continue
      if (piece.stream === 'stderr') {
        complaint = (complaint + piece.text).slice(0, 300)
        continue
      }
      const { rest, frame } = readOutput(h.rest, piece.text)
      h.rest = rest
      if (!frame) continue
      h.newest = frame
      h.startedAt ??= now
      if (++h.unwatched > MAX_UNWATCHED) void stopLive($)
      else void show($, h).catch(() => {})
    }
  } catch (error) {
    complaint = complaint || String(error)
    await close($, h.token) // nobody would read it any more
  }
  if (h !== helper) return
  // It died, or Claude Code is leaving: that ends the helper before `session.end` is heard.
  helper = undefined
  leaving = removeFrames($, h.folder).catch(() => {})
  crashes = withNow(crashes)
  if (code === NO_GPU) giveUp($, 'this GPU cannot draw him')
  else if (!mayRestart(crashes, now)) giveUp($, `the helper keeps ending (${code}) ${complaint}`)
  else note($, `the helper ended (${code}) ${complaint}`)
  // The pane's next draw starts another one, unless it is off.
  pane?.onLost()
}

// Undefined where the helper cannot run.
async function findHome($: LiveDollar): Promise<Home | undefined> {
  const { sysname, machine } = await $.session.machine()
  if (sysname !== 'Darwin' || machine !== 'arm64') return undefined
  const { CLAUDE_PLUGIN_DATA: data, CLAUDE_PID: pid } = await $.process.hookEnv()
  return data && pid && PROCESS_ID.test(pid) ? { data, pid } : undefined
}

// The program that belongs to the sources as they are now.
async function programFor($: LiveDollar, { data }: Home) {
  const sources = (await $.fs.list(`${$.plugin.root}/renderer`))
    .map(({ name }) => name)
    .filter(name => name.endsWith('.swift') || name === 'build.sh')
  const texts = await Promise.all(
    sources.map(async name => [name, await $.fs.read(`${$.plugin.root}/renderer/${name}`)] as const),
  )
  return `${data}/renderer-${buildKey(texts)}`
}

async function removeFiles($: LiveDollar, folder: string, isOld: (name: string, mtimeMs: number) => boolean) {
  for (const { name, kind, mtimeMs } of await $.fs.list(folder)) {
    if (kind === 'file' && isOld(name, mtimeMs)) await $.fs.remove(`${folder}/${name}`).catch(() => {})
  }
}

// Runs the build to its end. The code is null where something ended it, and undefined where it took too long.
async function runBuilder($: LiveDollar, token: Child) {
  let isLate = false
  let complaint = ''
  const limit = $.clock.after(BUILD_MS, () => {
    isLate = true
    void close($, token)
  })
  try {
    for (;;) {
      const piece = await $.process.read({ token })
      if ('exit' in piece) return { code: isLate ? undefined : piece.exit.code, complaint }
      if ('text' in piece && piece.stream === 'stderr') complaint = (complaint + piece.text).slice(-MAX_COMPLAINT)
    }
  } catch (error) {
    if (isAborted(error) && !isLate) throw error // whatever it had said: this was no failure
    return { code: isLate ? undefined : null, complaint: complaint || String(error) }
  } finally {
    limit.cancel()
    await close($, token)
  }
}

// Builds the program. False when that was cut short: by `stopLive`, or by sources that changed meanwhile.
async function build($: LiveDollar, home: Place): Promise<boolean> {
  const { data, pid, program } = home
  // A build that fails would do so in every session: it is tried once a day.
  const failure = `${program}.failed`
  const failed = await $.fs.stat(failure).catch(() => undefined)
  if (failed && failed.mtimeMs > (await $.clock.now()) - DAY_MS) {
    throw new Error(`the build failed less than a day ago, see ${failure}`)
  }
  // Without the developer tools `swiftc` opens a dialog that offers to install them. This asks without one.
  const tools = await $.process.run(withOnly({}, ['/usr/bin/xcode-select', '-p']))
  if (tools.exitCode !== 0) throw new Error('the developer tools are not installed')

  const variables = { HOME: await $.env.get('HOME'), TMPDIR: await $.env.get('TMPDIR'), PATH: '/usr/bin:/bin' }
  // Built under a name of this session, so nobody runs it before its sources were looked at again.
  const draft = `${program}.${pid}`
  const command = ['/bin/bash', `${$.plugin.root}/renderer/build.sh`, draft]
  if (!(await pane?.allowed()) || !wanted || off) return false
  const begun = stops
  try {
    const { token } = await $.process.open({ argv: withOnly(variables, command), cwd: data })
    builder = token
    if (stops !== begun) await close($, token)
    const { code, complaint } = await runBuilder($, token)
    if (stops !== begun) return false
    if (code !== 0) {
      const reason = code === undefined ? 'took too long' : complaint
      if (isSourcesFault(code, complaint)) await $.fs.write(failure, `${reason}\n`)
      throw new Error(`the build failed (${code}) ${reason.slice(-300)}`)
    }
    if ((await programFor($, home)) !== program) {
      place = undefined
      return false
    }
    await $.fs.rename(draft, program)
    return true
  } finally {
    builder = undefined
    await removeFiles($, data, name => {
      const path = `${data}/${name}`
      return path === draft || path.startsWith(`${draft}.new.`)
    }).catch(() => {})
  }
}

async function removeFrames($: LiveDollar, folder: string) {
  await removeFiles($, folder, name => FRAME_FILES.includes(name))
  await $.fs.remove(folder)
}

// Clears what ended sessions and older versions left: builds (but not a fresh one, which another session may be
// making or using) and frame folders. `program` stays.
async function sweep($: LiveDollar, { data, pid }: Home, program?: string) {
  const day = (await $.clock.now()) - DAY_MS
  await removeFiles($, data, (name, mtimeMs) =>
    name.startsWith('renderer-') && `${data}/${name}` !== program && mtimeMs < day)

  const entries = await $.fs.list(`${data}/frames`).catch(() => [])
  const pids = deadFolders(entries, pid, new Set())
  if (pids.length === 0) return
  const { stdout } = await $.process.run(['/bin/ps', '-o', 'pid=', '-p', [pid, ...pids].join(',')])
  const alive = new Set(stdout.split(/\s+/))
  if (!alive.has(pid)) throw new Error('ps does not even see this session')
  for (const name of deadFolders(entries, pid, alive)) await removeFrames($, `${data}/frames/${name}`).catch(() => {})
}

function sweepOnce($: LiveDollar, home: Home, program?: string) {
  if (hasSwept) return
  hasSwept = true
  sweep($, home, program).catch(error => note($, `old files stay: ${error}`))
}

async function checkBattery($: LiveDollar) {
  batteryAt = now
  const { stdout } = await $.process.run(['/usr/bin/pmset', '-g', 'batt'])
  battery = isOnBattery(stdout)
}

// The setting, or the computer's own where that is not set.
async function checkMotion($: LiveDollar) {
  const setting = await $.settings.read({ key: 'prefersReducedMotion' })
  if (typeof setting === 'boolean') {
    still = setting
    return
  }
  const { stdout } = await $.process.run([
    '/usr/bin/defaults', 'read', 'com.apple.Accessibility', 'ReduceMotionEnabled',
  ])
  still = stdout.trim() === '1'
}

async function start($: LiveDollar) {
  await leaving
  if (!(await pane?.allowed())) return
  await checkMotion($).catch(error => note($, `cannot tell about reduced motion: ${error}`))
  if (!place) {
    const home = await findHome($)
    if (!home) return giveUp($, 'this is not a Mac with Apple silicon')
    place = { ...home, program: await programFor($, home) }
  }
  const { data, pid, program } = place
  sweepOnce($, place, program)
  if (!(await $.fs.exists(program)) && !(await build($, place))) return
  await $.process.run(['/bin/mkdir', '-p', '-m', '700', `${data}/frames`])
  const firstGeneration = (await $.clock.now()) * 1000

  // Asked last: the pane may have closed, or the session moved or ended, while all that ran.
  if (!(await pane?.allowed()) || !wanted || off) return
  const { size } = wanted
  const folder = `${data}/frames/${pid}`
  const renderer = `${$.plugin.root}/renderer`
  const command = [
    program, 'run', '--assets', `${renderer}/assets/rocky.bin`, '--shader', `${renderer}/trace.metal`,
    '--out', folder, '--width', `${size.width}`, '--height', `${size.height}`, '--fps', `${POWER.activeFps}`,
  ]
  const { token } = await $.process.open({ argv: withOnly({}, command), cwd: data })
  const sent = { mood: 'idle', fps: POWER.activeFps, budget: FIRST_BUDGET_MS, paused: false, ...size } as const
  let isGone = () => {}
  const h: Helper = {
    token, folder, sent, isUnsure: false, losses: 0, rest: '', isShowing: false, refusals: 0, unwatched: 0,
    firstGeneration,
    gone: new Promise(resolve => {
      isGone = resolve
    }),
  }
  helper = h
  void listen($, h).catch(() => {}).finally(isGone)
  if (!wanted || off) return stopLive($) // closed while it opened
  steer()
}

/** The pane's ticker lends its `$`, which no draw can end. `side` is made with the same one. */
export function lendLive($: LiveDollar, side: PaneSide) {
  pane = side
  lent = {
    start: () => start($).catch(error => {
      if (!isAborted(error)) return giveUp($, String(error))
      aborts = withNow(aborts) // the next draw tries again, but not for ever
    }),
    send: async (token, text) => {
      await $.process.send({ token, text })
    },
    close: async token => $.process.close({ token }),
    tidy: () => tidy($),
  }
  closeLeft($)
}

/** A draw of the pane with the option off: nothing is built or drawn, but old files go and the motion setting counts. */
export function withoutLive() {
  if (isTidied || !lent) return
  isTidied = true
  lent.tidy()
}

function tidy($: LiveDollar) {
  checkMotion($).catch(error => note($, `cannot tell about reduced motion: ${error}`))
  findHome($)
    .then(home => home && sweepOnce($, home))
    .catch(error => note($, `old files stay: ${error}`))
}

/** Every draw of the pane on a terminal that shows pictures. */
export function wantLive(next: Wanted) {
  if (off) return
  isDrawn = true
  if (wanted?.change !== next.change) {
    changes++
    changedAt = undefined
  }
  wanted = next
  if (helper) return steer()
  if (starting || !lent || !mayRestart(aborts, now)) return
  starting = lent.start().finally(() => {
    starting = undefined
  })
}

/** Every stamp of the pane's ticker, after it asked the work guard. */
export async function pulseLive($: LiveDollar, at: number) {
  now = at
  changedAt ??= at
  if (isDrawn) drawnAt = at
  isDrawn = false
  if (wanted && at - drawnAt > UNDRAWN_MS) return stopLive($)
  const h = helper
  if (!h) return
  h.unwatched = 0
  focus = (await read($, { plugin: 'engine', key: 'focus' }).catch(() => undefined)) ?? 'unknown'
  if (!h.sent.paused && at - batteryAt >= POWER.batteryCheckMs) checkBattery($).catch(error => note($, `cannot tell about the battery: ${error}`))
  steer(true)
  if (still) void show($, h).catch(() => {})
}

/** Ends the helper or its build, and resolves when it is gone. A session that is over gets no other one. */
export async function stopLive($: LiveDollar, isOver = false) {
  wanted = undefined
  stops++
  if (isOver) off = true
  if (builder) {
    await close($, builder)
    await starting // it clears up
  }
  closeLeft($)
  const h = helper
  helper = undefined
  if (!h) return leaving
  const others = leaving
  leaving = (async () => {
    await $.process.send({ token: h.token, text: 'quit\n' }).catch(() => {})
    await Promise.race([h.gone, $.clock.sleep(LEAVE_MS).catch(() => {})])
    await close($, h.token) // had it left already, this does nothing
    await removeFrames($, h.folder).catch(() => {}) // a later session clears it
    await others
  })()
  return leaving
}

/** The live picture on the screen, for a draw of the pane. */
export const livePicture = () => helper?.shown

/** Whether the person asked for less motion. Known once the helper was asked for. */
export const isMotionReduced = () => still

/** A new session may try again. */
export const renewLive = () => {
  off = false
  crashes = []
  aborts = []
}

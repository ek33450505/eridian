import { atom, read, update } from 'claude-code'
import type {
  EngineInterface,
  PluginOptions,
  Register,
  SessionState,
  StateDollar,
} from 'claude-code'

import type { Fallback, Frame, Friends, HelperMood, Mood, OwnMood, RockyMood, Work } from '../types'
import { isLiveOn, isMotionReduced, lendLive, livePicture, note, NOT_MOUNTED, pictureSize, pulseLive, renewLive, stopLive, TARGET, wantLive, withoutLive } from './live'
import type { LiveDollar, PaneSide } from './live'
import { agentOutcome, agentStatus, isDone, isPersonAsk, outcomeFor } from './outcome'
import type { Kind } from './outcome'

const { requestId: PANE, key: IMAGE_KEY } = TARGET
const TITLE = 'Rocky'
// The one ticker runs at the picture's frame rate (12 fps) while blits land.
// Only every fifth tick writes the frame atom (about 415 ms), which is what the
// ASCII art animates from, what expiry reads, and what says the ticker is alive.
// While blits are refused (no pane to draw into) the ticker is recreated at the
// stamp period, one tick per stamp, until a blit lands.
const FAST_MS = 83
const WRITE_EVERY = 5
const SLOW_MS = FAST_MS * WRITE_EVERY // 415
// A stamp lands every SLOW_MS at either rate, so a ticker whose last stamp is
// older than this (over three of them) is dead.
const LIVE_MS = 1350
const HAPPY_MS = 4000
// A mood is shown this long after its last write, then reads as idle. The
// expiry is a time in state, checked at draw, so no decay write has to land;
// what it does depend on is the ticker, which stamps the clock into the frame.
// A dead ticker is revived by the next turn, tool call or /rocky. Thinking is
// long because a model turn can be silent for minutes.
const TTL_MS: Record<OwnMood, number> = {
  idle: 0,
  thinking: 120000,
  working: 20000,
  worry: 20000,
  happy: HAPPY_MS,
}
const FRAMES = 12 // the pictures' frames per mood, and a multiple of the ASCII art's

// One formula for which picture frame is showing, for the pane's draw and the
// ticker alike: `n` is the stamped frame counter and `k` the ticks since it.
// Clamped to 0..FRAMES-1, whatever a stored `n` holds (a negative, fractional
// or non-numeric one from a corrupt value included).
const clampFrame = (x: number) => (Number.isFinite(x) ? ((Math.floor(x) % FRAMES) + FRAMES) % FRAMES : 0)
const pictureFrame = (n: number, k: number) => clampFrame(n * WRITE_EVERY + k)

const MOOD_NAMES: readonly string[] = ['idle', 'thinking', 'working', 'worry', 'happy']
const isMood = (m: unknown): m is OwnMood => typeof m === 'string' && MOOD_NAMES.includes(m)
// The built-in pictures and the ASCII art have none of a waiting Rocky.
const drawnAs = (mood: unknown) => (mood === 'waiting' ? 'thinking' : isMood(mood) ? mood : 'idle')

// The frames are files in the plugin: the terminal reads them itself, so no
// pixels cross `$`. Over ssh it cannot read them and draws a blank box with no
// deny; that is accepted, this is for local use. `root` is `$.plugin.root`,
// absolute by its docs; a path may be at most 3072 bytes.
// A mood that is not one of ours (a corrupt stored value) is drawn as idle, and
// the index is clamped again here, so the path always names a file that exists.
const framePath = (root: string, mood: unknown, i: number) =>
  `${root}/assets/frames/${drawnAs(mood)}-${String(clampFrame(i)).padStart(2, '0')}.png`

// The words a refused blit uses for an Image drawn as its alt ("an Image drawing
// its alt there"), or a file the terminal cannot read ("a file this terminal
// cannot read"): UiBlitResult carries them as text, with no code.
const ALT_DENY = /\bdraw(?:s|ing)? its `?alt\b|\bfile this terminal cannot read\b/i
// Any other refusal (a bad source, cells that do not decode, one we do not know)
// that repeats this many times in a row, with no success between, is treated as
// permanent too: about 3.3 s at the slow rate.
const OTHER_DENIES = 8
const RECOVER_OKS = 2 // successful blits in a row, before the fast rate comes back
const ALT_DENIES = 2 // in a row, before the pane gives up on pictures

// Change a tag when the fields change: it declines what an earlier version
// stored, which outlives a reload.
const moodAtom = atom(
  { plugin: 'rocky-buddy', key: 'mood' } as const,
  { mood: 'idle', detail: '', gen: 0, until: 0, friendStarts: [], waiting: '', rest: 'ready', says: false, work: 'run', atEnd: false } satisfies RockyMood,
  { shape: 'mood-9' },
)
// The subagents running (by agent id), so a completion can find its start and a
// missing one can time out. See Friends in the types.
const friendsAtom = atom({ plugin: 'rocky-buddy', key: 'friends' } as const, {} satisfies Friends, {
  shape: 'friends-1',
})
// Whether the pane may draw the picture: 'ascii' once the terminal has said it
// draws the Image's alt instead. session.start puts it back.
const fallbackAtom = atom({ plugin: 'rocky-buddy', key: 'fallback' } as const, 'image' satisfies Fallback, {
  shape: 'fallback-1',
})
// The session in which the person closed the pane, or ''. It outlives a reload,
// which runs session.start again and must not bring the pane back.
const closedAtom = atom({ plugin: 'rocky-buddy', key: 'closed' } as const, '' as string, {
  shape: 'closed-1',
})
// `now` is the clock as of the last tick: the draw has no clock of its own, and
// a mood whose `until` it has passed reads as idle.
const frameAtom = atom({ plugin: 'rocky-buddy', key: 'frame' } as const, { n: 0, now: 0 } satisfies Frame, {
  shape: 'frame-2',
})

// Five limbs: two arms raised from the shoulders, three legs, a carapace of
// `#` and `.` and no eyes. Every frame is ART_ROWS rows of at most ART_COLS
// columns, so the bubble above never jumps. The art is drawn about column 10
// (`MID`); `mirror` makes the right limb of a left one.
const ART_ROWS = 7
const BLOCK_ROWS = 3 + ART_ROWS // the bubble and the art
const ART_COLS = 20
const MID = 10

type Stamp = readonly [row: number, col: number, text: string]
type Arm = readonly Stamp[]
type Pose = {
  left: Arm
  right: Arm
  tex?: 0 | 1
  feet?: 0 | 1
  lift?: boolean
  spark?: 'left' | 'right'
}

const mirror = ([row, col, text]: Stamp): Stamp => {
  const swapped = [...text]
    .reverse()
    .map(ch => (ch === '\\' ? '/' : ch === '/' ? '\\' : ch))
    .join('')
  return [row, 2 * MID + 1 - col - text.length, swapped]
}

// Arms of the left side; the right side is the mirror of the same pose.
const up = (dx = 0): Arm => [[0, 1 + dx, '\\\\'], [1, 2, '\\\\']]
const down: Arm = [[3, 3, '//'], [4, 2, '//']]
const tuck = (dx = 0): Arm => [[1, 5 + dx, '\\\\']]
const high: Arm = [[0, 2, '\\\\']]

const draw = ({ left, right, tex = 0, feet = 0, lift = false, spark }: Pose): string[] => {
  const grid = Array.from({ length: ART_ROWS }, () => Array<string>(ART_COLS).fill(' '))
  const put = (row: number, col: number, text: string) => {
    ;[...text].forEach((ch, i) => {
      const line = grid[row]
      if (line && col + i >= 0 && col + i < ART_COLS) line[col + i] = ch
    })
  }
  const dy = lift ? -1 : 0
  const a = tex === 0 ? '# . #' : '. # .'
  const b = tex === 0 ? '. # .' : '# . #'
  const f = feet === 0 ? '_' : '.'

  put(1 + dy, 7, '.-"""-.')
  put(2 + dy, 3, `\`-./ ${a} \\.-'`)
  put(3 + dy, 6, `| ${b} |`)
  put(4 + dy, 6, '\\_.-"-._/')
  // Three legs, none vertical: left and right splay out, the back leg leans
  // to the left beside them.
  put(5 + dy, 6, '/  /    \\')
  put(6 + dy, 4, `${f}/ ${f}/      \\${f}`)
  for (const s of left) put(...s)
  for (const s of right) put(...mirror(s))
  if (spark) put(5, spark === 'left' ? 1 : 18, '*')

  return grid.map(row => row.join('').trimEnd())
}

const pair = (arm: Arm, extra: Omit<Pose, 'left' | 'right'> = {}): Pose => ({
  left: arm,
  right: arm,
  ...extra,
})

const ART: Record<OwnMood, string[][]> = {
  // The hands sway: both draw one column in, then back out.
  idle: [0, 1, 0].map(dx => draw(pair(up(dx)))),
  thinking: [
    draw({ left: up(), right: down }),
    draw({ left: down, right: up() }),
  ],
  working: [
    draw({ left: up(), right: down, tex: 0, spark: 'right' }),
    draw({ left: down, right: up(), tex: 1, spark: 'left' }),
  ],
  worry: [
    draw({ ...pair(tuck()), feet: 0 }),
    draw({ ...pair(tuck(-1)), feet: 1 }),
    draw({ ...pair(tuck()), feet: 0, tex: 1 }),
  ],
  happy: [
    draw(pair(up())),
    draw({ ...pair(high), lift: true }),
    draw(pair(up(1), { tex: 1 })),
  ],
}

const LINES: Record<Mood, string> = {
  idle: '...',
  thinking: 'hmm hmm hmm',
  working: 'work work',
  worry: 'worry worry worry',
  happy: 'good good good',
  waiting: 'need you, question?',
}
const DONE = 'done done done'
// "Your turn" only while nothing else is known to work, see yourTurn.
const STOPPED_YOUR_TURN = 'stopped: your turn'
const FAILED_YOUR_TURN = 'failed: your turn'
const TURN_FAILED = 'worry: turn failed'
const YES_OR_NO = 'need you: yes, no?'
// With fullscreen rendering the side pane draws in 23 columns: this much of a line is
// seen. A fixed line fits; a name in one is cut, never the words after it.
const ROOM = 19

const clip = (text: string, width: number) =>
  text.length <= width ? text : width > 2 ? `${text.slice(0, width - 2)}..` : text.slice(0, Math.max(0, width))

// The line is what the tool call narrated, or the outcome's words (any mood but idle),
// cleaned again: a stored value is not trusted. An idle Rocky says how he came to rest, if he
// knows; the dots are for every other rest. While the main turn runs he has not
// come to rest, only his body has: his last words stay.
const RESTS = new Map<unknown, string>([
  ['ready', 'ready: ask me'],
  ['done', DONE],
  ['friends', DONE], // none that still counts
  ['stopped', 'stopped stopped'],
  ['failed', TURN_FAILED],
])
// The last line of a working or thinking Rocky in this turn, or '' (also after a
// reload): then he says what a thinking one does.
let lastWords = ''
// A tool call that is open: from its start until it settles, or until its loop (the
// main turn, or the agent's run) ends, which an interrupted one never tells.
type Call = {
  agentId: string | undefined
  // A command that the bubble named: its line, that line with room for a time (the
  // longest first), and since when it runs. No time is shown where that is not known.
  timed?: { line: string; withTime: readonly string[]; at?: number; isUnknown: boolean }
  // What its check asked for ('' if that is not plain, see needOf), until it is answered.
  need?: string
  isPrompted: boolean // a permission prompt came up after it had asked
  isMixed?: true // another was unanswered beside it: nobody can tell when its yes came, or comes
}
const calls = new Map<unknown, Call>() // by id, the newest last
let running: Call | undefined // the one that `lastWords` names, if it is a command
const drop = (id: unknown) => {
  if (running !== undefined && calls.get(id) === running) running = undefined
  calls.delete(id)
}
const dropAll = (agentId: string | undefined) => {
  for (const [id, call] of [...calls]) if (call.agentId === agentId) drop(id)
}
// The words for a turn that ended without an answer, when it is the person's for certain; else ''.
// (Not right after a friend ended: Claude may start a turn for its result.)
const yourTurn = (m: Shown, now: number) => {
  if (!isIdle || friendsAt(m, now) > 0 || now - friendEndedAt < SETTLE_MS) return ''
  if (m.mood === 'idle' && m.rest === 'stopped') return STOPPED_YOUR_TURN
  // (The worry is that of the turn, not another one that shows after it.)
  const isFailed = m.mood === 'idle' || (m.mood === 'worry' && m.says !== true && m.detail === TURN_FAILED)
  return isFailed && m.rest === 'failed' ? FAILED_YOUR_TURN : ''
}
const lineFor = (m: Shown, now: number) => {
  const claim = yourTurn(m, now)
  if (claim !== '') return claim
  if (m.mood === 'idle') return m.rest === 'turn' ? lastWords || LINES.thinking : (RESTS.get(m.rest) ?? LINES.idle)
  if (m.waiting === 'permission') return needLine()
  const said = typeof m.detail === 'string' ? clean(m.detail, MAX_LINE) : ''
  return said !== '' ? said : LINES[m.mood]
}

// How long a command runs, from 10 s on: in steps of 10 s, and from 2 minutes in whole minutes.
const elapsed = (ms: number) => {
  const s = Math.floor(ms / 1000)
  return s < 10 ? '' : s < 120 ? `${s - (s % 10)}s` : `${Math.floor(s / 60)}m`
}

// The line as drawn at clock `now`: that of a running command says how long it
// has been. Nothing is written for it: the ticker's stamps draw the pane anyway.
const lineAt = (m: Shown, now: number) => {
  const line = lineFor(m, now)
  const timed = running?.timed
  if (timed?.at === undefined || timed.isUnknown || running?.isMixed || timed.line !== line || (m.says === true && m.mood !== 'idle')) return line
  const time = elapsed(now - timed.at)
  if (time === '') return line
  return timed.withTime.map(words => `${words} ${time}`).find(words => words.length <= ROOM) ?? line
}

// The most friends the bubble counts (a runaway number is not worth the room).
const MAX_FRIENDS_SHOWN = 99
// A subagent seen to start is counted for this long: an end that never came must
// not leave it counted for ever. (A live one running longer drops out too.)
const FRIEND_TTL_MS = 30 * 60 * 1000

// How many of the stored start times are still within their time at `now`: each
// entry on its own clock, so a younger one keeps counting when an older expires.
const friendsAt = (stored: Pick<RockyMood, 'friendStarts'>, now: number) =>
  Array.isArray(stored.friendStarts)
    ? stored.friendStarts.filter(t => typeof t === 'number' && t + FRIEND_TTL_MS > now).length
    : 0

// A mood as drawn: his own, or `waiting` over it.
type Shown = Omit<RockyMood, 'mood'> & { mood: Mood }

// What the pane shows for a stored mood at clock `now`: while the session waits
// for the person, that and nothing else (what happens meanwhile is stored beneath,
// and shows after the answer if its time has not passed); an expired or unknown
// mood is idle (nothing was written to make it so); and while subagents run the
// bubble counts them over an idle Rocky, or over a working or thinking one that
// has no live detail of its own. After an answered turn he says instead that they
// still work, until that wait ends (see Wait below). A line (a tool's narration, a
// test result, a commit, a failure, a finished agent) shows over the count.
const shownMood = (stored: RockyMood, now: number, friends?: unknown): Shown => {
  if (stored.waiting === 'permission' || stored.waiting === 'question') return { ...stored, mood: 'waiting', detail: '' }
  const base: RockyMood =
    isMood(stored.mood) && stored.until > now ? stored : { ...stored, mood: 'idle', detail: '' }
  const n = friendsAt(stored, now)
  // a face the assistant set shows as it is, even with no line of its own
  const said = stored.says === true && stored.until > now
  // (With no one counted and nothing going on, no end of the wait is to come.)
  const isHeld = stored.rest === 'friends' && (n > 0 || isBusy || isSettling)
  const counting =
    (n > 0 || isHeld) && !said && (base.mood === 'idle' || ((base.mood === 'working' || base.mood === 'thinking') && base.detail === ''))
  if (!counting) return base
  const detail = base.rest === 'friends' ? friendsLine(friends, n, now) : `friends: ${Math.min(n, MAX_FRIENDS_SHOWN)} working`
  return { ...base, mood: 'working', work: 'run', detail }
}

// What the helper is told of it. Idle is for a session without a turn: while one
// runs he stays at work, however long ago that was said, and a worry is only a
// stumble: he goes on by himself.
const WORKS: readonly unknown[] = ['read', 'search', 'edit', 'run'] satisfies Work[]
const poseOf = (m: Shown): HelperMood => {
  switch (m.mood) {
    case 'working':
      return `working ${WORKS.includes(m.work) ? m.work : 'run'}`
    case 'happy':
      return m.atEnd === true ? 'happy' : 'nod'
    case 'idle':
      if (m.rest === 'turn') return 'working run'
      if (m.rest === 'stopped' || m.rest === 'failed') return 'stopped'
      return m.rest === 'done' || m.rest === 'friends' ? 'done' : 'idle'
    case 'worry':
      return m.rest === 'turn' ? 'stumble' : 'worry'
    default:
      return m.mood
  }
}

const bubble = (text: string, columns: number, center: number): string[] => {
  const inner = Math.max(0, Math.min(text.length, columns - 4))
  const said = clip(text, inner).padEnd(inner)
  const width = inner + 4
  // The pointer sits at the middle; the whole bubble is centered over the body.
  const mid = Math.floor(width / 2)
  const bottom = `'${'-'.repeat(width - 2)}'`
  const pointed = `${bottom.slice(0, mid)}v${bottom.slice(mid + 1)}`
  const pad = ' '.repeat(Math.max(0, Math.min(center - mid, columns - width)))
  return [`.-${'-'.repeat(inner)}-.`, `| ${said} |`, pointed].map(row => clip(pad + row, columns))
}

// The art keeps its shape: a pane narrower than it loses the columns from both
// sides, never an ellipsis over one side. An odd drop takes the extra column
// from the left, which puts the body's axis on the pane's middle.
const fit = (rows: string[], columns: number): { rows: string[]; center: number } => {
  if (columns >= ART_COLS) {
    // wider than the art: centered, by the same margin on the bubble
    const margin = Math.floor((columns - ART_COLS) / 2)
    return { rows: rows.map(row => (row ? ' '.repeat(margin) + row : row)), center: MID + margin }
  }
  const drop = ART_COLS - columns
  const left = Math.ceil(drop / 2)
  return {
    rows: rows.map(row => row.padEnd(ART_COLS).slice(left, left + columns).trimEnd()),
    center: MID - left,
  }
}

// The picture is 240 x 210 px, 1.14 wide for each of its height. A terminal cell
// is about twice as tall as it is wide (an assumption: terminals differ), which
// would make 2.29 columns per row; 2.4 is used so the default is a round 24 x 10
// (a 5% horizontal stretch). The box shrinks to the pane: at most its columns,
// and its rows less the bubble's three.
const IMAGE_COLUMNS = 24
const IMAGE_ROWS = 10
const COLUMNS_PER_ROW = 2.4
const imageBox = (columns: number, bodyRows: number) => {
  const maxRows = Math.max(1, Math.min(IMAGE_ROWS, bodyRows - 3))
  const cols = Math.max(1, Math.min(IMAGE_COLUMNS, columns, Math.floor(maxRows * COLUMNS_PER_ROW)))
  return { columns: cols, rows: Math.max(1, Math.min(maxRows, Math.round(cols / COLUMNS_PER_ROW))) }
}

const quiet = () => {}

// What the work guard reads, fresh each time it is asked.
type Judging = Pick<EngineInterface, 'session' | 'env' | 'fs'>
type Clocked = StateDollar & Judging & { clock: { now: () => Promise<number> } }
type Ticking = LiveDollar & {
  store: { set: (key: string, value: unknown, options: { ifVersion: number }) => Promise<{ isSet: boolean }> }
  ui: Pick<EngineInterface['ui'], 'toast'>
}

// The one way a mood changes. `change` sees the stored mood and answers the
// next one, or undefined to leave it; a change stamps `until` from a
// clock read taken just before the write. It writes only where Rocky is
// allowed, checked right before the write. Whether the session waits for the
// person goes along with every write, and by itself if only that changed.
type Change = Pick<RockyMood, 'mood' | 'detail' | 'gen'> &
  Partial<Pick<RockyMood, 'says' | 'rest' | 'work' | 'atEnd'>> & { ttl?: number }
const apply = async ($: Clocked, change: (m: RockyMood, now: number) => Change | undefined) => {
  const now = await $.clock.now()
  if (!(await allowed($))) return false
  let wrote = false
  await update($, moodAtom, (m): RockyMood => {
    const next = change(m, now)
    wrote = next !== undefined // each attempt decides afresh (a retry may write nothing)
    if (!next) return m.waiting === waitsFor ? m : { ...m, waiting: waitsFor }
    const { ttl, says, rest, work, atEnd, ...mood } = next
    return {
      ...mood,
      says: says === true,
      until: now + (ttl ?? TTL_MS[next.mood]),
      friendStarts: m.friendStarts,
      waiting: waitsFor,
      rest: rest ?? m.rest,
      work: work ?? 'run',
      atEnd: atEnd === true,
    }
  })
  return wrote
}

const showing = ({ mood, detail, gen, work, atEnd }: RockyMood): Change => ({ mood, detail, gen, work, atEnd })

// The mood that is showing, left as it is, but for the words of the rest after it.
const held = (m: RockyMood, now: number, rest: RockyMood['rest']): Change | undefined =>
  m.rest === rest
    ? undefined
    : { ...showing(m), ttl: m.until - now, says: m.says, rest }

// A call starts to work. A face the assistant set holds while it lasts, and so
// does a worry: a call that succeeds ends that. The line is for after them, too.
// A call of the main loop tells of a turn whose start was missed; that of a friend
// (`agentId`) does not undo that the turn failed or was stopped, nor a /clear.
const workOn = (m: RockyMood, now: number, line: string, work: Work, agentId: string | undefined, command?: Call): Change | undefined => {
  const isKept = m.rest === 'friends' || (agentId !== undefined && ['failed', 'stopped', 'ready'].includes(m.rest))
  const rest = (isBusy && !agentId) || m.rest === 'turn' ? 'turn' : isKept ? m.rest : ''
  lastWords = line
  running = command
  if (command?.timed) command.timed.at = now
  return m.until > now && (m.says === true || m.mood === 'worry')
    ? held(m, now, rest)
    : { mood: 'working', detail: line, gen: m.gen, rest, work }
}

// The end of an answered turn, or of the last friend that worked on after it. A happy
// face of the assistant cheers now, and gets the time for it; a worry holds.
const cheered = (m: RockyMood, now: number): Change | undefined => {
  if (m.says === true && m.until > now && (m.mood === 'worry' || m.mood === 'happy')) {
    return m.mood === 'happy'
      ? { ...showing(m), detail: m.detail || DONE, ttl: Math.max(m.until - now, HAPPY_MS), says: true, rest: 'done', atEnd: true }
      : held(m, now, 'done')
  }
  return { mood: 'happy', detail: DONE, gen: m.gen + 1, rest: 'done', atEnd: true }
}

// A turn boundary: `gen` moves, the mood and its expiry do not.
const bumpGen = async ($: Clocked) => {
  if (!(await allowed($))) return
  await update($, moodAtom, (m): RockyMood => ({ ...m, gen: m.gen + 1 }))
}

// The one timer: every tick swaps the picture, and every fifth (every one, once
// slow) stamps the clock into the frame (which expires moods and shows the
// ticker is alive). A refused period ends a `clock.every`, and the timer it
// returned can only cancel, so a ticker is judged dead when the frame's stamp
// (or the start of this ticker, while its first stamp is still due) is older
// than LIVE_MS, and a call, a turn or /rocky starts a new one. A reload drops
// the environment, all of this with it, and session.start starts afresh.
//
// Each ticker owns its own state, so a restart cannot let two ticks overlap or
// reset another's: the old one is marked dead and its late results are dropped.
type Ticker = {
  cancel: () => void
  dead: boolean
  busy: boolean // a tick still waiting on the host: the next one is skipped
  period: number
  n: number // the frame counter as of the last stamp
  k: number // ticks since that stamp
  oks: number // successful blits in a row, while slow
  lastNow: number // the clock at the last real read; ticks between add their periods
}

let ticker: Ticker | undefined
let startedAt = Number.NEGATIVE_INFINITY
let useImages = true // false once the terminal said, twice, it draws the alt
let altDenies = 0
let otherDenies = 0

// What the helper that draws Rocky live asks of the pane (see live.ts). While its
// pictures are on the screen the ticker swaps none and only stamps.
const paneSide = ($: Ticking): PaneSide => ({
  allowed: async () => (await allowed($)) && !closed,
  onShown: () => {
    isLiveHere = true
    void ensureTicker($, true, SLOW_MS).catch(quiet)
  },
  onLost: () => {
    isLiveHere = false
    void ensureTicker($, true, FAST_MS).catch(quiet)
  },
})

// What the live Rocky's hands and stone mean. `/rocky` says it each time, and he says it
// by himself once ever on this machine, when his first live picture is there.
const LEGEND = [
  'Stone on his back: finished.',
  'Both hands open and empty: he needs you.',
  'Hands busy: still working.',
  'Crouched: trouble, his words say what.',
  'Bubble in colour: Claude waits for you.',
  'The stone shows how much was edited.',
  'A star is a lot, not how good it is.',
].join('\n')
// The toast has room for three lines of 40 and none for a line break; outside
// fullscreen it may be cut to one line, so what matters most comes first.
const LEGEND_TOAST = 'Open empty hands: he needs you. Stone on his back: finished. A star: many edits, not a grade. See /rocky'
const LEGEND_MS = 20_000
let isLiveHere = false // live pictures work in this session (the pane may be closed)
let isLegendClaimed = false // the store was asked in this load
let isLegendDue = false // it was never shown, and is this session's to show
let isLegendSaid = false // by /rocky

// Notes that it was shown, before it is: rather never than in every session. Only
// one session gets a yes, and none where the store cannot be written.
const claimLegend = async ($: Ticking) => {
  isLegendClaimed = true
  try {
    return (await $.store.set('legend', true, { ifVersion: 0 })).isSet
  } catch {
    return false
  }
}

const mayShowLegend = () => livePicture() !== undefined && waitsFor === '' && !isLegendSaid
const offerLegend = async ($: Ticking) => {
  if (!mayShowLegend()) return
  if (!isLegendClaimed) isLegendDue = await claimLegend($)
  // Asked again after each wait; what does not fit now comes with a later stamp.
  if (!isLegendDue || !(await allowed($)) || !isLegendDue || !mayShowLegend()) return
  isLegendDue = false
  $.ui.toast(LEGEND_TOAST, { timeoutMs: LEGEND_MS })
}

const ASK_MS = 60_000
let askedAt = Number.NEGATIVE_INFINITY // or when there was nothing to ask

const tick = async ($: Ticking, st: Ticker) => {
  if (st.dead || st.busy) return
  st.busy = true
  try {
    const slow = st.period === SLOW_MS
    let now: number
    if (slow || st.k >= WRITE_EVERY - 1) {
      now = await $.clock.now()
      // Retired while waiting for the clock: it must not stamp over its successor.
      if (st.dead) return
      // Rocky may have been sent away (a cd into a work folder) since the last
      // stamp: then this ticker stops, closes the pane and writes nothing. Only
      // stamps ask (a host read at 12 Hz would be too much), so after such a cd
      // at most WRITE_EVERY - 1 = 4 more picture swaps (about 330 ms of Rocky's
      // own frames, no work data) happen before the pane closes.
      if (!(await allowed($))) {
        await standDown($, st)
        return
      }
      if (st.dead) return
      st.lastNow = now
      st.n = (await update($, frameAtom, (f): Frame => ({ n: (f.n + 1) % FRAMES, now }))).n
      st.k = 0
      const { waiting, rest } = await read($, moodAtom)
      // A write of the question that was refused is made up for here.
      if (waiting !== waitsFor) await apply($, () => undefined).catch(quiet)
      // The end of the wait for friends hangs on an idle event. In case one was missed, he asks now and then.
      if (rest !== 'friends' || !isBusy) askedAt = now
      else if (now - askedAt >= ASK_MS) {
        askedAt = now
        void lookAtState($)
      }
      await pulseLive($, now)
      void offerLegend($).catch(quiet)
    } else {
      st.k++
      now = st.lastNow + st.k * st.period
    }
    if (st.dead || !useImages || livePicture()) return

    // The mood is read each tick (a state read at 12 Hz): a write to it must
    // show within a frame. Expiry is judged on the estimated clock.
    const m = await read($, moodAtom)
    const mood: unknown = shownMood(m, now).mood
    const file = framePath($.plugin.root, mood, isMotionReduced() ? 0 : pictureFrame(st.n, st.k))
    const blit = await $.ui.blit({ requestId: PANE, key: IMAGE_KEY, source: { file, format: 'png' } })
    if (st.dead) return

    if (!blit.deny) {
      altDenies = 0
      otherDenies = 0
      // A pane is drawing again, once it has done so twice running: a flapping
      // pane must not restart the ticker at every success.
      if (slow && ++st.oks >= RECOVER_OKS) await ensureTicker($, true, FAST_MS)
      return
    }
    st.oks = 0
    let giveUp = false
    if (ALT_DENY.test(blit.deny)) {
      altDenies++
      otherDenies = 0
      giveUp = altDenies >= ALT_DENIES
    } else if (NOT_MOUNTED.test(blit.deny)) {
      altDenies = 0
      otherDenies = 0
    } else {
      altDenies = 0
      giveUp = ++otherDenies >= OTHER_DENIES
    }
    if (giveUp) {
      useImages = false
      if (await allowed($)) await update($, fallbackAtom, (): Fallback => 'ascii')
    }
    // Nothing to draw into, or no pictures: one tick per stamp is enough.
    if (!slow) {
      await ensureTicker($, true, SLOW_MS)
      note($, `the ticker slows down, ${blit.deny}`)
    }
  } finally {
    st.busy = false
  }
}

// The ticker outlives the hook that starts it, and what it lends to the helper does too. The `$` of a hook ends
// when the person interrupts its call; that of the session's start does not. So every ticker is made with that one.
let withSessionStart: ((restart: boolean, period: number) => Promise<void>) | undefined

const ensureTicker = async ($: Ticking, restart = false, period = FAST_MS) => {
  const lasting = withSessionStart
  if (!lasting) return startTicker($, restart, period)
  try {
    await lasting(restart, period)
  } catch (error) {
    await startTicker($, restart, period) // better one that may end than none
    note($, `the ticker has a hook's own $, since that of the session's start failed: ${error}`)
  }
}

const startTicker = async ($: Ticking, restart: boolean, period: number) => {
  if (closed) return // nothing to animate until /rocky
  const now = await $.clock.now()
  const seen = ticker
  const frame = await read($, frameAtom)
  if (!restart && seen) {
    if (now - Math.max(frame.now, startedAt) <= LIVE_MS) return
    // Another check restarted it while this one read: leave the new one be.
    if (ticker && ticker !== seen) return
  }

  // Asked last, after every await above: a ticker is never created for a
  // session Rocky has been sent away from. Nothing awaits between this check
  // and the swap below.
  if (!(await allowed($))) {
    await standDown($) // an old ticker, if any, stops too
    return
  }
  if (closed) return // while this read

  // The new timer first: if `$.clock.every` throws, the old ticker is kept and
  // the error goes to the caller.
  const st: Ticker = { cancel: () => {}, dead: false, busy: false, period, n: frame.n, k: 0, oks: 0, lastNow: now }
  const timer = $.clock.every(period, () => {
    tick($, st).catch(quiet)
  })
  st.cancel = () => timer.cancel()
  lendLive($, paneSide($))

  const old = ticker
  ticker = st
  startedAt = now
  if (old) old.dead = true
  try {
    old?.cancel()
  } catch {
    // the old one is gone either way
  }
}

// ---- what the bubble says about the work ------------------------------------
// The bubble names what Rocky sees, in his doubled-verb way, from the tool and
// its input. Only these may ever be shown: the kind of tool, a file's BASENAME
// (never a directory, and not at all if the name looks sensitive or the file is
// in the work folder), the first word of a simple Bash command (never its
// arguments), a git subcommand, a subagent type, an MCP server's name. Nothing
// is worked out by parsing shell syntax: a Bash line is built from allow-listed
// shapes only, so anything unusual says `run run` and can leak nothing.
//
// Every shown token is cleaned with an ALLOW-list (below) and capped.
const MAX_SHOWN = 24 // one shown token
const MAX_LINE = 60 // a whole bubble line (a verb pair and a token)

// Letters, numbers, punctuation, symbols and the plain space are all that is
// ever drawn: control, format (zero-width, bidi, soft hyphen, word joiners,
// interlinear annotation, tag characters), variation selectors and the other
// invisible characters are dropped. Escape sequences go first, whole.
const ALLOWED = /^[\p{L}\p{N}\p{P}\p{S} ]$/u

const clean = (text: string, max = MAX_SHOWN): string => {
  const kept = Array.from(
    text
      .replace(/\u001b\][^\u0007\u001b]*(?:\u0007|\u001b\\)?/g, '') // OSC sequences
      .replace(/\u001b\[[0-?]*[ -/]*[@-~]/g, '') // CSI sequences
      .replace(/[\u0080-\u009f]/g, '') // C1 controls, including their introducers
      .normalize('NFC')
      .replace(/[\t\n\r\u000b\u000c]|\p{Z}/gu, ' '),
  )
    .filter(ch => ALLOWED.test(ch))
    .join('')
    .replace(/ +/g, ' ')
    .trim()
  const chars = Array.from(kept)
  return chars.length > max ? `${chars.slice(0, max - 1).join('')}\u2026` : kept
}

// File names that may carry or point at a secret are never named.
const SENSITIVE_NAME: RegExp[] = [
  /^\.env/,
  /\.env(\.|$)/, // prod.env
  /\.(pem|key|p12|pfx|kdbx|keystore|jks|asc|gpg|tfvars|tfstate|p8|ppk|age)(\.|~|$)/, // also server.key.bak, id.pem~
  /^id_/,
  /credential|secret|token|passw/,
  /service[-_]?account|serviceaccountkey/,
  /api[-_]?key/,
  /^\.(npmrc|netrc|pgpass|pypirc)$/,
  /vault[-_]?pass/,
  /kubeconfig/,
  /^auth\.json/,
  /\.envrc/,
  /^authorized_keys$/,
  /^known_hosts$/,
  /[a-z0-9_-]{24,}/, // a token-shaped run
  /(^|[^a-z0-9])(ghp_|gho_|ghu_|ghs_|github_pat_|sk-|xox|akia)/, // known token prefixes
]
const sensitive = (name: string) => {
  const lower = name.toLowerCase()
  return SENSITIVE_NAME.some(re => re.test(lower))
}

// The file's whole name, cleaned but not shortened: it is judged before it is
// cut for the bubble. A path ending in a slash names a directory: no name.
const baseName = (path: string): string | undefined => {
  if (/[\\/]$/.test(path)) return undefined
  const last = path.split(/[\\/]/).filter(part => part !== '').pop()
  const name = last === undefined ? '' : clean(last, Number.POSITIVE_INFINITY)
  return name === '' ? undefined : name
}

// Where a path lands, for the work check only: lenient (no hygiene rejection,
// so an odd name is still compared), NFC and case-folded like the guard.
const looseSegments = (path: string): string[] => {
  const out: string[] = []
  for (const part of path.split('/')) {
    if (part === '' || part === '.') continue
    if (part === '..') out.pop()
    else out.push(part.normalize('NFC').toLowerCase())
  }
  return out
}

// True when the file is inside the work folder, or when that cannot be told.
const inWork = (path: string, v: Verdict): boolean => {
  if (!v.workSegs) return true
  // A path that starts with ~ or holds a $ cannot be placed (the file system
  // would expand it): treated as work.
  if (path.startsWith('~') || path.includes('$')) return true
  const full = path.startsWith('/') ? path : v.cwd === undefined ? undefined : `${v.cwd}/${path}`
  return full === undefined || within(looseSegments(full), v.workSegs)
}

// Bash, by allow-list. The command word is the command's first word only if it
// is plain (letters, digits, `.`, `_`, `/`, `-`) and ends at a space or the end
// of the command: so `X=$(...) foo`, `TOKEN=abc\ def cmd`, quotes, `$`, and
// every other shell construct give no word at all. A wrapper (`sudo`, `env`...)
// is not looked through. The words after it are used only to recognise a few
// shapes, and only while each is plain; nothing from them is ever shown except
// a git subcommand.
const COMMAND_WORD = /^[A-Za-z0-9._/-]+(?=\s|$)/
const PLAIN_WORD = /^[A-Za-z0-9._:-]+$/
const WRAPPERS = ['sudo', 'env', 'command', 'exec', 'time', 'nice', 'nohup', 'xargs', 'doas']
const TEST_SCRIPT = /^test(:[A-Za-z0-9._-]+)?$/

// The only git subcommands ever shown: anything else (a word typed in that slot
// could be anything, a token included) is `git git`.
const GIT_SUBCOMMANDS = [
  'add', 'am', 'bisect', 'blame', 'branch', 'checkout', 'cherry-pick', 'clean', 'clone', 'commit', 'config',
  'diff', 'fetch', 'grep', 'init', 'log', 'merge', 'mv', 'pull', 'push', 'rebase', 'reflog', 'remote',
  'reset', 'restore', 'revert', 'rm', 'show', 'stash', 'status', 'switch', 'tag', 'worktree',
]

// The only words ever shown after the name of one of these tools (also after
// `run`, which is left out). A script of any other name could be anything.
const SCRIPT_TOOLS = ['npm', 'pnpm', 'yarn', 'bun', 'cargo', 'make', 'go']
const SCRIPT_WORDS = ['test', 'build', 'install', 'lint', 'start', 'dev', 'check', 'format']

// A line for the bubble, and what the call was if it is one Rocky reacts to the end of.
// `timed` is the line of a command with room for a time, the longest first.
type Shape = { line: string; timed?: readonly string[]; kind?: Kind; runner?: string }

// The command word's name, or undefined where it is none that may be shown.
// (A path is for the caller to judge.)
const nameOf = (word: string) => {
  // Judged on the whole word, before it is shortened for the bubble.
  const raw = word.split('/').filter(part => part !== '').pop() ?? ''
  const name = clean(raw)
  return name === '' || WRAPPERS.includes(name.toLowerCase()) || sensitive(raw) ? undefined : name
}

const bashShape = (command: string, v: Verdict): Shape => {
  const text = command.replace(/^\s+/, '')
  const found = COMMAND_WORD.exec(text)
  if (!found) return { line: 'run run', timed: ['run'] }
  // A script given by path is a file like any other: one in the work folder (or
  // one that cannot be placed) is not named.
  const name = found[0].includes('/') && inWork(found[0], v) ? undefined : nameOf(found[0])
  if (name === undefined) return { line: 'run run', timed: ['run'] }
  const lower = name.toLowerCase()

  // The plain words after the command word, up to the first one that is not.
  const after: string[] = []
  let unclear = false // a word that is not plain stopped the list
  for (const word of text.slice(found[0].length).split(/\s+/).filter(w => w !== '').slice(0, 8)) {
    if (!PLAIN_WORD.test(word)) {
      unclear = true
      break
    }
    after.push(word.toLowerCase())
  }
  const isTest =
    ['pytest', 'bats'].includes(lower) ||
    (['npm', 'pnpm', 'yarn'].includes(lower) &&
      (TEST_SCRIPT.test(after[0] ?? '') || (after[0] === 'run' && TEST_SCRIPT.test(after[1] ?? '')))) ||
    ((lower === 'go' || lower === 'cargo') && after[0] === 'test') ||
    (lower === 'claude' && after[0] === 'plugin' && after[1] === 'test') ||
    (lower === 'uv' && after[0] === 'run' && after.includes('pytest'))
  const script = after[0] === 'run' ? after[1] : after[0]
  if (SCRIPT_TOOLS.includes(lower) && script !== undefined && SCRIPT_WORDS.includes(script)) {
    const once = `run: ${name} ${script}`
    const line = `run ${once}`
    return {
      line: line.length > ROOM ? once : line,
      timed: [once, `run: ${name}`],
      ...(isTest && { kind: 'test', runner: lower }),
    }
  }
  if (isTest) return { line: `test test: ${name}`, timed: [`test: ${name}`], kind: 'test', runner: lower }
  const plain = { line: `run run: ${name}`, timed: [`run: ${name}`] }
  if (lower === 'git') {
    const sub = after[0]
    if (sub === undefined && unclear) return plain
    // (a flag is not on the list either)
    if (sub === undefined || !GIT_SUBCOMMANDS.includes(sub)) return { line: 'git git', timed: ['git'] }
    const line = `git git: ${sub}`
    return { line: line.length > ROOM ? `git: ${sub}` : line, timed: [`git: ${sub}`, 'git'], kind: sub === 'commit' ? 'commit' : sub === 'push' ? 'push' : undefined }
  }
  // `gh pr merge`: only these literal words count
  if (lower === 'gh' && after[0] === 'pr' && after[1] === 'merge') return { ...plain, kind: 'merge' }
  return plain
}

// What a question about a call is about, in a word or two, or '' where that is not
// plain. For a command it is the name alone, as narrated, and only if there is
// nothing else in it: "run ls?" must not stand beside `ls && rm -rf x`, nor beside
// a script that somebody called ls. Never an argument, a path or a file.
const MORE_THAN_ONE = /[;&|<>`$(){}\\\n\r]/
// Nor is a command that runs outside the sandbox. (All this is for the question
// alone: the working line says what runs, not what to agree to.)
const NOT_PLAIN = /[^\x20-\x7e\t]/ // to JavaScript some of these are spaces, to the shell they are letters
// Only well-known commands: a name that is not here may be a script, or a word that
// starts something else. (That git or docker can do many things is known.)
const NAMED = [
  'rm', 'mv', 'cp', 'ln', 'mkdir', 'rmdir', 'touch', 'chmod', 'chown', 'ls', 'cat', 'grep', 'sed', 'curl', 'wget', 'tar', 'zip', 'unzip',
  'git', 'gh', 'npm', 'pnpm', 'yarn', 'cargo', 'make', 'go', 'pip', 'brew', 'docker', 'kubectl', 'kill', 'pkill', 'killall', 'open', 'psql',
  'sqlite3',
]
const needOf = (tool: string, input: unknown): string => {
  if (tool === 'Read') return 'read'
  if (tool === 'Edit' || tool === 'Write' || tool === 'NotebookEdit') return 'edit'
  if (tool !== 'Bash' || typeof input !== 'object' || input === null || !('command' in input)) return ''
  const { command } = input
  if ('dangerouslyDisableSandbox' in input && input.dangerouslyDisableSandbox === true) return ''
  if (typeof command !== 'string' || NOT_PLAIN.test(command) || MORE_THAN_ONE.test(command)) return ''
  const word = COMMAND_WORD.exec(command.trim())?.[0]
  return word !== undefined && NAMED.includes(word) ? `run ${word}` : ''
}

// What kind of work a call is, by its tool alone.
const WORK_OF = new Map<string, Work>([
  ['Read', 'read'],
  ['NotebookRead', 'read'],
  ['WebFetch', 'read'],
  ['ListMcpResourcesTool', 'read'],
  ['ReadMcpResourceTool', 'read'],
  ['ReadMcpResourceDirTool', 'read'],
  ['Grep', 'search'],
  ['Glob', 'search'],
  ['WebSearch', 'search'],
  ['ToolSearch', 'search'],
  ['Edit', 'edit'],
  ['Write', 'edit'],
  ['NotebookEdit', 'edit'],
])

const fallbackLine = (tool: string) => {
  const name = clean(tool)
  return name === '' ? 'work work' : `work work: ${name}`
}

// The server of an MCP tool, or '' for any other tool.
const serverOf = (tool: string) => {
  const parts = tool.split('__')
  return tool.startsWith('mcp__') && parts.length >= 3 ? clean(parts[1] ?? '') : ''
}

// A call that failed is named by its tool alone, never by what it was given or
// what came back.
const failedLine = (tool: string) => {
  const name = clean(serverOf(tool) || tool, ROOM - 'worry:  failed'.length)
  return name === '' ? '' : `worry: ${name} failed`
}

// The bubble line for a tool call. Never throws: an input that is not what the
// tool's type says falls back to the tool's name.
const narrateLine = (tool: string, input: Readonly<Record<string, unknown>>, v: Verdict): string => {
  try {
    const pathLine = (verb: string, path: unknown) => {
      if (typeof path !== 'string' || inWork(path, v)) return `${verb} ${verb}`
      const name = baseName(path)
      return name === undefined || sensitive(name) ? `${verb} ${verb}` : `${verb} ${verb}: ${clean(name)}`
    }
    switch (tool) {
      case 'Edit':
      case 'Write':
        return pathLine('edit', input.file_path)
      case 'NotebookEdit':
        return pathLine('edit', input.notebook_path)
      case 'Read':
        return pathLine('read', input.file_path)
      case 'Grep':
      case 'Glob':
        return 'search search' // never the pattern: it can be anything the model is looking for
      case 'Bash':
        return typeof input.command === 'string' ? bashShape(input.command, v).line : fallbackLine(tool)
      case 'WebFetch':
      case 'WebSearch':
        return 'look look: web'
      case 'Agent':
      case 'Task':
        return friendLine(friendType(input.subagent_type))
      default: {
        const server = serverOf(tool)
        return server === '' ? fallbackLine(tool) : `tool tool: ${server}`
      }
    }
  } catch {
    return fallbackLine(tool)
  }
}

// The line, and for Bash what kind of command it was (see Shape).
const narrate = (tool: string, input: Readonly<Record<string, unknown>>, v: Verdict): Shape => {
  if (tool === 'Bash' && typeof input.command === 'string') {
    try {
      return bashShape(input.command, v)
    } catch {
      return { line: fallbackLine(tool) }
    }
  }
  return { line: narrateLine(tool, input, v) }
}

// ---- the work guard -------------------------------------------------------
// Rocky is for personal sessions. `allowed($)` is the one question, asked fresh
// (the session's directory and $HOME are read each time, nothing is cached)
// immediately before every effect: opening the pane, creating the ticker, each
// stamp, each state write, each draw. It is true only where the session's
// directory is inside `personalUnder` and NOT inside `workUnder` (work wins).
// Anything it cannot establish is false: a failed read, an unknown HOME, an
// option it cannot parse.
//
// Options: blank (or unset) means the default. Anything else must, after `~/`
// expansion, be an absolute path with at least one segment; `~user`, an
// unexpanded `$`, a relative path or one with no segments is INVALID, and an
// invalid option makes `allowed` false everywhere (so a bad `workUnder` can
// never switch the work check off). Paths compare per segment (so
// ~/Projects/workshop is not inside ~/Projects/work), NFC-normalized and
// case-insensitive (the macOS default), with `.`/`..` and trailing slashes
// normalized. Symlinks are NOT resolved: `$.fs` offers no realpath, so a link
// into a work directory from a personal one is judged by the path it is
// reached by.
const DEFAULT_PERSONAL = '~/Projects/personal'
const DEFAULT_WORK = '~/Projects/work'

type Verdict = {
  ok: boolean
  why: 'ok' | 'work' | 'elsewhere' | 'unknown'
  workSegs?: string[] // the work folder, for hiding work paths in the bubble
  cwd?: string
}

let config: PluginOptions = {} // the plugin's options, as register received them
// The answer of `$.fs.exists` for an explicitly named work folder, taken once per
// session (at its first check) so later checks cost nothing. A failed or missing
// answer stays closed until the next session.start, or /rocky asks again.
let workChecked: { path: string; ok: boolean } | undefined
let closed = false // the person closed the pane: it stays closed until /rocky or a new session
let parked = false // Rocky closed the pane himself (sent away): a later allowed turn opens it again

// An absolute path as lower-cased NFC segments; undefined if it is not
// absolute or `..` climbs out of the root.
// Control characters, backslashes, and whitespace around the path or around any
// segment are refused outright (fail closed): they are how a path is made to
// look like one thing to this check and another to the file system.
const UNCLEAN = /[\u0000-\u001f\u007f\\]/
const toSegments = (path: string): string[] | undefined => {
  if (!path.startsWith('/') || UNCLEAN.test(path) || path !== path.trim()) return undefined
  const out: string[] = []
  for (const raw of path.split('/')) {
    if (raw !== raw.trim()) return undefined
    if (raw === '' || raw === '.') continue
    if (raw === '..') {
      if (out.length === 0) return undefined
      out.pop()
      continue
    }
    out.push(raw.normalize('NFC').toLowerCase())
  }
  return out
}

// `~` and `~/...` expand from HOME; any other `~`, or a `$`, is invalid.
const expand = (text: string, home: string): string | undefined => {
  if (text === '~' || text.startsWith('~/')) return home + text.slice(1)
  if (text.startsWith('~') || text.includes('$')) return undefined
  return text
}

type Root = { segs: string[]; path: string; explicit: boolean }

const optionRoot = (raw: unknown, fallback: string, home: string): Root | undefined => {
  if (raw !== undefined && typeof raw !== 'string') return undefined
  const blank = raw === undefined || raw.trim() === ''
  const text = blank ? fallback : raw
  const full = expand(text, home)
  const segs = full === undefined ? undefined : toSegments(full)
  if (!segs || segs.length === 0 || full === undefined) return undefined
  return { segs, path: full, explicit: !blank && text !== fallback }
}

const within = (dir: string[], root: string[]) =>
  root.length > 0 && root.length <= dir.length && root.every((seg, i) => dir[i] === seg)

// What `judge` can say without touching the file system, and the work folder
// the caller must still find on disk when the option named it explicitly.
type Judged = Verdict & { checkWork?: string }

const judge = (cwd: string, home: string | undefined, options: PluginOptions): Judged => {
  const homeSegs = home === undefined ? undefined : toSegments(home)
  const dir = toSegments(cwd)
  if (home === undefined || !homeSegs || homeSegs.length === 0 || !dir) return { ok: false, why: 'unknown' }
  const personal = optionRoot(options.personalUnder, DEFAULT_PERSONAL, home)
  const work = optionRoot(options.workUnder, DEFAULT_WORK, home)
  if (!personal || !work) return { ok: false, why: 'unknown' }
  const checkWork = work.explicit ? work.path : undefined
  const extra = { checkWork, workSegs: work.segs, cwd }
  if (within(dir, work.segs)) return { ok: false, why: 'work', ...extra } // work wins
  if (!within(dir, personal.segs)) return { ok: false, why: 'elsewhere', ...extra }
  return { ok: true, why: 'ok', ...extra }
}

const verdict = async ($: Judging): Promise<Verdict> => {
  try {
    const cwd = await $.session.cwd()
    const home = await $.env.get('HOME')
    const { checkWork, ...v } = judge(cwd, home, config)
    // A work folder named on purpose must exist: a typo (~/Project/work) would
    // otherwise leave nothing marked as work. A missing DEFAULT is fine. Asked
    // only when the answer would otherwise be yes, and only once per session.
    if (v.ok && checkWork !== undefined) {
      if (workChecked?.path !== checkWork) {
        let found = false
        try {
          found = await $.fs.exists(checkWork)
        } catch {
          found = false // fail closed for this session
        }
        workChecked = { path: checkWork, ok: found }
      }
      if (!workChecked.ok) return { ok: false, why: 'unknown' }
    }
    return v
  } catch {
    return { ok: false, why: 'unknown' }
  }
}

const allowed = async ($: Judging) => (await verdict($)).ok

// Send Rocky away: whatever ticker is running stops and the pane closes,
// whether or not there is a ticker (closing a pane that is not open is
// harmless). `from` is a ticker that is stopping itself: it dies too.
const standDown = async ($: Ticking, from?: Ticker) => {
  if (from) from.dead = true
  parked = true
  await Promise.all([silence($), $.ui.close({ id: PANE }).catch(quiet)])
}

// Stops what moves: the ticker and the helper.
const silence = async ($: Ticking) => {
  const old = ticker
  ticker = undefined
  if (old) old.dead = true
  try {
    old?.cancel()
  } catch {
    // gone either way
  }
  void stopLive($).catch(quiet) // it may take half a second, which no turn should wait for
}

// The person closed the pane, by its mark or with `/rocky close`.
const closeForGood = async ($: Ticking) => {
  closed = true
  parked = false
  await silence($)
  await rememberClosed($)
}

// Under the session's id, which changes with a /clear: a turn notes the new one.
const rememberClosed = async ($: Ticking) => {
  if (!(await allowed($))) return
  const session = await $.session.id()
  await update($, closedAtom, was => (closed ? session : was))
}

// Opens the pane again after Rocky was sent away, unless the person closed it.
const returnToPane = ($: Ticking) => {
  if (!parked || closed) return
  parked = false
  void lookAtState($)
  $.ui.open({ id: PANE, title: TITLE }).catch(quiet)
}

// ---- questions: does the session wait for the person? -----------------------
// The engine says so itself, as an event at each change (`session.state`), and
// when asked. A menu the person opened is no question.
let waitsFor: RockyMood['waiting'] = ''
let isBusy = false // or waiting: an idle event is still to come
let isIdle = false // it said so: neither of the two is true before anything is known
let isPermission = false // the question is about a call, not the sandbox or a worker
let isCaughtUp = false // no question is open from before this load, whose call he would not know
const unanswered = () => [...calls.values()].filter(call => call.need !== undefined)
// Only a question that must be about one call says what for: the only one that has
// asked, and asked before the question came up. An agent's call is never named, and
// while an agent has one open, whatever it is, no other is.
const needLine = () => {
  const [call, other] = unanswered()
  const isSure =
    isPermission && isCaughtUp && call?.isPrompted === true && other === undefined && ![...calls.values()].some(c => c.agentId !== undefined)
  const need = isSure ? call.need : ''
  if (need === undefined || need === '') return YES_OR_NO
  // A longer name has room without the verb.
  return [need, need.replace(/^run /, '')].map(words => `need you: ${words}?`).find(line => line.length <= ROOM) ?? YES_OR_NO
}
const YES_OR_NO_ASKS: readonly unknown[] = ['permission prompt', 'sandbox request', 'worker request']
let changes = 0 // events heard, so an answer that one overtook is dropped
// Answers the call that has its yes by this news, if that is certain: it was the
// only one that had asked, and its question was the last. Any other that asked may
// have waited too, nobody knows how long, so it has no time.
const hear = (state: SessionState | undefined): Call | undefined => {
  const wasPermission = isPermission
  isIdle = state?.status === 'idle'
  isBusy = state !== undefined && !isIdle
  const isAsked = state?.status === 'waiting' && state.waitingFor !== 'dialog open'
  isPermission = isAsked && state.waitingFor === 'permission prompt'
  waitsFor = !isAsked ? '' : YES_OR_NO_ASKS.includes(state.waitingFor) ? 'permission' : 'question'
  const open = unanswered()
  if (isPermission) for (const call of open) call.isPrompted = true
  else if (wasPermission) for (const { timed } of open) if (timed) timed.isUnknown = true
  if (state === undefined || state.status === 'waiting') return undefined
  isCaughtUp = true
  const [call, other] = open
  const allowed = wasPermission && isBusy && call?.isPrompted === true && !call.isMixed && other === undefined ? call : undefined
  for (const answered of open.filter(c => c.isPrompted)) {
    answered.need = undefined
    answered.isPrompted = false
  }
  return allowed
}

// Asked where an event may have been missed, or its write refused: when Rocky
// comes back, on /rocky, when a session (or a reload) starts, and when it is idle.
// An idle session has no turn, whatever is stored: the end of one may have been
// missed. (Not if a prompt or an event overtook the answer.) `told` is what an
// event said, for when the state cannot be read.
let turns = 0 // main turns whose start was written
const lookAtState = async ($: Clocked, told?: SessionState) => {
  try {
    const before = changes
    const turn = turns
    const { state = told } = await $.session.info().catch(error => {
      if (!told) throw error
      return { state: told }
    })
    const isNews = changes === before
    const wasBusy = isBusy
    if (isNews) hear(state)
    const noTurn = isNews && state?.status === 'idle'
    if (noTurn) settleSoon?.(wasBusy)
    await apply($, (m, now) => (noTurn && m.rest === 'turn' && turns === turn ? held(m, now, '') : undefined))
  } catch {
    // the next change tells
  }
}

// The calls a person was asked about, by id, until they settle or a turn ends.
const asked = new Set<string>()
const NOT_THAT = 'okay: you said no'
// The person said no to a call of the main turn, and it has started none since:
// its end is no cheer, and what still runs beside it does not replace the line.
let saidNo = false

// ---- friends: the subagents -------------------------------------------------
// A subagent's spawn is a +1 and its own `turn.complete` (carrying its agent id,
// for foreground and background agents alike) a -1, with its report to read a
// status token from. Teammates (idle between turns) are not counted. The running
// set lives in state, so it survives a reload; each entry counts for FRIEND_TTL_MS
// from its start, so a completion that never came cannot leave a count for ever.
const MAX_FRIENDS_KEPT = 200
const TOMBSTONE_MS = 60 * 1000

// The name an agent is shown by: the part before `__` (a CAST name like
// `code-reviewer__rocky-narrate`), only if it is plain (letters, digits, `_`,
// `:`, `-`), not sensitive-looking, and cut to 24 characters; else `friend`.
const friendType = (raw: unknown): string => {
  if (typeof raw !== 'string') return 'friend'
  const part = raw.split('__')[0] ?? ''
  if (!/^[A-Za-z0-9_:-]+$/.test(part) || sensitive(part)) return 'friend'
  const shown = clean(part.slice(0, MAX_SHOWN))
  return shown === '' ? 'friend' : shown
}

const pruneFriends = (reg: unknown, now: number): Friends => {
  if (typeof reg !== 'object' || reg === null) return {}
  const live = Object.entries(reg as Record<string, unknown>)
    .filter((entry): entry is [string, { at: number; type: string; gone?: true }] => {
      const f = entry[1] as { at?: unknown; type?: unknown; gone?: unknown } | null
      if (typeof f !== 'object' || f === null || typeof f.at !== 'number' || typeof f.type !== 'string') return false
      return f.at + (f.gone === true ? TOMBSTONE_MS : FRIEND_TTL_MS) > now
    })
  // Over the cap, a note of an early end (a tombstone) is the first to go: a live
  // start is never evicted in favour of one.
  const newest = (a: [string, { at: number }], b: [string, { at: number }]) => b[1].at - a[1].at
  const starts = live.filter(([, f]) => f.gone !== true).sort(newest).slice(0, MAX_FRIENDS_KEPT)
  const notes = live.filter(([, f]) => f.gone === true).sort(newest).slice(0, MAX_FRIENDS_KEPT - starts.length)
  return Object.fromEntries([...starts, ...notes])
}

// Changes the running set, and the start times the bubble counts (kept in the
// mood record). Writes only where Rocky is allowed. Returns the set as it was
// before `mutate`.
const syncFriends = async ($: Clocked, mutate: (reg: Friends, now: number) => Friends) => {
  const now = await $.clock.now()
  if (!(await allowed($))) return undefined
  let before: Friends = {}
  const reg = await update($, friendsAtom, (stored): Friends => {
    before = pruneFriends(stored, now)
    return pruneFriends(mutate(before, now), now)
  })
  const starts = Object.values(reg).filter(f => f.gone !== true).map(f => f.at)
  // Asked again right before this write: a `cd` can land between the two.
  if (!(await allowed($))) return before
  await update($, moodAtom, (m): RockyMood => ({ ...m, friendStarts: starts }))
  return before
}

// ---- an answered turn that waits for its friends ----
// While friends work after an answered turn (`rest` is 'friends') he is not done.
// The wait ends in one place, `endWait`: when the session has been idle for a while,
// since it is busy as long as an agent runs. (Claude may start a turn for a friend's
// result; then the end of that one decides.) He jumps only where all of it is known
// to have gone well: he saw the wait begin, heard each friend end, and none was
// stopped, broke or reported a problem. This load knows that; after a reload nobody does.
type Wait = {
  working: Set<string> // the ids whose end was not heard
  isGood: boolean
  last: string // the line of the friend that ended last
}
let wait: Wait | undefined
const SETTLE_MS = 4000
let friendEndedAt = Number.NEGATIVE_INFINITY // when the last one was heard to, counted or not
let settleSoon: ((isShown?: boolean) => void) | undefined // with the `$` of the session's start, as the tickers
let isSettling = false // that time runs, and he is still shown at work

// What he says meanwhile: the name of a friend is told if it is the only one and
// has a plain one.
const FRIENDS_WORK = 'friends still work'
const friendLine = (type: string) => (type === 'friend' ? 'friend friend' : `friend: ${type}`)
const friendsLine = (stored: unknown, count: number, now: number) => {
  if (count === 0) return (isSettling && wait?.last) || FRIENDS_WORK
  const [one, other] = Object.values(pruneFriends(stored, now)).filter(f => f.gone !== true)
  const type = one && !other && count === 1 ? friendType(one.type) : 'friend'
  return type === 'friend' ? FRIENDS_WORK : friendLine(type)
}

// The rests that wait for no friend: after a turn that was not answered, a /clear ('ready') or a /resume ('').
const WAITS_FOR_NONE: readonly RockyMood['rest'][] = ['stopped', 'failed', 'ready', '']
const endWait = async ($: Clocked) => {
  const rest = (await allowed($)) ? (await read($, moodAtom)).rest : undefined
  if (rest === undefined) wait = undefined // sent away: what he misses now is not known
  else if (isIdle && WAITS_FOR_NONE.includes(rest)) await syncFriends($, () => ({})) // as below
  else if (!isBusy && rest === 'friends') {
    const isGood = wait?.isGood === true && wait.working.size === 0
    await syncFriends($, () => ({})) // an idle session has none
    await apply($, (m, now) => {
      if (m.rest !== 'friends' || isBusy) return undefined
      if (isGood && !(m.mood === 'worry' && m.until > now)) return cheered(m, now)
      return holdsTheBubble(m, now) ? held(m, now, 'done') : { mood: 'idle', detail: '', gen: m.gen, rest: 'done' }
    })
  }
  if (isBusy && wait) wait.last = '' // it takes longer: something else is at work
  isSettling = false
}

// One at a time: the count written is always from the latest set.
let friendsChain: Promise<unknown> = Promise.resolve()
const inFriendsChain = (work: () => Promise<unknown>) => {
  friendsChain = friendsChain.then(work).catch(quiet)
  return friendsChain
}

// Agents seen to start as teammates: their (idle-between-turns) ends are not ends
// of a friend, and leave no note. (Remembered for this load only.)
const teammates = new Set<string>()
const MAX_TEAMMATES_KEPT = 200

// Where an agent that was given its own directory runs, by the guard's own
// judgement: 'work' and 'unknown' are not tracked at all. `elsewhere` stays
// tracked on purpose: worktrees often sit outside ~/Projects/personal (in /tmp,
// say) and they are not work.
const placeOf = async ($: Judging, cwd: string) => {
  try {
    return judge(cwd, await $.env.get('HOME'), config).why
  } catch {
    return 'unknown'
  }
}

const friendStarted = async ($: Clocked, agentId: string, type: string, cwd: string | undefined) => {
  if (cwd !== undefined) {
    const why = await placeOf($, cwd)
    if (why === 'work' || why === 'unknown') return
  }
  let isNew = false
  const before = await syncFriends($, (reg, now) => {
    isNew = reg[agentId]?.gone !== true
    if (!isNew) {
      // its end came first: this start is dropped
      const { [agentId]: late, ...rest } = reg
      return rest
    }
    return { ...reg, [agentId]: { at: now, type } }
  })
  if (before !== undefined && isNew) wait?.working.add(agentId)
}

// A mood that is still showing and must not be replaced by a finished agent's: a
// face the assistant set, a failure, or an outcome. (Others may be.)
const holdsTheBubble = (m: RockyMood, now: number) =>
  m.until > now && (m.says === true || m.mood === 'worry' || m.mood === 'happy')

// An agent ended: one fewer, and a mood for how its report says it went.
let friendNod = '' // the line of the last good one
const friendFinished = async ($: Clocked, agentId: string, reason: unknown, answer: unknown) => {
  settleSoon?.()
  const status = reason === 'answer' ? agentStatus(answer) : undefined
  const isTrouble = reason !== 'answer' || (status !== undefined && status !== 'DONE')
  if (wait && isTrouble) wait.isGood = false
  let type: string | undefined
  const before = await syncFriends($, (reg, now) => {
    friendEndedAt = now
    const known = reg[agentId]
    if (known !== undefined && known.gone !== true) {
      type = known.type
      const { [agentId]: gone, ...rest } = reg
      return rest
    }
    // never seen to start (yet): a short-lived note, so a late start is dropped
    return { ...reg, [agentId]: { at: now, type: 'friend', gone: true } }
  })
  if (before === undefined || type === undefined) return
  if (wait) {
    wait.working.delete(agentId)
    wait.last = friendLine(type)
  }
  if (status === undefined) return
  const out = agentOutcome(type, status)
  await apply($, (m, now) => {
    // (A problem is not kept from the person by the nod for another friend.)
    const isNod = isTrouble && !m.says && m.mood === 'happy' && m.detail === friendNod
    if (saidNo || (holdsTheBubble(m, now) && !isNod)) return undefined
    if (!isTrouble) friendNod = out.detail
    return { mood: out.mood, detail: out.detail, gen: m.gen, ttl: out.ttl }
  })
}

// A new session starts with no friends.
const resetFriends = async ($: Clocked) => {
  if (!(await allowed($))) return
  await update($, friendsAtom, (): Friends => ({}))
  if (await allowed($)) await update($, moodAtom, (m): RockyMood => ({ ...m, friendStarts: [] }))
}

// ---- Rocky's own words: the rocky_mood tool ---------------------------------
// The assistant can set Rocky's face. The tool exists only where Rocky is
// allowed when the session starts; it cannot be withdrawn later, so its handler
// asks again and answers "not here" (writing nothing) where he is not.
const ROCKY_TOOL_NAME = 'rocky_mood'
const ROCKY_TOOL = 'mcp__rocky-buddy__rocky_mood' // as the model names it

// A rocky_mood call within this long of the last one that took is ignored.
const SAID_COOLDOWN_MS = 5000
let lastSaidAt = Number.NEGATIVE_INFINITY

// The context fill (a whole percent) the last measure showed, so only an upward
// crossing of 80 or 90 speaks. Undefined until a measure has been seen.
const CONTEXT_LINE = 'brain full: '
const CONTEXT_WORRY_MS = 20000
const COMPACT_HAPPY_MS = 6000
let lastPercent: number | undefined

// A mood that must not be replaced by a context or compaction line: a face the
// assistant set, a failure, an outcome. Rocky's own context worry may be.
const holdsAgainstSession = (m: RockyMood, now: number) =>
  holdsTheBubble(m, now) && !(m.says !== true && m.mood === 'worry' && m.detail.startsWith(CONTEXT_LINE))

// How long each mood the assistant sets lasts (idle: at once).
const SAID_TTL_MS: Record<OwnMood, number> = { happy: 6000, worry: 30000, thinking: 60000, working: 20000, idle: 0 }

const MOOD_TOOL_SPEC = {
  name: ROCKY_TOOL_NAME,
  description:
    "Set Rocky's face in his side pane when the work hits a real moment: blocked, fixed, shipped, waiting on the user. " +
    "Line: up to five plain words, letters only, in Rocky's doubled style (e.g. 'fix good good', 'worry: review blocks'). " +
    'At most once per turn, never on routine steps. Never put secrets, paths or command text in the line. ' +
    "The line is required but may be empty: Rocky then shows the mood's own words.",
  inputSchema: {
    type: 'object',
    properties: {
      mood: { type: 'string', enum: ['happy', 'worry', 'thinking', 'working', 'idle'] },
      line: { type: 'string', maxLength: 60 },
    },
    required: ['mood', 'line'],
    additionalProperties: false,
  },
  isDeferred: false, // in the tool list, not behind ToolSearch
} as const

// (SAID_LINE below is the stated contract in one pattern; the per-word shape is
// stricter, so it never decides alone.)
// A line the assistant gave, made safe to draw, and held to WORDS ONLY: after
// the usual cleaning it must be at most five words of ASCII letters (an apostrophe
// or hyphen inside a word, and `! ? : , .` at its end), each at most 12 letters and
// 24 characters. No digits, symbols, `_`, `@`, `/`, `\\`, `$` or backticks, and
// no dots inside a word: that is what keeps a key, a token, a path or a command
// out of the bubble (a name filter is not enough for that). Anything else drops
// the whole line, and the mood shows its own words.
const MAX_SAID_WORDS = 5
const MAX_SAID_LETTERS = 12
const SAID_WORD = /^[A-Za-z]+(?:['-][A-Za-z]+)?[!?:,.]*$/
const SAID_LINE = /^[A-Za-z][A-Za-z '!?:,.-]*$/

const saidLine = (line: unknown): string => {
  if (typeof line !== 'string') return ''
  // Cut first (a huge line is not worth cleaning), then cleaned to a length longer
  // than any good line, so a cut ('…') is never kept.
  const shown = clean(line.slice(0, 200), 80)
  if (!SAID_LINE.test(shown) || sensitive(shown)) return ''
  const words = shown.split(' ')
  if (words.length > MAX_SAID_WORDS) return ''
  for (const word of words) {
    const letters = Array.from(word).filter(ch => /[A-Za-z]/.test(ch)).length
    if (!SAID_WORD.test(word) || letters > MAX_SAID_LETTERS || word.length > 2 * MAX_SAID_LETTERS) return ''
  }
  return shown
}

// (Called only after session.start has found Rocky allowed: the inactive path
// returns before it, so the tool is never registered anywhere else.)
const registerMoodTool = async ($: Pick<EngineInterface, 'tool'>) => {
  await $.tool.register(MOOD_TOOL_SPEC as never)
}

// Whether the person closed the pane earlier in this same session: a reload runs
// session.start again.
const wasClosed = async ($: Pick<EngineInterface, 'session'> & StateDollar) => {
  try {
    const session = await read($, closedAtom)
    return session !== '' && session === (await $.session.id())
  } catch {
    return false
  }
}

export const register: Register = (on, options) => {
  config = options

  on('session.start', async ($, e, next) => {
    withSessionStart = (restart, period) => startTicker($, restart, period)
    let timer: { cancel: () => void } | undefined
    settleSoon = (isShown = true) => {
      if (isShown) isSettling = true
      timer?.cancel()
      timer = $.clock.after(SETTLE_MS, () => {
        void inFriendsChain(() => endWait($))
      })
    }
    wait = undefined // the friends of one that a reload cut are not known any more
    settleSoon()
    // A new session may draw pictures again, and checks its work folder afresh.
    workChecked = undefined
    useImages = true
    altDenies = 0
    otherDenies = 0
    lastSaidAt = Number.NEGATIVE_INFINITY // a new session may set a face at once
    lastPercent = undefined
    renewLive()
    closed = await wasClosed($)

    // The command exists everywhere, so /rocky can say why he is not here.
    try {
      await $.command.register({
        name: 'rocky',
        description: 'Show Rocky, the helper in a side pane (personal sessions only)',
        argumentHint: '[close]',
      })
    } catch {
      // the pane still opens without its slash command
    }

    // Each effect is asked about just before it, so a `cd` that lands between
    // two of them cannot get the second one through.
    if (!(await allowed($))) {
      // Whatever an earlier session left running stops too, and a pane left
      // open closes (with or without a ticker).
      await standDown($).catch(quiet)
      return next(e)
    }
    try {
      await ensureTicker($, true) // asks again, last
    } catch {
      // a later turn, call or /rocky tries again
    }
    if (!closed && (await allowed($))) {
      parked = false // opened here: the turn.start reopen has nothing to do
      $.ui.open({ id: PANE, title: TITLE }).catch(quiet)
    }

    // The tool exists only in a session where Rocky is allowed.
    try {
      await registerMoodTool($)
    } catch {
      // no tool, no face from the assistant: the rest still works
    }

    // A reload re-runs this: clear whatever mood it left, but not the words of the
    // rest (a new session begins with 'ready' stored), and ask what goes on now.
    void lookAtState($)
    try {
      await apply($, m => ({ mood: 'idle', detail: '', gen: m.gen }))
      await inFriendsChain(() => resetFriends($))
      if (await allowed($)) await update($, fallbackAtom, (): Fallback => 'image')
    } catch {
      // state trouble must not stop the pane opening
    }

    return next(e)
  })

  // The person's close stands: nothing brings the pane back but /rocky or a new
  // session. (Our own close does not come here: a plugin's hooks skip its calls.)
  on('ui.close', async ($, e, next) => {
    const done = await next(e)
    if (e.id === PANE) await (e.origin.kind === 'person' ? closeForGood($) : silence($)).catch(quiet)
    return done
  })

  // The helper ends with the session (Claude Code itself often ends it first).
  // After a /clear or a /resume the process goes on, and the pane with it. No
  // session.start follows: he is ready again here, or knows nothing of the session
  // that was resumed, and an end of the old turn that is still to come is late.
  // (Heard only when the next session's turn has begun, it says nothing of that one.)
  on('session.end', async ($, e, next) => {
    if (e.reason === 'clear' || e.reason === 'resume') {
      const rest = e.reason === 'clear' ? 'ready' : ''
      if (turnSession === undefined || turnSession === e.sessionId) {
        mainTurn = ''
        turnSession = undefined
        turnEnds++
        await apply($, m => (mainTurn === '' ? { mood: 'idle', detail: '', gen: m.gen + 1, rest } : undefined)).catch(quiet)
      }
    } else {
      await stopLive($, true).catch(quiet)
    }
    return next(e)
  })

  on('command.run', { command: 'rocky' }, async ($, e) => {
    workChecked = undefined // asked for by the person: look at the work folder again
    const v = await verdict($)
    if (!v.ok) {
      return {
        text: v.why === 'work' ? 'Rocky stays home in work sessions.' : 'Rocky only visits personal sessions.',
      }
    }
    // Without fullscreen rendering Claude Code hears no mouse, so a click on the
    // pane's close mark does nothing there. This is the way out that always works.
    if (e.args.trim() === 'close') {
      await closeForGood($)
      await $.ui.close({ id: PANE }).catch(quiet)
      return { text: 'Rocky rests. /rocky brings him back.' }
    }
    closed = false
    if (await allowed($)) await update($, closedAtom, () => '')
    await ensureTicker($).catch(quiet)
    void lookAtState($)
    if (await allowed($)) {
      parked = false
      await $.ui.open({ id: PANE, title: TITLE })
    }

    if (!isLiveHere) return { text: 'Rocky is here.' } // the built-in figure has no stone
    isLegendSaid = true
    if (!isLegendClaimed) void claimLegend($) // the reply does not wait for the store
    return { text: `Rocky is here.\n${LEGEND}` }
  })

  // `gen` counts main turn boundaries: a tool call that settles after one it
  // did not start in writes nothing. Only the main turn moves it: turn.start
  // and turn.complete with an agentId (a subagent's loop) do nothing here,
  // while a subagent's tool calls still move Rocky.
  // Both note the turn before their first wait: a turn can end while its start
  // still waits for the host, and an end can come after the next start.
  let mainTurn: string | undefined // the id of the last one that started
  let isOver = false // and whether it has ended
  let turnSession: string | undefined // and its session, once that is known
  let turnEnds = 0 // how many have ended
  on('turn.start', async ($, e, next) => {
    if (!e.agentId) {
      mainTurn = e.turnId
      isOver = false
      turnSession = undefined
      void $.session.id().then(id => {
        if (mainTurn === e.turnId) turnSession = id
      }).catch(quiet)
      asked.clear()
      dropAll(undefined)
      saidNo = false
    }
    if (!(await allowed($))) {
      // The directory changed under the session: Rocky leaves (the pane closes
      // even if no ticker is running).
      await standDown($).catch(quiet)
      return next(e)
    }
    await ensureTicker($).catch(quiet)
    // Back from being sent away: the pane we closed opens again.
    // `parked` is read after the answer, in the same breath as it is cleared and
    // the pane opened (as the tool path does), so two callers cannot both open it.
    if (await allowed($)) returnToPane($)
    if (closed) void rememberClosed($).catch(quiet)
    if (!e.agentId) {
      await apply($, m => {
        if (isOver || mainTurn !== e.turnId) return undefined
        lastWords = ''
        running = undefined
        turns++
        return { mood: 'thinking', detail: '', gen: m.gen + 1, rest: 'turn' }
      })
    }

    return next(e)
  })

  on('turn.complete', async ($, e, next) => {
    // A subagent's turn is its whole run: it ended. Observed only.
    if (e.agentId) {
      dropAll(e.agentId)
      const done = await next(e)
      try {
        const id = e.agentId
        if (!teammates.has(id)) inFriendsChain(() => friendFinished($, id, e.reason, e.answer))
      } catch {
        // Rocky's count is not worth the turn
      }
      return done
    }
    // (An end that comes after the next turn's start takes nothing from that one.)
    const isLate = mainTurn !== undefined && mainTurn !== e.turnId
    const no = saidNo
    if (!isLate) {
      turnEnds++
      asked.clear()
      dropAll(undefined)
      running = undefined
      saidNo = false
    }
    if (mainTurn === e.turnId) isOver = true
    if (!(await allowed($))) {
      await standDown($).catch(quiet) // idempotent: closes a pane left open
      return next(e)
    }
    // The boundary first, so a call settling during the completion is late.
    if (!isLate) await bumpGen($)
    const done = await next(e)

    // A face the assistant set holds through the turn's end (the gen bump above
    // has already happened, and the late-settle guard rests on that). Only a turn
    // that answered is a happy one, and not where a person's no was the last word,
    // nor while a friend still works: he waits for the last (see Wait).
    // A working or thinking face ends: a tool in his hand says that Claude is still at it.
    const isAnswered = e.reason === 'answer' && !no
    const end = { aborted: ['idle', ''], other: ['worry', TURN_FAILED] } as const
    const [mood, detail] = end[e.reason === 'aborted' ? 'aborted' : 'other']
    const write = async (friends?: Friends) => apply($, (m, now) => {
      if (mainTurn !== undefined && mainTurn !== e.turnId) return undefined
      const isWaiting = isAnswered && friendsAt(m, now) > 0
      if (isWaiting) {
        const working = Object.entries(pruneFriends(friends, now)).filter(([, f]) => f.gone !== true)
        wait = { working: new Set(working.map(([id]) => id)), isGood: true, last: '' }
      }
      if (isAnswered && !isWaiting) return cheered(m, now)
      const rest = isWaiting ? 'friends' : e.reason === 'answer' || e.reason === 'aborted' ? 'stopped' : 'failed'
      if (m.says === true && m.until > now && (m.mood === 'worry' || m.mood === 'happy')) return held(m, now, rest)
      if (isWaiting) return { mood: 'idle', detail: '', gen: m.gen + 1, rest }
      if (no && (e.reason === 'answer' || e.reason === 'aborted')) return { mood: 'thinking', detail: NOT_THAT, gen: m.gen + 1, ttl: HAPPY_MS, rest }
      return { mood, detail, gen: m.gen + 1, rest }
    })
    // In the friends' chain: those that have started are counted, and none ends in between.
    await (isAnswered ? inFriendsChain(async () => write(await read($, friendsAtom))) : write())

    return done
  })

  // The assistant sets Rocky's face. This hook answers the call itself.
  on('tool.call', { tool: ROCKY_TOOL }, async ($, e) => {
    drop(e.tool_use_id)
    if (!(await allowed($))) return { result: 'Rocky is not here.' } // no state written
    const { mood, line } = e
    if (!isMood(mood)) return { deny: `${ROCKY_TOOL_NAME}: mood must be one of happy, worry, thinking, working, idle` }
    if (typeof line !== 'string') return { deny: `${ROCKY_TOOL_NAME}: line is required, a string` }
    // Once in a few seconds: a call right after the last is ignored (an ok, no write).
    const at = await $.clock.now()
    if (at - lastSaidAt < SAID_COOLDOWN_MS) return { result: 'ok' }
    const said = saidLine(line)
    // The cooldown starts only once the write has landed: a guard that bailed, or
    // a write that threw, spends none.
    if (await apply($, m => ({ mood, detail: said, gen: m.gen, ttl: SAID_TTL_MS[mood], says: true }))) {
      lastSaidAt = at
    }
    return { result: 'ok' } // never an echo of the line
  }).catch(() => ({ deny: `${ROCKY_TOOL_NAME} failed` }))

  // The hook awaits nothing of Rocky's: his pre-write and post-write run beside
  // the call, and the result goes back exactly as `next` produced it.
  // (Moved to the background, or interrupted: its end is not known.)
  const isCutShort = (e: { run_in_background?: boolean }, ran: object) => {
    const result: unknown = 'result' in ran ? ran.result : undefined
    if (e.run_in_background === true) return true
    if (typeof result !== 'object' || result === null) return false
    return ('backgroundTaskId' in result && result.backgroundTaskId !== undefined) || ('interrupted' in result && result.interrupted === true)
  }
  on('tool.call', async ($, e, next) => {
    if (!e.agentId) saidNo = false
    let gen: number | undefined
    let shape: Shape = { line: fallbackLine(e.tool) } // narrated from the input in the chain below
    const work = WORK_OF.get(e.tool) ?? 'run'
    const id: unknown = e.tool_use_id ?? {}
    const call: Call = { agentId: e.agentId, isPrompted: false }
    calls.set(id, call)
    const endsBefore = turnEnds
    const pre = (async () => {
      const v = await verdict($)
      if (!v.ok) {
        // Sent away: stop any ticker and close the pane (harmless if nothing
        // is open), so a pane left open in a work directory does not stay.
        await standDown($)
        return
      }
      shape = narrate(e.tool, e, v)
      if (shape.timed) call.timed = { line: shape.line, withTime: shape.timed, isUnknown: false }
      // Back from being sent away: the pane we closed opens again.
      returnToPane($)
      void ensureTicker($).catch(quiet)
      await apply($, (m, now) => {
        if (!e.agentId && turnEnds !== endsBefore) return undefined // its turn is over
        gen = m.gen
        return saidNo ? undefined : workOn(m, now, shape.line, work, e.agentId, call.timed && calls.get(id) === call ? call : undefined)
      })
    })().catch(quiet)

    const ran = await next(e).finally(() => drop(id))
    const failed = 'deny' in ran ? ran.deny !== undefined : ran.isError === true
    // The dialog closes after the call it refused has settled, but before one it
    // allowed has run. (With two dialogs in a row, one that ran and failed under
    // the second reads as a no.)
    const refused = asked.delete(e.tool_use_id) && failed && waitsFor !== ''
    if (refused && !e.agentId) saidNo = true
    // The result as the model read it: nothing of it is shown but a count of failed
    // tests (see outcome.ts).
    const text = 'text' in ran && typeof ran.text === 'string' ? ran.text : undefined
    void pre
      .then(async () => {
        const started = gen
        if (started === undefined) return
        await apply($, (m, now) => {
          if (m.gen !== started) return undefined // a turn boundary passed: late
          if (refused) {
            lastWords = NOT_THAT
            return { mood: 'thinking', detail: NOT_THAT, gen: m.gen }
          }
          if (saidNo) return undefined
          // "good" only for what is known to have gone well (a kind is only ever that of a command)
          const isKnown = failed || (shape.kind !== undefined && e.tool === 'Bash' && !isCutShort(e, ran) && isDone(e.command, shape.kind))
          const outcome = isKnown ? outcomeFor(shape.kind, shape.runner, failed, text) : undefined
          // What he does now: the command that still runs beside the call that ended.
          // (One that ended in words of its own is not what he does any more.)
          const left = [...calls.values()].filter(c => c.timed?.at !== undefined).at(-1)
          if ((left || outcome || failed) && lastWords === shape.line) {
            lastWords = left?.timed?.line ?? ''
            running = left
          }
          if (outcome) return { ...outcome, gen: m.gen }
          if (failed) return { mood: 'worry', detail: failedLine(e.tool), gen: m.gen }
          // the assistant's own face is not undone by a call that ends
          if (m.says === true && m.until > now) return undefined
          // a worry is over once a call ran
          const back = running?.timed?.line === lastWords ? running.timed : undefined
          if (m.mood !== 'worry' && m.mood !== 'thinking' && !(back && m.detail === shape.line)) return undefined
          if (lastWords === '' || lastWords === NOT_THAT) lastWords = shape.line
          return { mood: 'working', detail: back?.line ?? shape.line, gen: m.gen, work: back ? 'run' : work }
        })
      })
      .catch(quiet)

    return ran
  }).catch(($, e, next) => next(e))

  // A subagent started: one more friend. Observed only: what `next` settled to
  // goes back as it came, and nothing about the spawn is rewritten. (If a hook
  // beneath throws, this hook fails after `next` was called and its `.catch` is
  // asked: `next(e)` there replays the settled result and nothing beneath runs
  // again, as the docs' "Caught" section says, so the spawn happens once.)
  on('agent.spawn', async ($, e, next) => {
    const r = await next(e)
    try {
      const id = r?.agentId
      if (typeof id === 'string' && id !== '' && id.length <= 200 && e.isTeammate === true) {
        if (teammates.size >= MAX_TEAMMATES_KEPT) teammates.clear()
        teammates.add(id)
      }
      if (typeof id === 'string' && id !== '' && id.length <= 200 && e.isTeammate !== true) {
        const type = friendType(e.subagentType)
        const cwd = typeof e.cwd === 'string' ? e.cwd : undefined
        inFriendsChain(() => friendStarted($, id, type, cwd))
      }
    } catch {
      // Rocky's count is not worth the spawn
    }
    return r
  }).catch(($, e, next) => next(e))

  // Observes the context fill: an upward crossing of 80 or 90 worries him.
  on('session.measure', async ($, e, next) => {
    const r = await next(e)
    try {
      const p: unknown = e.context?.percent
      if (typeof p === 'number' && Number.isInteger(p) && p >= 0 && p <= 100) {
        const before = lastPercent
        lastPercent = p
        const crossed = (before === undefined || before < 80) && p >= 80 || (before === undefined || before < 90) && p >= 90
        if (crossed) {
          void (async () => {
            await apply($, (m, now) =>
              holdsAgainstSession(m, now)
                ? undefined
                : { mood: 'worry', detail: `${CONTEXT_LINE}${p}%`, gen: m.gen, ttl: CONTEXT_WORRY_MS },
            )
          })().catch(quiet)
        }
      }
    } catch {
      // Rocky's worry is not worth the measure
    }
    return r
  })

  // Observes a compaction of the main loop: when it stands, Rocky is happy.
  on('session.compact', async ($, e, next) => {
    const r = await next(e)
    try {
      if (!e.agentId && e.trigger !== 'precompute' && r && !('skip' in r && r.skip !== undefined) && Array.isArray(r.messages)) {
        void (async () => {
          await apply($, (m, now) =>
            holdsAgainstSession(m, now)
              ? undefined
              : { mood: 'happy', detail: 'brain small now', gen: m.gen, ttl: COMPACT_HAPPY_MS },
          )
        })().catch(quiet)
      }
    } catch {
      // Rocky's cheer is not worth the compaction
    }
    return r
  })

  // Observes the permission verdict and changes nothing: what `next` settled to
  // goes back as it came (an ask handed up as heard stays the engine's own).
  // Notes the calls a person is asked about, to know their no from a failure.
  on('tool.check', async ($, e, next) => {
    // (A throw from `await next(e)` itself is left to the `.catch`, which re-runs the chain beneath, as documented.)
    const r = await next(e)
    // Nothing here may throw before `return r`: the verdict goes back untouched.
    try {
      // (not Rocky's own tool: it answers itself, so nothing would take its id out)
      if (e.tool !== ROCKY_TOOL && e.tool_use_id) {
        if (isPersonAsk(r?.decision, e.approver)) asked.add(e.tool_use_id)
      }
      if (e.tool_use_id && r?.decision === 'ask') {
        // One whose start he did not hear, or his own tool's, makes the question unclear.
        const known = e.tool === ROCKY_TOOL ? undefined : calls.get(e.tool_use_id)
        const call = known ?? { agentId: e.agentId, isPrompted: false }
        call.need = known ? needOf(e.tool, e.input) : ''
        if (!known) calls.set(e.tool_use_id, call)
        const open = unanswered()
        if (open.length > 1) for (const one of open) one.isMixed = true
      }
    } catch {
      // Rocky's note is not worth the verdict
    }
    return r
  }).catch(($, e, next) => next(e))

  // Observes what the session does. After the answer to a question Rocky goes on
  // with what he did before it, however long that took.
  on('session.state', ($, e, next) => {
    const was = waitsFor
    changes++
    if (e.status === 'idle') settleSoon?.(isBusy)
    const allowed = hear(e)
    if (was !== waitsFor) {
      const goesOn = was !== '' && e.status === 'busy'
      void apply($, (m, now) => {
        // It has its yes (a no ends the call first): it runs from now on.
        if (allowed?.timed) Object.assign(allowed.timed, { at: now, isUnknown: false })
        return goesOn && !m.says && (m.mood === 'working' || m.mood === 'thinking')
          ? showing(m)
          : undefined
      }).catch(quiet)
    }
    if (e.status === 'idle') void lookAtState($, e)
    return next(e)
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e, next) => {
    if (!(await allowed($))) return next(e)
    const table = $.ui.resolve(e)
    const { Box, Text } = table
    // Only the terminal surface has an Image.
    const Image = e.surface === 'terminal' && 'Image' in table ? table.Image : undefined
    const columns = Math.max(1, e.props.bodyColumns)
    const bodyRows = e.props.scroll.bodyRows
    const stored = await read($, moodAtom)
    const frame = await read($, frameAtom)
    const fallback = await read($, fallbackAtom)
    const m = shownMood(stored, frame.now, stored.rest === 'friends' ? await read($, friendsAtom) : undefined)
    const line = lineAt(m, frame.now)
    // The colour of Claude Code's own permission prompts, for frame and words; the words say it too.
    const isYours = m.mood === 'waiting' || yourTurn(m, frame.now) !== ''
    const look = isYours ? { color: 'permission' as const } : { dimColor: m.mood === 'idle' }

    // Blank rows above center the bubble and the figure in a pane that is taller.
    const spacer = (rows: number) =>
      Array.from({ length: Math.max(0, Math.floor((bodyRows - rows) / 2)) }, (_, i) => (
        <Text key={`p${i}`} mono wrap="truncate">{' '}</Text>
      ))

    if (Image && fallback === 'image') {
      const box = imageBox(columns, bodyRows)
      if (!isLiveOn(config.live)) {
        withoutLive()
      } else {
        // The bubble below and the helper get their mood from this one draw.
        const cell = await read($, { plugin: 'engine', key: 'cellPixels' }).catch(() => undefined)
        const pose = poseOf(m)
        const change = `${pose} ${lineFor(m, frame.now)}` // what is seen, but for the time, so that nothing else wakes the helper
        // The person may have closed the pane during this draw, or a newer draw took its place.
        if (!closed && !next.signal.aborted) wantLive({ mood: pose, change, size: pictureSize(box, cell) })
      }
      const png = framePath($.plugin.root, m.mood, isMotionReduced() ? 0 : pictureFrame(frame.n, 0))
      const source = livePicture() ?? { file: png, format: 'png' as const }
      const margin = Math.floor((columns - box.columns) / 2)
      return (
        <Box flexDirection="column">
          {spacer(3 + box.rows)}
          {bubble(line, columns, margin + Math.floor(box.columns / 2)).map((row, i) => (
            <Text key={`b${i}`} mono wrap="truncate" {...look}>{row}</Text>
          ))}
          <Box marginLeft={margin}>
            <Image key={IMAGE_KEY} source={source} columns={box.columns} rows={box.rows} alt={line} />
          </Box>
        </Box>
      )
    }

    const frames = ART[drawnAs(m.mood)]
    const { rows: art, center } = fit(frames[frame.n % frames.length] ?? [], columns)

    return (
      <Box flexDirection="column">
        {spacer(BLOCK_ROWS)}
        {bubble(line, columns, center).map((row, i) => (
          <Text key={`b${i}`} mono wrap="truncate" {...look}>{row}</Text>
        ))}
        {art.map((row, i) => (
          <Text key={`a${i}`} mono wrap="truncate">{row || ' '}</Text>
        ))}
      </Box>
    )
  })
}

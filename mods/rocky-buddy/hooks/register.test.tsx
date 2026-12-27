import { expect, mock, test } from 'claude-code/testing'
import type { Engine } from 'claude-code/testing'
import type { On, SessionState, UiBlitArgs } from 'claude-code'

import { agentOutcome, agentStatus, failCount, isDone, isPersonAsk, outcomeFor } from './outcome'

const PANE = {
  plugin: 'rocky-buddy',
  component: 'Pane',
  requestId: 'rocky',
  props: {
    title: 'Rocky',
    isFocused: false,
    bodyColumns: 40,
    placement: 'dock',
    scroll: { offset: 0, bodyRows: 10 },
    view: {},
  },
} as const

const surfaces = ['terminal', 'desktop'] as const

// What the ticker swapped into the picture: every `$.ui.blit` the plugin made.
let blits: UiBlitArgs[] = []
let clockStart = 0 // where `engine`'s mock clock starts (ms)
let opened = 0 // panes opened
// Which frame file a blit named: its mood and index.
const picture = (b: UiBlitArgs) => {
  const file = 'source' in b && 'file' in b.source ? b.source.file : ''
  const m = /assets\/frames\/(\w+)-(\d\d)\.png$/.exec(file)
  return m ? { mood: m[1], index: Number(m[2]) } : undefined
}

// `blit` is what `$.ui.blit` answers (an object, read afresh at each call so a
// test can change it), or a hook of its own.
const engine = (
  on: On,
  toolResult: Record<string, unknown> | (() => Promise<unknown>) = { result: {} },
  blit: Record<string, unknown> | ((e: UiBlitArgs) => Promise<unknown>) = {},
  home = HOME,
) => {
  blits = []
  opened = 0
  world(on, home)
  on('ui.open', () => {
    opened++
    return { value: { isPlaced: true } } as never
  })
  on('ui.blit', async (_, e) => {
    blits.push(e)
    return { value: typeof blit === 'function' ? await blit(e) : blit } as never
  })
  on('command.register', () => ({ value: { command: 'rocky' } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('tool.call', (typeof toolResult === 'function' ? toolResult : () => toolResult) as never)
  on('turn.start', () => ({ turnId: 't1' }))
  on('turn.complete', () => ({ text: '' }))
  const startAt = clockStart
  clockStart = 0
  return mock.clock(on, { now: startAt })
}

const moodMounted = async ($: any, line: RegExp, bodyColumns = 40) => {
  const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns }, surface: 'desktop' })
  const found = Boolean(await ui.find({ type: 'Text', text: line }))
  await ui.unmount()
  return found
}

const HOME = '/Users/test'
const PERSONAL = `${HOME}/Projects/personal/eridian`
const SESSION = { cwd: PERSONAL, surface: 'desktop', isInteractive: true } as const

// The session's directory as `$.session.cwd()` answers it: a test moves it.
let cwdNow = PERSONAL
let cwdBroken = false // `$.session.cwd()` fails
let missing = new Set<string>() // paths `$.fs.exists` says are not there
let existsBroken = false // `$.fs.exists` fails
let existsCalls = 0 // how often `$.fs.exists` was asked
let holdCwdNth = 0 // the Nth `$.session.cwd()` from now waits until `releaseCwd`
let releaseCwd: () => void = () => {}
// What the guard reads of the world: $HOME, and the session's directory.
// Lets what the plugin left running beside a call (its mood writes) finish.
const settle = async () => {
  const later = (globalThis as { setTimeout?: (fn: () => void, ms: number) => unknown }).setTimeout
  for (let i = 0; i < 6; i++) {
    if (later) await new Promise<void>(resolve => later(resolve, 0))
    else for (let j = 0; j < 200; j++) await Promise.resolve()
  }
}

// What the engine's record says the session is doing, and what its answer waits for.
let stateNow: SessionState = { status: 'idle' }
let holdState: Promise<void> | undefined

const world = (on: On, home = HOME) => {
  stateNow = { status: 'idle' }
  const hold = holdState
  holdState = undefined
  on('session.info', async () => {
    const state = stateNow // as it was asked
    await (hold ?? holdState)
    return { value: { state } } as never
  })
  on('session.state', (_, e) => ({ status: e.status }))
  cwdNow = PERSONAL
  cwdBroken = false
  missing = new Set()
  existsBroken = false
  existsCalls = 0
  on('fs.exists', (_, e) => {
    existsCalls++
    if (existsBroken) throw new Error('network location')
    return { value: !missing.has((e as { path: string }).path) } as never
  })
  mock.env(on, { HOME: home })
  holdCwdNth = 0
  on('session.cwd', async () => {
    if (holdCwdNth > 0 && --holdCwdNth === 0) {
      await new Promise<void>(resolve => {
        releaseCwd = resolve
      })
    }
    if (cwdBroken) throw new Error('the session has no directory')
    return { value: cwdNow } as never
  })
}

const COMPLETE = { reason: 'answer', answer: 'ok', durationMs: 1, isAborted: false } as never

test('a failing tool call shows the worry line, on every surface', async ($, on) => {
  engine(on, { result: {}, isError: true })
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'false' })

  for (const surface of surfaces) {
    const ui = await $.ui.mount({ ...PANE, surface })
    expect((await ui.find({ type: 'Text', text: /worry: Bash failed/ }))?.text).toMatch(/worry: Bash failed/)
    await ui.unmount()
  }
})

test('a working call names its tool', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })

  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: /run run: ls/ })).toBeTruthy()
  await ui.unmount()
})

test('turn.complete is happy, then idle once the decay has passed', async ($, on) => {
  const clock = engine(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.turn.complete({ turnId: 't1', ...(COMPLETE as object) } as never)

  const happy = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await happy.find({ type: 'Text', text: /done done done/ })).toBeTruthy()
  await happy.unmount()
  expect(await isCalm($)).toBe(false)

  await clock.advance(4500)

  expect(await isCalm($)).toBe(true)
  const idle = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await idle.find({ type: 'Text', text: /done done done/ })).toBeTruthy()
  await idle.unmount()
})

test('a stale decay does not clobber a newer mood', async ($, on) => {
  const clock = engine(on)
  await $.session.start(SESSION)
  await $.turn.complete({ turnId: 't1', ...(COMPLETE as object) } as never)
  await clock.advance(1000)
  await $.turn.start({ text: 'again', turnId: 't2' })
  await clock.advance(4000)

  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: /hmm hmm hmm/ })).toBeTruthy()
  await ui.unmount()
})

test('every row fits a narrow pane', async ($, on) => {
  engine(on, { result: {}, isError: true })
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'x' })

  for (const surface of surfaces) {
    const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns: 12 }, surface })
    const rows = await ui.findAll({ type: 'Text' })
    expect(rows.length).toBeGreaterThan(0)
    for (const row of rows) {
      expect(typeof row.text).toBe('string')
      expect((row.text as string).length).toBeLessThanOrEqual(12)
    }
    await ui.unmount()
  }
})

test('every bubble row is as wide as the top', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'x' })

  for (let bodyColumns = 4; bodyColumns <= 60; bodyColumns++) {
    const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns }, surface: 'desktop' })
    const rows = await ui.findAll({ type: 'Text' })
    const [top, mid, bottom] = rows.map(r => (r.text as string).length)
    expect(rows.length).toBeGreaterThanOrEqual(3)
    expect(mid).toBe(top)
    expect(bottom).toBe(top)
    await ui.unmount()
  }
})

test('a subagent tool call still sets working', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'ls', agentId: 'a1' })

  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: /run run: ls/ })).toBeTruthy()
  await ui.unmount()
})

for (const answer of [{ result: { ok: 1 } }, { deny: 'no' }]) {
  test(`the tool.call hook returns what next produced: ${Object.keys(answer)[0]}`, async ($, on) => {
    engine(on, answer)
    await $.session.start(SESSION)
    await $.turn.start({ text: 'go', turnId: 't1' })
    const ran = await $.tool.call({ tool: 'Bash', command: 'ls' })
    expect(ran).toEqual(answer)
  })
}

test('a session.start mid-mood resets to idle at once', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  expect(await moodMounted($, /run run: ls/)).toBe(true)

  await $.session.start(SESSION)

  // before any tool call; and there was a turn, so he is not `ready` again
  expect(await moodMounted($, /\|\s+\.\.\.\s+\|/)).toBe(true)
})

test('a session.start after turn.complete resets happy to idle', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.turn.complete({ turnId: 't1', ...(COMPLETE as object) } as never)
  await $.session.start(SESSION)

  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: /good good good/ })).toBeFalsy()
  expect(await ui.find({ type: 'Text', text: /done done done/ })).toBeTruthy()
  await ui.unmount()
})

test('a tool call that settles after turn.complete leaves happy alone', async ($, on) => {
  world(on)
  mock.clock(on)
  on('command.register', () => ({ value: { command: 'rocky' } }))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('turn.start', () => ({ turnId: 't1' }))
  on('turn.complete', () => ({ text: '' }))
  // The call is still running when the turn completes, then fails.
  on('tool.call', async () => {
    await $.turn.complete({ turnId: 't1', ...(COMPLETE as object) } as never)
    return { result: {}, isError: true } as never
  })
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'late' })

  expect(await moodMounted($, /done done done/)).toBe(true)
  expect(await moodMounted($, /worry/)).toBe(false)
})

test('a subagent turn.complete moves nothing, and its tool calls still do', async ($, on) => {
  world(on)
  mock.clock(on)
  on('command.register', () => ({ value: { command: 'rocky' } }))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('turn.start', () => ({ turnId: 't1' }))
  on('turn.complete', () => ({ text: '' }))
  // A subagent's turn ends while a main-turn call is in flight; the call fails.
  on('tool.call', async () => {
    await $.turn.complete({ turnId: 'sub', agentId: 'a1', ...(COMPLETE as object) } as never)
    return { result: {}, isError: true } as never
  })
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await settle()

  // the subagent's turn.complete neither made Rocky happy nor made the call late
  expect(await moodMounted($, /worry: Bash failed/)).toBe(true)
  expect(await moodMounted($, /done done done/)).toBe(false)

  await $.tool.call({ tool: 'Bash', command: 'ls', agentId: 'a1' })
  await settle()
  expect(await moodMounted($, /worry: Bash failed/)).toBe(true)
})

test('a subagent turn.complete followed by a tool call shows run run: ls', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.turn.complete({ turnId: 'sub', agentId: 'a1', ...(COMPLETE as object) } as never)
  // the subagent's completion changed nothing
  expect(await moodMounted($, /hmm hmm hmm/)).toBe(true)
  await $.tool.call({ tool: 'Bash', command: 'ls' })

  expect(await moodMounted($, /run run: ls/)).toBe(true)
})

test('thinking and working decay to an idle body, and each write pushes the decay out', async ($, on) => {
  const clock = engine(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  expect(await moodMounted($, /hmm hmm hmm/)).toBe(true)
  await clock.advance(100000)
  expect(await moodMounted($, /hmm hmm hmm/)).toBe(true) // a long silent turn is still thinking
  await clock.advance(21000)
  expect(await bubbleSays($)).toBe('hmm hmm hmm') // the words stay while the turn runs
  expect(await isCalm($)).toBe(true)

  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await clock.advance(15000)
  expect(await moodMounted($, /run run: ls/)).toBe(true)
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  // 25s after the first write: its decay (20s) has passed, the second's has not
  await clock.advance(10000)
  expect(await moodMounted($, /run run: ls/)).toBe(true)
  await clock.advance(11000)
  expect(await bubbleSays($)).toBe('run run: ls')
  expect(await isCalm($)).toBe(true)
})

test('a turn.complete that fails leaves thinking to expire', async ($, on) => {
  world(on)
  const clock = mock.clock(on)
  on('command.register', () => ({ value: { command: 'rocky' } }))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('turn.start', () => ({ turnId: 't1' }))
  on('turn.complete', () => {
    throw new Error('the completion failed')
  })
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  let failed = false
  try {
    await $.turn.complete({ turnId: 't1', ...(COMPLETE as object) } as never)
  } catch {
    failed = true
  }
  expect(failed).toBe(true)
  expect(await moodMounted($, /hmm hmm hmm/)).toBe(true)
  await clock.advance(121000)

  expect(await isCalm($)).toBe(true)
})

test('an expired mood draws idle with no write, the stored mood unchanged', async ($, on) => {
  const clock = engine(on)
  const writes: string[] = []
  on('state.set', async (_, e, next) => {
    if ((e as { key?: unknown }).key === 'mood') writes.push(JSON.stringify(e))
    return next(e)
  })
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await clock.advance(0) // the tool call's own writes land
  const moodWrites = () => writes.length
  const before = moodWrites()

  await clock.advance(21000)

  expect(await isCalm($)).toBe(true)
  expect(moodWrites()).toBe(before)
  // the last mood written is still working: nothing wrote idle
  expect(writes.length).toBeGreaterThan(0)
  expect(writes[writes.length - 1]).toContain('working')
  expect(writes[writes.length - 1]).not.toContain('idle')
})

test('frame writes keep landing after some are refused', async ($, on) => {
  const clock = engine(on)
  let refuse = 0
  let landed = 0
  on('state.set', async (_, e, next) => {
    if ((e as { key?: unknown }).key !== 'frame') return next(e)
    if (refuse > 0) {
      refuse--
      // a write the host refuses (as while a draw runs): it did not land
      return { value: { isSet: false, version: 0 } }
    }
    landed++
    return next(e)
  })
  await $.session.start(SESSION)
  refuse = 3
  await clock.advance(83 * 15) // the three refused stamps
  const before = landed
  await clock.advance(83 * 50)

  // the ticker went on after the refusals: ~10 more stamps landed
  expect(landed - before).toBeGreaterThanOrEqual(9)
})

const WAKERS = {
  turn: async ($: Engine) => {
    await $.turn.start({ text: 'go', turnId: 't1' })
  },
  'tool call': async ($: Engine) => {
    await $.tool.call({ tool: 'Bash', command: 'ls' })
  },
  '/rocky': async ($: Engine) => {
    await $.command.run({ command: 'rocky', args: '' } as never)
  },
}

for (const [name, wake] of Object.entries(WAKERS)) {
test(`a ticker that has died is started again by a ${name}`, async ($, on) => {
  let periods = 0
  let refused = false
  // Registered before the clock, so it hears each period first: it refuses the
  // 12th period of the first interval (after two stamps), which ends it.
  on('clock.every', { ms: 83 }, async (_, e, next) => {
    periods++
    if (periods === 12) {
      refused = true
      return { deny: 'refused' } as never
    }
    return next(e)
  })
  const clock = engine(on)
  on('command.run', () => ({ text: '' }))
  let landed = 0
  on('state.set', async (_, e, next) => {
    if ((e as { key?: unknown }).key === 'frame') landed++
    return next(e)
  })
  await $.session.start(SESSION)
  await clock.advance(83 * 14)
  expect(refused).toBe(true)
  const stopped = landed
  expect(stopped).toBeGreaterThan(0) // it had been stamping
  await clock.advance(450 * 10)
  expect(landed).toBe(stopped) // the interval is over

  await wake($)
  await clock.advance(450 * 10)
  expect(landed).toBeGreaterThan(stopped + 5) // and it was started again
})
}

test('every mood and frame draws the same height, exactly 20 columns wide', async ($, on) => {
  world(on)
  on('command.register', () => ({ value: { command: 'rocky' } }))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('tool.call', (_, e) => ({ result: {}, ...(e.tool === 'Bash' && 'command' in e && e.command === 'bad' ? { isError: true } : {}) }) as never)
  on('turn.start', () => ({ turnId: 't1' }))
  on('turn.complete', () => ({ text: '' }))
  const clock = mock.clock(on)
  await $.session.start(SESSION)

  const seen: Record<string, Set<number>> = {}
  const widest: number[] = []
  const sample = async (mood: string, line: RegExp) => {
    for (let tick = 0; tick < 6; tick++) {
      const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns: 20 }, surface: 'desktop' })
      const rows = await ui.findAll({ type: 'Text' })
      expect(await ui.find({ type: 'Text', text: line })).toBeTruthy()
      ;(seen[mood] ??= new Set()).add(rows.length)
      // the art rows follow the three bubble rows
      for (const row of rows.slice(3)) widest.push((row.text as string).length)
      // nothing vertical below the body: no center leg
      const legs = rows.slice(3 + 5)
      expect(legs).toHaveLength(2)
      for (const row of legs) expect(row.text as string).not.toContain('|')
      await ui.unmount()
      await clock.advance(450)
    }
  }

  await sample('idle', /ready: ask me/)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await sample('thinking', /hmm hmm hmm/)
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await sample('working', /run run: ls/)
  await $.tool.call({ tool: 'Bash', command: 'bad' })
  // 20 columns clip the bubble's text: the line is read by its start
  await sample('worry', /worry: Bash/)
  await $.turn.complete({ turnId: 't1', ...(COMPLETE as object) } as never)
  // happy decays after 4s: sampling it takes 6 ticks of 450ms, inside that
  await sample('happy', /done done done/)

  expect(Object.keys(seen)).toHaveLength(5)
  const heights = new Set([...Object.values(seen)].flatMap(h => [...h]))
  expect(heights.size).toBe(1)
  expect(widest.length).toBeGreaterThan(0)
  // the widest art row is the idle frame's first, 20 columns exactly
  expect(Math.max(...widest)).toBe(20)
})

const IDLE_0 = [
  ' \\\\               //',
  '  \\\\   .-"""-.   //',
  "   `-./ # . # \\.-'",
  '      | . # . |',
  '      \\_.-"-._/',
  '      /  /    \\',
  '    _/ _/      \\_',
]

test('the idle frame reaches the pane exactly as drawn, arms and legs', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)

  const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns: 40 }, surface: 'desktop' })
  const rows = (await ui.findAll({ type: 'Text' })).map(r => r.text)
  await ui.unmount()

  // The bubble takes the first three rows; the art follows, whitespace and all.
  // 40 columns: the art sits 10 columns in, centered
  expect(rows.slice(3)).toEqual(IDLE_0.map(r => ' '.repeat(10) + r))
})

for (const bodyColumns of [16, 15]) {
  test(`a ${bodyColumns}-column pane loses both sides alike, never an arm`, async ($, on) => {
    engine(on)
    await $.session.start(SESSION)

    const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns }, surface: 'desktop' })
    const art = (await ui.findAll({ type: 'Text' })).map(r => r.text as string).slice(3)
    await ui.unmount()

    // an odd drop takes the extra column from the left (3 left, 2 right at 15),
    // which keeps the body's axis on the pane's middle
    const left = Math.ceil((20 - bodyColumns) / 2)
    expect(art.map(r => r.padEnd(bodyColumns))).toEqual(
      IDLE_0.map(r => r.padEnd(20).slice(left, left + bodyColumns).padEnd(bodyColumns)),
    )
    expect(art.some(r => r.includes('..'))).toBe(false)
  })
}

test('the bubble is centered over the body, its pointer in the middle', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)

  const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns: 40 }, surface: 'desktop' })
  const [top, , bottom] = (await ui.findAll({ type: 'Text' })).map(r => r.text as string)
  await ui.unmount()

  const lead = (top as string).length - (top as string).trimStart().length
  const width = (top as string).trim().length
  // 40 columns: the body's center is column 20
  expect(lead + Math.floor(width / 2)).toBe(20)
  expect((bottom as string).indexOf('v')).toBe(20)
})

test('at 60 columns the art starts at column 20, the bubble over the body', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)

  const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns: 60 }, surface: 'desktop' })
  const rows = (await ui.findAll({ type: 'Text' })).map(r => r.text as string)
  await ui.unmount()

  const art = rows.slice(3)
  // idle frame 0: the left hand sits at offset 1 of the art
  expect(art[0]?.search(/\S/)).toBe(21)
  expect(art).toEqual(IDLE_0.map(r => ' '.repeat(20) + r))
  expect((rows[2] as string).indexOf('v')).toBe(30)
})

test('a taller pane puts blank rows on top, centering the bubble and the art', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)

  // 10 rows of content in 20: 5 blank rows above
  const tall = { ...PANE.props, scroll: { offset: 0, bodyRows: 20 } }
  const ui = await $.ui.mount({ ...PANE, props: tall, surface: 'desktop' })
  const rows = (await ui.findAll({ type: 'Text' })).map(r => r.text as string)
  await ui.unmount()

  expect(rows.length).toBe(15)
  expect(rows.slice(0, 5).every(r => r.trim() === '')).toBe(true)
  expect(rows[5]).toMatch(/^\s*\.-/) // the bubble's top
  expect(rows.slice(8)).toEqual(IDLE_0.map(r => ' '.repeat(10) + r))
})

test('a worry that has run out does not block working', async ($, on) => {
  world(on)
  const clock = mock.clock(on)
  on('command.register', () => ({ value: { command: 'rocky' } }))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('turn.start', () => ({ turnId: 't1' }))
  let calls = 0
  let midCall = false
  on('tool.call', async () => {
    calls++
    if (calls === 1) return { result: {}, isError: true } as never
    midCall = await moodMounted($, /run run: ls/)
    return { result: {} } as never
  })
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'false' })
  expect(await moodMounted($, /worry: Bash failed/)).toBe(true)

  await clock.advance(21000)
  await $.tool.call({ tool: 'Bash', command: 'ls' })

  // while the second call runs, Rocky works; he does not stay in an old worry
  expect(midCall).toBe(true)
})

test('only one ticker runs, however often the ticker is checked', async ($, on) => {
  let creations = 0
  on('clock.every', { ms: 83 }, async (_, e, next) => {
    creations++
    return next(e)
  })
  const clock = engine(on)
  let landed = 0
  on('state.set', async (_, e, next) => {
    if ((e as { key?: unknown }).key === 'frame') landed++
    return next(e)
  })
  await $.session.start(SESSION)
  await $.session.start(SESSION) // a second start replaces the first ticker
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  // two session.starts made two intervals (one clock.every dispatch each,
  // for its first period); the turn and the tool call made no third
  expect(creations).toBe(2)
  const before = landed
  await clock.advance(83 * 50)

  // one interval, 50 periods, a stamp every fifth: a second ticker would
  // roughly double the 10 writes
  expect(landed - before).toBeLessThanOrEqual(11)
  expect(landed - before).toBeGreaterThanOrEqual(9)
})

test('a clock that fails on the tool path leaves the tool result unchanged', async ($, on) => {
  world(on)
  const answer = { result: { ok: 1 } }
  let failNext = false
  // Our own clock, so one read can be made to fail: the first after failNext
  // is ensureTicker's, which the tool path starts un-awaited; the reads that
  // follow (the mood writes) succeed.
  on('clock.now', () => {
    if (failNext) {
      failNext = false
      throw new Error('the clock is gone')
    }
    return { value: 0 } as never
  })
  // A `clock.every` hook answers each period's wait; it is not a TimerCall and
  // has no `cancel` (the kit refuses an answer that is neither { value } nor
  // { deny }, and a stub that resolved at once would spin). Never resolving
  // keeps the interval from firing at all.
  on('clock.every', () => new Promise<never>(() => {}))
  on('command.register', () => ({ value: { command: 'rocky' } }))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('turn.start', () => ({ turnId: 't1' }))
  on('tool.call', () => answer as never)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })

  failNext = true
  const ran = await $.tool.call({ tool: 'Bash', command: 'ls' })

  await settle() // Rocky's own work runs beside the call
  expect(failNext).toBe(false) // the failing read was reached
  expect(ran).toEqual(answer)
  // the tool path's own mood writes went through
  expect(await moodMounted($, /run run: ls/)).toBe(true)
})

// ---- the picture (terminal surface) ----

const TALL = { ...PANE.props, bodyColumns: 40, scroll: { offset: 0, bodyRows: 20 } }

const mountTerminal = async ($: Engine, props: Record<string, unknown> = TALL) =>
  $.ui.mount({ ...PANE, props: props as never, surface: 'terminal' })

test("the terminal draws the picture from a file, keyed rocky, with the mood's first frame", async ($, on) => {
  engine(on)
  await $.session.start(SESSION)

  const idle = await mountTerminal($)
  const image = await idle.find({ type: 'Image', key: 'rocky' })
  // 24 x 10 cells, the picture's 240 x 210 at about 2:1 cells
  expect(image?.props).toMatchObject({ key: 'rocky', columns: 24, rows: 10, alt: 'ready: ask me' })
  const source = image?.props.source as { file: string; format: string }
  expect(source.format).toBe('png')
  expect(source.file.startsWith('/')).toBe(true) // absolute: the plugin's root
  expect(source.file.endsWith('assets/frames/idle-00.png')).toBe(true)
  await idle.unmount()

  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  const working = await mountTerminal($)
  const next = await working.find({ type: 'Image', key: 'rocky' })
  expect((next?.props.source as { file: string }).file.endsWith('assets/frames/working-00.png')).toBe(true)
  expect(next?.props.alt).toBe('run run: ls')
  // the bubble is still text above it
  expect(await working.find({ type: 'Text', text: /run run: ls/ })).toBeTruthy()
  await working.unmount()
})

test('the picture shrinks to the pane', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)

  // 10 rows less the bubble's 3 leave 7: 16 columns at about 2:1 cells
  const small = await mountTerminal($, { ...PANE.props, bodyColumns: 30, scroll: { offset: 0, bodyRows: 10 } })
  const image = await small.find({ type: 'Image', key: 'rocky' })
  expect(image?.props).toMatchObject({ columns: 16, rows: 7 })
  await small.unmount()

  const narrow = await mountTerminal($, { ...PANE.props, bodyColumns: 12, scroll: { offset: 0, bodyRows: 20 } })
  expect((await narrow.find({ type: 'Image', key: 'rocky' }))?.props).toMatchObject({ columns: 12 })
  await narrow.unmount()
})

test('a tick blits the next frame file of the mood, in order', async ($, on) => {
  const clock = engine(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  blits = []

  await clock.advance(83 * 4)

  expect(blits).toHaveLength(4)
  expect(blits.every(b => b.requestId === 'rocky' && b.key === 'rocky')).toBe(true)
  const seen = blits.map(b => picture(b))
  expect(seen.every(p => p?.mood === 'working')).toBe(true) // working's frames, not another mood's
  for (let k = 1; k < seen.length; k++) {
    expect(seen[k]?.index).toBe((((seen[k - 1]?.index as number) + 1) % 12))
  }
  expect(blits.every(b => 'source' in b && 'file' in b.source && b.source.format === 'png')).toBe(true)
})

test('the pane and the ticker agree on the frame showing', async ($, on) => {
  const clock = engine(on)
  await $.session.start(SESSION)
  await clock.advance(83 * 5) // the first stamp: the frame counter moves to 1
  const stamped = blits[blits.length - 1]
  expect(stamped && picture(stamped)?.index).toBe(5) // 1 stamp = 5 ticks of frames

  const ui = await mountTerminal($)
  const image = await ui.find({ type: 'Image', key: 'rocky' })
  await ui.unmount()
  // what the pane draws at a stamp is what the ticker blitted at it
  expect((image?.props.source as { file: string }).file.endsWith('idle-05.png')).toBe(true)
})

test('an expired mood is blitted as idle', async ($, on) => {
  const clock = engine(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await clock.advance(21000)
  blits = []

  await clock.advance(83 * 3)

  expect(blits).toHaveLength(3)
  for (const b of blits) expect(picture(b)?.mood).toBe('idle')
})

// The engine's own words for a refused blit (the blit doc in the types).
const ALT = 'an Image drawing its alt there'
const ALT_FILE = 'a file this terminal cannot read'
const NOT_MOUNTED = 'not mounted'
const NOT_MOUNTED_DOC = "Nothing of this plugin's is mounted there" // the doc's own words

for (const words of [ALT, 'the Image draws its alt here', ALT_FILE]) {
test(`two denies in a row (${words}) flip the pane to the ASCII figure`, async ($, on) => {
  const clock = engine(on, { result: {} }, { deny: words })
  await $.session.start(SESSION)

  const before = await mountTerminal($)
  expect(await before.find({ type: 'Image', key: 'rocky' })).toBeTruthy()
  await before.unmount()

  await clock.advance(83 * 12) // the first deny, then the second a stamp later

  const after = await mountTerminal($, { ...PANE.props, bodyColumns: 40, scroll: { offset: 0, bodyRows: 10 } })
  expect(await after.find({ type: 'Image' })).toBeUndefined()
  const rows = (await after.findAll({ type: 'Text' })).map(r => r.text)
  expect(rows.slice(3)).toEqual(IDLE_0.map(r => ' '.repeat(10) + r))
  await after.unmount()
  // and it stops blitting
  const sent = blits.length
  await clock.advance(83 * 20)
  expect(blits.length).toBe(sent)
})
}

test('one such deny does not flip, a broken run does not add up, and a deny that only mentions alt does not count', async ($, on) => {
  const answer: Record<string, unknown> = { deny: ALT }
  const clock = engine(on, { result: {} }, answer)
  await $.session.start(SESSION)
  await clock.advance(83 * 2) // one such deny
  answer.deny = NOT_MOUNTED // breaks the run
  await clock.advance(415 * 2)
  answer.deny = ALT // one again, alone (one tick of the slow ticker)
  await clock.advance(415)
  answer.deny = undefined // a success breaks the run too (two bring the fast rate back)
  await clock.advance(415 * 3)
  answer.deny = ALT // one again, alone
  await clock.advance(83 * 3)
  answer.deny = 'the alt text is empty' // alt in another sense, many times
  await clock.advance(415 * 6)
  answer.deny = undefined // the picture draws
  await clock.advance(415 * 3)
  answer.deny = ALT // one more, alone
  await clock.advance(83 * 3)

  const ui = await mountTerminal($)
  expect(await ui.find({ type: 'Image', key: 'rocky' })).toBeTruthy()
  await ui.unmount()
})

test('while blits are refused the ticker slows to the stamp period, and recovers', async ($, on) => {
  const answer: Record<string, unknown> = { deny: NOT_MOUNTED }
  const clock = engine(on, { result: {} }, answer)
  await $.session.start(SESSION)

  await clock.advance(83 * 20) // 1660 ms
  // the first tick is refused; the rest come one per 415 ms
  expect(blits.length).toBeLessThanOrEqual(5)
  expect(blits.length).toBeGreaterThanOrEqual(3)

  answer.deny = undefined // a pane is mounted: two blits land, then the fast rate is back
  await clock.advance(415 * 3)
  blits = []
  await clock.advance(83 * 20)

  // back to 12 fps
  expect(blits.length).toBeGreaterThanOrEqual(18)
  const ui = await mountTerminal($)
  expect(await ui.find({ type: 'Image', key: 'rocky' })).toBeTruthy()
  await ui.unmount()
})

test('a restart while a tick is in flight does not let that tick block the new ticker', async ($, on) => {
  let release: () => void = () => {}
  let held = false
  // The first blit waits until released: its tick is still in flight.
  const clock = engine(on, { result: {} }, async () => {
    if (!held) {
      held = true
      await new Promise<void>(resolve => {
        release = resolve
      })
    }
    return {}
  })
  await $.session.start(SESSION)
  await clock.advance(83) // the first tick starts and waits in its blit
  expect(blits).toHaveLength(1)

  await $.session.start(SESSION) // a restart: a new ticker, the old one dead
  blits = []
  await clock.advance(83 * 4)
  // the new ticker ticks on although the old tick never finished: 4 ticks, not
  // 8 (two tickers)
  expect(blits.length).toBeGreaterThanOrEqual(3)
  expect(blits.length).toBeLessThanOrEqual(5)

  release()
  await clock.advance(83 * 4)
  // finishing the old tick broke nothing, and woke no second ticker
  expect(blits.length).toBeGreaterThanOrEqual(6)
  expect(blits.length).toBeLessThanOrEqual(9)
})

test('a desktop pane draws the ASCII figure, with no Image', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)

  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Image' })).toBeUndefined()
  expect(await ui.find({ type: 'Text', text: /\.-"""-\./ })).toBeTruthy()
  await ui.unmount()
})

const VALID_FILE = /assets\/frames\/idle-(0\d|1[01])\.png$/

test('a corrupt mood or a negative frame counter still names a real frame file', async ($, on) => {
  // Seeded under the right shape tags, so the values are read, not declined.
  on('state.get', (_, e) => {
    const key = (e as { key?: unknown }).key
    if (key === 'mood') {
      return { value: { version: 1, value: { shape: 'mood-9', value: { mood: 'zombie', detail: '', gen: 0, until: 1e12, friendStarts: [], waiting: '', rest: '', says: false, work: 'run', atEnd: false } } } } as never
    }
    if (key === 'frame') {
      return { value: { version: 1, value: { shape: 'frame-2', value: { n: -7, now: 0 } } } } as never
    }
    return { value: { version: 1, value: { shape: 'fallback-1', value: 'image' } } } as never
  })
  const clock = engine(on)
  await $.session.start(SESSION)
  await clock.advance(83 * 12)

  // what the pane draws
  const ui = await mountTerminal($)
  const image = await ui.find({ type: 'Image', key: 'rocky' })
  await ui.unmount()
  expect((image?.props.source as { file: string }).file).toMatch(VALID_FILE)
  // and what the ticker blits
  expect(blits.length).toBeGreaterThan(0)
  for (const b of blits) {
    expect('source' in b && 'file' in b.source ? b.source.file : '').toMatch(VALID_FILE)
  }
})

test('a pane that flaps does not restart the ticker at every success', async ($, on) => {
  let calls = 0
  // deny, success, deny, success...: never two successes in a row
  const clock = engine(on, { result: {} }, async () => (calls++ % 2 === 0 ? { deny: NOT_MOUNTED } : {}))
  await $.session.start(SESSION)

  await clock.advance(415 * 10)

  // slow throughout (the first, fast, tick aside): about one blit per stamp. A
  // restart at each success would add a fast tick after each, doubling that.
  expect(blits.length).toBeLessThanOrEqual(13)
  expect(blits.length).toBeGreaterThanOrEqual(8)
})

test('exactly two successes bring the fast rate back: one is not enough, three are not needed', async ($, on) => {
  const answer: Record<string, unknown> = { deny: NOT_MOUNTED }
  const clock = engine(on, { result: {} }, answer)
  await $.session.start(SESSION)
  // t = 83: the first (fast) tick is refused and the slow ticker starts, ticking
  // at 498, 913, 1328 ...
  await clock.advance(166)
  answer.deny = undefined // the pane is mounted from here on
  blits = []

  await clock.advance(534) // t = 700: one slow tick (498) has succeeded
  expect(blits).toHaveLength(1) // still slow: one success is not enough

  await clock.advance(545) // t = 1245: the second success (913), then fast ticks
  // 913, then 996, 1079, 1162, 1245: back at 12 fps after two, not three
  expect(blits.length).toBeGreaterThanOrEqual(4)
  expect(blits.length).toBeLessThanOrEqual(6)
})

const scripted = (script: (string | undefined)[]) => {
  let i = 0
  return async () => {
    const deny = script[i++]
    return deny ? { deny } : {}
  }
}

const drawsImage = async ($: Engine) => {
  const ui = await mountTerminal($)
  const found = Boolean(await ui.find({ type: 'Image', key: 'rocky' }))
  await ui.unmount()
  return found
}

test('a bad source refused 8 times in a row flips the pane to the ASCII figure', async ($, on) => {
  const clock = engine(on, { result: {} }, scripted(Array(8).fill('a bad source')))
  await $.session.start(SESSION)
  expect(await drawsImage($)).toBe(true)

  await clock.advance(83 + 415 * 9)

  expect(await drawsImage($)).toBe(false)
})

test('7 refusals, a success, and 7 more do not flip', async ($, on) => {
  const bad = 'cells that do not decode'
  const clock = engine(on, { result: {} }, scripted([...Array(7).fill(bad), undefined, ...Array(7).fill(bad)]))
  await $.session.start(SESSION)

  await clock.advance(83 + 415 * 20)

  expect(await drawsImage($)).toBe(true)
})

for (const words of [NOT_MOUNTED, NOT_MOUNTED_DOC, 'the size is not the mounted one']) {
test(`${words}, however many times, never flips`, async ($, on) => {
  const clock = engine(on, { result: {} }, { deny: words })
  await $.session.start(SESSION)

  await clock.advance(83 + 415 * 25) // 26 refusals

  expect(await drawsImage($)).toBe(true)
})
}
test('a not-mounted refusal breaks a run of other refusals', async ($, on) => {
  const bad = 'a bad source'
  const clock = engine(on, { result: {} }, scripted([...Array(7).fill(bad), NOT_MOUNTED, ...Array(7).fill(bad)]))
  await $.session.start(SESSION)

  await clock.advance(83 + 415 * 20)

  expect(await drawsImage($)).toBe(true)
})

test('only the doc wording for a file the terminal cannot read counts as an alt refusal', async ($, on) => {
  // "the terminal cannot read" in another sense is an ordinary refusal: two of
  // them do not flip
  const clock = engine(on, { result: {} }, scripted(['the terminal cannot read colors', 'the terminal cannot read colors']))
  await $.session.start(SESSION)

  await clock.advance(83 + 415 * 6)

  expect(await drawsImage($)).toBe(true)
})

test('a ticker retired while it waits for the clock does not stamp', async ($, on) => {
  world(on)
  // A clock of our own (mock.clock answers clock.now itself and cannot be held):
  // time moves only in `advance`, and one clock read can be held.
  let t = 0
  let hold = false
  let release: () => void = () => {}
  const waiters: { due: number; resolve: (answer: never) => void }[] = []
  on('clock.now', async () => {
    if (hold) {
      hold = false
      await new Promise<void>(resolve => {
        release = resolve
      })
    }
    return { value: t } as never
  })
  on('clock.every', (_, e) => new Promise<never>(resolve => waiters.push({ due: t + e.ms, resolve })))
  const settle = async () => {
    const later = (globalThis as { setTimeout?: (fn: () => void, ms: number) => unknown }).setTimeout
    for (let i = 0; i < 6; i++) {
      if (later) await new Promise<void>(resolve => later(resolve, 0))
      else for (let j = 0; j < 200; j++) await Promise.resolve()
    }
  }
  const advance = async (ms: number) => {
    const end = t + ms
    for (;;) {
      const next = waiters.filter(w => w.due <= end).sort((a, b) => a.due - b.due)[0]
      if (!next) break
      waiters.splice(waiters.indexOf(next), 1)
      t = next.due
      next.resolve({ value: undefined } as never)
      await settle()
    }
    t = end
  }
  on('command.register', () => ({ value: { command: 'rocky' } }))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('ui.blit', () => ({ value: {} }) as never)
  let landed = 0
  on('state.set', async (_, e, next) => {
    if ((e as { key?: unknown }).key === 'frame') landed++
    return next(e)
  })
  await $.session.start(SESSION)
  hold = true
  await advance(83 * 5) // the fifth tick stamps: its clock read is held
  expect(hold).toBe(false) // the read was reached and is waiting
  expect(landed).toBe(0)

  await $.session.start(SESSION) // a restart retires that ticker
  const before = landed
  release() // the held read now returns
  await settle()

  expect(landed).toBe(before) // the retired ticker wrote nothing
})

// ---- the work guard ----

const watch = (on: On, toolResult: Record<string, unknown> = { result: {} }, home = HOME) => {
  const seen = { writes: 0, frames: 0, periods: 0, closed: 0 }
  on('clock.every', { ms: 83 }, async (_, e, next) => {
    seen.periods++
    return next(e)
  })
  const clock = engine(on, toolResult, {}, home)
  on('state.set', async (_, e, next) => {
    seen.writes++
    if ((e as { key?: unknown }).key === 'frame') seen.frames++
    return next(e)
  })
  on('ui.close', () => {
    seen.closed++
    return { value: undefined } as never
  })
  return { clock, seen }
}

// A session in `cwd`: starts, takes a turn and a tool call, runs half a second.
// Rocky is "here" if he opened a pane, wrote state and blitted; "away" if he did
// none of those. Anything in between fails.
const visit = async ($: Engine, w: ReturnType<typeof watch>, cwd: string) => {
  const before = { opened, writes: w.seen.writes, blits: blits.length, periods: w.seen.periods }
  cwdNow = cwd
  await $.session.start({ ...SESSION, cwd })
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await w.clock.advance(83 * 6)
  const did = {
    pane: opened - before.opened,
    state: w.seen.writes - before.writes,
    blit: blits.length - before.blits,
    ticker: w.seen.periods - before.periods,
  }
  if (did.pane > 0 && did.state > 0 && did.blit > 0 && did.ticker > 0) return 'here'
  if (did.pane === 0 && did.state === 0 && did.blit === 0 && did.ticker === 0) return 'away'
  throw new Error(`half here: ${JSON.stringify(did)}`)
}

const W = `${HOME}/Projects/work`
const P = `${HOME}/Projects/personal`

test('a personal session gets Rocky, a work session does not, and work wins when both match', async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${P}/eridian`)).toBe('here')
  expect(await visit($, w, `${W}/acme`)).toBe('away')
  expect(await visit($, w, `${HOME}/Documents`)).toBe('away')
})

test('both match: work wins', { options: { personalUnder: '~/Projects', workUnder: '~/Projects/work' } }, async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${HOME}/Projects/sandbox`)).toBe('here')
  expect(await visit($, w, `${W}/acme`)).toBe('away') // inside both: work wins
  expect(await visit($, w, `${W}`)).toBe('away') // the folder itself
})

test('paths compare by segment, not by prefix', { options: { personalUnder: '~/Projects', workUnder: '~/Projects/work' } }, async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${HOME}/Projects/workshop`)).toBe('here') // not inside .../work
  expect(await visit($, w, `${HOME}/Projects/work2/app`)).toBe('here')
  expect(await visit($, w, `${HOME}/Projects/work/app`)).toBe('away')
})

test('a sibling of the personal folder is not inside it', async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${HOME}/Projects/personal2/app`)).toBe('away') // not inside .../personal
  expect(await visit($, w, `${HOME}/Projects/personalized`)).toBe('away')
  expect(await visit($, w, `${P}`)).toBe('here')
})

test('case does not matter', async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${HOME}/PROJECTS/Personal/Eridian`)).toBe('here')
  expect(await visit($, w, `${HOME}/projects/WORK/app`)).toBe('away')
})

test('. and .. and trailing slashes are normalized', async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${P}/./eridian/`)).toBe('here')
  expect(await visit($, w, `${P}/../work/app`)).toBe('away')
  expect(await visit($, w, `${W}/../personal/app`)).toBe('here')
  expect(await visit($, w, `${P}//eridian//`)).toBe('here')
})

test('the two folders are options', { options: { personalUnder: '/opt/play', workUnder: '/opt/play/serious' } }, async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, '/opt/play/game')).toBe('here')
  expect(await visit($, w, '/opt/play/serious/app')).toBe('away')
  expect(await visit($, w, `${P}/eridian`)).toBe('away') // the defaults no longer apply
})

test('with no HOME a ~ path cannot be judged: Rocky stays away (fail closed)', async ($, on) => {
  const w = watch(on, { result: {} }, '')
  expect(await visit($, w, `${P}/eridian`)).toBe('away')
})

test('with no HOME even absolute folders are not trusted', { options: { personalUnder: `${P}`, workUnder: `${W}` } }, async ($, on) => {
  const w = watch(on, { result: {} }, '')
  expect(await visit($, w, `${P}/eridian`)).toBe('away')
  expect(await visit($, w, `${W}/app`)).toBe('away')
})

test('a work session leaves everything alone and tool results pass through unchanged', async ($, on) => {
  const answer = { result: { ok: 1 } }
  const w = watch(on, answer)
  cwdNow = `${W}/acme`
  await $.session.start({ ...SESSION, cwd: cwdNow })
  const writes = w.seen.writes
  await $.turn.start({ text: 'go', turnId: 't1' })
  const ran = await $.tool.call({ tool: 'Bash', command: 'ls' })
  await $.turn.complete({ turnId: 't1', ...(COMPLETE as object) } as never)
  await w.clock.advance(83 * 20)

  expect(ran).toEqual(answer)
  expect(w.seen.writes).toBe(writes) // no state written
  expect(opened).toBe(0)
  expect(blits).toHaveLength(0)
  expect(w.seen.periods).toBe(0) // no ticker
})

test('/rocky says why he is not here', async ($, on) => {
  const w = watch(on)
  on('command.run', () => ({ text: 'the engine' }))
  void w
  cwdNow = `${W}/acme`
  await $.session.start({ ...SESSION, cwd: cwdNow })
  expect((await $.command.run({ command: 'rocky', args: '' } as never)).text).toBe('Rocky stays home in work sessions.')

  cwdNow = `${HOME}/Documents`
  await $.session.start({ ...SESSION, cwd: cwdNow })
  expect((await $.command.run({ command: 'rocky', args: '' } as never)).text).toBe('Rocky only visits personal sessions.')

  cwdNow = `${P}/eridian`
  await $.session.start({ ...SESSION, cwd: cwdNow })
  expect((await $.command.run({ command: 'rocky', args: '' } as never)).text).toBe('Rocky is here.')
})

test('a session that moves into a work directory stands down, and back', async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${P}/eridian`)).toBe('here')

  cwdNow = `${W}/acme`
  await $.turn.start({ text: 'go', turnId: 't2' }) // judged again at each turn
  expect(w.seen.closed).toBe(1) // the pane is closed
  const sent = blits.length
  const writes = w.seen.writes
  await w.clock.advance(83 * 20)
  expect(blits.length).toBe(sent) // the ticker has stopped
  expect(w.seen.writes).toBe(writes)

  cwdNow = `${P}/eridian`
  const pane = opened
  await $.turn.start({ text: 'go', turnId: 't3' })
  await w.clock.advance(83 * 6)
  expect(opened).toBe(pane + 1) // and comes back
  expect(blits.length).toBeGreaterThan(sent)
})

// The options that must never switch the work check off.
for (const bad of ['/', '.', '..', '~/..', '~/../..', 'Projects/work', '$HOME/Projects/work', '~bob/x', '${HOME}/w', ' /x', '/..']) {
  test(`workUnder ${JSON.stringify(bad)} fails closed: no Rocky anywhere`, { options: { workUnder: bad } }, async ($, on) => {
    const w = watch(on)
    expect(await visit($, w, `${P}/eridian`)).toBe('away')
  })
}

for (const bad of ['/', '.', 'rel/ative', '$HOME/p', '~bob/p']) {
  test(`personalUnder ${JSON.stringify(bad)} fails closed`, { options: { personalUnder: bad } }, async ($, on) => {
    const w = watch(on)
    expect(await visit($, w, `${P}/eridian`)).toBe('away')
  })
}

test('blank options fall back to the defaults', { options: { personalUnder: '  ', workUnder: '' } }, async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${P}/eridian`)).toBe('here')
  expect(await visit($, w, `${W}/app`)).toBe('away')
})

test('an NFD directory is inside an NFC work folder (accents do not fail open)', {
  options: { personalUnder: '~/Projects', workUnder: '~/Projects/wörk' },
}, async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${HOME}/Projects/wörk/app`)).toBe('away') // decomposed
  expect(await visit($, w, `${HOME}/Projects/wörk/app`)).toBe('away') // composed
  expect(await visit($, w, `${HOME}/Projects/wor/app`)).toBe('here')
})

test('a cwd read that fails at turn.start sends Rocky away and closes the pane', async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${P}/eridian`)).toBe('here')

  cwdBroken = true
  await $.turn.start({ text: 'go', turnId: 't2' })

  expect(w.seen.closed).toBe(1)
  const sent = blits.length
  await w.clock.advance(83 * 20)
  expect(blits.length).toBe(sent)
})

test('a cd into a work folder in the middle of a turn: the next stamp stops the ticker', async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${P}/eridian`)).toBe('here')
  expect(w.seen.closed).toBe(0)

  cwdNow = `${W}/acme` // no turn boundary: nothing re-judges but the ticker's stamp
  const frames = w.seen.frames
  await w.clock.advance(83 * 6)

  expect(w.seen.closed).toBe(1) // the pane is closed
  expect(w.seen.frames).toBe(frames) // and that stamp wrote nothing
  const sent = blits.length
  await w.clock.advance(83 * 20)
  expect(blits.length).toBe(sent)
  expect(w.seen.frames).toBe(frames)
})

test('a tool call that starts a ticker while a cd lands does not leave one running', async ($, on) => {
  // A clock of our own, so one read can be held; time moves only in `advance`.
  let t = 0
  let hold = false
  let release: () => void = () => {}
  const waiters: { due: number; resolve: (answer: never) => void }[] = []
  world(on)
  on('clock.now', async () => {
    if (hold) {
      hold = false
      await new Promise<void>(resolve => {
        release = resolve
      })
    }
    return { value: t } as never
  })
  on('clock.every', (_, e) => new Promise<never>(resolve => waiters.push({ due: t + e.ms, resolve })))
  const advance = async (ms: number) => {
    const end = t + ms
    for (;;) {
      const next = waiters.filter(w => w.due <= end).sort((a, b) => a.due - b.due)[0]
      if (!next) break
      waiters.splice(waiters.indexOf(next), 1)
      t = next.due
      next.resolve({ value: undefined } as never)
      await settle()
    }
    t = end
  }
  let frames = 0
  let sent = 0
  on('command.register', () => ({ value: { command: 'rocky' } }))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('ui.close', () => ({ value: undefined }) as never)
  on('ui.blit', () => {
    sent++
    return { value: {} } as never
  })
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('turn.start', () => ({ turnId: 't1' }))
  on('tool.call', () => ({ result: {} }) as never)
  on('state.set', async (_, e, next) => {
    if ((e as { key?: unknown }).key === 'frame') frames++
    return next(e)
  })

  await $.session.start(SESSION)
  cwdNow = `${W}/app`
  await $.turn.start({ text: 'go', turnId: 't1' }) // sent away: the ticker is gone
  cwdNow = `${P}/eridian` // back in a personal folder
  hold = true
  await $.tool.call({ tool: 'Bash', command: 'ls' }) // starts a ticker, its clock read held
  await settle()
  expect(hold).toBe(false) // the read was reached and waits

  cwdNow = `${W}/app` // the cd lands while the ticker is being made
  release()
  await settle()
  await advance(83 * 20)

  expect(sent).toBe(0) // no ticker was created
  expect(frames).toBe(0)
})

// ---- input hygiene: nothing odd is trusted ----

const ODD = [
  ['a NUL', '/opt/x\u0000y'],
  ['a newline', '/opt/x\ny'],
  ['a tab at the start', '\t/opt/x'],
  ['trailing whitespace', '/opt/x '],
  ['a segment starting with a space', '/opt/ x'],
  ['a segment ending with a space', '/opt/x /y'],
  ['a backslash', '/opt\\x'],
  ['a DEL', '/opt/x\u007f'],
] as const

for (const [what, bad] of ODD) {
  test(`workUnder with ${what} fails closed`, { options: { workUnder: bad } }, async ($, on) => {
    const w = watch(on)
    expect(await visit($, w, `${P}/eridian`)).toBe('away')
  })
  test(`personalUnder with ${what} fails closed`, { options: { personalUnder: bad } }, async ($, on) => {
    const w = watch(on)
    expect(await visit($, w, `${P}/eridian`)).toBe('away')
  })
  test(`a session directory with ${what} fails closed`, async ($, on) => {
    const w = watch(on)
    expect(await visit($, w, `${P}${bad}`)).toBe('away')
  })
}

for (const [what, home] of [
  ['a newline', '/Users/test\n'],
  ['trailing whitespace', '/Users/test '],
  ['a backslash', '/Users\\test'],
  ['a segment with a space around it', '/Users/ test'],
] as const) {
  test(`HOME with ${what} fails closed`, async ($, on) => {
    const w = watch(on, { result: {} }, home)
    // the session sits under that same odd HOME, so only the hygiene check stops it
    expect(await visit($, w, `${home}/Projects/personal/eridian`)).toBe('away')
  })
}

test('an ordinary space inside a directory name is fine', async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${P}/my project`)).toBe('here')
})

// ---- an explicit work folder must exist ----

test('an explicit workUnder that does not exist fails closed (a typo)', { options: { workUnder: '~/Project/work' } }, async ($, on) => {
  const w = watch(on)
  missing.add(`${HOME}/Project/work`)
  expect(await visit($, w, `${P}/eridian`)).toBe('away')
  missing.delete(`${HOME}/Project/work`) // now it exists
  expect(await visit($, w, `${P}/eridian`)).toBe('here')
})

test('a missing DEFAULT work folder is fine: nothing is work', async ($, on) => {
  const w = watch(on)
  missing.add(`${HOME}/Projects/work`)
  expect(await visit($, w, `${P}/eridian`)).toBe('here')
})

test('naming the default explicitly is not "explicit": a missing one is still fine', { options: { workUnder: '~/Projects/work' } }, async ($, on) => {
  const w = watch(on)
  missing.add(`${HOME}/Projects/work`)
  expect(await visit($, w, `${P}/eridian`)).toBe('here')
})

test('an fs.exists that fails fails closed for an explicit work folder', { options: { workUnder: '~/Elsewhere/work' } }, async ($, on) => {
  const w = watch(on)
  existsBroken = true
  expect(await visit($, w, `${P}/eridian`)).toBe('away')
})

// ---- sent away: the pane closes whether or not a ticker runs ----

test('sent away with no ticker at all: the pane still closes, at session.start and at each turn', async ($, on) => {
  const w = watch(on)
  cwdNow = `${W}/acme`
  await $.session.start({ ...SESSION, cwd: cwdNow })
  expect(w.seen.closed).toBe(1)
  await $.turn.start({ text: 'go', turnId: 't1' })
  expect(w.seen.closed).toBe(2)
})

test('ensureTicker finding Rocky not allowed cancels the live old ticker too', async ($, on) => {
  let t = 0
  let hold = false
  let release: () => void = () => {}
  const waiters: { due: number; resolve: (answer: never) => void }[] = []
  let closed = 0
  let sent = 0
  let frames = 0
  world(on)
  on('clock.now', async () => {
    if (hold) {
      hold = false
      await new Promise<void>(resolve => {
        release = resolve
      })
    }
    return { value: t } as never
  })
  on('clock.every', (_, e) => new Promise<never>(resolve => waiters.push({ due: t + e.ms, resolve })))
  const advance = async (ms: number) => {
    const end = t + ms
    for (;;) {
      const next = waiters.filter(w => w.due <= end).sort((a, b) => a.due - b.due)[0]
      if (!next) break
      waiters.splice(waiters.indexOf(next), 1)
      t = next.due
      next.resolve({ value: undefined } as never)
      await settle()
    }
    t = end
  }
  on('command.register', () => ({ value: { command: 'rocky' } }))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('ui.close', () => {
    closed++
    return { value: undefined } as never
  })
  on('ui.blit', () => {
    sent++
    return { value: {} } as never
  })
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('turn.start', () => ({ turnId: 't1' }))
  on('tool.call', () => ({ result: {} }) as never)
  on('state.set', async (_, e, next) => {
    if ((e as { key?: unknown }).key === 'frame') frames++
    return next(e)
  })

  await $.session.start(SESSION) // a live ticker, and an open pane
  t = 5000 // time passes with no tick landing: the ticker looks dead
  hold = true
  await $.tool.call({ tool: 'Bash', command: 'ls' }) // allowed here: ensureTicker starts, its clock read held
  await settle()
  expect(hold).toBe(false)

  cwdNow = `${W}/app`
  release()
  await settle()
  expect(closed).toBeGreaterThanOrEqual(1) // ensureTicker's "no" stood Rocky down
  await advance(83 * 20)

  expect(sent).toBe(0) // the old ticker never ticked again
  expect(frames).toBe(0)
})

test('after a cd into work, at most 4 more picture swaps happen before the pane closes', async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${P}/eridian`)).toBe('here')

  const before = blits.length
  cwdNow = `${W}/acme`
  await w.clock.advance(83 * 12)

  expect(w.seen.closed).toBe(1)
  expect(blits.length - before).toBeLessThanOrEqual(4)
})

test('the pane is opened once when a session starts again after being sent away', async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${P}/eridian`)).toBe('here')
  expect(opened).toBe(1)

  cwdNow = `${W}/acme`
  await $.turn.start({ text: 'go', turnId: 't2' }) // sent away
  cwdNow = `${P}/eridian`
  await $.session.start({ ...SESSION, cwd: cwdNow })
  expect(opened).toBe(2)
  await $.turn.start({ text: 'go', turnId: 't3' })

  expect(opened).toBe(2) // the turn does not open it a second time
})

// ---- a pane left open mid-turn ----

test('a tool call in a work directory closes a pane left open, and keeps doing so', async ($, on) => {
  const w = watch(on)
  cwdNow = `${W}/acme`
  await $.session.start({ ...SESSION, cwd: cwdNow })
  expect(w.seen.closed).toBe(1) // session.start

  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await settle()
  expect(w.seen.closed).toBe(2) // the tool call

  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await settle()
  expect(w.seen.closed).toBe(3)
  expect(opened).toBe(0)
})

test('a turn.complete in a work directory closes a pane left open', async ($, on) => {
  const w = watch(on)
  cwdNow = `${W}/acme`
  await $.session.start({ ...SESSION, cwd: cwdNow })
  const closed = w.seen.closed

  await $.turn.complete({ turnId: 't1', ...(COMPLETE as object) } as never)

  expect(w.seen.closed).toBe(closed + 1)
})

test('a cd to work mid-turn closes the pane at the next tool call, and a cd back reopens it', async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${P}/eridian`)).toBe('here')
  expect(opened).toBe(1)

  cwdNow = `${W}/acme` // no turn boundary
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await settle()
  expect(w.seen.closed).toBeGreaterThanOrEqual(1)

  const sent = blits.length
  await w.clock.advance(83 * 12)
  expect(blits.length).toBe(sent) // and the ticker is gone

  cwdNow = `${P}/eridian`
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await settle()
  expect(opened).toBe(2) // reopened

  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await settle()
  expect(opened).toBe(2) // once
})

// ---- the work folder's existence is asked once per session ----

test('fs.exists is not asked when the answer is no anyway, and once per session when it is yes', { options: { workUnder: '~/Elsewhere/work' } }, async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${HOME}/Documents`)).toBe('away') // elsewhere: no need to ask
  expect(existsCalls).toBe(0)
  expect(await visit($, w, `${P}/eridian`)).toBe('here') // many checks, one question
  expect(existsCalls).toBe(1)
  await $.turn.start({ text: 'go', turnId: 't9' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await w.clock.advance(83 * 20)
  expect(existsCalls).toBe(1)
})

test('a missing explicit work folder stays closed for the session, and /rocky looks again', { options: { workUnder: '~/Project/work' } }, async ($, on) => {
  const w = watch(on)
  on('command.run', () => ({ text: 'the engine' }))
  missing.add(`${HOME}/Project/work`)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  expect(opened).toBe(0)

  missing.delete(`${HOME}/Project/work`) // the folder appears
  await $.turn.start({ text: 'go', turnId: 't2' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await settle()
  expect(opened).toBe(0) // the cached "missing" stands
  expect(blits).toHaveLength(0)

  expect((await $.command.run({ command: 'rocky', args: '' } as never)).text).toBe('Rocky is here.')
  expect(opened).toBe(1)
  void w
})

test('an fs.exists that failed stays closed for the session, and /rocky looks again', { options: { workUnder: '~/Elsewhere/work' } }, async ($, on) => {
  watch(on)
  on('command.run', () => ({ text: 'the engine' }))
  existsBroken = true
  await $.session.start(SESSION)
  existsBroken = false
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await settle()
  expect(opened).toBe(0) // the failure was cached for the session

  expect((await $.command.run({ command: 'rocky', args: '' } as never)).text).toBe('Rocky is here.')
  expect(opened).toBe(1)
})

test('a new session looks at the work folder afresh', { options: { workUnder: '~/Project/work' } }, async ($, on) => {
  const w = watch(on)
  missing.add(`${HOME}/Project/work`)
  expect(await visit($, w, `${P}/eridian`)).toBe('away')
  missing.delete(`${HOME}/Project/work`)
  expect(await visit($, w, `${P}/eridian`)).toBe('here')
})

test('a tool call and a turn start racing to reopen a parked pane open it exactly once', async ($, on) => {
  const w = watch(on)
  expect(await visit($, w, `${P}/eridian`)).toBe('here')
  expect(opened).toBe(1)

  cwdNow = `${W}/acme`
  await $.tool.call({ tool: 'Bash', command: 'ls' }) // sent away: parked
  await settle()
  expect(w.seen.closed).toBeGreaterThanOrEqual(1)

  cwdNow = `${P}/eridian` // back
  // The turn start reads the directory three times (its first check, the
  // ticker's, and the one guarding the reopen): the third waits...
  holdCwdNth = 3
  const turn = $.turn.start({ text: 'go', turnId: 't2' })
  await settle()
  await $.tool.call({ tool: 'Bash', command: 'ls' }) // ...while the tool call gets in first and reopens
  await settle()
  expect(opened).toBe(2)

  releaseCwd() // now the turn start goes on: it must find the pane already open
  await turn
  await settle()
  expect(opened).toBe(2) // one reopen, not two
})

// ---- what the bubble says about the work ----

const bubbleRow = async ($: Engine, bodyColumns = 60) => {
  const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns }, surface: 'desktop' })
  const rows = await ui.findAll({ type: 'Text' })
  await ui.unmount()
  return rows[1]
}
// An idle Rocky's words are dim.
const isCalm = async ($: Engine) => (await bubbleRow($))?.props.dimColor === true
const bubbleSays = async ($: Engine, bodyColumns = 60) => {
  const row = (await bubbleRow($, bodyColumns))?.text as string | undefined
  return (row ?? '').replace(/^\s*\|\s*/, '').replace(/\s*\|\s*$/, '')
}

// The bubble while the call is still running (a finished test run or commit
// changes it to an outcome line).
const narrated = async ($: Engine, on: On, tool: string, input: Record<string, unknown>) => {
  let release: () => void = () => {}
  const hold = new Promise<void>(resolve => {
    release = resolve
  })
  engine(on, async () => {
    await hold
    return { result: {} }
  })
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  const call = $.tool.call({ tool, ...input } as never)
  await settle()
  const said = await bubbleSays($)
  release()
  await call
  await settle()
  return said
}

const SRC = `${P}/eridian/src`
const SPACED = 'ab.cd.'.repeat(10) // 60 characters, no long run, so it is shown (capped)

// Characters that draw as nothing or reorder text: each must vanish from a name.
const INVISIBLE: [string, number][] = [
  ['an Arabic letter mark', 0x061c], ['a soft hyphen', 0x00ad], ['a word joiner', 0x2060],
  ['a function application mark', 0x2061], ['an invisible times', 0x2062], ['an invisible separator', 0x2063],
  ['an invisible plus', 0x2064], ['a Mongolian vowel separator', 0x180e], ['a combining grapheme joiner', 0x034f],
  ['variation selector 16', 0xfe0f], ['variation selector 1', 0xfe00], ['an interlinear annotation anchor', 0xfff9],
  ['an interlinear annotation separator', 0xfffa], ['an interlinear annotation terminator', 0xfffb],
  ['a tag character', 0xe0041], ['the cancel tag', 0xe007f], ['a zero-width space', 0x200b],
  ['a zero-width joiner', 0x200d], ['a left-to-right mark', 0x200e], ['a right-to-left override', 0x202e],
  ['a bidi isolate', 0x2066], ['a byte order mark', 0xfeff],
]

const CASES: [string, string, Record<string, unknown>, string][] = [
  ['Edit', 'Edit', { file_path: `${SRC}/app.ts`, old_string: 'a', new_string: 'b' }, 'edit edit: app.ts'],
  ['Write', 'Write', { file_path: `${SRC}/notes.md`, content: 'x' }, 'edit edit: notes.md'],
  ['NotebookEdit', 'NotebookEdit', { notebook_path: `${SRC}/n.ipynb`, new_source: 'x' }, 'edit edit: n.ipynb'],
  ['Read', 'Read', { file_path: `${SRC}/README.md` }, 'read read: README.md'],
  ['a name with sk- inside a word is fine', 'Read', { file_path: `${SRC}/task-list.txt` }, 'read read: task-list.txt'],
  ['Grep never shows its pattern', 'Grep', { pattern: 'TODO' }, 'search search'],
  ['Glob never shows its pattern', 'Glob', { pattern: '**/*.ts' }, 'search search'],
  ['Glob of the work folder', 'Glob', { pattern: '~/Projects/work/*' }, 'search search'],
  ['Grep with an escape in its pattern', 'Grep', { pattern: 'a\u001b[31mb' }, 'search search'],
  ['Bash pytest', 'Bash', { command: 'pytest -q tests/' }, 'test test: pytest'],
  ['Bash bats', 'Bash', { command: 'bats tests/' }, 'test test: bats'],
  ['Bash npm test', 'Bash', { command: 'npm test' }, 'run run: npm test'],
  ['Bash pnpm run test', 'Bash', { command: 'pnpm run test' }, 'run run: pnpm test'],
  ['Bash npm run test:unit', 'Bash', { command: 'npm run test:unit' }, 'test test: npm'],
  ['Bash yarn test', 'Bash', { command: 'yarn test --watch' }, 'run run: yarn test'],
  ['Bash go test', 'Bash', { command: 'go test ./...' }, 'run run: go test'],
  ['Bash cargo test', 'Bash', { command: 'cargo test' }, 'run run: cargo test'],
  ['Bash npm run build', 'Bash', { command: 'npm run build -- --mode abc' }, 'run run: npm build'],
  ['Bash npm install', 'Bash', { command: 'npm install left-pad' }, 'run: npm install'],
  ['Bash cargo install', 'Bash', { command: 'cargo install' }, 'run: cargo install'],
  ['Bash bun dev', 'Bash', { command: 'bun dev' }, 'run run: bun dev'],
  ['Bash make lint', 'Bash', { command: 'make lint' }, 'run run: make lint'],
  ['Bash cargo check', 'Bash', { command: 'cargo check' }, 'run: cargo check'],
  ['Bash yarn format', 'Bash', { command: 'yarn format' }, 'run: yarn format'],
  ['Bash npm by its path', 'Bash', { command: `${P}/bin/npm start` }, 'run run: npm start'],
  ['Bash a word that is not on the list', 'Bash', { command: 'npm deploy' }, 'run run: npm'],
  ['Bash a secret where the word goes', 'Bash', { command: 'npm hunter2' }, 'run run: npm'],
  ['Bash a secret after run', 'Bash', { command: 'pnpm run ghp_abcdefghijklmnopqrstuvwxyz0123' }, 'run run: pnpm'],
  ['Bash a word that only begins like one', 'Bash', { command: 'make build-abc' }, 'run run: make'],
  ['Bash a word like build:secret', 'Bash', { command: 'npm run build:secret' }, 'run run: npm'],
  ['Bash the name every object has', 'Bash', { command: 'npm constructor' }, 'run run: npm'],
  ['Bash a word behind a flag', 'Bash', { command: 'npm --token abc test' }, 'run run: npm'],
  ['Bash npm run alone', 'Bash', { command: 'npm run' }, 'run run: npm'],
  ['Bash a listed word of another command', 'Bash', { command: 'docker build .' }, 'run run: docker'],
  ['Bash claude plugin test', 'Bash', { command: 'claude plugin test mods/x' }, 'test test: claude'],
  ['Bash uv run pytest', 'Bash', { command: 'uv run pytest -q' }, 'test test: uv'],
  ['Bash uv run --with pytest', 'Bash', { command: 'uv run --with pytest pytest -q' }, 'test test: uv'],
  ['Bash pytest by path', 'Bash', { command: '/usr/local/bin/pytest -x' }, 'test test: pytest'],
  ['Bash git status', 'Bash', { command: 'git status' }, 'git git: status'],
  ['Bash git alone', 'Bash', { command: 'git' }, 'git git'],
  ['Bash git -C x status', 'Bash', { command: 'git -C x status' }, 'git git'],
  ['Bash git with a flag value', 'Bash', { command: 'git -c http.extraheader=SECRETVALUE fetch origin' }, 'git git'],
  ['Bash git with a quoted word', 'Bash', { command: 'git "status"' }, 'run run: git'],
  ['Bash git with a secret-shaped word', 'Bash', { command: 'git ghp_abcdefghijklmnopqrstuvwxyz0123' }, 'git git'],
  ['Bash ls', 'Bash', { command: 'ls -la /etc' }, 'run run: ls'],
  ['Bash a command word that is a secret shape', 'Bash', { command: 'sk-abcdefghijklmnopqrstuvwxyz foo' }, 'run run'],
  ['Bash an assignment before the command', 'Bash', { command: 'TOKEN=abc curl https://example.com/x' }, 'run run'],
  ['Bash a command substitution in an assignment', 'Bash', { command: 'X=$(printf sk-abc) foo' }, 'run run'],
  ['Bash a cat in an assignment', 'Bash', { command: 'API_KEY=$(cat ~/.key) curl x' }, 'run run'],
  ['Bash an escaped space in an assignment', 'Bash', { command: 'TOKEN=abc\\ def cmd' }, 'run run'],
  ['Bash a dollar-quote assignment', 'Bash', { command: "TOKEN=$'x y' pytest" }, 'run run'],
  ['Bash a quote run into a word', 'Bash', { command: 'TOKEN="a"b cmd' }, 'run run'],
  ['Bash a quoted assignment', 'Bash', { command: `TOKEN='a b c' curl x` }, 'run run'],
  ['Bash an unterminated quote in an assignment', 'Bash', { command: 'TOKEN="abc def curl x' }, 'run run'],
  ['Bash env wrapper', 'Bash', { command: 'env TOKEN=abc curl x' }, 'run run'],
  ['Bash env by path', 'Bash', { command: '/usr/bin/env git status' }, 'run run'],
  ['Bash sudo with a flag value', 'Bash', { command: 'sudo -u bob make all' }, 'run run'],
  ['Bash sudo -r with a role', 'Bash', { command: 'sudo -r secretrole pytest' }, 'run run'],
  ['Bash sudo -t with a number', 'Bash', { command: 'sudo -t 30 git status' }, 'run run'],
  ['Bash time', 'Bash', { command: 'time pytest' }, 'run run'],
  ['Bash nohup', 'Bash', { command: 'nohup pytest &' }, 'run run'],
  ['Bash xargs', 'Bash', { command: 'xargs rm' }, 'run run'],
  ['Bash a subshell', 'Bash', { command: '$(echo hi) there' }, 'run run'],
  ['Bash an escape first', 'Bash', { command: '\u001b[31mcurl x' }, 'run run'],
  ['Bash a quoted command word', 'Bash', { command: '"curl" x' }, 'run run'],
  ['Bash empty', 'Bash', { command: '' }, 'run run'],
  ['Bash leading whitespace', 'Bash', { command: '   ls' }, 'run run: ls'],
  ['WebFetch', 'WebFetch', { url: 'https://example.com/secret?token=1', prompt: 'p' }, 'look look: web'],
  ['WebSearch', 'WebSearch', { query: 'q', mode: 'standard' }, 'look look: web'],
  ['Agent', 'Agent', { description: 'd', prompt: 'p', subagent_type: 'code-reviewer' }, 'friend: code-reviewer'],
  ['Task', 'Task', { subagent_type: 'planner' }, 'friend: planner'],
  ['Agent with a CAST name', 'Agent', { subagent_type: 'planner__rocky' }, 'friend: planner'],
  ['Agent of a type that looks sensitive', 'Agent', { subagent_type: 'my-api-key-abc' }, 'friend friend'],
  ['Agent of a type like a token', 'Agent', { subagent_type: 'ghp_a1b2c3' }, 'friend friend'],
  ['Agent without a type', 'Agent', { description: 'd', prompt: 'p' }, 'friend friend'],
  ['an MCP tool', 'mcp__neon__run_sql', { sql: 'select 1' }, 'tool tool: neon'],
  ['an MCP server with a hyphen', 'mcp__my-server__x', {}, 'tool tool: my-server'],
  ['a malformed MCP name', 'mcp__x', {}, 'work work: mcp__x'],
  ['any other tool', 'Skill', { skill: 's' }, 'work work: Skill'],
  ['Edit with a number for a path', 'Edit', { file_path: 42 }, 'edit edit'],
  ['Edit with no input', 'Edit', {}, 'edit edit'],
  ['Read with an object for a path', 'Read', { file_path: { a: 1 } }, 'read read'],
  ['Bash with a number for a command', 'Bash', { command: 7 }, 'work work: Bash'],
  ['Bash with no command', 'Bash', {}, 'work work: Bash'],
  ['a path under workUnder', 'Edit', { file_path: `${W}/acme/secret.ts` }, 'edit edit'],
  ['a plain file under workUnder', 'Edit', { file_path: `${W}/acme/app.ts` }, 'edit edit'],
  ['a path that reaches workUnder through ..', 'Read', { file_path: `${P}/../work/x/secret.ts` }, 'read read'],
  ['a relative path into workUnder', 'Read', { file_path: '../../work/x/plain.ts' }, 'read read'],
  ['a relative path in the project', 'Read', { file_path: 'src/app.ts' }, 'read read: app.ts'],
  ['a path in a work folder with other case', 'Edit', { file_path: `${HOME}/PROJECTS/WORK/x/plain.ts` }, 'edit edit'],
  ['a path ending in a slash names a directory', 'Read', { file_path: '/home/u/x/projectdir/' }, 'read read'],
  ['a relative path ending in a slash', 'Read', { file_path: 'src/projectdir/' }, 'read read'],
  ['a 300-character name ending in secret.json is judged whole', 'Read', { file_path: `${SRC}/${'a.'.repeat(145)}secret.json` }, 'read read'],
  ['a tilde path', 'Read', { file_path: '~/Projects/work/d.ts' }, 'read read'],
  ['a tilde path anywhere', 'Read', { file_path: '~/notes/d.ts' }, 'read read'],
  ['a path with a variable', 'Read', { file_path: '$HOME/x/e.ts' }, 'read read'],
  ['a path with a variable in the middle', 'Read', { file_path: `${SRC}/$X/e.ts` }, 'read read'],
  ['a dotenv file', 'Read', { file_path: `${SRC}/.env.production` }, 'read read'],
  ['an ssh key', 'Read', { file_path: `${SRC}/id_rsa` }, 'read read'],
  ['a pem file', 'Edit', { file_path: `${SRC}/server.pem` }, 'edit edit'],
  ['a credentials file', 'Read', { file_path: `${SRC}/credentials.json` }, 'read read'],
  ['a token-prefixed file', 'Read', { file_path: `${SRC}/ghp_abc123.txt` }, 'read read'],
  ['a file with secret in its name', 'Read', { file_path: `${SRC}/my-secret-notes.md` }, 'read read'],
  ['a file with password in its name', 'Read', { file_path: `${SRC}/Passwords.csv` }, 'read read'],
  ['an npmrc', 'Read', { file_path: `${SRC}/.npmrc` }, 'read read'],
  ['authorized_keys', 'Read', { file_path: `${SRC}/authorized_keys` }, 'read read'],
  ['known_hosts', 'Read', { file_path: `${SRC}/known_hosts` }, 'read read'],
  ['a token-shaped name', 'Read', { file_path: `${SRC}/abcdefghijklmnopqrstuvwxyz.txt` }, 'read read'],
  ['an sk- token name', 'Read', { file_path: `${SRC}/sk-proj-notes.txt` }, 'read read'],
  ['an AWS key id name', 'Read', { file_path: `${SRC}/AKIAIOSFODNN7.txt` }, 'read read'],
  ['a path with an escape sequence in its name', 'Edit', { file_path: `${SRC}/a\u001b[31mb.ts` }, 'edit edit: ab.ts'],
  ['a path with an OSC sequence in its name', 'Read', { file_path: `${SRC}/a\u001b]0;pwned\u0007b.ts` }, 'read read: ab.ts'],
  ['a path with a control character in its name', 'Read', { file_path: `${SRC}/a\u0001\u0002b.ts` }, 'read read: ab.ts'],
  ['a path with a C1 control in its name', 'Read', { file_path: `${SRC}/a\u009bb.ts` }, 'read read: ab.ts'],
  ['a long basename is capped', 'Read', { file_path: `${SRC}/${SPACED}.ts` }, `read read: ${'ab.cd.'.repeat(10).slice(0, 23)}…`],
  ['a subagent type with an escape', 'Agent', { description: 'd', prompt: 'p', subagent_type: 'x\u001b[1my' }, 'friend friend'],
  ['whitespace in a name collapses', 'Read', { file_path: `${SRC}/a  \t b.ts` }, 'read read: a b.ts'],
  ['a non-breaking space becomes a space', 'Read', { file_path: `${SRC}/a  b.ts` }, 'read read: a b.ts'],
  ['letters of other scripts are kept', 'Read', { file_path: `${SRC}/über-日本.ts` }, 'read read: über-日本.ts'],
  ['Bash a 40-character command word is a token shape, judged before it is cut', 'Bash', { command: 'abcdefghijklmnopqrstuvwxyz0123456789ABCD foo' }, 'run run'],
  ['Bash a 25-character mixed-case command word', 'Bash', { command: 'AbCdEfGhIjKlMnOpQrStUvWxY foo' }, 'run run'],
  ['Bash git with a token in the subcommand slot', 'Bash', { command: 'git 0123456789abcdefghijklmnopqrstuvwxyz' }, 'git git'],
  ['Bash git with an unknown word', 'Bash', { command: 'git frobnicate' }, 'git git'],
  ['Bash git rebase', 'Bash', { command: 'git rebase -i main' }, 'git git: rebase'],
  ['Bash git cherry-pick', 'Bash', { command: 'git cherry-pick abc' }, 'git: cherry-pick'],
  ['Bash git worktree', 'Bash', { command: 'git worktree list' }, 'git git: worktree'],
  ['Bash git switch', 'Bash', { command: 'git switch main' }, 'git git: switch'],
  ['Bash a script in the work folder', 'Bash', { command: `${W}/acme/run-release.sh --prod` }, 'run run'],
  ['Bash a relative script into the work folder', 'Bash', { command: '../../work/acme/run.sh' }, 'run run'],
  ['Bash a script in the work folder with other case', 'Bash', { command: `${HOME}/PROJECTS/WORK/acme/go.sh` }, 'run run'],
  ['Bash a script in the project', 'Bash', { command: './run.sh --fast' }, 'run run: run.sh'],
  ['Bash a script elsewhere in the personal tree', 'Bash', { command: `${P}/other/build.sh` }, 'run run: build.sh'],
  ['Bash a sensitive script name', 'Bash', { command: './deploy-secret.sh' }, 'run run'],
  ['Bash a tilde script', 'Bash', { command: '~/Projects/work/x.sh' }, 'run run'],
  ...[
    'server.key.bak', 'id.pem~', 'prod.env', 'service-account.json', 'serviceAccountKey.json', 'app.tfvars',
    'terraform.tfstate', 'kubeconfig', 'kubeconfig.yaml', 'kubeconfig-prod', 'kubeconfig.md', 'auth.json', 'auth.json.bak', 'vault_pass.txt', 'ansible-vault-pass', 'foo.envrc', '.envrc', 'key.p8', 'my_api_key.txt', 'prod.vault_pass', 'deploy.ppk',
    'backup.age', 'cert.keystore.old', 'API-KEY.md', '.env', 'x.env.local', 'my.jks', 'a.gpg',
  ].map((name): [string, string, Record<string, unknown>, string] => [
    `the file ${name} is masked`, 'Read', { file_path: `${SRC}/${name}` }, 'read read',
  ]),
  ...['keyboard.ts', 'monkey.ts', 'authors.json', 'environment.ts', 'ages.md', 'p8notes.md', 'envelope.ts', 'authentication.ts'].map(
    (name): [string, string, Record<string, unknown>, string] => [
      `the ordinary file ${name} is shown`, 'Read', { file_path: `${SRC}/${name}` }, `read read: ${name}`,
    ],
  ),
  ...INVISIBLE.map(([what, code]): [string, string, Record<string, unknown>, string] => [
    `${what} (U+${code.toString(16).toUpperCase()}) is dropped from a name`,
    'Read',
    { file_path: `${SRC}/q${String.fromCodePoint(code)}r.ts` },
    'read read: qr.ts',
  ]),
]

for (const [name, tool, input, expected] of CASES) {
  test(`the bubble narrates ${name}`, async ($, on) => {
    const said = await narrated($, on, tool, input)
    expect(said).toBe(expected)
    // never a directory, an argument, a secret or a control character
    expect(said).not.toMatch(/secret|abc|SECRET|token|pwned|example\.com|\/etc|Projects/i)
    expect(said).not.toMatch(/[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]/)
    expect(Array.from(said.replace(/^[a-z]+ [a-z]+: ?/, '')).length).toBeLessThanOrEqual(24)
  })
}

test('a custom work folder hides its files too', { options: { personalUnder: '~/Projects', workUnder: '~/Projects/client' } }, async ($, on) => {
  const said = await narrated($, on, 'Edit', { file_path: `${HOME}/Projects/client/app/x.ts` })
  expect(said).toBe('edit edit')
})

test('the bubble line is cleaned again when drawn, whatever was stored', async ($, on) => {
  // a stored detail with an escape (a corrupt value) is not drawn raw
  on('state.get', (_, e) => {
    const key = (e as { key?: unknown }).key
    if (key === 'mood') {
      return { value: { version: 1, value: { shape: 'mood-9', value: { mood: 'working', detail: 'run run: a\u001b[31mb', gen: 0, until: 1e12, friendStarts: [], waiting: '', rest: '', says: false, work: 'run', atEnd: false } } } } as never
    }
    if (key === 'frame') return { value: { version: 1, value: { shape: 'frame-2', value: { n: 0, now: 0 } } } } as never
    return { value: { version: 1, value: { shape: 'fallback-1', value: 'image' } } } as never
  })
  engine(on)
  await $.session.start(SESSION)

  expect(await bubbleSays($)).toBe('run run: ab')
})

// ---- outcomes: how a call ended, and permission asks ----

const GIT = (...words: string[]) => ['git', ...words].join(' ')

const ended = async (
  $: Engine,
  on: On,
  command: string,
  result: Record<string, unknown>,
) => {
  const clock = engine(on, result)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command } as never)
  await settle()
  return { said: await bubbleSays($), clock }
}

const FAILED = { result: {}, isError: true }

const FAILURES: [string, string, string, string][] = [
  ['pytest counts "N failed"', 'pytest -q', 'FAILED t.py::a\n3 failed, 2 passed in 1.2s', 'worry: 3 tests fail'],
  ['uv run pytest counts the same way', 'uv run pytest', '1 failed in 0.1s', 'worry: 1 test fails'],
  ['bats counts "not ok" lines', 'bats tests/', 'ok 1 a\nnot ok 2 b\nnot ok 3 c\nok 4 d', 'worry: 2 tests fail'],
  ['claude plugin test counts " N fail"', 'claude plugin test mods/x', ' 54 pass\n 2 fail\nRan 56 tests', 'worry: 2 tests fail'],
  ['go test counts "--- FAIL" lines', 'go test ./...', '--- FAIL: TestA (0.00s)\n--- FAIL: TestB (0.00s)\nFAIL', 'worry: 2 tests fail'],
  ['cargo test counts the failed in its result line', 'cargo test', 'test result: FAILED. 3 passed; 2 failed; 0 ignored', 'worry: 2 tests fail'],
  ['npm test counts "N failed"', 'npm test', 'Tests: 4 failed, 10 passed', 'worry: 4 tests fail'],
  ['pytest does not take "N failures" for its count', 'pytest', 'there were 2 failures noted', 'worry: tests fail'],
  ['bats counts only lines that start with "not ok"', 'bats t', 'ok 1 a # not ok here\nnot ok 2 b', 'worry: 1 test fails'],
  ['a count at the cap is shown as it is', 'pytest', '9999 failed', 'worry: 9999 fail'],
  ['a count just above the cap shows a plus', 'pytest', '10000 failed', 'worry: 9999+ fail'],
  ['a count far above the cap shows a plus', 'pytest', '123456 failed', 'worry: 9999+ fail'],
  ['no count in the output', 'pytest', 'boom', 'worry: tests fail'],
  ['a zero count is no count', 'pytest', '0 failed', 'worry: tests fail'],
  ['no text at all', 'pytest', '', 'worry: tests fail'],
]

for (const [name, command, text, line] of FAILURES) {
  test(`a failing test run: ${name}`, async ($, on) => {
    const { said } = await ended($, on, command, { ...FAILED, text })
    expect(said).toBe(line)
  })
}

test('only a number is ever taken from a failing run, never its other text', async ($, on) => {
  const { said } = await ended($, on, 'pytest', {
    ...FAILED,
    text: 'FAILED secret_test.py::test_sk-abcdef1234 AssertionError: token=ghp_zzz\n3 failed in 2s',
  })
  expect(said).toBe('worry: 3 tests fail')
  expect(said).not.toMatch(/secret|sk-|token|ghp_|Assertion|abcdef/i)
})

test('a denied test run is a failing one', async ($, on) => {
  const { said } = await ended($, on, 'pytest', { deny: 'no' })
  expect(said).toBe('worry: tests fail')
})

test('a test run that succeeds is good', async ($, on) => {
  const { said } = await ended($, on, 'pytest -q', { result: {}, text: '5 passed' })
  expect(said).toBe('good: tests pass')
})

for (const [command, text] of [
  ['cargo test nomatch', '\nrunning 0 tests\n\ntest result: ok. 0 passed; 0 failed; 0 ignored; 0 measured; 2 filtered out; finished in 0.00s\n'],
  ['cargo test', 'running 1 test\ntest b ... ignored\n\ntest result: ok. 0 passed; 0 failed; 1 ignored; 0 measured; 0 filtered out'],
  ['go test ./...', '?   \tx/a\t[no test files]\n?   \tx/b\t[no test files]'],
  ['go test ./...', 'ok  \tx/a\t0.3s [no tests to run]\n?   \tx/b\t[no test files]'],
  ['pytest -q', 'no tests ran in 0.01s'],
  ['uv run pytest', '===== \u001b[33mno tests ran\u001b[0m in 0.01s ====='],
  ['bats tests', '1..0'],
  ['npm test', 'No tests found, exiting with code 0'],
  ['pnpm test', 'No test files found, exiting with code 0'],
  ['yarn test', '\n  0 passing (1ms)\n'],
  ['npm test', '\u2139 tests 0\n\u2139 suites 0\n\u2139 pass 0\n\u2139 fail 0'],
  ['npm run test:rust', 'running 0 tests\n'],
  ['go test -cover ./...', '\tx/b\t\tcoverage: 0.0% of statements\n'],
  ['npm run test:py', 'Ran 0 tests in 0.000s\n\nOK\n'],
  // every test was skipped
  ['npm run test:py', 's\n-----\nRan 1 test in 0.000s\n\nOK (skipped=1)\n'],
  ['pytest', 'tests/test_a.py sss   [100%]\n\n===== 3 skipped in 0.01s ====='],
  ['bats tests', '1..1\nok 1 a # skip\n'],
  ['bats tests/b', '1..2\nok 1 a # skip not now\nok 2 b # skip\n'],
  ['npm test', '\ufe63 a (0.29ms) # SKIP\n\u2139 tests 1\n\u2139 suites 0\n\u2139 pass 0\n\u2139 fail 0\n\u2139 skipped 1\n'],
  ['yarn test', 'TAP version 13\n# Subtest: s\n    # Subtest: a\n    ok 1 - a # SKIP\n    1..1\nok 1 - s\n1..1\n# tests 1\n# suites 1\n# pass 0\n# fail 0\n# skipped 1\n'],
  ['pnpm test', ' Test Files  1 skipped (1)\n      Tests  3 skipped (3)\n'],
  ['npm test', 'Test Suites: 1 skipped, 0 of 1 total\nTests:       3 skipped, 3 total'],
  ['claude plugin test', ' 0 pass\n 2 skip\n 0 fail\nRan 2 tests across 1 file. [0.13s]'],
] as const) {
  test(`a test run without a test is not good: ${command} (${JSON.stringify(text).slice(0, 60)})`, async ($, on) => {
    const { said } = await ended($, on, command, { result: {}, text })
    expect(said).toMatch(/^(test test|run run|run): /)
  })
}

test('where some tests ran, others that have none take nothing from it', () => {
  for (const text of [
    'running 2 tests\n\ntest result: ok. 2 passed; 0 failed;\n\n   Doc-tests c\n\nrunning 0 tests\n\ntest result: ok. 0 passed; 0 failed;',
    '?   \tx/a\t[no test files]\nok  \tx/b\t0.3s\nok  \tx/c\t0.1s [no tests to run]',
    'ok  \tx/b\t(cached)\n?   \tx/a\t[no test files]',
    '1..0\n1..1\nok 1 a',
    'a: No tests found, exiting with code 0\nb: Tests:       \u001b[1m\u001b[32m4 passed\u001b[39m\u001b[22m, 4 total',
    '# tests 0\n# pass 0\n# tests 3\n# pass 3',
    '5 passed, 1 skipped in 0.12s', '1..3\nok 1 a\nok 2 b\nok 3 a # skip\n',
    'Tests:       1 skipped, 4 passed, 5 total',
    '\u2139 tests 2\n\u2139 pass 1\n\u2139 skipped 1',
    'TAP version 13\n# Subtest: a\nok 1 - a\nok 2 - b # SKIP\n1..2\n# tests 2\n# pass 1\n# skipped 1',
    'No tests found, exiting with code 0\n\n  5 tests passed\n', 'No tests found, exiting with code 0\n\n  1 test passed\n',
    'Ran 7 tests in 0.1s\n\nOK\nNo tests found, exiting with code 0\n',
    'Ran 7 tests in 0.1s\n\nOK (skipped=1)\nNo tests found, exiting with code 0\n',
    'ok  \tx/a\t0.3s\tcoverage: 0.0% of statements\n\tx/b\t\tcoverage: 0.0% of statements\n',
    '10 passed', '20 passing', undefined, '', 'ok',
  ]) {
    expect([text, outcomeFor('test', 'npm', false, text)?.detail]).toEqual([text, 'good: tests pass'])
  }
})

test('a merge line that another command may have printed is none', async ($, on) => {
  const { said } = await ended($, on, 'gh pr merge 12 --squash && cat notes', { result: {}, text: MERGED })
  expect(said).toBe('run run: gh')
  expect(isDone('gh pr merge 12&&cat notes', 'merge')).toBe(false)
})

test('a successful test run is shown for the happy time (4 s), then idle', async ($, on) => {
  const { clock } = await ended($, on, 'pytest -q', { result: {}, text: '5 passed' })
  await clock.advance(3000)
  expect(await bubbleSays($)).toBe('good: tests pass')
  await clock.advance(2000)
  expect(await bubbleSays($)).toBe('hmm hmm hmm') // the call is over, the turn is not
})

test('a successful commit is good', async ($, on) => {
  const { said } = await ended($, on, GIT('commit', '-m', 'x'), { result: {}, text: '[main abc] x' })
  expect(said).toBe('good: committed')
})

test('a failed commit is an ordinary failure', async ($, on) => {
  const { said } = await ended($, on, GIT('commit', '-m', 'x'), { ...FAILED, text: 'nothing to commit' })
  expect(said).toBe('worry: Bash failed')
})

test('a successful push is good', async ($, on) => {
  const { said } = await ended($, on, GIT('push', 'origin', 'main'), { result: {}, text: 'done' })
  expect(said).toBe('good: pushed')
})

test('a failed push is an ordinary failure', async ($, on) => {
  const { said } = await ended($, on, GIT('push'), { ...FAILED, text: 'rejected' })
  expect(said).toBe('worry: Bash failed')
})

const MERGED = '\u2713 Squashed and merged pull request me/it#12 (Fix a)'

for (const text of [
  undefined, '', 'ok', 'merged', '\u2713 Pull request me/it#12 will be added to the merge queue for main when ready',
  '\u2713 Pull request me/it#12 will be automatically merged via squash when all requirements are met',
  '! Pull request me/it#12 was already merged', 'x (Merged pull request me/it#12)', 'Merged pull request',
]) {
  test(`a merge that says ${JSON.stringify(text)} is not known to have happened`, async ($, on) => {
    const { said } = await ended($, on, 'gh pr merge 12 --squash', { result: {}, text })
    expect(said).toBe('run run: gh')
  })
}

test('each way to merge counts, where the output says that it was done', () => {
  for (const text of [MERGED, 'Merged pull request #12 (x)', '\u2713 Rebased and merged pull request me/it#12 (x)\n\u2713 Deleted branch x']) {
    expect(outcomeFor('merge', undefined, false, text)?.detail).toBe('good: merged')
  }
})

test('a merged pull request is amazing, and shown for 8 s', async ($, on) => {
  const { said, clock } = await ended($, on, 'gh pr merge 12 --squash', { result: {}, text: MERGED })
  expect(said).toBe('good: merged')
  await clock.advance(6000)
  expect(await bubbleSays($)).toBe('good: merged') // past the ordinary 4 s
  await clock.advance(3000)
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
})

test('only the literal words gh pr merge count', async ($, on) => {
  const { said } = await ended($, on, 'gh pr view 12', { result: {}, text: 'x' })
  expect(said).toBe('run run: gh')
})

test('any other success keeps the usual working line', async ($, on) => {
  const { said } = await ended($, on, 'ls -la', { result: {}, text: 'a b c' })
  expect(said).toBe('run run: ls')
})

test('git status success is not a celebration', async ($, on) => {
  const { said } = await ended($, on, GIT('status'), { result: {}, text: 'clean' })
  expect(said).toBe('git git: status')
})

// ---- the guard ----

test('in a work session no outcome is written', async ($, on) => {
  const w = watch(on, { ...FAILED, text: '3 failed' })
  cwdNow = `${W}/acme`
  await $.session.start({ ...SESSION, cwd: cwdNow })
  const writes = w.seen.writes
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'pytest' } as never)
  await settle()
  await w.clock.advance(83 * 10)

  expect(w.seen.writes).toBe(writes)
  expect(opened).toBe(0)
})

// ---- permission asks ----

test('the predicate: only a person\'s ask counts', () => {
  expect(isPersonAsk('ask', 'person')).toBe(true)
  expect(isPersonAsk('ask', 'host')).toBe(false)
  expect(isPersonAsk('ask', undefined)).toBe(false)
  expect(isPersonAsk('allow', 'person')).toBe(false)
  expect(isPersonAsk('deny', 'person')).toBe(false)
})

for (const answer of [
  { decision: 'allow' as const, reason: 'fine' },
  { decision: 'ask' as const, reason: 'sure?' },
  { decision: 'deny' as const, reason: 'no' },
]) {
  test(`the permission verdict ${answer.decision} goes back exactly as it came`, async ($, on) => {
    engine(on)
    on('tool.check', () => answer as never)
    await $.session.start(SESSION)

    expect(await $.tool.check({ tool: 'Bash', input: { command: 'ls' } })).toEqual(answer)
  })
}

// ---- a long output cannot slow a hook down ----

const BIG = 200000
const ADVERSARIAL: [string, string, string][] = [
  ['pytest', 'a long digit run', '1'.repeat(BIG)],
  ['pytest', 'digits then a near miss', '1'.repeat(BIG) + ' fail'],
  ['uv', 'a long digit run', '9'.repeat(BIG)],
  ['npm', 'a long digit run', '5'.repeat(BIG)],
  ['claude', 'a long newline run', '\n'.repeat(BIG) + '5 fai'],
  ['claude', 'spaces and newlines', ' \n'.repeat(BIG / 2) + 'x'],
  ['cargo', 'a marker then digits', 'test result: FAILED.' + '1'.repeat(BIG)],
  ['cargo', 'a marker then a long line', 'test result: FAILED.' + 'x'.repeat(BIG)],
  ['go', 'many packages without tests', 'ok \tx [no tests to run'.repeat(BIG / 24)],
  ['go', 'lines of them', 'ok \tx [no tests to run]\n'.repeat(BIG / 25)],
  ['bats', 'skipped ones without an end', 'ok 1 # ski'.repeat(BIG / 10)],
  ['bats', 'lines of them', 'ok 1 # skip\n'.repeat(BIG / 12)],
  ['npm', 'unittest lines', 'Ran 1 test in 0\n'.repeat(BIG / 16)],
  ['npm', 'colours that never end', '\u001b['.repeat(BIG / 2)],
  ['cargo', 'markers all along', 'test result: FAILED. 1 '.repeat(BIG / 24)],
  ['bats', 'a million-ish lines', 'not ok\n'.repeat(BIG / 7)],
  ['go', 'many failing lines', '--- FAIL\n'.repeat(BIG / 9)],
]

for (const [runner, what, text] of ADVERSARIAL) {
  test(`a ${BIG}-character ${runner} output (${what}) is read in under 100 ms`, () => {
    const t = Date.now()
    failCount(runner, text)
    outcomeFor('test', runner, false, text)
    expect(Date.now() - t).toBeLessThan(100)
  })
}

test('a summary at the end of a long output is still found', () => {
  expect(failCount('pytest', 'x\n'.repeat(60000) + '3 failed in 1s')).toBe(3)
  expect(failCount('bats', 'ok 1\n'.repeat(30000) + 'not ok 2')).toBe(1)
})

test('only the last 20,000 characters are read', () => {
  expect(failCount('pytest', '8 failed\n' + 'x'.repeat(30000))).toBeUndefined()
})

// ---- a person's question ----

const WAITING = 'need you: yes, no?' // a permission
const QUESTION = 'need you, question?'
const HOUR = 60 * 60 * 1000

// What the engine says the session is doing: the record, and the event of a change.
const says = async ($: Engine, status: 'busy' | 'waiting' | 'idle', waitingFor?: SessionState['waitingFor']) => {
  stateNow = waitingFor === undefined ? { status } : { status, waitingFor }
  await $.session.state(stateNow)
  await settle()
}

// Calls that stay open until the test ends them.
const dialogs = async ($: Engine, on: On, turn = true, state: SessionState = { status: 'idle' }) => {
  const open = new Map<string, (r: unknown) => void>()
  const clock = moodWorld(on, ((_: unknown, e: { tool_use_id: string }) =>
    new Promise(resolve => open.set(e.tool_use_id, resolve))) as never)
  // the kit checks a call with no approver; `asked` raises the person's check itself
  on('tool.check', (_, e) => ({ decision: e.approver === 'person' ? 'ask' : 'allow' }) as never)
  on('session.measure', (_, e) => ({ changed: e.changed }) as never)
  on('session.compact', () => ({ messages: [MSG] }) as never)
  stateNow = state
  await $.session.start(SESSION)
  if (turn) await $.turn.start({ text: 'go', turnId: 't1' })
  const checked = (id: string, tool = 'Bash', input: Record<string, unknown> = {}, agentId?: string) =>
    $.tool.check({ tool, input, approver: 'person', tool_use_id: id, ...(agentId ? { agentId } : {}) } as never)
  const starts = async (id: string, tool = 'Bash', agentId?: string) => {
    const input = tool === 'Bash' ? { command: id } : {}
    // one that is still open at the end of the test fails there
    void $.tool.call({ tool, ...input, tool_use_id: id, ...(agentId ? { agentId } : {}) } as never).catch(() => {})
    await settle()
  }
  return {
    clock,
    checked,
    starts,
    asked: async (id: string, tool = 'Bash') => {
      await starts(id, tool)
      await checked(id, tool)
      await says($, 'waiting', tool === 'Bash' ? 'permission prompt' : 'input needed')
    },
    ends: async (id: string, r: unknown = { result: {} }) => {
      open.get(id)?.(r)
      await settle()
    },
  }
}

for (const [waitingFor, words] of [
  ['permission prompt', WAITING],
  ['sandbox request', WAITING],
  ['worker request', WAITING],
  ['input needed', QUESTION],
  ['goal proposal', QUESTION],
  ['something new', QUESTION],
  [undefined, QUESTION],
] as [SessionState['waitingFor'], string][]) {
  test(`Rocky waits while the session waits (${waitingFor}), and no longer`, async ($, on) => {
    await dialogs($, on)
    await says($, 'waiting', waitingFor)
    expect(await bubbleSays($)).toBe(words)
    await says($, 'busy')
    expect(await bubbleSays($)).toBe('hmm hmm hmm')
  })
}

test('one question after the other: each has its own words', async ($, on) => {
  await dialogs($, on)
  await says($, 'waiting', 'permission prompt')
  await says($, 'waiting', 'input needed')
  expect(await bubbleSays($)).toBe(QUESTION)
})

test('a menu the person opened is no question', async ($, on) => {
  await dialogs($, on)
  await says($, 'waiting', 'permission prompt')
  await says($, 'waiting', 'dialog open')
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
})

test('a question has no time limit', async ($, on) => {
  seeded(on, { mood: STORED_MOOD({ waiting: 'permission' }), frame: FRAME_AT(100 * HOUR) })
  engine(on)
  expect(await bubbleSays($)).toBe(WAITING)
})

test('a check that asks a person is no question by itself: the session says when it waits', async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('ls')
  await d.checked('ls')
  await d.clock.advance(830)
  expect(await bubbleSays($)).toBe('run run: ls')
})

test('nothing covers a question', async ($, on) => {
  const d = await dialogs($, on)
  await d.asked('ls')

  await d.starts('pwd')
  expect(await bubbleSays($)).toBe(WAITING)
  await d.ends('pwd', FAILED)
  expect(await bubbleSays($)).toBe(WAITING)
  await spawn($)
  await settle()
  expect(await bubbleSays($)).toBe(WAITING)
  await finish($, 'a1', 'Status: BLOCKED')
  await settle()
  expect(await bubbleSays($)).toBe(WAITING)
  await measure($, 85)
  expect(await bubbleSays($)).toBe(WAITING)
  await compacted($)
  expect(await bubbleSays($)).toBe(WAITING)
  await setFace($, 'happy', 'fix good good')
  await settle()
  expect(await bubbleSays($)).toBe(WAITING)

  await says($, 'busy')
  expect(await bubbleSays($)).toBe('fix good good') // what came meanwhile, still in its time
})

for (const when of ['before', 'during']) {
  test(`nothing the assistant wrote ${when} a question shows beside it`, async ($, on) => {
    await dialogs($, on)
    if (when === 'during') await says($, 'waiting', 'permission prompt')
    await setFace($, 'happy', 'all safe, approve it now')
    await settle()
    if (when === 'before') {
      expect(await bubbleSays($)).toBe('all safe, approve it now')
      await says($, 'waiting', 'permission prompt')
    }
    for (const surface of surfaces) {
      const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns: 60 }, surface })
      const shown = [...(await ui.findAll({ type: 'Text' })).map(t => t.text), (await ui.find({ type: 'Image' }))?.props.alt]
      await ui.unmount()
      expect(shown.join()).toContain(WAITING)
      expect(shown.join()).not.toMatch(/safe|approve/)
    }
  })
}

test('answered after a long time, he goes on with the call', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await d.asked('ls')
  await d.clock.advance(61_000)
  await says($, 'busy')
  expect(await bubbleSays($)).toBe('run run: ls')
})

test('a session that is idle after the question has nothing to go on with', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await d.asked('ls')
  await d.clock.advance(61_000)
  await says($, 'idle')
  expect(await isCalm($)).toBe(true)
})

// ---- the question, where an event was not heard or could not be written ----

test('in a work folder the state is not written; back home it is right again', async ($, on) => {
  const d = await dialogs($, on)
  await d.asked('ls')
  cwdNow = `${W}/acme`
  await d.starts('away') // Rocky leaves
  await says($, 'busy')
  cwdNow = PERSONAL
  expect(await bubbleSays($)).toBe(WAITING) // nothing was written over there
  await $.command.run({ command: 'rocky', args: '' } as never)
  await settle()
  expect(await bubbleSays($)).not.toBe(WAITING)
})

for (const [how, back] of [
  ['/rocky', ($: Engine) => $.command.run({ command: 'rocky', args: '' } as never)],
  ['a turn', ($: Engine) => $.turn.start({ text: 'go', turnId: 't2' })],
  ['a reload', ($: Engine) => $.session.start(SESSION)],
] as [string, ($: Engine) => Promise<unknown>][]) {
  test(`a question no event told of is seen when Rocky comes back (${how})`, async ($, on) => {
    const d = await dialogs($, on)
    cwdNow = `${W}/acme`
    await d.starts('away')
    cwdNow = PERSONAL
    stateNow = { status: 'waiting', waitingFor: 'permission prompt' }
    await back($)
    await settle()
    expect(await bubbleSays($)).toBe(WAITING)
  })
}

test('an event that comes while the state is read is newer than the answer', async ($, on) => {
  await dialogs($, on)
  let answer: () => void = () => {}
  holdState = new Promise(resolve => (answer = resolve))
  stateNow = { status: 'waiting', waitingFor: 'permission prompt' }
  await $.command.run({ command: 'rocky', args: '' } as never)
  await says($, 'busy')
  answer()
  await settle()
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
})

test('a state that cannot be read stops nothing', async ($, on) => {
  holdState = Promise.reject(new Error('no state'))
  holdState.catch(() => {}) // the plugin's own read of it still fails
  await dialogs($, on)
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
})

// ---- a person's no ----

const NOT_THAT = 'okay: you said no'

type Dialogs = Awaited<ReturnType<typeof dialogs>>

for (const [id, tool] of [['ls', 'Bash'], ['pytest', 'Bash'], ['q', 'AskUserQuestion']] as const) {
  test(`a person's no to ${tool} ${id} is no failure, and the turn it ends is no cheer`, async ($, on) => {
    const d = await dialogs($, on)
    await d.asked(id, tool)
    await d.clock.advance(25_000)
    await d.ends(id, FAILED)
    await says($, 'busy')
    expect(await bubbleSays($)).toBe(NOT_THAT)
    await ends($)
    await says($, 'idle')
    expect(await bubbleSays($)).toBe(NOT_THAT)
    await d.clock.advance(4500)
    expect(await bubbleSays($)).toBe('stopped: your turn')
  })
}

test('a turn that went on after a no may cheer', async ($, on) => {
  const d = await dialogs($, on)
  await d.asked('ls')
  await d.ends('ls', FAILED)
  await says($, 'busy')
  await d.starts('pwd')
  await d.ends('pwd')
  await ends($)
  expect(await bubbleSays($)).toBe('done done done')
})

for (const [what, play] of [
  ['that was approved and then failed', async ($: Engine, d: Dialogs) => {
    await d.asked('ls')
    await says($, 'busy')
    await d.ends('ls', FAILED)
  }],
  ['nobody was asked about, while another waits', async ($: Engine, d: Dialogs) => {
    await d.starts('ls')
    await d.asked('other')
    await d.ends('ls', FAILED)
    await says($, 'busy')
  }],
  ['that was asked about before the last prompt', async ($: Engine, d: Dialogs) => {
    await d.checked('ls')
    await $.turn.start({ text: 'more', turnId: 't2' })
    await d.starts('ls')
    await says($, 'waiting', 'permission prompt')
    await d.ends('ls', FAILED)
    await says($, 'busy')
  }],
  ['that was asked about before the last turn ended', async ($: Engine, d: Dialogs) => {
    await d.checked('ls')
    await ends($)
    await d.starts('ls')
    await says($, 'waiting', 'permission prompt')
    await d.ends('ls', FAILED)
    await says($, 'busy')
  }],
  ['whose id only a check of Rocky\'s own tool had', async ($: Engine, d: Dialogs) => {
    await d.checked('ls', TOOL)
    await d.starts('ls')
    await says($, 'waiting', 'permission prompt')
    await d.ends('ls', FAILED)
    await says($, 'busy')
  }],
] as [string, ($: Engine, d: Dialogs) => Promise<void>][]) {
  test(`a call ${what} is a failure`, async ($, on) => {
    await play($, await dialogs($, on))
    expect(await bubbleSays($)).toBe('worry: Bash failed')
  })
}

// A no is the last word of the turn, whatever else was running.
for (const [what, play] of [
  ['a call that ran beside it succeeds', async (_: Engine, d: Dialogs) => d.ends('beside')],
  ['a call that ran beside it fails', async (_: Engine, d: Dialogs) => d.ends('beside', FAILED)],
  ['a finished agent reports', async ($: Engine) => {
    await finish($, 'a1', 'Status: DONE')
    await friendsDone()
  }],
  ['an agent that still runs makes a call', async (_: Engine, d: Dialogs) => {
    await d.starts('pwd', 'Bash', 'a1')
    await d.ends('pwd')
  }],
  ['an agent starts a turn', async ($: Engine) => {
    await $.turn.start({ text: 'sub', turnId: 'sub', agentId: 'a1' } as never)
  }],
] as [string, ($: Engine, d: Dialogs) => Promise<void>][]) {
  test(`after a no, ${what}: the line stays and nothing cheers`, async ($, on) => {
    const d = await dialogs($, on)
    await spawn($)
    await d.starts('beside')
    await d.asked('ls')
    await d.ends('ls', FAILED)
    await says($, 'busy')
    await play($, d)
    expect(await bubbleSays($)).toBe(NOT_THAT)
    await ends($)
    expect(await bubbleSays($)).toBe(NOT_THAT)
    await says($, 'idle')
    await d.clock.advance(4500)
    expect(await bubbleSays($)).toBe('stopped: your turn') // idle for 4 s: no agent runs
    await d.ends('beside')
  })
}

test('a no to an agent\'s call takes no cheer from the turn', async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('ls', 'Bash', 'a1')
  await d.checked('ls')
  await says($, 'waiting', 'permission prompt')
  await d.ends('ls', FAILED)
  await says($, 'busy')
  expect(await bubbleSays($)).toBe(NOT_THAT)
  await ends($)
  expect(await bubbleSays($)).toBe('done done done')
})

test('a no is over with the turn: agents that go on are seen again', async ($, on) => {
  const d = await dialogs($, on)
  await d.asked('ls')
  await d.ends('ls', FAILED)
  await says($, 'busy')
  await ends($)
  await d.clock.advance(4500)
  await d.starts('pwd', 'Bash', 'a1')
  expect(await bubbleSays($)).toBe('run run: pwd')
  await d.ends('pwd')
})

test('a prompt after a no starts afresh', async ($, on) => {
  const d = await dialogs($, on)
  await d.asked('ls')
  await d.ends('ls', FAILED)
  await says($, 'busy')
  await $.turn.start({ text: 'more', turnId: 't2' })
  await ends($, 'answer', 't2')
  expect(await bubbleSays($)).toBe('done done done')
})

test('a turn that broke after a no is trouble', async ($, on) => {
  const d = await dialogs($, on)
  await d.asked('ls')
  await d.ends('ls', FAILED)
  await says($, 'busy')
  await ends($, 'error')
  expect(await bubbleSays($)).toBe('worry: turn failed')
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('failed: your turn')
})

test('a face the assistant set after a no runs out into stopped', async ($, on) => {
  const d = await dialogs($, on)
  await d.asked('ls')
  await d.ends('ls', FAILED)
  await says($, 'busy')
  await setFace($, 'happy', 'fix good good')
  await settle()
  await ends($)
  expect(await bubbleSays($)).toBe('fix good good')
  await d.clock.advance(7000)
  expect(await bubbleSays($)).toBe('stopped stopped')
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('stopped: your turn')
})

test('an agent\'s turn does not forget what the person was asked', async ($, on) => {
  const d = await dialogs($, on)
  await d.asked('ls')
  await $.turn.start({ text: 'sub', turnId: 'sub', agentId: 'a1' } as never)
  await d.ends('ls', FAILED)
  await says($, 'busy')
  expect(await bubbleSays($)).toBe(NOT_THAT)
})

// ---- what an answer starts again, and what it does not ----

for (const [what, before, then] of [
  ['a face the assistant set', ($: Engine) => setFace($, 'thinking', 'hmm odd odd'), 'hmm hmm hmm'],
  ['a failure', async ($: Engine, d: Dialogs) => {
    await d.starts('pwd')
    await d.ends('pwd', FAILED)
  }, 'hmm hmm hmm'],
  ['an outcome', async ($: Engine, d: Dialogs) => {
    await d.starts('pytest')
    await d.ends('pytest')
  }, 'hmm hmm hmm'],
] as [string, ($: Engine, d: Dialogs) => Promise<unknown>, string][]) {
  test(`${what} whose time passed under a question does not come back`, async ($, on) => {
    const d = await dialogs($, on)
    await before($, d)
    await settle()
    await says($, 'waiting', 'permission prompt')
    await d.clock.advance(61_000)
    await says($, 'busy')
    expect(await bubbleSays($)).toBe(then)
    expect(await isCalm($)).toBe(true)
  })
}

test('a face the assistant set that has run out takes no cheer from the turn', async ($, on) => {
  const d = await dialogs($, on)
  await setFace($, 'happy', 'fix good good')
  await d.clock.advance(7000)
  await ends($)
  expect(await bubbleSays($)).toBe('done done done')
})

// ---- a write of the question that was refused ----

for (const waits of [true, false]) {
  test(`a question whose ${waits ? 'start' : 'end'} could not be written is right at the next stamp`, async ($, on) => {
    const d = await dialogs($, on)
    if (!waits) await says($, 'waiting', 'permission prompt')
    cwdBroken = true
    await says($, waits ? 'waiting' : 'busy', waits ? 'permission prompt' : undefined)
    cwdBroken = false
    expect(await bubbleSays($)).toBe(waits ? 'hmm hmm hmm' : WAITING)
    await d.clock.advance(830)
    await settle()
    expect(await bubbleSays($)).toBe(waits ? WAITING : 'hmm hmm hmm')
  })
}

// ---- the words while the turn runs ----

test('a long command keeps its words, on a calm body, until the turn ends', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('make')
  await d.clock.advance(19_000)
  expect(await isCalm($)).toBe(false)
  await d.clock.advance(181_000)
  expect(await bubbleSays($)).toBe('run: make 3m')
  expect(await isCalm($)).toBe(true)
  await ends($)
  await d.clock.advance(4500)
  expect(await bubbleSays($)).toBe('done done done')
  await d.ends('make')
})

test('a long command that began under a worry has its words after it', async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('pwd')
  await d.ends('pwd', FAILED)
  await d.starts('make')
  expect(await bubbleSays($)).toBe('worry: Bash failed')
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('run: make 20s')
  await d.ends('make')
})

test('a face the assistant set runs out into the words of the call beneath', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('make')
  await setFace($, 'thinking', 'hmm odd odd')
  await d.clock.advance(61_000)
  expect(await bubbleSays($)).toBe('run: make 60s')
  await d.ends('make')
})

test('a call that failed leaves no words behind it', async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('pwd')
  await d.ends('pwd', FAILED)
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
})

test('a no keeps its words while the turn thinks on', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await d.asked('ls')
  await d.ends('ls', FAILED)
  await says($, 'busy')
  await d.clock.advance(121_000)
  expect(await bubbleSays($)).toBe(NOT_THAT)
})

test('the next turn does not begin with the words of the last', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('ls')
  await d.ends('ls')
  await ends($)
  await $.turn.start({ text: 'more', turnId: 't2' })
  await d.clock.advance(121_000)
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
})

for (const status of ['busy', 'idle'] as const) {
  test(`a session that starts over a turn of the last load, while it is ${status}`, async ($, on) => {
    seeded(on, { mood: STORED_MOOD({ rest: 'turn' }) })
    engine(on)
    stateNow = { status }
    await $.session.start(SESSION)
    await settle()
    expect(await bubbleSays($)).toBe(status === 'busy' ? 'hmm hmm hmm' : '...')
  })
}

test('a first prompt that overtakes the read of the state still counts as a turn', { timeoutMs: 20_000 }, async ($, on) => {
  let answer: () => void = () => {}
  holdState = new Promise(resolve => (answer = resolve))
  const clock = engine(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  answer()
  await settle()
  await clock.advance(121_000)
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
})

test('a call that failed takes only its own words: one beside it still has its', async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('ls')
  await d.starts('make')
  await d.ends('ls', FAILED)
  expect(await bubbleSays($)).toBe('worry: Bash failed')
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('run: make 20s')
  await d.ends('make')
})

for (const [what, id, agentId, after] of [
  ['a no to an agent', 'rm', 'a1', NOT_THAT],
  ['a worry', 'ls', undefined, 'worry: Bash failed'],
] as const) {
  test(`a call that ends well after ${what} has the last word`, async ($, on) => {
    const d = await dialogs($, on)
    await d.starts('make')
    await d.starts(id, 'Bash', agentId)
    if (agentId) {
      await d.checked(id)
      await says($, 'waiting', 'permission prompt')
    }
    await d.ends(id, FAILED)
    await says($, 'busy')
    expect(await bubbleSays($)).toBe(after)
    await d.ends('make')
    expect(await bubbleSays($)).toBe('run run: make')
    await d.clock.advance(21_000)
    expect(await bubbleSays($)).toBe('run run: make')
  })
}

test('a call that ends well takes no words from one that still runs', async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('ls')
  await d.starts('pwd')
  await d.starts('make')
  await d.ends('pwd', FAILED)
  await d.ends('ls')
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('run: make 20s')
  await d.ends('make')
})

test('a call approved after a no beside it stays unseen until the turn ends', async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('ls')
  await d.starts('pwd')
  await d.checked('ls')
  await d.checked('pwd')
  await says($, 'waiting', 'permission prompt')
  await d.ends('ls', FAILED)
  await says($, 'busy')
  expect(await bubbleSays($)).toBe(NOT_THAT)
  await d.ends('pwd')
  expect(await bubbleSays($)).toBe(NOT_THAT)
})

// ---- a turn whose end could not be written ----

// The session is idle; what it is doing is read, but answered only later.
const idleUnanswered = async ($: Engine) => {
  let answer: () => void = () => {}
  holdState = new Promise(resolve => (answer = resolve))
  await says($, 'idle')
  holdState = undefined // for this one read
  return answer
}

// The turn ends, but the guard's read before the last write fails.
const endsUnwritten = async ($: Engine) => {
  holdCwdNth = 3 // turn.complete asks at its start, at the boundary, and before that write
  const done = ends($)
  await settle()
  cwdBroken = true
  releaseCwd()
  await done
  cwdBroken = false
}

test('a turn that ended while he was in a work folder leaves no words', async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('make')
  await d.ends('make')
  cwdNow = `${W}/acme`
  await ends($)
  await says($, 'idle')
  cwdNow = PERSONAL
  await $.command.run({ command: 'rocky', args: '' } as never)
  await settle()
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('...')
})

test('a turn whose end was not written leaves no words once the session is idle', async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('make')
  await d.ends('make')
  await endsUnwritten($)
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('run run: make') // nobody has said that it is over
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('...')
})

test('nor when the session was idle before the turn was heard to end', async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('make')
  await d.ends('make')
  const answer = await idleUnanswered($)
  await endsUnwritten($) // the boundary passes while the state is read
  answer()
  await settle()
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('...')
})

for (const [reason, words] of [['answer', 'done done done'], ['aborted', 'stopped: your turn']] as const) {
  for (const order of ['before', 'while', 'after'] as const) {
    test(`an idle session told of ${order} the turn's end (${reason}) leaves ${words}`, async ($, on) => {
      const d = await dialogs($, on)
      await d.starts('make')
      await d.ends('make')
      if (order === 'before') await says($, 'idle')
      const answer = order === 'while' ? await idleUnanswered($) : () => {}
      await ends($, reason)
      if (order === 'after') await says($, 'idle')
      answer()
      await settle()
      await d.clock.advance(4500)
      expect(await bubbleSays($)).toBe(words)
      await d.clock.advance(21_000)
      expect(await bubbleSays($)).toBe(words)
    })
  }
}

for (const [what, overtakes] of [
  ['a prompt', ($: Engine) => $.turn.start({ text: 'more', turnId: 't2' })],
  ['a newer event', ($: Engine) => says($, 'busy')],
] as [string, ($: Engine) => Promise<unknown>][]) {
  test(`${what} that overtakes an idle answer keeps the turn's words`, { timeoutMs: 20_000 }, async ($, on) => {
    const d = await dialogs($, on)
    const answer = await idleUnanswered($)
    await overtakes($)
    answer()
    await settle()
    await d.clock.advance(121_000)
    expect(await bubbleSays($)).toBe('hmm hmm hmm')
  })
}

// ---- what he needs a yes for ----

// A call that asks the person, as the permission check sees it.
const needs = async ($: Engine, d: Dialogs, id: string, tool = 'Bash', input: Record<string, unknown> = { command: id }) => {
  await d.starts(id, tool)
  await d.checked(id, tool, input)
  await says($, 'waiting', 'permission prompt')
}

const NEEDS: [string, string, Record<string, unknown>, string][] = [
  ['a command', 'Bash', { command: 'rm -rf build' }, 'need you: run rm?'],
  ['git, without its subcommand', 'Bash', { command: 'git push origin main' }, 'need you: run git?'],
  ['npm, without its word', 'Bash', { command: 'npm test' }, 'need you: run npm?'],
  ['an edit', 'Edit', { file_path: `${P}/eridian/src/secret.ts` }, 'need you: edit?'],
  ['a new file', 'Write', { file_path: '/etc/passwd' }, 'need you: edit?'],
  ['a notebook', 'NotebookEdit', { notebook_path: 'x.ipynb' }, 'need you: edit?'],
  ['a file to read', 'Read', { file_path: `${W}/acme/.env` }, 'need you: read?'],
  ['a name of 5 letters', 'Bash', { command: 'cargo test' }, 'need you: cargo?'],
  ['a name of 6 letters', 'Bash', { command: 'docker run --env KEY=abc x' }, 'need you: docker?'],
  ['a name of 7 letters', 'Bash', { command: 'sqlite3 x.db' }, 'need you: sqlite3?'],
  // anything else has the old line
  ['a name that is too long', 'Bash', { command: 'terraform apply' }, WAITING],
  ['a longer name after a secret', 'Bash', { command: 'TOKEN=abc docker ps' }, WAITING],
  ['a longer name with another command', 'Bash', { command: 'docker ps; rm x' }, WAITING],
  ['a longer name given by path', 'Bash', { command: '/opt/bin/docker ps' }, WAITING],
  ['a longer name that is sensitive', 'Bash', { command: 'mytoken x' }, WAITING],
  ['a command with a secret before it', 'Bash', { command: 'TOKEN=abc rm x' }, WAITING],
  ['a name that is a secret', 'Bash', { command: 'sk-1' }, WAITING],
  ['a path as the command', 'Bash', { command: '/bin/rm x' }, WAITING],
  ['a script in the project', 'Bash', { command: './ls' }, WAITING],
  ['a wrapper', 'Bash', { command: 'sudo rm x' }, WAITING],
  ['a second command after it', 'Bash', { command: 'ls && rm -rf x' }, WAITING],
  ['a second command on the next line', 'Bash', { command: 'ls\nrm -rf x' }, WAITING],
  ['a pipe', 'Bash', { command: 'cat x | sh' }, WAITING],
  ['a command inside it', 'Bash', { command: 'ls $(rm x)' }, WAITING],
  ['a command inside backticks', 'Bash', { command: 'ls `rm x`' }, WAITING],
  ['output into a file', 'Bash', { command: 'echo x > y' }, WAITING],
  ...([
    ['a no-break space', '\u00a0'], ['a line separator', '\u2028'], ['an em space', '\u2003'], ['an ideographic space', '\u3000'],
    ['a byte order mark', '\ufeff'], ['a vertical tab', '\v'], ['a form feed', '\f'], ['a backspace', '\b'], ['a delete', '\u007f'],
  ] as const).flatMap(([what, ch]): [string, string, Record<string, unknown>, string][] => [
    [`${what} in the name of a script`, 'Bash', { command: `ls${ch}/x` }, WAITING],
    [`${what} before the command`, 'Bash', { command: `${ch}ls x` }, WAITING],
    [`${what} after the command`, 'Bash', { command: `ls${ch}` }, WAITING],
  ]),
  ['a line before it', 'Bash', { command: '\nls' }, WAITING],
  ['a letter of another script in an argument', 'Bash', { command: 'ls \u0455' }, WAITING],
  ['spaces and tabs around it', 'Bash', { command: ' \tls\tx ' }, 'need you: run ls?'],
  ...[
    'eval "rm x"', 'builtin eval x', 'command rm x', 'exec rm x', 'source x', '. x', 'timeout 5 rm x', 'noglob rm x', 'repeat 1 rm x',
    'setsid rm x', 'nohup rm x', 'time rm x', 'env rm x', 'xargs rm', 'npx x', 'bunx x', 'uvx x', 'ssh h rm x', 'sh -c "rm x"',
    'bash -c "rm x"', 'zsh -c x', 'python -c x', 'python3 x.py', 'python3.12 x', 'node -e x', 'ruby x', 'perl -e x', 'osascript -e x',
    'find . -delete', 'EVAL x', 'watch rm x', 'arch rm x', 'script x rm x', 'flock x rm x', 'busybox rm x', 'xcrun x', 'gtimeout 5 rm x', 'tmux new rm',
    'uv run x', 'bun x', 'perl5.34 -e x', 'node20 -e x', 'prettier .', 'RM x', 'safe-yes', 'read x', 'edit x', 'constructor', 'rm.sh', 'rm-all',
  ].map((command): [string, string, Record<string, unknown>, string] => [`a word that is not on his list: ${command}`, 'Bash', { command }, WAITING]),
  ['a command outside the sandbox', 'Bash', { command: 'ls x', dangerouslyDisableSandbox: true }, WAITING],
  ['no command', 'Bash', {}, WAITING],
  ['a command that is no text', 'Bash', { command: 7 }, WAITING],
  ['the web', 'WebFetch', { url: 'https://example.com/?token=abc' }, WAITING],
  ['another tool', 'mcp__neon__run_sql', { sql: 'drop table x' }, WAITING],
]
for (const [what, tool, input, line] of NEEDS) {
  test(`what he needs a yes for: ${what}`, async ($, on) => {
    const d = await dialogs($, on)
    await needs($, d, 'x', tool, input)
    expect(line.length).toBeLessThanOrEqual(19)
    expect(await bubbleSays($, 23)).toBe(line)
    await d.ends('x')
  })
}

test('two calls that ask at once: he does not say which', async ($, on) => {
  const d = await dialogs($, on)
  await needs($, d, 'rm a')
  await needs($, d, 'mv b')
  expect(await bubbleSays($)).toBe(WAITING)
  await d.ends('rm a')
  await d.ends('mv b')
})

test('a call that was allowed is not named by a later question', async ($, on) => {
  const d = await dialogs($, on)
  await needs($, d, 'rm a')
  await says($, 'busy')
  await says($, 'waiting', 'permission prompt') // of nobody he knows
  expect(await bubbleSays($)).toBe(WAITING)
  await says($, 'busy')
  await needs($, d, 'mv b')
  expect(await bubbleSays($)).toBe('need you: run mv?')
  await d.ends('rm a')
  await d.ends('mv b')
})

// A call that asks, in the main loop or an agent's.
const asks = async (d: Dialogs, command: string, agentId?: string) => {
  await d.starts(command, 'Bash', agentId)
  await d.checked(command, 'Bash', { command }, agentId)
}

for (const [what, boundary] of [
  ['the end of the main turn', ($: Engine) => ends($)],
  ['a new main turn', ($: Engine) => $.turn.start({ text: 'more', turnId: 't2' })],
] as [string, ($: Engine) => Promise<unknown>][]) {
  test(`an agent's question stays one of two after ${what}`, async ($, on) => {
    const d = await dialogs($, on)
    await asks(d, 'rm a', 'a1')
    await says($, 'waiting', 'permission prompt')
    expect(await bubbleSays($)).toBe(WAITING) // an agent's call has no name
    await boundary($)
    await asks(d, 'ls b')
    await says($, 'waiting', 'permission prompt')
    expect(await bubbleSays($)).toBe(WAITING)
    await d.ends('rm a')
    await d.ends('ls b')
  })
}

test('no call is named while an agent has one that runs', async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('make', 'Bash', 'a1') // asks nobody, as far as he knows
  await asks(d, 'ls')
  await says($, 'waiting', 'permission prompt')
  expect(await bubbleSays($)).toBe(WAITING)
  await d.ends('make')
  expect(await bubbleSays($)).toBe('need you: run ls?')
  await d.ends('ls')
})

test('an agent that has ended has no call left', async ($, on) => {
  const d = await dialogs($, on)
  await asks(d, 'rm a', 'a1')
  await asks(d, 'mv b', 'a2')
  await finish($, 'a1', '', 'aborted')
  await asks(d, 'ls')
  await says($, 'waiting', 'permission prompt')
  expect(await bubbleSays($)).toBe(WAITING) // the other one still has
  await finish($, 'a2', '', 'aborted')
  expect(await bubbleSays($)).toBe('need you: run ls?')
  for (const id of ['rm a', 'mv b', 'ls']) await d.ends(id)
})

test('a check of a call he does not know, or of his own tool, makes the question unclear', async ($, on) => {
  const d = await dialogs($, on)
  await d.checked('make', 'Bash', { command: 'make' })
  await says($, 'waiting', 'permission prompt')
  expect(await bubbleSays($)).toBe(WAITING)
  await says($, 'busy')
  await d.checked('own', TOOL, { mood: 'happy', line: '' })
  await asks(d, 'ls')
  await says($, 'waiting', 'permission prompt')
  expect(await bubbleSays($)).toBe(WAITING)
  await d.ends('ls')
})

test('a call that asks while another question is open is not what that one is about', async ($, on) => {
  const d = await dialogs($, on)
  await says($, 'waiting', 'permission prompt')
  await asks(d, 'ls')
  await d.clock.advance(830)
  expect(await bubbleSays($)).toBe(WAITING)
  await d.ends('ls')
})

test('after a reload under an open question he names nothing until it is answered', async ($, on) => {
  const d = await dialogs($, on, true, { status: 'waiting', waitingFor: 'permission prompt' })
  await asks(d, 'ls')
  await says($, 'waiting', 'permission prompt')
  expect(await bubbleSays($)).toBe(WAITING)
  await d.ends('ls')
  await says($, 'busy')
  await asks(d, 'rm x')
  await says($, 'waiting', 'permission prompt')
  expect(await bubbleSays($)).toBe('need you: run rm?')
  await d.ends('rm x')
})

for (const waitingFor of ['sandbox request', 'worker request', 'input needed'] as const) {
  test(`a question of another kind (${waitingFor}) names no call`, async ($, on) => {
    const d = await dialogs($, on)
    await d.starts('rm a')
    await d.checked('rm a', 'Bash', { command: 'rm a' })
    await says($, 'waiting', waitingFor)
    expect(await bubbleSays($)).toBe(waitingFor === 'input needed' ? QUESTION : WAITING)
    await d.ends('rm a')
  })
}

// The colours of the bubble's three rows.
const colours = async ($: Engine, surface: string) => {
  const ui = await $.ui.mount({ ...PANE, surface } as never)
  const rows = await ui.findAll({ type: 'Text' })
  await ui.unmount()
  const at = rows.findIndex(row => /\.-+\./.test(String(row.text)))
  return rows.slice(at, at + 3).map(row => row.props.color)
}

for (const surface of surfaces) {
  test(`a question has the colour of a permission prompt, work and its trouble have not (${surface})`, async ($, on) => {
    const d = await dialogs($, on)
    const none = [undefined, undefined, undefined]
    const lit = ['permission', 'permission', 'permission']
    expect(await colours($, surface)).toEqual(none)
    await says($, 'waiting', 'permission prompt')
    expect(await colours($, surface)).toEqual(lit)
    await says($, 'waiting', 'input needed')
    expect(await colours($, surface)).toEqual(lit)
    await says($, 'busy')
    await d.starts('ls')
    expect(await colours($, surface)).toEqual(none)
    await d.ends('ls', FAILED)
    expect(await bubbleSays($)).toBe('worry: Bash failed')
    expect(await colours($, surface)).toEqual(none)
  })

  for (const [reason, claim, plain] of [
    ['aborted', 'stopped: your turn', 'stopped stopped'],
    ['error', 'failed: your turn', 'worry: turn failed'],
  ] as const) {
    test(`"${claim}" has that colour too, and is not dim; "${plain}" has not (${surface})`, { timeoutMs: 20_000 }, async ($, on) => {
      const d = await dialogs($, on)
      const none = [undefined, undefined, undefined]
      const lit = ['permission', 'permission', 'permission']
      await says($, 'busy')
      await ends($, reason)
      for (const ms of [0, 21_000]) {
        await d.clock.advance(ms)
        await says($, 'busy')
        expect(await bubbleSays($)).toBe(plain)
        expect(await colours($, surface)).toEqual(none)
        await says($, 'idle')
        expect(await bubbleSays($)).toBe(claim)
        expect(await colours($, surface)).toEqual(lit)
        expect(await isCalm($)).toBe(false)
      }
      await $.turn.start({ text: 'more', turnId: 't2' })
      expect(await colours($, surface)).toEqual(none)
      await ends($, 'answer', 't2')
      expect(await bubbleSays($)).toBe('done done done')
      expect(await colours($, surface)).toEqual(none)
    })
  }

  test(`ready has no colour (${surface})`, async ($, on) => {
    await dialogs($, on, false)
    expect(await bubbleSays($)).toBe('ready: ask me')
    expect(await colours($, surface)).toEqual([undefined, undefined, undefined])
  })
}

// ---- how long a command has been running ----

const TIMES: [string, [number, string][]][] = [
  ['npm test', [
    [9000, 'run run: npm test'], [10_500, 'run: npm test 10s'], [19_000, 'run: npm test 10s'], [30_500, 'run: npm test 30s'],
    [119_000, 'run: npm test 110s'], [120_500, 'run: npm test 2m'], [179_000, 'run: npm test 2m'], [240_500, 'run: npm test 4m'],
  ]],
  ['make', [[10_500, 'run: make 10s'], [240_500, 'run: make 4m']]],
  // no room: the word goes first, then the time
  ['npm install', [[9000, 'run: npm install'], [10_500, 'run: npm 10s'], [120_500, 'run: npm install 2m']]],
  ['cargo test', [[30_500, 'run: cargo test 30s'], [100_500, 'run: cargo 100s']]],
  ['terraform-apply', [[30_500, 'run run: terrafor..']]],
  ['pytest -q', [[10_500, 'test: pytest 10s'], [119_000, 'test: pytest 110s']]],
  ['git push', [[10_500, 'git: push 10s']]],
  ['git cherry-pick x', [[10_500, 'git 10s'], [120_500, 'git: cherry-pick 2m']]],
  ['git', [[10_500, 'git 10s']]],
  ['TOKEN=abc x', [[10_500, 'run 10s'], [120_500, 'run 2m']]],
]
for (const [command, steps] of TIMES) {
  test(`the time of ${command}`, { timeoutMs: 60_000 }, async ($, on) => {
    const d = await dialogs($, on)
    await d.starts(command)
    let at = 0
    for (const [ms, line] of steps) {
      await d.clock.advance(ms - at)
      at = ms
      expect(line.length).toBeLessThanOrEqual(19)
      expect(await bubbleSays($, 23)).toBe(line)
    }
    await d.ends(command)
  })
}

test('the time ends with the call, and counts anew for the next', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('make')
  await d.clock.advance(12_000)
  expect(await bubbleSays($)).toBe('run: make 10s')
  await d.ends('make')
  await d.clock.advance(15_000)
  expect(await bubbleSays($)).toBe('run run: make')
  await d.starts('make')
  await d.clock.advance(5000)
  expect(await bubbleSays($)).toBe('run run: make')
  await d.clock.advance(6000)
  expect(await bubbleSays($)).toBe('run: make 10s')
  await d.ends('make')
})

test('of two commands that run, the time is that of the one the line names', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('make')
  await d.clock.advance(20_000)
  await d.starts('ls')
  await d.clock.advance(11_000)
  expect(await bubbleSays($)).toBe('run: ls 10s')
  await d.ends('make')
  expect(await bubbleSays($)).toBe('run: ls 10s')
  await d.ends('ls')
})

for (const [what, id, tool, result, first] of [
  ['command', 'ls', 'Bash', undefined, 'run: make 20s'],
  ['read', 'x', 'Read', undefined, 'run: make 20s'],
  ['command that failed', 'ls', 'Bash', FAILED, 'worry: Bash failed'],
  ['test run', 'pytest', 'Bash', undefined, 'good: tests pass'],
] as const) {
  test(`after a short ${what} he is back at the command that still runs`, { timeoutMs: 20_000 }, async ($, on) => {
    const d = await dialogs($, on)
    await d.starts('make')
    await d.clock.advance(19_000)
    await d.starts(id, tool)
    await d.clock.advance(2000)
    expect(await bubbleSays($)).not.toMatch(/make/)
    await d.ends(id, result)
    expect(await bubbleSays($)).toBe(first)
    await d.clock.advance(21_000)
    expect(await bubbleSays($)).toBe('run: make 40s')
    await d.ends('make')
    await d.clock.advance(1000)
    expect(await bubbleSays($)).toBe('run run: make')
  })
}

for (const how of ['fails', 'never settles'] as const) {
  test(`the command of an agent that was stopped does not come back (its call ${how})`, { timeoutMs: 20_000 }, async ($, on) => {
    const d = await dialogs($, on)
    await d.starts('npm test', 'Bash', 'a1')
    await d.clock.advance(12_000)
    expect(await bubbleSays($)).toBe('run: npm test 10s')
    if (how === 'fails') await d.ends('npm test', Promise.reject(new Error('aborted')))
    else await finish($, 'a1', '', 'aborted')
    await d.clock.advance(1000)
    expect(await bubbleSays($)).toBe('run run: npm test') // it runs no more
    await d.starts('ls')
    await d.ends('ls')
    expect(await bubbleSays($)).toBe('run run: ls')
  })
}

test('an agent\'s command that runs on over a main turn keeps its time', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('make', 'Bash', 'a1')
  await d.clock.advance(5000)
  await ends($)
  await $.turn.start({ text: 'more', turnId: 't2' })
  await d.starts('ls')
  await d.clock.advance(6000)
  await d.ends('ls')
  expect(await bubbleSays($)).toBe('run: make 10s')
  await d.ends('make')
})

test('of two that asked nobody can tell when either began: no time', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await asks(d, 'make')
  await says($, 'waiting', 'permission prompt')
  await d.clock.advance(30_000)
  await asks(d, 'docker')
  await d.clock.advance(30_000) // yes to one, then to the other, and no word in between
  await says($, 'busy')
  await d.clock.advance(12_000)
  expect(await bubbleSays($)).toBe('run run: docker')
  await d.ends('docker')
  expect(await bubbleSays($)).toBe('run run: make')
  await d.ends('make')
})

test('one that ran while another asked has no time any more, whatever is answered', { timeoutMs: 30_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await asks(d, 'make') // allowed with no question
  await d.clock.advance(20_500)
  expect(await bubbleSays($)).toBe('run: make 20s')
  await asks(d, 'docker', 'a1')
  await says($, 'waiting', 'permission prompt')
  await d.ends('docker', FAILED)
  await says($, 'busy')
  await d.starts('x', 'Read')
  await d.ends('x') // back to the command that runs
  await d.clock.advance(32_000)
  expect(await bubbleSays($)).toBe('run run: make')
  await says($, 'waiting', 'permission prompt')
  await says($, 'busy')
  await d.clock.advance(12_000)
  expect(await bubbleSays($)).toBe('run run: make')
  await d.ends('make')
})

test('nor if neither of the two brought up a question', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await asks(d, 'make')
  await asks(d, 'ls')
  await d.ends('ls')
  await d.clock.advance(12_000)
  expect(await bubbleSays($)).toBe('run run: make')
  await d.ends('make')
})

test('nor of one whose question came after a no without a word', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await asks(d, 'rm a', 'a1')
  await says($, 'waiting', 'permission prompt')
  await asks(d, 'make', 'a2')
  await d.ends('rm a', FAILED)
  await d.clock.advance(30_000)
  await says($, 'busy')
  await d.clock.advance(1000)
  expect(await bubbleSays($)).toMatch(/^(run run: make|worry: Bash failed|okay: you said no)$/)
  await d.clock.advance(20_000)
  expect(await bubbleSays($)).not.toMatch(/\d+[sm]$/)
  await d.ends('make')
})

test('a question of the sandbox does not touch the time', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await asks(d, 'make') // allowed with no question
  await d.clock.advance(20_500)
  expect(await bubbleSays($)).toBe('run: make 20s')
  await says($, 'waiting', 'sandbox request')
  await says($, 'busy')
  await d.clock.advance(1000)
  expect(await bubbleSays($)).toBe('run: make 20s')
  await d.ends('make')
})

test('a yes that a question of the sandbox followed cannot be placed', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await asks(d, 'make')
  await says($, 'waiting', 'permission prompt')
  await d.clock.advance(20_000)
  await says($, 'waiting', 'sandbox request')
  await says($, 'busy')
  await d.clock.advance(12_000)
  expect(await bubbleSays($)).toBe('run run: make')
  await d.ends('make')
})

test('a menu over the question changes nothing', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await asks(d, 'make')
  await says($, 'waiting', 'permission prompt')
  await d.clock.advance(20_000)
  await says($, 'waiting', 'dialog open')
  await says($, 'waiting', 'permission prompt')
  expect(await bubbleSays($)).toBe('need you: run make?')
  await says($, 'busy')
  await d.clock.advance(11_000)
  expect(await bubbleSays($)).toBe('run: make 10s')
  await d.ends('make')
})

test('a call that ends does not cut good news short', async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('pytest')
  await d.starts('ls')
  await d.ends('pytest')
  expect(await bubbleSays($)).toBe('good: tests pass')
  await d.ends('ls')
  expect(await bubbleSays($)).toBe('good: tests pass')
})

test('a call that ends does not take the line from a newer one, and nothing comes back from the last turn', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('make')
  await d.starts('ls')
  await d.starts('pwd')
  await d.ends('ls')
  expect(await bubbleSays($)).toBe('run run: pwd')
  await ends($, 'aborted') // neither settles for him
  await $.turn.start({ text: 'more', turnId: 't2' })
  await d.starts('id')
  await d.ends('id')
  await d.clock.advance(12_000)
  expect(await bubbleSays($)).toBe('run run: id')
  await d.ends('make')
  await d.ends('pwd')
})

test('the wait for a yes is not counted', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await needs($, d, 'make')
  await d.clock.advance(60_000)
  expect(await bubbleSays($)).toBe('need you: run make?')
  await says($, 'busy')
  await d.clock.advance(5000)
  expect(await bubbleSays($)).toBe('run run: make')
  await d.clock.advance(6000)
  expect(await bubbleSays($)).toBe('run: make 10s')
  await d.ends('make')
})

test('only a command has a time, and a turn that ends takes it along', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('x', 'Read')
  await d.clock.advance(31_000)
  expect(await bubbleSays($)).toBe('read read')
  await d.ends('x')
  await d.starts('make')
  await d.clock.advance(12_000)
  await ends($, 'aborted') // the call never settles for him
  expect(await bubbleSays($)).toBe('stopped: your turn')
  await $.turn.start({ text: 'more', turnId: 't2' })
  await d.clock.advance(5000)
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
  await d.ends('make')
})

// ---- "good" only for what is known ----

for (const [command, line] of [
  ['git commit -m x && git push', 'good: committed'],
  [`git commit -m "$(cat <<'EOF'\nFix a; b | c\n\nMore & more\nEOF\n)"`, 'good: committed'],
  ['npm test 2>&1', 'good: tests pass'],
  ['npm test 2>&1 | tail -5', 'run run: npm test'],
  ['pytest -q; true', 'test test: pytest'],
  ['pytest || true', 'test test: pytest'],
  ['pytest &', 'test test: pytest'],
  ['git commit -m x\ntrue', 'git git: commit'],
  ['git commit --dry-run', 'git git: commit'],
  ['git push --dry-run', 'git git: push'],
  ['gh pr merge 1 --auto', 'run run: gh'],
  ['git push --help', 'git git: push'],
] as const) {
  test(`a success of ${JSON.stringify(command)} says ${line}`, async ($, on) => {
    const { said } = await ended($, on, command, { result: {}, text: 'ok' })
    expect(said).toBe(line)
  })
}

const NOTHING_DONE = [
  'pytest --collect-only', 'pytest --co', 'pytest --version', 'pytest -h', 'pytest --help', 'cargo test --no-run', 'cargo test -- --list',
  'npm test -h', 'npm test --help', 'go test -c ./x', 'bats --count t', 'bats -c t', 'uv run --help pytest', 'uv run echo pytest',
  'claude plugin test --help', 'pytest --made-up',
  'go test -run NONE ./...', 'go test -run=NONE ./...', 'bats --filter NONE t', 'bats --filter=NONE t',
  'pytest *', 'pytest tests/test_*.py', 'pytest ?-version', 'pytest [-]-version', 'git push *', 'pytest @args',
  'go test -n ./x', 'go test -count=0 ./x', 'bats -v', 'npm test -v', 'npm test -- -v', 'yarn test -v', 'pytest -V', 'claude plugin test -v',
  'git commit -m "a"b', 'git commit -m"a"', 'pytest 2>&12', "git commit -m \"$(cat <<'EOF'\na\nEOF\n",
  'git push -n', 'git push --dry-run', 'git push "--dry-run"', "git push '-n'", 'git push --dry\\-run', 'git push -nu origin x',
  'gh pr merge -h', 'gh pr merge 1 --auto', 'gh pr merge 1 --disable-auto', 'gh pr merge 1 "--auto"',
  'git commit -h', 'git commit --dry-run', "git commit -m it\\'s ; true ' '", 'git commit -m "x" "--dry-run"', 'git commit -m "a"; true',
  'git commit -m "a" | cat', 'git commit -m "a', 'git commit -m "a\\"; true; "', 'git commit -m "$(echo "a")"',
  `git commit -m "$(cat <<'EOF'\na\nEOF\ntrue\nEOF\n)"; true`, `git commit -m "$(cat <<'EOF'\na\n)"`,
  'pytest # x', 'pytest $X', 'pytest && true; true', 'pytest & true', 'pytest > /dev/null || true', 'pytest\rtrue', 'pytest\u00a0-q',
]
const kindOf = (command: string) => (/^git commit/.test(command) ? 'commit' : /^git push/.test(command) ? 'push' : /^gh/.test(command) ? 'merge' : 'test')
test('no success of a command that does nothing, or that he cannot read, is good', () => {
  for (const command of NOTHING_DONE) expect([command, isDone(command, kindOf(command))]).toEqual([command, false])
})

test('a plain command that did its work is', () => {
  for (const command of [
    'pytest', 'pytest -q', 'pytest -x -vv tests/test_a.py -k name', '  pytest  ', 'uv run pytest -q', 'bats tests/', 'npm test', 'npm run test:unit',
    'npm test -- --run', 'go test ./...', 'go test -v -count=1 -race ./x', 'cargo test -v', 'uv run pytest -v', 'bats -r tests', 'cargo test --release', 'claude plugin test mods/x', 'pytest 2>&1',
    'git push', 'git push -u origin main', 'git push --force-with-lease', 'npm test && git push', 'gh pr merge 12 --squash --delete-branch',
    'git commit', 'git commit -m x', 'git commit -m "Fix a; b | c & d"', "git commit -am 'Fix a'", 'git commit --amend --no-edit',
    'git commit -m "a" -m "b" && git push', `git commit -m "$(cat <<'EOF'\nFix "a"; b | c\n\nMore's & more\nEOF\n)"`,
  ]) expect([command, isDone(command, kindOf(command))]).toEqual([command, true])
})

test('a huge command is read at once, whatever is left open in it', () => {
  const t0 = Date.now()
  for (const piece of ['\\"', '"', "'", '" ', ' -m "', 'a ', '&& ', ' ', `"$(cat <<'EOF'\n`, '\nEOF\n']) {
    isDone('git commit -m "' + piece.repeat(40_000), 'commit')
    isDone('git commit ' + piece.repeat(40_000), 'commit')
  }
  expect(Date.now() - t0).toBeLessThan(500)
})

for (const result of [
  { stdout: '', stderr: '', interrupted: false, backgroundTaskId: 'b1', backgroundedByUser: true },
  { stdout: '', stderr: '', interrupted: true },
]) {
  test(`a command that ended as ${JSON.stringify(result)} is not good`, async ($, on) => {
    const { said } = await ended($, on, 'pytest', { result, text: 'ok' })
    expect(said).toBe('test test: pytest')
  })
}

test('a test run that goes on in the background has not passed', async ($, on) => {
  engine(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'npm test', run_in_background: true } as never)
  await settle()
  expect(await bubbleSays($)).toBe('run run: npm test')
})

// ---- every fixed line in the narrow pane ----
// With fullscreen rendering the side pane is 24 columns wide and draws in 23 of them: 19 for the words.

const failsWith = (command: string, text?: string) => async (_: Engine, d: Dialogs) => {
  await d.starts(command)
  await d.ends(command, { ...FAILED, text })
}
const succeeds = (command: string, text?: string) => async (_: Engine, d: Dialogs) => {
  await d.starts(command)
  await d.ends(command, { result: {}, text })
}
const callFails = (tool: string) => async (_: Engine, d: Dialogs) => {
  await d.starts('x', tool)
  await d.ends('x', FAILED)
}
const reports = (type: string, status: string) => async ($: Engine) => {
  await spawn($, type)
  await finish($, 'a1', `Status: ${status}`)
  await friendsDone()
}
const calls = (tool: string) => async (_: Engine, d: Dialogs) => {
  await d.starts('x', tool)
}

const FIXED: [string, ($: Engine, d: Dialogs) => Promise<unknown>, boolean?][] = [
  ['ready: ask me', async () => {}, false],
  ['...', async ($, d) => {
    await d.starts('ls')
    await d.clock.advance(21_000)
  }, false],
  ['hmm hmm hmm', async () => {}],
  ['good good good', $ => setFace($, 'happy', '')],
  ['done done done', $ => ends($)],
  ['stopped: your turn', $ => ends($, 'aborted')],
  ['stopped stopped', async $ => {
    await says($, 'busy')
    await ends($, 'aborted')
  }],
  ['failed: your turn', $ => ends($, 'error')],
  ['worry: turn failed', async $ => {
    await says($, 'busy')
    await ends($, 'error')
  }],
  ['need you, question?', $ => says($, 'waiting', 'input needed')],
  ['need you: yes, no?', $ => says($, 'waiting', 'permission prompt')],
  ['okay: you said no', async ($, d) => {
    await d.asked('ls')
    await d.ends('ls', FAILED)
    await says($, 'busy')
  }],
  ['work work', $ => setFace($, 'working', '')],
  ['worry worry worry', $ => setFace($, 'worry', '')],
  ['worry: Bash failed', callFails('Bash')],
  ['worry: WebF… failed', callFails('WebFetch')],
  ['worry: neon failed', callFails('mcp__neon__run_sql')],
  ['worry: clau… failed', callFails('mcp__claude-artifacts__guide')],
  ['worry: tests fail', failsWith('pytest')],
  ['worry: 1 test fails', failsWith('pytest', '1 failed')],
  ['worry: 9 tests fail', failsWith('pytest', '9 failed')],
  ['worry: 10 fail', failsWith('pytest', '10 failed')],
  ['worry: 100 fail', failsWith('pytest', '100 failed')],
  ['worry: 9999+ fail', failsWith('pytest', '123456 failed')],
  ['good: tests pass', succeeds('pytest')],
  ['good: committed', succeeds('git commit')],
  ['good: pushed', succeeds('git push')],
  ['good: merged', succeeds('gh pr merge 1', MERGED)],
  ['good: friend done', reports('', 'DONE')],
  ['hmm: friend worries', reports('', 'DONE_WITH_CONCERNS')],
  ['worry: friend stuck', reports('', 'BLOCKED')],
  ['good: code-re… done', reports('code-reviewer', 'DONE')],
  ['hmm: code-… worries', reports('code-reviewer', 'DONE_WITH_CONCERNS')],
  ['worry: code-… stuck', reports('code-reviewer', 'BLOCKED')],
  ['friends: 99 working', async ($, d) => {
    for (let i = 0; i < 99; i++) await spawn($)
    await friendsDone()
    await ends($, 'aborted')
  }],
  ['friends still work', async ($, d) => {
    for (let i = 0; i < 2; i++) await spawn($)
    await friendsDone()
    await ends($)
    await d.clock.advance(1000)
  }],
  ['brain full: 100%', $ => measure($, 100)],
  ['brain small now', $ => compacted($)],
  ['run run', async (_, d) => d.starts('$X')],
  ['git git', async (_, d) => d.starts('git')],
  ['git: cherry-pick', async (_, d) => d.starts('git cherry-pick')],
  ['git git: checkout', async (_, d) => d.starts('git checkout')],
  ['need you: run make?', async ($, d) => needs($, d, 'make')],
  ['need you: edit?', async ($, d) => needs($, d, 'x', 'Edit', {})],
  ['need you: read?', async ($, d) => needs($, d, 'x', 'Read', {})],
  ['worry: Agent failed', callFails('Agent')],
  ['edit edit', calls('Edit')],
  ['read read', calls('Read')],
  ['search search', calls('Grep')],
  ['look look: web', calls('WebFetch')],
  ['friend friend', calls('Agent')],
]

test('no line made of a number, an agent or a tool is longer', () => {
  for (const type of ['a', 'friend', 'x'.repeat(24)]) {
    for (const status of ['DONE', 'DONE_WITH_CONCERNS', 'BLOCKED', 'NEEDS_CONTEXT'] as const) {
      expect(agentOutcome(type, status).detail.length).toBeLessThanOrEqual(19)
    }
  }
  for (const n of [0, 1, 2, 9, 10, 99, 100, 999, 1000, 9999, 10_000, 999_999]) {
    const { detail = '' } = outcomeFor('test', 'pytest', true, `${n} failed`) ?? {}
    expect(detail).toMatch(/fail/)
    expect(detail.length).toBeLessThanOrEqual(19)
  }
})

for (const tool of ['npm', 'pnpm', 'yarn', 'bun', 'cargo', 'make', 'go']) {
  test(`every word of ${tool} is whole in the narrow pane`, { timeoutMs: 60_000 }, async ($, on) => {
    const d = await dialogs($, on)
    for (const word of ['test', 'build', 'install', 'lint', 'start', 'dev', 'check', 'format']) {
      for (const command of [`${tool} ${word}`, `${tool} run ${word}`]) {
        await d.starts(command)
        expect(await bubbleSays($, 23)).toMatch(new RegExp(`^(run )?run: ${tool} ${word}$`))
        await $.turn.start({ text: 'go', turnId: command })
        await d.ends(command)
      }
    }
  })
}

for (const [line, play, turn] of FIXED) {
  test(`the line "${line}" is whole in the narrow pane`, { timeoutMs: 20_000 }, async ($, on) => {
    const d = await dialogs($, on, turn ?? true)
    await play($, d)
    await settle()
    expect(line.length).toBeLessThanOrEqual(19)
    expect(await bubbleSays($, 23)).toBe(line)
    for (const id of ['ls', 'x', '$X', 'git', 'git cherry-pick', 'git checkout', 'make']) await d.ends(id)
  })
}

// ---- the hooks only observe ----

test('neither the check nor the state waits for Rocky\'s own work', async ($, on) => {
  world(on)
  let isStuck = false
  on('clock.now', () => (isStuck ? new Promise(() => {}) : { value: 0 }) as never)
  on('clock.every', () => new Promise(() => {}) as never)
  on('ui.open', () => ({ value: { isPlaced: true } }) as never)
  on('command.register', () => ({ value: { command: 'rocky' } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('tool.check', () => ({ decision: 'ask', reason: 'sure?' }) as never)
  await $.session.start(SESSION)
  isStuck = true
  const done: Record<string, unknown> = {}
  void $.tool.check({ tool: 'Bash', input: {}, approver: 'person', tool_use_id: 'x' } as never).then(r => (done.check = r))
  void $.session.state({ status: 'waiting', waitingFor: 'permission prompt' }).then(r => (done.state = r))
  await settle()
  expect(done).toEqual({ check: { decision: 'ask', reason: 'sure?' }, state: { status: 'waiting' } })
})

test('the built-in picture and the ASCII art of a waiting Rocky are the thinking ones', async ($, on) => {
  const d = await dialogs($, on)
  const art = async () => {
    const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
    const rows = (await ui.findAll({ type: 'Text' })).map(r => r.text as string)
    await ui.unmount()
    return rows.slice(3)
  }
  const thinking = await art()
  await d.asked('ls')
  expect(await art()).toEqual(thinking)
  const ui = await mountTerminal($)
  expect(((await ui.find({ type: 'Image', key: 'rocky' }))?.props.source as { file: string }).file).toMatch(/thinking-\d\d\.png$/)
  blits = []
  await d.clock.advance(83 * 3)
  await ui.unmount()
  expect(blits.length).toBeGreaterThan(0)
  expect(new Set(blits.map(b => picture(b)?.mood))).toEqual(new Set(['thinking']))
})

test('rocky_mood cannot set waiting', async ($, on) => {
  await dialogs($, on)
  expect(await setFace($, 'waiting', 'you decide')).toHaveProperty('deny')
  await settle()
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
})

// ---- what an idle Rocky says ----

const ends = ($: Engine, reason = 'answer', turnId = 't1') =>
  $.turn.complete({ turnId, answer: 'ok', durationMs: 1, isAborted: reason === 'aborted', reason } as never)

test('a finished turn stays done until the next prompt', async ($, on) => {
  const d = await dialogs($, on)
  await ends($)
  expect(await bubbleSays($)).toBe('done done done')
  await d.clock.advance(4500)
  expect(await bubbleSays($)).toBe('done done done')
  await d.clock.advance(HOUR / 60)
  await measure($, 85) // a worry of its own, then done again
  expect(await bubbleSays($)).toBe('brain full: 85%')
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('done done done')
  await $.turn.start({ text: 'more', turnId: 't2' })
  await d.clock.advance(121_000)
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
})

for (const held of [false, true]) {
  test(`a tool call ends done${held ? ', also under a worry that holds the bubble' : ''}`, async ($, on) => {
    const d = await dialogs($, on)
    await ends($)
    await d.clock.advance(4500)
    if (held) await measure($, 85)
    await d.starts('ls', 'Bash', 'a7')
    expect(await bubbleSays($)).toBe(held ? 'brain full: 85%' : 'run run: ls')
    await d.clock.advance(21_000)
    expect(await bubbleSays($)).toBe('...')
    await d.ends('ls')
  })
}

test('an interrupted turn is stopped, at once and until the next prompt', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await d.starts('ls')
  await ends($, 'aborted')
  expect(await bubbleSays($)).toBe('stopped: your turn')
  await d.clock.advance(5000)
  expect(await bubbleSays($)).toBe('stopped: your turn')
  await $.turn.start({ text: 'more', turnId: 't2' })
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
  await d.clock.advance(121_000)
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
})

test('stopped: he says "your turn" only while nothing else is known to work', { timeoutMs: 20_000 }, async ($, on) => {
  await dialogs($, on)
  await says($, 'busy')
  await ends($, 'aborted')
  expect(await bubbleSays($)).toBe('stopped stopped')
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('stopped: your turn')
  await says($, 'busy')
  expect(await bubbleSays($)).toBe('stopped stopped')
  await spawn($)
  await friendsDone()
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('friends: 1 working')
  await setFace($, 'idle', '')
  expect(await bubbleSays($)).toBe('friends: 1 working')
})

test('stopped, and a reload while a friend works: no claim before the session is idle', { timeoutMs: 20_000 }, async ($, on) => {
  await dialogs($, on)
  await spawn($)
  await friendsDone()
  await ends($, 'aborted')
  await says($, 'busy')
  expect(await bubbleSays($)).toBe('friends: 1 working')
  await $.session.start(SESSION)
  await settle()
  expect(await bubbleSays($)).toBe('stopped stopped') // the count is not kept over a reload
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('stopped: your turn')
})

test('a tool call of the main turn ends stopped too, one of a friend does not', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await ends($, 'aborted')
  await d.starts('ls', 'Bash', 'a7')
  expect(await bubbleSays($)).toBe('run run: ls')
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('stopped: your turn')
  await d.starts('pwd')
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('...')
})

for (const how of [FAILED, undefined]) {
  test(`a call that is written only after its turn was broken off changes nothing${how ? ', nor does its failure' : ''}`, async ($, on) => {
    const d = await dialogs($, on)
    await says($, 'busy')
    holdCwdNth = 1 // the call's own look at the directory
    await d.starts('ls')
    await ends($, 'aborted')
    releaseCwd()
    await settle()
    if (how) await d.ends('ls', how)
    expect(await bubbleSays($)).toBe('stopped stopped')
    await says($, 'idle')
    expect(await bubbleSays($)).toBe('stopped: your turn')
  })
}

// A turn can end while its own start still waits for the host (Esc right after a prompt).
for (const [reason, first, then] of [
  ['answer', 'done done done', 'done done done'],
  ['aborted', 'stopped: your turn', 'stopped: your turn'],
] as const) {
  for (const order of ['after', 'before'] as const) {
    test(`a turn that ended (${reason}) before its start was written has ended; the start comes ${order} the end's write`, async ($, on) => {
      const d = await dialogs($, on, false)
      holdCwdNth = 1
      const start = $.turn.start({ text: 'go', turnId: 't1' })
      await settle()
      const letStart = releaseCwd
      if (order === 'before') holdCwdNth = 3 // the read before the end's write
      const end = ends($, reason)
      await settle()
      const letEnd = releaseCwd
      letStart()
      await start
      await settle()
      if (order === 'before') letEnd()
      await end
      expect(await bubbleSays($)).toBe(first)
      await d.clock.advance(4500)
      expect(await bubbleSays($)).toBe(then)
    })
  }
}

test('a turn whose start was not heard, as after a reload, still ends', async ($, on) => {
  await dialogs($, on, false)
  await ends($)
  expect(await bubbleSays($)).toBe('done done done')
})

test('a start that is overtaken by the next one writes nothing over it', async ($, on) => {
  const d = await dialogs($, on, false)
  holdCwdNth = 1
  const start = $.turn.start({ text: 'go', turnId: 't1' })
  await settle()
  await ends($, 'aborted')
  await $.turn.start({ text: 'more', turnId: 't2' })
  await d.starts('make')
  releaseCwd()
  await start
  await settle()
  expect(await bubbleSays($)).toBe('run run: make')
  await d.ends('make')
})

test('the end of an earlier turn, heard late, takes nothing from the one that runs', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await $.turn.start({ text: 'more', turnId: 't2' })
  await d.starts('pytest')
  await d.starts('make')
  await d.checked('make', 'Bash', { command: 'make' })
  await ends($)
  await d.clock.advance(12_000)
  expect(await bubbleSays($)).toBe('run: make 10s')
  await says($, 'waiting', 'permission prompt')
  expect(await bubbleSays($)).toBe('need you: run make?')
  await says($, 'busy')
  await d.ends('pytest', FAILED)
  expect(await bubbleSays($)).toBe('worry: tests fail')
  await d.ends('make')
})

test('nor the no that the person said in it', async ($, on) => {
  const d = await dialogs($, on)
  await $.turn.start({ text: 'more', turnId: 't2' })
  await d.starts('ls')
  await d.checked('ls')
  await says($, 'waiting', 'permission prompt')
  await ends($)
  await d.ends('ls', FAILED)
  await says($, 'busy')
  expect(await bubbleSays($)).toBe(NOT_THAT)
  await ends($, 'answer', 't2')
  expect(await bubbleSays($)).toBe(NOT_THAT)
})

test('an answered turn is not done while a friend still works', { timeoutMs: 30_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await says($, 'busy')
  await spawn($, 'general-purpose', true)
  await friendsDone()
  await ends($)
  expect(await bubbleSays($, 23)).toBe('friend: general-p..')
  await d.starts('cp a b', 'Bash', 'a1')
  expect(await bubbleSays($)).toBe('run run: cp')
  await d.ends('cp a b')
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('friend: general-purpose')
  await finish($, 'a1')
  await friendsDone()
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('friend: general-purpose') // is there a new turn for its result?
  await d.clock.advance(3000)
  expect(await bubbleSays($)).toBe('friend: general-purpose')
  await d.clock.advance(2000)
  expect(await bubbleSays($)).toBe('done done done')
  await d.clock.advance(20_000)
  expect(await bubbleSays($)).toBe('done done done')
})

test('of several friends he names none, and is done after the last', async ($, on) => {
  const d = await dialogs($, on)
  await says($, 'busy')
  await spawn($, 'planner', true)
  await spawn($, 'Explore', true)
  await friendsDone()
  await ends($)
  expect(await bubbleSays($)).toBe('friends still work')
  await finish($, 'a1')
  await d.clock.advance(5000)
  expect(await bubbleSays($)).toBe('friend: Explore')
  await finish($, 'a2', 'Status: DONE')
  await friendsDone()
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('good: Explore done')
  await d.clock.advance(5000)
  expect(await bubbleSays($)).toBe('done done done')
})

test('a friend whose name is not plain has none', async ($, on) => {
  await dialogs($, on)
  await spawn($, 'bad name!', true)
  await friendsDone()
  await ends($)
  expect(await bubbleSays($)).toBe('friends still work')
})

test('the turn that Claude starts for a friend\'s result decides', async ($, on) => {
  const d = await dialogs($, on)
  await says($, 'busy')
  await spawn($, 'planner', true)
  await friendsDone()
  await ends($)
  await finish($, 'a1')
  await d.clock.advance(1000)
  await $.turn.start({ text: '', turnId: 't2' })
  await d.clock.advance(6000)
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
  await ends($, 'aborted', 't2')
  await d.clock.advance(6000)
  expect(await bubbleSays($)).toBe('stopped stopped')
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('stopped: your turn')
})

test('a friend that comes while he waits is waited for too', async ($, on) => {
  const d = await dialogs($, on)
  await says($, 'busy')
  await spawn($, 'planner', true)
  await friendsDone()
  await ends($)
  await finish($, 'a1')
  await d.clock.advance(3000)
  await spawn($, 'Explore', true)
  await d.clock.advance(4000)
  expect(await bubbleSays($)).toBe('friend: Explore')
})

for (const reason of ['aborted', 'refusal']) {
  test(`a turn that ended by ${reason} is not done when its friend is`, { timeoutMs: 20_000 }, async ($, on) => {
    const d = await dialogs($, on)
    await says($, 'busy')
    await spawn($, 'planner', true)
    await friendsDone()
    await ends($, reason)
    await d.clock.advance(21_000)
    expect(await bubbleSays($)).toBe('friends: 1 working')
    await finish($, 'a1')
    await says($, 'idle')
    await d.clock.advance(5000)
    expect(await bubbleSays($)).toBe(reason === 'aborted' ? 'stopped: your turn' : 'failed: your turn')
  })
}

test('a last friend that is stuck is trouble first', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await says($, 'busy')
  await spawn($, 'planner', true)
  await friendsDone()
  await ends($)
  await finish($, 'a1', 'Status: BLOCKED')
  await friendsDone()
  await says($, 'idle')
  await d.clock.advance(6000)
  expect(await bubbleSays($)).toBe('worry: plann\u2026 stuck')
  await d.clock.advance(16_000)
  expect(await bubbleSays($)).toBe('done done done')
})

// ---- how the wait for the friends ends: with a jump only if all of it was seen, and all went well ----

// An answered turn with friends at work, one second after its end.
const waitsForFriends = async ($: Engine, on: On, n = 1) => {
  const d = await dialogs($, on)
  await says($, 'busy')
  for (const type of ['planner', 'Explore'].slice(0, n)) await spawn($, type, true)
  await friendsDone()
  await ends($)
  await d.clock.advance(1000)
  return d
}
const friendEnds = async ($: Engine, id: string, answer = 'x', reason = 'answer') => {
  await finish($, id, answer, reason)
  await friendsDone()
}
// What is seen, line and picture, each half second (now, and after each of them).
const lookOn = async ($: Engine, d: Dialogs, ms: number) => {
  const all: string[] = []
  for (let t = 0; t <= ms; t += 500) {
    if (t > 0) await d.clock.advance(500)
    const line = await bubbleSays($)
    all.push(`${line} [${blits.length ? picture(blits.at(-1)!)?.mood : ''}]`)
  }
  return all
}
const JUMP = 'done done done [happy]'
const jumpOf = (all: string[]) => all.findIndex(one => one === JUMP)
const doneOf = (all: string[]) => all.findIndex(one => one.startsWith('done'))
const LONG = { timeoutMs: 60_000 }

test('the wait: words and jump come together, 4 s after the last friend', LONG, async ($, on) => {
  const d = await waitsForFriends($, on)
  await friendEnds($, 'a1')
  await says($, 'idle')
  const all = await lookOn($, d, 10_000)
  expect(all.slice(0, 7).every(one => one === 'friend: planner [working]')).toBe(true)
  expect(jumpOf(all)).toBeGreaterThanOrEqual(8)
  expect(jumpOf(all) - doneOf(all)).toBeLessThanOrEqual(1) // the picture is one tick behind
  expect(all.at(-1)).toBe('done done done [idle]')
})

test('the wait: so they do where a friend\'s own line runs out in it', LONG, async ($, on) => {
  const d = await waitsForFriends($, on)
  await d.starts('cp a', 'Bash', 'a1')
  await d.ends('cp a')
  await d.clock.advance(18_500)
  await friendEnds($, 'a1')
  await says($, 'idle')
  const all = await lookOn($, d, 8000)
  expect(all[0]).toMatch(/^run run: cp/)
  expect(jumpOf(all)).toBeGreaterThanOrEqual(8)
  expect(jumpOf(all) - doneOf(all)).toBeLessThanOrEqual(1)
})

test('the wait: a problem of the last friend is not hidden by the nod for another, and there is no jump', LONG, async ($, on) => {
  const d = await waitsForFriends($, on, 2)
  await friendEnds($, 'a1', 'Status: DONE')
  await d.clock.advance(1000)
  expect(await bubbleSays($)).toBe('good: planner done')
  await friendEnds($, 'a2', 'Status: BLOCKED')
  await says($, 'idle')
  const all = await lookOn($, d, 25_000)
  expect(all[0]).toMatch(/^worry: Explo\u2026 stuck/)
  expect(all[30]).toBe('worry: Explo\u2026 stuck [worry]')
  expect(all.at(-1)).toBe('done done done [idle]')
  expect(all).not.toContain(JUMP)
})

for (const [what, answer, reason] of [
  ['is stuck', 'Status: BLOCKED', 'answer'],
  ['needs context', 'Status: NEEDS_CONTEXT', 'answer'],
  ['has concerns', 'Status: DONE_WITH_CONCERNS', 'answer'],
  ['was stopped', 'x', 'aborted'],
  ['broke', 'x', 'error'],
] as const) {
  test(`the wait: no jump if any friend ${what}, the last or not, and however long ago`, LONG, async ($, on) => {
    const d = await waitsForFriends($, on, 2)
    await friendEnds($, 'a1', answer, reason)
    await d.clock.advance(22_000)
    expect(await bubbleSays($)).toBe('friend: Explore')
    await friendEnds($, 'a2') // (a nod has the same picture as the jump)
    await says($, 'idle')
    const all = await lookOn($, d, 10_000)
    expect(all.at(-1)).toBe('done done done [idle]')
    expect(all).not.toContain(JUMP)
  })
}

test('the wait: nor if the problem has faded before the session is idle', LONG, async ($, on) => {
  const d = await waitsForFriends($, on)
  await friendEnds($, 'a1', 'Status: BLOCKED')
  await says($, 'waiting', 'dialog open')
  await d.clock.advance(25_000)
  await says($, 'idle')
  const all = await lookOn($, d, 8000)
  expect(all.at(-1)).toBe('done done done [idle]')
  expect(all).not.toContain(JUMP)
})

test('the wait: trouble in one answer is not held against the next', LONG, async ($, on) => {
  const d = await waitsForFriends($, on)
  await friendEnds($, 'a1', 'x', 'aborted')
  await $.turn.start({ text: 'more', turnId: 't2' })
  await spawn($, 'planner', true)
  await friendsDone()
  await ends($, 'answer', 't2')
  await friendEnds($, 'a2')
  await says($, 'idle')
  expect(await lookOn($, d, 6000)).toContain(JUMP)
})

for (const reason of ['answer', 'aborted']) {
  test(`the wait: after a reload he is not done while the session is at work, and does not jump (${reason})`, LONG, async ($, on) => {
    const d = await waitsForFriends($, on)
    await $.session.start(SESSION)
    await friendsDone()
    const all = await lookOn($, d, 12_000)
    expect(all.filter(one => one.startsWith('friends still work'))).toHaveLength(all.length)
    expect(all.at(-1)).toBe('friends still work [working]')
    await friendEnds($, 'a1', 'x', reason)
    await says($, 'idle')
    const then = await lookOn($, d, 8000)
    expect(doneOf(then)).toBeGreaterThanOrEqual(7)
    expect(then.at(-1)).toBe('done done done [idle]')
    expect(then).not.toContain(JUMP)
  })
}

test('the wait: while the session is at work after the last friend he is too', LONG, async ($, on) => {
  const d = await waitsForFriends($, on)
  await friendEnds($, 'a1')
  const all = await lookOn($, d, 12_000)
  expect(all.at(-1)).toBe('friends still work [working]')
  expect(doneOf(all)).toBe(-1)
  await says($, 'idle')
  const then = await lookOn($, d, 6000)
  expect(then[6]).toBe('friends still work [working]')
  expect(jumpOf(then) - doneOf(then)).toBeLessThanOrEqual(1)
  expect(then).toContain(JUMP)
})

test('the wait: news of work that comes just as it ends keeps him at work', LONG, async ($, on) => {
  let isNear = false
  on('state.set', async (_, e, next) => {
    const done = await next(e)
    if (isNear && (e as { key?: unknown }).key === 'friends') {
      isNear = false
      await $.session.state({ status: 'busy' })
    }
    return done
  })
  const d = await waitsForFriends($, on)
  await friendEnds($, 'a1')
  await says($, 'idle')
  isNear = true
  const all = await lookOn($, d, 8000)
  expect(isNear).toBe(false)
  expect(doneOf(all)).toBe(-1)
  expect(all.at(-1)).toBe('friends still work [working]')
})

test('the wait: an idle event that was missed is asked for after a minute, and only an idle session ends it', LONG, async ($, on) => {
  const d = await waitsForFriends($, on)
  await friendEnds($, 'a1')
  await d.clock.advance(130_000)
  expect(await bubbleSays($)).toBe('friends still work') // asked, and still busy
  stateNow = { status: 'idle' } // no event tells of it
  await d.clock.advance(66_000)
  expect(await bubbleSays($)).toBe('done done done')
})

test('the wait: an idle session has no friend at work: 4 s, and no jump', LONG, async ($, on) => {
  const d = await waitsForFriends($, on)
  await says($, 'idle')
  const all = await lookOn($, d, 8000)
  expect(all[6]).toBe('friend: planner [working]')
  expect(doneOf(all)).toBeLessThanOrEqual(9)
  expect(all.at(-1)).toBe('done done done [idle]')
  expect(all).not.toContain(JUMP)
  await $.turn.start({ text: 'more', turnId: 't2' })
  await ends($, 'aborted', 't2')
  expect(await bubbleSays($)).toBe('stopped: your turn') // and it is counted no more
})

test('the wait: idle for less than that ends nothing', LONG, async ($, on) => {
  const d = await waitsForFriends($, on)
  await says($, 'idle')
  await d.clock.advance(2000)
  await says($, 'busy')
  await d.clock.advance(6000)
  expect(await bubbleSays($)).toBe('friend: planner')
})

test('the wait: an end that came while he was away in a work folder: no jump', LONG, async ($, on) => {
  const d = await waitsForFriends($, on)
  cwdNow = `${W}/acme`
  await friendEnds($, 'a1')
  await says($, 'idle')
  await d.clock.advance(6000)
  cwdNow = PERSONAL
  await $.command.run({ command: 'rocky', args: '' } as never)
  await friendsDone()
  const all = await lookOn($, d, 8000)
  expect(all.at(-1)).toBe('done done done [idle]')
  expect(all).not.toContain(JUMP)
})

// Half an hour goes by at once while no ticker runs.
const canClose = (on: On) => {
  on('session.id', () => ({ value: 's1' }) as never)
  on('ui.close', () => ({ value: undefined }) as never)
}
const halfAnHour = async ($: Engine, d: Dialogs) => {
  await $.command.run({ command: 'rocky', args: 'close' } as never)
  await d.clock.advance(31 * 60_000)
}

for (const what of ['/rocky', 'an idle event']) {
  test(`the wait: once its friend has counted for 30 minutes, ${what} starts no jump`, LONG, async ($, on) => {
    canClose(on)
    const d = await waitsForFriends($, on)
    await halfAnHour($, d)
    if (what === '/rocky') stateNow = { status: 'idle' }
    await $.command.run({ command: 'rocky', args: '' } as never)
    await settle()
    if (what !== '/rocky') await says($, 'idle')
    const all = await lookOn($, d, 8000)
    expect(all.at(-1)).toBe('done done done [idle]')
    expect(all).not.toContain(JUMP)
  })
}

test('the wait: nor does the real end of a friend after that', LONG, async ($, on) => {
  canClose(on)
  const d = await waitsForFriends($, on)
  await halfAnHour($, d)
  await $.command.run({ command: 'rocky', args: '' } as never)
  await d.clock.advance(1000)
  expect(await bubbleSays($)).toBe('friends still work') // the session is still at work
  await friendEnds($, 'a1')
  await says($, 'idle')
  const all = await lookOn($, d, 8000)
  expect(all.at(-1)).toBe('done done done [idle]')
  expect(all).not.toContain(JUMP)
})

for (const reason of ['refusal', 'error']) {
  test(`a turn that ended by ${reason} has failed, at once and until the next prompt`, { timeoutMs: 20_000 }, async ($, on) => {
    const d = await dialogs($, on)
    await ends($, reason)
    expect(await bubbleSays($)).toBe('failed: your turn')
    await d.clock.advance(19_000)
    expect(await bubbleSays($)).toBe('failed: your turn')
    await d.clock.advance(121_000) // the worried face is long over
    expect(await bubbleSays($)).toBe('failed: your turn')
    await $.turn.start({ text: 'more', turnId: 't2' })
    expect(await bubbleSays($)).toBe('hmm hmm hmm')
    await ends($, 'answer', 't2')
    expect(await bubbleSays($)).toBe('done done done')
    await d.clock.advance(4500)
    expect(await bubbleSays($)).toBe('done done done')
  })
}

test('failed: he says "your turn" only while the session is idle', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await says($, 'busy')
  await ends($, 'error')
  expect(await bubbleSays($)).toBe('worry: turn failed')
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('failed: your turn')
  await says($, 'busy')
  expect(await bubbleSays($)).toBe('worry: turn failed')
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('worry: turn failed')
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('failed: your turn')
})

// One pane that stays open: its words and their colour.
const openPane = async ($: Engine) => {
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' } as never)
  const row = async () => {
    const said = (await ui.findAll({ type: 'Text' })).find(one => /\| /.test(String(one.text)))
    return [String(said?.text).replace(/^[\s|]+|[\s|]+$/g, ''), said?.props.color]
  }
  return { ui, row }
}

// Claude may start a turn by itself for the result of a friend: then it is not the person's.
for (const [reason, claim, plain] of [
  ['aborted', 'stopped: your turn', 'stopped stopped'],
  ['error', 'failed: your turn', 'worry: turn failed'],
] as const) {
  test(`"${claim}" waits 4 s after the last friend, and the open pane follows`, { timeoutMs: 20_000 }, async ($, on) => {
    const d = await dialogs($, on)
    const { ui, row } = await openPane($)
    await says($, 'busy')
    await spawn($, 'planner', true)
    await spawn($, 'Explore', true)
    await friendsDone()
    await ends($, reason)
    await d.clock.advance(21_000)
    expect(await row()).toEqual(['friends: 2 working', undefined])
    await finish($, 'a1')
    await friendsDone()
    await d.clock.advance(3000)
    await finish($, 'a2')
    await friendsDone()
    await says($, 'idle')
    await d.clock.advance(500)
    expect(await row()).toEqual([plain, undefined])
    await d.clock.advance(3000)
    expect(await row()).toEqual([plain, undefined])
    await d.clock.advance(1000)
    expect(await row()).toEqual([claim, 'permission'])
    await ui.unmount()
  })

  test(`"${claim}": not before the turn that Claude starts for a friend's result`, { timeoutMs: 20_000 }, async ($, on) => {
    const d = await dialogs($, on)
    await says($, 'busy')
    await spawn($, 'planner', true)
    await friendsDone()
    await ends($, reason)
    await d.clock.advance(21_000)
    await finish($, 'a1')
    await friendsDone()
    await says($, 'idle')
    expect(await bubbleSays($)).toBe(plain)
    expect(await colours($, 'terminal')).toEqual([undefined, undefined, undefined])
    await d.clock.advance(1000)
    expect(await bubbleSays($)).toBe(plain)
    await says($, 'busy')
    await $.turn.start({ text: '', turnId: 't2' })
    await d.clock.advance(6000)
    expect(await bubbleSays($)).toBe('hmm hmm hmm')
  })

  test(`"${claim}": a friend whose end was never heard does not count once the session is idle for 4 s`, { timeoutMs: 20_000 }, async ($, on) => {
    const d = await dialogs($, on)
    await says($, 'busy')
    await spawn($, 'planner', true)
    await friendsDone()
    await ends($, reason)
    await d.clock.advance(60_000)
    expect(await bubbleSays($)).toBe('friends: 1 working') // busy: it may well run
    await says($, 'idle')
    await d.clock.advance(3000)
    expect(await bubbleSays($)).toBe('friends: 1 working')
    await d.clock.advance(1500)
    expect(await bubbleSays($)).toBe(claim)
    expect(await colours($, 'terminal')).toEqual(['permission', 'permission', 'permission'])
  })

  test(`"${claim}" waits 4 s after a friend, too, that had left the count`, LONG, async ($, on) => {
    canClose(on)
    const d = await dialogs($, on)
    await says($, 'busy')
    await spawn($, 'planner', true)
    await friendsDone()
    await ends($, reason)
    await halfAnHour($, d)
    await $.command.run({ command: 'rocky', args: '' } as never)
    await d.clock.advance(1000)
    expect(await bubbleSays($)).toBe(plain) // counted no more
    await finish($, 'a1')
    await friendsDone()
    await says($, 'idle')
    for (const ms of [0, 3000]) {
      await d.clock.advance(ms)
      expect(await bubbleSays($)).toBe(plain)
      expect(await colours($, 'terminal')).toEqual([undefined, undefined, undefined])
    }
    await d.clock.advance(1500)
    expect(await bubbleSays($)).toBe(claim)
    expect(await colours($, 'terminal')).toEqual(['permission', 'permission', 'permission'])
  })

  test(`"${claim}": an open pane follows the state of the session alone, both ways`, { timeoutMs: 20_000 }, async ($, on) => {
    const d = await dialogs($, on)
    const { ui, row } = await openPane($)
    await says($, 'busy')
    await ends($, reason)
    for (const ms of [500, 21_000]) { // the worried face, then the settled one
      await d.clock.advance(ms)
      expect(await row()).toEqual([plain, undefined])
      await says($, 'idle')
      await d.clock.advance(500)
      expect(await row()).toEqual([claim, 'permission'])
      await says($, 'busy')
      await d.clock.advance(500)
      expect(await row()).toEqual([plain, undefined])
    }
    await ui.unmount()
  })
}

test('stopped, and a friend that made a call and whose end was never heard: the words stay, it is not counted', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await says($, 'busy')
  await spawn($, 'planner', true)
  await friendsDone()
  await ends($, 'aborted')
  await d.starts('pwd', 'Bash', 'a1')
  await d.ends('pwd')
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('friends: 1 working')
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('friends: 1 working')
  await d.clock.advance(4500)
  expect(await bubbleSays($)).toBe('stopped: your turn')
})

test('after a /clear, too, a friend whose end was never heard counts only until the session is idle', { timeoutMs: 20_000 }, async ($, on) => {
  on('session.end', (_, e) => ({ sessionId: e.sessionId }) as never)
  const d = await dialogs($, on)
  await says($, 'busy')
  await spawn($, 'planner', true)
  await friendsDone()
  await $.session.end({ reason: 'clear', sessionId: 's1', resume: 's1' } as never)
  await d.clock.advance(6000)
  expect(await bubbleSays($)).toBe('friends: 1 working') // busy: it may well run
  await says($, 'idle')
  await d.clock.advance(4500)
  expect(await bubbleSays($)).toBe('ready: ask me')
})

test('after a /clear a call of a friend leaves him ready, one of the main turn does not', { timeoutMs: 20_000 }, async ($, on) => {
  on('session.end', (_, e) => ({ sessionId: e.sessionId }) as never)
  const d = await dialogs($, on)
  await $.session.end({ reason: 'clear', sessionId: 's1', resume: 's1' } as never)
  await d.starts('ls', 'Bash', 'a7')
  expect(await bubbleSays($)).toBe('run run: ls')
  await d.ends('ls')
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('ready: ask me')
  await d.starts('pwd')
  await d.ends('pwd')
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('...')
})

test('failed: a call of a friend that worked on does not hide it', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await says($, 'busy')
  await spawn($)
  await friendsDone()
  await ends($, 'error')
  await d.starts('ls', 'Bash', 'a1')
  expect(await bubbleSays($)).toBe('worry: turn failed')
  await d.ends('ls')
  await d.clock.advance(21_000)
  await d.starts('pwd', 'Bash', 'a1')
  expect(await bubbleSays($)).toBe('run run: pwd')
  await d.ends('pwd')
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('friends: 1 working')
  await finish($, 'a1')
  await friendsDone()
  await says($, 'idle')
  expect(await bubbleSays($)).toBe('worry: turn failed')
  await d.clock.advance(4500)
  expect(await bubbleSays($)).toBe('failed: your turn')
})

for (const status of ['busy', 'idle'] as const) {
  test(`failed: a turn whose start was missed ends it (the session was last told ${status})`, { timeoutMs: 20_000 }, async ($, on) => {
    const d = await dialogs($, on)
    await ends($, 'error')
    await d.clock.advance(21_000)
    await says($, status)
    await d.starts('ls')
    expect(await bubbleSays($)).toBe('run run: ls')
    await d.ends('ls')
    await says($, 'idle')
    await d.clock.advance(21_000)
    expect(await bubbleSays($)).toBe('...')
  })
}

test('failed: another worry after it has its own words, and no colour', { timeoutMs: 20_000 }, async ($, on) => {
  const d = await dialogs($, on)
  await ends($, 'error')
  await d.clock.advance(21_000)
  await d.starts('ls', 'Bash', 'a7')
  await d.ends('ls', FAILED)
  expect(await bubbleSays($)).toBe('worry: Bash failed')
  expect(await colours($, 'terminal')).toEqual([undefined, undefined, undefined])
  await d.clock.advance(21_000)
  expect(await bubbleSays($)).toBe('failed: your turn')
})

test('failed: a face the assistant set keeps its own words', async ($, on) => {
  await dialogs($, on)
  await setFace($, 'worry', 'worry: turn failed')
  await settle()
  await ends($, 'error')
  expect(await bubbleSays($)).toBe('worry: turn failed')
  expect(await colours($, 'terminal')).toEqual([undefined, undefined, undefined])
})

for (const reason of ['aborted', 'error']) {
  test(`a face the assistant set holds through a turn that ended by ${reason}, and runs out into its words`, async ($, on) => {
    const d = await dialogs($, on)
    await setFace($, 'worry', 'review blocks')
    await settle()
    await ends($, reason)
    expect(await bubbleSays($)).toBe('review blocks')
    await d.clock.advance(31_000)
    expect(await bubbleSays($)).toBe(reason === 'error' ? 'failed: your turn' : 'stopped: your turn')
  })
}

test('a face the assistant set at the end of a turn runs out into done', async ($, on) => {
  const d = await dialogs($, on)
  await setFace($, 'worry', 'review blocks')
  await settle()
  await ends($)
  expect(await bubbleSays($)).toBe('review blocks')
  await d.clock.advance(29_000)
  expect(await bubbleSays($)).toBe('review blocks')
  await d.clock.advance(2000)
  expect(await bubbleSays($)).toBe('done done done')
})

test('before any turn he is ready', async ($, on) => {
  await dialogs($, on, false)
  expect(await bubbleSays($)).toBe('ready: ask me')
})

for (const [tool, said] of [
  ['Read', 'worry: Read failed'],
  ['mcp__neon__run_sql', 'worry: neon failed'],
  ['x\u001b[31m'.repeat(40), `worry: ${'x'.repeat(4)}\u2026 failed`],
  ['\u200b', 'worry worry worry'],
] as const) {
  test(`a failed call of ${JSON.stringify(tool).slice(0, 24)} says ${said}`, async ($, on) => {
    engine(on, { result: {}, isError: true, text: '/etc/secret: no such file' })
    await $.session.start(SESSION)
    await $.tool.call({ tool, file_path: '/etc/secret' } as never)
    await settle()
    expect(await bubbleSays($)).toBe(said)
  })
}

test('a mood stored by an older version still loads', async ($, on) => {
  const { work, atEnd, ...old } = STORED_MOOD({ mood: 'working', detail: 'x', until: 1e12, waiting: true, rest: 'turn' }).value
  seeded(on, { mood: { shape: 'mood-8', value: old } })
  engine(on)
  expect(await bubbleSays($)).toBe('ready: ask me') // declined: he starts afresh
  await $.turn.start({ text: 'go', turnId: 't1' })
  expect(await bubbleSays($)).toBe('hmm hmm hmm')
})

test('a corrupt question, rest or mood is drawn as idle', async ($, on) => {
  seeded(on, { mood: STORED_MOOD({ mood: 'waiting', until: 1e12, waiting: 'yes', rest: 7 }) })
  engine(on)
  expect(await bubbleSays($)).toBe('...')
})

for (const answer of [
  { decision: 'allow' as const, reason: 'fine' },
  { decision: 'ask' as const, reason: 'sure?' },
  { decision: 'deny' as const, reason: 'no' },
]) {
  test(`the verdict ${answer.decision} also goes back as it came when a person is asked`, async ($, on) => {
    engine(on)
    on('tool.check', () => answer as never)
    await $.session.start(SESSION)

    expect(await $.tool.check({ tool: 'Bash', input: {}, approver: 'person', tool_use_id: 'x' } as never)).toEqual(answer)
  })
}

test('in a work session a question is not written', async ($, on) => {
  const w = watch(on)
  cwdNow = `${W}/acme`
  await $.session.start({ ...SESSION, cwd: cwdNow })
  const writes = w.seen.writes

  await says($, 'waiting', 'permission prompt')

  expect(w.seen.writes).toBe(writes)
})

// ---- friends: the subagents ----

let nextAgent = 0
let spawnReply: (e: { subagentType?: string }) => unknown = () => ({ model: 'm', agentId: `a${++nextAgent}` })

const friendsWorld = (on: On, toolResult?: Record<string, unknown> | (() => Promise<unknown>)) => {
  nextAgent = 0
  spawnReply = () => ({ model: 'm', agentId: `a${++nextAgent}` })
  const clock = engine(on, toolResult)
  on('agent.spawn', (_, e) => spawnReply(e as { subagentType?: string }) as never)
  return clock
}

// Lets the friends bookkeeping (a chain of background writes) run to its end.
const friendsDone = async () => {
  for (let i = 0; i < 20; i++) await settle()
}

const spawn = async ($: Engine, subagentType = 'code-reviewer', background = false) =>
  $.agent.spawn({ prompt: 'p', subagentType, description: 'd', background } as never)

const finish = ($: Engine, agentId: string, answer = 'done', reason = 'answer') =>
  $.turn.complete({
    turnId: `sub-${agentId}`,
    agentId,
    reason,
    answer,
    durationMs: 1,
    isAborted: reason === 'aborted',
  } as never)

test('spawns count up and finishes count down, then Rocky is himself again', async ($, on) => {
  friendsWorld(on)
  await $.session.start(SESSION)
  expect(await bubbleSays($)).toBe('ready: ask me')

  await spawn($)
  await settle()
  expect(await bubbleSays($)).toBe('friends: 1 working')
  await spawn($, 'planner')
  await spawn($, 'Explore')
  await settle()
  expect(await bubbleSays($)).toBe('friends: 3 working')

  await finish($, 'a2')
  await settle()
  expect(await bubbleSays($)).toBe('friends: 2 working')
  await finish($, 'a1')
  await finish($, 'a3')
  await settle()
  expect(await bubbleSays($)).toBe('ready: ask me')
})

test('a background agent is counted the same way (its own turn.complete ends it)', async ($, on) => {
  const clock = friendsWorld(on)
  await $.session.start(SESSION)
  await spawn($, 'code-reviewer', true)
  await settle()
  expect(await bubbleSays($)).toBe('friends: 1 working')
  // the Agent tool call returned at launch: a tool call does not end it
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Agent', description: 'd', prompt: 'p' } as never)
  await settle()
  expect(await bubbleSays($)).toBe('friend friend') // the call's own line shows over the count
  await clock.advance(21000)
  expect(await bubbleSays($)).toBe('friends: 1 working') // and the agent is still counted
  await finish($, 'a1')
  await settle()
  expect(await bubbleSays($)).not.toMatch(/friends/)
})

test('a refused spawn is not a friend', async ($, on) => {
  friendsWorld(on)
  spawnReply = () => ({ deny: 'no' })
  await $.session.start(SESSION)
  await spawn($)
  await settle()
  expect(await bubbleSays($)).toBe('ready: ask me')
})

test('an agent that was never seen is not an end', async ($, on) => {
  friendsWorld(on)
  await $.session.start(SESSION)
  await spawn($)
  await finish($, 'nobody', 'Status: BLOCKED')
  await settle()
  expect(await bubbleSays($)).toBe('friends: 1 working')
})

test('a new session starts with no friends', async ($, on) => {
  friendsWorld(on)
  await $.session.start(SESSION)
  await spawn($)
  await spawn($)
  await settle()
  expect(await bubbleSays($)).toBe('friends: 2 working')
  await $.session.start(SESSION)
  expect(await bubbleSays($)).toBe('ready: ask me')
})

const REPORTS: [string, string, string, number | undefined][] = [
  ['Status: BLOCKED', 'Summary: x\n\nStatus: BLOCKED', 'worry: code-… stuck', undefined],
  ['NEEDS_CONTEXT like BLOCKED', 'Status: NEEDS_CONTEXT', 'worry: code-… stuck', undefined],
  ['DONE_WITH_CONCERNS', 'blah\nStatus: DONE_WITH_CONCERNS', 'hmm: code-… worries', 10000],
  ['DONE', 'blah\nStatus: DONE', 'good: code-re… done', 4000],
  ['the markdown form', 'x\n**Status:** DONE', 'good: code-re… done', 4000],
  ['the bold form', '**Status**: BLOCKED', 'worry: code-… stuck', undefined],
  ['the JSON form', '```json status\n{ "schema_version": "1.0", "status": "BLOCKED" }\n```', 'worry: code-… stuck', undefined],
  ['the JSON form with spaces', '{"status" : "DONE"}', 'good: code-re… done', 4000],
]

for (const [name, report, line, ttl] of REPORTS) {
  test(`a finished agent: ${name}`, async ($, on) => {
    const clock = friendsWorld(on)
    await $.session.start(SESSION)
    await spawn($)
    await finish($, 'a1', report)
    await settle()
    expect(await bubbleSays($)).toBe(line)
    if (ttl !== undefined) {
      await clock.advance(ttl - 1000)
      expect(await bubbleSays($)).toBe(line)
      await clock.advance(2000)
      expect(await bubbleSays($)).toBe('ready: ask me')
    }
  })
}

test('a blocked report is worry until it fades, then the remaining friends show', async ($, on) => {
  const clock = friendsWorld(on)
  await $.session.start(SESSION)
  await says($, 'busy')
  await spawn($)
  await spawn($, 'planner')
  await finish($, 'a1', 'Status: BLOCKED')
  await settle()
  expect(await bubbleSays($)).toBe('worry: code-… stuck')
  await clock.advance(21000)
  expect(await bubbleSays($)).toBe('friends: 1 working')
})

test('an agent that was aborted or errored has no status mood', async ($, on) => {
  friendsWorld(on)
  await $.session.start(SESSION)
  await spawn($)
  await finish($, 'a1', 'Status: BLOCKED', 'aborted')
  await settle()
  expect(await bubbleSays($)).toBe('ready: ask me')
})

test('a report with no status is just the end of a friend', async ($, on) => {
  friendsWorld(on)
  await $.session.start(SESSION)
  await spawn($)
  await finish($, 'a1', 'All finished, nothing to report.')
  await settle()
  expect(await bubbleSays($)).toBe('ready: ask me')
})

const cut = (name: string, room: number) => (name.length > room ? `${name.slice(0, room - 1)}…` : name)
const TYPES: [string, string][] = [
  ['code-reviewer__rocky-narrate', 'code-reviewer'],
  ['frontend-writer__fix-1', 'frontend-writer'],
  ['general-purpose', 'general-purpose'],
  ['plugin:helper', 'plugin:helper'],
  ['bad name!', 'friend'],
  ['a\u001b[31mb', 'friend'],
  ['日本', 'friend'],
  ['x'.repeat(40), 'friend'],
  ['ghp_abc123', 'friend'],
  ['secret-agent', 'friend'],
  ['', 'friend'],
  ['__only-a-suffix', 'friend'],
  ['a:b:c:d:e:f:g:h:i:j:k:l:m:n', 'a:b:c:d:e:f:g:h:i:j:k:l:'],
]

for (const [raw, shown] of TYPES) {
  test(`the agent type ${JSON.stringify(raw)} is shown as ${shown}`, async ($, on) => {
    friendsWorld(on)
    await $.session.start(SESSION)
    await spawn($, raw)
    await finish($, 'a1', 'Status: DONE')
    await settle()
    expect(await bubbleSays($)).toBe(`good: ${cut(shown, 8)} done`)
  })
}

// ---- reading a report ----

test('the status is read from the end, the last one winning', () => {
  expect(agentStatus('Status: DONE\nmore text\nStatus: BLOCKED')).toBe('BLOCKED')
  expect(agentStatus('Status: BLOCKED\n\nlater\n\nStatus: DONE')).toBe('DONE')
  expect(agentStatus('```\nStatus: DONE\n```\n\n...and finally\nStatus: DONE_WITH_CONCERNS')).toBe('DONE_WITH_CONCERNS')
  expect(agentStatus('"status": "DONE"\n\nStatus: BLOCKED')).toBe('BLOCKED')
  expect(agentStatus('Status: BLOCKED\n\n{"status": "DONE"}')).toBe('DONE')
})

test('the status must start a line: quotes, prose and other words do not count', () => {
  expect(agentStatus('> Status: DONE')).toBeUndefined()
  expect(agentStatus('the Status: DONE line is quoted here')).toBeUndefined()
  expect(agentStatus('        \t\t\t\tStatus: DONE')).toBeUndefined() // too deep: more than 8 of indent
  expect(agentStatus('Status: DONEISH')).toBeUndefined()
  expect(agentStatus('Status: done')).toBeUndefined()
  expect(agentStatus('Status: ALMOST')).toBeUndefined()
  expect(agentStatus('Statuses: DONE')).toBeUndefined()
  expect(agentStatus(42)).toBeUndefined()
  expect(agentStatus(undefined)).toBeUndefined()
  expect(agentStatus('')).toBeUndefined()
})

test('only the last 4,000 characters of a report are read', () => {
  expect(agentStatus('Status: BLOCKED\n' + 'x'.repeat(5000))).toBeUndefined()
  expect(agentStatus('x'.repeat(5000) + '\nStatus: BLOCKED')).toBe('BLOCKED')
})

test('only the status token comes out of a report, nothing else', () => {
  const secret = 'Status: BLOCKED token=ghp_secretsecretsecret'
  expect(agentStatus(`${secret}`)).toBe('BLOCKED')
  expect(agentOutcome('code-reviewer', 'BLOCKED').detail).toBe('worry: code-… stuck')
})

const REPORT_BIG = 200000
const HOSTILE: [string, string][] = [
  ['stars', 'Status' + '*'.repeat(REPORT_BIG)],
  ['spaces after the word', 'Status:' + ' '.repeat(REPORT_BIG)],
  ['newlines', '\n'.repeat(REPORT_BIG)],
  ['many near misses', 'Status: DON\n'.repeat(REPORT_BIG / 12)],
  ['many Statuses', '\nStatus: '.repeat(REPORT_BIG / 9)],
  ['JSON near misses', '"status"   :   '.repeat(REPORT_BIG / 15)],
  ['tabs', '\n\t'.repeat(REPORT_BIG / 2)],
  ['many real ones', 'Status: DONE\n'.repeat(REPORT_BIG / 13)],
]

for (const [what, text] of HOSTILE) {
  test(`a ${REPORT_BIG}-character report (${what}) is read in under 100 ms`, () => {
    const t = Date.now()
    agentStatus(text)
    expect(Date.now() - t).toBeLessThan(100)
  })
}

// ---- what takes the bubble ----

test('a test outcome shows over the friends count until it fades', async ($, on) => {
  const clock = friendsWorld(on, { result: {}, isError: true, text: '3 failed' })
  await $.session.start(SESSION)
  await spawn($)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'pytest' } as never)
  await settle()
  expect(await bubbleSays($)).toBe('worry: 3 tests fail')
  await clock.advance(21000)
  expect(await bubbleSays($)).toBe('friends: 1 working')
})

// ---- stale and corrupt state ----

// A tiny store of our own for the seeded keys (the rest fall through to the kit's):
// it starts with the seed at version 1 and keeps what the plugin writes, with the
// same compare-and-set the real one has.
const seeded = (on: On, seed: Record<string, unknown>) => {
  const store = new Map<string, { version: number; value: unknown }>(
    Object.entries(seed).map(([key, value]) => [key, { version: 1, value }]),
  )
  on('state.get', async (_, e, next) => {
    const held = store.get(String((e as { key?: unknown }).key))
    return held ? ({ value: held } as never) : next(e)
  })
  on('state.set', async (_, e, next) => {
    const { key, value, ifVersion } = e as { key: string; value: unknown; ifVersion?: number }
    const held = store.get(key)
    if (!held) return next(e)
    if (ifVersion !== undefined && ifVersion !== held.version) return { value: { isSet: false, version: held.version } } as never
    store.set(key, { version: held.version + 1, value })
    return { value: { isSet: true, version: held.version + 1 } } as never
  })
  return store
}

const STORED_MOOD = (extra: Record<string, unknown>) => ({
  shape: 'mood-9',
  value: { mood: 'idle', detail: '', gen: 0, until: 0, friendStarts: [], waiting: '', rest: '', says: false, work: 'run', atEnd: false, ...extra },
})

test('a count whose time has passed is not shown', async ($, on) => {
  seeded(on, { mood: STORED_MOOD({ friendStarts: [0, 0] }), frame: { shape: 'frame-2', value: { n: 0, now: 31 * 60 * 1000 } } })
  engine(on)
  expect(await bubbleSays($)).toBe('...')
})

for (const [minutes, line] of [[29, 'friend: planner'], [31, 'done done done']] as const) {
  test(`a friend whose end never came holds an answered turn for 30 minutes at most (${minutes})`, async ($, on) => {
    seeded(on, {
      mood: STORED_MOOD({ friendStarts: [0], rest: 'friends' }),
      friends: { shape: 'friends-1', value: { ghost: { at: 0, type: 'planner' } } },
      frame: { shape: 'frame-2', value: { n: 0, now: minutes * 60 * 1000 } },
    })
    engine(on)
    expect(await bubbleSays($)).toBe(line)
  })
}

test('a count within its time is shown, and never above 99', async ($, on) => {
  seeded(on, { mood: STORED_MOOD({ friendStarts: Array.from({ length: 500 }, () => 1e12) }) })
  engine(on)
  expect(await bubbleSays($)).toBe('friends: 99 working')
})

test('a corrupt count is not shown', async ($, on) => {
  seeded(on, { mood: STORED_MOOD({ friendStarts: 'many' }) })
  engine(on)
  expect(await bubbleSays($)).toBe('...')
})

test('a lost completion is dropped when the next one is recorded', async ($, on) => {
  seeded(on, { friends: { shape: 'friends-1', value: { ghost: { at: 0, type: 'planner' } } } })
  clockStart = 31 * 60 * 1000 // the ghost began 31 minutes ago
  friendsWorld(on)
  await spawn($) // (no session.start: that would clear the set)
  await settle()
  expect(await bubbleSays($)).toBe('friends: 1 working') // not 2
})

test('a lost completion still inside its time is counted', async ($, on) => {
  seeded(on, { friends: { shape: 'friends-1', value: { ghost: { at: 0, type: 'planner' } } } })
  clockStart = 29 * 60 * 1000
  friendsWorld(on)
  await spawn($)
  await settle()
  expect(await bubbleSays($)).toBe('friends: 2 working')
})

// ---- observe only, and the guard ----

test('the spawn result and the agent\'s turn result go back exactly as they came', async ($, on) => {
  friendsWorld(on)
  const answer = { model: 'm', agentId: 'a-fixed' }
  spawnReply = () => answer
  await $.session.start(SESSION)

  expect(await spawn($)).toEqual(answer)
  expect(await finish($, 'a-fixed')).toEqual({ text: '' })
})

test('a refused spawn goes back as it came', async ($, on) => {
  friendsWorld(on)
  spawnReply = () => ({ deny: 'no friends today' })
  await $.session.start(SESSION)
  expect(await spawn($)).toEqual({ deny: 'no friends today' })
})

test('in a work session spawns and ends write nothing', async ($, on) => {
  const w = watch(on)
  on('agent.spawn', () => ({ model: 'm', agentId: 'w1' }) as never)
  cwdNow = `${W}/acme`
  await $.session.start({ ...SESSION, cwd: cwdNow })
  const writes = w.seen.writes

  await spawn($)
  await finish($, 'w1', 'Status: BLOCKED')
  await settle()
  await w.clock.advance(83 * 10)

  expect(w.seen.writes).toBe(writes)
  expect(opened).toBe(0)
})

// ---- round 2: each entry on its own clock, and who holds the bubble ----

const MIN = 60 * 1000
const FRAME_AT = (now: number) => ({ shape: 'frame-2', value: { n: 0, now } })

for (const [now, shown] of [
  [10 * MIN, 'friends: 2 working'],
  [29 * MIN, 'friends: 2 working'],
  [31 * MIN, 'friends: 1 working'],
  [49 * MIN, 'friends: 1 working'],
  [51 * MIN, '...'],
] as [number, string][]) {
  test(`two friends started at 0 and 20 minutes, drawn at ${now / MIN} minutes: ${shown}`, async ($, on) => {
    seeded(on, { mood: STORED_MOOD({ friendStarts: [0, 20 * MIN] }), frame: FRAME_AT(now) })
    engine(on)
    expect(await bubbleSays($)).toBe(shown)
  })
}

test('a finished agent does not replace a failing test run that is showing', async ($, on) => {
  friendsWorld(on, { result: {}, isError: true, text: '3 failed' })
  await $.session.start(SESSION)
  await spawn($)
  await spawn($, 'planner')
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'pytest' } as never)
  await settle()
  expect(await bubbleSays($)).toBe('worry: 3 tests fail')

  await finish($, 'a1', 'Status: DONE')
  await settle()
  expect(await bubbleSays($)).toBe('worry: 3 tests fail')
})

test('a finished agent does not replace an outcome that is showing', async ($, on) => {
  friendsWorld(on, { result: {}, text: '5 passed' })
  await $.session.start(SESSION)
  await spawn($)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'pytest' } as never)
  await settle()
  expect(await bubbleSays($)).toBe('good: tests pass')

  await finish($, 'a1', 'Status: BLOCKED')
  await settle()
  expect(await bubbleSays($)).toBe('good: tests pass')
})

test('a finished agent does replace a tool\'s working line', async ($, on) => {
  let release: () => void = () => {}
  const hold = new Promise<void>(resolve => {
    release = resolve
  })
  friendsWorld(on, async () => {
    await hold
    return { result: {} }
  })
  await $.session.start(SESSION)
  await spawn($)
  await $.turn.start({ text: 'go', turnId: 't1' })
  const call = $.tool.call({ tool: 'Bash', command: 'ls' } as never)
  await settle()
  expect(await bubbleSays($)).toBe('run run: ls')
  await finish($, 'a1', 'Status: BLOCKED')
  await settle()
  expect(await bubbleSays($)).toBe('worry: code-… stuck')
  release()
  await call
})

test('a tool\'s own line shows over the count, a thinking Rocky without one shows the count', async ($, on) => {
  let release: () => void = () => {}
  const hold = new Promise<void>(resolve => {
    release = resolve
  })
  friendsWorld(on, async () => {
    await hold
    return { result: {} }
  })
  await $.session.start(SESSION)
  await spawn($)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await settle()
  expect(await bubbleSays($)).toBe('friends: 1 working') // thinking, no line of its own
  const call = $.tool.call({ tool: 'Bash', command: 'ls' } as never)
  await settle()
  expect(await bubbleSays($)).toBe('run run: ls') // working, with a line
  release()
  await call
})

test('a teammate is not a friend', async ($, on) => {
  friendsWorld(on)
  await $.session.start(SESSION)
  await $.agent.spawn({ prompt: 'p', subagentType: 'teammate', description: 'd', isTeammate: true } as never)
  await settle()
  expect(await bubbleSays($)).toBe('ready: ask me')
})

test('a throwing hook beneath the spawn runs once, and the hook does not run it again', async ($, on) => {
  nextAgent = 0
  let ran = 0
  engine(on)
  on('agent.spawn', () => {
    ran++
    throw new Error('the agent could not start')
  })
  await $.session.start(SESSION)

  await spawn($).catch(() => undefined)
  await settle()

  expect(ran).toBe(1)
  expect(await bubbleSays($)).toBe('ready: ask me') // and nothing was counted
})

test('an end seen before its start leaves no friend', async ($, on) => {
  friendsWorld(on)
  await $.session.start(SESSION)
  await finish($, 'a1', 'Status: DONE') // the end arrives first
  await spawn($) // then the start, for the same agent
  await settle()
  expect(await bubbleSays($)).toBe('ready: ask me')
})

test('an end seen first does not keep a later, different agent away', async ($, on) => {
  friendsWorld(on)
  await $.session.start(SESSION)
  await finish($, 'a9', 'Status: DONE')
  await spawn($) // a1
  await settle()
  expect(await bubbleSays($)).toBe('friends: 1 working')
})

test('the note of an early end is forgotten after a minute', async ($, on) => {
  const clock = friendsWorld(on)
  await $.session.start(SESSION)
  await finish($, 'a1', 'Status: DONE')
  await clock.advance(70 * 1000)
  await spawn($) // a1 again, long after
  await settle()
  expect(await bubbleSays($)).toBe('friends: 1 working')
})

for (const [what, cwd, counted] of [
  ['a personal directory', `${P}/eridian`, true],
  ['no directory', undefined, true],
  ['the work folder', `${W}/acme`, false],
  ['a path inside the work folder', `${W}/../work/x`, false],
  ['a relative path', 'src', false],
  ['an empty path', '', false],
  ['a path with a control character', `${P}/a\u0001b`, false],
] as [string, string | undefined, boolean][]) {
  test(`an agent given ${what} to run in ${counted ? 'is' : 'is not'} counted`, async ($, on) => {
    friendsWorld(on)
    await $.session.start(SESSION)
    await $.agent.spawn({ prompt: 'p', subagentType: 'code-reviewer', description: 'd', ...(cwd === undefined ? {} : { cwd }) } as never)
    await settle()
    expect(await bubbleSays($)).toBe(counted ? 'friends: 1 working' : 'ready: ask me')
    // and its end gives no mood when it was not counted
    await finish($, 'a1', 'Status: BLOCKED')
    await settle()
    expect(await bubbleSays($)).toBe(counted ? 'worry: code-… stuck' : 'ready: ask me')
  })
}

// ---- round 3: ordering, re-checks, and notes ----

type SetEvent = { key: string; value?: { value?: unknown } }

test('a reset cannot land between a sync\'s two writes', async ($, on) => {
  let held = false
  let release: () => void = () => {}
  friendsWorld(on)
  // hold the mood write that carries a friend: the second of the sync's two writes
  on('state.set', async (_, e, next) => {
    const ev = e as SetEvent
    const starts = (ev.value?.value as { friendStarts?: number[] } | undefined)?.friendStarts
    if (ev.key === 'mood' && !held && (starts?.length ?? 0) > 0) {
      held = true
      await new Promise<void>(resolve => {
        release = resolve
      })
    }
    return next(e)
  })
  await $.session.start(SESSION)
  await spawn($)
  await settle()
  expect(held).toBe(true)

  const restart = $.session.start(SESSION) // its reset has to wait its turn
  await settle()
  release()
  await restart
  await settle()

  expect(await bubbleSays($)).toBe('ready: ask me') // no friend left over from before the reset
})

test('the guard is asked again before the second write of a sync', async ($, on) => {
  let held = false
  let release: () => void = () => {}
  let moodWithFriend = 0
  friendsWorld(on)
  on('state.set', async (_, e, next) => {
    const ev = e as SetEvent
    if (ev.key === 'friends' && !held && Object.keys((ev.value?.value as object | undefined) ?? {}).length > 0) {
      held = true
      await new Promise<void>(resolve => {
        release = resolve
      })
    }
    const starts = (ev.value?.value as { friendStarts?: number[] } | undefined)?.friendStarts
    if (ev.key === 'mood' && (starts?.length ?? 0) > 0) moodWithFriend++
    return next(e)
  })
  await $.session.start(SESSION)
  await spawn($)
  await settle()
  expect(held).toBe(true) // the first write is in flight

  cwdNow = `${W}/acme` // a cd into work lands between the two writes
  release()
  await settle()

  expect(moodWithFriend).toBe(0)
})

test('a flood of early ends never evicts a live start', async ($, on) => {
  const live = Object.fromEntries(Array.from({ length: 200 }, (_, i) => [`live${i}`, { at: 2000 + i, type: 'planner' }]))
  const store = seeded(on, {
    friends: { shape: 'friends-1', value: live },
    mood: STORED_MOOD({ friendStarts: Array.from({ length: 200 }, (_, i) => 2000 + i) }),
  })
  clockStart = 3000
  friendsWorld(on)
  // (no session.start: its reset would clear the set)
  for (let i = 0; i < 40; i++) await finish($, `unknown${i}`, 'x')
  await settle()
  await friendsDone()

  const kept = Object.entries((store.get('friends')?.value as { value: Record<string, { gone?: true }> }).value)
  expect(kept.filter(([, f]) => f.gone !== true)).toHaveLength(200)
  expect(kept.filter(([, f]) => f.gone === true)).toHaveLength(0) // no room left for notes
})

test('a flood of early ends keeps live starts when there is room for both', async ($, on) => {
  const live = Object.fromEntries(Array.from({ length: 3 }, (_, i) => [`live${i}`, { at: 2000 + i, type: 'planner' }]))
  const store = seeded(on, { friends: { shape: 'friends-1', value: live } })
  clockStart = 3000
  friendsWorld(on)
  for (let i = 0; i < 300; i++) await finish($, `unknown${i}`, 'x')
  await settle()
  await friendsDone()

  const kept = Object.entries((store.get('friends')?.value as { value: Record<string, { gone?: true }> }).value)
  expect(kept.filter(([, f]) => f.gone !== true)).toHaveLength(3)
  expect(kept.length).toBeLessThanOrEqual(200)
})

test('a teammate\'s idle turns leave no note', async ($, on) => {
  const store = seeded(on, { friends: { shape: 'friends-1', value: {} } })
  friendsWorld(on)
  spawnReply = () => ({ model: 'm', agentId: 'mate1' })
  await $.agent.spawn({ prompt: 'p', subagentType: 'teammate', description: 'd', isTeammate: true } as never)
  await finish($, 'mate1', 'turn one')
  await finish($, 'mate1', 'turn two')
  await settle()
  await friendsDone()

  const kept = (store.get('friends')?.value as { value: Record<string, unknown> }).value
  expect(Object.keys(kept)).toHaveLength(0)
})

test('an end for an agent of no kind Rocky saw start leaves a note', async ($, on) => {
  const store = seeded(on, { friends: { shape: 'friends-1', value: {} } })
  friendsWorld(on)
  await $.session.start(SESSION)
  await finish($, 'stranger', 'x')
  await settle()
  await friendsDone()

  const kept = (store.get('friends')?.value as { value: Record<string, { gone?: true }> }).value
  expect(kept.stranger?.gone).toBe(true)
})

// ---- Rocky's own words: the rocky_mood tool ----

const TOOL = 'mcp__rocky-buddy__rocky_mood'

let registered: Record<string, unknown>[] = []
const moodWorld = (on: On, toolResult?: Record<string, unknown> | (() => Promise<unknown>)) => {
  registered = []
  on('tool.register', (_, e) => {
    registered.push(e as Record<string, unknown>)
    return { value: { tool: TOOL } } as never
  })
  return friendsWorld(on, toolResult)
}

const setFace = ($: Engine, mood: unknown, line?: unknown) =>
  $.tool.call({ tool: TOOL, mood, ...(line === undefined ? {} : { line }) } as never)

test('the tool is registered once in a personal session, with its schema', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)

  expect(registered).toHaveLength(1)
  const spec = registered[0] as {
    name: string
    description: string
    inputSchema: { type: string; properties: { mood: { enum: string[] }; line: { maxLength: number } }; required: string[] }
    isDeferred: boolean
  }
  expect(spec.name).toBe('rocky_mood')
  expect(spec.inputSchema.properties.mood.enum).toEqual(['happy', 'worry', 'thinking', 'working', 'idle'])
  expect(spec.inputSchema.properties.line.maxLength).toBe(60)
  expect(spec.inputSchema.required).toEqual(['mood', 'line'])
  expect((spec.inputSchema as { additionalProperties?: unknown }).additionalProperties).toBe(false)
  expect(spec.isDeferred).toBe(false)
  expect(spec.description).toMatch(/real moment/)
  expect(spec.description).toMatch(/At most once per turn/)
  expect(spec.description).toMatch(/never on routine steps/)
  expect(spec.description).toMatch(/Never put secrets, paths or command text/)
})

for (const [what, cwd, home] of [
  ['a work session', `${W}/acme`, HOME],
  ['a session elsewhere', `${HOME}/Documents`, HOME],
  ['a session whose HOME is unknown', `${P}/eridian`, ''],
] as [string, string, string][]) {
  test(`the tool is not registered in ${what}`, async ($, on) => {
    registered = []
    on('tool.register', (_, e) => {
      registered.push(e as Record<string, unknown>)
      return { value: { tool: TOOL } } as never
    })
    engine(on, { result: {} }, {}, home)
    cwdNow = cwd
    await $.session.start({ ...SESSION, cwd })
    expect(registered).toHaveLength(0)
  })
}

test('the tool is not registered when the directory cannot be read', async ($, on) => {
  moodWorld(on)
  cwdBroken = true
  await $.session.start(SESSION)
  expect(registered).toHaveLength(0)
})

test('a failing registration does not stop the session from starting', async ($, on) => {
  engine(on)
  on('tool.register', () => {
    throw new Error('no tools today')
  })
  await $.session.start(SESSION)
  expect(opened).toBe(1)
})

test('the assistant sets a face, and the result never echoes the line', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)

  const r = await setFace($, 'happy', 'fix good good')
  await settle()

  expect(r).toEqual({ result: 'ok' })
  expect(await bubbleSays($)).toBe('fix good good')
})

for (const [mood, line, fallback] of [
  ['happy', 'ship good', 'good good good'],
  ['worry', 'worry: review blocks', 'worry worry worry'],
  ['thinking', 'wait wait', 'hmm hmm hmm'],
  ['working', 'build build', 'work work'],
] as [string, string, string][]) {
  test(`the ${mood} face shows the line, or its own words when the line is dropped`, async ($, on) => {
    const clock = moodWorld(on)
    await $.session.start(SESSION)
    await setFace($, mood, line)
    await settle()
    expect(await bubbleSays($)).toBe(line)
    await clock.advance(6000)
    await setFace($, mood, '/secret/path')
    await settle()
    expect(await bubbleSays($)).toBe(fallback)
  })
}

for (const [mood, ttl] of [['happy', 6000], ['worry', 30000], ['thinking', 60000], ['working', 20000]] as [string, number][]) {
  test(`the ${mood} face lasts ${ttl / 1000} s`, async ($, on) => {
    const clock = moodWorld(on)
    await $.session.start(SESSION)
    await setFace($, mood, 'a face')
    await settle()
    await clock.advance(ttl - 1500)
    expect(await bubbleSays($)).toBe('a face')
    await clock.advance(3000)
    expect(await bubbleSays($)).toBe('ready: ask me')
  })
}

test('the idle face is at once', async ($, on) => {
  const clock = moodWorld(on)
  await $.session.start(SESSION)
  await setFace($, 'happy', 'up up')
  await settle()
  expect(await bubbleSays($)).toBe('up up')
  await clock.advance(6000)
  await setFace($, 'idle', 'down down')
  await settle()
  expect(await bubbleSays($)).toBe('ready: ask me')
})

const BAD_INPUT: [string, unknown, unknown][] = [
  ['an unknown mood', 'angry', 'x'],
  ['a missing mood', undefined, 'x'],
  ['a number for a mood', 5, 'x'],
  ['an object for a mood', { a: 1 }, 'x'],
  ['a mood in the wrong case', 'Happy', 'x'],
  ['a missing line', 'happy', undefined],
  ['a number for a line', 'happy', 42],
  ['an object for a line', 'happy', { a: 1 }],
]

for (const [what, mood, line] of BAD_INPUT) {
  test(`${what} is refused with an error and writes nothing`, async ($, on) => {
    moodWorld(on)
    await $.session.start(SESSION)
    await setFace($, 'worry', 'before')
    await settle()

    const r = await setFace($, mood, line)
    await settle()

    expect(r).toHaveProperty('deny')
    expect(JSON.stringify(r)).not.toContain('x"') // not an echo of what was sent
    expect(await bubbleSays($)).toBe('before')
  })
}

const LINES: [string, string, string][] = [
  ['a 200-character line is dropped, not cut', 'word '.repeat(40), 'good good good'],
  ['an escape sequence is stripped', 'fix \u001b[31mgood\u001b[0m good', 'fix good good'],
  ['an OSC sequence is stripped', 'ab\u001b]0;pwned\u0007cd', 'abcd'],
  ['bidi characters are stripped', 'fix‮ good​ good⁦', 'fix good good'],
  ['control characters are stripped', 'fix\u0001 good', 'fix good'],
  ['invisible characters are stripped', 'fix⁠­ good‍', 'fix good'],
  ['whitespace collapses', 'fix   \t good', 'fix good'],
  ['letters of other scripts are dropped', 'über 日本', 'good good good'],
  ['a sensitive-looking line is dropped', 'my token is here', 'good good good'],
  ['a secret-shaped line is dropped', 'ghp_abcdefghijklmnopqrstuvwx', 'good good good'],
  ['a long random run is dropped', 'abcdefghijklmnopqrstuvwxyz0123456789', 'good good good'],
  ['a path is dropped', '/Users/x/app.ts', 'good good good'],
  ['a relative path is dropped', 'src/app.ts', 'good good good'],
  ['a home path is dropped', '~/notes', 'good good good'],
  ['a backslash is dropped', 'a\\b', 'good good good'],
  ['a variable is dropped', 'use $HOME', 'good good good'],
  ['a backtick command is dropped', '`ls`', 'good good good'],
  ['an empty line says its mood\'s own words', '', 'good good good'],
  ['a short password is dropped', 'hunter2', 'good good good'],
  ['a password in words is dropped', 'the password hunter', 'good good good'],
  ['a spaced token is dropped', 'ghp_ abcd efgh', 'good good good'],
  ['a JWT-like string is dropped', 'eyJ.abc.def', 'good good good'],
  ['dotted words are dropped', 'fix.good.good', 'good good good'],
  ['hex groups with digits are dropped', 'a1b2 c3d4 e5f6', 'good good good'],
  ['a line with digits is dropped', 'fix 42', 'good good good'],
  ['a line with an equals sign is dropped', 'key=value', 'good good good'],
  ['a line with a plus is dropped', 'a+b', 'good good good'],
  ['a line with an at sign is dropped', 'mail@x', 'good good good'],
  ['an underscore is dropped', 'snake_case', 'good good good'],
  ['a 13-letter word is dropped', 'abcdefghijklm', 'good good good'],
  ['a 12-letter word stays', 'abcdefghijkl', 'abcdefghijkl'],
  ['six words are dropped', 'one two three four five six', 'good good good'],
  ['five words stay', 'one two three four five', 'one two three four five'],
  ['a line starting with punctuation is dropped', '!fix good', 'good good good'],
  ['fix good good stays', 'fix good good', 'fix good good'],
  ['worry: review blocks stays', 'worry: review blocks', 'worry: review blocks'],
  ['amaze amaze! stays', 'amaze amaze!', 'amaze amaze!'],
  ['an apostrophe inside a word stays', "don't stop", "don't stop"],
  ['a hyphen inside a word stays', 'well-done fix', 'well-done fix'],
  ['a trailing run of punctuation is bounded', 'a' + '.'.repeat(30), 'good good good'],
]

for (const [what, line, shown] of LINES) {
  test(`a line: ${what}`, async ($, on) => {
    moodWorld(on)
    await $.session.start(SESSION)
    await setFace($, 'happy', line)
    await settle()
    const said = await bubbleSays($)
    expect(said).toBe(shown)
    expect(said).not.toMatch(/[\u0000-\u001f\u007f-\u009f​-‏‪-‮⁠-⁤⁦-⁩﻿]/)
  })
}

test('where Rocky is not, the tool answers so and writes nothing', async ($, on) => {
  const w = watch(on)
  on('tool.register', () => ({ value: { tool: TOOL } }) as never)
  await $.session.start(SESSION)
  cwdNow = `${W}/acme` // the session moved into work: the tool cannot be withdrawn
  const writes = w.seen.writes

  const r = await setFace($, 'happy', 'fix good good')
  await settle()

  expect(r).toEqual({ result: 'Rocky is not here.' })
  expect(w.seen.writes).toBe(writes)
})

// ---- what holds the bubble ----

test('a face the assistant set is not replaced by later tool narration while it lasts', async ($, on) => {
  const clock = moodWorld(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await setFace($, 'happy', 'ship good')
  await settle()

  await $.tool.call({ tool: 'Bash', command: 'ls' } as never)
  await settle()
  expect(await bubbleSays($)).toBe('ship good')

  await clock.advance(7000)
  await $.tool.call({ tool: 'Bash', command: 'ls' } as never)
  await settle()
  expect(await bubbleSays($)).toBe('run run: ls') // it has run out: narration is back
})

test('a face the assistant set is not undone by a call that ends', async ($, on) => {
  let release: () => void = () => {}
  const hold = new Promise<void>(resolve => {
    release = resolve
  })
  moodWorld(on, async () => {
    await hold
    return { result: {} }
  })
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  const call = $.tool.call({ tool: 'Bash', command: 'ls' } as never)
  await settle()
  await setFace($, 'thinking', 'hmm hmm')
  await settle()
  release()
  await call
  await settle()
  expect(await bubbleSays($)).toBe('hmm hmm')
})

test('an idle face does not hold the bubble: narration is back at once', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await setFace($, 'idle', 'rest rest')
  await settle()
  await $.tool.call({ tool: 'Bash', command: 'ls' } as never)
  await settle()
  expect(await bubbleSays($)).toBe('run run: ls')
})

test('a later rocky_mood call does replace it', async ($, on) => {
  const clock = moodWorld(on)
  await $.session.start(SESSION)
  await setFace($, 'worry', 'first first')
  await clock.advance(6000)
  await setFace($, 'happy', 'second second')
  await settle()
  expect(await bubbleSays($)).toBe('second second')
})

test('a finished subagent does not replace it', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  await spawn($)
  await setFace($, 'working', 'build build')
  await settle()
  await finish($, 'a1', 'Status: BLOCKED')
  await settle()
  expect(await bubbleSays($)).toBe('build build')
})

test('the friends count does not show over it', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  await spawn($)
  await setFace($, 'working', 'build build')
  await settle()
  expect(await bubbleSays($)).toBe('build build')
})

test('a test failure still shows over it (a real event)', async ($, on) => {
  moodWorld(on, { result: {}, isError: true, text: '2 failed' })
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await setFace($, 'happy', 'all good')
  await settle()
  await $.tool.call({ tool: 'Bash', command: 'pytest' } as never)
  await settle()
  expect(await bubbleSays($)).toBe('worry: 2 tests fail')
})

test('the rocky_mood call is not narrated as work', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await setFace($, 'happy', 'ship good')
  await settle()
  expect(await bubbleSays($)).not.toMatch(/tool tool|rocky-buddy/)
})

// ---- permission is the user's: the check only observes ----

for (const answer of [
  { decision: 'ask' as const, reason: 'the engine' },
  { decision: 'allow' as const, reason: 'the engine' },
  { decision: 'deny' as const, reason: 'the engine' },
]) {
  for (const approver of ['person', 'host', undefined]) {
    test(`the engine's ${answer.decision} for rocky_mood goes back as it came (approver ${approver ?? 'none'})`, async ($, on) => {
      moodWorld(on)
      on('tool.check', () => answer as never)
      await $.session.start(SESSION)
      const r = await $.tool.check({ tool: TOOL, input: { mood: 'happy', line: 'x' }, ...(approver ? { approver } : {}) } as never)
      expect(r).toEqual(answer)
    })
  }
}

// ---- the system prompt ----

const compose = ($: Engine, tools: string[]) =>
  $.prompt.compose({ model: 'm', promptModel: 'm', tools, surfaces: ['terminal'], outputStyle: null, traits: [] } as never)

const BASE_SECTIONS = [
  { id: 'intro', text: 'You are an assistant.', scope: 'shared' },
  { id: 'tools', text: 'Tools: a b c', scope: 'shared' },
  { id: 'env', text: 'cwd: here', scope: 'session' },
]

test('the mod adds nothing to the system prompt: its guidance rides the tool description', async ($, on) => {
  moodWorld(on)
  on('prompt.compose', () => ({ sections: BASE_SECTIONS }) as never)
  await $.session.start(SESSION)
  expect(await compose($, [TOOL])).toEqual({ sections: BASE_SECTIONS })
})

// ---- round 2: a cooldown, and a face with no line of its own ----

// Reported as "the bubble still showed ...": the line shows in a pane that is already open, for its 6 seconds.
test('a line reaches an open pane at once, and stays its six seconds', async ($, on) => {
  const clock = moodWorld(on)
  await $.session.start(SESSION)
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  const says = async (line: RegExp) => Boolean(await ui.find({ type: 'Text', text: line }))
  expect(await says(/ready: ask me/)).toBe(true)

  await setFace($, 'happy', 'build done done wait go')
  await settle()
  expect(await says(/\| build done done wait go \|/)).toBe(true)
  await clock.advance(5500)
  expect(await says(/\| build done done wait go \|/)).toBe(true)
  await clock.advance(1000)
  expect(await says(/ready: ask me/)).toBe(true)
  await ui.unmount()
})

test('a second rocky_mood call within five seconds is ignored, and answered ok', async ($, on) => {
  const clock = moodWorld(on)
  await $.session.start(SESSION)
  expect(await setFace($, 'happy', 'first first')).toEqual({ result: 'ok' })
  await settle()
  await clock.advance(1000)

  expect(await setFace($, 'worry', 'second second')).toEqual({ result: 'ok' })
  await settle()

  expect(await bubbleSays($)).toBe('first first')
})

test('a rocky_mood call after the cooldown applies', async ($, on) => {
  const clock = moodWorld(on)
  await $.session.start(SESSION)
  await setFace($, 'happy', 'first first')
  await clock.advance(1000)
  await setFace($, 'worry', 'ignored ignored')
  await clock.advance(5000) // 6 s since the first
  await setFace($, 'happy', 'third third')
  await settle()
  expect(await bubbleSays($)).toBe('third third')
})

test('an ignored call does not start a new cooldown', async ($, on) => {
  const clock = moodWorld(on)
  await $.session.start(SESSION)
  await setFace($, 'happy', 'first first')
  await clock.advance(3000)
  await setFace($, 'worry', 'ignored ignored') // ignored: no new cooldown
  await clock.advance(3000) // 6 s since the first, 3 s since the ignored one
  await setFace($, 'happy', 'fourth fourth')
  await settle()
  expect(await bubbleSays($)).toBe('fourth fourth')
})

test('a refused call does not start a cooldown', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  await setFace($, 'angry', 'x') // refused
  await setFace($, 'happy', 'right away')
  await settle()
  expect(await bubbleSays($)).toBe('right away')
})

for (const [mood, own] of [['working', 'work work'], ['thinking', 'hmm hmm hmm'], ['worry', 'worry worry worry'], ['happy', 'good good good']] as [string, string][]) {
  test(`a ${mood} face with no line of its own is not covered by the friends count`, async ($, on) => {
    moodWorld(on)
    await $.session.start(SESSION)
    await spawn($)
    await setFace($, mood, '') // an empty line
    await settle()
    expect(await bubbleSays($)).toBe(own)
  })
}

test('the friends count comes back when the assistant\'s face has run out', async ($, on) => {
  const clock = moodWorld(on)
  await $.session.start(SESSION)
  await says($, 'busy')
  await spawn($)
  await setFace($, 'working', '')
  await settle()
  expect(await bubbleSays($)).toBe('work work')
  await clock.advance(21000)
  expect(await bubbleSays($)).toBe('friends: 1 working')
})

test('a missing line is an error and nothing is written', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  await setFace($, 'worry', 'before before')
  await settle()
  const r = await setFace($, 'happy')
  await settle()
  expect(r).toHaveProperty('deny')
  expect(await bubbleSays($)).toBe('before before')
})

// ---- round 3: a held face, the cooldown's start, and ASCII-only words ----

test('a turn.complete leaves a live assistant face alone, and it ends at its own TTL', async ($, on) => {
  const clock = moodWorld(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await setFace($, 'worry', 'review blocks')
  await settle()
  await $.turn.complete({ turnId: 't1', ...(COMPLETE as object) } as never)
  await settle()
  expect(await bubbleSays($)).toBe('review blocks')

  await clock.advance(31_000)
  await settle()
  expect(await bubbleSays($)).not.toBe('review blocks')
  expect(await bubbleSays($)).not.toBe('good good good')
})

test('a happy face with no words of its own says done at the end of a turn, not good', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await setFace($, 'happy', '')
  await settle()
  expect(await bubbleSays($)).toBe('good good good')
  await $.turn.complete({ turnId: 't1', ...(COMPLETE as object) } as never)
  await settle()
  expect(await bubbleSays($)).toBe('done done done')
})

test('a turn.complete with no live face says done at once', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.turn.complete({ turnId: 't1', ...(COMPLETE as object) } as never)
  await settle()
  expect(await bubbleSays($)).toBe('done done done')
})

test('a new session.start lets a rocky_mood call apply at once', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  await setFace($, 'happy', 'first first')
  await $.session.start(SESSION)
  await setFace($, 'worry', 'second second')
  await settle()
  expect(await bubbleSays($)).toBe('second second')
})

test('a rocky_mood call the guard refuses at the write does not start the cooldown', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  holdCwdNth = 2 // the handler's check passes; the write's own check waits
  const first = setFace($, 'happy', 'first first')
  await settle()
  cwdNow = `${W}/acme` // the cd lands before the write
  releaseCwd()
  expect(await first).toEqual({ result: 'ok' })
  await settle()
  cwdNow = `${P}/eridian`
  await setFace($, 'worry', 'second second') // no time has passed: only a cooldown would stop it
  await settle()
  expect(await bubbleSays($)).toBe('second second')
})

const NON_ASCII: [string, string][] = [
  ['a Cyrillic homoglyph word', 'fіx good'],
  ['CJK', '修正 良い'],
  ['Hebrew letters', 'שלום good'],
  ['Arabic letters', 'مرحبا good'],
  ['an accented Latin word', 'café good'],
]
for (const [what, line] of NON_ASCII) {
  test(`a non-ASCII line is dropped: ${what}`, async ($, on) => {
    moodWorld(on)
    await $.session.start(SESSION)
    await setFace($, 'happy', line)
    await settle()
    expect(await bubbleSays($)).toBe('good good good')
  })
}

test('a 10,000-character line is dropped', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  expect(await setFace($, 'happy', 'a '.repeat(5000))).toEqual({ result: 'ok' })
  await settle()
  expect(await bubbleSays($)).toBe('good good good')
})

test('a huge line is cut before it is cleaned, so it is dropped quickly', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  const t0 = Date.now()
  await setFace($, 'happy', 'a '.repeat(20_000_000))
  await settle()
  expect(await bubbleSays($)).toBe('good good good')
  expect(Date.now() - t0).toBeLessThan(1000)
})

test('the tool description says the line is required but may be empty', async ($, on) => {
  moodWorld(on)
  await $.session.start(SESSION)
  const spec = registered[0] as { description: string }
  expect(spec.description).toMatch(/line is required/i)
  expect(spec.description).toMatch(/empty/i)
  expect(await setFace($, 'happy', '')).toEqual({ result: 'ok' })
})

// ---- session state: context fill and compaction ----

const measure = async ($: Engine, percent: unknown) => {
  const r = await $.session.measure({ context: { window: 200000, percent }, rateLimits: [], changed: ['context'] } as never)
  await settle()
  return r
}

const MSG = { role: 'user', text: 'hi', toolUses: [] }
const compacted = async ($: Engine, extra: Record<string, unknown> = {}) => {
  const r = await $.session.compact({ trigger: 'manual', messages: [MSG], ...extra } as never)
  await settle()
  return r
}

const sessionWorld = (on: On, result: unknown = { messages: [MSG] }) => {
  const clock = engine(on)
  on('session.measure', (_, e) => ({ changed: (e as { changed: string[] }).changed }) as never)
  on('session.compact', () => result as never)
  return clock
}

test('context fill: a crossing of 80 fires, a steady 85 does not nag, 90 fires, a drop and a rise fire again', async ($, on) => {
  sessionWorld(on)
  await $.session.start(SESSION)
  await measure($, 50)
  expect(await bubbleSays($)).not.toMatch(/brain/)
  await measure($, 80)
  expect(await bubbleSays($)).toBe('brain full: 80%')
  await measure($, 85) // steady above 80: nothing new
  expect(await bubbleSays($)).toBe('brain full: 80%')
  await measure($, 90)
  expect(await bubbleSays($)).toBe('brain full: 90%')
  await measure($, 50)
  await measure($, 82)
  expect(await bubbleSays($)).toBe('brain full: 82%')
})

test('context fill: a steady reading writes nothing after the first', async ($, on) => {
  sessionWorld(on)
  await $.session.start(SESSION)
  await measure($, 85)
  const clock = await bubbleSays($)
  expect(clock).toBe('brain full: 85%')
  await measure($, 86)
  await measure($, 89)
  expect(await bubbleSays($)).toBe('brain full: 85%')
})

test('context fill: the line lasts 20 s', async ($, on) => {
  const clock = sessionWorld(on)
  await $.session.start(SESSION)
  await measure($, 85)
  expect(await bubbleSays($)).toBe('brain full: 85%')
  await clock.advance(21000)
  await settle()
  expect(await bubbleSays($)).not.toMatch(/brain/)
})

test('context fill: only a whole number from 0 to 100 is shown', async ($, on) => {
  sessionWorld(on)
  await $.session.start(SESSION)
  for (const bad of ['85', undefined, null, Number.NaN, Infinity, 85.5, -1, 101, {}, [85]]) {
    await measure($, bad)
    expect(await bubbleSays($)).not.toMatch(/brain/)
  }
  await measure($, 100)
  expect(await bubbleSays($)).toBe('brain full: 100%')
})

test('context fill: the measure result is what next gave', async ($, on) => {
  sessionWorld(on)
  await $.session.start(SESSION)
  expect(await measure($, 95)).toEqual({ changed: ['context'] })
})

test('context fill: a new session forgets the last percent', async ($, on) => {
  sessionWorld(on)
  await $.session.start(SESSION)
  await measure($, 85)
  await $.session.start(SESSION)
  await measure($, 85)
  expect(await bubbleSays($)).toBe('brain full: 85%')
})

test('context fill: a face the assistant set is not overwritten', async ($, on) => {
  moodWorld(on)
  on('session.measure', (_, e) => ({ changed: (e as { changed: string[] }).changed }) as never)
  await $.session.start(SESSION)
  await setFace($, 'happy', 'fix good good')
  await settle()
  await measure($, 85)
  expect(await bubbleSays($)).toBe('fix good good')
})

test('context fill: a live question and a live outcome are not overwritten', async ($, on) => {
  sessionWorld(on)
  await $.session.start(SESSION)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'git commit -m x' } as never)
  await settle()
  const outcome = await bubbleSays($)
  expect(outcome).toMatch(/good/)
  await measure($, 85)
  expect(await bubbleSays($)).toBe(outcome)
})

test('context fill: a work cwd writes nothing', async ($, on) => {
  sessionWorld(on)
  await $.session.start(SESSION)
  cwdNow = `${W}/app`
  await measure($, 85)
  await compacted($)
  cwdNow = PERSONAL
  expect(await bubbleSays($)).not.toMatch(/brain/)
})

test('compaction: a main compact shows brain small now and returns what next gave', async ($, on) => {
  const result = { messages: [MSG], tokensBefore: 9, tokensAfter: 3 }
  sessionWorld(on, result)
  await $.session.start(SESSION)
  expect(await compacted($)).toEqual(result)
  expect(await bubbleSays($)).toBe('brain small now')
})

test('compaction: a subagent compact is ignored', async ($, on) => {
  sessionWorld(on)
  await $.session.start(SESSION)
  await compacted($, { agentId: 'a1' })
  expect(await bubbleSays($)).not.toMatch(/brain/)
})

test('compaction: a skipped compaction is not cheered, and the skip is returned as it came', async ($, on) => {
  sessionWorld(on, { skip: 'nothing to do' })
  await $.session.start(SESSION)
  expect(await compacted($)).toEqual({ skip: 'nothing to do' })
  expect(await bubbleSays($)).not.toMatch(/brain/)
})

test('compaction: the happy line lasts 6 s', async ($, on) => {
  const clock = sessionWorld(on)
  await $.session.start(SESSION)
  await compacted($)
  expect(await bubbleSays($)).toBe('brain small now')
  await clock.advance(7000)
  await settle()
  expect(await bubbleSays($)).not.toMatch(/brain/)
})

test('compaction: replaces the context worry, but not a face the assistant set', async ($, on) => {
  moodWorld(on)
  on('session.measure', (_, e) => ({ changed: (e as { changed: string[] }).changed }) as never)
  on('session.compact', () => ({ messages: [MSG] }) as never)
  await $.session.start(SESSION)
  await measure($, 85)
  expect(await bubbleSays($)).toBe('brain full: 85%')
  await compacted($)
  expect(await bubbleSays($)).toBe('brain small now')
  await settle()
  await $.session.start(SESSION)
  await setFace($, 'worry', 'stuck stuck')
  await settle()
  await compacted($)
  expect(await bubbleSays($)).toBe('stuck stuck')
})

test('compaction: a precompute installs nothing, so it is not cheered', async ($, on) => {
  sessionWorld(on)
  await $.session.start(SESSION)
  await compacted($, { trigger: 'precompute' })
  expect(await bubbleSays($)).not.toMatch(/brain/)
})

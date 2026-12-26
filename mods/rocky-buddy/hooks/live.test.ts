import { describe, expect, mock, test } from 'claude-code/testing'
import type { Engine } from 'claude-code/testing'
import type { On } from 'claude-code'

import {
  buildKey,
  commandsFor,
  deadFolders,
  isLiveOn,
  isOnBattery,
  isSourcesFault,
  mayRestart,
  pictureSize,
  planFor,
  POWER,
  readOutput,
  RESTARTS,
  STILL_SETTLE_MS,
} from './live'
import type { Plan } from './live'

describe('what the helper prints', () => {
  test('of several waiting frames, the newest counts', () => {
    expect(readOutput('', 'ready\nframe 0 0 384 340\nframe 1 1 384 340\n')).toEqual({
      rest: '',
      frame: { slot: 1, n: 1, width: 384, height: 340 },
    })
  })

  test('a line may arrive in two pieces', () => {
    const first = readOutput('', 'frame 2 8 38')
    expect(first).toEqual({ rest: 'frame 2 8 38', frame: undefined })
    expect(readOutput(first.rest, '4 340\nfra')).toEqual({
      rest: 'fra',
      frame: { slot: 2, n: 8, width: 384, height: 340 },
    })
  })

  test('anything that is not a frame line is ignored', () => {
    for (const line of [
      'frame 6 1 384 340',
      'frame -1 1 384 340',
      'frame 0 1 0 340',
      'frame 0 1 384 1025',
      'frame 0 1 384',
      'frame 0 1 384 340 x',
      'frame ../x 1 384 340',
      'stats 24 11.2',
      '',
    ]) {
      expect(readOutput('', `${line}\n`).frame).toBe(undefined)
    }
  })

  test('a line that never ends is not kept', () => {
    expect(readOutput('x'.repeat(5000), 'y'.repeat(5000)).rest).toBe('')
  })
})

describe('power', () => {
  const calm = { mood: 'idle', quietMs: 0, focus: 'focused', battery: false, still: false } as const

  test('30 while something happens, 15 when idle', () => {
    for (const mood of ['thinking', 'working', 'worry', 'happy'] as const) {
      expect(planFor({ ...calm, mood })).toEqual({ mood, fps: 30, budget: POWER.mainsBudgetMs, paused: false })
    }
    expect(planFor(calm).fps).toBe(15)
  })

  test('idle for 45 s pauses; a mood that lasts never does', () => {
    expect(planFor({ ...calm, quietMs: 44_999 }).paused).toBe(false)
    expect(planFor({ ...calm, quietMs: 45_000 }).paused).toBe(true)
    expect(planFor({ ...calm, mood: 'thinking', quietMs: 600_000 }).paused).toBe(false)
  })

  test('a question gets 30 at first, then what idle gets: 15, and rest', () => {
    const asked = { ...calm, mood: 'waiting' } as const
    expect(planFor(asked)).toEqual({ mood: 'waiting', fps: 30, budget: POWER.mainsBudgetMs, paused: false })
    expect(planFor({ ...asked, quietMs: 4999 }).fps).toBe(30)
    expect(planFor({ ...asked, quietMs: 5000 })).toMatchObject({ fps: 15, paused: false })
    expect(planFor({ ...asked, quietMs: 44_999 }).paused).toBe(false)
    expect(planFor({ ...asked, quietMs: 45_000 }).paused).toBe(true)
    expect(planFor({ ...asked, focus: 'blurred', quietMs: 20_000 })).toMatchObject({ fps: 10, paused: true })
  })

  test('a blurred window gets 10, and pauses after 20 s of idle', () => {
    const away = { ...calm, focus: 'blurred' } as const
    expect(planFor({ ...away, mood: 'working' })).toMatchObject({ fps: 10, paused: false })
    expect(planFor({ ...away, mood: 'working', quietMs: 60_000 }).paused).toBe(false)
    expect(planFor({ ...away, quietMs: 19_999 }).paused).toBe(false)
    expect(planFor({ ...away, quietMs: 20_000 }).paused).toBe(true)
  })

  test('a terminal that does not tell its focus counts as focused', () => {
    expect(planFor({ ...calm, mood: 'working', focus: 'unknown' }).fps).toBe(30)
  })

  test('on battery at most 15, with less GPU time', () => {
    expect(planFor({ ...calm, mood: 'working', battery: true })).toMatchObject({ fps: 15, budget: 8 })
    expect(planFor({ ...calm, mood: 'working', battery: true, focus: 'blurred' }).fps).toBe(10)
  })

  test('with less motion every mood stops once he has settled into it', () => {
    const still = { ...calm, mood: 'working', still: true } as const
    expect(planFor(still).paused).toBe(false)
    expect(planFor({ ...still, quietMs: STILL_SETTLE_MS }).paused).toBe(false) // the frame is shown from here on
    expect(planFor({ ...still, quietMs: STILL_SETTLE_MS * 2 }).paused).toBe(true)
  })

  test('the battery is read off what pmset says', () => {
    expect(isOnBattery("Now drawing from 'Battery Power'\n -InternalBattery-0")).toBe(true)
    expect(isOnBattery("Now drawing from 'AC Power'\n -InternalBattery-0")).toBe(false)
    expect(isOnBattery('')).toBe(false)
  })
})

describe('commands', () => {
  const before: Plan & { width: number; height: number } = {
    mood: 'idle', fps: 15, budget: 12, paused: false, width: 384, height: 340,
  }

  test('only what changed is said', () => {
    expect(commandsFor(before, before)).toBe('')
    expect(commandsFor(before, { ...before, mood: 'working', fps: 30 })).toBe('mood working\nfps 30\n')
    expect(commandsFor(before, { ...before, width: 200, height: 180 })).toBe('size 200 180\n')
    expect(commandsFor(before, { ...before, budget: 8 })).toBe('budget 8\n')
  })

  test('the pause comes last, and waking up first', () => {
    expect(commandsFor(before, { ...before, fps: 10, paused: true })).toBe('fps 10\npause\n')
    expect(commandsFor({ ...before, paused: true }, { ...before, mood: 'happy' })).toBe('resume\nmood happy\n')
  })

  test('a size that changes while he rests is passed on, and does not wake him', () => {
    const resting = { ...before, paused: true }
    expect(commandsFor(resting, { ...resting, width: 200, height: 180 })).toBe('size 200 180\n')
  })
})

describe('restarts', () => {
  test('three in five minutes, not a fourth', () => {
    expect(mayRestart([0, 1000, 2000], 2000)).toBe(true)
    expect(mayRestart([0, 1000, 2000, 3000], 3000)).toBe(false)
  })

  test('old crashes are forgotten', () => {
    expect(mayRestart([0, 1000, 2000, RESTARTS.windowMs + 1500], RESTARTS.windowMs + 1500)).toBe(true)
  })
})

describe('the size of the picture', () => {
  test('is the box in the pixels of the terminal', () => {
    expect(pictureSize({ columns: 24, rows: 10 }, { width: 16, height: 34 })).toEqual({ width: 384, height: 340 })
    expect(pictureSize({ columns: 12, rows: 5 }, { width: 16, height: 34 })).toEqual({ width: 192, height: 170 })
  })

  test('has a default where the terminal does not say, or says nonsense', () => {
    for (const cell of [undefined, { width: 0, height: 34 }, { width: Number.NaN, height: 34 }]) {
      expect(pictureSize({ columns: 24, rows: 10 }, cell)).toEqual({ width: 384, height: 340 })
    }
  })

  test('stays within what the helper takes, in the same shape', () => {
    const big = pictureSize({ columns: 24, rows: 10 }, { width: 80, height: 170 })
    expect(big.width * big.height).toBeLessThanOrEqual(640 * 640)
    expect(Math.abs(big.width / big.height - 1920 / 1700)).toBeLessThan(0.01)
    expect(pictureSize({ columns: 1, rows: 1 }, { width: 8, height: 16 })).toEqual({ width: 64, height: 64 })
  })
})

test('only a plain yes, or nothing, turns the live Rocky on', () => {
  expect([undefined, true].map(isLiveOn)).toEqual([true, true])
  expect([false, 'false', 'true', 0, 1, null, ''].map(isLiveOn)).toEqual(Array(7).fill(false))
})

test('a build that was ended from outside says nothing about the sources', () => {
  const signal = 'error: compile command failed due to signal 15 (use -v to see invocation)'
  expect(isSourcesFault(1, 'error: cannot find x in scope')).toBe(true)
  expect(isSourcesFault(undefined, '')).toBe(true) // it took too long
  expect([isSourcesFault(1, signal), isSourcesFault(null, ''), isSourcesFault(143, '')]).toEqual([false, false, false])
})

describe('files', () => {
  test('the build has a new name when a source changes, is added or is renamed', () => {
    const a: [string, string][] = [['a.swift', 'one'], ['b.swift', 'two']]
    const key = buildKey(a)
    expect(key).toMatch(/^[0-9a-f]{16}$/)
    expect(buildKey([...a].reverse())).toBe(key)
    expect(buildKey([['a.swift', 'one'], ['b.swift', 'twO']])).not.toBe(key)
    expect(buildKey([['a.swift', 'one'], ['c.swift', 'two']])).not.toBe(key)
    expect(buildKey([...a, ['c.swift', '']])).not.toBe(key)
    expect(buildKey([['a.swift', 'on'], ['b.swift', 'etwo']])).not.toBe(key)
  })

  test('only folders of processes that are gone are swept', () => {
    const entry = (name: string, kind = 'dir') => ({ name, kind })
    const entries = [entry('10'), entry('20'), entry('30'), entry('40', 'file'), entry('notes'), entry('0x50')]
    expect(deadFolders(entries, '10', new Set(['20']))).toEqual(['30'])
  })
})

// ---- the helper, with a fake one in its place -------------------------------------

const HOME = '/Users/test'
const DATA = '/data/rocky-buddy'
const SESSION = { cwd: `${HOME}/Projects/personal/eridian`, surface: 'terminal', isInteractive: true } as const
const PANE = {
  plugin: 'rocky-buddy',
  component: 'Pane',
  requestId: 'rocky',
  surface: 'terminal',
  props: {
    title: 'Rocky', isFocused: false, bodyColumns: 40, placement: 'dock', scroll: { offset: 0, bodyRows: 13 }, view: {},
  },
} as const

type Piece = { stream: 'stdout' | 'stderr'; text: string } | { exit: { code: number | null; signal: null } }

// One started helper: what it was told, and what it prints.
const fakeHelper = (argv: readonly string[]) => {
  const waiting: Piece[] = []
  let wake = () => {}
  const child = {
    argv,
    told: [] as string[],
    isOver: false,
    say(piece: Piece) {
      waiting.push(piece)
      wake()
    },
    frame(n: number) {
      child.say({ stream: 'stdout', text: `frame ${n % 6} ${n} 384 340\n` })
    },
    exit(code: number | null) {
      child.isOver = true
      child.say({ exit: { code, signal: null } })
    },
    async read() {
      while (waiting.length === 0) await new Promise<void>(resolve => (wake = resolve))
      return waiting.shift()
    },
  }
  return child
}

type Drawn = { unmount: () => Promise<void>; find: (query: { type: string }) => Promise<unknown> }
type Options = {
  sysname?: string
  tools?: number
  build?: number
  motion?: boolean
  /** Files in the data folder, with their age in days. */
  files?: Record<string, number>
  /** Frame folders, by process id, and which of the processes `ps` lists. */
  folders?: string[]
  alive?: string[]
  /** What a build that fails says. */
  complaint?: string
  /** The look for the tools, the size of a cell, the start of the build, its work, or the start of the helper waits. */
  toolsWait?: Promise<void>
  cellWaits?: Promise<void>
  builderWaits?: Promise<void>
  buildWaits?: Promise<void>
  openWaits?: Promise<void>
  focus?: string
  cell?: { width: number; height: number }
}
const NOW = 1_000_000_000
const DAY = 24 * 60 * 60_000

const setUp = (on: On, options: Options = {}) => {
  const files = new Map(Object.entries(options.files ?? {}).map(([name, days]) => [`${DATA}/${name}`, NOW - days * DAY]))
  const seen = {
    cwd: SESSION.cwd as string,
    session: 's1',
    /** The nth look at the directory from now on waits. */
    holds: undefined as { nth: number; until: Promise<void> } | undefined,
    isPipeBroken: false,
    isCellSlow: false,
    battery: 'AC',
    source: 'source',
    files,
    written: [] as string[],
    names: () => [...files.keys()].map(path => path.slice(DATA.length + 1)).sort(),
    /** Every program that was started, and the commands of those with a clean environment. */
    ran: [] as string[],
    clean: [] as (readonly string[])[],
    builds: [] as ReturnType<typeof fakeHelper>[],
    helpers: [] as ReturnType<typeof fakeHelper>[],
    pictures: [] as string[],
    removed: [] as string[],
    log: [] as string[],
    opened: 0,
    refusal: undefined as string | undefined,
    pngRefusal: undefined as string | undefined,
    finishCell: () => {},
    onMkdir: undefined as (() => Promise<void>) | undefined,
    clock: mock.clock(on, { now: NOW }),
    helper: () => seen.helpers[seen.helpers.length - 1] as ReturnType<typeof fakeHelper>,
    running: () => seen.helpers.filter(helper => !helper.isOver).length,
  }
  mock.env(on, { HOME, TMPDIR: '/tmp/test', SECRET: 'token', PATH: '/evil/bin' })
  const answer = (value: unknown) => ({ value }) as never
  // The command behind `/usr/bin/env -i NAME=value ...`.
  const bare = (argv: readonly string[]) => {
    if (argv[0] !== '/usr/bin/env') return argv
    seen.clean.push(argv)
    return argv.slice(argv.findIndex((word, i) => i > 1 && !word.includes('=')))
  }
  on('state.get', { plugin: 'engine', key: 'focus' }, () => answer({ value: options.focus, version: 1 }))
  on('state.get', { plugin: 'engine', key: 'cellPixels' }, async () => {
    if (seen.isCellSlow) await options.cellWaits
    return answer({ value: options.cell, version: 1 })
  })
  on('session.cwd', async () => {
    if (seen.holds && --seen.holds.nth === 0) await seen.holds.until
    return answer(seen.cwd)
  })
  on('session.id', () => answer(seen.session))
  on('session.info', () => answer({ state: { status: 'busy' } }) as never)
  on('session.state', (_, e) => ({ status: e.status }))
  on('session.machine', () =>
    answer({ sysname: options.sysname ?? 'Darwin', machine: 'arm64', release: '27', packageManagers: [], runtimes: [] }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('session.end', (_, e) => ({ sessionId: e.sessionId }) as never)
  on('turn.start', () => ({ turnId: 't1' }))
  on('tool.call', () => ({ result: {} }) as never)
  on('tool.register', () => answer({ tool: 'mcp__rocky-buddy__rocky_mood' }))
  on('command.register', () => answer({ command: 'rocky' }))
  on('settings.read', () => answer({ prefersReducedMotion: options.motion ?? false }))
  on('ui.log', (_, e) => {
    seen.log.push(e.text)
    return answer(undefined)
  })
  on('ui.open', () => {
    seen.opened++
    return answer({ isPlaced: true })
  })
  on('ui.close', () => answer(undefined))
  on('ui.blit', (_, e) => {
    const { source } = e as { source: { file: string } }
    seen.pictures.push(source.file)
    const deny = source.file.endsWith('.png') ? seen.pngRefusal : seen.refusal
    return answer(deny === undefined ? {} : { deny })
  })
  on('fs.exists', (_, e) => answer(files.has(e.path)))
  on('fs.stat', (_, e) => {
    const mtimeMs = files.get(e.path)
    if (mtimeMs === undefined) throw new Error('ENOENT')
    return answer({ kind: 'file', size: 1, mtimeMs })
  })
  on('fs.write', async (_, e) => {
    files.set(e.path, NOW)
    seen.written.push(e.text)
    return answer(undefined)
  })
  on('fs.rename', (_, e) => {
    files.delete(e.from)
    files.set(e.to, NOW)
    return answer(undefined)
  })
  on('fs.list', (_, e) => {
    const entry = (name: string, kind: string, mtimeMs = 0) => ({ name, kind, size: 1, mtimeMs, isLink: false })
    if (e.path?.endsWith('/renderer')) return answer([entry('main.swift', 'file'), entry('build.sh', 'file')])
    if (e.path?.endsWith('/frames')) return answer((options.folders ?? []).map(name => entry(name, 'dir')))
    if (e.path === DATA) return answer(seen.names().map(name => entry(name, 'file', files.get(`${DATA}/${name}`))))
    return answer([entry('0.rgba', 'file'), entry('notes', 'file')])
  })
  on('fs.read', () => answer(seen.source))
  on('fs.remove', (_, e) => {
    seen.removed.push(e.path)
    files.delete(e.path)
    return answer(undefined)
  })
  on('process.hookEnv', () => answer({ CLAUDE_PLUGIN_DATA: DATA, CLAUDE_PID: '77' }))
  on('process.run', async (_, e) => {
    const name = bare(e.argv)[0]?.split('/').pop() ?? ''
    seen.ran.push(name)
    if (name === 'xcode-select') await options.toolsWait
    if (name === 'mkdir') await seen.onMkdir?.()
    const stdout =
      name === 'pmset' ? `Now drawing from '${seen.battery} Power'` : name === 'ps' ? (options.alive ?? ['77']).join('\n') : ''
    const exitCode = name === 'xcode-select' ? (options.tools ?? 0) : 0
    return answer({ exitCode, stdout, stderr: '', isStdoutTruncated: false, isStderrTruncated: false })
  })
  let latest: ReturnType<typeof fakeHelper>
  on('process.open', async (_, e) => {
    const argv = bare(e.argv)
    const child = fakeHelper(argv)
    if (argv[0] === '/bin/bash') {
      seen.ran.push('bash')
      await options.builderWaits
      seen.builds.push(child)
      const draft = argv[2] ?? ''
      files.set(`${draft}.new.5`, NOW)
      void Promise.resolve(options.buildWaits).then(() => {
        if (child.isOver) return
        files.delete(`${draft}.new.5`)
        if (!options.build) files.set(draft, NOW)
        if (options.complaint) child.say({ stream: 'stderr', text: options.complaint })
        child.exit(options.build ?? 0)
      })
    } else {
      await options.openWaits
      seen.helpers.push(child)
    }
    latest = child
    return answer({ pid: 5 })
  })
  // The engine makes the tokens: each new one belongs to the child started last.
  const owners = new Map<string, ReturnType<typeof fakeHelper>>()
  const byToken = (token: unknown) => {
    const name = JSON.stringify(token)
    const owner = owners.get(name) ?? latest
    owners.set(name, owner)
    return owner
  }
  on('process.read', async (_, e) => {
    const piece = await byToken(e.token).read()
    if (seen.isPipeBroken) throw new Error('the pipe broke')
    return answer(piece)
  })
  on('process.send', (_, e) => {
    const helper = byToken(e.token)
    helper.told.push(...e.text.split('\n').filter(line => line !== ''))
    if (e.text === 'quit\n') helper.exit(0)
    return answer(undefined)
  })
  on('process.close', (_, e) => {
    const child = byToken(e.token)
    if (!child.isOver) child.exit(null)
    return answer(undefined)
  })
  return seen
}

const settle = async () => {
  const later = (globalThis as { setTimeout?: (fn: () => void, ms: number) => unknown }).setTimeout
  for (let i = 0; i < 12; i++) await new Promise<void>(resolve => (later ? later(resolve, 0) : resolve()))
}

// A session whose pane is drawn, with a helper that has shown its first frame.
const open = async ($: Engine, seen: ReturnType<typeof setUp>) => {
  await $.session.start(SESSION)
  const ui = await $.ui.mount(PANE)
  await settle()
  if (seen.helpers.length > 0) {
    seen.helper().frame(0)
    await settle()
  }
  // The pane is drawn again with every stamp, as in a terminal.
  const pass = async (ms: number) => {
    for (let gone = 0; gone < ms; gone += 415) {
      await seen.clock.advance(415)
      await settle()
    }
  }
  await pass(415)
  const source = async () => ((await ui.find({ type: 'Image' })) as { props?: { source?: { file?: string } } })?.props?.source?.file
  return { ui, pass, source }
}
const isLive = (file: string | undefined) => file?.startsWith(`${DATA}/frames/77/`)

test('the pane shows the built-in picture until the first live frame, then that', async ($, on) => {
  const seen = setUp(on)
  await $.session.start(SESSION)
  const ui = await $.ui.mount(PANE)
  await settle()
  const file = async () => ((await ui.find({ type: 'Image' })) as { props?: { source?: { file?: string } } })?.props?.source?.file
  expect(seen.helpers).toHaveLength(1)
  expect(await file()).toMatch(/idle-\d\d\.png$/)

  seen.helper().frame(0)
  await settle()
  await seen.clock.advance(415)
  await settle()
  expect(await file()).toBe(`${DATA}/frames/77/0.rgba`)
})

test('it is built once, only with the developer tools, and older builds go', async ($, on) => {
  const files = { 'renderer-old': 2, 'renderer-old.9.new.10': 2, 'renderer-fresh': 0.5, notes: 9 }
  const seen = setUp(on, { files })
  await open($, seen)
  expect(seen.ran.indexOf('xcode-select')).toBeLessThan(seen.ran.indexOf('bash'))
  expect(seen.ran.filter(name => name === 'bash')).toHaveLength(1)
  expect(seen.helper().argv[0]).toMatch(/^\/data\/rocky-buddy\/renderer-[0-9a-f]{16}$/)
  expect(seen.names().filter(name => !/^renderer-[0-9a-f]{16}$/.test(name))).toEqual(['notes', 'renderer-fresh'])

  // Closed and opened again: the build is still there.
  await $.command.run({ command: 'rocky', args: 'close' } as never)
  await $.command.run({ command: 'rocky', args: '' } as never)
  await seen.clock.advance(415)
  await settle()
  expect(seen.helpers).toHaveLength(2)
  expect(seen.ran.filter(name => name === 'bash')).toHaveLength(1)
})

for (const [what, options] of [
  ['without the developer tools nothing is built', { tools: 2 }],
  ['a build that fails is not tried again', { build: 1 }],
  ['no other computer gets a helper', { sysname: 'Linux' }],
] as const) {
  test(`${what}, and the built-in pictures stay`, async ($, on) => {
    const seen = setUp(on, options)
    const { pass, source } = await open($, seen)
    await pass(5000)
    expect(seen.helpers).toHaveLength(0)
    expect(seen.ran.filter(name => name === 'bash')).toHaveLength('build' in options ? 1 : 0)
    expect(await source()).toMatch(/\.png$/)
  })
}

test('the bubble and the helper have the same mood, and no built-in picture comes between', async ($, on) => {
  const seen = setUp(on)
  const { ui, pass } = await open($, seen)
  seen.pictures.length = 0
  await $.turn.start({ text: 'go', turnId: 't1' })
  await settle()
  expect(await ui.find({ type: 'Text', text: /hmm hmm hmm/ })).toBeTruthy()
  expect(seen.helper().told.slice(-2)).toEqual(['mood thinking', 'fps 30'])

  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await settle()
  expect(await ui.find({ type: 'Text', text: /run run: ls/ })).toBeTruthy() // looking draws it again
  expect(seen.helper().told.slice(-1)).toEqual(['mood working'])
  await pass(21_000) // the mood runs out, though nothing wrote that
  expect(await ui.find({ type: 'Text', text: /run run: ls/ })).toBeTruthy() // his words stay while the turn runs
  expect(seen.helper().told.slice(-2)).toEqual(['mood idle', 'fps 15'])
  expect(seen.pictures.filter(file => file.endsWith('.png'))).toEqual([])
})

test('it rests after 45 s of idle and wakes at once', async ($, on) => {
  const seen = setUp(on)
  const { ui, pass } = await open($, seen)
  await pass(43_000)
  expect(seen.helper().told).not.toContain('pause')
  await pass(4000)
  expect(seen.helper().told.slice(-1)).toEqual(['pause'])
  await $.turn.start({ text: 'go', turnId: 't1' })
  await settle()
  await ui.find({ type: 'Image' }) // looking draws it again
  expect(seen.helper().told.slice(-3)).toEqual(['resume', 'mood thinking', 'fps 30'])
})

test('a question left open rests, whatever goes on beneath it, and the answer wakes him', async ($, on) => {
  const seen = setUp(on)
  const { ui, pass } = await open($, seen)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'pwd' })
  await $.session.state({ status: 'waiting', waitingFor: 'permission prompt' })
  await settle()
  await ui.find({ type: 'Image' }) // looking draws it again
  expect(seen.helper().told.slice(-2)).toEqual(['mood waiting', 'fps 30'])
  await pass(20_000)
  expect(seen.helper().told.slice(-1)).toEqual(['fps 15'])
  await $.tool.call({ tool: 'Bash', command: 'ls', agentId: 'a1' })
  await pass(27_000)
  expect(seen.helper().told.slice(-1)).toEqual(['pause'])

  await $.session.state({ status: 'busy' })
  await settle()
  await ui.find({ type: 'Image' })
  expect(seen.helper().told.slice(-3)).toEqual(['resume', 'mood working', 'fps 30'])
})

test('a write that changes nothing to be seen does not wake him', async ($, on) => {
  const seen = setUp(on)
  const { ui, pass } = await open($, seen)
  await pass(47_000)
  expect(seen.helper().told.slice(-1)).toEqual(['pause'])
  await $.tool.call({ tool: 'mcp__rocky-buddy__rocky_mood', mood: 'idle', line: '' } as never)
  await settle()
  await ui.find({ type: 'Image' })
  await pass(415)
  expect(seen.helper().told.slice(-1)).toEqual(['pause'])
})

test('on battery it slows down; that is looked up once a minute, and not while it rests', { timeoutMs: 20_000 }, async ($, on) => {
  const seen = setUp(on)
  const { pass } = await open($, seen)
  const looks = () => seen.ran.filter(name => name === 'pmset').length
  expect(looks()).toBe(1)
  seen.battery = 'Battery'
  for (let i = 0; i < 3; i++) {
    await $.tool.call({ tool: 'Bash', command: 'ls' })
    await pass(19_000)
  }
  expect(looks()).toBe(1)
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  await pass(5000)
  expect(looks()).toBe(2)
  expect(seen.helper().told.slice(-2)).toEqual(['fps 15', 'budget 8'])
  await pass(66_000) // idle, and then at rest
  expect(seen.helper().told.slice(-1)).toEqual(['pause'])
  const before = looks()
  await pass(65_000)
  expect(looks()).toBe(before)
})

// The kit cannot raise the person's own close. That goes the same way as this command, which is also the way
// out where the mouse is not heard.
test('closed by the person: the helper ends, and nothing brings either back but /rocky', async ($, on) => {
  const seen = setUp(on)
  const { ui, pass } = await open($, seen)
  await $.command.run({ command: 'rocky', args: 'close' } as never)
  await ui.unmount()
  await settle()
  expect(seen.running()).toBe(0)
  expect(seen.removed).toContain(`${DATA}/frames/77`)

  const opened = seen.opened
  await $.turn.start({ text: 'go', turnId: 't1' })
  await $.tool.call({ tool: 'Bash', command: 'ls' })
  // Sent away and back, which opens a pane that Rocky himself closed.
  seen.cwd = `${HOME}/Projects/work/x`
  await $.turn.start({ text: 'go', turnId: 't2' })
  seen.cwd = SESSION.cwd
  await $.turn.start({ text: 'go', turnId: 't3' })
  await $.session.start(SESSION) // a reload: the same session
  await pass(3000)
  expect(seen.opened).toBe(opened)
  expect(seen.helpers).toHaveLength(1)

  await $.command.run({ command: 'rocky', args: '' } as never)
  expect(seen.opened).toBe(opened + 1)
})

test('no pane, no helper: one that is not drawn any more ends', async ($, on) => {
  const seen = setUp(on)
  const { ui, pass } = await open($, seen)
  await ui.unmount()
  await pass(3000)
  expect(seen.running()).toBe(0)
})

const later = () => {
  let go = () => {}
  const promise = new Promise<void>(resolve => (go = resolve))
  return { promise, go: () => go() }
}
const redraw = async (seen: ReturnType<typeof setUp>, ui: { find: (query: { type: string }) => Promise<unknown> }) => {
  await seen.clock.advance(415)
  await ui.find({ type: 'Image' }) // looking draws it again
  await settle()
}

for (const [what, leave] of [
  ['closed', ($: Engine) => $.command.run({ command: 'rocky', args: 'close' } as never)],
  ['sent away', ($: Engine, seen: ReturnType<typeof setUp>) => {
    seen.cwd = `${HOME}/Projects/work/x`
    return $.turn.start({ text: 'go', turnId: 't1' })
  }],
  ['the session over', ($: Engine) => $.session.end({ reason: 'other', sessionId: 's1', resume: 's1' } as never)],
] as const) {
  test(`${what} during the build: the build ends and leaves nothing`, async ($, on) => {
    const { promise, go } = later()
    const seen = setUp(on, { buildWaits: promise })
    await $.session.start(SESSION)
    await $.ui.mount(PANE)
    await settle()
    expect(seen.builds.map(build => build.isOver)).toEqual([false])
    await leave($, seen)
    await settle()
    expect(seen.builds.map(build => build.isOver)).toEqual([true])
    go()
    await settle()
    expect(seen.names()).toEqual([]) // no note of a failure either
    expect(seen.helpers).toHaveLength(0)
  })
}

test('closed during the build and opened again: another build, and a helper', async ($, on) => {
  const { promise, go } = later()
  const seen = setUp(on, { buildWaits: promise })
  await $.session.start(SESSION)
  const ui = await $.ui.mount(PANE)
  await settle()
  await $.command.run({ command: 'rocky', args: 'close' } as never)
  await settle()
  go()
  await $.command.run({ command: 'rocky', args: '' } as never)
  await redraw(seen, ui)
  expect(seen.builds).toHaveLength(2)
  expect(seen.running()).toBe(1)
})

test('a move into a work folder during the build is seen before the helper starts', async ($, on) => {
  const { promise, go } = later()
  const seen = setUp(on, { buildWaits: promise })
  await $.session.start(SESSION)
  await $.ui.mount(PANE)
  await settle()
  seen.cwd = `${HOME}/Projects/work/x` // and no stamp or turn has noticed yet
  go()
  await settle()
  expect(seen.names()).toHaveLength(1) // it was built
  expect(seen.helpers).toHaveLength(0)
})

test('a helper that was still opening when the pane closed ends at once', async ($, on) => {
  const { promise, go } = later()
  const seen = setUp(on, { openWaits: promise })
  await $.session.start(SESSION)
  await $.ui.mount(PANE)
  await settle()
  await $.command.run({ command: 'rocky', args: 'close' } as never)
  go()
  await settle()
  expect(seen.helpers).toHaveLength(1)
  expect(seen.running()).toBe(0)
})

test('a draw that comes while the pane closes starts nothing', async ($, on) => {
  const seen = setUp(on)
  const { ui, pass } = await open($, seen)
  await $.command.run({ command: 'rocky', args: 'close' } as never)
  // The kit leaves the pane mounted, so a new mood draws it once more.
  await $.turn.start({ text: 'go', turnId: 't1' })
  expect(await ui.find({ type: 'Text', text: /hmm hmm hmm/ })).toBeTruthy()
  await pass(830)
  expect(seen.helpers).toHaveLength(1)
  expect(seen.running()).toBe(0)
})

// A session whose pane closes or ends while the tools are looked for; then the look is over.
for (const [what, leave] of [
  ['a pane that is not drawn any more', async (_: Engine, seen: ReturnType<typeof setUp>, ui: Drawn) => {
    await ui.unmount()
    for (let gone = 0; gone < 3000; gone += 415) {
      await seen.clock.advance(415)
      await settle()
    }
  }],
  ['a session that is over, though drawn once more', async ($: Engine, _: ReturnType<typeof setUp>, ui: Drawn) => {
    await $.session.end({ reason: 'other', sessionId: 's1', resume: 's1' } as never)
    await $.turn.start({ text: 'go', turnId: 't1' })
    await ui.find({ type: 'Image' })
  }],
  ['a draw that was under way when the person closed the pane', async ($: Engine, seen: ReturnType<typeof setUp>, ui: Drawn) => {
    seen.isCellSlow = true
    await $.turn.start({ text: 'go', turnId: 't1' })
    const drawing = ui.find({ type: 'Image' })
    await settle()
    await $.command.run({ command: 'rocky', args: 'close' } as never)
    seen.finishCell()
    await drawing
  }],
] as const) {
  test(`${what} starts no build`, async ($, on) => {
    const tools = later()
    const cell = later()
    const seen = setUp(on, { toolsWait: tools.promise, cellWaits: cell.promise })
    seen.finishCell = cell.go
    await $.session.start(SESSION)
    const ui = await $.ui.mount(PANE)
    await settle()
    expect(seen.ran.slice(-1)).toEqual(['xcode-select'])
    await leave($, seen, ui)
    tools.go()
    await settle()
    expect(seen.builds).toHaveLength(0)
    expect(seen.helpers).toHaveLength(0)
  })
}

test('a session that ends while a built helper is about to start gets none', async ($, on) => {
  const { promise, go } = later()
  const seen = setUp(on, { buildWaits: promise })
  await $.session.start(SESSION)
  const ui = await $.ui.mount(PANE)
  await settle()
  seen.onMkdir = async () => {
    await $.session.end({ reason: 'other', sessionId: 's1', resume: 's1' } as never)
    await $.turn.start({ text: 'go', turnId: 't1' })
    await ui.find({ type: 'Image' })
  }
  go()
  await settle()
  await settle()
  expect(seen.ran).toContain('mkdir')
  expect(seen.helpers).toHaveLength(0)
})

test('a build that was still starting when the pane closed ends at once', async ($, on) => {
  const starts = later()
  const seen = setUp(on, { builderWaits: starts.promise, buildWaits: later().promise })
  await $.session.start(SESSION)
  await $.ui.mount(PANE)
  await settle()
  await $.command.run({ command: 'rocky', args: 'close' } as never)
  starts.go()
  await settle()
  expect(seen.builds.map(build => build.isOver)).toEqual([true])
  expect(seen.names()).toEqual([])
})

test('a build that takes too long is ended, and the note says so', { timeoutMs: 60_000 }, async ($, on) => {
  const seen = setUp(on, { buildWaits: later().promise })
  seen.pngRefusal = 'not mounted' // slows the ticker, and with it this test
  await $.session.start(SESSION)
  const ui = await $.ui.mount(PANE)
  await settle()
  for (let gone = 0; gone < 5 * 60_000; gone += 1660) {
    expect(seen.builds.map(build => build.isOver)).toEqual([false])
    await seen.clock.advance(1660)
    await ui.find({ type: 'Image' }) // looking draws it again
    await Promise.resolve()
  }
  await settle()
  expect(seen.builds.map(build => build.isOver)).toEqual([true])
  expect(seen.names()).toEqual([expect.stringMatching(/^renderer-[0-9a-f]{16}\.failed$/)])
  expect(seen.written).toEqual(['took too long\n'])
})

test('a compiler that was killed leaves no note', async ($, on) => {
  const complaint = `${'swift-frontend -c '.repeat(400)}\nerror: compile command failed due to signal 9 (use -v to see invocation)\n`
  const seen = setUp(on, { build: 1, complaint })
  await open($, seen)
  expect(seen.builds).toHaveLength(1)
  expect(seen.names()).toEqual([])
  expect(seen.log.join()).toContain('due to signal 9')
})

test('the program in use stays, however old it is', async ($, on) => {
  const program = `renderer-${buildKey([['main.swift', 'source'], ['build.sh', 'source']])}`
  const seen = setUp(on, { files: { [program]: 30, 'renderer-old': 30 } })
  await open($, seen)
  expect(seen.names()).toEqual([program])
  expect(seen.builds).toHaveLength(0)
  expect(seen.running()).toBe(1)
})

test('with less motion the ticker, too, sends one picture per mood', async ($, on) => {
  const seen = setUp(on, { motion: true, sysname: 'Linux' })
  const { pass } = await open($, seen)
  seen.pictures.length = 0
  await pass(2000)
  expect(seen.pictures.length).toBeGreaterThan(5)
  expect(seen.pictures.filter(file => !file.endsWith('/idle-00.png'))).toEqual([])
})

test('a failed build is tried again after a day, and not before', async ($, on) => {
  const seen = setUp(on, { build: 1 })
  const { ui: first } = await open($, seen)
  await first.unmount()
  const [failure = ''] = seen.names()
  expect(failure).toMatch(/^renderer-[0-9a-f]{16}\.failed$/)
  expect(seen.builds).toHaveLength(1)
  const again = async () => {
    await $.session.start(SESSION) // a new session may try again
    const ui = await $.ui.mount(PANE)
    await redraw(seen, ui)
    await ui.unmount()
  }
  await again()
  expect(seen.builds).toHaveLength(1)
  seen.files.set(`${DATA}/${failure}`, NOW - 1.1 * DAY)
  await again()
  expect(seen.builds).toHaveLength(2)
})

test('sources that change during the build: the program is dropped', async ($, on) => {
  const { promise, go } = later()
  const seen = setUp(on, { buildWaits: promise })
  await $.session.start(SESSION)
  const ui = await $.ui.mount(PANE)
  await settle()
  seen.source = 'changed'
  go()
  await settle()
  expect(seen.names()).toEqual([])
  expect(seen.helpers).toHaveLength(0)
  await redraw(seen, ui) // the next draw builds the new ones
  expect(seen.builds).toHaveLength(2)
  expect(seen.running()).toBe(1)
})

test('the tools, the build and the helper see nothing of the session environment', async ($, on) => {
  const seen = setUp(on)
  await open($, seen)
  expect(seen.clean.map(argv => argv.slice(0, argv.findIndex((word, i) => i > 1 && !word.includes('=')) + 1))).toEqual([
    ['/usr/bin/env', '-i', '/usr/bin/xcode-select'],
    ['/usr/bin/env', '-i', `HOME=${HOME}`, 'TMPDIR=/tmp/test', 'PATH=/usr/bin:/bin', '/bin/bash'],
    ['/usr/bin/env', '-i', seen.helper().argv[0]],
  ])
})

test('the helper hears of the focus, the size of a cell and a pane that changes', async ($, on) => {
  const seen = setUp(on, { focus: 'blurred', cell: { width: 8, height: 17 } })
  const { ui } = await open($, seen)
  const { argv } = seen.helper()
  expect(argv.slice(argv.indexOf('--width'), argv.indexOf('--fps'))).toEqual(['--width', '192', '--height', '170'])
  expect(seen.helper().told.slice(-1)).toEqual(['fps 10'])
  await ui.unmount()
  await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns: 12 } })
  await settle()
  expect(seen.helper().told.slice(-2)).toEqual(['fps 10', 'size 96 85'])
})

test('a new session id is noted while the pane is closed, so a reload keeps it closed', async ($, on) => {
  const seen = setUp(on)
  await open($, seen)
  await $.command.run({ command: 'rocky', args: 'close' } as never)
  const opened = seen.opened
  seen.session = 's2' // a /clear
  await $.turn.start({ text: 'go', turnId: 't1' })
  await settle()
  await $.session.start(SESSION) // a reload
  expect(seen.opened).toBe(opened)
})

test('a helper that cannot be read any more is ended, not forgotten', async ($, on) => {
  const seen = setUp(on)
  const { pass } = await open($, seen)
  seen.isPipeBroken = true
  seen.helper().frame(1)
  await settle()
  expect(seen.helpers.map(helper => helper.isOver)).toEqual([true])
  expect(seen.log.join()).toContain('the helper ended (null) HooksError')
  seen.isPipeBroken = false
  await pass(830)
  expect(seen.helpers).toHaveLength(2)
})

test('a ticker that was starting while the pane closed does not start', async ($, on) => {
  const { promise, go } = later()
  const seen = setUp(on, { sysname: 'Linux' })
  const { pass } = await open($, seen)
  await $.command.run({ command: 'rocky', args: 'close' } as never)
  seen.holds = { nth: 3, until: promise } // the ticker's own look, the last thing before it starts
  const opening = $.command.run({ command: 'rocky', args: '' } as never)
  await settle()
  await $.command.run({ command: 'rocky', args: 'close' } as never)
  go()
  await opening
  seen.pictures.length = 0
  await pass(830)
  expect(seen.pictures).toEqual([])
})

test('each crash leaves a line in the debug log', async ($, on) => {
  const seen = setUp(on)
  await open($, seen)
  seen.helper().exit(1)
  await settle()
  expect(seen.log.filter(line => line.includes('the helper ended (1)'))).toHaveLength(1)
})

for (const [what, leave] of [
  ['a move into a work folder', async (_: Engine, seen: ReturnType<typeof setUp>) => void (seen.cwd = `${HOME}/Projects/work/x`)],
  ['the end of the session', ($: Engine) => $.session.end({ reason: 'other', sessionId: 's1', resume: 's1' } as never)],
] as const) {
  test(`${what} ends the helper, and there is no other`, async ($, on) => {
    const seen = setUp(on)
    const { pass } = await open($, seen)
    await leave($, seen)
    await pass(3000)
    expect(seen.running()).toBe(0)
    expect(seen.helpers).toHaveLength(1)
  })
}

test('a crash brings the built-in pictures and a new helper, three times', async ($, on) => {
  const seen = setUp(on)
  const { pass, source } = await open($, seen)
  for (let crash = 1; crash <= 4; crash++) {
    seen.helper().exit(1)
    await settle()
    await pass(830)
    expect(seen.helpers).toHaveLength(Math.min(crash + 1, 4))
  }
  await pass(5000)
  expect(seen.helpers).toHaveLength(4)
  expect(seen.running()).toBe(0)
  expect(await source()).toMatch(/\.png$/)
})

test('a GPU that cannot do it is not asked twice', async ($, on) => {
  const seen = setUp(on)
  const { pass } = await open($, seen)
  seen.helper().exit(3)
  await pass(3000)
  expect(seen.helpers).toHaveLength(1)
})

test('the first refusal only asks for patience; a lasting one ends the live pictures', async ($, on) => {
  const seen = setUp(on)
  seen.refusal = 'the terminal has not yet said whether it reads files on this machine; asked now, blit again'
  const { pass, source } = await open($, seen)
  for (let n = 1; n < 12; n++) {
    seen.helper().frame(n)
    await settle()
  }
  expect(await source()).toMatch(/\.png$/)
  expect(seen.running()).toBe(1)
  seen.refusal = undefined
  seen.helper().frame(12)
  await pass(415)
  expect(isLive(await source())).toBe(true)

  seen.refusal = 'a file this terminal cannot read'
  for (let n = 13; n < 22; n++) {
    seen.helper().frame(n)
    await settle()
  }
  await pass(1000)
  expect(seen.running()).toBe(0)
  expect(await source()).toMatch(/\.png$/)
})

test('with less motion one picture per mood is shown, then he stops', async ($, on) => {
  const seen = setUp(on, { motion: true })
  const { pass, source } = await open($, seen)
  const live = () => seen.pictures.filter(isLive).length
  expect(live()).toBe(0)
  await pass(1300)
  for (let n = 1; n < 5; n++) seen.helper().frame(n)
  await pass(1700)
  expect(live()).toBe(1)
  expect(isLive(await source())).toBe(true)
  expect(seen.helper().told.slice(-1)).toEqual(['pause'])

  await $.turn.start({ text: 'go', turnId: 't1' })
  await settle()
  seen.helper().frame(5)
  await settle()
  expect(live()).toBe(1) // on the way to the new pose
  await pass(1700)
  seen.helper().frame(6)
  await pass(1300)
  expect(live()).toBe(2)
  expect(seen.helper().told.slice(-1)).toEqual(['pause'])
})

for (const [what, alive, gone] of [
  ['of sessions that are gone are cleared', ['77', '34'], ['12']],
  ['stay when ps does not answer', [], []],
] as const) {
  test(`frame folders ${what}`, async ($, on) => {
    const seen = setUp(on, { folders: ['12', '34', '77'], alive: [...alive] })
    await open($, seen)
    expect(seen.removed.filter(path => /frames\/\d+$/.test(path))).toEqual(gone.map(pid => `${DATA}/frames/${pid}`))
  })
}

test('with the option off nothing is built, and old files go', { options: { live: false } }, async ($, on) => {
  const seen = setUp(on, { files: { 'renderer-old': 2 }, folders: ['12'], motion: true })
  const { pass, source } = await open($, seen)
  await pass(2000)
  expect(seen.ran).toEqual(['ps'])
  expect(seen.names()).toEqual([])
  expect(seen.removed).toContain(`${DATA}/frames/12`)
  expect(await source()).toMatch(/idle-00\.png$/) // still, as the setting asks
})

for (const motion of [false, true]) {
  test(`a terminal without pictures gets the ASCII figure, ${motion ? 'with less motion' : 'as ever'}`, async ($, on) => {
    const seen = setUp(on, { motion, sysname: 'Linux' })
    seen.pngRefusal = 'the Image draws its alt there'
    const { ui, pass } = await open($, seen)
    await pass(2000)
    expect(await ui.find({ type: 'Image' })).toBeFalsy()
  })
}

for (const reason of ['resume', 'clear'] as const) {
  test(`after a ${reason} the session goes on, and so does the live Rocky`, async ($, on) => {
    const seen = setUp(on)
    const { ui, pass, source } = await open($, seen)
    await $.session.end({ reason, sessionId: 's1', resume: 's1' } as never)
    await pass(830)
    expect(seen.running()).toBe(1)
    seen.helper().frame(1)
    await pass(830)
    expect(isLive(await source())).toBe(true)
    await ui.unmount()
  })
}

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
  lendLive,
  mayRestart,
  pictureSize,
  planFor,
  POWER,
  pulseLive,
  readOutput,
  renewLive,
  RESTARTS,
  STILL_SETTLE_MS,
  stopLive,
  wantLive,
} from './live'
import { register } from './register'
import type { LiveDollar, Plan } from './live'
import type { HelperMood } from '../types'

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
    for (const mood of ['thinking', 'working read', 'working search', 'working edit', 'working run', 'stumble', 'worry', 'nod', 'happy'] as const) {
      expect(planFor({ ...calm, mood })).toEqual({ mood, fps: 30, budget: POWER.budgetMs, paused: false })
    }
    expect(planFor(calm).fps).toBe(15)
  })

  test('idle for 45 s pauses, and so do done and stopped; a mood that lasts never does', () => {
    for (const mood of ['idle', 'done', 'stopped'] as const) {
      expect(planFor({ ...calm, mood })).toEqual({ mood, fps: 15, budget: POWER.budgetMs, paused: false })
      expect(planFor({ ...calm, mood, quietMs: 44_999 }).paused).toBe(false)
      expect(planFor({ ...calm, mood, quietMs: 45_000 }).paused).toBe(true)
    }
    expect(planFor({ ...calm, mood: 'thinking', quietMs: 600_000 }).paused).toBe(false)
  })

  test('a question gets 30 at first, then what idle gets: 15, and rest', () => {
    const asked = { ...calm, mood: 'waiting' } as const
    expect(planFor(asked)).toEqual({ mood: 'waiting', fps: 30, budget: POWER.budgetMs, paused: false })
    expect(planFor({ ...asked, quietMs: 4999 }).fps).toBe(30)
    expect(planFor({ ...asked, quietMs: 5000 })).toMatchObject({ fps: 15, paused: false })
    expect(planFor({ ...asked, quietMs: 44_999 }).paused).toBe(false)
    expect(planFor({ ...asked, quietMs: 45_000 }).paused).toBe(true)
    expect(planFor({ ...asked, focus: 'blurred', quietMs: 20_000 })).toMatchObject({ fps: 10, paused: true })
  })

  test('a command that runs on gets 15 after 5 s, and he never freezes in front of the person', () => {
    const running = { ...calm, mood: 'working run' } as const
    expect(planFor({ ...running, quietMs: 4999 }).fps).toBe(30)
    expect(planFor({ ...running, quietMs: 5000 }).fps).toBe(15)
    expect(planFor({ ...running, quietMs: 3_600_000 })).toMatchObject({ fps: 15, paused: false })
    expect(planFor({ ...running, focus: 'blurred', quietMs: 19_999 })).toMatchObject({ fps: 10, paused: false })
    expect(planFor({ ...running, focus: 'blurred', quietMs: 20_000 })).toMatchObject({ fps: 10, paused: true })
    expect(planFor({ ...calm, mood: 'working edit', quietMs: 19_000 }).fps).toBe(30)
  })

  test('a blurred window gets 10, and pauses after 20 s of idle', () => {
    const away = { ...calm, focus: 'blurred' } as const
    expect(planFor({ ...away, mood: 'working edit' })).toMatchObject({ fps: 10, paused: false })
    expect(planFor({ ...away, mood: 'working edit', quietMs: 60_000 }).paused).toBe(false)
    expect(planFor({ ...away, quietMs: 19_999 }).paused).toBe(false)
    expect(planFor({ ...away, quietMs: 20_000 }).paused).toBe(true)
  })

  test('a terminal that does not tell its focus counts as focused, but not for a whole night', () => {
    const running = { ...calm, mood: 'working run', focus: 'unknown' } as const
    expect(planFor(running).fps).toBe(30)
    expect(planFor({ ...running, quietMs: 1_799_999 })).toMatchObject({ fps: 15, paused: false })
    expect(planFor({ ...running, quietMs: 1_800_000 }).paused).toBe(true)
    expect(planFor({ ...calm, focus: 'unknown', quietMs: 45_000 }).paused).toBe(true)
  })

  test('on battery at most 15', () => {
    expect(planFor({ ...calm, mood: 'working run', battery: true }).fps).toBe(15)
    expect(planFor({ ...calm, mood: 'working run', battery: true, focus: 'blurred' }).fps).toBe(10)
  })

  test('with less motion every mood stops once he has settled into it', () => {
    const still = { ...calm, mood: 'working run', still: true } as const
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
    expect(commandsFor(before, { ...before, mood: 'working read', fps: 30 })).toBe('mood working read\nfps 30\n')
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
    // what the session is doing, and what the end of a turn waits for
    info: async (): Promise<unknown> => ({ status: 'busy' }),
    ending: undefined as Promise<void> | undefined,
    session: 's1',
    /** The nth look at the directory from now on waits. */
    holds: undefined as { nth: number; until: Promise<void> } | undefined,
    isPipeBroken: false,
    /** Commands to the helper that are lost, as when Claude Code aborts the draw they came from. */
    losses: 0,
    sends: 0,
    isCellSlow: false,
    callWaits: undefined as Promise<void> | undefined,
    isCallRefused: false,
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
    /** The plugin's store, what a write to it waits for, and whether it can be written. */
    stored: new Map<string, unknown>(),
    storing: undefined as Promise<void> | undefined,
    isStoreBroken: false,
    toasts: [] as { text: string; timeoutMs?: number }[],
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
  on('session.info', async () => answer({ state: await seen.info() }) as never)
  on('session.state', (_, e) => ({ status: e.status }))
  on('session.machine', () =>
    answer({ sysname: options.sysname ?? 'Darwin', machine: 'arm64', release: '27', packageManagers: [], runtimes: [] }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('session.end', (_, e) => ({ sessionId: e.sessionId }) as never)
  on('turn.start', () => ({ turnId: 't1' }))
  on('tool.call', async (_, e) => {
    await seen.callWaits
    if (seen.isCallRefused) return { result: {}, isError: true } as never
    const isMerge = 'command' in e && e.command === 'gh pr merge 1'
    return { result: {}, ...(isMerge ? { text: 'Merged pull request me/it#1 (x)' } : {}) } as never
  })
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
  on('store.set', async (_, e) => {
    await seen.storing
    if (seen.isStoreBroken) throw new Error('the lock')
    const isSet = e.ifVersion !== 0 || !seen.stored.has(e.key)
    if (isSet) seen.stored.set(e.key, e.value)
    return answer({ isSet, version: 1 })
  })
  on('ui.toast', (_, e) => {
    seen.toasts.push(e)
    return answer(undefined)
  })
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
    seen.sends++
    if (seen.losses > 0) {
      seen.losses--
      throw new Error('$.process(/usr/bin/env) aborted')
    }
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

test('the helper hears of the budget at once, before its first frame', async ($, on) => {
  const seen = setUp(on)
  await $.session.start(SESSION)
  await $.ui.mount(PANE)
  await settle()
  expect(seen.helper().told).toEqual(['fps 15', 'budget 8'])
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
  expect(seen.helper().told.slice(-1)).toEqual(['mood working run'])
  await pass(21_000) // the mood runs out, though nothing wrote that
  expect(await ui.find({ type: 'Text', text: /run run: ls/ })).toBeTruthy() // his words stay while the turn runs
  expect(seen.helper().told.slice(-2)).toEqual(['mood working run', 'fps 15']) // still at work, only calmer
  expect(seen.pictures.filter(file => file.endsWith('.png'))).toEqual([])
})

// ---- a command that is lost ----

// Two `$` as Claude Code gives them: calls of one that was superseded are aborted, those in flight as well as new ones.
const world = () => {
  const helpers: ReturnType<typeof fakeHelper>[] = []
  const calls: string[] = []
  const log: string[] = []
  const waits: { send?: Promise<void>; exists?: Promise<void>; close?: Promise<void> } = {}
  const stored = new Map<string, { value: unknown; version: number }>()
  const has = { program: true }
  let time = NOW
  const ticks: (() => void)[] = []
  const dollar = (name: string) => {
    let supersede = () => {}
    let isEnded = false
    const end = new Promise<never>((_, reject) => {
      supersede = () => {
        isEnded = true
        reject(new Error('HooksError: rocky-buddy: $.process(/usr/bin/env) aborted'))
      }
    })
    end.catch(() => {})
    const op = <A extends unknown[], R>(what: string, does: (...args: A) => R | Promise<R>) => async (...args: A) => {
      calls.push(`${name} ${what}`)
      if (isEnded) return end
      return Promise.race([end, Promise.resolve().then(() => does(...args))])
    }
    const answers = (argv: readonly string[]) => ({ exitCode: 0, stdout: argv.includes('batt') ? 'AC' : '77', stderr: '' })
    const $ = {
      plugin: { root: '/plugin' },
      state: {
        get: op('state', ({ key }: { key: string }) => stored.get(key) ?? { value: undefined, version: 0 }),
        set: op('set', ({ key }: { key: string }, value: unknown) => {
          const version = (stored.get(key)?.version ?? 0) + 1
          stored.set(key, { value, version })
          return { isSet: true, version }
        }),
      },
      settings: { read: op('settings', () => false) },
      env: { get: op('env', () => HOME) },
      session: {
        machine: op('machine', () => ({ sysname: 'Darwin', machine: 'arm64' })),
        cwd: op('cwd', () => SESSION.cwd),
        id: op('id', () => 's1'),
        info: op('info', () => ({ status: 'idle' })),
      },
      command: { register: op('command', () => ({})) },
      tool: { register: op('tool', () => ({})) },
      clock: { now: op('now', () => time), sleep: op('sleep', () => {}), after: () => ({ cancel: () => {} }),
        every: (_: number, tick: () => void) => {
          calls.push(`${name} every`)
          if (isEnded) throw new Error('HooksError: rocky-buddy: $.clock.every aborted')
          ticks.push(tick)
          return { cancel: () => void (ticks.includes(tick) && ticks.splice(ticks.indexOf(tick), 1)) }
        },
      },
      fs: {
        list: op('list', () => []),
        read: op('read', () => ''),
        exists: op('exists', async () => {
          await waits.exists
          return has.program
        }),
        remove: op('remove', () => {}),
        rename: op('rename', () => {}),
        stat: op('stat', () => undefined),
      },
      ui: {
        log: (text: string) => void log.push(text), blit: op('blit', () => ({})),
        open: op('show', () => ({})), close: op('hide', () => ({})),
      },
      process: {
        hookEnv: op('hookEnv', () => ({ CLAUDE_PLUGIN_DATA: DATA, CLAUDE_PID: '77' })),
        run: op('run', (argv: readonly string[]) => answers(argv)),
        open: op('open', ({ argv }: { argv: string[] }) => {
          helpers.push(fakeHelper(argv))
          return { token: helpers.length - 1 }
        }),
        read: op('pipe', ({ token }: { token: number }) => helpers[token]?.read()),
        send: op('send', async ({ token, text }: { token: number; text: string }) => {
          await waits.send
          helpers[token]?.told.push(...text.trim().split('\n'))
          if (text === 'quit\n') helpers[token]?.exit(0)
        }),
        close: op('close', async ({ token }: { token: number }) => {
          await waits.close
          helpers[token]?.exit(null)
        }),
      },
    }
    return { $: $ as unknown as LiveDollar, supersede }
  }
  const side = { allowed: async () => true, onShown: () => {}, onLost: () => {} }
  const stamp = async ($: LiveDollar) => {
    time += 415
    await pulseLive($, time)
    await settle()
  }
  // The hooks of the pane's side, each called with a `$` of the test's choice.
  type Hook = ($: LiveDollar, e: unknown, next: (e: unknown) => Promise<unknown>) => Promise<unknown>
  const hooks = new Map<string, Hook>()
  const plug = () => {
    const on = (event: string, ...rest: unknown[]) => {
      if (rest.length === 1) hooks.set(event, rest[0] as Hook)
      return { catch: () => {} }
    }
    register(on as unknown as On, {} as never)
  }
  const raise = async (event: string, $: LiveDollar, e: unknown) => {
    await hooks.get(event)?.($, e, async () => ({ result: {} }))
    await settle()
  }
  const pass = async (ms: number) => {
    time += ms
    for (let i = 0; i < 5; i++) {
      for (const tick of [...ticks]) tick()
      await settle()
    }
  }
  return { helpers, calls, log, waits, has, ticks, dollar, side, stamp, plug, raise, pass }
}
const wants = (mood: HelperMood) => wantLive({ mood, change: mood, size: { width: 384, height: 340 } })

test('nothing of the helper hangs on a draw: all its calls are made with the ticker\'s `$`', async () => {
  const w = world()
  const ticker = w.dollar('ticker')
  lendLive(ticker.$, w.side)
  wants('idle')
  await settle()
  await w.stamp(ticker.$)
  wants('waiting')
  await settle()
  expect(w.helpers).toHaveLength(1)
  expect(w.helpers[0]?.told).toContain('mood waiting') // at once, with no stamp in between
  expect(w.calls.filter(call => !call.startsWith('ticker '))).toEqual([])
  // Nothing was lost, so nothing is said twice.
  const said = w.helpers[0]?.told.length
  wants('waiting')
  await w.stamp(ticker.$)
  await w.stamp(ticker.$)
  expect(w.helpers[0]?.told).toHaveLength(said ?? 0)
  await stopLive(ticker.$)
  renewLive()
})

test('a mood that fails late, after a newer one arrived, does not come back', async () => {
  const w = world()
  const ticker = w.dollar('ticker')
  lendLive(ticker.$, w.side)
  wants('idle')
  await settle()
  await w.stamp(ticker.$)
  const told = () => w.helpers[0]?.told ?? []
  const before = told().length
  let fail = () => {}
  w.waits.send = new Promise((_, reject) => (fail = () => reject(new Error('$.process(/usr/bin/env) aborted'))))
  wants('waiting')
  await settle()
  w.waits.send = undefined
  wants('working run') // newer, and it arrives
  await settle()
  fail()
  await settle()
  expect(told().slice(before)).toEqual(['mood working run'])
  // What the lost one also said is made good, with the mood of now.
  await w.stamp(ticker.$)
  expect(told().slice(before + 1)).toEqual(['resume', 'mood working run', 'fps 30', 'budget 8', 'size 384 340'])
  await w.stamp(ticker.$)
  expect(told()).toHaveLength(before + 6)
  await stopLive(ticker.$)
  renewLive()
})

test('a helper whose reader was aborted is closed with the `$` of the next ticker, and a new one starts', async () => {
  const w = world()
  const first = w.dollar('first')
  lendLive(first.$, w.side)
  wants('idle')
  await settle()
  await w.stamp(first.$)
  const second = w.dollar('second')
  lendLive(second.$, w.side)
  first.supersede()
  await settle()
  expect(w.helpers[0]?.isOver).toBe(true)
  wants('waiting')
  await settle()
  await w.stamp(second.$)
  expect(w.helpers).toHaveLength(2)
  expect(w.helpers[1]?.told).toContain('mood waiting')
  await stopLive(second.$)
  renewLive()
})

test('a helper that nobody could close is closed by the next ticker, before a new one starts', async () => {
  const w = world()
  const first = w.dollar('first')
  lendLive(first.$, w.side)
  wants('idle')
  await settle()
  await w.stamp(first.$)
  first.supersede() // its reader ends, and it cannot close it either
  await settle()
  expect(w.helpers[0]?.isOver).toBe(false)
  const slow = later()
  w.waits.close = slow.promise
  const second = w.dollar('second')
  lendLive(second.$, w.side)
  wants('waiting')
  await settle()
  expect(w.helpers).toHaveLength(1) // the first one still holds the folder
  slow.go()
  await settle()
  await w.stamp(second.$)
  expect(w.helpers.map(helper => helper.isOver)).toEqual([true, false])
  // Closed once is enough.
  const closes = () => w.calls.filter(call => call.endsWith(' close')).length
  const before = closes()
  lendLive(second.$, w.side)
  await settle()
  expect(closes()).toBe(before)
  await stopLive(second.$)
  renewLive()
})

test('nor does it stay when the pane closes before there is a next ticker', async () => {
  for (const isOver of [false, true]) {
    const w = world()
    const ticker = w.dollar('ticker')
    lendLive(ticker.$, w.side)
    wants('idle')
    await settle()
    await w.stamp(ticker.$)
    ticker.supersede()
    await settle()
    expect(w.helpers.map(helper => helper.isOver)).toEqual([false])
    const hook = w.dollar('hook')
    await stopLive(hook.$, isOver)
    expect(w.helpers.map(helper => helper.isOver)).toEqual([true])
    await stopLive(hook.$)
    expect(w.calls.filter(call => call === 'hook close')).toHaveLength(1)
    renewLive()
  }
})

test('a helper that ends with a hook that was interrupted is closed all the same', async () => {
  const w = world()
  const ticker = w.dollar('ticker')
  lendLive(ticker.$, w.side)
  wants('idle')
  await settle()
  await w.stamp(ticker.$)
  const hook = w.dollar('hook')
  hook.supersede()
  await stopLive(hook.$)
  expect(w.helpers[0]?.isOver).toBe(true)
  renewLive()
})

for (const [what, output] of [['', ''], [' that had said something', 'warning: unused variable']] as const) {
  test(`a build${what || ' that was silent'} and was aborted is ended, and the next draw builds again`, async () => {
    const w = world()
    w.has.program = false
    const first = w.dollar('first')
    lendLive(first.$, w.side)
    wants('idle')
    await settle()
    expect(w.helpers[0]?.argv.some(word => word.endsWith('build.sh'))).toBe(true)
    if (output) w.helpers[0]?.say({ stream: 'stderr', text: output })
    await settle()
    first.supersede()
    await settle()
    const second = w.dollar('second')
    lendLive(second.$, w.side)
    wants('idle')
    await settle()
    expect(w.helpers[0]?.isOver).toBe(true)
    expect(w.helpers[1]?.argv.some(word => word.endsWith('build.sh'))).toBe(true)
    w.helpers[1]?.exit(0)
    await settle()
    expect(w.helpers).toHaveLength(3)
    expect(w.log).toEqual([])
    await stopLive(second.$)
    renewLive()
  })
}

test('the ticker, and all it lends, has the `$` of the session\'s start, whichever hook starts it', async () => {
  const w = world()
  w.plug()
  const start = w.dollar('start')
  await w.raise('session.start', start.$, SESSION)
  wants('idle')
  await settle()
  const tool = w.dollar('tool')
  w.ticks.length = 0 // the ticker is lost
  await w.pass(5000)
  await w.raise('tool.call', tool.$, { tool: 'Bash', command: 'ls' })
  tool.supersede()
  await settle()
  expect(w.calls.filter(call => call.endsWith(' every')).length).toBeGreaterThan(1)
  expect(w.calls.filter(call => /every|open|pipe|send/.test(call) && !call.startsWith('start '))).toEqual([])
  // It goes on after the person interrupted that call, and asks for the folder at each stamp.
  w.calls.length = 0
  await w.pass(415)
  expect(w.calls).toContain('start cwd')
  expect(w.helpers.map(helper => helper.isOver)).toEqual([false])
  await stopLive(start.$)
  renewLive()
})

test('should the `$` of the session\'s start have ended, the hook\'s own does', async () => {
  const w = world()
  w.plug()
  const start = w.dollar('start')
  await w.raise('session.start', start.$, SESSION)
  start.supersede()
  w.ticks.length = 0
  await w.pass(5000)
  await w.raise('tool.call', w.dollar('tool').$, { tool: 'Bash', command: 'ls' })
  expect(w.calls).toContain('tool every')
  expect(w.ticks).toHaveLength(1)
  expect(w.log.filter(line => line.includes("the ticker has a hook's own $"))).toHaveLength(1)
  const last = w.dollar('last')
  await stopLive(last.$)
  renewLive()
})

test('a start that was aborted is no reason to give up: the next draw starts him', async () => {
  const w = world()
  const first = w.dollar('first')
  lendLive(first.$, w.side)
  w.waits.exists = new Promise(() => {})
  wants('idle')
  await settle()
  first.supersede()
  await settle()
  expect(w.helpers).toHaveLength(0)
  w.waits.exists = undefined
  const second = w.dollar('second')
  lendLive(second.$, w.side)
  wants('idle')
  await settle()
  await settle()
  expect(w.helpers).toHaveLength(1)
  expect(w.log.filter(line => line.includes('no live Rocky'))).toEqual([])
  await stopLive(second.$)
  renewLive()
})

test('starts that are aborted again and again are not tried for ever, but later once more', async () => {
  const w = world()
  const ended = w.dollar('ended')
  ended.supersede()
  const ticker = w.dollar('ticker')
  await w.stamp(ticker.$)
  lendLive(ended.$, w.side)
  const tries = async (draws: number) => {
    const before = w.calls.filter(call => call === 'ended settings').length
    for (let i = 0; i < draws; i++) {
      wants('idle')
      await settle()
    }
    return w.calls.filter(call => call === 'ended settings').length - before
  }
  expect(await tries(12)).toBe(1 + RESTARTS.max)
  expect(w.helpers).toHaveLength(0)
  // As after crashes, but he is not given up: the next ticker may do better.
  lendLive(ticker.$, w.side)
  await w.pass(RESTARTS.windowMs)
  await w.stamp(ticker.$)
  wants('idle')
  await settle()
  expect(w.helpers).toHaveLength(1)
  await stopLive(ticker.$)
  renewLive()
})

test('starts that were aborted are no crashes: the first crash after them does not give him up', async () => {
  const w = world()
  const ended = w.dollar('ended')
  ended.supersede()
  const ticker = w.dollar('ticker')
  await w.stamp(ticker.$)
  lendLive(ended.$, w.side)
  for (let i = 0; i < RESTARTS.max; i++) {
    wants('idle')
    await settle()
  }
  lendLive(ticker.$, w.side)
  for (let crash = 0; crash <= RESTARTS.max; crash++) {
    wants('idle')
    await settle()
    expect(w.helpers).toHaveLength(crash + 1)
    expect(w.log.filter(line => line.includes('no live Rocky'))).toEqual([])
    w.helpers[crash]?.exit(1)
    await settle()
  }
  expect(w.log.filter(line => line.includes('no live Rocky'))).toHaveLength(1) // that is for crashes
  await stopLive(ticker.$)
  renewLive()
})

test('a mood that was lost is told with the next stamp, and with it all the rest', async ($, on) => {
  const seen = setUp(on)
  const { ui, pass } = await open($, seen)
  await $.turn.start({ text: 'go', turnId: 't1' })
  await settle()
  await ui.find({ type: 'Image' })
  await settle()
  const before = seen.helper().told.length
  seen.losses = 1
  await $.session.state({ status: 'waiting', waitingFor: 'permission prompt' })
  await settle()
  await ui.find({ type: 'Image' })
  await settle()
  expect(seen.losses).toBe(0)
  await pass(415)
  expect(seen.helper().told.slice(before)).toEqual(['resume', 'mood waiting', 'fps 30', 'budget 8', 'size 384 340'])
  // Once is enough.
  await pass(3000)
  expect(seen.helper().told.slice(before + 5)).toEqual([])
})

test('a pause that was lost is told again, last', { timeoutMs: 20_000 }, async ($, on) => {
  const seen = setUp(on)
  const { pass } = await open($, seen)
  await pass(43_000)
  const before = seen.helper().told.length
  seen.losses = 1
  await pass(4000)
  expect(seen.helper().told.slice(before)).toEqual(['mood idle', 'fps 15', 'budget 8', 'size 384 340', 'pause'])
})

test('a helper that takes nothing any more is not told for ever, and not noted for each time', async ($, on) => {
  const seen = setUp(on)
  const { ui, pass } = await open($, seen)
  const log = seen.log.length
  const before = seen.sends
  seen.losses = Infinity
  await $.turn.start({ text: 'go', turnId: 't1' })
  await settle()
  await ui.find({ type: 'Image' })
  await pass(20_000)
  expect(seen.sends - before).toBeLessThan(16)
  expect(seen.log).toHaveLength(log)
  // It listens again: the next news brings all of it.
  seen.losses = 0
  await call($, 'Edit', { file_path: 'a.ts' })
  await settle()
  await ui.find({ type: 'Image' })
  await pass(830)
  expect(seen.helper().told.slice(-5)).toEqual(['resume', 'mood working edit', 'fps 30', 'budget 8', 'size 384 340'])
})

// ---- which of his moods the helper is told ----

const MSG = { role: 'user', text: 'hi', toolUses: [] }

// A session with an open pane and a running turn; `told` looks at the pane and answers every mood since the last look.
const posing = async ($: Engine, on: On, turn = true) => {
  let agents = 0
  on('agent.spawn', () => ({ model: 'm', agentId: `a${++agents}` }) as never)
  on('session.compact', () => ({ messages: [MSG] }) as never)
  on('turn.complete', async () => {
    await seen.ending
    return { text: '' }
  })
  const seen = setUp(on)
  const { ui, pass } = await open($, seen)
  if (turn) await $.turn.start({ text: 'go', turnId: 't1' })
  let read = 0
  const told = async () => {
    for (let i = 0; i < 4; i++) await settle()
    await ui.find({ type: 'Image' })
    await settle()
    const lines = seen.helper().told.filter(line => line.startsWith('mood '))
    const fresh = lines.slice(read).map(line => line.slice('mood '.length))
    read = lines.length
    return fresh
  }
  const says = async (line: RegExp) => Boolean(await ui.find({ type: 'Text', text: line }))
  await told()
  return { seen, ui, pass, told, says }
}
const call = ($: Engine, tool: string, input: Record<string, unknown> = {}) => $.tool.call({ tool, ...input } as never)
const face = ($: Engine, mood: string, line = '') => call($, 'mcp__rocky-buddy__rocky_mood', { mood, line })
const ends = ($: Engine, reason = 'answer', turnId = 't1') =>
  $.turn.complete({ turnId, answer: 'ok', durationMs: 1, isAborted: reason === 'aborted', reason } as never)
const agentEnds = ($: Engine, answer = 'Status: DONE') =>
  $.turn.complete({ turnId: 'sub', agentId: 'a1', answer, durationMs: 1, isAborted: false, reason: 'answer' } as never)
const spawns = ($: Engine) => $.agent.spawn({ prompt: 'p', subagentType: 'planner', description: 'd', background: true } as never)

for (const [kind, tools] of Object.entries({
  read: ['Read', 'WebFetch', 'NotebookRead', 'ListMcpResourcesTool', 'ReadMcpResourceTool'],
  search: ['Grep', 'Glob', 'WebSearch', 'ToolSearch'],
  edit: ['Edit', 'Write', 'NotebookEdit'],
  run: ['Bash', 'Agent', 'Task', 'mcp__neon__run_sql', 'Nobody knows', 'constructor'],
})) {
  test(`the helper is told what kind of work it is: ${kind}`, async ($, on) => {
    const { told } = await posing($, on)
    for (const tool of tools) {
      await $.turn.start({ text: 'go', turnId: 't1' })
      await told()
      await call($, tool, { command: 'cat /etc/secret', file_path: '/etc/secret' })
      expect(await told()).toEqual([`working ${kind}`])
    }
  })
}

test('the kind stays with the words of a call: over a failure, and after an answer', async ($, on) => {
  const { told, pass } = await posing($, on)
  await call($, 'Edit', { file_path: 'a.ts' })
  expect(await told()).toEqual(['working edit'])
  await $.session.state({ status: 'waiting', waitingFor: 'permission prompt' })
  expect(await told()).toEqual(['waiting'])
  await pass(5000)
  await $.session.state({ status: 'busy' })
  expect(await told()).toEqual(['working edit'])
  await face($, 'worry', 'hmm odd')
  expect(await told()).toEqual(['stumble'])
})

test('a kind that is none of the four is never passed on', async ($, on) => {
  const mood = {
    mood: 'working', detail: 'x', gen: 0, until: 1e15, friendStarts: [], waiting: '', rest: 'turn', says: false,
    work: 'run\nquit', atEnd: false,
  }
  const seen = setUp(on)
  on('state.get', { plugin: 'rocky-buddy', key: 'mood' }, () => ({ value: { version: 1, value: { shape: 'mood-9', value: mood } } }) as never)
  await $.command.run({ command: 'rocky', args: '' } as never) // starts the ticker
  const ui = await $.ui.mount(PANE)
  await settle()
  await ui.find({ type: 'Image' })
  expect(seen.helper().told.filter(line => /mood|quit/.test(line))).toEqual(['mood working run'])
})

test('friends that are counted are work of the kind run', async ($, on) => {
  const { told, says, pass } = await posing($, on, false)
  await call($, 'Edit', { file_path: 'a.ts' })
  expect(await told()).toEqual(['working edit'])
  await spawns($)
  await pass(21_000) // the edit has run out, the friend has not
  expect(await told()).toEqual(['working run'])
  expect(await says(/friends: 1 working/)).toBe(true)
})

for (const [what, play, first, ms] of [
  ['an edit', ($: Engine) => call($, 'Edit', { file_path: 'a.ts' }), 'working edit', 21_000],
  ['a failure', ($: Engine) => face($, 'worry'), 'stumble', 31_000],
  ['good news', ($: Engine) => face($, 'happy'), 'nod', 7000],
] as const) {
  test(`${what} that has run out in the middle of a turn leaves him at work, not idle`, { timeoutMs: 20_000 }, async ($, on) => {
    const { told, pass } = await posing($, on)
    await play($)
    expect(await told()).toEqual([first])
    await pass(ms)
    expect(await told()).toEqual(['working run'])
  })
}

test('nor does a long silence, or a face set to idle', { timeoutMs: 20_000 }, async ($, on) => {
  const { told, pass, says } = await posing($, on)
  await face($, 'idle')
  expect(await told()).toEqual(['working run'])
  expect(await says(/hmm hmm hmm/)).toBe(true)
  await $.turn.start({ text: 'go', turnId: 't2' })
  expect(await told()).toEqual(['thinking'])
  await pass(121_000)
  expect(await told()).toEqual(['working run'])
})

test('the time of a command is in the bubble, and does not wake the helper', { timeoutMs: 20_000 }, async ($, on) => {
  const seen = setUp(on)
  const { ui, pass } = await open($, seen)
  let go = () => {}
  await $.turn.start({ text: 'go', turnId: 't1' })
  seen.callWaits = new Promise(resolve => (go = resolve))
  const running = $.tool.call({ tool: 'Bash', command: 'make' })
  await settle()
  await pass(1000)
  const before = seen.helper().told.length
  await pass(30_000)
  expect(await ui.find({ type: 'Text', text: /run: make 30s/ })).toBeTruthy()
  // Calmer after a while, and never livelier for the time.
  expect(seen.helper().told.slice(before)).toEqual(['fps 15'])
  go()
  await running
})

test('a long command is never frozen in front of the person', { timeoutMs: 20_000 }, async ($, on) => {
  const { seen, pass } = await posing($, on)
  await call($, 'Bash', { command: 'make' })
  await pass(90_000)
  expect(seen.helper().told).not.toContain('pause')
  expect(seen.helper().told.slice(-1)).toEqual(['fps 15'])
})

for (const [what, play] of [
  ['tests that pass', ($: Engine) => call($, 'Bash', { command: 'pytest' })],
  ['a commit', ($: Engine) => call($, 'Bash', { command: 'git commit' })],
  ['a push', ($: Engine) => call($, 'Bash', { command: 'git push' })],
  ['a merge', ($: Engine) => call($, 'Bash', { command: 'gh pr merge 1' })],
  ['a finished agent', async ($: Engine) => {
    await spawns($)
    await agentEnds($)
  }],
  ['a face the assistant sets', ($: Engine) => face($, 'happy', 'fix good good')],
  ['a compaction', ($: Engine) => $.session.compact({ trigger: 'auto', messages: [MSG] } as never)],
] as [string, ($: Engine) => Promise<unknown>][]) {
  test(`${what} in the middle of a turn: a nod, no cheer`, async ($, on) => {
    const { told } = await posing($, on)
    await play($)
    const moods = await told()
    expect(moods.slice(-1)).toEqual(['nod'])
    expect(moods).not.toContain('happy')
  })
}

test('an answered turn: happy, then done until the next prompt', { timeoutMs: 20_000 }, async ($, on) => {
  const { seen, told, pass } = await posing($, on)
  await ends($)
  expect(await told()).toEqual(['happy'])
  await pass(5000)
  expect(await told()).toEqual(['done'])
  await pass(47_000)
  expect(await told()).toEqual([])
  expect(seen.helper().told.slice(-1)).toEqual(['pause'])
  await $.turn.start({ text: 'more', turnId: 't2' })
  expect(await told()).toEqual(['thinking'])
})

const idles = async ($: Engine, seen: ReturnType<typeof setUp>) => {
  seen.info = async () => ({ status: 'idle' })
  await $.session.state({ status: 'idle' })
}

test('a turn broken off: stopped at once, a calm rest, until the next prompt', { timeoutMs: 20_000 }, async ($, on) => {
  const { seen, told, pass, says } = await posing($, on)
  await call($, 'Edit', { file_path: 'a.ts' })
  expect(await told()).toEqual(['working edit'])
  await ends($, 'aborted')
  expect(await told()).toEqual(['stopped'])
  expect(await says(/stopped stopped/)).toBe(true) // the session is still busy
  expect(seen.helper().told.slice(-1)).toEqual(['fps 15'])
  await idles($, seen)
  expect(await told()).toEqual([]) // other words, the same pose
  expect(await says(/stopped: your turn/)).toBe(true)
  await pass(47_000)
  expect(await told()).toEqual([])
  expect(seen.helper().told.slice(-1)).toEqual(['pause'])
  await $.turn.start({ text: 'more', turnId: 't2' })
  expect(await told()).toEqual(['thinking'])
})

test('a no and then Escape: the thinking face first, then stopped', { timeoutMs: 20_000 }, async ($, on) => {
  on('tool.check', (_, e) => ({ decision: e.approver === 'person' ? 'ask' : 'allow' }) as never)
  const { seen, told, pass, says } = await posing($, on)
  let answer = () => {}
  seen.callWaits = new Promise(resolve => (answer = resolve))
  seen.isCallRefused = true
  const asking = call($, 'Bash', { command: 'ls', tool_use_id: 'x' })
  await settle()
  await $.tool.check({ tool: 'Bash', input: { command: 'ls' }, approver: 'person', tool_use_id: 'x' } as never)
  await $.session.state({ status: 'waiting', waitingFor: 'permission prompt' })
  expect((await told()).slice(-1)).toEqual(['waiting'])
  answer()
  await asking
  await $.session.state({ status: 'busy' })
  await ends($, 'aborted')
  expect((await told()).slice(-1)).toEqual(['thinking'])
  expect(await says(/okay: you said no/)).toBe(true)
  await idles($, seen)
  await pass(5000)
  expect(await told()).toEqual(['stopped'])
  expect(await says(/stopped: your turn/)).toBe(true)
})

test('a turn that failed: the worried body settles, the words stay until the next prompt', { timeoutMs: 20_000 }, async ($, on) => {
  const { seen, told, pass, says } = await posing($, on)
  await ends($, 'error')
  expect(await told()).toEqual(['worry'])
  await idles($, seen)
  expect(await says(/failed: your turn/)).toBe(true)
  await pass(21_000)
  expect(await told()).toEqual(['stopped'])
  expect(await says(/failed: your turn/)).toBe(true)
  await $.turn.start({ text: 'more', turnId: 't2' })
  expect(await told()).toEqual(['thinking'])
})

test('a command that fails in the middle of a turn: he stumbles, and works on', { timeoutMs: 20_000 }, async ($, on) => {
  const { seen, told, pass, says } = await posing($, on)
  seen.isCallRefused = true
  await call($, 'Bash', { command: 'make' })
  expect((await told()).slice(-1)).toEqual(['stumble'])
  expect(await says(/worry: Bash failed/)).toBe(true)
  await pass(21_000)
  expect(await told()).toEqual(['working run'])
  await call($, 'Bash', { command: 'make' })
  expect((await told()).slice(-1)).toEqual(['stumble'])
  seen.isCallRefused = false
  await call($, 'Edit', { file_path: 'a.ts' })
  expect(await told()).toEqual(['working edit'])
})

// The turn ends while the worry still shows: his own gives way, one the assistant set holds until its time is over.
for (const [reason, own, after] of [
  ['answer', 'happy', 'done'],
  ['aborted', 'stopped', 'stopped'],
  ['error', 'worry', 'stopped'],
] as const) {
  test(`a stumble at a turn that ended by ${reason}`, { timeoutMs: 20_000 }, async ($, on) => {
    const { seen, told, pass } = await posing($, on)
    seen.isCallRefused = true
    await call($, 'Bash', { command: 'make' })
    expect((await told()).slice(-1)).toEqual(['stumble'])
    await ends($, reason)
    expect(await told()).toEqual([own])
    await pass(21_000)
    expect(await told()).toEqual(own === after ? [] : [after])
  })

  test(`a worry of the assistant at a turn that ended by ${reason}`, { timeoutMs: 20_000 }, async ($, on) => {
    const { told, pass, says } = await posing($, on)
    await face($, 'worry', 'hmm odd')
    expect(await told()).toEqual(['stumble'])
    await ends($, reason)
    expect(await told()).toEqual(['worry'])
    expect(await says(/hmm odd/)).toBe(true)
    await pass(31_000)
    expect(await told()).toEqual([after])
  })
}

test('a stuck friend is a stumble while the turn runs, and a worry after it', { timeoutMs: 20_000 }, async ($, on) => {
  const { told } = await posing($, on)
  await spawns($)
  await settle()
  await agentEnds($, 'Status: BLOCKED')
  expect((await told()).slice(-1)).toEqual(['stumble'])
  await $.turn.start({ text: 'more', turnId: 't1' })
  await spawns($)
  await settle()
  await ends($)
  await told()
  await $.turn.complete({ turnId: 'sub', agentId: 'a2', answer: 'Status: BLOCKED', durationMs: 1, isAborted: false, reason: 'answer' } as never)
  expect((await told()).slice(-1)).toEqual(['worry'])
})

test('a stumble in a turn whose end was missed is a worry once the session is idle', async ($, on) => {
  const { seen, told } = await posing($, on)
  await face($, 'worry', 'hmm odd')
  expect(await told()).toEqual(['stumble'])
  await endsUnseen($, seen)
  await told()
  seen.info = async () => ({ status: 'idle' })
  await $.session.state({ status: 'idle' })
  expect((await told()).slice(-1)).toEqual(['worry'])
})

for (const [reason, words] of [['aborted', /stopped stopped/], ['error', /worry: turn failed/]] as const) {
  test(`where the state of the session is not known, he does not say whose turn it is (${reason})`, async ($, on) => {
    const { seen, says, told } = await posing($, on)
    seen.info = async () => undefined
    await ends($, reason)
    await $.command.run({ command: 'rocky', args: '' } as never) // asks for the state
    await told()
    expect(await says(words)).toBe(true)
  })
}

const swaps = ($: Engine, reason: string, sessionId = 's1') => $.session.end({ reason, sessionId, resume: sessionId } as never)

for (const [reason, pose] of [['answer', 'done'], ['aborted', 'stopped'], ['error', 'worry']] as const) {
  test(`a /clear after a turn that ended by ${reason} starts afresh; after a /resume nothing is claimed`, { timeoutMs: 20_000 }, async ($, on) => {
    const { told, pass, says } = await posing($, on)
    await ends($, reason)
    await pass(5000)
    expect((await told()).slice(-1)).toEqual([pose])
    await swaps($, 'resume')
    expect(await told()).toEqual(['idle'])
    expect(await says(/\.\.\./)).toBe(true)
    await swaps($, 'clear', 's2')
    expect(await told()).toEqual([])
    expect(await says(/ready: ask me/)).toBe(true)
  })
}

for (const what of ['is heard after the next turn began', 'is still being written when the next turn begins']) {
  test(`a /clear that ${what} says nothing of that one`, async ($, on) => {
    const { seen, told, says } = await posing($, on)
    await ends($)
    await told()
    seen.session = 's2'
    if (what.startsWith('is heard')) {
      await $.turn.start({ text: 'more', turnId: 't2' })
      await swaps($, 'clear')
    } else {
      const { promise, go } = later()
      seen.holds = { nth: 1, until: promise }
      const clearing = swaps($, 'clear')
      await settle()
      await $.turn.start({ text: 'more', turnId: 't2' })
      go()
      await clearing
    }
    expect((await told()).slice(-1)).toEqual(['thinking'])
    expect(await says(/hmm hmm hmm/)).toBe(true)
    await ends($, 'answer', 't2')
    expect(await told()).toEqual(['happy'])
  })
}

for (const [reason, words] of [['clear', /ready: ask me/], ['resume', /\.\.\./]] as const) {
  test(`the end of a turn that a /${reason} cut comes late, and changes nothing; the next turn counts`, async ($, on) => {
    const { told, says } = await posing($, on)
    await call($, 'Edit', { file_path: 'a.ts' })
    await told()
    await swaps($, reason)
    expect(await told()).toEqual(['idle'])
    await ends($, 'aborted')
    expect(await told()).toEqual([])
    expect(await says(words)).toBe(true)
    await $.turn.start({ text: 'more', turnId: 't1' })
    expect(await told()).toEqual(['thinking'])
    await ends($)
    expect(await told()).toEqual(['happy'])
  })
}

// What a reload finds in the store.
for (const [rest, mood, pose, words, until = 0] of [
  ['turn', 'idle', 'working run', /hmm hmm hmm/],
  ['ready', 'idle', 'idle', /ready: ask me/],
  ['', 'idle', 'idle', /\.\.\./],
  ['nobody knows', 'idle', 'idle', /\.\.\./],
  ['done', 'idle', 'done', /done done done/],
  ['friends', 'idle', 'done', /done done done/],
  ['stopped', 'idle', 'stopped', /stopped: your turn/],
  ['stopped', 'worry', 'stopped', /stopped: your turn/], // its time has run out
  ['failed', 'idle', 'stopped', /failed: your turn/],
  ['failed', 'worry', 'worry', /worry worry worry/, 1e15],
  ['turn', 'worry', 'stumble', /worry worry worry/, 1e15],
  ['stopped', 'worry', 'worry', /worry worry worry/, 1e15],
  ['done', 'worry', 'worry', /worry worry worry/, 1e15],
] as [string, string, string, RegExp, number?][]) {
  test(`a stored ${mood}${until > 0 ? ' that lasts' : ''} with the rest '${rest}' is ${pose} to the helper`, async ($, on) => {
    const value = { mood, detail: '', gen: 3, until, friendStarts: [], waiting: '', rest, says: false, work: 'run', atEnd: false }
    const seen = setUp(on)
    if (rest !== 'turn') seen.info = async () => ({ status: 'idle' })
    on('state.get', { plugin: 'rocky-buddy', key: 'mood' }, () => ({ value: { version: 1, value: { shape: 'mood-9', value } } }) as never)
    await $.command.run({ command: 'rocky', args: '' } as never) // starts the ticker
    const ui = await $.ui.mount(PANE)
    await settle()
    await ui.find({ type: 'Image' })
    expect(seen.helper().told.filter(line => line.startsWith('mood '))).toEqual(pose === 'idle' ? [] : [`mood ${pose}`]) // it starts idle
    expect(await ui.find({ type: 'Text', text: words })).toBeTruthy()
  })
}

test('good news after the turn is a nod, and then he is done again', async ($, on) => {
  const { told, pass } = await posing($, on)
  await ends($)
  await pass(5000)
  await told()
  await $.session.compact({ trigger: 'manual', messages: [MSG] } as never)
  expect(await told()).toEqual(['nod'])
  await pass(7000)
  expect(await told()).toEqual(['done'])
})

for (const [what, answer, first] of [['reports', 'Status: DONE', ['nod']], ['just ends', 'x', []]] as const) {
  test(`he works on while a friend does, and jumps once it ${what}`, { timeoutMs: 30_000 }, async ($, on) => {
    const { seen, told, pass } = await posing($, on)
    await spawns($)
    await settle()
    expect(await told()).toEqual(['working run'])
    await ends($)
    await pass(30_000)
    expect(await told()).toEqual([])
    await agentEnds($, answer)
    seen.info = async () => ({ status: 'idle' })
    await $.session.state({ status: 'idle' })
    expect(await told()).toEqual([...first])
    await pass(5000)
    expect(await told()).toEqual(['happy'])
    await pass(5000)
    expect(await told()).toEqual(['done'])
  })
}

test('one jump for one answer: the turn for the friend\'s result has it', { timeoutMs: 30_000 }, async ($, on) => {
  const { seen, told, pass } = await posing($, on)
  await $.session.state({ status: 'busy' })
  await spawns($)
  await settle()
  await ends($)
  await agentEnds($, 'x')
  await pass(6000) // its start takes long, but the session is at work
  const meanwhile = await told()
  expect(meanwhile).not.toContain('happy')
  expect(meanwhile).not.toContain('done')
  await $.turn.start({ text: '', turnId: 't1' })
  await pass(6000)
  expect(await told()).not.toContain('happy')
  await ends($)
  expect(await told()).toEqual(['happy'])
  seen.info = async () => ({ status: 'idle' })
  await $.session.state({ status: 'idle' })
  await pass(9000)
  expect(await told()).toEqual(['done'])
})

test('where the session was still at work, he jumps when it is idle', { timeoutMs: 30_000 }, async ($, on) => {
  const { seen, told, pass } = await posing($, on)
  await $.session.state({ status: 'busy' })
  await spawns($)
  await settle()
  await ends($)
  await agentEnds($, 'x')
  await pass(6000)
  expect(await told()).not.toContain('happy')
  seen.info = async () => ({ status: 'idle' })
  await $.session.state({ status: 'idle' })
  await pass(5000)
  expect(await told()).toEqual(['happy'])
})

test('nor does a good end after the problem of another friend', { timeoutMs: 30_000 }, async ($, on) => {
  const { seen, told, pass } = await posing($, on)
  await spawns($)
  await spawns($)
  await settle()
  await ends($)
  await $.turn.complete({ turnId: 'sub', agentId: 'a2', answer: 'Status: BLOCKED', durationMs: 1, isAborted: false, reason: 'answer' } as never)
  await pass(22_000)
  await told()
  await agentEnds($)
  seen.info = async () => ({ status: 'idle' })
  await $.session.state({ status: 'idle' })
  expect(await told()).toEqual(['nod'])
  await pass(9000)
  const moods = await told()
  expect(moods).not.toContain('happy')
  expect(moods.slice(-1)).toEqual(['done'])
})

test('a friend that was stopped, or is stuck, gets no jump', { timeoutMs: 30_000 }, async ($, on) => {
  const { seen, told, pass } = await posing($, on)
  await spawns($)
  await settle()
  await ends($)
  await agentEnds($, 'Status: BLOCKED')
  seen.info = async () => ({ status: 'idle' })
  await $.session.state({ status: 'idle' })
  await pass(30_000)
  const moods = await told()
  expect(moods).not.toContain('happy')
  expect(moods.slice(-1)).toEqual(['done'])
  await $.turn.start({ text: 'go', turnId: 't1' })
  await spawns($)
  await settle()
  await ends($)
  await told()
  await $.turn.complete({ turnId: 'sub', agentId: 'a2', answer: '', durationMs: 1, isAborted: true, reason: 'aborted' } as never)
  await pass(6000)
  expect(await told()).toEqual(['done'])
})

test('a reload after an answered turn is done at once', async ($, on) => {
  const { told } = await posing($, on)
  await ends($)
  expect(await told()).toEqual(['happy'])
  await $.session.start(SESSION)
  expect(await told()).toEqual(['done'])
})

for (const [reason, first, then] of [['aborted', ['stopped'], []], ['error', ['worry'], ['stopped']]] as const) {
  test(`a turn that ended by ${reason} is not done`, { timeoutMs: 20_000 }, async ($, on) => {
    const { told, pass } = await posing($, on)
    await ends($, reason)
    expect(await told()).toEqual(first)
    await pass(21_000)
    expect(await told()).toEqual(then)
  })
}

test('before any turn he is idle', async ($, on) => {
  const { seen, told } = await posing($, on, false)
  expect(await told()).toEqual([])
  expect(seen.helper().told.filter(line => line.startsWith('mood '))).toEqual([])
})

test('a turn that ends on a person\'s no is not done', async ($, on) => {
  on('tool.check', (_, e) => ({ decision: e.approver === 'person' ? 'ask' : 'allow' }) as never)
  on('tool.call', { tool: 'WebFetch' }, async () => {
    await $.tool.check({ tool: 'WebFetch', input: {}, approver: 'person', tool_use_id: 'x' } as never)
    await $.session.state({ status: 'waiting', waitingFor: 'permission prompt' })
    return { result: {}, isError: true } as never
  })
  const { told, pass, says } = await posing($, on)
  await call($, 'WebFetch', { tool_use_id: 'x' })
  await $.session.state({ status: 'busy' })
  await told()
  expect(await says(/okay: you said no/)).toBe(true)
  await ends($)
  await pass(5000)
  const moods = await told()
  expect(moods.slice(-1)).toEqual(['stopped'])
  expect(moods.filter(mood => mood === 'happy' || mood === 'done')).toEqual([])
})

for (const left of [5000, 500]) {
  test(`a happy face of the assistant that holds at the end (${left} ms left) cheers once, with its words`, async ($, on) => {
    const { seen, told, pass, says } = await posing($, on)
    await face($, 'happy', 'fix good good')
    expect(await told()).toEqual(['nod'])
    await seen.clock.advance(6000 - left)
    await ends($)
    expect(await told()).toEqual(['happy'])
    expect(await says(/fix good good/)).toBe(true)
    await pass(3000)
    expect(await told()).toEqual([])
    expect(await says(/fix good good/)).toBe(true)
    await pass(3000)
    expect(await told()).toEqual(['done'])
  })
}

test('an agent that works on under that face takes no cheer from it', async ($, on) => {
  const { told } = await posing($, on)
  await face($, 'happy', 'fix good good')
  await ends($)
  expect((await told()).slice(-1)).toEqual(['happy'])
  await call($, 'Bash', { command: 'ls', agentId: 'a1' })
  expect(await told()).toEqual([])
})

for (const reason of ['aborted', 'error']) {
  test(`a happy face of the assistant does not cheer at a turn that ended by ${reason}`, async ($, on) => {
    const { told } = await posing($, on)
    await face($, 'happy', 'fix good good')
    await told()
    await ends($, reason)
    expect(await told()).toEqual([])
  })
}

for (const mood of ['working', 'thinking']) {
  for (const [reason, first, last] of [
    ['answer', 'happy', 'done'],
    ['aborted', 'stopped', undefined],
    ['error', 'worry', 'stopped'],
  ] as const) {
    test(`a ${mood} face of the assistant gives way at a turn that ended by ${reason}`, { timeoutMs: 20_000 }, async ($, on) => {
      const { told, pass } = await posing($, on)
      await face($, mood, 'hmm odd')
      await told()
      await ends($, reason)
      expect(await told()).toEqual([first])
      await pass(21_000)
      expect(await told()).toEqual(last ? [last] : [])
    })
  }
}

test('a turn whose end comes late does not end the next one', async ($, on) => {
  let finish: () => void = () => {}
  const { seen, told, says } = await posing($, on)
  seen.ending = new Promise<void>(resolve => (finish = resolve))
  const end = ends($)
  await settle()
  await $.turn.start({ text: 'more', turnId: 't2' })
  await call($, 'Edit', { file_path: 'a.ts' })
  expect(await told()).toEqual(['working edit'])
  finish()
  await end
  expect(await told()).toEqual([])
  expect(await says(/edit edit/)).toBe(true)
})

// The turn ends where Rocky may not be, so he does not hear of it, and is back before the session is idle.
const endsUnseen = async ($: Engine, seen: ReturnType<typeof setUp>) => {
  seen.cwd = '/Users/test/Projects/work/x'
  await ends($)
  seen.cwd = SESSION.cwd
  await $.command.run({ command: 'rocky', args: '' } as never)
  await settle()
}

for (const overtaken of [false, true]) {
  test(`an idle event ends a turn also where the state cannot be read${overtaken ? ', but not the next turn' : ''}`, async ($, on) => {
    let fail: () => void = () => {}
    const failing = new Promise<void>(resolve => (fail = resolve))
    const { seen, ui, pass } = await posing($, on)
    await call($, 'Bash', { command: 'make' })
    await settle() // it is written before the turn ends
    await endsUnseen($, seen)
    seen.info = async () => {
      await failing
      throw new Error('no info')
    }
    await $.session.state({ status: 'idle' })
    if (overtaken) await $.turn.start({ text: 'more', turnId: 't2' })
    fail()
    for (let i = 0; i < 4; i++) await settle()
    if (overtaken) await call($, 'Bash', { command: 'make' })
    await pass(21_000)
    await ui.find({ type: 'Image' })
    await settle()
    const moods = seen.helper().told.filter(line => line.startsWith('mood '))
    expect(moods.slice(-1)).toEqual([overtaken ? 'mood working run' : 'mood idle'])
  })
}

test('a state that cannot be read, with no event to tell it, leaves an open question open', async ($, on) => {
  const { seen, told } = await posing($, on)
  await $.session.state({ status: 'waiting', waitingFor: 'permission prompt' })
  expect(await told()).toEqual(['waiting'])
  seen.info = async () => {
    throw new Error('no info')
  }
  await $.command.run({ command: 'rocky', args: '' } as never)
  expect(await told()).toEqual([])
})

test('a turn whose start he missed is known by its first call, until the session is idle', { timeoutMs: 20_000 }, async ($, on) => {
  const { seen, told, pass, says } = await posing($, on, false)
  await call($, 'Edit', { file_path: 'a.ts' })
  expect(await told()).toEqual(['working edit'])
  await pass(21_000)
  expect(await told()).toEqual(['working run'])
  expect(await says(/edit edit/)).toBe(true)
  seen.info = async () => ({ status: 'idle' })
  await $.session.state({ status: 'idle' })
  expect(await told()).toEqual(['idle'])
})

for (const [what, status, agentId] of [
  ['a call of an agent after the turn', 'busy', 'a1'],
  ['a call in a session that is idle', 'idle', undefined],
] as const) {
  test(`${what} starts no turn`, async ($, on) => {
    const { seen, told, pass } = await posing($, on)
    seen.info = async () => ({ status })
    await ends($)
    await pass(5000)
    expect((await told()).slice(-1)).toEqual(['done'])
    await $.session.state({ status })
    await call($, 'Edit', { file_path: 'a.ts', ...(agentId ? { agentId } : {}) })
    expect(await told()).toEqual(['working edit'])
    await pass(21_000)
    expect(await told()).toEqual(['idle'])
  })
}

test('a ticker that slows down because a picture is refused says so, once', async ($, on) => {
  const seen = setUp(on, { sysname: 'Linux' })
  seen.pngRefusal = 'no Image of yours is mounted'
  const { pass } = await open($, seen)
  await pass(5000)
  expect(seen.log.filter(line => line.includes('the ticker slows down'))).toEqual([
    'rocky-buddy: the ticker slows down, no Image of yours is mounted',
  ])
})

test('where the focus is not known, a turn that hangs lets him rest after 30 minutes; news wakes him', async () => {
  const w = world()
  const ticker = w.dollar('ticker')
  lendLive(ticker.$, w.side)
  wants('working run')
  await settle()
  const at = async (ms: number, mood: HelperMood = 'working run') => {
    wants(mood)
    await pulseLive(ticker.$, NOW + ms)
    await settle()
    return w.helpers[0]?.told.at(-1)
  }
  await at(0)
  w.helpers[0]?.frame(0)
  await settle()
  expect(await at(1_799_000)).toBe('fps 15')
  expect(await at(1_801_000)).toBe('pause')
  await at(1_802_000, 'working edit')
  expect(w.helpers[0]?.told.slice(-3)).toEqual(['resume', 'mood working edit', 'fps 30'])
  await stopLive(ticker.$)
  renewLive()
})

test('it rests after 45 s of idle and wakes at once', { timeoutMs: 20_000 }, async ($, on) => {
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

test('a question left open rests, whatever goes on beneath it, and the answer wakes him', { timeoutMs: 20_000 }, async ($, on) => {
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
  expect(seen.helper().told.slice(-3)).toEqual(['resume', 'mood working run', 'fps 30'])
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
  expect(seen.helper().told.slice(-1)).toEqual(['fps 15'])
  seen.info = async () => ({ status: 'idle' })
  await $.session.state({ status: 'idle' }) // the calls told of a turn: it is over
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

// ---- the legend of the stone ----

const LEGEND = [
  'Stone on his back: finished.',
  'Both hands open and empty: he needs you.',
  'Hands busy: still working.',
  'Crouched: trouble, his words say what.',
  'Bubble in colour: Claude waits for you.',
  'The stone shows how much was edited.',
  'A star is a lot, not how good it is.',
].join('\n')
const TOAST = 'Open empty hands: he needs you. Stone on his back: finished. A star: many edits, not a grade. See /rocky'
const HERE = 'Rocky is here.'
const rocky = async ($: Engine, args = '') => (await $.command.run({ command: 'rocky', args } as never)).text
const texts = (seen: ReturnType<typeof setUp>) => seen.toasts.map(toast => toast.text)

// A pane whose helper runs but has shown nothing yet; `goes` lets it show a picture, or time pass.
const almost = async ($: Engine, seen: ReturnType<typeof setUp>) => {
  await $.session.start(SESSION)
  const ui = await $.ui.mount(PANE)
  await settle()
  const goes = async (ms: number) => {
    for (let gone = 0; gone < ms; gone += 415) {
      await seen.clock.advance(415)
      await settle()
    }
  }
  const shows = async () => {
    seen.helper().frame(0)
    await settle()
  }
  return { ui, goes, shows }
}

test('the legend is short, and plain', () => {
  const lines = LEGEND.split('\n')
  expect(lines.length).toBeLessThanOrEqual(7)
  for (const line of lines) expect(line).toMatch(/^[A-Z][A-Za-z ,:]{1,38}\.$/)
})

// Claude Code draws a toast in three lines of 40 at most, and a line break in it as U+FFFD.
test('the legend: the toast is whole in the room it has', async ($, on) => {
  const seen = setUp(on)
  await open($, seen)
  const [text = ''] = texts(seen)
  expect(text).toMatch(/^[\x20-\x7e]{1,105}$/)
  const lines = ['']
  for (const word of text.split(' ')) {
    const longer = `${lines.at(-1)} ${word}`.trim()
    if (longer.length <= 40) lines[lines.length - 1] = longer
    else lines.push(word)
  }
  expect(lines.length).toBeLessThanOrEqual(3)
  for (const line of lines) expect(line.length).toBeLessThanOrEqual(40)
  for (const words of ['needs you', 'finished', 'not a grade']) expect(text).toContain(words)
})

test('the legend: shown once, with the first live picture', async ($, on) => {
  const seen = setUp(on)
  const { goes, shows } = await almost($, seen)
  await goes(2000)
  expect(texts(seen)).toEqual([]) // no live picture yet
  expect(seen.stored.size).toBe(0)
  await shows()
  await goes(415)
  expect(texts(seen)).toEqual([TOAST])
  expect(seen.toasts[0]?.timeoutMs).toBeGreaterThanOrEqual(15_000)
  expect(seen.stored.size).toBe(1)
  await goes(5000)
  await $.session.start(SESSION)
  await goes(5000)
  expect(texts(seen)).toEqual([TOAST])
})

test('the legend: not where an earlier session has shown it', async ($, on) => {
  const seen = setUp(on)
  seen.stored.set('legend', true)
  const { pass, source } = await open($, seen)
  await pass(3000)
  expect(isLive(await source())).toBe(true)
  expect(texts(seen)).toEqual([])
})

test('the legend: none where the store cannot be written, and Rocky plays on', async ($, on) => {
  const seen = setUp(on)
  seen.isStoreBroken = true
  const { pass, source } = await open($, seen)
  await pass(3000)
  expect(texts(seen)).toEqual([])
  expect(isLive(await source())).toBe(true)
  expect(await rocky($)).toBe(`${HERE}\n${LEGEND}`) // asked for, it needs no store
})

test('the legend: none for the built-in figure', { options: { live: false } }, async ($, on) => {
  const seen = setUp(on)
  const { pass } = await open($, seen)
  await pass(3000)
  expect(await rocky($)).toBe(HERE)
  expect(texts(seen)).toEqual([])
  expect(seen.stored.size).toBe(0)
})

test('the legend: not over a question, but after it', async ($, on) => {
  const seen = setUp(on)
  const { goes, shows } = await almost($, seen)
  await $.session.state({ status: 'waiting', waitingFor: 'permission prompt' })
  await shows()
  await goes(3000)
  expect(texts(seen)).toEqual([])
  expect(seen.stored.size).toBe(0)
  await $.session.state({ status: 'busy' })
  await goes(415)
  expect(texts(seen)).toEqual([TOAST])
})

test('the legend: nor over one that comes while the store is asked', async ($, on) => {
  const seen = setUp(on)
  const { goes, shows } = await almost($, seen)
  let go = () => {}
  seen.storing = new Promise(resolve => (go = resolve))
  await shows()
  await goes(415)
  await $.session.state({ status: 'waiting', waitingFor: 'permission prompt' })
  go()
  await goes(2000)
  expect(texts(seen)).toEqual([])
  await $.session.state({ status: 'busy' })
  await goes(415)
  expect(texts(seen)).toEqual([TOAST])
})

test('the legend: not in a work folder, nor on the way into one', async ($, on) => {
  const seen = setUp(on)
  const { goes, shows } = await almost($, seen)
  let go = () => {}
  seen.storing = new Promise(resolve => (go = resolve))
  await shows()
  await goes(415)
  seen.cwd = `${HOME}/Projects/work/acme`
  go()
  await settle()
  await goes(3000)
  expect(texts(seen)).toEqual([])
  expect(await rocky($)).toBe('Rocky stays home in work sessions.')
})

test('the legend: /rocky says it, and that counts', async ($, on) => {
  const seen = setUp(on)
  const { goes, shows } = await almost($, seen)
  await shows()
  expect(await rocky($)).toBe(`${HERE}\n${LEGEND}`)
  await settle()
  expect(seen.stored.size).toBe(1)
  await goes(3000)
  expect(texts(seen)).toEqual([])
  expect(await rocky($)).toBe(`${HERE}\n${LEGEND}`) // each time it is typed
})

test('the legend: /rocky does not wait for a store that never answers', async ($, on) => {
  const seen = setUp(on)
  const { goes, shows } = await almost($, seen)
  seen.storing = new Promise(() => {})
  await shows()
  let said: string | undefined
  void rocky($).then(text => (said = text))
  await settle()
  expect(said).toBe(`${HERE}\n${LEGEND}`)
  await goes(2000)
  expect(texts(seen)).toEqual([])
})

test('the legend: said by /rocky while the store is asked, it does not come again', async ($, on) => {
  const seen = setUp(on)
  const { goes, shows } = await almost($, seen)
  let go = () => {}
  seen.storing = new Promise(resolve => (go = resolve))
  await shows()
  await goes(415)
  const said = rocky($)
  await settle()
  go()
  expect(await said).toBe(`${HERE}\n${LEGEND}`)
  await goes(3000)
  expect(texts(seen)).toEqual([])
})

test('the legend: /rocky before the first live picture has none, so it comes with that', async ($, on) => {
  const seen = setUp(on)
  const { goes, shows } = await almost($, seen)
  expect(await rocky($)).toBe(HERE)
  await shows()
  await goes(1000)
  expect(texts(seen)).toEqual([TOAST])
})

test('the legend: /rocky has it too when it opens the pane again', async ($, on) => {
  const seen = setUp(on)
  await open($, seen)
  expect(await rocky($, 'close')).toBe('Rocky rests. /rocky brings him back.')
  await settle()
  expect(await rocky($)).toBe(`${HERE}\n${LEGEND}`)
})

test('the legend: no more once the live pictures are given up', async ($, on) => {
  const seen = setUp(on)
  const { pass } = await open($, seen)
  seen.refusal = 'the cells do not decode'
  for (let n = 1; n < 12; n++) {
    seen.helper().frame(n)
    await pass(415)
  }
  expect(await rocky($)).toBe(HERE)
})

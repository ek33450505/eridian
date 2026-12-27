import type { OwnMood } from '../types'

// What a finished tool call or a permission ask makes Rocky feel. Pure: no `$`,
// so it is tested on its own. Lines are fixed strings with at most one number;
// nothing from a tool's output is ever shown.

export type Kind = 'test' | 'commit' | 'push' | 'merge'

type Outcome = { mood: OwnMood; detail: string; ttl?: number }

const MAX_COUNT = 9999
// A line has room for 19 characters (see ROOM in register.tsx). A bigger count
// than this leaves out the word `tests`.
const MAX_COUNT_OF_TESTS = 9
// Only the end of a result is looked at: a summary sits there, and a pattern
// then has a bounded amount of text to chew on (it runs inside a hook).
const TAIL = 20000

// The pattern for each runner's count of failures: a number only is ever kept.
// Every pattern is anchored and bounded (a count of at most 6 digits; the claude
// pattern allows at most 40 spaces or tabs before it, the cargo one at most 200
// characters of gap), so no input makes one backtrack badly.
const countOf = (runner: string, text: string): number | undefined => {
  const first = (re: RegExp) => {
    const m = re.exec(text)
    return m && m[1] !== undefined ? Number(m[1]) : undefined
  }
  const lines = (re: RegExp) => (text.match(re) ?? []).length
  switch (runner) {
    case 'pytest':
    case 'uv':
    case 'npm':
    case 'pnpm':
    case 'yarn':
      return first(/\b(\d{1,6}) failed\b/)
    case 'bats':
      return lines(/^not ok/gm)
    case 'claude':
      return first(/(?:^|\n)[ \t]{0,40}(\d{1,6}) fail\b/)
    case 'cargo':
      return first(/test result: FAILED\.[^\n]{0,200}?\b(\d{1,6}) failed\b/)
    case 'go':
      return lines(/^--- FAIL/gm)
    default:
      return undefined
  }
}

// How many tests failed, if the output says so in a way this knows; a whole
// number of at least 1, else undefined. (outcomeFor shows MAX_COUNT+ above the cap.)
export const failCount = (runner: string, text: string | undefined): number | undefined => {
  if (typeof text !== 'string') return undefined
  const n = countOf(runner, text.slice(-TAIL))
  return n !== undefined && Number.isFinite(n) && n >= 1 ? Math.floor(n) : undefined
}

// A run without a single test can end well, too, and so can one that skipped them all. Its output says so, in the
// words of cargo, go, pytest, unittest, bats, jest, vitest, mocha or node, whichever of them a script runs. Where
// some packages have no tests and others do, one that ran is enough.
const NONE_RAN = [
  /^running 0 tests\b/m,
  /\[no test files\]|\[no tests to run\]/,
  /^[ \t]{1,8}\S{1,500}[ \t]{1,8}coverage: 0\.0% of statements/m, // go with -cover
  /\bno tests ran\b/,
  /^1\.\.0\b/m,
  /\bno test(?:s| files) found\b/i,
  /\b0 pass(?:ed|ing)?\b/,
  /^(?:#|\u2139) (?:tests|pass) 0\b/m,
  /^Ran 0 tests\b/m,
  /^Ran (\d{1,6}) tests? in [^\n]{0,40}\s{1,4}OK \(skipped=\1\)/m,
  /\b[1-9]\d{0,5} skipped\b/,
  /^ok \d{1,6} [^\n]{0,500}# skip\b/m,
]
const ONE_RAN = [
  /\b[1-9]\d{0,5} (?:tests? )?pass(?:ed|ing)?\b/,
  /^(?:#|\u2139) pass [1-9]/m,
  // (Not node's `ok 1 - name`: a suite whose tests were all skipped has that, too. It counts them as above.)
  /^ok[ \t](?!\d{1,6} - |[^\n]{0,500}(?:\[no tests to run\]|# skip\b))/m,
  // (Of unittest alone: others count the skipped ones so, and say how many passed.)
  /^Ran ([1-9]\d{0,5}) tests? in (?![^\n]{0,40}\s{1,4}OK \(skipped=\1\))/m,
]
const COLOURS = /\u001b\[[\d;]{0,20}m/g
const saysNoneRan = (text: string | undefined) => {
  if (typeof text !== 'string') return false
  const end = text.slice(-TAIL).replace(COLOURS, '')
  return NONE_RAN.some(re => re.test(end)) && !ONE_RAN.some(re => re.test(end))
}

// `gh pr merge` may also only queue the request, or switch on auto-merge: it has
// merged where it says so.
const MERGED = /^(?:\S{1,3} )?(?:Merged|Squashed and merged|Rebased and merged) pull request [\w./-]{0,200}#\d/m
const isMerged = (text: string | undefined) => typeof text === 'string' && MERGED.test(text.slice(-TAIL))

// The mood a finished call earns, or undefined to leave the usual (working, or
// worry on any other failure).
export const outcomeFor = (
  kind: Kind | undefined,
  runner: string | undefined,
  failed: boolean,
  text: string | undefined,
): Outcome | undefined => {
  if (kind === 'test') {
    if (failed) {
      const n = failCount(runner ?? '', text)
      const said =
        n === undefined
          ? 'tests fail'
          : n === 1
            ? '1 test fails'
            : n <= MAX_COUNT_OF_TESTS
              ? `${n} tests fail`
              : `${n > MAX_COUNT ? `${MAX_COUNT}+` : n} fail`
      return { mood: 'worry', detail: `worry: ${said}` }
    }
    return saysNoneRan(text) ? undefined : { mood: 'happy', detail: 'good: tests pass' }
  }
  if (failed) return undefined
  if (kind === 'commit') return { mood: 'happy', detail: 'good: committed' }
  if (kind === 'push') return { mood: 'happy', detail: 'good: pushed' }
  if (kind === 'merge' && isMerged(text)) return { mood: 'happy', detail: 'good: merged', ttl: 8000 }
  return undefined
}

// ---- did the command do its work? ----

// "good" needs more than a command that ended well: that end must be the one of the
// command itself, and it must have been told to do the work. So this is a list of
// what is known, and anything else is not: plain words and the flags below, a
// message for a commit, and nothing after it but what runs only then (`&&`). (No
// pattern and no `@file`: what they stand for could be a flag.)
const PLAIN_WORDS = /[A-Za-z0-9._/:=,+%^~-]+/y
const QUOTED_MESSAGE = /"[^"\\$`]*"|'[^']*'/y
// The one other form of a message: `"$(cat <<'EOF'`, the text, `EOF`, `)"`.
const HEREDOC_START = `"$(cat <<'EOF'\n`
const HEREDOC_END = '\nEOF\n'
const HEREDOC_CLOSE = /[ \t]*\)"/y
// Per tool, since a letter differs: `-v` is more words to pytest, the version to bats.
// (Not `go test -run` nor `bats --filter`: they pass where no test has that name.)
const PACKAGE_FLAGS = ['--', '-s', '--silent', '--run', '--coverage', '--ci']
const TEST_FLAGS: Record<string, readonly string[]> = {
  pytest: ['-q', '-qq', '-v', '-vv', '-vvv', '-x', '-s', '-k', '-m', '-n', '-ra', '--quiet', '--verbose', '--tb', '--maxfail', '--lf', '--ff'],
  bats: ['-r', '-j', '--recursive', '--jobs'],
  npm: PACKAGE_FLAGS,
  pnpm: PACKAGE_FLAGS,
  yarn: PACKAGE_FLAGS,
  go: ['-v', '-race', '-count=1', '-short', '-timeout', '-cover'],
  cargo: ['-q', '-v', '-vv', '-p', '-j', '--quiet', '--verbose', '--release', '--workspace', '--lib', '--package', '--all-features', '--features', '--jobs'],
}
const KNOWN_FLAGS: Record<Exclude<Kind, 'test'>, readonly string[]> = {
  commit: [
    '--', '-m', '-am', '-a', '-F', '-n', '-q', '-s', '-v', '--message', '--file', '--all', '--amend', '--no-edit', '--no-verify', '--quiet',
    '--signoff', '--verbose', '--allow-empty',
  ],
  push: ['-u', '-f', '-q', '-v', '--set-upstream', '--force', '--force-with-lease', '--tags', '--follow-tags', '--no-verify', '--quiet', '--verbose', '--atomic'],
  merge: ['-s', '-m', '-r', '-d', '-R', '--squash', '--merge', '--rebase', '--delete-branch', '--admin', '--repo'],
}

const matchAt = (re: RegExp, text: string, i: number) => {
  re.lastIndex = i
  return re.exec(text)?.[0] ?? ''
}
const messageAt = (text: string, i: number) => {
  if (!text.startsWith(HEREDOC_START, i)) return matchAt(QUOTED_MESSAGE, text, i)
  const end = text.indexOf(HEREDOC_END, i + HEREDOC_START.length - 1)
  const close = end < 0 ? '' : matchAt(HEREDOC_CLOSE, text, end + HEREDOC_END.length)
  return close === '' ? '' : text.slice(i, end + HEREDOC_END.length + close.length)
}

// The words of the first command, if all of the line can be read. One pass: it
// stops at the first thing that is not known.
const firstWords = (text: string): string[] | undefined => {
  const first: string[] = []
  let words = first
  for (let i = 0; ; ) {
    while (text[i] === ' ' || text[i] === '\t') i++
    if (i >= text.length) return words.length === 0 ? undefined : first
    if (text.startsWith('&&', i)) {
      if (words.length === 0) return undefined
      words = []
      i += 2
      continue
    }
    const isMessage = words[0] === 'git' && words[1] === 'commit' && ['-m', '-am', '--message'].includes(words.at(-1) ?? '')
    const isErrors = text.startsWith('2>&1', i)
    const word = isErrors ? '2>&1' : (isMessage && messageAt(text, i)) || matchAt(PLAIN_WORDS, text, i)
    i += word.length
    const isWhole = i >= text.length || text[i] === ' ' || text[i] === '\t' || text.startsWith('&&', i)
    if (word === '' || !isWhole) return undefined
    if (!isErrors) words.push(/^["']/.test(word) ? '""' : word)
  }
}

export const isDone = (command: string, kind: Kind): boolean => {
  const words = firstWords(command)
  if (!words || (words[0] === 'uv' && words[2] !== 'pytest')) return false
  // A merge is known by a line of its output, which must not be that of another command.
  if (kind === 'merge' && command.includes('&&')) return false
  const tool = words[0] === 'uv' ? 'pytest' : (words[0] ?? '')
  const known = kind === 'test' ? (TEST_FLAGS[tool] ?? []) : KNOWN_FLAGS[kind]
  return words.every(word => !word.startsWith('-') || known.includes(word) || known.includes(word.split('=')[0] ?? ''))
}

// A permission ask that a person answers.
export const isPersonAsk = (decision: unknown, approver: unknown) => decision === 'ask' && approver === 'person'

// ---- a subagent's report ----

type AgentStatus = 'DONE' | 'DONE_WITH_CONCERNS' | 'BLOCKED' | 'NEEDS_CONTEXT'

// Only the end of a report is looked at, and only for a status token: the line
// `Status: DONE` (with the markdown forms `**Status:** DONE`) or the JSON member
// `"status": "DONE"`. Patterns are anchored and bounded; the last match wins.
const REPORT_TAIL = 4000
const STATUS_LINE = /(?:^|\n)[ \t]{0,8}\*{0,3}Status\*{0,3}:?\*{0,3}[ \t]{0,8}(DONE_WITH_CONCERNS|DONE|BLOCKED|NEEDS_CONTEXT)\b/g
const STATUS_JSON = /"status"[ \t]{0,4}:[ \t]{0,4}"(DONE_WITH_CONCERNS|DONE|BLOCKED|NEEDS_CONTEXT)"/g

export const agentStatus = (report: unknown): AgentStatus | undefined => {
  if (typeof report !== 'string') return undefined
  const tail = report.slice(-REPORT_TAIL)
  let best: { at: number; status: AgentStatus } | undefined
  for (const re of [STATUS_LINE, STATUS_JSON]) {
    re.lastIndex = 0
    for (let m = re.exec(tail); m !== null; m = re.exec(tail)) {
      if (m[1] !== undefined && (best === undefined || m.index >= best.at)) best = { at: m.index, status: m[1] as AgentStatus }
    }
  }
  return best?.status
}

// The moods a finished agent earns: the line is fixed words and the agent's
// (already clean) type, cut to the room the words leave.
const cut = (name: string, room: number) => (name.length > room ? `${name.slice(0, room - 1)}\u2026` : name)
export const agentOutcome = (type: string, status: AgentStatus): Outcome => {
  switch (status) {
    case 'DONE':
      return { mood: 'happy', detail: `good: ${cut(type, 8)} done`, ttl: 4000 }
    case 'DONE_WITH_CONCERNS':
      return { mood: 'worry', detail: `hmm: ${cut(type, 6)} worries`, ttl: 10000 }
    default:
      return { mood: 'worry', detail: `worry: ${cut(type, 6)} stuck` }
  }
}

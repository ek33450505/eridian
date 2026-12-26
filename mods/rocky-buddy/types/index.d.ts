// The moods Rocky has of his own, which are the ones stored.
export type OwnMood = 'idle' | 'thinking' | 'working' | 'worry' | 'happy'
// `waiting` is only ever shown: over his own mood, while a person is asked.
export type Mood = OwnMood | 'waiting'
// What he works at: only these fixed words ever go to the helper.
export type Work = 'read' | 'search' | 'edit' | 'run'
// A mood as the helper (renderer/) is told it. A `nod` is good news on the way,
// `happy` the end of an answered turn, and `done` what follows that; `stopped` is
// the rest after a turn that did not finish. A `stumble` is a worry while the main
// turn runs, for he goes on by himself; `worry` is one while none does.
export type HelperMood = 'idle' | 'done' | 'stopped' | 'thinking' | `working ${Work}` | 'stumble' | 'worry' | 'nod' | 'happy' | 'waiting'

// `gen` rises at each main turn.start and
// turn.complete: a tool call that settles under another gen than it started in
// writes nothing. `until` is the clock time the mood is shown until; later, it
// reads as idle (nothing is written to expire it). `friendStarts` are the start
// times of the subagents running: the bubble counts those started less than 30
// minutes before the draw, entry by entry. While `waiting` is not '', the session
// waits for the person, for a yes or no (`permission`) or another answer, and
// Rocky is shown so. `rest` picks an idle Rocky's words: no
// turn yet, a turn that finished, one that was stopped, one that failed, or ''. While the main turn
// runs it is 'turn', and his last words stay. After an answered turn it is
// 'friends' as long as a subagent still works.
export type RockyMood = {
  mood: OwnMood
  detail: string
  gen: number
  until: number
  friendStarts: number[]
  waiting: '' | 'permission' | 'question'
  rest: '' | 'ready' | 'turn' | 'friends' | 'done' | 'stopped' | 'failed'
  // True when the assistant set this mood itself (rocky_mood): later tool-call
  // narration does not replace it while it lasts.
  says: boolean
  // What a working Rocky works at.
  work: Work
  // True for the happy face at the end of an answered turn; any other is a nod.
  atEnd: boolean
}

// The subagents Rocky has seen start and not yet end, by agent id: when, and
// the (sanitized) type to name them by. An entry older than 30 minutes is a
// completion that never came, and is dropped. `gone` marks the other order: an
// end seen before its start (kept for a minute, so the late start is dropped).
export type Friend = { at: number; type: string; gone?: true }
export type Friends = Record<string, Friend>

// `n` picks the animation frame; `now` is the clock at the last tick.
export type Frame = { n: number; now: number }

// Whether the pane draws the picture or the ASCII figure.
export type Fallback = 'image' | 'ascii'

declare module 'claude-code' {
  interface PluginState {
    'rocky-buddy': {
      mood: Shaped<RockyMood>
      frame: Shaped<Frame>
      fallback: Shaped<Fallback>
      // the session in which the person closed the pane, or ''
      closed: Shaped<string>
      friends: Shaped<Friends>
    }
  }
}

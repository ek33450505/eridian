# rocky-buddy

Rocky as an animated helper in a Claude Code side pane. A function-hooks mod: a small rock creature with five limbs and no face, drawn live by a small helper program on Macs with Apple silicon, and as 240x210 PNG frames elsewhere (kitty graphics protocol, so Ghostty and kitty; other terminals and surfaces get an ASCII Rocky). He reacts to the session: thinking while the model works, busy while a tool runs, waiting when you are asked something, worried when a tool fails, happy when a turn completes, otherwise idle.

## Install

In Claude Code:

```
/plugin install rocky-buddy --marketplace ek33450505/eridian
```

Answer `y` to add the marketplace, pick a scope, and set the options below (the defaults are fine if your projects live under `~/Projects`). In a personal folder the pane then opens by itself when a session starts. `/rocky` opens it again after you closed it, and `/rocky close` closes it.

**This plugin compiles and runs a program on your Mac.** On a Mac with Apple silicon and Apple's developer tools, the first open pane (after an update too, without asking) compiles a small helper from the Swift sources in this plugin's `renderer/` folder, and runs it, as you, while the pane is open. It draws Rocky and does nothing else. Nothing is downloaded for it.

- **To turn it off**, set the option `live` to false (when you install, or later in `/config`). The helper is neither compiled nor run then, and Rocky uses the built-in pictures.
- **To remove what it left**, delete `~/.claude/plugins/data/rocky-buddy-eridian`. That folder holds only the compiled program, its frames and, after a failed build, a note about it. The note that the legend was shown is elsewhere, in a file of `~/.claude/plugins/store/` whose name starts with `rocky-buddy`.

## Personal sessions only

Rocky is for personal work. He is **allowed only when the session's directory is inside `personalUnder` and not inside `workUnder`**. If both match, work wins. This is stricter than the persona hook in the `eridian` package, where `--under` wins.

| Option | Default | Meaning |
| --- | --- | --- |
| `personalUnder` | `~/Projects/personal` | Rocky appears only in sessions inside this folder |
| `workUnder` | `~/Projects/work` | Rocky never appears inside this folder |
| `live` | on | Compile and run the helper program that draws Rocky live ([below](#live-rocky)). Off: the helper is neither compiled nor run, and he uses the built-in pictures |

**Option rules.** A blank option means the default. Anything else must, after `~/` expansion from `$HOME`, be an absolute path with at least one segment. `~user`, an unexpanded `$`, a relative path, or a path that normalizes to nothing (`/`, `.`) is invalid, and an invalid option (either one) means Rocky is not allowed anywhere. A bad `workUnder` can therefore never switch the work check off; it switches Rocky off.

**Checked at every effect.** There is no remembered "active" flag (the one thing kept per session is whether a named work folder exists, below). The session's directory and `$HOME` are read fresh just before each thing Rocky does: opening the pane, creating the ticker, each ~415 ms stamp of the ticker, each mood write. Each redraw, stamp, tool call and turn boundary checks; the frame swaps between stamps do not (see Limits). If a read fails, `$HOME` is unknown, or an option is invalid, the answer is no. A `cd` into a work folder mid-turn therefore stops the ticker and closes the pane at the next stamp, writes nothing more, and a tool call that was starting a ticker as the `cd` landed does not get one. The tool path itself waits on nothing of Rocky's: his work runs beside the call and the result returns exactly as it was.

Where he is not allowed he does nothing: no pane, no timer, no state, every hook passes straight through, and `/rocky` answers "Rocky stays home in work sessions." (work) or "Rocky only visits personal sessions." (anywhere else). If a session moves back into a personal folder, the pane he closed opens again at the next tool call or turn.

**A named work folder must exist.** If `workUnder` is set to anything other than blank or the default, the folder must exist (`$.fs.exists`); a typo such as `~/Project/work` makes Rocky not allowed anywhere rather than leaving nothing marked as work. A missing default work folder is fine: nothing is work, so Rocky behaves normally. The question is asked only when the answer would otherwise be yes, and once per session (at its first check); a missing folder, or a failed check, keeps Rocky off for that session until the next session starts or you run `/rocky`, which looks again.

**Sent away means closed.** Whenever the answer is no (session start, each turn start and end, each tool call, each stamp, and when starting the ticker), any running ticker is cancelled and the pane is closed, whether or not a ticker was running. When the answer is yes again after that, the pane opens again at the next tool call or turn.

## Closing the pane

Closed by you, the pane stays closed until `/rocky` or a new session; a reload of the plugin does not bring it back. The close mark in its corner takes a click only with fullscreen rendering: otherwise Claude Code does not ask the terminal for mouse clicks, so no click reaches it. `/rocky close` works everywhere.

## Live Rocky

On a Mac with Apple silicon the first open pane builds the helper from the sources in `renderer/`, once, in a few seconds, with the Swift compiler of Apple's developer tools. Without those tools nothing is built and nothing asks you to install them. Until the first live frame, and wherever the helper cannot run, the pane shows the built-in pictures.

- **Files.** The program and its frames are in the plugin's own data folder (`~/.claude/plugins/data/rocky-buddy-eridian` when installed as above). The program is `renderer-<key>`, whose key changes with the sources, so an update builds a new one. The frames are in `frames/<process id>/`, a few files that are written again and again and go when the helper ends. The first pane of a session clears what killed sessions left, and builds more than a day old that this session does not need; it does so with the option off, too.
- **A build that fails** leaves `renderer-<key>.failed` with the reason and is tried again after a day. Delete that file to try sooner. A build that was ended from outside leaves no note and is tried again next time.
- **What it can see.** The tools check, the build and the helper get none of your session's environment variables. The build gets `HOME`, the temporary folder and a `PATH` with only the system's own programs, so it uses Apple's compiler and no other.
- **When it runs.** Only while the pane is open and drawn, one per session, and only where Rocky is allowed. It ends with the pane, the session or a reload, and so does a build that is still running. If it dies it is started again at most three times in five minutes; after that, or on a GPU that cannot do it, the session keeps the built-in pictures.
- **Power.** 30 frames a second while something happens, and 15 when he is calm or a command runs for long; at most 10 while the terminal is not in front, and at most 15 on battery. After 45 seconds of idle (20 when not in front) he rests until his mood changes. While a turn runs he rests only when the window is not in front or, in a terminal that does not tell, after 30 minutes without news. The one exception is a question to you: it counts as idle once it is 5 seconds old, so while one is left open overnight the helper rests. The numbers are in `POWER` in `hooks/live.ts`.
- **The stone.** The live Rocky has a stone, and it tells you where Claude is: **stone on his back = finished, hands busy = still working, both hands open and empty = needs you, arms crossed = stopped, whole body pressed low = trouble, the words say what.** He turns the stone to read, sifts the chips to search, shapes it only when Claude edits a file, and rests a hand on it while a command runs. At the end of an answered turn he lifts it and sets it on his back. Its shape shows how much was edited: a star is a lot, not how good it is. It is not a progress bar. `/rocky` says most of this in a few lines, and a shorter notice comes once ever, with the first live picture on your Mac. The built-in pictures do not have it.
- **Reduced motion.** With `prefersReducedMotion` in Claude Code's settings, or the Mac's own Reduce Motion where that is not set, each mood is one still picture. It is read at the first open pane, and again whenever a helper starts. It counts for the built-in pictures too, also with `live` off, but not for the ASCII figure.

## Limits

- **After a `cd` into a work folder**, Rocky plays on for a few hundred milliseconds (4 or 5 built-in pictures, or about a dozen live frames; no work data) before the pane closes. The picture ticks at 12 fps and only the ticker's stamps (about every 415 ms) ask; asking at the picture rate would cost two host reads per frame. The pane is closed by the next stamp, tool call or turn boundary, whichever comes first.
- **Case matching approximates the file system's case folding** (NFC plus lower-casing, the macOS default). A case-sensitive volume, or unusual Unicode folding, may differ.
- **Symlinks, bind mounts and directories reached through links** are judged by the path the session reports, never by where it resolves (the mod API offers no realpath). A link from a personal folder into a work folder is a personal path.
- **Narrated file names follow links too.** The bubble names a file by the path the tool call used, never where it resolves. A link inside a personal folder that points into a work folder is a personal path, so the target file's basename (unless its name looks sensitive) can appear in the bubble. This is the same symlink limit as the guard's.
- **Malformed settings keep Rocky off everywhere**: a control character or a backslash anywhere, whitespace at the start or end of a path or of any segment (an ordinary space inside a name is fine), and, in the option text only, a literal `$`, `~user`, a relative path, or a path that normalizes to nothing. Control characters, backslashes and segment whitespace are rejected in the options, in `$HOME` and in the session's directory alike.

Paths compare per segment (`~/Projects/workshop` is not inside `~/Projects/work`), NFC-normalized and case-insensitively, with `.`, `..` and trailing slashes normalized.

## Moods

What you see, and what it means:

| Rocky is | The bubble says | Meaning |
| --- | --- | --- |
| thinking | `hmm hmm hmm` | Claude is thinking. Nothing is needed from you. The words stay while the turn runs, however long that takes |
| working | what he does, like `edit edit: app.ts`, `run: npm test 30s` or `friends: 2 working` | A tool or a subagent is running. He stays at work until the turn ends, also in a long call. A command that runs for 10 seconds or more says how long |
| **waiting for you** | `need you: run rm?`, `need you: edit?`, `need you: read?`, `need you: yes, no?`, `need you, question?` | Claude Code waits for you: to allow something, or to answer a question. The bubble has the colour of Claude Code's own permission prompts. Only `stopped: your turn` and `failed: your turn` have it too |
| in trouble | `worry: Bash failed`, `worry: 3 tests fail` | Something failed. The live Rocky starts back from the stone, then looks it over. Claude usually goes on by itself. If no turn is running when it shows, he crouches |
| **failed** | `failed: your turn` in the same colour, or `worry: turn failed` without it while the session is still busy or a subagent works, and until 4 seconds after the last one ended | The answer failed and Claude has stopped, so ask again. He crouches, his whole body pressed low, for 20 seconds, then crosses his arms. The words stay until the next turn, yours or one that Claude starts by itself for a subagent's result, or until `/clear` or `/resume`; while a subagent works on, its own lines and the count can show instead |
| finished | `done done done` | The turn is complete, and no subagent still works: he lifts the stone, then carries it on his back. The words stay until your next prompt or the next tool call |
| pleased | `good: tests pass`, `good: committed` | A step went well. He only nods, because Claude is not finished |
| **stopped** | `stopped: your turn` in the same colour, or `stopped stopped` without it while the session is still busy, and until 4 seconds after the last subagent ended | The turn ended without an answer: you interrupted it or said no. The live Rocky puts down what he holds and crosses his arms. The words stay until the next turn, or until `/clear` or `/resume`; while a subagent works on, its own lines and the count can show instead |
| idle | `ready: ask me` before the first turn and after `/clear`, `...` after `/resume`, or when he missed how a turn ended | No turn is running, and nothing else that he knows of |

The built-in pictures and the ASCII figure know fewer moods: `idle` (arms low, a slow breath), `thinking` (one hand up to his shell, a calm tap), `working` (fast alternating hammer strikes with sparks), `worry` (arms pulled in, a shake), `happy` (both arms waving, bouncing), and `waiting`, which they draw as `thinking`. There a mood is shown for a while after its last event, then he settles back to idle, also in the middle of a turn, and a nod looks like `happy`; only `waiting` lasts until you have answered.

A side pane in fullscreen rendering is 24 columns wide, of which 19 characters are left for the words. Rocky's fixed lines fit; the name of a tool or an agent in one is cut, and any other line that is longer, such as one with a long file name, is cut with `..`.

### What the bubble says while he works

Rocky narrates the tool call in his doubled-verb way:

| Tool | Bubble |
| --- | --- |
| Edit, Write, NotebookEdit | `edit edit: app.ts` |
| Read | `read read: README.md` |
| Grep, Glob | `search search` (never the pattern) |
| Bash: `npm`, `pnpm`, `yarn`, `bun`, `cargo`, `make` or `go` with one of the words `test`, `build`, `install`, `lint`, `start`, `dev`, `check`, `format` (also after `run`) | `run run: npm test` (`run: npm install` where that is too long; any other word is left out: `run run: npm`) |
| Bash: another test runner (`pytest`, `bats`, `npm`/`pnpm`/`yarn run test:x`, `claude plugin test`, `uv run pytest`) | `test test: pytest` |
| Bash: git | `git git: status` (only a real git subcommand from a fixed list; `git git` for a flag or any other word; `git: cherry-pick` where that is too long) |
| Bash: a plain command | `run run: ls` (the first word) |
| Bash: anything else (a wrapper such as `sudo`, `env`, `time`, `nohup` or `xargs`; a variable assignment first; quotes, `$`, or any other shell syntax in the first word) | `run run` |
| WebFetch, WebSearch | `look look: web` |
| Agent, Task | `friend: planner` |
| An MCP tool | `tool tool: neon` (the server) |
| Anything else, or an input he cannot read | `work work: <tool name>` |

**How long.** A command that has run for 10 seconds says so, in steps of 10 seconds and from 2 minutes in whole minutes, and says its verb once: `run: npm test 30s`, `run: make 4m`, `test: pytest 50s`, `git: push 10s`. Where 19 characters are not enough, the word after the name goes first (`run: npm 10s`), then the time. The time counts from the start of the call, or from your yes if you were asked, and ends with it. Where nobody can tell when your yes came, no time is shown: for two calls that were unanswered at once, until they end, and after a sandbox question that followed the yes. If several commands run at once it is that of the one in the bubble, the one that started last. When a shorter call ends beside it, the bubble goes back to the command that still runs.

### How a call ended

When a call finishes Rocky reacts to the outcome with a fixed line, never with the tool's output:

| What happened | Mood and line | Shown for |
| --- | --- | --- |
| A test run (the runners above) fails | worry, `worry: tests fail`, or `worry: 3 tests fail` (`1 test fails` for one, `worry: 12 fail` from 10 on) when the output has a count he knows | 20 s |
| A test run succeeds, and its output does not say that no test ran or that all were skipped | a nod, `good: tests pass` | 4 s |
| `git commit` succeeds | a nod, `good: committed` | 4 s |
| `git push` succeeds | a nod, `good: pushed` | 4 s |
| `gh pr merge` succeeds, and says that it merged | a nod, `good: merged` | 8 s |
| Any other failure | worry, `worry: <tool> failed` (for an MCP tool, its server; cut to 5 characters) | 20 s |
| You say no to a call | thinking, `okay: you said no` | until Claude starts the next call; 4 s once the turn is over, then he is stopped. Calls that were already running and agents do not replace it, and neither does a call you allow after it in the same batch: that one stays unseen until the turn ends or Claude starts another call |
| Any other success | the working line, as above | |

**The rule: a name, a time and `good` only when they are certain, else the plain line.** The four successes above count only for a command line he can read in full: plain words with flags he knows, `2>&1`, further plain commands after `&&`, and for a commit a message in quotes (or in `"$(cat <<'EOF' ... EOF )"`). With anything else the working line stays: a pipe such as `npm test | tail`, `;`, `||`, `&`, a second line, other quotes, a pattern such as `*`, a flag that is not on his list (`--dry-run`, `--auto`, `--help`, `--collect-only`, `go test -run`, `bats --filter`, but also a harmless one he does not know). A `gh pr merge` may only have joined a queue, so it counts only if its output has the line `Merged pull request ...` (or `Squashed and merged`, `Rebased and merged`) and no other command follows that could have printed it; as far as we know `gh` prints that only to a terminal, so expect the working line. So it does for a command that runs in the background, was moved there, or was interrupted.

Three things are ever read from a result: that line of a merge and the words for a run without a single test (`running 0 tests`, `[no test files]`, `no tests ran`, `1..0`, `No tests found`, `3 skipped` and the like), of which nothing is shown, and a failure count, only as a whole number from 1 to 9999 (`9999+` above that), looked for in the last 20,000 characters (where summaries are) with anchored, bounded patterns so a huge or hostile output cannot slow the hook: `pytest` and `npm`/`pnpm`/`yarn` (`N failed`), `uv run pytest`, `bats` (lines starting `not ok`), `claude plugin test` (` N fail`), `go test` (`--- FAIL` lines), `cargo test` (`N failed` in the `test result: FAILED` line). Any other output text is never shown. A failed commit or push is an ordinary failure. Your no is a call you were asked about that ends in an error while the session still waits for you; any other refusal is a failure. If several calls ask at once, one that you allowed and that fails while the next question is open can be taken for a no.

### Friends (subagents)

While subagents run, Rocky counts them: `friends: 3 working`, counting down as they finish. **What shows over the count:** the count overlays an idle Rocky, and a working or thinking one only when it has no line of its own. Any line (a tool's narration while it runs, a test result, a commit, a failure, a finished agent's status) shows over the count while it lasts, then the count comes back. So does a question to you. With none left he returns to his usual moods.

**After an answered turn** he is not done while a subagent still works: he stays at work and says `friend: planner`, or `friends still work` where there are several or the one has no plain name. The wait ends when the session has been idle for 4 seconds, since Claude Code calls it busy as long as an agent runs. (In case he missed that, he asks once a minute.) If Claude starts a turn for the result before that, the end of that turn decides; if not, he is done, with the jump. **He jumps only if all of it is known to have gone well.** He is done without a jump if any friend of the wait was stopped, broke or reported a problem (`BLOCKED`, `NEEDS_CONTEXT`, `DONE_WITH_CONCERNS`), if the end of one was never heard (also where it counted for more than 30 minutes, see below), after a reload or a visit to a work folder in the meantime, or while a worry shows. A turn that you interrupted, or that failed, has no such wait. After an interrupted one he ends with `stopped: your turn`, after a failed one with `failed: your turn`, also if a friend made a call after it. He says "your turn" no sooner than 4 seconds after he last heard a subagent end, because Claude may start a turn for its result.

A finished agent's report is read for one thing only, a status token in its last 4,000 characters (`Status: DONE` at the start of a line, the markdown forms `**Status:** DONE`, or a JSON `"status": "DONE"`; the last one wins):

| Status | Mood and line | Shown for |
| --- | --- | --- |
| `BLOCKED`, `NEEDS_CONTEXT` | worry, `worry: <agent> stuck` | 20 s |
| `DONE_WITH_CONCERNS` | worry, `hmm: <agent> worries` | 10 s |
| `DONE` | a nod, `good: <agent> done` | 4 s |

A finished agent never replaces a mood that is still showing and belongs to something else: a failure, an outcome, or a face the assistant set. (Only the nod for another friend gives way to a problem.) It does replace a tool's working line and an idle or thinking Rocky. Nothing else of a report is ever read or shown. `<agent>` is the agent type, the part before `__` of a CAST-style name, and only if it is plain letters, digits, `_`, `:` or `-` and does not look sensitive (cut to the 6 to 8 characters the line has room for); otherwise `friend`. A run that was aborted or errored gets no status mood.

**How it is known.** An agent's start (`agent.spawn`) is a +1 and its own `turn.complete` (carrying its agent id, for foreground and background agents alike: the Agent tool's launch return is not the end) a -1. Both hooks only observe, and return what they were given; nothing about a spawn is rewritten. The running set lives in state, so it survives a reload, and the start time of each entry is kept in the mood record: **each entry counts on its own clock**, for 30 minutes from its start, so a completion that never came cannot leave a count for ever, and when the oldest entry expires the younger ones keep counting. After a turn that ended, or a `/clear`, none is counted any more once the session has been idle for 4 seconds. The price: a subagent that really runs longer than 30 minutes drops out of the count. An end that arrives before its start leaves a short-lived (one minute) note, and the late start is then dropped. Everything goes through the same guard as the rest of Rocky.

**Not counted:** teammates (they idle between turns; the ones seen to spawn in this load leave no notes either), and an agent that was given its own directory (a worktree spawn) that is inside your `workUnder` folder or cannot be placed (a relative path, a malformed one): it is not tracked at all, so it adds no count and gives no mood. A directory that is neither work nor personal (a worktree in `/tmp`, say) is tracked on purpose. The set is bounded at 200 entries; over that, a one-minute note is dropped before any live start.

**Subagent turns.** The end of a subagent's turn does not stand Rocky down (the main loop's turns, tool calls and stamps do). Every subagent and teammate `turn.complete` reads its agent id and, if allowed, writes state (the running set, or a one-minute note for an agent Rocky never saw start), which is why teammates' turns write a little state too.

### Context and compaction

Rocky watches how full the context is and when it is compacted. Both hooks only observe: `session.measure` and `session.compact` return exactly what the engine gave, and `instructions` and the messages are never touched.

| What happened | Rocky shows | Lasts |
| --- | --- | --- |
| The fill crosses 80% upward, and again at 90% | worry, `brain full: 85%` (the whole percent read) | 20 s |
| The main conversation is compacted | a nod, `brain small now` | 6 s |

Only an upward crossing speaks: a steady 85% does not nag, and a drop below 80% re-arms it. The last reading is forgotten when a session starts. Only a whole number from 0 to 100 is read or shown; anything else is ignored. A subagent's compaction (it carries an `agentId`) is ignored, and so is a skipped one. Neither line replaces a face the assistant set, a failure or an outcome that is still showing (Rocky's own context worry does give way to a later 90% line or a compaction). A `precompute` compaction installs nothing, so it is ignored too. Nothing is written in a work folder.

A crossing that is blocked is spent: if an assistant-set face is showing when 80% is crossed, the 80% line does not appear later, though a 90% crossing still can. A session that starts or resumes at 80% or more worries once, on its first reading.

**Compaction needs the append tier.** Claude Code's built-in security plugin, `cc-plugin-sec-default`, passes `session.compact` over every plugin a person installs, so in an ordinary install `brain small now` does not appear. The hook runs where the mod is seated in the `append` tier (`appendPlugins` in user settings), which also lets it see the other events that plugin guards. The context fill line is not affected.

### Rocky's own words

The assistant can set Rocky's face itself, through a tool, `rocky_mood` (the model sees it as `mcp__rocky-buddy__rocky_mood`), when the work hits a real moment: blocked, fixed, shipped, waiting on you. It takes a `mood` (`happy`, `worry`, `thinking`, `working` or `idle`) and a `line` of a few words in Rocky's doubled style (`fix good good`). The tool's own description tells the model when to use it: at most once per turn, never on routine steps, never with secrets, file paths or command text in the line. (It is not a system prompt section: Claude Code's built-in security plugin, `cc-plugin-sec-default`, passes the system prompt events over every plugin a person installs.)

| Mood set | Lasts |
| --- | --- |
| `happy` | 6 s |
| `worry` | 30 s |
| `thinking` | 60 s |
| `working` | 20 s |
| `idle` | at once |

**What is checked.** The mood must be one of the five, and `line` is required (a missing or non-string one is refused with an error and nothing is written), but it may be an empty string: the mood then shows its own words. **The line is words only, by design:** after the usual cleaning it must be at most five words of ASCII letters A-Z and a-z (other scripts, accented letters and look-alike letters drop the line; an apostrophe or hyphen inside a word; `! ? : , .` at its end), each at most 12 letters. No digits, symbols, `_`, `@`, `/`, `\`, `$`, backticks or dots inside a word; a line that is longer, or looks sensitive, is dropped whole, and the mood shows its own words. That is what keeps a key, a token, a path or a command out of the bubble, since a filter built for file names cannot. A short random-looking word of letters can still pass. The tool never echoes the line back: it answers `ok`. A call within 5 s of the last one that took is ignored (it still answers `ok`, and writes nothing).

**What holds the bubble.** A `happy` face is a nod while the turn runs; if it still shows when the turn ends with an answer, he cheers with its words. `worry` holds through the end of a turn, `working` and `thinking` do not. A face the assistant set counts as a live mood: later tool-call narration, and the end of a call, do not replace it while it lasts, a finished subagent and the friends count do not either, and a later `rocky_mood` call does. A real event (a failing test run, a commit) still replaces it, and a question to you shows over it. `waiting` is not one of the moods the tool offers: only a real question shows it.

**Only where he is.** The tool is registered only where Rocky is allowed when the session starts. A registered tool cannot be withdrawn mid-session, so if a session moves into a work folder the tool answers `Rocky is not here.` and writes nothing.

**Permission is yours.** Rocky's `tool.check` hook only observes: it hands every verdict back exactly as it came, `rocky_mood` included, so Claude Code asks you the first time the assistant calls it. To stop the question, allow the tool yourself: run `/permissions` and allow `mcp__rocky-buddy__rocky_mood`, or add it to `permissions.allow` in your settings (`"permissions": { "allow": ["mcp__rocky-buddy__rocky_mood"] }`). Without the rule Claude Code asks once per call, or once per session if you choose "don't ask again". Allowing the tool also means you stop seeing each call's line before it is drawn, which is why the line is held to words only. The assistant's face is not drawn into the transcript (the tool call row shows as any tool's does).

### Permission questions

Rocky waits exactly while Claude Code says that the session waits for you (`session.state`). He says `need you: yes, no?` when you are asked to allow something (a permission, sandbox or worker request) and `need you, question?` for anything else. Where he knows which call the permission is for, he says what for: `need you: edit?`, `need you: read?`, or `need you: run rm?` with the name of the command, and only that: never what it is given, a path or a file. Only well-known commands are named: `rm`, `mv`, `cp`, `ln`, `mkdir`, `rmdir`, `touch`, `chmod`, `chown`, `ls`, `cat`, `grep`, `sed`, `curl`, `wget`, `tar`, `zip`, `unzip`, `git`, `gh`, `npm`, `pnpm`, `yarn`, `cargo`, `make`, `go`, `pip`, `brew`, `docker`, `kubectl`, `kill`, `pkill`, `killall`, `open`, `psql` and `sqlite3`; any other keeps `need you: yes, no?`. A name of 5 to 7 characters stands alone, `need you: docker?`. The command must be one plain command: one with `;`, `&`, `|`, `<`, `>`, `$`, backticks, brackets, a backslash or a second line, one with any character outside plain ASCII, one given by path, or one that runs outside the sandbox keeps `need you: yes, no?`, so that `run ls?` never stands beside `ls && rm -rf x`. So do any other tool, two calls that ask at once, a call of a subagent, any question while a subagent has a call open, and a question that was open before a reload. Frame and words have the colour `permission` of your theme. Always read the question itself before you answer. A menu you opened yourself does not count. Outside fullscreen rendering Claude Code shows the question in the pane's place, so you see him wait only with `tui` set to `fullscreen`.

- **Nothing covers it**, and nothing the assistant wrote with `rocky_mood` stands beside it. What happens meanwhile goes on beneath, and shows after your answer if its time has not passed. Then Rocky goes on with what he did before.
- **He changes nothing about the question.** His `tool.check` and `session.state` hooks only observe: they hand on exactly what they got, wait for none of his own work, and a failure of his cannot reach the verdict.
- **After a reload, `/rocky`, or the way back from a work folder** he asks Claude Code what the session is doing, so a question that is open shows then too.

**How the Bash line is chosen.** No shell syntax is parsed. The command word is the command's first word only if it is plain (letters, digits, `.`, `_`, `/`, `-`) and ends at a space or the end of the command; otherwise the line is `run run`, so a secret in an assignment, a substitution or a quoted argument can never be picked up as a word. A wrapper is not looked through. A script given by path (`./run.sh`, `/path/to/run.sh`) is treated like a file: one inside your `workUnder` folder, or one that cannot be placed, gives `run run`. The words after the command word are used only to recognise a test runner, a git subcommand or one of the eight words of the build tools, and only while each is plain. A word that is not on its list is never shown.

**What is never shown:** a directory or a full path (only a file's basename), any argument of a Bash command (but for the words on the two lists above), a search pattern, a web address or query, a prompt, file contents. A file inside your `workUnder` folder is not named, and neither is a path starting with `~` or containing `$`. A file whose name looks sensitive is not named either: `.env*`, key and certificate files (`.pem`, `.key`, `.p12`, `.pfx`, `.kdbx`, `.keystore`, `.jks`, `.asc`, `.gpg`), `id_*`, anything with `credential`, `secret`, `token` or `passw` in it, `.npmrc`, `.netrc`, `.pgpass`, `.pypirc`, `authorized_keys`, `known_hosts`, `kubeconfig`, `auth.json`, `*.env`, `*.tfvars`, `*.tfstate`, `*.p8`, `*.ppk`, `*.age`, service-account and API-key names, `.vault_pass` (an extension counts mid-name too: `server.key.bak`, `id.pem~`), a run of 24 or more letters, digits, `_` or `-`, or a well-known token prefix (`ghp_`, `gho_`, `github_pat_`, `sk-`, `xox`, `AKIA`). Those, and the cases above, show only the verb (`read read`). A path ending in a slash names a directory and shows only the verb too.

**An accepted residual:** a short, random-looking command or script name (under 24 characters, with no known token prefix) can still be shown as the first word of a plain Bash command, since a name that short cannot be told from an ordinary one.

**How a shown word is cleaned.** Only letters, numbers, punctuation, symbols and the plain space are kept (after NFC). Escape sequences, control characters, zero-width, bidirectional, soft-hyphen, word-joiner, interlinear-annotation and tag characters, variation selectors and combining marks are dropped, whitespace is collapsed, and each word is cut to 24 characters. Dropping combining marks means a name in a script that relies on them (some Indic scripts) loses them in the bubble. The words are worked out beside the tool call, never in its way.

## Regenerating the frames

The frames in `assets/frames/` are generated, deterministically, by a standard-library Python script:

```
python3 -I tools/render_rocky.py [--contact sheet.png] [--contact-small small.png]
```

It fails if a frame does not fit its 240x210 canvas with a 4 px margin. The frames are read from disk by the terminal (a file source), so over ssh the picture is blank; the mod is meant for local sessions.

## Tests

```
claude plugin test mods/rocky-buddy
claude plugin validate mods/rocky-buddy
```

The type check uses the tsconfig Claude Code writes beside a loaded mod (ignored by git).

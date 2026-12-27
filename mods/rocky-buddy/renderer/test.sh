#!/bin/bash
# Builds the renderer and checks it: the rig's motion, the live mode, bad assets and bad folders.
# Needs a GPU with ray tracing. Takes about a minute and a half.
set -euo pipefail

here="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/rocky-test.XXXXXX")"
app="$work/rocky-renderer"
asset="$here/assets/rocky.bin"
shader="$here/trace.metal"
frames="$work/frames"
helper=""

cleanup() {
  if [[ -n "$helper" ]]; then kill "$helper" 2>/dev/null || true; fi
  [[ "$work" == */rocky-test.* ]] && rm -rf "$work"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  if [[ -s "$work/err" ]]; then sed 's/^/  stderr: /' "$work/err" >&2; fi
  exit 1
}
pass() { echo "ok: $*"; }

# Waits up to $1 seconds for a command to succeed.
within() {
  local tries=$(($1 * 20))
  shift
  while ! "$@"; do
    ((tries-- > 0)) || return 1
    sleep 0.05
  done
}

count_frames() { grep -c '^frame' "$work/out" || true; }
has_frames() { [[ "$(count_frames)" -ge "$1" ]]; }
is_gone() { ! kill -0 "$1" 2>/dev/null; }
size_of() { stat -f %z "$1" 2>/dev/null || echo 0; }
has_size() { [[ "$(size_of "$1")" -eq "$2" ]]; }
count_files() { find "$1" -type f | wc -l | tr -d ' '; }
last_frame_ends_with() { [[ "$(grep '^frame' "$work/out" | tail -1)" == *" $1" ]]; }

# How many solid pixels the newest frame, 128 wide, has in its first $1 rows: in the left half and in the right one.
# Only hands raised in joy get there.
solid_pixels_on_top() {
  local slot
  slot="$(grep '^frame' "$work/out" | tail -1 | cut -d' ' -f2)"
  head -c $((128 * $1 * 4)) "$frames/$slot.rgba" | od -An -v -tu1 |
    awk '{ for (i = 4; i <= NF; i += 4) if ($i > 200) n[(NR - 1) % 32 >= 16]++ } END { if (NR) print n[0] + 0, n[1] + 0 }'
}
hands_are_up() { solid_pixels_on_top 16 | awk '$1 > 8 && $2 > 8 { ok = 1 } END { exit !ok }'; }
# How many a frame of 128 by 96 has far out at both sides, at the height of his shell. Only the open hands of a shrug get there.
solid_pixels_aside() {
  local slot
  slot="$(grep '^frame' "$work/out" | tail -1 | cut -d' ' -f2)"
  head -c $((128 * 47 * 4)) "$frames/$slot.rgba" | tail -c $((128 * 20 * 4)) | od -An -v -tu1 |
    awk '{ for (i = 4; i <= NF; i += 4) if ($i > 200) { x = ((NR - 1) % 32) * 4 + i / 4 - 1; if (x < 27) l++; if (x > 102) r++ } }
      END { if (NR) print l + 0, r + 0 }'
}
hands_are_out() { solid_pixels_aside | awk '$1 > 20 && $2 > 5 { ok = 1 } END { exit !ok }'; }
no_hand_is_out() { solid_pixels_aside | awk '$1 + $2 < 4 { ok = 1 } END { exit !ok }'; }
no_hand_is_up() { [[ "$(solid_pixels_on_top 16)" == "0 0" ]]; }

milliseconds() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }

count_stats() { grep -c '^stats' "$work/out" || true; }
has_stats() { [[ "$(count_stats)" -ge "$1" ]]; }
# Asks for the samples per pixel and the GPU milliseconds of a frame, and puts them into `samples` and `cost`.
# The answer also tells that every command before it is done.
ask_stats() {
  local before
  before="$(count_stats)"
  echo stats >&3
  within 20 has_stats $((before + 1)) || fail "no answer to stats"
  read -r samples cost < <(grep '^stats' "$work/out" | tail -1 | cut -d' ' -f2-)
}
# Prints how many frames per ten seconds arrive while $1 of them do.
frame_rate() {
  local before start
  before="$(count_frames)"
  start="$(milliseconds)"
  within 60 has_frames $((before + $1)) || fail "the frames stop"
  echo $((($(count_frames) - before) * 10000 / ($(milliseconds) - start)))
}

# Starts the helper on the frame folder. Its commands go to file descriptor 3.
start_helper() {
  rm -f "$work/in"
  mkfifo "$work/in"
  "$app" run --assets "$asset" --shader "$shader" --out "$frames" --width 128 --height 96 --fps 30 \
    <"$work/in" >"$work/out" 2>"$work/err" &
  helper=$!
  exec 3>"$work/in"
  within 30 has_frames 8 || fail "no frames arrived"
}

# Expects the running helper to end by itself with status 0 and to leave no files.
expect_clean_exit() {
  within 20 is_gone "$helper" || fail "$1: the helper keeps running"
  local status=0
  wait "$helper" || status=$?
  helper=""
  exec 3>&-
  [[ $status -eq 0 ]] || fail "$1: exit status $status"
  [[ "$(count_files "$frames")" -eq 0 ]] || fail "$1: frame files are left behind"
  pass "$1"
}

# Expects a command to fail by itself (not by a crash signal) with one line on stderr that contains $1.
expect_refusal() {
  local message="$1" status=0
  shift
  "$@" </dev/null >"$work/refused.out" 2>"$work/err" || status=$?
  [[ $status -ne 0 ]] || fail "not refused: expected '$message'"
  [[ $status -lt 128 ]] || fail "crashed with status $status: expected '$message'"
  [[ "$(wc -l <"$work/err" | tr -d ' ')" -eq 1 ]] || fail "expected one line on stderr"
  grep -q -- "$message" "$work/err" || fail "wrong message: expected '$message'"
  pass "refused: $message"
}

run_with() { "$app" run --assets "$1" --shader "$shader" --out "$2" "${@:3}"; }

"$here/build.sh" "$app"
[[ "$(find "$work" -name '*.new.*' | wc -l)" -eq 0 ]] || fail "the build leaves files behind"
pass "build"

# --- The rig --------------------------------------------------------------------------------------------------

# The largest honest move (in units) and turn (in degrees) of every kind of stone within 1/30 s, plus about a
# tenth. The fast ones are the right hand and its stone, when he strikes.
"$app" rig --smooth >"$work/smooth.txt"
awk '
  BEGIN {
    n = split("shell .10 2.7 work .034 6 work-held .22 21 chip .16 7 hammer .42 41 back-upper .085 12 back-lower .075 5 back-knuckle .072 2 " \
      "back-finger .075 6 front-upper .17 24 front-lower .29 23 front-knuckle .36 37 front-finger .45 42", t, " ")
    for (i = 1; i <= n; i += 3) { move[t[i]] = t[i + 1]; turn[t[i]] = t[i + 2] }
  }
  NF != 3 { next }
  !($1 in move) || !($2 <= move[$1]) || !($3 <= turn[$1]) { print "a stone jumps: " $0; failed = 1 }
  { seen++ }
  END { exit failed || seen != 13 }
' "$work/smooth.txt" >"$work/err" || fail "the rig does not move smoothly"
pass "no stone jumps"

# He is heavy, but he reacts at once, also when moods interrupt each other at any moment: the lowest and the
# highest value of each measurement. `rig --smooth` tells what they mean. The hammer stone may not move at all
# without a hand around it. In no pose a limb sinks deeper into the shell than an arm does close to its shoulder; when
# a swing or a cheer is cut short the arm gets a little deeper there. The rear knee stays out of sight. `sway-horn` is stricter than the picture: at its limit the knee
# only makes the shell's outline a pixel wider. When he waits, both hands go out and his feet stay.
# Good news reaches him at any moment of his work. His blows are uneven, and each one jolts the work stone for
# two frames. The hand that turns that stone turns with it. On the finished one he only taps now and then. When he thinks
# he strokes his chin, and between two strokes the hand rests on it. In his worry he is never still for long, and never lively.
awk '
  BEGIN {
    n = split("limb-step .01 .105 limb-speed 2 6.9 limb-jolt .1 2.6 reaction .009 1 first-strike 1.2 2.0 " \
      "late-strike .1 1.70 loose-hammer 0 .001 limb-in-shell 0 .215 pose-in-shell 0 .10 raised-in-shell 0 .115 " \
      "horn 0 .02 sway-horn 0 .125 hasty-horn 0 .10 picture-side .5 .995 hands-up .7 1.1 feet 0 .035 " \
      "early-cheer 1.6 2.05 late-cheer 1.6 2.05 blow-pause 1.065 1.3 blow-spread .10 .30 " \
      "soft-jolt .010 .020 hard-jolt .020 .028 stone-rest 0 .0015 " \
      "stone-turn 20 45 hand-slip 0 .03 tap-pause 1.5 5 tap-jolt .005 .013 chin-stroke .07 .10 chin-drift 0 .004 worry-still 1 5 worry-move .02 .075", t, " ")
    for (i = 1; i <= n; i += 3) { low[t[i]] = t[i + 1]; high[t[i]] = t[i + 2] }
  }
  NF != 2 { next }
  $2 !~ /^[0-9]+\.[0-9]+$/ || !($1 in low) || $2 < low[$1] || $2 > high[$1] { print "not like stone: " $0; failed = 1 }
  { seen++ }
  END { exit failed || seen != 31 }
' "$work/smooth.txt" >"$work/err" || fail "his moves have no weight"
pass "he moves like stone, around his body and not through it"

"$app" rig >"$work/rig.txt"
awk '
  function bad(why) { print "line " FNR ": " why; failed = 1; exit 1 }
  function check(got, wanted) {
    if (got !~ /^-?[0-9]+\.[0-9]+$/ || wanted !~ /^-?[0-9]+\.[0-9]+$/) bad("not a number: " got " or " wanted)
    if (!(got - wanted <= 0.01 && wanted - got <= 0.01)) bad(got " instead of " wanted)
  }
  NR == FNR { want[FNR] = $0; total = FNR; next }
  {
    n = split($0, a, " ")
    if (n != split(want[FNR], b, " ")) bad("other shape")
    # The first four fields are whole numbers.
    for (i = 1; i <= n; i++) {
      if (i > 4) check(a[i], b[i])
      else if (a[i] "" != b[i] "") bad(a[i] " instead of " b[i])
    }
    seen = FNR
  }
  END { if (!failed && (seen != total || total < 1000)) { print seen " lines instead of " total; exit 1 } }
' "$here/testdata/golden.txt" "$work/rig.txt" >"$work/err" || fail "the rig does not match testdata/golden.txt"
pass "the rig matches the reference"

# --- The sample governor --------------------------------------------------------------------------------------

mkdir "$work/governor"
cat >"$work/governor/main.swift" <<'SWIFT'
import Foundation

var governor = SampleGovernor()
var failed = false
func expect(_ what: String, _ isTrue: Bool) {
  if !isTrue { print("\(what): now \(governor.samples) samples in \(governor.frameTime) ms"); failed = true }
}

/// Draws frames that take `cost` ms for so many samples, up to the frame where `isDone` or the last one. Returns
/// how many it drew, how often the samples changed, and how many frames took over 1.5 times the budget.
@discardableResult
func draw(
  _ frames: Int, until isDone: () -> Bool = { false }, _ cost: (_ samples: Double, _ frame: Int) -> Double
) -> (frames: Int, changes: Int, slow: Int) {
  var (changes, slow) = (0, 0)
  for frame in 0..<frames {
    if isDone() { return (frame, changes, slow) }
    let samples = governor.samples
    let time = cost(Double(samples), frame)
    governor.record(gpuSeconds: time / 1000)
    if governor.samples != samples { changes += 1 }
    if time > governor.budget * 1.5 { slow += 1 }
    if ![12, 16, 20, 24, 32].contains(governor.samples) { expect("a number that is not a step", false) }
  }
  return (frames, changes, slow)
}
func start(budget: Double) {
  governor = SampleGovernor()
  governor.budget = budget
}

for (budget, samples) in [(12.0, 32), (8, 20), (12, 32), (7.9, 12), (30, 32), (2, 12), (11.9, 20)] {
  governor.budget = budget
  expect("budget \(budget) does not give \(samples) samples at once", governor.samples == samples)
  // However cheap a sample is, there are no more than that.
  let run = draw(5000) { samples, _ in samples * 0.05 }
  expect("budget \(budget) does not stay at \(samples)", governor.samples == samples && run.changes == 0)
}

start(budget: 12)
draw(1000) { samples, _ in samples * 0.35 }
var run = draw(1000, until: { governor.samples == 24 }) { samples, _ in samples * 0.70 }
expect("a double load: 24 samples after \(run.frames) frames", run.frames <= 45)
run = draw(5000) { samples, _ in samples * 0.70 }
expect("a double load: \(run.changes) changes in 5000 frames", governor.samples == 24 && run.changes <= 8)
run = draw(5000, until: { governor.samples == 32 }) { samples, _ in samples * 0.35 }
expect("half the load again: 32 samples after \(run.frames) frames", run.frames <= 3600)

// Only 12 samples fit. The tries get rare, but once one succeeds the next ones come soon.
start(budget: 12)
run = draw(60_000) { samples, _ in samples * 1.3 }
expect("too many tries: \(run.changes) changes, \(run.slow) slow frames", run.changes <= 45 && run.slow <= 900)
draw(3600, until: { governor.samples == 16 }) { samples, _ in samples * 0.3 }
run = draw(5000, until: { governor.samples == 32 }) { samples, _ in samples * 0.3 }
expect("from 16 to 32 samples in \(run.frames) frames", run.frames <= 900)

start(budget: 12)
run = draw(60_000) { samples, _ in samples * 5 }
expect("far too slow: \(run.changes) changes", governor.samples == 12 && run.changes == 4)

for (budget, samples) in [(12.0, 32), (8, 20)] {
  start(budget: budget)
  // A slow clock: fewer samples would not make it faster.
  run = draw(20_000) { _, _ in budget * 1.4 }
  expect("a slow clock: \(run.changes) changes", governor.samples == samples && run.changes == 0)
  srand48(3)
  run = draw(60_000) { _, _ in budget * 1.35 * (0.7 + 0.6 * drand48()) }
  expect("noise of 30 %: \(run.changes) changes", governor.samples == samples && run.changes == 0)
  run = draw(60) { _, frame in budget * (frame % 2 == 0 ? 0.8 : 2.6) }
  expect("every other frame too slow, and no change", run.changes > 0)
}

/// From the top step to 12 samples, without a try that failed.
func startLow() {
  start(budget: 12)
  draw(1000, until: { governor.samples == 12 }) { samples, _ in samples * 5 }
}
startLow()
run = draw(5000, until: { governor.samples == 32 }) { _, _ in 10 }
expect("from 12 to 32 samples in \(run.frames) frames", (1100...1250).contains(run.frames))
startLow()
draw(5000, until: { governor.samples == 32 }) { _, frame in frame % 250 == 100 ? 200 : 10 }
expect("one slow frame now and then keeps the samples low", governor.samples == 32)

// The same budget again is not a new one.
start(budget: 12)
draw(1000, until: { governor.samples == 24 }) { samples, _ in samples * 0.70 }
draw(50) { _, _ in 16 }
governor.budget = 12
expect("the same budget starts again", governor.samples == 24 && governor.frameTime > 15)

// Frames right after a pause are slow, whatever the load.
for _ in 0..<20 {
  governor.resume()
  draw(15) { _, frame in frame < 10 ? 40 : 16 }
}
expect("pauses change the samples", governor.samples == 24 && abs(governor.frameTime - 16) < 0.01)
// Regular pauses neither keep the samples low nor hide a load.
startLow()
for _ in 0..<25 {
  governor.resume()
  draw(200) { _, _ in 10 }
}
expect("pauses keep the samples low", governor.samples == 32)
start(budget: 12)
for _ in 0..<10 {
  governor.resume()
  draw(35) { samples, _ in samples * 0.70 }
}
expect("pauses hide a load", governor.samples == 24)

// Another size: the top step at once, no old times in the average, and the shortest wait.
start(budget: 12)
draw(60_000) { samples, _ in samples * 1.3 }
governor.restart()
expect("a new size does not start again", governor.samples == 32 && governor.frameTime == 0)
draw(1000, until: { governor.samples == 24 }) { _, _ in 40 }
run = draw(5000, until: { governor.samples == 32 }) { _, _ in 10 }
expect("after a new size: a step up in \(run.frames) frames", run.frames <= 310)
exit(failed ? 1 : 0)
SWIFT
swiftc -O "$here/Governor.swift" "$work/governor/main.swift" -o "$work/governor/check"
"$work/governor/check" >"$work/err" || fail "the samples do not follow the budget and the load"
pass "the samples follow the budget and the load"

# --- Live mode ------------------------------------------------------------------------------------------------

start_helper
[[ "$(head -1 "$work/out")" == "ready" ]] || fail "the first line is not 'ready'"
[[ "$(grep -c '^ready$' "$work/out")" -eq 1 ]] || fail "'ready' came more than once"
awk 'NR > 1 && $0 != "frame " ((NR - 2) % 6) " " (NR - 2) " 128 96" { exit 1 }' "$work/out" ||
  fail "the frame lines are wrong"
pass "ready, then frames in order"
[[ "$(stat -f %Lp "$frames")" == 700 ]] || fail "the frame folder is open to others"
has_size "$frames/0.rgba" $((128 * 96 * 4)) || fail "a frame has $(size_of "$frames/0.rgba") bytes"
[[ "$(od -An -v -tu1 "$frames/0.rgba" | tr -s ' ' '\n' | sort -u | wc -l)" -gt 50 ]] || fail "the frame is blank"
pass "frame files have the right size and a picture"

no_hand_is_up || fail "his hands are up before he is happy"
# He has carved nothing, so both hands are up only for half a second. A busy Mac may miss that once.
cheers() {
  printf 'mood idle\nmood happy\n' >&3
  within 2 hands_are_up
}
cheers || cheers || cheers || cheers || fail "he does not raise his hands when he is happy"
echo "mood idle" >&3
within 20 no_hand_is_up || fail "his hands stay up"
within 20 no_hand_is_out || fail "his hands are out before he waits"
echo "mood waiting" >&3
within 20 hands_are_out || fail "he does not hold out both hands when he waits"
# Every other mood takes the hands down again. A kind of work that he does not know, or none, is `working run`.
for mood in "working read" "working search" "working edit" "working run" working "working dance" nod thinking worry done idle; do
  echo "mood $mood" >&3
  within 20 no_hand_is_out || fail "his hands stay out after waiting: mood $mood"
  echo "mood waiting" >&3
  within 20 hands_are_out || fail "he does not hold out both hands after mood $mood"
done
echo "mood idle" >&3
within 20 no_hand_is_out || fail "his hands stay out after waiting"
pass "moods move him"

# On a slow or busy Mac 30 frames a second may be too many, so 5 are compared to what it can do.
most="$(frame_rate 30)"
echo "fps 5" >&3
ask_stats
rate="$(frame_rate 11)"
[[ $rate -le 60 && ($rate -ge 35 || $rate -ge $((most / 2))) ]] ||
  fail "$rate frames in ten seconds at 5 fps, and $most at 30"
# He holds out both hands within 3 frames and keeps them there. If he moved 0.1 s a frame it took 8.
printf 'fps 2\nmood waiting\n' >&3
ask_stats
before="$(count_frames)"
within 20 hands_are_out || fail "he does not hold out his hands at 2 fps"
count=$(($(count_frames) - before))
[[ $count -le 6 ]] || fail "he moves in slow motion at 2 fps: $count frames"
printf 'fps 30\nmood idle\n' >&3
pass "fps, in real time"

# A line that is too long, and commands that make no sense, change nothing.
{
  head -c 5000 /dev/zero | tr '\0' 'x'
  printf '\nsize 63 100\nsize 100 1025\nsize 100\nfps 0\nfps 61\nfps 99999999999999999999\nmood\nmood angry\nmood read\nmood happy now\n'
  printf 'budget 1\nbudget 31\nbudget nan\n\n'
} >&3
before="$(count_frames)"
within 20 has_frames $((before + 5)) || fail "nonsense stops the frames"
last_frame_ends_with "128 96" || fail "a size outside the limits is accepted"
pass "nonsense is ignored"

echo pause >&3
ask_stats
before="$(count_frames)"
sleep 0.6
[[ "$(count_frames)" -eq "$before" ]] || fail "frames keep coming while paused"
printf 'resume\nsize 200 100\n' >&3
within 20 has_frames $((before + 8)) || fail "no frames after resume"
last_frame_ends_with "200 100" || fail "the frame line does not tell the new size"
for slot in 0 1 2 3 4 5; do
  has_size "$frames/$slot.rgba" $((200 * 100 * 4)) || fail "slot $slot does not have the new size"
done
pass "pause, resume and size"
echo "size 1024 512" >&3
within 20 last_frame_ends_with "905 452" || fail "a large picture is not scaled down"
pass "large sizes are scaled down"

echo "size 384 340" >&3
for step in "8 20" "2 12" "12 32"; do
  echo "budget ${step% *}" >&3
  ask_stats
  [[ $samples -eq ${step#* } ]] || fail "a budget of ${step% *} ms gives $samples samples"
done
before="$(count_frames)"
within 60 has_frames $((before + 20)) || fail "no frames after a new size"
ask_stats
[[ $cost != 0.00 ]] || fail "stats does not tell the GPU time"
# The same plan once more changes nothing, also when another size was wanted for a moment. After a pause no new times
# come in for 5 s at 2 fps, so forgetting the old ones would show.
for sizes in 'size 384 340' 'size 200 100\nsize 384 340'; do
  before="$(count_frames)"
  printf "pause\nmood idle\nfps 2\nbudget 12\n$sizes\nresume\n" >&3
  within 20 has_frames $((before + 2)) || fail "no frames after the same plan"
  last_frame_ends_with "384 340" || fail "the last size does not count"
  ask_stats
  [[ $cost != 0.00 ]] || fail "the size he draws at already starts the governor again"
done
# A new size forgets the old times, and the first ten frames after a pause do not count: at 2 fps that is 5 s
# without a time.
printf 'fps 2\npause\nsize 200 100\nresume\n' >&3
within 20 last_frame_ends_with "200 100" || fail "no frame with the new size after a pause"
ask_stats
[[ $cost == 0.00 ]] || fail "a new size or a pause does not reach the governor: $cost ms"
echo "fps 30" >&3
pass "the budget sets the samples at once"

# A second helper on the same folder gives up, and the first one does not notice.
expect_refusal "in use by another renderer" run_with "$asset" "$frames"
before="$(count_frames)"
within 20 has_frames $((before + 8)) || fail "a second helper stops the first one"
[[ "$(find "$frames" -name '[0-5].rgba' | wc -l)" -eq 6 ]] || fail "a second helper removes the first one's files"
pass "two helpers cannot share a folder"

touch "$frames/keep.txt"
exec 3>&-
within 20 is_gone "$helper" || fail "the helper outlives its standard input"
[[ -f "$frames/keep.txt" ]] || fail "the helper removed a file that is not its own"
expect_refusal "holds other files" run_with "$asset" "$frames"
[[ -f "$frames/keep.txt" ]] || fail "a refused start removed a file"
rm "$frames/keep.txt"
expect_clean_exit "closing standard input ends it"

start_helper
kill -TERM "$helper"
expect_clean_exit "SIGTERM ends it"

start_helper
awk 'BEGIN { for (i = 0; i < 50000; i++) print "size " 64 + i % 900 " 300"; print "quit" }' >&3
expect_clean_exit "quit ends it, even behind a flood of commands"

# A helper that was killed leaves its files. The next one takes them over.
start_helper
kill -KILL "$helper"
wait "$helper" 2>/dev/null || true
[[ "$(count_files "$frames")" -ge 6 ]] || fail "the killed helper left nothing to clean up"
start_helper
echo quit >&3
expect_clean_exit "a crashed helper's files are reclaimed"

# Nobody reads the answers, and standard output is full: the helper still listens.
for ending in quit SIGTERM; do
  rm -f "$work/in" "$work/out"
  mkfifo "$work/in" "$work/out"
  exec 3<>"$work/in" 4<>"$work/out"
  "$app" run --assets "$asset" --shader "$shader" --out "$frames" <"$work/in" >"$work/out" 2>"$work/err" &
  helper=$!
  read -r _ <&4
  awk 'BEGIN { for (i = 0; i < 12000; i++) print "stats" }' >&3
  sleep 0.5
  if [[ $ending == quit ]]; then echo quit >&3; else kill -TERM "$helper"; fi
  expect_clean_exit "$ending ends it when nobody reads the answers"
  exec 4>&-
done
rm "$work/out"

# Standard input and output are one socket, which makes the input non-blocking as well.
perl -MSocket -MPOSIX=dup2 -e '
  socketpair(my $ours, my $theirs, AF_UNIX, SOCK_STREAM, PF_UNSPEC) or die "no socketpair\n";
  my $helper = fork() // die "no fork\n";
  if (!$helper) {
    close $ours;
    dup2(fileno($theirs), $_) for 0, 1;
    exec @ARGV or die "cannot start the helper\n";
  }
  close $theirs;
  alarm 30;
  my ($frames, $answers) = (0, 0);
  while (defined(my $line = <$ours>)) {
    $answers++ if $line =~ /^stats/;
    next unless $line =~ /^frame/;
    $frames++;
    syswrite $ours, "stats\n" if $frames == 5;
    syswrite $ours, "quit\n" if $frames == 10;
  }
  waitpid $helper, 0;
  die "status $?, $frames frames, $answers answers\n" unless $? == 0 && $frames >= 10 && $answers == 1;
' "$app" run --assets "$asset" --shader "$shader" --out "$frames" 2>"$work/err" ||
  fail "one socket for input and output does not work"
pass "one socket for input and output"

# Standard output breaks: `head` leaves after one line while standard input stays open.
for command in resume pause; do
  rm -f "$work/ended" "$work/in"
  mkfifo "$work/in"
  exec 3<>"$work/in"
  echo "$command" >&3
  {
    run_with "$asset" "$frames" <"$work/in" 2>"$work/err"
    touch "$work/ended"
  } | head -1 >/dev/null &
  within 20 test -e "$work/ended" || fail "the helper outlives its reader (after $command)"
  [[ "$(count_files "$frames")" -eq 0 ]] || fail "frame files are left behind after a broken pipe"
  exec 3>&-
  pass "a broken standard output ends it (after $command)"
done

# The parent dies, but standard input and output stay open because this script holds them.
rm -f "$work/in"
mkfifo "$work/in"
exec 3<>"$work/in"
# The parent waits for five frames.
bash -c '"$0" run --assets "$1" --shader "$2" --out "$3" <&3 & echo $! >"$4"
  for ((i = 0; i < 400; i++)); do
    if [[ "$(grep -c "^frame" "$5")" -ge 5 ]]; then break; fi
    sleep 0.05
  done' "$app" "$asset" "$shader" "$frames" "$work/pid" "$work/out" >"$work/out" 2>"$work/err"
helper="$(cat "$work/pid")"
has_frames 5 || fail "no frames arrived in the parent test"
within 20 is_gone "$helper" || fail "the helper outlives its parent"
helper=""
[[ "$(count_files "$frames")" -eq 0 ]] || fail "frame files are left behind after the parent died"
exec 3>&-
pass "a dead parent ends it"

# --- The work stone's stages ----------------------------------------------------------------------------------

mkdir "$work/stages"
cat >"$work/stages/main.swift" <<'SWIFT'
import CryptoKit
import Foundation
import simd

struct RendererError: Error {
  var message: String
  var exitCode: Int32
  init(_ message: String, exitCode: Int32 = 1) { (self.message, self.exitCode) = (message, exitCode) }
  static let outOfMemory = RendererError("the GPU is out of memory")
}

var failed = false
func expect(_ what: String, _ isTrue: Bool) {
  if !isTrue { print(what); failed = true }
}

/// A stage with its points where the renderer puts them, but around the star's middle.
struct Stage {
  var points: [Vec3] = []
  var normals: [Vec3] = []
  /// How freshly the stone is cut there, 0...255.
  var freshness: [UInt8] = []
  var triangles: [SIMD3<Int>] = []

  init(_ mesh: Asset.PackedMesh) {
    let (vertices, indices) = (Data(mesh.vertices), Data(mesh.indices))
    func number(_ data: Data, _ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
    points = stride(from: 0, to: vertices.count, by: Asset.vertexSize).map { at in
      let unit = Vec3((0..<3).map { Float(number(vertices, at + $0 * 2)) / 65_535 })
      return mesh.boxLow + unit * mesh.boxSize - StarPose.center
    }
    // The same as `unpackNormal` in trace.metal.
    normals = stride(from: 0, to: vertices.count, by: Asset.vertexSize).map { at in
      let p = SIMD2((6..<8).map { max(Float(Int8(bitPattern: vertices[at + $0])) / 127, -1) })
      let z = 1 - abs(p.x) - abs(p.y)
      guard z < 0 else { return normalize(Vec3(p.x, p.y, z)) }
      return normalize(
        Vec3((1 - abs(p.y)) * (p.x < 0 ? -1 : 1), (1 - abs(p.x)) * (p.y < 0 ? -1 : 1), z))
    }
    freshness = stride(from: 13, to: vertices.count, by: Asset.vertexSize).map { vertices[$0] }
    triangles = stride(from: 0, to: indices.count, by: 6).map { at in
      SIMD3(number(indices, at), number(indices, at + 2), number(indices, at + 4))
    }
  }

  var volume: Float {
    triangles.reduce(0) { $0 + dot(points[$1.x], cross(points[$1.y], points[$1.z])) / 6 }
  }

  /// How far the surface is from the star's middle in a direction.
  func reach(toward direction: Vec3) -> Float {
    var reach: Float = 0
    for t in triangles {
      let (a, edge1, edge2) = (points[t.x], points[t.y] - points[t.x], points[t.z] - points[t.x])
      let h = cross(direction, edge2)
      let det = dot(edge1, h)
      guard abs(det) > 1e-12 else { continue }
      let u = -dot(a, h) / det
      guard u >= -1e-3, u <= 1.001 else { continue }
      let q = cross(-a, edge1)
      let v = dot(direction, q) / det
      if v >= -1e-3, u + v <= 1.001 { reach = max(reach, dot(edge2, q) / det) }
    }
    return reach
  }
}

let asset = try Asset(contentsOf: CommandLine.arguments[1])
let stages = (0...MeshSlot.lastStage).map { Stage(asset.meshes[MeshSlot.workStone(stage: $0)]) }
let place = Rig.workPlace + StarPose.center
expect("\(StarPose.grips.count) grips", StarPose.grips.count == MeshSlot.lastStage + 1)
let isVerbose = CommandLine.arguments.count > 3

// Pinned: the stone he starts with was there before the stages, and they are cut out of it.
var hash = SHA256()
hash.update(data: asset.meshes[MeshSlot.workStone].vertices)
hash.update(data: asset.meshes[MeshSlot.workStone].indices)
let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
expect("stage 0 is another stone: \(digest)", digest == "1f646838b0200ca9b44b1305484d21a3d58e184b891d5403439e47c8eede78d1")

expect("stage 0 has fresh cuts", stages[0].freshness.allSatisfy { $0 == 0 })

let tracer = try Tracer(
  asset: asset, shaderPath: CommandLine.arguments[2], width: 128, height: 113, samples: 64)
/// A stone's alpha tells how much light a white floor would add to it. It hardly ever falls below this.
let solid: UInt8 = 230
/// The average colour of a stage alone in the light, seen from its front.
func color(of stage: Int) throws -> Vec3 {
  let toFront = float3x3(Camera.right, Camera.up, -Camera.forward) * StarPose.axes.transpose
  var parts = Rig().parts()
  for i in parts.indices { parts[i].position.y = -50 }
  parts[Rig.workStonePart] = Part(
    mesh: MeshSlot.workStone(stage: stage), limb: 9, rotation: toFront,
    position: Camera.eye + Camera.forward * 2.5 - toFront * StarPose.center)
  let picture = try tracer.render(parts, frame: 0)
  var (sum, count) = (Vec3.zero, Float(0))
  for at in stride(from: 0, to: picture.count, by: 4) where picture[at + 3] >= solid {
    sum += Vec3(Float(picture[at]), Float(picture[at + 1]), Float(picture[at + 2]))
    count += 1
  }
  return sum / max(count, 1)
}
let oldColor = try color(of: 0)

for k in 1..<stages.count {
  let (stage, before) = (stages[k], stages[k - 1])
  // Nothing grows. Half a pixel is 0.004.
  let hair = stage.points.map { length($0) - before.reach(toward: normalize($0)) }.max()!
  expect("stage \(k) sticks \(hair) out of the one before it", hair < 0.004)
  let left = stage.volume / before.volume
  expect("stage \(k) keeps \(left) of the one before it", (0.6...0.85).contains(left))

  // Its cuts face outward, or they would be black, and they are paler than the old skin but of the same stone.
  let cut = stage.points.indices.filter { stage.freshness[$0] > 0 }
  expect("stage \(k) has no fresh cuts", (stage.freshness.max() ?? 0) > 128)
  let inward = cut.filter { dot(stage.normals[$0], stage.points[$0]) <= 0 }.count
  expect("\(inward) cut points of stage \(k) face inward", inward == 0)
  let new = try color(of: k)
  let (paler, tint) = (new.sum() / oldColor.sum(), new.x / new.z / (oldColor.x / oldColor.z))
  expect("stage \(k) is \(paler) times as bright as the first", (1.3...1.8).contains(paler))
  expect("the cuts of stage \(k) have another colour: \(tint)", (0.99...1.04).contains(tint))

  // It rests a little way into the ground with a flat side that reaches to the left and to the right of its middle.
  let lowest = stage.points.map(\.y).min()! + place.y
  expect("stage \(k) is \(lowest) above the ground", (-0.015 ... -0.005).contains(lowest))
  let resting = stage.points.filter { $0.y + place.y < lowest + 0.0005 }
  let (left0, right0) = (resting.map(\.x).min()!, resting.map(\.x).max()!)
  expect("stage \(k) stands on one foot: \(left0) to \(right0)", left0 < -0.04 && right0 > 0.04)
  // The top is as high as before, or a little lower.
  let sinks = before.points.map(\.y).max()! - stage.points.map(\.y).max()!
  expect("stage \(k) is \(sinks) lower than the one before it", (-0.0005...0.012).contains(sinks))
  // A hand finds the stone where the grip says, and comes from below.
  for (k, stage) in [(k - 1, before), (k, stage)] {
    let grip = StarPose.grips[k]
    let way = grip.point - StarPose.center
    let gap = length(way) - stage.reach(toward: normalize(way))
    expect("the grip of stage \(k) is \(gap) off its surface", abs(gap) < 0.004)
    expect("the hand under stage \(k) does not point up", way.y < 0 && grip.direction.y > 0.9)
  }
  if isVerbose { print(k, hair, left, lowest, left0, right0, sinks, paler, tint) }
}

// The last one is a star: five arms, and between them the edge is much closer to its middle.
let star = stages.last!
let rim = (0..<360).map { degrees -> Float in
  let angle = Float(degrees) * .pi / 180
  return star.reach(toward: StarPose.axes * Vec3(cos(angle), sin(angle), 0))
}
let middle = (rim.max()! + rim.min()!) / 2
let arms = rim.indices.filter { rim[$0] >= middle && rim[($0 + 359) % 360] < middle }.count
expect("the star has \(arms) arms", arms == 5)
expect("the star's arms are short: \(rim.min()!) to \(rim.max()!)", rim.min()! < 0.6 * rim.max()!)
let across = star.points.map { dot($0, StarPose.axes.columns.0) }
// 36 pixels, where one is 0.0085 on the ground before him.
expect("the star is \(across.max()! - across.min()!) wide", across.max()! - across.min()! > 0.306)
if isVerbose { print(arms, rim.min()!, rim.max()!, across.max()! - across.min()!) }

// The lens follows the stone when he holds it close to the camera: its edge is as sharp there as further back.
func softness(at distance: Float) throws -> Float {
  let sharp = try Tracer(
    asset: asset, shaderPath: CommandLine.arguments[2], width: 384, height: 340, samples: 64)
  var parts = Rig().parts()
  for i in parts.indices { parts[i].position.y = -50 }
  let empty = Array(try sharp.render(parts, frame: 0))
  parts[Rig.workStonePart].position = Camera.eye + Camera.forward * distance
  let picture = Array(try sharp.render(parts, frame: 0))
  // It is in the middle of the picture. Further down is its shadow.
  let reach = Int(0.27 * 170 / tan(Camera.fieldOfView / 2) / distance)
  let alphas = (170 - reach..<170 + reach).flatMap { y in (192 - reach..<192 + reach).map { (y * 384 + $0) * 4 + 3 } }
    .filter { picture[$0] > empty[$0] + 8 }.map { picture[$0] }
  // The soft pixels around it, compared to how wide it is.
  return Float(alphas.filter { $0 < 220 }.count) / Float(alphas.filter { $0 >= 220 }.count).squareRoot()
}
let (near, far) = (try softness(at: 6.2), try softness(at: 7.25))
if isVerbose { print("softness", near, far) }
expect("the stone's edge is blurred close to the camera: \(near), and \(far) further back", near < 1.35 * far)

// In the shadow of his arm the hammer on the ground stays a stone and does not become a hole.
let whole = try Tracer(asset: asset, shaderPath: CommandLine.arguments[2], width: 384, height: 340, samples: 64)
var searcher = Rig()
searcher.setMood(.search)
var shades: [Float] = []
for _ in 0..<4 {
  searcher.advance(steps: 180)
  let parts = searcher.parts()
  var without = parts
  without[Rig.hammerPart].position.y = -50
  let (with, empty) = (Array(try whole.render(parts, frame: 0)), Array(try whole.render(without, frame: 0)))
  // Only where it stands before nothing but the ground.
  for at in stride(from: 0, to: with.count, by: 4) where with[at + 3] >= solid && empty[at + 3] < 200 {
    shades.append(0.21 * Float(with[at]) + 0.72 * Float(with[at + 1]) + 0.07 * Float(with[at + 2]))
  }
}
shades.sort()
if isVerbose { print("hammer", shades.count, shades[shades.count / 20], shades[shades.count / 4], shades[shades.count / 2]) }
expect("only \(shades.count) pixels of the hammer", shades.count > 600)
expect("the hammer's shadow is \(shades[shades.count / 4]) bright", shades[shades.count / 4] > 10)

// His shadow fades out before the border of the picture: on a light terminal one that is cut off shows as a line.
for mood in [Mood.edit, .waiting, .done] {
  var rig = Rig()
  rig.setMood(mood)
  rig.advance(steps: 480)
  let picture = Array(try whole.render(rig.parts(), frame: 0))
  func alpha(_ x: Int, _ y: Int) -> Int { Int(picture[(y * 384 + x) * 4 + 3]) }
  let border = ((0..<384).flatMap { [alpha($0, 0), alpha($0, 339)] } + (0..<340).flatMap { [alpha(0, $0), alpha(383, $0)] }).max()!
  let below = (100..<284).map { alpha($0, 290) }.max()!
  if isVerbose { print("border", mood, border, "below him", below) }
  expect("\(mood): the ground is cut off with \(border) of 255", border <= 1)
  expect("\(mood): there is no ground left below him: \(below)", below > 40)
}

// A pebble in his shadow gets light from around it, more on a light terminal, and is still darker than in the light.
func pebble(isShaded: Bool) throws -> (light: Float, dark: Float) {
  let all = Rig().parts()
  let place = all[Rig.litterParts.lowerBound]
  var parts = all
  for i in parts.indices { parts[i].position.y = -50 }
  // The shell between it and the key light, outside the picture's middle where the pebble is.
  if isShaded {
    parts[0].position = place.position + 3 * normalize(Camera.right * -0.66 + Vec3(0, 0.88, 0) - Camera.forward * 0.34)
  }
  let empty = Array(try whole.render(parts, frame: 0))
  parts[Rig.litterParts.lowerBound] = place
  let picture = Array(try whole.render(parts, frame: 0))
  let at = stride(from: 0, to: picture.count, by: 4).filter { picture[$0 + 3] >= solid && empty[$0 + 3] < 200 }
  expect("only \(at.count) pixels of the pebble", at.count > 25)
  func brightness(on background: Float) -> Float {
    at.reduce(0) { sum, at in
      let color = 0.21 * Float(picture[at]) + 0.72 * Float(picture[at + 1]) + 0.07 * Float(picture[at + 2])
      let alpha = Float(picture[at + 3]) / 255
      return sum + color * alpha + background * (1 - alpha)
    } / Float(max(1, at.count))
  }
  return (brightness(on: 255), brightness(on: 38))
}
let (lit, shaded) = (try pebble(isShaded: false), try pebble(isShaded: true))
if isVerbose { print("pebble", lit, shaded) }
expect("on light a pebble falls from \(lit.light) to \(shaded.light) in the shadow", (0.45...0.75).contains(shaded.light / lit.light))
expect("on dark a pebble falls from \(lit.dark) to \(shaded.dark) in the shadow", (0.36...0.70).contains(shaded.dark / lit.dark))
expect("a light floor adds only \(shaded.light - shaded.dark) to a pebble in the shadow", shaded.light - shaded.dark > 6)
exit(failed ? 1 : 0)
SWIFT
sources=()
for file in "$here"/*.swift; do
  if [[ "$file" != */main.swift ]]; then sources+=("$file"); fi
done
swiftc -O -whole-module-optimization "${sources[@]}" "$work/stages/main.swift" -o "$work/stages/check"
"$work/stages/check" "$asset" "$shader" >"$work/err" 2>&1 || fail "the work stone's stages do not fit together"
pass "the work stone turns into a star, only gets smaller, and its cuts are pale stone"

# --- What he does with it -------------------------------------------------------------------------------------

mkdir "$work/watch"
cat >"$work/watch/main.swift" <<'SWIFT'
import Foundation
import simd

struct RendererError: Error {
  var message: String
  var exitCode: Int32
  init(_ message: String, exitCode: Int32 = 1) { (self.message, self.exitCode) = (message, exitCode) }
  static let outOfMemory = RendererError("the GPU is out of memory")
}

var failed = false
func expect(_ what: String, _ isTrue: Bool) {
  if !isTrue { print(what); failed = true }
}

let asset = try Asset(contentsOf: CommandLine.arguments[1])
let isVerbose = CommandLine.arguments.count > 2

func allPoints(of slot: Int) -> [Vec3] {
  let mesh = asset.meshes[slot]
  let bytes = Data(mesh.vertices)
  return stride(from: 0, to: bytes.count, by: Asset.vertexSize).map { at in
    let unit = Vec3(
      (0..<3).map { Float(Int(bytes[at + $0 * 2]) | Int(bytes[at + $0 * 2 + 1]) << 8) / 65_535 })
    return mesh.boxLow + unit * mesh.boxSize
  }
}

/// The outermost points of every stage: the furthest one in each of many directions.
let outlines: [[Vec3]] = (0...MeshSlot.lastStage).map { stage in
  let points = allPoints(of: MeshSlot.workStone(stage: stage))
  return (0..<150).map { i in
    let (y, angle) = (1 - (Float(i) + 0.5) / 75, Float(i) * 2.39996)
    let direction = Vec3(cos(angle) * (1 - y * y).squareRoot(), y, sin(angle) * (1 - y * y).squareRoot())
    return points.max { dot($0, direction) < dot($1, direction) }!
  }
}

/// The same for the hammer stone.
let hammerPoints: [Vec3] = {
  let points = allPoints(of: MeshSlot.hammerStone)
  return (0..<150).map { i in
    let (y, angle) = (1 - (Float(i) + 0.5) / 75, Float(i) * 2.39996)
    let direction = Vec3(cos(angle) * (1 - y * y).squareRoot(), y, sin(angle) * (1 - y * y).squareRoot())
    return points.max { dot($0, direction) < dot($1, direction) }!
  }
}()

/// How far a point is outside one of his stones, about; negative inside. The long stones have blunt ends.
func gap(_ part: Part, _ point: Vec3) -> Float {
  let half = stoneHalfSizes[part.mesh]
  let p = part.rotation.transpose * (point - part.position) / half
  let round = p.x * p.x + p.z * p.z
  return ((round * round + p.y * p.y * p.y * p.y).squareRoot().squareRoot() - 1) * min(half.x, half.z)
}

/// How deep a point is inside a stone without deep notches, which is every stage before the star; negative outside.
let hulls: [(direction: [Vec3], reach: [Float])] = outlines.map { points in
  let directions = (0..<150).map { i -> Vec3 in
    let (y, angle) = (1 - (Float(i) + 0.5) / 75, Float(i) * 2.39996)
    return Vec3(cos(angle) * (1 - y * y).squareRoot(), y, sin(angle) * (1 - y * y).squareRoot())
  }
  return (directions, directions.map { direction in points.map { dot($0, direction) }.max()! })
}
func depth(of point: Vec3, inStage stage: Int) -> Float {
  let (directions, reach) = hulls[stage]
  var depth = Float.infinity
  for i in directions.indices {
    depth = min(depth, reach[i] - dot(point, directions[i]))
    if depth < 0 { break }
  }
  return depth
}

/// The outermost points of the stones his arms are made of.
let limbPoints: [Int: [Vec3]] = {
  var found: [Int: [Vec3]] = [:]
  for part in Rig().parts()[1..<19] where found[part.mesh] == nil {
    let points = allPoints(of: part.mesh)
    found[part.mesh] = (0..<60).map { i in
      let (y, angle) = (1 - (Float(i) + 0.5) / 30, Float(i) * 2.39996)
      let direction = Vec3(cos(angle) * (1 - y * y).squareRoot(), y, sin(angle) * (1 - y * y).squareRoot())
      let half = stoneHalfSizes[part.mesh]
      return points.max { dot($0 / half, direction) < dot($1 / half, direction) }!
    }
  }
  return found
}()

func degrees(_ a: float3x3, _ b: float3x3) -> Float {
  let turn = simd_quatf(a.transpose * b)
  return 2 * atan2(length(turn.imag), abs(turn.real)) * 180 / .pi
}

/// Follows the work stone through whatever he does, looking mostly at where the stones are.
struct Watch {
  static let stageBlows = [2, 5, 9, 14, 20]
  static let leftHand = 12..<19  // the knuckle and the fingers

  var rig: Rig
  var last: [Part]
  var time: Float = 0
  /// Hard blows since the stone was fresh, and swaps for a fresh one.
  var (blows, swaps) = (0, 0)
  /// When it last left the ground, and since when he shows this kind of work.
  var (upSince, kindSince): (Float, Float) = (-9, 0)
  /// When he last started back.
  var startedBack: Float = -9
  /// Since when his arms are crossed or on their way there, and when he last uncrossed them.
  var (stoppedAt, uncrossedAt): (Float, Float) = (-9, -9)
  /// Every kind of work he showed, and how long.
  var kinds: [(kind: Mood, time: Float)] = []
  /// When the hammer last came down fast.
  private var fallTime: Float = 0
  /// How long the hammer has not moved.
  var hammerStill: Float = 9
  private var lastWay: Float = 0
  /// The last moves of the stone and of the left hand.
  private var lastMoves = (stone: Vec3.zero, hand: Vec3.zero)
  /// How the stone saw the hand at the last look at it.
  var grip: [Vec3]?
  /// When something hit the stone, and how far that moved it.
  var hits: [(time: Float, size: Float)] = []
  /// The stones right before and after every swap.
  var swapViews: [(before: [Part], after: [Part])] = []
  /// The worst of everything, with the time of it.
  var worst: [String: (value: Float, time: Float, mood: Mood)] = [:]

  init(seed: UInt32 = 7) {
    rig = Rig(seed: seed)
    last = rig.parts()
  }

  var stage: Int { Self.stage(last[Rig.workStonePart]) }
  static func stage(_ stone: Part) -> Int {
    stone.mesh == MeshSlot.workStone ? 0 : stone.mesh - MeshSlot.carvedStone + 1
  }
  var stone: Vec3 { last[Rig.workStonePart].position }
  var hammer: Vec3 { last[Rig.hammerPart].position }
  /// The knuckles of the right hand and of the left one.
  var right: Vec3 { last[3].position }
  var left: Vec3 { last[12].position }

  mutating func note(_ name: String, _ value: Float) {
    if value > worst[name]?.value ?? -1 { worst[name] = (value, time, rig.mood) }
  }

  /// Where the stone stands on his shell, as the shell sees it, and how often he put it there.
  var perch: (place: Vec3, turn: float3x3)?
  var perches = 0

  mutating func show(_ mood: Mood, _ seconds: Float) {
    if !(mood.isWork && rig.mood.isWork) { kindSince = time }
    if mood == .stumble && rig.mood != .stumble { startedBack = time }
    if mood == .stopped && rig.mood != .stopped { stoppedAt = time }
    if mood != .stopped && rig.mood == .stopped && time - stoppedAt > 3.5 { uncrossedAt = time }
    rig.setMood(mood)
    for _ in 0..<Int((seconds * Rig.stepsPerSecond).rounded()) { step() }
  }

  mutating func step() {
    let (wasCarrying, oldKind, isWork) = (rig.isCarrying, rig.kind, rig.mood.isWork)
    rig.advance(steps: 1)
    time += 1 / Rig.stepsPerSecond
    let parts = rig.parts()
    defer { last = parts }
    if isWork && rig.kind != oldKind {
      kinds.append((oldKind, time - kindSince))
      kindSince = time
    }
    let (stone, before) = (parts[Rig.workStonePart], last[Rig.workStonePart])
    let (stage, oldStage) = (Self.stage(stone), Self.stage(before))
    let isUp = rig.isCarrying
    let way = distance(stone.position, before.position)
    let offset = distance(stone.position, rig.stoneRest)
    // A knock also moves the stone in his hand.
    let isHit = isUp == wasCarrying && !(stage < oldStage) && way > 0.004 && lastWay < 0.002 && (isUp || offset > 0.004)
    lastWay = way
    // Whatever moves, starts and stops softly. Only a blow or a knock may jerk it, and a hop his stretched arm.
    var moves = (stone: stone.position - before.position, hand: parts[12].position - last[12].position)
    if stage < oldStage { moves.stone = lastMoves.stone }  // that is another stone
    if rig.impact < 0.001 {
      note(rig.mood == .happy ? "cheer-jerk" : "stone-jerk", distance(moves.stone, lastMoves.stone))
      // When he starts back his hand leaves the stone at once.
      let isStarting = time - startedBack < 0.9
      note(rig.mood == .happy ? "cheer-jerk" : isStarting ? "start-jerk" : "hand-jerk", distance(moves.hand, lastMoves.hand))
    }
    lastMoves = moves
    let hammer = parts[Rig.hammerPart]
    let turned = degrees(hammer.rotation, last[Rig.hammerPart].rotation)
    let hammerWay = distance(hammer.position, last[Rig.hammerPart].position)
    // One that lay still does not jump into his hand.
    if hammerStill > 0 { note("hammer-start", hammerWay) }
    hammerStill = hammerWay < 1e-5 && turned < 0.05 ? hammerStill + 1 / Rig.stepsPerSecond : 0
    note("hammer-jump", hammerWay)
    note("hammer-spin", turned)
    // Only the edge it stands on is in the ground.
    let isLow = hammer.position.y < 0.5
    if isLow { note("hammer-sunk", -hammerPoints.map { hammer.position.y + dot($0, hammer.rotation.transpose.columns.1) }.min()!) }
    note("stones", Float(abs(parts.filter { $0.limb == 9 }.count - 2)))

    // The stage follows from the hard blows alone, and only an edit has those. Such a blow hits the stone while the
    // hammer is still coming down, not when it has already come to rest on it.
    if last[Rig.hammerPart].position.y - hammer.position.y > 0.02 { fallTime = time }
    if isHit {
      hits.append((time, way))
      if way > 0.0185 {
        note("late-hit", time - fallTime)
        blows += 1
        expect("a hard blow in \(rig.kind)", rig.kind == .edit)
      }
    }
    if stage == 0 && oldStage > 0 {
      (blows, grip) = (0, nil)
      swaps += 1
      swapViews.append((last, parts))
    } else {
      note(isHit ? "hit" : "jump", way)
      if !isHit { note(isUp ? "spin" : "snap", degrees(before.rotation, stone.rotation)) }
    }
    // It is heavy, and settles softly.
    if isUp && !wasCarrying { upSince = time }
    let height = before.position.y - rig.stoneRest.y
    if isUp && time - upSince > 0.3 && height > 0.001 && height < 0.045 && stone.position.y < before.position.y {
      note("landing", before.position.y - stone.position.y)
    }
    // On his shell it stands still, whatever he does, and touches it.
    if rig.isPerched {
      let place = parts[0].rotation.transpose * (stone.position - parts[0].position)
      let turn = parts[0].rotation.transpose * stone.rotation
      if let perch { note("slides", distance(place, perch.place) + degrees(perch.turn, turn) / 90) }
      // Compared to how he put it there, so that slow sliding counts too.
      if perch == nil {
        perches += 1
        perch = (place, turn)
      }
    } else {
      perch = nil
    }
    let wanted = (Self.stageBlows.lastIndex { $0 <= blows } ?? -1) + 1
    note("wrong-stage", Float(abs(stage - wanted)))

    // From the first carved stage on its front looks at the camera, unless the hand is on it.
    let hand = parts[Self.leftHand]
    let nearest = hand.map { distance($0.position, stone.position) }.min()!
    if stage >= 2 && !isUp && nearest > 0.33 { note(!rig.isPerched ? "front" : stage >= 3 ? "front-on-shell" : "lying", degrees(stone.rotation, matrix_identity_float3x3)) }

    guard Int((time * Rig.stepsPerSecond).rounded()) % 4 == 0 else { return }
    let points = outlines[stage].map { stone.position + stone.rotation * $0 }
    note(stage < 2 ? "rough-sunk" : "sunk", -points.map(\.y).min()!)
    if isUp {
      let seen = hand.map { stone.rotation.transpose * ($0.position - stone.position) }
      // He changes his grip only while the stone turns. The hand never opens or goes through.
      let shift = zip(seen, grip ?? seen).map { distance($0, $1) }.max()!
      let speed = way * Rig.stepsPerSecond + degrees(before.rotation, stone.rotation) * Rig.stepsPerSecond / 90
      note(speed < 0.8 ? "slip" : "regrip", shift)
      grip = seen
      let nearest = hand.dropFirst().map { finger in points.map { gap(finger, $0) }.min()! }.min()!
      note("loose", nearest)
      note("pierced", -nearest)
      // Once it is where he wants it the hand hardly presses into it.
      if speed < 0.25 && time - upSince > 1 { note("held-pierced", -nearest) }
    } else {
      grip = nil
    }
    lookAtHands(parts, stone: points)
    let shell = ShellSpace(position: parts[0].position, rotation: parts[0].rotation)
    let sunk = points.map { shell.depth(of: $0) }.max()!
    if rig.isHammerFalling {
      let depth = hammerPoints.map { shell.depth(of: hammer.position + hammer.rotation * $0) }.max()!
      note("hammer-in-shell", depth)
    }
    note(!rig.isPerched ? (stage == 0 ? "rough-in-shell" : "in-shell") : stage == 0 ? "rough-on-shell" : "on-shell", sunk)
    if rig.isPerched { note("gap", -sunk) }
    // The hands themselves may touch it.
    for part in parts[1..<Rig.hammerPart] where part.limb > 1 && distance(part.position, stone.position) < 1 {
      note("in-limb", -points.map { gap(part, $0) }.min()!)
    }
  }

  /// How deep his forearms and hands are in what they may only touch: the work stone, also while it lies on the ground
  /// and nobody holds it, the hammer, and each other. A hand that lies on a stone presses into it a little.
  private mutating func lookAtHands(_ parts: [Part], stone points: [Vec3]) {
    let name = rig.mood == .stopped || rig.mood == .stumble ? "\(rig.mood)-" : ""
    let hammer = parts[Rig.hammerPart]
    let stone = parts[Rig.workStonePart]
    let stage = Self.stage(stone)
    let knocker = hammerPoints.map { hammer.position + hammer.rotation * $0 }
    for arm in 0..<2 {
      for part in parts[(2 + 9 * arm)..<(10 + 9 * arm)] {
        if distance(part.position, parts[Rig.workStonePart].position) < 1 {
          note(name + (rig.isCarrying ? "hand-in-held-stone" : "hand-in-stone"), -points.map { gap(part, $0) }.min()!)
        }
        if !rig.isCarrying && !rig.isPerched && stage < 3 && distance(part.position, stone.position) < 0.8 {
          let back = stone.rotation.transpose
          for point in limbPoints[part.mesh]! {
            note(name + "hand-inside", depth(of: back * (part.position + part.rotation * point - stone.position), inStage: stage))
          }
        }
        if distance(part.position, hammer.position) < 1 { note(name + (arm == 0 ? "hand-in-hammer" : "left-in-hammer"), -knocker.map { gap(part, $0) }.min()!) }
      }
    }
    for left in parts[11..<19] {
      for right in parts[2..<10] where distance(left.position, right.position) < 1 {
        let inRight = limbPoints[left.mesh]!.map { gap(right, left.position + left.rotation * $0) }.min()!
        let inLeft = limbPoints[right.mesh]!.map { gap(left, right.position + right.rotation * $0) }.min()!
        note(name + "arm-in-arm", -min(inRight, inLeft))
        // The outer arm goes first.
        if rig.mood != .stopped && time - uncrossedAt < 1 { note("uncrossing", -min(inRight, inLeft)) }
      }
    }
  }

  /// How far a hand's fingertips are from its knuckle, compared to stretched fingers: small in a closed hand.
  func reach(ofHand arm: Int) -> Float {
    (0..<3).map { distance(last[3 + 9 * arm].position, last[5 + 9 * arm + 2 * $0].position) }.max()!
  }

  /// Whether he does what this mood is about, some seconds after it came.
  func isAtIt(_ mood: Mood) -> String? {
    let isDown = !rig.isCarrying && distance(stone, rig.stoneRest) < 0.03
    // It stands where he put it, or it lies there after he dropped it.
    let lies = abs(last[Rig.hammerPart].rotation.columns.1.y) < 0.02 && hammer.y < 0.13
    let isHammerDown = hammerStill > 0.1 && (distance(hammer, Watch.hammerRest) < 0.001 || lies)
    // On his shell with no hand at it, and both hands on the ground.
    let isUp = rig.isPerched && !rig.isCarrying && stone.y > 1.9 && left.y < 0.45 && right.y < 0.45
    let isStill = isDown || rig.isPerched && !rig.isCarrying
    let isClose = rig.isCarrying && stone.y > 0.6 && stone.y < 0.95 && stone.z < 1.5
    switch mood {
    case .idle: return isDown && isHammerDown ? nil : "the stones are not in their places"
    case .waiting:
      let areOpen = left.x < -0.95 && right.x > 0.95 && left.y > 1.2 && right.y > 1.1
      return isStill && (isHammerDown || rig.isHammerFalling) && areOpen ? nil : "he does not ask with both hands empty"
    case .thinking: return isDown && isHammerDown ? nil : "the stones are not on the ground"
    case .worry:
      return isStill && isHammerDown ? nil : "the stones are not in their places"
    case .stopped:
      // His forearms cross before the shell: each hand is on the other's side, the left one in front of the right one, and
      // both are far off the ground. The stones lie where he left them.
      let areCrossed = left.x - right.x > 0.30 && min(left.y, right.y) > 0.65 && max(left.y, right.y) < 1.6 && left.z > right.z + 0.10
      let areClosed = max(reach(ofHand: 0), reach(ofHand: 1)) < 0.24
      return isDown && isHammerDown && areCrossed && areClosed ? nil : "he does not wait with his arms crossed"
    case .stumble:
      let isOnStone = isDown && distance(left, stone) < 0.55 || isClose
      return isOnStone && isHammerDown && last[0].position.y > 1.05 ? nil : "he does not look at the stone"
    case .nod: return isStill || isClose ? nil : "the stone is somewhere"
    case .done, .happy: return isUp && isHammerDown ? nil : "the stone is not on his shell"
    case .read: return isClose && isHammerDown ? nil : "he does not hold the stone close"
    case .search: return isDown && isHammerDown && right.y < 0.45 && right.z > 1.2 ? nil : "he does not search"
    case .edit:
      let last = hits.last { $0.size > 0.008 }?.time ?? -99
      return isDown && !isHammerDown && time - last < 5.5 ? nil : "he does not strike"
    case .run: return isDown && !isHammerDown && (0.40...1.2).contains(hammer.y) ? nil : "he does not wait with the hammer"
    }
  }
  static let hammerRest = Rig().parts()[Rig.hammerPart].position

  /// How much of the stone shows, seen from the camera, from 0 to 1.
  static func visiblePart(_ parts: [Part]) -> Float {
    let stone = parts[Rig.workStonePart]
    let stage = stone.mesh == MeshSlot.workStone ? 0 : stone.mesh - MeshSlot.carvedStone + 1
    let shell = ShellSpace(position: parts[0].position, rotation: parts[0].rotation)
    let open = outlines[stage].filter { point in
      let start = stone.position + stone.rotation * point
      let toCamera = normalize(Camera.eye - start)
      return !(1...150).contains { i in
        let p = start + toCamera * Float(i) * 0.02
        return shell.depth(of: p) > 0 || parts[1..<Rig.hammerPart].contains { gap($0, p) < 0 }
      }
    }
    return Float(open.count) / Float(outlines[stage].count)
  }
}

extension Watch {
  /// How much of a forearm and its hand the camera sees, from 0 to 1. `arm` is 0 for the right one.
  static func visibleForearm(_ parts: [Part], arm: Int) -> Float {
    let first = 1 + arm * 9 + 1  // the forearm; the knuckle and the fingers follow
    let shell = ShellSpace(position: parts[0].position, rotation: parts[0].rotation)
    let mine = first..<first + 8
    var (open, count) = (0, 0)
    for i in [first, first + 1] {
      let (half, axes) = (stoneHalfSizes[parts[i].mesh], parts[i].rotation.columns)
      for along in stride(from: Float(-0.7), through: 0.9, by: 0.2) {
        for side in 0..<6 {
          let angle = Float(side) * .pi / 3
          let out = axes.0 * half.x * cos(angle) + axes.2 * half.z * sin(angle)
          let toCamera = normalize(Camera.eye - parts[i].position)
          guard dot(out, toCamera) > 0 else { continue }
          let start = parts[i].position + axes.1 * half.y * along + out
          count += 1
          let isHidden = (2...60).contains { k in
            let p = start + toCamera * Float(k) * 0.05
            return shell.depth(of: p) > 0 || parts.indices.contains { $0 > 0 && !mine.contains($0) && $0 <= Rig.hammerPart && gap(parts[$0], p) < 0 }
          }
          if !isHidden { open += 1 }
        }
      }
    }
    return Float(open) / Float(count)
  }
}

/// The star's outline seen from its front: how far the edge is from the middle, every 5 degrees from its right.
/// The arms are at 18, 90, 162, 234 and 306 degrees, so the feet and the notch between them are from 216 to 324.
let rim: [Float] = {
  let points = allPoints(of: MeshSlot.workStone(stage: MeshSlot.lastStage)).map { StarPose.axes.transpose * ($0 - StarPose.center) }
  return (0..<72).map { i in
    let angle = Float(i) * 5 * .pi / 180
    let (along, across) = (SIMD2(cos(angle), sin(angle)), SIMD2(-sin(angle), cos(angle)))
    // The furthest point in a narrow strip in that direction.
    return points.map { SIMD2($0.x, $0.y) }.filter { abs(dot($0, across)) < 0.012 }.map { dot($0, along) }.max()!
  }
}()

/// How the lifted star looks to the camera.
struct Show {
  /// The share of its outline, and of the outline of its feet, that stands clear against the background: just
  /// outside of it no hand and no arm is to be seen, neither before the star nor behind it.
  var (outline, feet): (Float, Float) = (0, 0)
  /// The share of its outline that no hand and no arm is in front of.
  var uncovered: Float = 0
  /// In pixels of a picture 384 wide.
  var (width, height): (Float, Float) = (0, 0)
  /// How far its front is turned away from the camera, in degrees.
  var turn: Float = 0

  init(_ parts: [Part]) {
    let stone = parts[Rig.workStonePart]
    let upright = stone.rotation * StarPose.axes
    let middle = stone.position + stone.rotation * StarPose.center
    let toCamera = normalize(Camera.eye - middle)
    turn = acos(dot(upright.columns.2, toCamera)) * 180 / .pi
    // How far it is turned in the picture, by whole fifths.
    let roll = atan2(dot(upright.columns.0, Vec3(0, 1, 0)), dot(upright.columns.1, Vec3(0, 1, 0)))
    var (clear, clearFeet, open, countFeet) = (0, 0, 0, 0)
    func isHand(_ p: Vec3) -> Bool { parts[1..<Rig.hammerPart].contains { gap($0, p) < 0 } }
    var (low, high) = (SIMD2<Float>(repeating: 1e9), SIMD2<Float>(repeating: -1e9))
    for (i, radius) in rim.enumerated() {
      let angle = Float(i) * 5 * .pi / 180
      func edge(_ extra: Float) -> Vec3 {
        middle + upright * Vec3(cos(angle), sin(angle), 0) * (radius + extra)
      }
      // Just outside of it, before the star and behind it; and just inside, only before it.
      let (outside, inside) = (edge(0.012), edge(-0.02))
      let isClear = !(-60...60).contains { isHand(outside + normalize(outside - Camera.eye) * (Float($0) * 0.015)) }
      open += (4...60).contains { isHand(inside - normalize(inside - Camera.eye) * (Float($0) * 0.015)) } ? 0 : 1
      let seen = remainder(angle + roll, 2 * .pi) * 180 / .pi
      clear += isClear ? 1 : 0
      if (-144.5 ... -35.5).contains(seen) {
        countFeet += 1
        clearFeet += isClear ? 1 : 0
      }
      let offset = edge(0) - Camera.eye
      let up = cross(Camera.right, Camera.forward)
      let scale = 170 / tan(Camera.fieldOfView / 2) / dot(offset, Camera.forward)
      let place = SIMD2(dot(offset, Camera.right), dot(offset, up)) * scale
      (low, high) = (simd_min(low, place), simd_max(high, place))
    }
    (outline, feet) = (Float(clear) / Float(rim.count), Float(clearFeet) / Float(countFeet))
    uncovered = Float(open) / Float(rim.count)
    (width, height) = (high.x - low.x, high.y - low.y)
  }
}

/// Where a point is in a picture 192 wide.
func seen(_ p: Vec3) -> SIMD2<Float> {
  let offset = p - Camera.eye
  return SIMD2(dot(offset, Camera.right), dot(offset, Camera.up)) * (85 / tan(Camera.fieldOfView / 2) / dot(offset, Camera.forward))
}

/// All watches together.
var worst: [String: (value: Float, where: String)] = [:]
var swapViews: [(name: String, before: [Part], after: [Part])] = []
func collect(_ watch: Watch, _ name: String) {
  for (key, found) in watch.worst where found.value > worst[key]?.value ?? -1 {
    worst[key] = (found.value, "\(name), \(found.mood) at \(found.time) s")
  }
  swapViews += watch.swapViews.map { (name, $0.before, $0.after) }
}
func note(_ name: String, _ value: Float, _ place: String) {
  if value > worst[name]?.value ?? -1 { worst[name] = (value, place) }
}
/// Runs many cases at once.
func all<T>(_ count: Int, _ work: @escaping (Int) -> T) -> [T] {
  var results = [T?](repeating: nil, count: count)
  results.withUnsafeMutableBufferPointer { buffer in
    nonisolated(unsafe) let buffer = buffer
    nonisolated(unsafe) let work = work
    DispatchQueue.concurrentPerform(iterations: count) { buffer[$0] = work($0) }
  }
  return results.map { $0! }
}

let moods = Mood.allCases
let kinds = moods.filter(\.isWork)

// The stone at every stage: just before the blow that makes the next one there is a round of work on it.
var stages: [Watch] = []
var carving = Watch()
carving.show(.idle, 3)
stages.append(carving)
while stages.count <= MeshSlot.lastStage && carving.time < 120 {
  carving.show(.edit, 0.1)
  if carving.stage == stages.count {
    carving.show(.edit, 0.4)
    stages.append(carving)
  }
}
expect("after \(carving.time) s of work there are \(stages.count) stages", stages.count == MeshSlot.lastStage + 1)
expect("he needs \(carving.time) s for the star", (25...75).contains(carving.time))
carving.show(.edit, 20)
expect("\(carving.blows) hard blows on a stone that is finished after 20", carving.blows == 20)
collect(carving, "carving")
let star = stages.last!

// Good news lifts the stone at every stage when he has carved something, and then he puts it on his shell. That needs no jump when there is no
// news.
for (stage, start) in stages.enumerated() {
  var watch = start
  watch.show(.happy, 0.5)
  var highest: Float = 0
  for _ in 0..<30 {
    watch.show(.happy, 0.1)
    highest = max(highest, watch.stone.y)
  }
  expect("good news lifts stage \(stage) to \(highest)", stage == 0 || highest > (stage < 3 ? 2.1 : 2.2))
  watch.show(.happy, 4)
  expect("after good news at stage \(stage): \(watch.isAtIt(.happy) ?? "")", watch.isAtIt(.happy) == nil)
  watch.show(.done, 6)
  expect("done after the good news moves the stone", watch.perches == 1 && watch.isAtIt(.done) == nil)
  // As a lump it lies wide and low there, or it would look like a head.
  if stage < 3 {
    let stone = watch.last[Rig.workStonePart]
    let points = allPoints(of: stone.mesh).map { stone.rotation * $0 + stone.position }
    let wide = points.map { dot($0, Camera.right) }
    let crown = watch.last[0].position.y + 0.67
    let ratio = (wide.max()! - wide.min()!) / (points.map(\.y).max()! - crown)
    if isVerbose { print("lying", stage, ratio) }
    expect("stage \(stage) lies \(ratio) times as wide as high", ratio > 1.45)
  }
  let view = Watch.visiblePart(watch.last)
  note("hidden", 1 - view, "stage \(stage) on his shell")
  collect(watch, "good news at stage \(stage)")

  // What comes next: a carved stone is swapped, the rough one stays.
  for next in [Mood.read, .search, .edit, .run] {
    var work = watch
    work.show(next, 6)
    expect("\(next) after stage \(stage): \(work.isAtIt(next) ?? "")", work.isAtIt(next) == nil)
    expect("\(work.swaps) fresh stones after stage \(stage)", work.swaps == (stage > 0 ? 1 : 0) && work.stage <= (next == .edit ? 1 : 0))
    collect(work, "\(next) after stage \(stage)")
  }
  var idle = watch
  idle.show(.idle, 4)
  expect("idle after stage \(stage)", idle.isAtIt(.idle) == nil && idle.stage == stage)

  var calm = start
  var jump: Float = 0
  for i in 0..<60 {
    calm.show(.done, 0.1)
    jump = max(jump, calm.last[0].position.y)
    // His hammer may come down from a swing first.
    if i > 4 { jump = max(jump, calm.right.y) }
  }
  expect("done without good news at stage \(stage) gets up to \(jump)", jump < 1.45)
  expect("done without good news at stage \(stage): \(calm.isAtIt(.done) ?? "")", calm.isAtIt(.done) == nil)
  collect(calm, "done at stage \(stage)")
  // He only shows small signs of life.
  let still = calm.last
  var life: Float = 0
  for _ in 0..<100 {
    calm.show(.done, 0.1)
    life = max(life, zip(calm.last, still).map { distance($0.position, $1.position) }.max()!)
  }
  expect("with the stone on his shell he moves by \(life)", (0.01...0.16).contains(life))
}

// His hand soon leaves the stone that he put on his shell: from the moment it is almost there.
for (stage, start) in stages.enumerated() {
  for mood in [Mood.done, .happy] {
    var watch = start
    var ways: [(time: Float, stone: Vec3, hand: Vec3)] = []
    var stands: Int?
    for _ in 0..<(8 * 120) {
      watch.show(mood, 1 / 120)
      let shell = watch.last[0]
      ways.append((watch.time, shell.rotation.transpose * (watch.stone - shell.position), shell.rotation.transpose * (watch.left - shell.position)))
      if watch.rig.isPerched && stands == nil { stands = ways.count - 1 }
    }
    guard let stands else { continue }  // that is wrong already
    let there = ways.firstIndex { distance($0.stone, ways[stands].stone) < 0.12 }!
    let away = ways[stands...].firstIndex { distance($0.hand, ways[stands].hand) > 0.05 } ?? ways.count - 1
    note("late-release", ways[away].time - ways[there].time, "\(mood) at stage \(stage)")
  }
}

// The star has to read as one at once, high up and on his shell.
for (name, start, wait) in [("lifted", star, Float(2)), ("standing", star, 7)] {
  var shown = start
  shown.show(.happy, wait)
  var show: [String: Float] = ["outline": 1, "uncovered": 1, "small": 99, "aside": 0]
  for _ in 0..<12 {
    shown.show(.happy, 0.1)
    let view = Show(shown.last)
    show["outline"] = min(show["outline"]!, view.outline)
    show["uncovered"] = min(show["uncovered"]!, view.uncovered)
    show["small"] = min(show["small"]!, min(view.width, view.height))
    show["aside"] = max(show["aside"]!, view.turn)
  }
  if isVerbose { print(name, show) }
  expect("\(show["outline"]!) of the \(name) star's outline is clear", show["outline"]! > 0.6)
  expect("a hand hides all but \(show["uncovered"]!) of the \(name) star's outline", show["uncovered"]! > 0.85)
  expect("the \(name) star is only \(show["small"]!) pixels", show["small"]! > 32)
  expect("the \(name) star's front is turned \(show["aside"]!) degrees away", show["aside"]! < 36)
}

// Every mood and kind into every other one and on into a third, also without a step in between, from many moments.
// Some seconds later he has to be at the last one.
let begins: [(String, Watch)] = [("rough", stages[0]), ("block", stages[3]), ("star", star)]
var cases: [(name: String, start: Watch, first: Mood, moment: Int)] = []
for (name, start) in begins {
  for first in moods { for moment in 0..<(first == .happy ? 14 : 8) { cases.append((name, start, first, moment)) } }
}
let tried = all(cases.count) { i -> ([Watch], [String]) in
  let (name, start, first, moment) = cases[i]
  var (watches, wrong): ([Watch], [String]) = ([], [])
  var before = start
  before.show(first, 0.15 + Float(moment) * (first == .happy ? 0.35 : 0.43))
  for middle in moods where middle != first {
    for next in moods where next != middle {
      var watch = before
      // Every other time a moment passes.
      watch.show(middle, (moment + (next.isWork ? 1 : 0)) % 2 == 0 ? 0 : 0.2)
      watch.show(next, 9)
      if let error = watch.isAtIt(next) {
        wrong.append("\(name), \(first) \(moment), \(middle), then \(next): \(error)")
      }
      watches.append(watch)
    }
  }
  return (watches, wrong)
}
for (i, (watches, wrong)) in tried.enumerated() {
  for watch in watches { collect(watch, "\(cases[i].name), \(cases[i].first) \(cases[i].moment)") }
  for text in wrong { expect(text, false) }
}

// What went wrong once: first the very moments, and then two of them from every moment. Work calls the stone out of a lift, and good news calls it out from
// behind him.
for (i, script) in ([
  [(.idle, 2), (.thinking, 0.983), (.read, 3.317), (.happy, 1.133), (.read, 4)],
  [(.idle, 2), (.edit, 30), (.done, 2.508), (.edit, 2.583), (.happy, 7)],
  // The hand has just closed around the stone, and has just put it down.
  [(.idle, 2), (.read, 0.867), (.idle, 1.7)], [(.happy, 0.99), (.thinking, 1.5)],
] as [[(Mood, Float)]]).enumerated() {
  var watch = Watch()
  for (mood, seconds) in script { watch.show(mood, seconds) }
  let last = script.last!.0
  expect("script \(i): \(watch.isAtIt(last) ?? "")", watch.isAtIt(last) == nil)
  collect(watch, "script \(i)")
}
let turns: [(name: String, start: Watch, first: Mood, longest: Float, next: Mood)] = [
  ("lift, then read", settled(.read, 3.3), .happy, 3, .read),
  ("swap, then good news", settled(.done, 2.5, star), .edit, 3, .happy),
  ("swap, then done", settled(.done, 2.5, star), .edit, 3, .done),
]
func settled(_ mood: Mood, _ seconds: Float, _ start: Watch? = nil) -> Watch {
  var watch = start ?? stages[0]
  watch.show(mood, seconds)
  return watch
}
for turn in turns {
  let found = all(Int(turn.longest * 60)) { i -> Watch in
    var watch = turn.start
    watch.show(turn.first, Float(i) / 60)
    watch.show(turn.next, 8)
    return watch
  }
  for (i, watch) in found.enumerated() {
    collect(watch, "\(turn.name) after \(Float(i) / 60) s")
    expect("\(turn.name) after \(Float(i) / 60) s: \(watch.isAtIt(turn.next) ?? "")", watch.isAtIt(turn.next) == nil)
  }
}

// He reaches behind him to put the stone away, good news comes for a few frames, and he goes on working: his hand comes
// out around him with the stone, not through his chest. Both are measured by their surfaces, 30 times a second.
let handSkins = stages[0].last[Watch.leftHand].map { part in
  let points = allPoints(of: part.mesh)
  return stride(from: 0, to: points.count, by: max(1, points.count / 60)).map { points[$0] }
}
var blips: [(start: Rig, reading: Int, news: Mood, frames: Int, next: Mood, name: String)] = []
for stage in 1...2 {
  let start = settled(.done, 6, stages[stage]).rig
  for reading in 40...80 { for news in [Mood.done, .happy] { for frames in 1...8 { for next in [Mood.edit, .read] {
    blips.append((start, reading, news, frames, next, "stage \(stage), \(reading) frames of reading, \(frames) of \(news), then \(next)"))
  } } } }
}
let blipDepths = all(blips.count) { i -> (stone: Float, hand: Float) in
  let blip = blips[i]
  var (rig, stoneDepth, handDepth) = (blip.start, -Float.infinity, -Float.infinity)
  for (mood, frames) in [(Mood.read, blip.reading), (blip.news, blip.frames), (blip.next, 60)] {
    rig.setMood(mood)
    for _ in 0..<frames {
      rig.advance(steps: 4)
      // On his shell the stone may touch it, and so may the hand that puts it there.
      if rig.isPerched { continue }
      let parts = rig.parts()
      let shell = ShellSpace(position: parts[0].position, rotation: parts[0].rotation)
      let stone = parts[Rig.workStonePart]
      for point in outlines[Watch.stage(stone)] { stoneDepth = max(stoneDepth, shell.depth(of: stone.position + stone.rotation * point)) }
      for (part, skin) in zip(parts[Watch.leftHand], handSkins) {
        for point in skin { handDepth = max(handDepth, shell.depth(of: part.position + part.rotation * point)) }
      }
    }
  }
  return (stoneDepth, handDepth)
}
for (blip, depth) in zip(blips, blipDepths) {
  note("blip-in-shell", depth.stone, blip.name)
  note("blip-hand-in-shell", depth.hand, blip.name)
}

// Real sessions switch between kinds of work all the time. He finishes what he is at, stays with a kind for a
// while, and gets to the latest one.
let hasty = all(24) { i -> (Watch, Float, Int) in
  var (watch, late): (Watch, Float) = (begins[i % 3].1, 0)
  var state = UInt64(i + 1)
  func random() -> Float {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Float(state >> 40) / 16_777_216
  }
  watch.show(kinds[i % 4], 0)
  watch.kinds = []
  for _ in 0..<25 {
    for _ in 0..<4 { watch.show(kinds[Int(random() * 3.999)], 0.2 + 1.2 * random()) }
    let start = watch.time
    let last = watch.rig.mood
    while watch.rig.kind != last && watch.time < start + 12 { watch.show(last, 0.05) }
    late = max(late, watch.time - start)
  }
  return (watch, late, watch.kinds.count)
}
for (i, (watch, late, count)) in hasty.enumerated() {
  collect(watch, "hasty work \(i)")
  note("late-kind", late, "hasty work \(i)")
  let shortest = watch.kinds.map(\.time).min()!
  expect("hasty work \(i): a kind for \(shortest) s", shortest > 1.49)
  expect("hasty work \(i): only \(count) kinds", count > 25)
  expect("hasty work \(i): no blow for the edits", !watch.kinds.contains { $0.kind == .edit } || watch.hits.contains { $0.size > 0.0185 } || watch.stage == 5)
}

// A command can run for ten minutes: he knocks on the stone at an easy, uneven pace, much softer than when he carves,
// and whoever looks at him for a second sees that he moves.
var command = Watch()
command.show(.run, 4)
var windows: [[Part]] = []
for _ in 0..<(600 * 10) {
  command.show(.run, 0.1)
  if let error = command.isAtIt(.run) { expect("a command at \(command.time) s: \(error)", false) }
  windows.append(command.last)
}
let glances = (0..<windows.count - 10).map { at in
  // The hammer or the hand, in the picture: how far apart it is within that second.
  let places = windows[at...at + 10].map { seen($0[Rig.hammerPart].position) }
  return places.map { a in places.map { distance(a, $0) }.max()! }.max()!
}
let still = glances.min()!
if isVerbose { print("least move in a second", still, "usual", glances.sorted()[glances.count / 2]) }
expect("within a second his hammer moves only \(still) pixels", still > 1.2)
let knocks = command.hits.map(\.time)
let pauses = zip(knocks.dropFirst(), knocks).map { $0 - $1 }
let (shortest, longest) = (pauses.min() ?? 0, pauses.max() ?? 0)
if isVerbose { print("knocks", knocks.count, shortest, longest, "size", command.hits.map(\.size).max()!) }
expect("the knocks come every \(shortest) to \(longest) s", shortest > 2.45 && longest < 3.6 && longest > 1.25 * shortest)
expect("a knock moves the stone by \(command.hits.map(\.size).max()!)", command.hits.allSatisfy { $0.size < 0.012 })
expect("the knocks change the stone", command.stage == 0 && command.blows == 0)
expect("the knocks make chips", windows.allSatisfy { $0[Rig.workStonePart + 1..<Rig.litterParts.lowerBound].allSatisfy { length($0.rotation.columns.0) < 0.01 } })
collect(command, "a long command")

// A step went well: he bends to the stone and rises, with no hand up, and goes on with something small.
for first in [Mood.idle, .thinking, .read, .search, .edit, .run, .waiting, .worry] {
  for (name, start) in begins {
    for wait in [Float(2.6), 3.3, 4.1] {
      var watch = start
      watch.show(first, wait)
      let (begin, from, up) = (watch.time, watch.last[0].position.y, max(watch.right.y, watch.left.y))
      let chest = { (w: Watch) in w.last[0].position.y }
      let reach = watch.left
      var (high, hand, wide, tall, start): (Float, Float, Float, Float, Float) = (0, 0, 0, 0, 9)
      while watch.time < begin + 3 {
        watch.show(.nod, 1 / 60)
        let now = watch.time - begin
        high = max(high, chest(watch))
        // Hands that he had up come down first.
        // Or the left hand goes to the stone.
        if start == 9 && (abs(chest(watch) - from) > 0.015 || distance(watch.left, reach) > 0.05 || max(watch.right.y, watch.left.y) < up - 0.08) { start = now }
        if chest(watch) > Rig.standHeight + 0.09 { tall += 1 / 60 }
        // It may come down from where it was.
        if now > 0.75 { (hand, wide) = (max(hand, watch.right.y, watch.left.y), max(wide, watch.right.x, -watch.left.x)) }
      }
      let what = "\(name), a nod after \(wait) s of \(first)"
      if isVerbose { print("step passed", what, "starts", start, "high", high, "tall", tall, "hand", hand, "wide", wide) }
      note("late-rise", start, what)
      expect("\(what): he gets up to \(high)", high > Rig.standHeight + 0.10 && high < Rig.standHeight + 0.22)
      expect("\(what): he stands tall for \(tall) s", tall > 0.7 && tall < 1.5)
      expect("\(what): a hand at \(hand) and \(wide)", hand < 1.45 && wide < 0.95)
      // Then something small goes on, and it never stops.
      var (still, longest) = (Float(0), Float(0))
      for _ in 0..<(8 * 30) {
        let before = watch.last
        watch.show(.nod, 1 / 30)
        let moved = (0..<Rig.hammerPart).map { distance(watch.last[$0].position, before[$0].position) }.max()!
        still = moved < 0.002 ? still + 1 / 30 : 0
        longest = max(longest, still)
      }
      note(first == .edit || first == .run ? "frozen" : "frozen-empty", longest, what)
      expect("\(what): not at it later, \(watch.isAtIt(.nod) ?? "")", watch.isAtIt(.nod) == nil && chest(watch) < Rig.standHeight + 0.05)
      collect(watch, what)
    }
  }
}

// The same soon after he has shown a stone: it lies in front of him again, and he will not work on it any more.
let shownNods: [(work: Float, cheer: Mood, wait: Float)] = [Float(6), 10, 16].flatMap { work in
  [Mood.done, .happy].flatMap { cheer in [Float(0.8), 1.4, 2.0, 2.6].map { (work, cheer, $0) } }
}
for (i, longest) in all(shownNods.count, { i -> Float in
  var watch = Watch()
  watch.show(.idle, 2)
  watch.show(.edit, shownNods[i].work)
  watch.show(shownNods[i].cheer, 7)
  watch.show(.edit, shownNods[i].wait)
  var (still, longest) = (Float(0), Float(0))
  for _ in 0..<(9 * 30) {
    let before = watch.last
    watch.show(.nod, 1 / 30)
    let moved = (0..<Rig.hammerPart).map { distance(watch.last[$0].position, before[$0].position) }.max()!
    still = moved < 0.002 ? still + 1 / 30 : 0
    longest = max(longest, still)
  }
  return longest
}).enumerated() {
  let nod = shownNods[i]
  note("frozen-shown", longest, "a nod after \(nod.work) s of edit, \(nod.cheer) and \(nod.wait) s of edit")
}

// Down off his shell again: from every carved stone his arm goes there and back without a jump of its elbow.
let elbowEnd: Float = {
  let parts = Rig().parts()
  let (upper, lower) = (parts[10], parts[11])
  let down = upper.rotation.columns.1 * 0.3
  return distance(upper.position + down, lower.position) < distance(upper.position - down, lower.position) ? 1 : -1
}()
let fetches: [(work: Float, cheer: Mood, wait: Float, next: Mood)] = [Float(4), 7, 10, 13, 17].flatMap { work in
  [Mood.done, .happy].flatMap { cheer in
    [Float(1.5), 3, 5].flatMap { wait in moods.filter { $0 != cheer }.map { (work, cheer, wait, $0) } }
  }
}
for (i, step) in all(fetches.count, { i -> Float in
  var watch = Watch(seed: 7)
  watch.show(.idle, 2)
  watch.show(.edit, fetches[i].work)
  let elbow = { (w: Watch) in
    w.last[10].position + w.last[10].rotation.columns.1 * stoneHalfSizes[w.last[10].mesh].y * elbowEnd
  }
  var (step, last) = (Float(0), elbow(watch))
  for (mood, seconds) in [(fetches[i].cheer, fetches[i].wait), (fetches[i].next, 2.6)] {
    for _ in 0..<Int(seconds * 30) {
      watch.show(mood, 1 / 30)
      step = max(step, distance(elbow(watch), last))
      last = elbow(watch)
    }
  }
  return step
}).enumerated() {
  let fetch = fetches[i]
  note("elbow-step", step, "\(fetch.work) s of edit, \(fetch.wait) s of \(fetch.cheer), then \(fetch.next)")
}

/// The same moods for another while: how deep an upper arm or a forearm gets into his shell in the last one, the longest
/// step of an elbow within 1/30 s, and how far up his left hand gets: 1 is the upper edge of the picture.
func ending(_ start: Watch, _ script: [(mood: Mood, seconds: Float)]) -> (depth: Float, step: Float, top: Float) {
  var rig = start.rig
  for (mood, seconds) in script.dropLast() {
    rig.setMood(mood)
    rig.advance(steps: Int((seconds * 120).rounded()))
  }
  rig.setMood(script.last!.mood)
  let elbow = { (parts: [Part], arm: Int) in
    parts[1 + 9 * arm].position + parts[1 + 9 * arm].rotation.columns.1 * stoneHalfSizes[parts[1 + 9 * arm].mesh].y * elbowEnd
  }
  var (depth, step, top, last) = (Float(0), Float(0), Float(-9), rig.parts())
  for _ in 0..<Int(script.last!.seconds * 30) {
    rig.advance(steps: 4)
    let parts = rig.parts()
    step = max(step, distance(elbow(parts, 0), elbow(last, 0)), distance(elbow(parts, 1), elbow(last, 1)))
    let shell = ShellSpace(position: parts[0].position, rotation: parts[0].rotation)
    for part in [parts[1], parts[2], parts[10], parts[11]] {
      let (half, axes) = (stoneHalfSizes[part.mesh], part.rotation.columns)
      for slice in stride(from: part.mesh < MeshSlot.lowerLimb ? Float(0.1) : -0.9, through: 0.91, by: 0.2) {
        depth = max(depth, shell.depth(of: part.position + axes.1 * half.y * slice, across: (axes.0 * half.x, axes.2 * half.z)))
      }
    }
    for part in parts[12..<19] {
      for point in limbPoints[part.mesh]! {
        let v = part.position + part.rotation * point - Camera.eye
        top = max(top, dot(v, Camera.up) / dot(v, Camera.forward) / tan(Camera.fieldOfView / 2))
      }
    }
    last = parts
  }
  return (depth, step, top)
}
// He has just shown that he waits, and before the hands are down again he is worried: a hand far out in front of him does
// not pull its elbow through the shell.
let raised: [(stage: Int, wait: Float, between: Mood, seconds: Float)] = [0, 3].flatMap { stage in
  [Float(1), 1.6, 4].flatMap { wait in
    moods.filter { $0 != .waiting && $0 != .worry }.flatMap { mood in (1...11).map { (stage, wait, mood, 0.1 * Float($0)) } }
  }
}
for (plan, end) in zip(raised, all(raised.count) { i in
  ending(stages[raised[i].stage], [(.idle, 2), (.waiting, raised[i].wait), (raised[i].between, raised[i].seconds), (.worry, 1.5)])
}) {
  let what = "stage \(plan.stage), \(plan.wait) s of waiting, \(plan.seconds) s of \(plan.between), then worry"
  note("lowered-in-shell", end.depth, what)
}
// A small stone that he has turned lies far back on his shell, and so does the hand that has just put it there. When the
// next mood lets him crouch or rise below it, it comes off his shell first.
let releases: [(stage: Int, work: Float, cheer: Mood, wait: Float, worry: Float, next: Mood)] = [1, 2].flatMap { stage in
  [Float(0.8), 1.4, 2.2, 3].flatMap { work in
    [Mood.done, .happy].flatMap { cheer in
      [Float(0.6), 1, 1.5, 2, 2.5].flatMap { wait in
        [(Float(0), Mood.worry), (0, .nod), (0.6, .done), (1.1, .done), (0.6, .nod), (1.1, .nod)].map {
          (stage, work, cheer, wait, $0.0, $0.1)
        }
      }
    }
  }
}
for (plan, end) in zip(releases, all(releases.count) { i in
  let plan = releases[i]
  return ending(
    stages[plan.stage],
    [(.idle, 1), (.edit, plan.work), (plan.cheer, plan.wait), (.worry, plan.worry), (plan.next, 2.5)].filter { $0.1 > 0 })
}) {
  let what = "stage \(plan.stage), \(plan.work) s of edit, \(plan.wait) s of \(plan.cheer), \(plan.worry) s of worry, then \(plan.next)"
  note("released-in-shell", end.depth, what)
  note("released-elbow", end.step, what)
}
// The hand that carries a stone over his shell for good news stays in the picture, also when he shows a star again, and
// so does the empty one that goes from there to where he waits.
typealias Script = [(mood: Mood, seconds: Float)]
let fromWork: [Script] = [Mood.idle, .read, .edit, .run, .waiting].flatMap { mood in
  [Float(0.4), 1.7, 3, 4.2].map { [(mood, $0), (.happy, 6)] }
}
let again: [Script] = [Mood.stumble, .thinking, .edit, .worry].flatMap { mood in
  [Float(0.1), 0.6, 1.6, 2.5].flatMap { wait in
    [(Mood.happy, Float(7)), (.happy, 3.3), (.happy, 3.8), (.done, 4.5)].map { [$0, (mood, wait), (.happy, 5)] }
  }
}
let toWaiting: [Script] = [Mood.done, .happy].flatMap { cheer in
  [Float(0.5), 1.1, 2, 2.6].flatMap { wait in
    [(Mood.worry, Float(0.8)), (.worry, 1.2), (.worry, 1.6), (.stopped, 0.6), (.stopped, 0.9)].map {
      [(.edit, 2.6), (cheer, wait), $0, (.waiting, 2)]
    }
  }
}
let carries = stages.indices.flatMap { stage in
  (fromWork + (stage < 3 ? [] : again) + toWaiting).map { (stage: stage, script: $0) }
}
for (plan, end) in zip(carries, all(carries.count) { ending(stages[carries[$0].stage], carries[$0].script) }) {
  note("hand-above", end.top, "stage \(plan.stage), " + plan.script.map { "\($0.mood) \($0.seconds) s" }.joined(separator: ", "))
}

/// How far out the points of a part are: 1 is the edge of a picture 384 to 340. Sideways, and at the lower edge.
func edges(_ part: Part) -> (side: Float, down: Float) {
  var (side, down): (Float, Float) = (0, -9)
  for q in outlinePoints[part.mesh]! {
    let v = part.position + part.rotation * q - Camera.eye
    let t = tan(Camera.fieldOfView / 2) * dot(v, Camera.forward)
    side = max(side, abs(dot(v, Camera.right)) / (t * 384 / 340))
    down = max(down, -dot(v, Camera.up) / t)
  }
  return (side, down)
}
let outlinePoints: [Int: [Vec3]] = Dictionary(uniqueKeysWithValues: (0...MeshSlot.lastStage).map { stage in
  let points = allPoints(of: MeshSlot.workStone(stage: stage))
  let far = (0..<120).map { i in
    let (y, angle) = (1 - (Float(i) + 0.5) / 60, Float(i) * 2.39996)
    let direction = Vec3(cos(angle) * (1 - y * y).squareRoot(), y, sin(angle) * (1 - y * y).squareRoot())
    return points.max { dot($0, direction) < dot($1, direction) }!
  }
  return (MeshSlot.workStone(stage: stage), far)
})

// Good news: a new star is worth a real hop, and one arm goes up. For anything else his feet stay on the ground and his
// hands low. The stone never leaves the picture on its way.
func cheers(_ start: Watch, _ what: String) -> Float {
  var (watch, high, foot): (Watch, Float, Float) = (start, 0, 0)
  let feet = (2..<5).map { start.last[3 + 9 * $0].position.y }
  for _ in 0..<(7 * 30) {
    watch.show(.happy, 1 / 30)
    let parts = watch.last
    high = max(high, parts[0].position.y)
    foot = max(foot, (2..<5).map { parts[3 + 9 * $0].position.y - feet[$0 - 2] }.min()!)
    note("stone-aside", edges(parts[Rig.workStonePart]).side, "\(what) at \(watch.time)")
  }
  if isVerbose { print("cheer", what, "body", high, "feet", foot) }
  expect("\(what): \(watch.isAtIt(.happy) ?? "")", watch.isAtIt(.happy) == nil)
  collect(watch, what)
  return foot
}
extension Watch {
  /// How much of the left hand shows, seen from the camera, from 0 to 1. The stone in it does not count.
  static func visibleHand(_ parts: [Part]) -> Float {
    let shell = ShellSpace(position: parts[0].position, rotation: parts[0].rotation)
    var (open, count) = (0, 0)
    for part in leftHand {
      for i in 0..<16 {
        let (y, angle) = (1 - (Float(i) + 0.5) / 8, Float(i) * 2.39996)
        let around = (1 - y * y).squareRoot()
        let out = Vec3(cos(angle) * around, y, sin(angle) * around) * stoneHalfSizes[parts[part].mesh]
        let start = parts[part].position + parts[part].rotation * out
        let toCamera = normalize(Camera.eye - start)
        count += 1
        let isHidden = (2...75).contains { k in
          let p = start + toCamera * Float(k) * 0.04
          return shell.depth(of: p) > 0 || (1..<Rig.hammerPart).contains { !leftHand.contains($0) && gap(parts[$0], p) < 0 }
        }
        if !isHidden { open += 1 }
      }
    }
    return Float(open) / Float(count)
  }
  /// How far apart the ends of the fingers of a hand are, on average.
  static func fingerSpread(_ parts: [Part], arm: Int) -> Float {
    let tips = [2, 4, 6].map { parts[arm * 9 + 3 + $0] }.map { $0.position + $0.rotation.columns.1 * stoneHalfSizes[$0.mesh].y }
    return (distance(tips[0], tips[1]) + distance(tips[1], tips[2]) + distance(tips[2], tips[0])) / 3
  }
}
// The payoff: on every way to his shell and down again the stone and the hand with it are to be seen, whatever he did
// before. And the stone is at rest up there soon: only a star, or nearly one, is worth a long celebration.
struct Way {
  var name = ""
  /// The longest time without a good part of the stone, and without the hand.
  var (stone, hand): (Float, Float) = (0, 0)
  var rest: Float = 99
  init(_ start: Watch, _ mood: Mood, _ seconds: Float, _ name: String) {
    self.name = name
    var watch = start
    let begin = watch.time
    var (noStone, noHand): (Float, Float) = (0, 0)
    while watch.time < begin + seconds {
      watch.show(mood, 1 / 30)
      let isHeld = watch.rig.isCarrying
      noStone = Watch.visiblePart(watch.last) < Self.goodPart ? noStone + 1 : 0
      noHand = isHeld && Watch.visibleHand(watch.last) < Self.goodHand ? noHand + 1 : 0
      (stone, hand) = (max(stone, noStone), max(hand, noHand))
      if rest == 99 && watch.rig.isPerched && !isHeld && watch.left.y < 1.9 { rest = watch.time - begin }
    }
  }
  static let (goodPart, goodHand): (Float, Float) = (0.35, 0.33)
}
let ways = all(stages.count * 9) { i -> Way in
  let (stage, way) = (i / 9, i % 9)
  let name = "stage \(stage)"
  var start = stages[stage]
  switch way {
  case 0: return Way(start, .happy, stage < 3 ? 5 : 7, "\(name), good news")
  case 1: return Way(start, .done, 3.5, "\(name), done")
  case 2, 3, 4:
    let first = [Mood.read, .run, .waiting][way - 2]
    start.show(first, 3.3)
    return Way(start, way == 3 ? .happy : .done, way == 3 ? 7 : 5, "\(name), up after \(first)")
  case 5:
    start.show(.read, 3.3)
    return Way(start, .happy, stage < 3 ? 5 : 7, "\(name), good news after read")
  default:
    // Down again. For the next stone he hides this one behind him, and that is another check.
    start.show(way == 6 ? .happy : .done, 7)
    let next = [Mood.thinking, .idle, .read][way - 6]
    return Way(start, next, 2.5, "\(name), down for \(next)")
  }
}
for (i, way) in ways.enumerated() {
  if isVerbose { print("way", way.name, "stone", way.stone, "hand", way.hand, "rest", way.rest) }
  let isSwap = i / 9 == 5 && i % 9 == 8
  if !isSwap { note("stone-unseen", way.stone, way.name); note("hand-unseen", way.hand, way.name) }
  if [0, 3, 5].contains(i % 9) { note(i / 9 < 1 ? "late-rest-rough" : i / 9 < 3 ? "late-rest" : "late-rest-star", way.rest, way.name) }
}
// What a person sees when a turn ends, from many places in his life: how long it takes until the stone stands on his shell,
// whether an empty hand goes up, which asks for something, and whether an elbow swings over to the other side of its arm.
extension Watch {
  /// An arm as the picture shows it: how far the elbow is beside the line from the hip to the wrist, on which side
  /// that is, and how long the line is.
  static func arm(_ parts: [Part], _ limb: Int) -> (elbow: Float, reach: Float) {
    let (upper, lower) = (parts[1 + limb * 9], parts[2 + limb * 9])
    let ends = { (p: Part) -> (Vec3, Vec3) in
      let half = p.rotation.columns.1 * stoneHalfSizes[p.mesh].y
      return (p.position - half, p.position + half)
    }
    let flat = { (p: Vec3) in SIMD2(dot(p, Camera.right), dot(p, Camera.up)) }
    let (hip, elbow, wrist) = (flat(ends(upper).0), flat((ends(upper).1 + ends(lower).0) / 2), flat(ends(lower).1))
    let (way, side) = (wrist - hip, elbow - hip)
    let reach = length(way)
    return ((way.x * side.y - way.y * side.x) / max(reach, 0.01), reach)
  }
}
/// Finds the moments when an elbow swings over from one side of its arm to the other while the arm is long: in front
/// of him, where the arm points to the viewer, nobody sees that.
struct ElbowWatch {
  var side: Float = 0
  var shortest: Float = 9
  var worst: Float = 0
  mutating func look(_ parts: [Part], _ limb: Int) {
    let arm = Watch.arm(parts, limb)
    shortest = min(shortest, arm.reach)
    guard abs(arm.elbow) > 0.10 else { return }
    let now: Float = arm.elbow > 0 ? 1 : -1
    if side != 0 && now != side { worst = max(worst, shortest) }
    (side, shortest) = (now, 9)
  }
}

struct Ending {
  var text = "", stage = 0, rest: Float = 9, flip: Float = 0, hand: Float = -9, tops: Float = 0
}
var plans: [(work: Float, first: Mood, wait: Float, next: Mood, seed: UInt32)] = []
for work in [Float(0), 2.5, 5, 9, 14, 24, 45] {
  for first in moods {
    for wait in [Float(0.7), 1.9, 4.3] {
      for next in [Mood.happy, .done, .nod, .thinking, .read] where next != first {
        for seed in [UInt32(7), 21] { plans.append((work, first, wait, next, seed)) }
      }
    }
  }
}
let endings = all(plans.count) { n -> Ending in
  let (work, first, wait, next, seed) = plans[n]
  var watch = Watch(seed: seed)
  watch.show(.idle, 2 + Float(n % 7) * 0.13)
  if work > 0 { watch.show(.edit, work) }
  watch.show(first, wait)
  var ending = Ending(text: "\(next) after \(work) s of work and \(wait) s of \(first)", stage: watch.stage)
  let isStar = watch.stage >= 3
  let begin = watch.time
  var arms = [ElbowWatch(), ElbowWatch()]
  var (lowest, letGo): ([Float], Float) = ([9, 9], -9)
  while watch.time < begin + 6 {
    watch.show(next, 1 / 60)
    let (parts, now) = (watch.last, watch.time - begin)
    if watch.rig.isCarrying { letGo = now }
    if ending.rest > 8 && now > 0.05 && watch.rig.isPerched && !watch.rig.isCarrying { ending.rest = now }
    let shoulder = parts[0].position.y + 0.30
    for arm in 0..<2 {
      arms[arm].look(parts, arm)
      let hand = parts[3 + 9 * arm].position
      // The hand that has just put the stone down up there comes back, and the star's right arm may cheer.
      let isFull = arm == 0 ? distance(hand, watch.hammer) < 0.44 : now - letGo < 1
      if isFull || arm == 0 && isStar { lowest[arm] = 9; continue }
      // Or it goes up there to fetch the star.
      if arm == 1 && watch.rig.isPerched && now < 1.5 { continue }
      // One that was up already comes down.
      lowest[arm] = min(lowest[arm], hand.y)
      if hand.y > lowest[arm] + 0.02 { ending.hand = max(ending.hand, hand.y - shoulder) }
    }
  }
  ending.flip = max(arms[0].worst, arms[1].worst)
  return ending
}
for (plan, ending) in zip(plans, endings) {
  // Thinking and reading only when he fetches the stone from his shell for it.
  if [.happy, .done, .nod].contains(plan.next) || plan.first == .done || plan.first == .happy { note("elbow-flip", ending.flip, ending.text) }
  if plan.next == .happy { note("empty-hand-up", ending.hand + 1, ending.text) }
}
for stage in 0..<6 {
  let rests = plans.indices.filter { plans[$0].next == .happy && endings[$0].stage == stage }.map { endings[$0].rest }.sorted()
  if isVerbose { print("good news, stage", stage, "times", rests.count, "median", rests[rests.count / 2], "most", rests.last!) }
  expect("good news at stage \(stage) takes \(rests.last!) s", rests.last! < (stage < 3 ? 3.55 : 5.8))
}

// He was stopped: from everywhere he soon has his arms crossed, and stays so for hours: he only breathes.
let stops = all(plans.count) { n -> (Float, String, Watch?) in
  let (work, first, wait, next, seed) = plans[n]
  guard next == .thinking || next == .read && first == .thinking else { return (0, "", nil) }
  var watch = Watch(seed: seed)
  watch.show(.idle, 2 + Float(n % 7) * 0.13)
  if work > 0 { watch.show(.edit, work) }
  watch.show(first == .stopped ? .nod : first, wait)
  let begin = watch.time
  while watch.time < begin + 6 && watch.isAtIt(.stopped) != nil { watch.show(.stopped, 1 / 30) }
  let time = watch.time - begin
  watch.show(.stopped, 1)
  return (time, "stopped after \(work) s of work and \(wait) s of \(first)", watch)
}
for (time, text, watch) in stops {
  note("late-folded", time, text)
  if let watch { collect(watch, text) }
}
if isVerbose { for name in ["stopped-hand-in-stone", "stopped-hand-inside"] { print("PASSES", name, stops.compactMap { $0.2?.worst[name]?.value }.sorted().reversed().prefix(400).enumerated().filter { $0.offset % 20 == 0 }.map(\.element)) } }
if isVerbose { print("folded after", stops.map(\.0).filter { $0 > 0 }.sorted().suffix(5)) }
for (stage, start) in stages.enumerated() {
  var watch = start
  watch.show(.stopped, 4)
  let (hits, hammer, stone) = (watch.hits.count, watch.hammer, watch.stone)
  var (still, longest, lost): (Float, Float, Int) = (0, 0, 0)
  var before = watch.last
  for _ in 0..<(120 * 10) {
    watch.show(.stopped, 0.1)
    let move = (0..<46).map { distance(watch.last[$0].position, before[$0].position) }.max()!
    before = watch.last
    still = move < 0.0004 ? still + 0.1 : 0
    longest = max(longest, still)
    if watch.isAtIt(.stopped) != nil || distance(watch.hammer, hammer) > 0.001 || distance(watch.stone, stone) > 0.001 { lost += 1 }
  }
  expect("stopped at stage \(stage): he strikes or leaves his place \(lost) times", lost == 0 && watch.hits.count == hits)
  if isVerbose { print("stopped", stage, watch.left, watch.right, "reach", watch.reach(ofHand: 0), watch.reach(ofHand: 1), "frozen", longest) }
  expect("stopped at stage \(stage): he is frozen for \(longest) s", longest < 1.5)
  collect(watch, "stopped for long at stage \(stage)")
}

// A step failed, but he goes on: he starts back from the stone with his whole body and both hands, stays there for a
// moment, is over it again soon, and his hand lies on it. Not out of a crouch, where he only gets up, and only a little
// when he has the stone in his hand or on his shell.
for (name, start) in begins {
  for first in moods where first != .stumble {
    for wait in [Float(0.7), 1.9, 4.3] {
      var watch = start
      watch.show(first, wait)
      let (begin, wasUp) = (watch.time, watch.rig.isPerched || watch.rig.isCarrying)
      let from = watch.last[0]
      func lean(_ part: Part) -> Float { atan2(part.rotation.columns.1.z, part.rotation.columns.1.y) * 180 / .pi }
      var (lowest, up, on): (Float, Float, Float) = (9, 9, 9)
      var (back, tilt, hands, stays): (Float, Float, Float, Float) = (0, 0, 0, 0)
      var holds = wasUp
      // Just now he puts his hammer down, and that hand can only follow when it stands.
      let isBusy = first.isWork && distance(watch.right, watch.hammer) < 0.44 && watch.hammer.y < Watch.hammerRest.y + 0.05
      while watch.time < begin + 5 {
        watch.show(.stumble, 1 / 60)
        let (shell, now) = (watch.last[0], watch.time - begin)
        let chest = shell.position.y
        // Or he takes it away only now.
        if now < 0.45 && watch.rig.isCarrying { holds = true }
        if now < 0.45 {
          back = max(back, from.position.z - shell.position.z)
          tilt = max(tilt, lean(from) - lean(shell))
          hands = max(hands, min(watch.left.y, watch.right.y))
        }
        // Compared to where he looks the stone over from.
        if now < 0.8 { lowest = min(lowest, chest) }
        if now < 1.5 && min(watch.left.y, watch.right.y) > 0.75 && !wasUp { stays += 1 / 60 }
        if chest < 1.05 { up = 9 } else if up == 9 { up = now }
        if watch.isAtIt(.stumble) != nil { on = 9 } else if on == 9 { on = now }
      }
      let what = "\(name), stumble after \(wait) s of \(first)"
      if isVerbose { print("START", what, "from", from.position.y, "lowest", lowest, "back", back, "tilt", tilt, "hands", hands, "stays", stays, "up", up, "hand on it", on) }
      expect("\(what): he crouches down to \(lowest)", wasUp || lowest > min(from.position.y, 1.05) - 0.02)
      // Tired out in a crouch he only gets up. With his arms crossed he leans back already, and with both hands out at
      // his sides they are off the stone already.
      let least: (back: Float, tilt: Float, hands: Float, stays: Float)? =
        holds || first == .worry ? nil : first == .stopped ? (0.03, 9, 0.80, 0.50) : first == .waiting ? (0.07, 15, 1.1, 0.9) : (0.22, 18, 1.0, 0.55)
      if let least {
        expect("\(what): he starts back only \(back) and tilts \(tilt) degrees", back > least.back && tilt > least.tilt)
        expect("\(what): his hands get up to \(hands) and stay up for \(stays) s", isBusy || hands > least.hands && stays > least.stays && stays < 1.2)
      }
      // He pulls a stone that he is reading back with him.
      if first == .read && watch.stage == 0 && wait > 1 { expect("\(what): he reads on, back \(back), tilt \(tilt)", back > 0.15 && tilt > 18) }
      note("late-up", up, what)
      if !wasUp { note("late-hand-on-stone", on, what) }
      collect(watch, what)
    }
  }
}
// The news is gone again at any step, while his hand has only just left the stone: his arm does not fly through his shell.
let cuts = (3...5).flatMap { stage in (0...10).flatMap { work in (1...60).map { (stage: stage, work: 5 + 0.2 * Float(work), steps: $0) } } }
let flings = all(cuts.count) { n -> (depth: Float, speed: Float) in
  let cut = cuts[n]
  var watch = stages[cut.stage]
  watch.show(.idle, 2)
  watch.show(.edit, cut.work)
  watch.show(.stumble, Float(cut.steps) / 120)
  var (depth, speed): (Float, Float) = (-9, 0)
  for _ in 0..<90 {
    let before = watch.left
    watch.show(.thinking, 1 / 120)
    speed = max(speed, distance(before, watch.left) * 120)
    let shell = ShellSpace(position: watch.last[0].position, rotation: watch.last[0].rotation)
    for part in watch.last[11..<19] {
      for point in limbPoints[part.mesh]! { depth = max(depth, shell.depth(of: part.position + part.rotation * point)) }
    }
  }
  return (depth, speed)
}
for (cut, fling) in zip(cuts, flings) {
  let what = "stage \(cut.stage), \(cut.work) s of edit, \(cut.steps) steps of stumble, then thinking"
  note("cut-in-shell", fling.depth, what)
  note("cut-speed", fling.speed, what)
}
// He uncrosses his arms for whatever comes, and they do not go through each other.
for (stage, start) in stages.enumerated() {
  for wait in [Float(4), 5.7] {
    for next in moods where next != .stopped {
      var watch = start
      watch.show(.stopped, wait)
      watch.show(next, 1)
      collect(watch, "stage \(stage), \(next) after \(wait) s of stopped")
    }
  }
}
// Bad news that flickers does not push him over.
for other in moods where other != .stumble {
  for steps in [1, 2, 4, 9, 20] {
    var watch = stages[0]
    var tilt: Float = 0
    for i in 0..<(600 / steps) {
      watch.show(i % 2 == 0 ? .stumble : other, Float(steps) / 120)
      tilt = max(tilt, acos(min(1, watch.last[0].rotation.columns.1.y)) * 180 / .pi)
    }
    note("flicker-tilt", tilt, "stumble and \(other), \(steps) steps each")
  }
}
// His clock starts again after an hour. Bad news shortly before that does not weaken what comes after it.
func start(_ rig: inout Rig) -> Float {
  let from = rig.parts()[0].position.z
  rig.setMood(.stumble)
  rig.advance(steps: 12)
  return from - rig.parts()[0].position.z
}
var hourly = Rig()
var recoils: [Float] = []
for minutes in [1, 58, 2, 1] {
  hourly.setMood(.idle)
  hourly.advance(steps: minutes * 60 * 120)
  recoils.append(start(&hourly))
}
if isVerbose { print("starts back in 0.1 s, around the hour", recoils) }
expect("around the hour he starts back \(recoils)", recoils.allSatisfy { $0 > 0.165 })

var hops: [Float] = []
for (stage, start) in stages.enumerated() {
  hops.append(cheers(start, "good news at stage \(stage)"))
  var shown = start
  shown.show(.done, 5)
  let again = cheers(shown, "the same news again at stage \(stage)")
  expect("he hops \(again) for the same stone at stage \(stage)", again < 0.02)
}
expect("he hops \(hops)", hops[0...2].allSatisfy { $0 < 0.02 } && hops[3...].allSatisfy { $0 > 0.2 })
// Whatever interrupts the good news: the stone stays in the picture.
let handovers = all(stages.count * 40) { i -> Float in
  var watch = stages[i / 40]
  watch.show(.happy, 0.1 + 0.1 * Float(i % 40))
  var worst: Float = 0
  for _ in 0..<(3 * 30) { watch.show(.done, 1 / 30); worst = max(worst, edges(watch.last[Rig.workStonePart]).side) }
  return worst
}
for (i, worst) in handovers.enumerated() { note("stone-aside", worst, "stage \(i / 40), done after \(0.1 + 0.1 * Float(i % 40)) s of good news") }
for part in Rig.litterParts {
  let stone = Rig().parts()[part]
  let down = allPoints(of: stone.mesh).map { q -> Float in
    let v = stone.position + stone.rotation * q - Camera.eye
    return -dot(v, Camera.up) / (tan(Camera.fieldOfView / 2) * dot(v, Camera.forward))
  }.max()!
  expect("the pebble \(part) is at \(down) of the lower edge", down < 0.97)
}

// Something new after "finished": the stone comes down from his shell first, and only then his hand goes to his chin.
for (stage, start) in stages.enumerated() {
  for next in [Mood.thinking, .read, .search, .edit, .run] {
    var watch = start
    watch.show(.done, 5)
    let begin = watch.time
    var (gone, chin): (Float?, Bool) = (nil, false)
    for _ in 0..<(4 * 30) {
      watch.show(next, 1 / 30)
      if gone == nil && watch.stone.y < watch.last[0].position.y + 0.65 { gone = watch.time - begin }
      if next == .thinking && watch.right.y > 0.9 && (watch.rig.isPerched || watch.rig.isCarrying) { chin = true }
    }
    if isVerbose { print("gone", stage, next, gone ?? 99) }
    // A rough stone that he wants to read he only takes in front of him.
    if stage == 0 && next == .read { expect("a rough one stays up \(gone ?? 99) s", (gone ?? 99) < 1.85) } else { note("late-gone", gone ?? 99, "\(next) after done at stage \(stage)") }
    expect("he thinks with the stone in the other hand at stage \(stage)", !chin)
    watch.show(next, 4)
    expect("\(next) after done at stage \(stage): \(watch.isAtIt(next) ?? "")", watch.isAtIt(next) == nil)
    if next == .thinking { expect("his hand is not at his chin at stage \(stage)", watch.right.y > 0.9) }
  }
}

// Called away and back while his hand is at the stone on his shell: it does not jump.
let calledBack = all(3 * 60) { i -> Watch in
  var watch = stages[1 + i / 60 * 2]
  watch.show(.done, 5)
  watch.show(i % 2 == 0 ? .read : .thinking, 1.0 + Float(i % 60) / 60)
  watch.show(.done, 2)
  return watch
}
let hardlyGone = all(120) { n -> Watch in
  var watch = Watch()
  watch.show(.idle, 2)
  watch.show(.done, 2.1 + Float(n) / 120)
  watch.show(.read, 0.2)
  watch.show(.done, 2)
  return watch
}
for (n, watch) in hardlyGone.enumerated() { collect(watch, "called back at step \(n)") }
for (i, watch) in calledBack.enumerated() { collect(watch, "called back after \(1.0 + Float(i % 60) / 60) s") }

// With the stone on the ground he holds it up at his chest and the hammer stays low, his feet stay where they are, and
// the stone is down again soon.
for (name, start) in begins {
  for first in [Mood.idle, .edit, .run, .search] {
    var watch = start
    watch.show(first, 3.1)
    let (begin, ground) = (watch.time, watch.rig.stoneRest.y)
    let feet = (2..<5).map { watch.last[3 + 9 * $0].position.y }
    var (lift, foot, held, ends, tool): (Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0)
    var palm: Float = 0
    for _ in 0..<(4 * 120) {
      watch.show(.nod, 1 / 120)
      let height = watch.stone.y - ground
      lift = max(lift, height)
      if height > 0.6 { held += 1 / 120 }
      // The stone rests on the palm, and he stands tall with it.
      let isUnder = watch.left.y < watch.stone.y - 0.12 && distance(SIMD2(watch.left.x, watch.left.z), SIMD2(watch.stone.x, watch.stone.z)) < 0.30
      if isUnder && height > 0.8 && watch.last[0].position.y > Rig.standHeight + 0.06 { palm += 1 / 120 }
      // It may come down from a blow.
      if held > 0.3 && height > 0.6 { tool = max(tool, watch.hammer.y) }
      if height > 0.02 { ends = watch.time - begin }
      if height > 0.03 { expect("\(name), nod after \(first): nothing holds the stone", distance(watch.left, watch.stone) < 0.55) }
      foot = max(foot, (2..<5).map { watch.last[3 + 9 * $0].position.y - feet[$0 - 2] }.min()!)
    }
    if isVerbose { print("nod", name, first, "lift", lift, "held", held, "ends", ends, "hammer", tool) }
    expect("\(name), nod after \(first): the stone gets up \(lift)", lift > 0.9 && lift < 1.1)
    expect("\(name), nod after \(first): it lies on his palm for \(palm) s", palm > 0.8 && palm < 1.4)
    expect("\(name), nod after \(first): he holds it up for \(held) s", held > 0.75 && held < 1.6)
    expect("\(name), nod after \(first): the hammer is at \(tool)", tool < 0.75)
    expect("\(name), nod after \(first): his feet go up \(foot)", foot < 0.05)
    expect("\(name), nod after \(first): it takes \(ends) s", ends < 3.5)
  }
}

// The names from the pane: a kind of work that he does not know, or none, means that a command runs.
let names: [(String, Mood?)] = [
  ("idle", .idle), ("done", .done), ("thinking", .thinking), ("worry", .worry), ("nod", .nod), ("happy", .happy),
  ("waiting", .waiting), ("working read", .read), ("working search", .search), ("working edit", .edit),
  ("stopped", .stopped), ("stumble", .stumble), ("working run", .run), ("working", .run), ("working dance", .run), ("read", nil), ("workings", nil), ("", nil),
]
for (name, mood) in names { expect("mood '\(name)' is \(String(describing: Mood(name: name)))", Mood(name: name) == mood) }

// Loose stones do not balance on a point: they lie a little way in the ground, on a broad side.
var calmRig = Rig()
calmRig.advance(steps: 240)
for part in [calmRig.parts()[Rig.workStonePart], calmRig.parts()[Rig.hammerPart]] {
  let points = allPoints(of: part.mesh).map { part.position + part.rotation * $0 }
  let buried = points.filter { $0.y < 0 }
  let depth = -(points.map(\.y).min() ?? 0)
  func width(_ side: (Vec3) -> Float) -> Float { (buried.map(side).max() ?? 0) - (buried.map(side).min() ?? 0) }
  let foot = min(width { $0.x }, width { $0.z })
  if isVerbose { print("stone \(part.mesh) is \(depth) deep and stands on \(foot)") }
  expect("stone \(part.mesh) is \(depth) deep and stands on \(foot)", (0.005...0.07).contains(depth) && foot > 0.12)
}

// The hammer goes up in front of him, with the elbow out to the side. His body goes up with it and comes down
// behind the blow, and the hammer is fast when it hits.
var swing = Rig()
swing.setMood(.edit)
var (before, top) = (swing.parts(), swing.parts())
var (blowsSeen, stepsSeen, falls) = (0, 0, [Float]())
var (bounceFrom, bounce) = (0, [Float]())
for _ in 0..<(20 * 120) {
  let wasHit = swing.impact > 0.6
  swing.advance(steps: 1)
  let parts = swing.parts()
  stepsSeen += 1
  if blowsSeen > 0 && stepsSeen % 4 == 0 { note("hidden-forearm", 1 - Watch.visibleForearm(parts, arm: 0), "an edit") }
  if parts[3].position.y > top[3].position.y { top = parts }
  // The first ones are short.
  if swing.impact > 0.6 && !wasHit && parts[Rig.workStonePart].mesh != MeshSlot.workStone {
    let speed = falls.suffix(3).max()!
    let drop = top[0].position.y - parts[0].position.y
    let elbow = top[2].position * 2 - top[3].position
    let aside = dot(top[Rig.hammerPart].position - top[0].position, Camera.right)
    if isVerbose && blowsSeen == 0 { print("blow: speed", speed, "drop", drop, "elbow", elbow, "hammer", top[Rig.hammerPart].position, aside) }
    expect("the hammer hits at \(speed)", speed > 7.5)
    expect("his body comes down by \(drop)", drop > 0.12)
    expect("the hammer is \(aside) beside him at the top", abs(aside) < 0.55)
    expect("the elbow is at \(elbow)", elbow.x > top[3].position.x + 0.3)
    // Up there it stands against the background, above his crown and well above his shoulders, and it is sharp.
    func height(_ p: Vec3) -> Float { dot(p - Camera.eye, Camera.up) / dot(p - Camera.eye, Camera.forward) * Camera.distance }
    let raised = height(top[Rig.hammerPart].position)
    let crown = height(top[0].position + top[0].rotation * Vec3(0, 0.72, 0))
    let shoulder = max(height(elbow), height(top[10].position * 2 - top[0].position))
    let blur = abs(dot(top[Rig.hammerPart].position - Camera.eye, Camera.forward) - Camera.focus(on: top[Rig.workStonePart].position))
    if isVerbose { print("top: over the crown", raised - crown, "over the shoulder", raised - shoulder, "blur", blur) }
    expect("the hammer is \(raised - crown) above his crown", raised - crown > 0.12)
    expect("the hammer is \(raised - shoulder) above his shoulders", raised - shoulder > 0.45)
    // Half a unit is a blur of half a pixel in a picture 384 wide.
    expect("the raised hammer is \(blur) out of focus", blur < 0.5)
    // It is cocked: it leans outward over his shoulder, out of the line of the forearm, and shows its long side.
    func inPicture(_ v: Vec3) -> SIMD2<Float> { SIMD2(dot(v, Camera.right), dot(v, Camera.up)) }
    func tilt(_ v: SIMD2<Float>) -> Float { atan2(v.x, v.y) * 180 / .pi }
    let long = inPicture(-top[Rig.hammerPart].rotation.columns.1)
    let bend = tilt(long) - tilt(inPicture(top[3].position - elbow))
    if isVerbose { print("cocked: leans", tilt(long), "to the forearm", bend, "long side", length(long)) }
    expect("the hammer leans \(tilt(long)) degrees outward", (15...50).contains(tilt(long)))
    expect("the hammer is only \(bend) degrees out of the line of the forearm", bend > 40)
    expect("the hammer shows only \(length(long)) of its long side", length(long) > 0.6)
    blowsSeen += 1
    top = parts
  }
  // After a hard blow it bounces off, and comes back to the stone.
  if swing.impact > 0.6 && !wasHit { (bounceFrom, bounce) = (stepsSeen, [parts[Rig.hammerPart].position.y]) }
  if bounceFrom > 0 && stepsSeen > bounceFrom {
    bounce.append(parts[Rig.hammerPart].position.y)
    if bounce.count == 15 {
      let peak = bounce.firstIndex(of: bounce.max()!)!
      let (up, back) = (bounce[peak] - bounce[0], bounce[peak] - bounce[peak...].min()!)
      if isVerbose { print("bounce", up, back, "after steps", peak) }
      expect("the hammer bounces \(up), \(back) after \(peak) steps", up > 0.04 && up < 0.13 && back > 0.04 && (4...9).contains(peak))
      bounceFrom = 0
    }
  }
  falls.append((before[Rig.hammerPart].position.y - parts[Rig.hammerPart].position.y) * 120)
  before = parts
}
expect("only \(blowsSeen) hard blows", blowsSeen >= 4)

// Someone is being asked something: both hands are open, out at his sides and no higher than his shell. He lifts
// them now and then, and never at the same pace.
for start in [Rig(seed: 7), Rig(seed: 11), star.rig] {
  var waiter = start
  waiter.setMood(.waiting)
  waiter.advance(steps: 360)
  var (lifts, lastLift, low) = ([Float](), Float(-9), Float(9))
  var heights: [Float] = []
  for step in 0..<(60 * 120) {
    waiter.advance(steps: 1)
    let parts = waiter.parts()
    let (right, left) = (parts[3].position, parts[12].position)
    low = min(low, right.x, -left.x)
    heights.append((right.y + left.y) / 2)
    if step % 60 == 0 {
      for hand in [3, 12] {
        let tips = (0..<3).map { parts[hand + 2 + 2 * $0].position }
        let open = tips.map { distance($0, (tips[0] + tips[1] + tips[2]) / 3) }.min()!
        expect("his hand is only \(open) open", open > 0.19)
        // The palm shows, and all fingers: one is toward his body, and the others are further out.
        let outward = tips.map { $0.x * (hand == 3 ? 1 : -1) }
        expect("his palm is turned away: \(outward)", outward[0] + 0.1 < min(outward[1], outward[2]))
        expect("his hand is at \(parts[hand].position.y)", (1.1...1.9).contains(parts[hand].position.y))
      }
    }
  }
  let calm = heights.sorted()[heights.count / 2]
  for (step, height) in heights.enumerated() where height > calm + 0.08 {
    let now = Float(step) / 120
    if now - lastLift > 2 { lifts.append(now) }
    lastLift = now
  }
  let pauses = zip(lifts.dropFirst(), lifts).map { $0 - $1 }
  let quiet = max(pauses.max() ?? 60, 60 - (lifts.last ?? 0))
  expect("for \(quiet) s he does not beckon", quiet < 7.5)
  expect("he lifts his hands only by \(heights.max()! - calm)", heights.max()! - calm > 0.18)
  if isVerbose { print("shrugs", pauses, "hands out", low, "calm", calm) }
  expect("his hands come in to \(low)", low > 0.95)
  expect("he beckons every \(pauses) s", pauses.count >= 7 && pauses.allSatisfy { (4.8...7.3).contains($0) } && pauses.max()! - pauses.min()! > 0.5)
}

// He asks within a second or so, and with empty hands, whatever he was at.
var slowest: (Float, String) = (0, "")
// The hammer he drops, so with that it goes faster than with the stone.
var slowestDrop: (Float, String) = (0, "")
for from in moods where from != .waiting {
  for (name, start) in [("rough", stages[0]), ("star", star)] {
    for moment in 0..<16 {
      var watch = start
      watch.show(from, 0.2 + 0.31 * Float(moment))
      let begin = watch.time
      while watch.isAtIt(.waiting) != nil && watch.time < begin + 5 { watch.show(.waiting, 0.05) }
      let isHammering = from == .edit || from == .run
      if isHammering && watch.time - begin > slowestDrop.0 { slowestDrop = (watch.time - begin, "\(name), \(from) \(moment)") }
      if watch.time - begin > slowest.0 { slowest = (watch.time - begin, "\(name), \(from) \(moment)") }
      collect(watch, "\(from), then waiting")
    }
  }
}
note("late-asking", slowest.0, slowest.1)
note("late-drop", slowestDrop.0, slowestDrop.1)

// While he swaps the stone behind his back his arm stays an arm: the forearm is out of sight for a moment at most.
for (stage, start) in stages.enumerated().dropFirst() {
  for kind in kinds {
    var swapper = start
    swapper.show(.done, 5)
    let begin = swapper.time
    var (hidden, least): (Float, Float) = (0, 1)
    while swapper.time < begin + 5 {
      swapper.show(kind, 1 / 30)
      let share = Watch.visibleForearm(swapper.last, arm: 1)
      hidden = share < 0.5 ? hidden + 1 / 30 : 0
      least = min(least, share)
      note("long-hidden", hidden, "the swap at stage \(stage) for \(kind)")
    }
    if isVerbose && stage % 2 == 1 { print("forearm", stage, kind, least) }
    expect("no swap at stage \(stage) for \(kind)", swapper.swaps == 1)
  }
}

// The blow lands when the hammer is there: in the step in which the stone changes and jerks the hammer touches it, by the
// distance of their points, and it was never faster than in the last frame before that. The same for the light ones.
let stonePoints = (0...MeshSlot.lastStage).map { allPoints(of: MeshSlot.workStone(stage: $0)) }
let hammerSkin = allPoints(of: MeshSlot.hammerStone)
func hammerRoom(_ parts: [Part], to stone: Part) -> Float {
  let hammer = parts[Rig.hammerPart]
  let near = hammerSkin.map { stone.rotation.transpose * (hammer.position + hammer.rotation * $0 - stone.position) }
    .sorted { $0.y < $1.y }.prefix(400)
  return near.map { a in stonePoints[Watch.stage(stone)].map { distance_squared($0, a) }.min()! }.min()!.squareRoot()
}
struct Landing { var (stage, isHard, room, last, best, name) = (0, false, Float(0), Float(0), Float(0), "") }
let landings = all(24) { n -> [Landing] in
  var (watch, found, hammers) = (Watch(seed: UInt32(n)), [Landing](), [Part]())
  watch.show(.idle, 1 + 0.1 * Float(n % 5))
  watch.show(.edit, 0)
  for _ in 0..<(45 * 120) {
    let (before, wasHit) = (watch.last, watch.rig.impact)
    watch.step()
    hammers.append(watch.last[Rig.hammerPart])
    guard watch.rig.impact > 0.3 && watch.rig.impact > wasHit else { continue }
    // How fast the end that hits it was, in frames of 1/30 s, counted back from the contact.
    let half = stoneHalfSizes[MeshSlot.hammerStone].y * (hammers.last!.rotation.columns.1.y < 0 ? 1 : -1)
    let ends = hammers.suffix(33).map { $0.position + half * $0.rotation.columns.1 }
    let frames = (0..<8).map { distance(ends[ends.count - 1 - 4 * $0], ends[ends.count - 5 - 4 * $0]) * 30 }
    // Without the jerk that the blow itself gives the stone.
    var stone = watch.last[Rig.workStonePart]
    stone.position = before[Rig.workStonePart].position
    found.append(Landing(stage: watch.stage, isHard: watch.rig.impact > 0.65, room: hammerRoom(watch.last, to: stone),
      last: frames[0], best: frames.max()!, name: "seed \(n) at \(watch.time) s"))
  }
  return found
}.flatMap { $0 }
for landing in landings {
  note(landing.isHard ? "early-blow" : "early-tap", landing.room, landing.name)
  if isVerbose && landing.isHard && landing.best > landing.last { print("slow end", landing) }
  if landing.isHard { note("slow-end", landing.best / landing.last, landing.name) }
}
if isVerbose { print("landings", landings.count, "hard", landings.filter(\.isHard).count, "speed", landings.filter(\.isHard).map(\.last).min()!) }
expect("only \(landings.count) blows land", landings.count > 300)

// Asked in the middle of a swing he drops the hammer. It falls clear of him, tips over and lies still, and he takes it
// up from there when he goes on.
for (name, start) in begins {
  var (drops, slowest): (Int, Float) = (0, 0)
  for moment in 0..<60 {
    var dropper = start
    dropper.show(.edit, 2 + Float(moment) / 20)
    let begin = dropper.time
    var landed: Float?
    var knocked = false
    for _ in 0..<(3 * 120) {
      dropper.show(.waiting, 1 / 120)
      let low = hammerPoints.map { dot(dropper.last[Rig.hammerPart].rotation * $0, Vec3(0, 1, 0)) }.min()! + dropper.hammer.y
      if landed == nil && dropper.rig.isHammerFalling && low < 0.02 { landed = dropper.time }
      if let landed, dropper.rig.isHammerFalling, dropper.time > landed + 0.03 && low > 0.02 { knocked = true }
    }
    guard let landed else { continue }  // he had it down already
    drops += 1
    let lies = dropper.last[Rig.hammerPart]
    expect("\(name) \(moment): the dropped hammer stands", abs(lies.rotation.columns.1.y) < 0.02)
    expect("\(name) \(moment): the dropped hammer does not knock", knocked)
    let aside = lies.position - Watch.hammerRest
    expect("\(name) \(moment): the dropped hammer is \(aside) from its place", length(SIMD2(aside.x, aside.z)) < 0.001)
    let settled = dropper.time - dropper.hammerStill - landed
    expect("\(name) \(moment): it tips over for \(settled) s", (0.3...0.7).contains(settled))
    slowest = max(slowest, landed - begin)
    let place = lies.position
    dropper.show(.waiting, 3)
    expect("\(name) \(moment): the hammer moves by itself", distance(place, dropper.hammer) < 1e-5)
    dropper.show(.edit, 4)
    expect("\(name) \(moment): he does not take it up again: \(dropper.isAtIt(.edit) ?? "")", dropper.isAtIt(.edit) == nil)
    dropper.show(.idle, 3)
    expect("\(name) \(moment): he does not put it down properly", distance(dropper.hammer, Watch.hammerRest) < 0.001)
    collect(dropper, "the hammer dropped, \(name) \(moment)")
  }
  if isVerbose { print("drops", name, drops, "down after", slowest) }
  expect("\(name): only \(drops) drops", drops > 30)
}

// He changes his mind at any step while he takes up a hammer that lies there: it does not go into the ground.
let regrets = all(240) { n -> Watch in
  var watch = Watch()
  watch.show(.idle, 2)
  watch.show(.edit, n < 120 ? 2.3 : 3)
  watch.show(.waiting, n < 120 ? 0.6 : 1.5)
  watch.show(.edit, 0.3 + Float(n % 120) / 120)
  watch.show(.idle, 1)
  return watch
}
for (n, watch) in regrets.enumerated() { collect(watch, "regret \(n)") }
// He is asked while he already puts the hammer down: however low it is, it does not slide to its place at once.
// That needs a hammer that is just above the ground, so it goes step by step through the end of the second blow.
let lowDrops = all(1440) { n -> Watch in
  var watch = Watch()
  watch.show(.idle, 2)
  watch.show(.edit, 3.65 + Float(n / 40) / 120)
  watch.show(.idle, Float(n % 40) / 120)
  watch.show(.waiting, 1)
  return watch
}
for (n, watch) in lowDrops.enumerated() { collect(watch, "low drop \(n)") }

// The stone he holds up, looks at or carries on his shell is sharp.
for (mood, wait) in [(Mood.happy, Float(2)), (.done, 6), (.read, 4)] {
  var watch = star
  watch.show(mood, wait)
  let depth = dot(watch.stone - Camera.eye, Camera.forward)
  let focus = Camera.focus(on: watch.stone)
  if isVerbose { print("focus", mood, "stone at", depth, "focus at", focus) }
  expect("in \(mood) the focus is at \(focus) and the stone at \(depth)", abs(focus - depth) < 0.45)
}

// The chips of a blow fly another way every time.
func firstChips(_ seed: UInt32) -> [Vec3] {
  var rig = Rig(chipSeed: seed)
  rig.setMood(.edit)
  let chips = Rig.workStonePart + 1..<Rig.litterParts.lowerBound
  for _ in 0..<(30 * 120) where rig.parts()[Rig.workStonePart].mesh == MeshSlot.workStone(stage: 0) { rig.advance(steps: 1) }
  rig.advance(steps: 24)
  return rig.parts()[chips].map(\.position)
}
let landed = (1...6).map { firstChips(UInt32($0 * 7919)) }
var alike = 0
for i in 0..<6 { for j in 0..<i {
  // The nearest chip of the other burst, on average over this one.
  let way = landed[i].map { chip in landed[j].map { distance($0, chip) }.min()! }.reduce(0, +) / Float(landed[i].count)
  if way < 0.05 { alike += 1 }
} }
expect("\(alike) of 15 pairs of bursts are alike", alike == 0)

// The chips of a blow keep their size as long as somebody sees them, and are out of the picture before the next blow.
for seed in 1...12 {
  var rig = Rig(chipSeed: UInt32(seed * 7919))
  rig.setMood(.edit)
  let chips = Rig.workStonePart + 1..<Rig.litterParts.lowerBound
  for _ in 0..<(30 * 120) where rig.parts()[Rig.workStonePart].mesh == MeshSlot.workStone(stage: 0) { rig.advance(steps: 1) }
  func size(_ part: Part) -> Float { length(part.rotation.columns.0) }
  var before = rig.parts()
  let sizes = chips.map { size(before[$0]) }
  expect("\(sizes) are no chips", sizes.allSatisfy { $0 > 0.1 })
  for _ in 0..<160 {
    rig.advance(steps: 1)
    let parts = rig.parts()
    for (i, chip) in chips.enumerated() where size(before[chip]) > 0.01 {
      let v = before[chip].position - Camera.eye
      let down = -dot(v, Camera.up) / (tan(Camera.fieldOfView / 2) * dot(v, Camera.forward))
      expect("a chip shrinks at \(down) of the picture", abs(size(parts[chip]) - sizes[i]) < 1e-4 || down > 1)
    }
    before = parts
  }
  expect("a chip is still there after 1.3 s", chips.allSatisfy { size(before[$0]) < 0.01 })
}

// Old chips: he pushes them around where he searches, and nowhere else.
var search = Watch()
search.show(.idle, 3)
let litter = search.last[Rig.litterParts].map(\.position)
search.show(.edit, 6)
expect("chips move by themselves", zip(litter, search.last[Rig.litterParts]).allSatisfy { distance($0, $1.position) < 1e-5 })
search.show(.search, 12)
let pushed = zip(litter, search.last[Rig.litterParts]).filter { distance($0, $1.position) > 0.03 }.count
expect("he pushes only \(pushed) chips", pushed >= 2)
search.show(.search, 300)
let strayed = search.last[Rig.litterParts].prefix(4).map { distance($0.position, Vec3(0.30, 0, 1.44)) }.max()!
expect("a chip gets \(strayed) away", strayed < 0.25)
collect(search, "searching")

// When he reads he turns the stone slowly this way and that, and strokes along its edge, with pauses.
for (name, start) in begins {
  var reader = start
  reader.show(.read, 4)
  var (asides, leans, ways, gaps) = ([Float](), [Float](), [Float](), [Float]())
  for _ in 0..<(40 * 30) {
    reader.show(.read, 1 / 30)
    let front = reader.last[Rig.workStonePart].rotation * StarPose.axes.columns.2
    asides.append(atan2(dot(front, StarPose.axes.columns.0), dot(front, StarPose.axes.columns.2)) * 180 / .pi)
    leans.append(asin(dot(front, StarPose.axes.columns.1)) * 180 / .pi)
    let hand = reader.right - reader.stone
    ways.append(atan2(hand.y, hand.x) * 180 / .pi)
    gaps.append(length(hand))
  }
  let turns = zip(asides.dropFirst(), asides).map { abs($0 - $1) * 30 }
  let steps = zip(ways.dropFirst(), ways).map { abs($0 - $1) * 30 }
  let rests = Float(steps.filter { $0 < 2 }.count) / Float(steps.count)
  if isVerbose { print("reading", name, "aside", asides.min()!, asides.max()!, "lean", leans.min()!, leans.max()!, "speed", turns.max()!, "way", ways.min()!, ways.max()!, "gap", gaps.min()!, gaps.max()!, "rests", rests) }
  expect("reading \(name): he turns the stone by \(asides.max()! - asides.min()!) and \(leans.max()! - leans.min()!) degrees", asides.max()! - asides.min()! > 45 && leans.max()! - leans.min()! > 18)
  expect("reading \(name): the stone turns with \(turns.max()!) degrees a second", turns.max()! < 32)
  expect("reading \(name): the hand gets from \(ways.min()!) to \(ways.max()!) degrees", ways.max()! - ways.min()! > 48)
  expect("reading \(name): the hand is \(gaps.min()!) to \(gaps.max()!) away", gaps.min()! > 0.375 && gaps.max()! < 0.40)
  expect("reading \(name): the hand rests for \(rests) of the time", (0.3...0.65).contains(rests))
}

// When he searches he pushes along the ground, again and again, and lifts his hand between.
do {
  var searcher = stages[0]
  searcher.show(.search, 4)
  var (pushes, from, isDown) = ([Float](), Vec3.zero, false)
  for _ in 0..<(60 * 30) {
    searcher.show(.search, 1 / 30)
    let hand = searcher.right
    if hand.y < 0.252 {
      if !isDown { (from, pushes) = (hand, pushes + [0]) }
      pushes[pushes.count - 1] = max(pushes.last!, distance(hand, from))
    }
    isDown = hand.y < 0.252
  }
  let usual = pushes.sorted()[pushes.count / 2]
  if isVerbose { print("pushes", pushes.count, "usual", usual) }
  expect("\(pushes.count) pushes in a minute", (18...36).contains(pushes.count))
  expect("he pushes \(usual) far", usual > 0.09)
}

// Moods at random.
let rounds = all(8) { round -> Watch in
  var state = UInt64(round + 1)
  func random() -> Float {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Float(state >> 40) / 16_777_216
  }
  var watch = Watch(seed: round == 0 ? 7 : UInt32(round))
  while watch.time < 300 {
    let mood = random() < 0.35 ? Mood.edit : moods[Int(random() * (Float(moods.count) - 0.001))]
    watch.show(mood, mood == .edit && random() < 0.5 ? 6 + 25 * random() : 0.15 + 4 * random())
  }
  return watch
}
for (i, watch) in rounds.enumerated() { collect(watch, "random \(i + 1)") }

// The number of frames a second makes no difference.
var (slow, fast) = (star.rig, star.rig)
for mood in [Mood.happy, .idle, .edit, .read, .search, .nod] {
  slow.setMood(mood)
  fast.setMood(mood)
  for _ in 0..<60 {
    slow.advance(steps: 8)
    fast.advance(steps: 4)
    fast.advance(steps: 4)
  }
  let gaps = zip(slow.parts(), fast.parts()).map { distance($0.position, $1.position) }
  expect("15 frames a second look different", gaps.max()! < 0.001)
}

// Many changes of mind in a short time.
let bursts = all(3000) { n -> Watch in
  var state = UInt64(n + 1) &* 7919
  func random() -> Float {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Float(state >> 40) / 16_777_216
  }
  func any() -> Mood { moods[Int(random() * (Float(moods.count) - 0.001))] }
  _ = random()
  var watch = Watch(seed: UInt32(n))
  watch.show(.idle, 2)
  watch.show(.edit, 0.5 + 22 * random() * random())
  if n % 2 == 0 {
    // The stone goes to his shell and he puts it down again, and then he needs a new one.
    watch.show(random() < 0.5 ? .happy : .done, 1 + 3 * random())
    watch.show([.thinking, .idle, .worry, .waiting, .done, .nod][Int(random() * 5.999)], 2.5 * random() * random())
    watch.show(kinds[Int(random() * 3.999)], 3)
  } else {
    for _ in 0..<5 { watch.show(random() < 0.35 ? .edit : any(), 0.03 + 3.5 * random() * random()) }
  }
  watch.show(any(), 2)
  return watch
}
// Three quick changes while the stone is over his crown can still bring it too deep into his shell: he sinks or gets up
// under it. That is not solved, only kept from getting worse, so it has limits of its own.
for (n, watch) in bursts.enumerated() {
  var watch = watch
  for name in ["in-shell", "rough-in-shell", "held-pierced"] {
    if let found = watch.worst.removeValue(forKey: name) { note("burst-\(name)", found.value, "burst \(n), \(found.mood) at \(found.time) s") }
  }
  collect(watch, "burst \(n)")
}
// These went wrong once: a stone in sight behind him, a hammer in the ground and one that slid, and a late blow.
for (name, script) in [
  ("seen", [(Mood.idle, 2), (.edit, 16), (.happy, 2.956), (.thinking, 1.692), (.read, 5)]),
  ("in the ground", [(.idle, 2), (.edit, 2.7), (.waiting, 0.15), (.edit, 0.667), (.idle, 7)]),
  ("slid", [(.idle, 2), (.edit, 3.925), (.idle, 0.075), (.waiting, 4)]),
  ("late", [(.idle, 2), (.edit, 30), (.idle, 3), (.run, 7.25), (.edit, 7)]),
] as [(String, [(Mood, Float)])] {
  var watch = Watch()
  for (mood, seconds) in script { watch.show(mood, seconds) }
  collect(watch, name)
}

// Nobody sees him take another stone.
let views = all(swapViews.count) { max(Watch.visiblePart(swapViews[$0].before), Watch.visiblePart(swapViews[$0].after)) }
if isVerbose { print("swaps seen", views.filter { $0 > 0.01 }.count, views.sorted().suffix(6)) }
let clearest = views.indices.max { views[$0] < views[$1] }
worst["visible-swap"] = clearest.map { (views[$0], "\(swapViews[$0].name), \(views.count) swaps") } ?? (1, "")
expect("only \(views.count) swaps", views.count > 20)

/// The largest honest value of everything, plus a little. Lengths are in units, turns in degrees per step.
let limits: [String: Float] = [
  // A hand that leaves his tools in the resting place starts a trace harder (0.0113), and the rough stone may be let go
  // in work with the hand still on it (0.0675): both are far below a pixel more than before.
  "stone-jerk": 0.01, "hand-jerk": 0.0115, "cheer-jerk": 0.025, "landing": 0.010, "stones": 0, "wrong-stage": 0, "hit": 0.032, "jump": 0.07, "spin": 5.5, "snap": 2, "front": 2.5, "front-on-shell": 20,
  // The rough stone is round below and lies a little in the ground.
  "rough-sunk": 0.065, "sunk": 0.022, "slip": 0.03, "regrip": 0.101, "pierced": 0.07, "held-pierced": 0.07, "loose": 0.01,
  // A stone that he lifts off his shell or puts there turns a little in his hand.
  "in-shell": 0.075, "rough-in-shell": 0.13, "on-shell": 0.03, "rough-on-shell": 0.11, "in-limb": 0.07, "slides": 0.001, "gap": 0, "late-asking": 2.0, "late-drop": 1.25, "late-release": 0.65, "hidden": 0.4, "late-kind": 6, "hammer-sunk": 0.055, "stone-aside": 0.98, "late-gone": 1.65, "late-hit": 0.02, "late-rise": 0.21, "elbow-flip": 0.80, "empty-hand-up": 1.05, "late-folded": 3.2, "late-up": 1.5, "late-hand-on-stone": 1.6, "stone-unseen": 3, "hand-unseen": 3, "late-rest": 4, "late-rest-rough": 5, "late-rest-star": 5.7, "frozen": 0.5, "frozen-empty": 2.0, "frozen-shown": 2.0, "elbow-step": 0.33, "early-blow": 0.03, "early-tap": 0.03, "slow-end": 1.0, "burst-in-shell": 0.16, "burst-rough-in-shell": 0.145, "burst-held-pierced": 0.07, "blip-in-shell": 0.055, "blip-hand-in-shell": 0.10, "hammer-in-shell": 0.02, "hammer-jump": 0.12, "hammer-start": 0.01, "hammer-spin": 13, "hidden-forearm": 0.5, "long-hidden": 0.13,
  // A finger is about 0.16 thick. A hand that lies on a stone or holds one presses in up to half of that, and when he is
  // interrupted halfway a little more. When he is stopped or starts back no hand may go through anything on its way.
  "hand-in-stone": 0.145, "stopped-hand-in-stone": 0.11, "stumble-hand-in-stone": 0.115,
  "hand-inside": 0.165, "stopped-hand-inside": 0.14, "stumble-hand-inside": 0.135,
  "hand-in-held-stone": 0.175, "stopped-hand-in-held-stone": 0.17, "stumble-hand-in-held-stone": 0.17,
  "hand-in-hammer": 0.17, "stopped-hand-in-hammer": 0.125, "stumble-hand-in-hammer": 0.14,
  "left-in-hammer": 0.14, "stopped-left-in-hammer": 0.13, "stumble-left-in-hammer": 0.075,
  "arm-in-arm": 0.17, "stopped-arm-in-arm": 0.16, "stumble-arm-in-arm": 0.135, "start-jerk": 0.029,
  "uncrossing": 0.10, "cut-in-shell": 0.03, "cut-speed": 8, "flicker-tilt": 32,
  // Out of the short moods the arms come down past the shell, no deeper than a limb ever is there.
  "lowered-in-shell": 0.215, "released-in-shell": 0.215, "released-elbow": 0.33, "hand-above": 1,
  // One of 150 points is less than a pixel.
  "visible-swap": 0.01,
]
for (name, limit) in limits.sorted(by: { $0.key < $1.key }) {
  guard let (value, place) = worst[name] else {
    expect("\(name) was not measured", false)
    continue
  }
  if isVerbose { print(name, value, "of", limit, "-", place) }
  expect("\(name) is \(value) instead of \(limit) at most: \(place)", value <= limit)
}
exit(failed ? 1 : 0)
SWIFT
swiftc -O -whole-module-optimization "${sources[@]}" "$work/watch/main.swift" -o "$work/watch/check"
"$work/watch/check" "$asset" >"$work/err" 2>&1 || fail "he does not work, nod, cheer or present right"
pass "he reads, searches, carves and waits, nods, lifts every stone and puts it on his shell, and is never stuck"

# --- Still pictures -------------------------------------------------------------------------------------------

"$app" still --assets "$asset" --shader "$shader" --out "$work/still.png" --width 512 --height 512 \
  --samples 16 --script "waiting:2;working edit:0.45" >/dev/null 2>"$work/err" || fail "still does not work"
[[ "$(sips -g pixelWidth -g pixelHeight "$work/still.png" | awk '/pixel/ { print $2 }' | xargs)" == "1024 512" ]] ||
  fail "the still has the wrong size"
pass "still"

# Draws the work stone in one of its stages, or whatever the options after $1 say.
still_of() {
  "$app" still --assets "$asset" --shader "$shader" --out "$work/$1.png" --width 128 --height 113 --samples 8 \
    "${@:2}"
}
still_of plain >/dev/null
for stage in 0 1 2 3 4 5; do
  still_of "stone$stage" --stone "$stage" >/dev/null 2>"$work/err" || fail "--stone $stage does not work"
  still_of "held$stage" --held "$stage" >/dev/null 2>"$work/err" || fail "--held $stage does not work"
done
cmp -s "$work/plain.png" "$work/stone0.png" || fail "--stone 0 is not the stone he starts with"
[[ "$(shasum "$work"/stone?.png "$work"/held?.png | cut -d' ' -f1 | sort -u | wc -l)" -eq 12 ]] ||
  fail "two stages look the same"
pass "still shows every stage of the work stone"
for value in 6 -1 2.5 star ""; do
  expect_refusal "--stone must be 0 to 5" still_of refused --stone "$value"
  expect_refusal "--held must be 0 to 5" still_of refused --held "$value"
done
expect_refusal "--stone and --held exclude each other" still_of refused --stone 1 --held 1
[[ ! -e "$work/refused.png" ]] || fail "a refused still leaves a picture"

# --- Bad input ------------------------------------------------------------------------------------------------

bad="$work/bad.bin"
total="$(size_of "$asset")"
# Writes standard input over the damaged copy, from byte $1 on.
overwrite() { dd of="$bad" bs=1 seek="$1" conv=notrunc 2>/dev/null; }
# Writes the numbers after $1 there, each as four bytes.
put() {
  local at="$1" value bytes=""
  shift
  for value in "$@"; do
    bytes+="$(printf '\\x%02x\\x%02x\\x%02x\\x%02x' $((value & 255)) $((value >> 8 & 255)) \
      $((value >> 16 & 255)) $((value >> 24 & 255)))"
  done
  printf '%b' "$bytes" | overwrite "$at"
}
number_at() { od -An -tu4 -j "$1" -N 4 "$bad" | tr -d ' '; }
# Gives a damaged file a valid checksum again, so the checks behind the checksum have to catch it.
reseal() {
  local digest
  digest="$({
    head -c 32 "$bad"
    tail -c +65 "$bad"
  } | shasum -a 256 | cut -d' ' -f1)"
  printf '%b' "$(fold -w 2 <<<"$digest" | sed 's/^/\\x/' | tr -d '\n')" | overwrite 32
}

head -c $((total / 2)) "$asset" >"$bad"
expect_refusal "cut short" run_with "$bad" "$frames"
head -c 20 "$asset" >"$bad"
expect_refusal "not a Rocky file" run_with "$bad" "$frames"
: >"$bad"
expect_refusal "not a Rocky file" run_with "$bad" "$frames"
cp "$asset" "$bad"
put $((total / 2)) 4278255360 4278255360
expect_refusal "checksum" run_with "$bad" "$frames"
cp "$asset" "$bad"
put 8 99
expect_refusal "version 99" run_with "$bad" "$frames"

# The 27 mesh records start at byte 64 and take 80 bytes each: vertex offset and length, index offset and
# length, and more. The materials follow, beginning with the offset and length of the first picture.
cp "$asset" "$bad"
put 64 4294967280
reseal
expect_refusal "outside itself" run_with "$bad" "$frames"
cp "$asset" "$bad"
put 68 48
reseal
expect_refusal "triangle without vertices" run_with "$bad" "$frames"
cp "$asset" "$bad"
for ((mesh = 0; mesh < 27; mesh++)); do put $((64 + mesh * 80)) 4096 1048576; done
reseal
expect_refusal "more mesh data" run_with "$bad" "$frames"
for type in jpeg png; do
  cp "$asset" "$bad"
  sips -s format "$type" -z 64 64 "$work/still.png" --out "$work/small.$type" >/dev/null
  overwrite "$(number_at 2224)" <"$work/small.$type"
  put 2228 "$(size_of "$work/small.$type")"
  reseal
  if [[ $type == jpeg ]]; then expected="wrong size"; else expected="not a readable JPEG"; fi
  expect_refusal "$expected" run_with "$bad" "$frames"
done
expect_refusal "cannot open the asset" run_with "$work/missing.bin" "$frames"
for size in 63 1025; do expect_refusal "--width must be" run_with "$asset" "$frames" --width "$size"; done

# Hides the GPU from the helper, which stands in for a Mac that cannot do this.
status=0
sandbox-exec -p '(version 1)(allow default)(deny iokit-open)' \
  "$app" run --assets "$asset" --shader "$shader" --out "$frames" </dev/null >"$work/out" 2>"$work/err" || status=$?
[[ $status -eq 3 ]] || fail "exit status $status without ray tracing, not 3"
pass "exit status 3 without ray tracing"

mkdir "$work/real"
ln -s "$work/real" "$work/link"
expect_refusal "is a link" run_with "$asset" "$work/link"
expect_refusal "is a link" run_with "$asset" "$work/link/"
expect_refusal "belongs to someone else" run_with "$asset" /usr/share
chmod 777 "$work/real"
expect_refusal "written by others" run_with "$asset" "$work/real"

echo "all checks passed"

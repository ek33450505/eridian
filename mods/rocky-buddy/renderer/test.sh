#!/bin/bash
# Builds the renderer and checks it: the rig's motion, the live mode, bad assets and bad folders.
# Needs a GPU with ray tracing. Takes almost a minute.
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

# How many solid pixels the newest frame has in its first $2 rows. A frame is $1 wide.
solid_pixels_on_top() {
  local width="$1" rows="$2" slot
  slot="$(grep '^frame' "$work/out" | tail -1 | cut -d' ' -f2)"
  head -c $((width * rows * 4)) "$frames/$slot.rgba" | od -An -v -tu1 |
    awk '{ for (i = 4; i <= NF; i += 4) if ($i > 200) n++ } END { print NR ? n + 0 : "nothing" }'
}
# Only raised hands reach the top seventh of the picture.
hands_are_up() { [[ "$(solid_pixels_on_top 128 14)" -gt 20 ]]; }
hands_are_down() { [[ "$(solid_pixels_on_top 128 14)" -eq 0 ]]; }
# Below that and above the shell there is room for one raised hand.
one_hand_is_up() { hands_are_down && [[ "$(solid_pixels_on_top 128 17)" -gt 5 ]]; }
no_hand_is_up() { [[ "$(solid_pixels_on_top 128 17)" -eq 0 ]]; }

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
    n = split("shell .10 2.7 work .010 5 work-held .22 18 chip .085 3 hammer .49 23 back-upper .085 12 back-lower .075 5 back-knuckle .072 2 " \
      "back-finger .075 6 front-upper .20 33 front-lower .36 20 front-knuckle .41 24 front-finger .48 26", t, " ")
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
# without a hand around it. No limb sinks deeper into the shell than an arm does close to its
# shoulder, and the rear knee stays out of sight. `sway-horn` is stricter than the picture: at its limit the knee
# only makes the shell's outline a pixel wider. When he waits, one hand goes up and nothing else moves.
# Good news reaches him at any moment of his work. His blows are uneven, and each one gives the work stone a tiny
# knock. The hand that turns that stone turns with it. On the finished one he only taps now and then. When he thinks
# he strokes his chin, and between two strokes the hand rests on it. In his worry he is never still for long, and never lively.
awk '
  BEGIN {
    n = split("limb-step .01 .105 limb-speed 2 4.7 limb-jolt .1 1.65 reaction .015 1 first-strike 1.2 1.6 " \
      "late-strike .1 1.25 loose-hammer 0 .001 limb-in-shell 0 .145 raised-in-shell 0 .115 " \
      "horn 0 .02 sway-horn 0 .125 hasty-horn 0 .10 picture-side .5 .95 hand-up 1 1.4 other-limbs 0 .02 " \
      "early-cheer 1.6 2.05 late-cheer 1.6 2.05 blow-pause 1.065 1.3 blow-spread .10 .30 " \
      "soft-jolt .004 .012 hard-jolt .008 .012 stone-rest 0 .0015 " \
      "stone-turn 20 45 hand-slip 0 .03 tap-pause 1.5 5 tap-jolt .002 .005 chin-stroke .07 .10 chin-drift 0 .004 worry-still 1 5 worry-move .02 .075", t, " ")
    for (i = 1; i <= n; i += 3) { low[t[i]] = t[i + 1]; high[t[i]] = t[i + 2] }
  }
  NF != 2 { next }
  $2 !~ /^[0-9]+\.[0-9]+$/ || !($1 in low) || $2 < low[$1] || $2 > high[$1] { print "not like stone: " $0; failed = 1 }
  { seen++ }
  END { exit failed || seen != 30 }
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

hands_are_down || fail "his hands are up before he is happy"
echo "mood happy" >&3
within 20 hands_are_up || fail "he does not raise his hands when he is happy"
echo "mood idle" >&3
within 20 hands_are_down || fail "his hands stay up"
within 20 no_hand_is_up || fail "a hand stays up"
echo "mood waiting" >&3
within 20 one_hand_is_up || fail "he does not raise one hand when he waits"
echo "mood idle" >&3
within 20 no_hand_is_up || fail "his hand stays up after waiting"
pass "moods move him"

# On a slow or busy Mac 30 frames a second may be too many, so 5 are compared to what it can do.
most="$(frame_rate 30)"
echo "fps 5" >&3
ask_stats
rate="$(frame_rate 11)"
[[ $rate -le 60 && ($rate -ge 35 || $rate -ge $((most / 2))) ]] ||
  fail "$rate frames in ten seconds at 5 fps, and $most at 30"
# He crouches and hops into the top of the picture within 4 frames. If he moved 0.1 s a frame it took 8.
printf 'fps 2\nmood happy\n' >&3
ask_stats
before="$(count_frames)"
within 20 hands_are_up || fail "he does not raise his hands at 2 fps"
count=$(($(count_frames) - before))
[[ $count -le 6 ]] || fail "he moves in slow motion at 2 fps: $count frames"
printf 'fps 30\nmood idle\n' >&3
pass "fps, in real time"

# A line that is too long, and commands that make no sense, change nothing.
{
  head -c 5000 /dev/zero | tr '\0' 'x'
  printf '\nsize 63 100\nsize 100 1025\nsize 100\nfps 0\nfps 61\nfps 99999999999999999999\nmood\nmood angry\n'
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
let place = Rig().parts().first { $0.mesh == MeshSlot.workStone }!.position + StarPose.center
expect("\(StarPose.grips.count) grips", StarPose.grips.count == MeshSlot.lastStage)
let isVerbose = CommandLine.arguments.count > 3

// Pinned: the stone he starts with was there before the stages, and they are cut out of it.
var hash = SHA256()
hash.update(data: asset.meshes[MeshSlot.workStone].vertices)
hash.update(data: asset.meshes[MeshSlot.workStone].indices)
let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
expect("stage 0 is another stone: \(digest)", digest == "1f646838b0200ca9b44b1305484d21a3d58e184b891d5403439e47c8eede78d1")

expect("stage 0 has fresh cuts", stages[0].freshness.allSatisfy { $0 == 0 })

/// The average colour of a stage alone in the light, seen from its front.
let tracer = try Tracer(
  asset: asset, shaderPath: CommandLine.arguments[2], width: 128, height: 113, samples: 64)
func color(of stage: Int) throws -> Vec3 {
  let toFront = float3x3(Camera.right, Camera.up, -Camera.forward) * StarPose.axes.transpose
  var parts = Rig().parts()
  for i in parts.indices { parts[i].position.y = -50 }
  parts[Rig.workStonePart] = Part(
    mesh: MeshSlot.workStone(stage: stage), limb: 9, rotation: toFront,
    position: Camera.eye + Camera.forward * 2.5 - toFront * StarPose.center)
  let picture = try tracer.render(parts, frame: 0)
  var (sum, count) = (Vec3.zero, Float(0))
  for at in stride(from: 0, to: picture.count, by: 4) where picture[at + 3] == 255 {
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

  // It rests on the ground with a flat side that reaches to the left and to the right of its middle.
  let lowest = stage.points.map(\.y).min()! + place.y
  expect("stage \(k) is \(lowest) above the ground", (-0.004...0).contains(lowest))
  let resting = stage.points.filter { $0.y + place.y < lowest + 0.0005 }
  let (left0, right0) = (resting.map(\.x).min()!, resting.map(\.x).max()!)
  expect("stage \(k) stands on one foot: \(left0) to \(right0)", left0 < -0.04 && right0 > 0.04)
  // The top is as high as before, or a little lower.
  let sinks = before.points.map(\.y).max()! - stage.points.map(\.y).max()!
  expect("stage \(k) is \(sinks) lower than the one before it", (-0.0005...0.012).contains(sinks))
  // A hand finds the stone where the grip says, and comes from below.
  let grip = StarPose.grips[k - 1]
  let way = grip.point - StarPose.center
  let gap = length(way) - stage.reach(toward: normalize(way))
  expect("the grip of stage \(k) is \(gap) off its surface", abs(gap) < 0.004)
  expect("the hand under stage \(k) does not point up", way.y < 0 && grip.direction.y > 0.9)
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

func allPoints(of stage: Int) -> [Vec3] {
  let mesh = asset.meshes[MeshSlot.workStone(stage: stage)]
  let bytes = Data(mesh.vertices)
  return stride(from: 0, to: bytes.count, by: Asset.vertexSize).map { at in
    let unit = Vec3(
      (0..<3).map { Float(Int(bytes[at + $0 * 2]) | Int(bytes[at + $0 * 2 + 1]) << 8) / 65_535 })
    return mesh.boxLow + unit * mesh.boxSize
  }
}

/// The outermost points of every stage: the furthest one in each of many directions.
let outlines: [[Vec3]] = (0...MeshSlot.lastStage).map { stage in
  let points = allPoints(of: stage)
  return (0..<150).map { i in
    let (y, angle) = (1 - (Float(i) + 0.5) / 75, Float(i) * 2.39996)
    let direction = Vec3(cos(angle) * (1 - y * y).squareRoot(), y, sin(angle) * (1 - y * y).squareRoot())
    return points.max { dot($0, direction) < dot($1, direction) }!
  }
}

/// How far a point is outside one of his stones, about; negative inside. The long stones have blunt ends.
func gap(_ part: Part, _ point: Vec3) -> Float {
  let half = stoneHalfSizes[part.mesh]
  let p = part.rotation.transpose * (point - part.position) / half
  let round = p.x * p.x + p.z * p.z
  return ((round * round + p.y * p.y * p.y * p.y).squareRoot().squareRoot() - 1) * min(half.x, half.z)
}

func degrees(_ a: float3x3, _ b: float3x3) -> Float {
  let turn = simd_quatf(a.transpose * b)
  return 2 * atan2(length(turn.imag), abs(turn.real)) * 180 / .pi
}

/// Follows the work stone through whatever he does, looking only at where the stones are.
struct Watch {
  static let stageBlows = [3, 8, 15, 25, 38]
  static let leftHand = 12..<19  // the knuckle and the fingers

  var rig: Rig
  var last: [Part]
  var time: Float = 0
  /// Hard blows since the stone was fresh.
  var blows = 0
  var (lifts, swaps, highest) = (0, 0, 0)
  /// When it last left the ground.
  var upSince: Float = -9
  /// Good news made him take it, not the wish for a fresh one; and any other mood came since.
  var (isLift, isCalled) = (false, false)
  /// How long it has been high up, and if he has shown it like that and nothing called him to work.
  var (highTime, wasShown): (Float, Bool) = (0, false)
  /// How the stone saw the hand at the last look at it, and at the first one with the stone held high.
  var (grip, highGrip): ([Vec3]?, [Vec3]?) = (nil, nil)
  /// Where the hand was at every blow, seen from the stone's place, by stage.
  var handAtBlows: [(stage: Int, time: Float, place: Vec3)] = []
  /// The stones right before and after every swap.
  var swapViews: [(before: [Part], after: [Part])] = []
  /// The worst of everything, with the time of it.
  var worst: [String: (value: Float, time: Float, mood: Mood)] = [:]

  init(seed: UInt32 = 7) {
    rig = Rig(seed: seed)
    last = rig.parts()
  }

  mutating func note(_ name: String, _ value: Float) {
    if value > worst[name]?.value ?? -1 { worst[name] = (value, time, rig.mood) }
  }

  mutating func show(_ mood: Mood, _ seconds: Float) {
    isCalled = isCalled || mood != rig.mood
    rig.setMood(mood)
    for _ in 0..<Int((seconds * Rig.stepsPerSecond).rounded()) { step() }
  }

  mutating func step() {
    rig.advance(steps: 1)
    time += 1 / Rig.stepsPerSecond
    let parts = rig.parts()
    defer { last = parts }
    let (stone, before) = (parts[Rig.workStonePart], last[Rig.workStonePart])
    let (offset, oldOffset) = (distance(stone.position, Rig.workPlace), distance(before.position, Rig.workPlace))
    let stage = stone.mesh == MeshSlot.workStone ? 0 : stone.mesh - MeshSlot.carvedStone + 1
    let oldStage = before.mesh == MeshSlot.workStone ? 0 : before.mesh - MeshSlot.carvedStone + 1
    let isUp = offset > 0.012
    // A blow knocks it a little to the left and up.
    let isBlow = !isUp && offset > oldOffset + 0.002
      && dot(normalize(stone.position - Rig.workPlace), Vec3(-0.8, 0.6, 0)) > 0.999
    highest = max(highest, stage)
    note("stones", Float(abs(parts.filter { $0.limb == 9 }.count - 2)))

    // The stage follows from the hard blows alone.
    if isBlow {
      // The soft one that he starts with does not count.
      if offset > 0.0066 { blows += 1 }
      handAtBlows.append((stage, time, parts[Self.leftHand.lowerBound].position - Rig.workPlace))
    }
    if stage == 0 && oldStage > 0 {
      (blows, wasShown, grip) = (0, false, nil)
      swaps += 1
      swapViews.append((last, parts))
    } else {
      note("jump", distance(stone.position, before.position))
      note(isUp || oldOffset > 0.012 ? "spin" : "snap", degrees(before.rotation, stone.rotation))
    }
    // It is heavy, and settles softly.
    if isUp && oldOffset <= 0.012 {
      (upSince, isLift, isCalled, highTime, highGrip) = (time, rig.mood == .happy, false, 0, nil)
    }
    if isLift {
      highTime += !isCalled && stone.position.y > 1.5 ? 1 / Rig.stepsPerSecond : 0
      // Work can call him until it stands still.
      if rig.mood == .working {
        highTime = 0
      } else if offset < 1e-5 {
        // It takes him almost half a second to get it from there to where he shows it.
        wasShown = wasShown || highTime > 1.446
        isLift = false
      }
    }
    if time - upSince > 0.3 && oldOffset > 0.001 && oldOffset < 0.045 && offset < oldOffset {
      note("landing", oldOffset - offset)
    }
    let wanted = (Self.stageBlows.lastIndex { $0 <= blows } ?? -1) + 1
    note("wrong-stage", Float(abs(stage - wanted)))

    if stone.position.y > 1.5 && before.position.y <= 1.5 {
      lifts += 1
      note("lifts", wasShown ? 2 : 1)
      expect("he lifts stage \(stage)", stage >= 2)
    }

    // From the first carved stage on its front looks at the camera, unless the hand is on it.
    let hand = parts[Self.leftHand]
    let nearest = hand.map { distance($0.position, stone.position) }.min()!
    if stage >= 2 && !isUp && nearest > 0.33 { note("front", degrees(stone.rotation, matrix_identity_float3x3)) }

    guard Int((time * Rig.stepsPerSecond).rounded()) % 4 == 0 else { return }
    let points = outlines[stage].map { stone.position + stone.rotation * $0 }
    note("sunk", -points.map(\.y).min()!)
    if isUp {
      let seen = hand.map { stone.rotation.transpose * ($0.position - stone.position) }
      // On the way up he changes his grip, but only while it moves fast. The hand never opens or goes through.
      let shift = zip(seen, grip ?? seen).map { distance($0, $1) }.max()!
      let speed = distance(stone.position, before.position) * Rig.stepsPerSecond
      note(speed < 1 ? "slip" : "regrip", shift)
      grip = seen
      let nearest = hand.dropFirst().map { finger in points.map { gap(finger, $0) }.min()! }.min()!
      note("loose", nearest)
      note(isLift ? "lift-pierced" : "pierced", -nearest)
      // High up the hand stays where it is on the stone, and hardly presses into it.
      if isLift && rig.mood == .happy && stone.position.y > 1.9 && speed < 0.5 {
        note(stage == MeshSlot.lastStage ? "star-pierced" : "block-pierced", -nearest)
        note("lift-slip", zip(seen, highGrip ?? seen).map { distance($0, $1) }.max()!)
        highGrip = highGrip ?? seen
      }
    } else {
      grip = nil
    }
    let shell = ShellSpace(position: parts[0].position, rotation: parts[0].rotation)
    note("in-shell", points.map { shell.depth(of: $0) }.max()!)
    // The hand itself may touch it.
    for part in parts[1..<Rig.hammerPart] where part.limb != 1 && distance(part.position, stone.position) < 1 {
      note("in-limb", -points.map { gap(part, $0) }.min()!)
    }
  }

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

/// The star's outline seen from its front: how far the edge is from the middle, every 5 degrees from its right.
/// The arms are at 18, 90, 162, 234 and 306 degrees, so the feet and the notch between them are from 216 to 324.
let rim: [Float] = {
  let points = allPoints(of: MeshSlot.lastStage).map { StarPose.axes.transpose * ($0 - StarPose.center) }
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

/// The time to the first blow when work comes now.
func untilBlow(_ start: Watch) -> Float {
  var watch = start
  let (begin, blows) = (watch.time, watch.handAtBlows.count)
  watch.rig.setMood(.working)
  while watch.time < begin + 6 && watch.handAtBlows.count == blows { watch.step() }
  return watch.time - begin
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

let moods: [Mood] = [.idle, .thinking, .working, .worry, .happy, .waiting]
var star = Watch()
star.show(.idle, 3)
var block = star
block.show(.working, 24)
star.show(.working, 100)
expect("100 s of work end with stage \(star.highest)", star.highest == MeshSlot.lastStage)
expect("24 s of work end with stage \(block.highest)", (2..<MeshSlot.lastStage).contains(block.highest))
collect(star, "carving")
/// Where the hand is at a blow, at every stage of quiet work.
let usualHand = star.handAtBlows

// High up it has to read as a star at once. The parts of its outline that count most are the feet and the notch
// between them: fingers there look like more arms, or like fewer.
var shown = star
shown.show(.happy, 2)
var show: [String: Float] = ["outline": 1, "feet": 1, "uncovered": 1, "small": 99, "aside": 0]
for _ in 0..<13 {
  shown.show(.happy, 0.1)
  let view = Show(shown.last)
  show["outline"] = min(show["outline"]!, view.outline)
  show["feet"] = min(show["feet"]!, view.feet)
  show["uncovered"] = min(show["uncovered"]!, view.uncovered)
  show["small"] = min(show["small"]!, min(view.width, view.height))
  show["aside"] = max(show["aside"]!, view.turn)
}
if isVerbose { print(show) }
expect("\(show["outline"]!) of the lifted star's outline is clear", show["outline"]! > 0.8)
expect("\(show["feet"]!) of its feet's outline is clear", show["feet"]! > 0.4)
expect("a hand hides all but \(show["uncovered"]!) of its outline", show["uncovered"]! > 0.9)
expect("the lifted star is only \(show["small"]!) pixels", show["small"]! > 36)
expect("its front is turned \(show["aside"]!) degrees away", show["aside"]! < 27)

// The lift and the swap, cut short by every mood.
for (name, start) in [("star", star), ("block", block)] {
  // It is heavy: at first he lifts it slowly.
  var rising = start
  while rising.time < start.time + 3 && rising.upSince < start.time { rising.show(.happy, 1 / Rig.stepsPerSecond) }
  let low = rising.last[Rig.workStonePart].position
  rising.show(.happy, 0.2)
  let way = distance(rising.last[Rig.workStonePart].position, low)
  if way > worst["takeoff"]?.value ?? 0 { worst["takeoff"] = (way, name) }

  var rested = start
  rested.show(.happy, 6)
  expect("he lifts the \(name) \(rested.lifts) times", rested.lifts == 1)
  rested.show(.idle, 2)
  for mood in moods {
    for cut in stride(from: Float(0.1), to: 5.8, by: 0.23) {
      var watch = start
      watch.show(.happy, cut)
      watch.show(mood, 4)
      watch.show(.idle, 1.5)
      collect(watch, "\(name), lift cut after \(cut) s")
    }
    for cut in stride(from: Float(0.1), to: 3, by: 0.17) {
      var watch = rested
      watch.show(.working, cut)
      watch.show(mood, 4)
      watch.show(.idle, 1.5)
      collect(watch, "\(name), swap cut after \(cut) s")
    }
  }
  rested.show(.working, 4)
  expect("\(rested.swaps) fresh stones for the \(name)", rested.swaps == 1)
  collect(rested, name)
}

// A turn cut short at any moment: the stone does not jump back, and the hand is where it belongs at the next blow.
// The first looks come within 13 s, the last ones are at the star.
var displaced: (value: Float, where: String) = (0, "")
var early = Watch()
for (name, start, offsets) in [
  ("rough stone", early, stride(from: Float(4), to: 8, by: 0.11)),
  ("block", block, stride(from: Float(0), to: 6, by: 0.11)),
  ("star", star, stride(from: Float(0), to: 7, by: 0.11)),
] {
  for offset in offsets {
    for mood in [Mood.idle, .worry, .thinking] {
      var watch = start
      watch.show(.working, offset)
      watch.show(mood, 0.25)
      let blows = watch.handAtBlows.count
      watch.show(.working, 3)
      collect(watch, "\(name), turn cut after \(offset) s")
      guard watch.handAtBlows.count > blows else { continue }
      let blow = watch.handAtBlows[blows]
      // The stone's stage can be new, so any of the usual places is right.
      let error = usualHand.map { distance($0.place, blow.place) }.min()!
      if error > displaced.value { displaced = (error, "\(name), \(mood) after \(offset) s") }
    }
  }
}
worst["displaced"] = displaced

// Hands that were still on the way back from a look, and a stone that was still turning, when the block came out.
var homeward = Watch()
for (mood, seconds) in [
  (Mood.idle, Float(3)), (.working, 5.3), (.waiting, 0.7), (.working, 8.9), (.thinking, 3.3), (.working, 6.3),
] { homeward.show(mood, seconds) }
collect(homeward, "looks cut short")

// Work that calls him down leaves him the same stone, whatever he was doing with it. Any other mood does too, but
// not after he has held it high for a while.
for (name, start) in [("star", star), ("block", block)] {
  for cut in stride(from: Float(0.2), to: 6, by: 0.1) {
    var (watch, rough) = (start, Watch())
    watch.show(.happy, cut)
    rough.show(.idle, 3)
    rough.show(.happy, cut)
    let delay = untilBlow(watch) - untilBlow(rough)
    if delay > worst["work-delay"]?.value ?? 0 { worst["work-delay"] = (delay, "\(name), happy for \(cut) s") }
    let height = distance(watch.last[Rig.workStonePart].position, Rig.workPlace)
    // For a moment it is down, and the hand is not off it yet.
    if height > 0 && height < 0.012 { continue }
    let isDown = height == 0
    var next = watch
    next.show(.working, 5)
    let isFresh = next.swaps > watch.swaps
    expect("\(name), work after \(cut) s of good news: \(next.swaps) fresh stones", isFresh == (isDown && watch.lifts > 0))
    if !isFresh {
      next.show(.happy, 2)
      expect("\(name), work after \(cut) s of good news: \(next.lifts) lifts", next.lifts == watch.lifts + 1)
    }
    for mood in [Mood.idle, .worry, .thinking, .waiting] {
      var other = watch
      other.show(mood, 3)
      other.show(.working, 4)
      let isShown = watch.highTime > 1.6 || isDown && watch.lifts > 0
      if isShown || watch.highTime < 0.9 {
        expect("\(name), \(mood) after \(cut) s of good news: \(other.swaps) fresh stones", (other.swaps > 0) == isShown)
      }
    }
  }
}

// The news is good again before he has moved: he still sets the stone down.
for (name, start) in [("star", star), ("block", block)] {
  for cut in stride(from: Float(0.2), to: 4.05, by: 0.1) {
    var watch = start
    for (mood, seconds) in [(Mood.happy, cut), (.waiting, 0), (.happy, 6)] { watch.show(mood, seconds) }
    let height = distance(watch.last[Rig.workStonePart].position, Rig.workPlace)
    expect("\(name), good news again after \(cut) s: the stone is \(height) from its place", height < 0.001)
    collect(watch, "\(name), good news again after \(cut) s")
  }
}

// Every stage has another outline to hide.
for work in [Float(20), 40, 60] {
  for mood in [Mood.idle, .thinking, .waiting, .worry] {
    var watch = Watch()
    for (mood, seconds) in [(Mood.idle, Float(3)), (.working, work), (.happy, 6), (mood, 2.5), (.working, 4)] {
      watch.show(mood, seconds)
    }
    expect("\(watch.swaps) fresh stones after \(work) s of work and \(mood)", watch.swaps == 1)
    collect(watch, "swap after \(work) s of work and \(mood)")
  }
}

// Moods at random.
var state: UInt64 = 1
func random() -> Float {
  state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
  return Float(state >> 40) / 16_777_216
}
for round in 1...8 {
  var watch = Watch(seed: round == 1 ? 7 : UInt32(round))
  while watch.time < 300 {
    let isWork = random() < 0.4
    let mood = isWork ? Mood.working : moods[Int(random() * 5.999)]
    watch.show(mood, isWork && random() < 0.5 ? 6 + 25 * random() : 0.15 + 4 * random())
  }
  collect(watch, "random \(round)")
}

// The number of frames a second makes no difference.
var (slow, fast) = (star.rig, star.rig)
for mood in [Mood.happy, .idle, .working] {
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

// Nobody sees him take another stone.
let views = swapViews.map { max(Watch.visiblePart($0.before), Watch.visiblePart($0.after)) }
let clearest = views.indices.max { views[$0] < views[$1] }
worst["visible-swap"] = clearest.map { (views[$0], "\(swapViews[$0].name), \(views.count) swaps") } ?? (1, "")
expect("only \(views.count) swaps", views.count > 20)

// Good news reaches him as fast with the stone as without it, and a fresh stone costs little time.
func untilArmsUp(_ start: Watch) -> Float {
  var watch = start
  let begin = watch.time
  watch.rig.setMood(.happy)
  while watch.time < begin + 5 {
    watch.step()
    // The hand with the stone stays a little lower.
    if watch.last[3].position.y > 2 && watch.last[12].position.y > 1.75 { break }
  }
  return watch.time - begin
}
var busy = star
for _ in 0..<60 {
  busy.show(.working, 0.13)
  let time = untilArmsUp(busy)
  if time > worst["lift-from-work"]?.value ?? 0 { worst["lift-from-work"] = (time, "\(busy.time) s") }
}
shown = star
shown.show(.happy, 6)
for mood in [Mood.idle, .thinking, .waiting, .worry] {
  var (withStar, without, after) = (star, Watch(), shown)
  withStar.show(mood, 4)
  without.show(mood, 4)
  after.show(mood, 4)
  let (lift, delay) = (untilArmsUp(withStar), untilBlow(after) - untilBlow(without))
  if lift > worst["lift-from-rest"]?.value ?? 0 { worst["lift-from-rest"] = (lift, "\(mood)") }
  if delay > worst["swap-delay"]?.value ?? 0 { worst["swap-delay"] = (delay, "\(mood)") }
}

/// The largest honest value of everything, plus a little. Lengths are in units, turns in degrees per step.
let limits: [String: Float] = [
  "takeoff": 0.33, "landing": 0.010, "stones": 0, "wrong-stage": 0, "lifts": 1, "jump": 0.07,
  "spin": 4.5, "snap": 2, "front": 0.5,
  // The rough stone lies a little in the ground.
  "sunk": 0.022, "slip": 0.03, "regrip": 0.1, "pierced": 0.07, "loose": 0.01,
  "lift-slip": 0.007, "lift-pierced": 0.042, "star-pierced": 0.004, "block-pierced": 0.015,
  "in-shell": 0.03, "in-limb": 0.04, "displaced": 0.02,
  // One of 150 points is less than a pixel.
  "visible-swap": 0.01, "lift-from-work": 2, "lift-from-rest": 2.2, "swap-delay": 1.65, "work-delay": 1.65,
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
"$work/watch/check" "$asset" >"$work/err" 2>&1 || fail "he does not handle the work stone right"
pass "he carves the stone, shows the star, and takes a fresh one that nobody sees coming"

# --- Still pictures -------------------------------------------------------------------------------------------

"$app" still --assets "$asset" --shader "$shader" --out "$work/still.png" --width 512 --height 512 \
  --samples 16 --script "waiting:2;working:0.45" >/dev/null 2>"$work/err" || fail "still does not work"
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

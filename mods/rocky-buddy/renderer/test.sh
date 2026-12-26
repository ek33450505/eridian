#!/bin/bash
# Builds the renderer and checks it: the rig's motion, the live mode, bad assets and bad folders.
# Needs a GPU with ray tracing. Takes about half a minute.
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
    n = split("shell .10 2 work .009 3 hammer .49 23 back-upper .085 12 back-lower .075 5 back-knuckle .072 2 " \
      "back-finger .075 6 front-upper .20 33 front-lower .36 20 front-knuckle .41 24 front-finger .48 26", t, " ")
    for (i = 1; i <= n; i += 3) { move[t[i]] = t[i + 1]; turn[t[i]] = t[i + 2] }
  }
  NF != 3 { next }
  !($1 in move) || !($2 <= move[$1]) || !($3 <= turn[$1]) { print "a stone jumps: " $0; failed = 1 }
  { seen++ }
  END { exit failed || seen != 11 }
' "$work/smooth.txt" >"$work/err" || fail "the rig does not move smoothly"
pass "no stone jumps"

# He is heavy, but he reacts at once, also when moods interrupt each other at any moment: the lowest and the
# highest value of each measurement. `rig --smooth` tells what they mean. The hammer stone may not move at all
# without a hand around it. No limb sinks deeper into the shell than an arm does close to its
# shoulder, and the rear knee stays out of sight. `sway-horn` is stricter than the picture: at its limit the knee
# only makes the shell's outline a pixel wider. When he waits, one hand goes up and nothing else moves.
# Good news reaches him at any moment of his work. His blows are uneven, and each one gives the work stone a tiny
# knock. The hand that turns that stone turns with it. In his worry he is never still for long, and never lively.
awk '
  BEGIN {
    n = split("limb-step .01 .105 limb-speed 2 4.7 limb-jolt .1 1.65 reaction .015 1 first-strike 1.2 1.6 " \
      "late-strike .1 1.25 loose-hammer 0 .001 limb-in-shell 0 .145 raised-in-shell 0 .115 " \
      "horn 0 .02 sway-horn 0 .125 hasty-horn 0 .10 picture-side .5 .95 hand-up 1 1.4 other-limbs 0 .02 " \
      "early-cheer 1.6 2.05 late-cheer 1.6 2.05 blow-pause 1.05 1.3 blow-spread .10 .30 " \
      "soft-jolt .004 .012 hard-jolt .008 .012 stone-rest 0 .0015 " \
      "stone-turn 20 45 hand-slip 0 .03 worry-still 1 5 worry-move .02 .075", t, " ")
    for (i = 1; i <= n; i += 3) { low[t[i]] = t[i + 1]; high[t[i]] = t[i + 2] }
  }
  NF != 2 { next }
  $2 !~ /^[0-9]+\.[0-9]+$/ || !($1 in low) || $2 < low[$1] || $2 > high[$1] { print "not like stone: " $0; failed = 1 }
  { seen++ }
  END { exit failed || seen != 26 }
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

# --- Still pictures -------------------------------------------------------------------------------------------

"$app" still --assets "$asset" --shader "$shader" --out "$work/still.png" --width 512 --height 512 \
  --samples 16 --script "waiting:2;working:0.45" >/dev/null 2>"$work/err" || fail "still does not work"
[[ "$(sips -g pixelWidth -g pixelHeight "$work/still.png" | awk '/pixel/ { print $2 }' | xargs)" == "1024 512" ]] ||
  fail "the still has the wrong size"
pass "still"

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

# The 22 mesh records start at byte 64 and take 80 bytes each: vertex offset and length, index offset and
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
for ((mesh = 0; mesh < 22; mesh++)); do put $((64 + mesh * 80)) 4096 1048576; done
reseal
expect_refusal "more mesh data" run_with "$bad" "$frames"
for type in jpeg png; do
  cp "$asset" "$bad"
  sips -s format "$type" -z 64 64 "$work/still.png" --out "$work/small.$type" >/dev/null
  overwrite "$(number_at 1824)" <"$work/small.$type"
  put 1828 "$(size_of "$work/small.$type")"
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

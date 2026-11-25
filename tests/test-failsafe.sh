#!/usr/bin/env bash
# test-failsafe.sh — the SAFETY behaviour, which test-parity.sh cannot reach:
# what the loop does when it cannot read a temperature, can only read part of
# one, or cannot write the fan duty.
#
# WHY THIS RUNS THE LOOP AS A REAL PROCESS: the fail-safe counts CONSECUTIVE
# failures inside one running daemon. Running one tick per process (the way
# test-parity.sh drives it) would always be at "1 failure" and never reach
# the limit. So this test starts the loop for real, with a short interval,
# and flips the simulated sensor underneath it.
#
# Runs on any machine: the sensor and the fan are an inline backend defined in
# a generated config, so no hardware is touched and nothing in the repo is
# modified.
set -u
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
NEW="$ROOT/bin/gpu-fan-bridge"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"; [ -n "${PID:-}" ] && kill "$PID" 2>/dev/null' EXIT
pass=0; fail=0
FAIL_LIMIT_=3   # must match FB_FAIL_LIMIT in the generated config below

ok()  { pass=$((pass+1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail+1)); printf 'FAIL  %s\n      expected: %s\n      got:      %s\n' "$1" "$2" "$3"; }

# --- inline backend steered by files ----------------------------------------
#   $TMP/read  : "ok:<T>" | "partial:<T>" | "fail"     (what the sensor returns)
#   $TMP/write : "ok" | "fail"                          (whether a write succeeds)
#   $TMP/log   : one line per duty the loop actually wrote
cat > "$TMP/conf" <<EOF
FB_BACKEND="test"
FB_STATE="$TMP/state"
FB_INTERVAL=0.05
FB_FAIL_LIMIT="\${FB_FAIL_LIMIT:-3}"
backend_read_temp() {
  echo x >> "$TMP/reads"
  x=\$(cat "$TMP/read" 2>/dev/null); case "\$x" in
    ok:*)      echo "\${x#ok:}"; return 0;;
    partial:*) echo "\${x#partial:}"; return 2;;
    *)         return 1;;
  esac
}
backend_set_duty() {
  # Log the ATTEMPT, and fail before recording it as written when told to.
  echo "\$1" >> "$TMP/attempts"
  [ "\$(cat "$TMP/write" 2>/dev/null)" = fail ] && return 1
  echo "\$1" >> "$TMP/log"
  return 0
}
EOF
bash -n "$TMP/conf" || { echo "generated config does not parse"; exit 2; }

set_read()  { echo "$1" > "$TMP/read"; }
set_write() { echo "$1" > "$TMP/write"; }
# Counting helpers. They are called before the files exist on purpose, so
# each one must answer 0 / "" for a missing file instead of printing an error
# (a stream of shell errors here would hide a real failure).
duties()     { [ -f "$TMP/log"      ] && tr '\n' ' ' < "$TMP/log"      | sed 's/ $//'; }
attempts()   { [ -f "$TMP/attempts" ] && tr '\n' ' ' < "$TMP/attempts" | sed 's/ $//'; }
n_attempts() { [ -f "$TMP/attempts" ] && wc -l < "$TMP/attempts" | tr -d ' ' || echo 0; }
n_writes()   { [ -f "$TMP/log"      ] && wc -l < "$TMP/log"      | tr -d ' ' || echo 0; }
start_fresh() { rm -f "$TMP/log" "$TMP/attempts" "$TMP/reads" "$TMP/state"; set_write ok; : > "$TMP/out"; }

# --- driving the daemon ------------------------------------------------------
start()         { FB_DRY=0 FB_ONCE=0 FB_CONF="$TMP/conf" "$NEW" > "$TMP/out" 2>&1 & PID=$!; }
start_with()    {   # $1 = "FB_X=v" to pass in addition
  FB_DRY=0 FB_ONCE=0 FB_CONF="$TMP/conf" env "$1" "$NEW" > "$TMP/out" 2>&1 & PID=$!
}
stop_daemon()   { kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null; PID=; }
# Two things can be waited for:
#   attempts = the daemon tried to write (a failed write is an attempt too)
#   writes   = the daemon wrote successfully
# A case must wait for the one it asserts on. Waiting for an attempt and then
# asserting on a write is a race: the daemon may not have recorded it yet.
wait_attempts() {   # until $1 attempts in total; the daemon keeps running
  local n=$1 i
  for ((i=0;i<600;i++)); do [ "$(n_attempts)" -ge "$n" ] && return 0; sleep 0.01; done
  return 1
}
wait_writes() {     # until $1 successful writes in total; the daemon keeps running
  local n=$1 i
  for ((i=0;i<600;i++)); do [ "$(n_writes)" -ge "$n" ] && return 0; sleep 0.01; done
  return 1
}
run_until_attempts() { wait_attempts "$1"; stop_daemon; }   # for "it kept trying" cases
run_until_writes()   { wait_writes   "$1"; stop_daemon; }   # for "it wrote X" cases

# A case that cannot even start must fail loudly. Without this a missing
# helper makes every "nothing was written" assertion pass for free.
daemon_ran() { [ -s "$TMP/out" ] || grep -q . "$TMP/attempts" 2>/dev/null; }

# HOW TO READ THESE CASES: the loop only attempts a write when the duty
# CHANGES, or on its first tick, or on the periodic re-assert. A failed read
# therefore produces NO write attempt at all until the fail-safe trips. So
# "ticks" are counted where they are observable, and a case that must stay
# silent is checked by giving it far more time than the limit needs and then
# asserting that nothing was attempted.

# 1. Normal operation reaches the fan: one write, at the curve's lowest duty.
start_fresh; set_read ok:40; start; run_until_writes 1
[ "$(duties)" = "35" ] && ok "normal: idle temp writes the curve's lowest duty" \
  || bad "normal: idle temp writes the curve's lowest duty" "35" "$(duties)"

# 2. Below the limit: failed reads must not touch the fans until FAIL_LIMIT is
#    reached. Checked WITHOUT racing the clock: with a huge limit the
#    fail-safe can never trip, so over many ticks the loop must stay silent.
start_fresh; set_read fail; start_with FB_FAIL_LIMIT=999; sleep 0.4; stop_daemon
n_reads=$(grep -c . "$TMP/reads" 2>/dev/null || true); n_reads=${n_reads:-0}
if ! [ "$n_reads" -ge 6 ]; then
  bad "below the limit: test invalid" ">= 6 sensor reads in the window" "${n_reads} reads"
elif [ -n "$(attempts)" ]; then
  bad "below the limit: a failed read must not write" "<no attempt>" "attempted '$(attempts)' after $n_reads failed reads"
else
  ok "below the limit: $n_reads failed reads, no write attempt (limit 999)"
fi

# 3. At the limit: the fail-safe duty.
start_fresh; set_read fail; start; run_until_writes 1
[ "$(duties)" = "100" ] && ok "at the limit (3 failed reads): fail-safe duty 100" \
  || bad "at the limit: fail-safe duty 100" "100" "$(duties)"

# 4. While blind the fail-safe is RE-ASSERTED every tick (a controller reset
#    must not leave the fans at firmware default).
start_fresh; set_read fail; start; run_until_attempts 4
[ "$(n_attempts)" -ge 4 ] && ok "blind: fail-safe re-asserted every tick ($(n_attempts) attempts)" \
  || bad "blind: fail-safe re-asserted every tick" ">= 4 attempts" "$(n_attempts)"

# 5. Recovery: after the sensor returns the duty comes back off 100.
start_fresh; set_read fail; start
wait_attempts 2            # daemon keeps running; fail-safe is active
set_read ok:40             # sensor comes back underneath it
# The blind phase re-asserts every tick, so wait for the duty to LEAVE 100
# rather than for a count of attempts (that count races the blind ticks).
last=""
for ((i=0;i<400;i++)); do
  last=$(tail -1 "$TMP/log" 2>/dev/null)
  [ "$last" = "35" ] && break
  sleep 0.01
done
stop_daemon
[ "$last" = "35" ] && ok "recovery: a good read re-locks to the curve (100 -> 35)" \
  || bad "recovery: re-locks to the curve" "last write 35" "last write '$last' (all: $(duties))"

# 6. PARTIAL blindness is escalated, not ignored: a card with one dark die is
#    steered on for the first ticks, then treated as a failure once it
#    persists (the dark die may be the hot one). Matches the original daemon.
start_fresh; set_read partial:40; start; run_until_writes 2
[ "$(duties)" = "35 100" ] && ok "partial blindness: steer first, escalate when it persists (35 then 100)" \
  || bad "partial blindness: steer then escalate" "35 100" "$(duties)"

# 7. A partial read that is also HOT still rises with the temperature.
start_fresh; set_read partial:80; start; run_until_writes 1
[ "$(duties)" = "85" ] && ok "partial + hot: still rises with the temperature (85)" \
  || bad "partial + hot: still rises" "85" "$(duties)"

# 8. A write that fails is retried, and the loop keeps running.
start_fresh; set_read ok:40; set_write fail; start; sleep 0.2   # daemon keeps running
[ -z "$(duties)" ] && [ "$(n_attempts)" -ge 2 ] && grep -q "write FAILED" "$TMP/out" \
  && ok "write fails: nothing recorded as written, warned, kept retrying ($(n_attempts) attempts)" \
  || bad "write fails" "no successful write, a warning, retries" "wrote '$(duties)', $(n_attempts) attempts, out: $(head -c 200 "$TMP/out")"
set_write ok
# Wait for a SUCCESSFUL write to be recorded (attempts alone are not enough:
# before the fix every attempt failed).
for ((i=0;i<400;i++)); do [ -s "$TMP/log" ] && break; sleep 0.01; done
stop_daemon
[ "$(duties)" = "35" ] && ok "write recovers: the duty is recorded once a write succeeds ($(n_attempts) attempts)" \
  || bad "write recovers" "recorded duty 35" "'$(duties)' after $(n_attempts) attempts"

# 9. Neither readable nor writable: the loop must SAY the fans are uncontrolled.
start_fresh; set_read fail; set_write fail; start; run_until_attempts 4
grep -q "fans are NOT under control" "$TMP/out" && ok "blind AND mute: says the fans are NOT under control" \
  || bad "blind AND mute" "'fans are NOT under control' in the log" "$(head -c 300 "$TMP/out")"

# 10. An invalid curve refuses to run rather than writing a wrong duty.
start_fresh; set_read ok:40
out=$(FB_CURVE="65:55 55:35" FB_ONCE=1 FB_CONF="$TMP/conf" "$NEW" 2>&1); rc=$?
if [ "$rc" = 2 ] && [ -z "$(attempts)" ] && grep -q "ascend" <<<"$out"; then
  ok "invalid curve (edges not ascending): refuses to run, writes nothing"
else
  bad "invalid curve refuses to run" "rc=2, no attempt, 'ascend' in output" "rc=$rc, attempted '$(attempts)', out: $out"
fi

echo "----"
echo "failsafe: $pass passed, $fail failed"
[ "$fail" = 0 ]

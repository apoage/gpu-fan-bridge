#!/usr/bin/env bash
# test-parity.sh — prove the new control loop makes the SAME duty decisions as
# the daemon it replaces, tick for tick, on identical sensor input.
#
# It drives the OLD loop (the original npu-fan-control.sh) and the NEW loop
# (this repo, atlas backend) through scripted temperature sequences using
# each one's FB_TEST_TEMP / FC_TEST_TEMP hook, in dry mode, one evaluation per
# call, and diffs the duty each one chose at every tick.
#
# Usage: tests/test-parity.sh /path/to/npu-fan-control.sh
# Exit 0 only if every tick matches on every sequence.
#
# The original daemon is not distributed with this repo. If you do not have a
# copy, skip this test: test-failsafe.sh is self-contained.
set -u
OLD=${1:?usage: test-parity.sh /path/to/npu-fan-control.sh}
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
NEW="$ROOT/bin/gpu-fan-bridge"
CONF="$ROOT/examples/atlas-300i-duo.conf"
[ -r "$OLD" ] || { echo "old daemon not found: $OLD" >&2; exit 2; }

pass=0; fail=0
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# One tick of the OLD daemon. State is passed in and out through a file.
old_tick() {  # $1=temp  $2=statefile -> echoes the duty written (or "none")
  local out
  out=$(FC_TEST_TEMP="$1" FC_DRY=1 FC_ONCE=1 FC_STATE="$2" FC_INTERVAL=0 \
        bash "$OLD" 2>&1)
  local d
  d=$(sed -n 's/.*\[DRY\] ipmitool raw 0x0e 0x65 0 \([0-9]*\)$/\1/p' <<<"$out" | tail -1)
  [ -n "$d" ] && { echo "$d"; return; }
  echo none
}

# One tick of the NEW loop.
new_tick() {
  local out
  out=$(FB_TEST_TEMP="$1" FB_DRY=1 FB_ONCE=1 FB_STATE="$2" FB_INTERVAL=0 \
        FB_CONF="$CONF" "$NEW" 2>&1)
  local d
  d=$(sed -n 's/.*\[DRY\] .*raw 0x0e 0x65 0 \([0-9]*\)$/\1/p' <<<"$out" | tail -1)
  [ -n "$d" ] && { echo "$d"; return; }
  echo none
}

# Run one named temperature sequence through both and diff.
run_seq() {  # $1=name  $2=space-separated temperatures
  local name=$1; shift
  local os="$TMP/old.state" ns="$TMP/new.state" mism=0 detail=""
  rm -f "$os" "$ns"
  local tick=0 t od nd
  for t in "$@"; do
    tick=$((tick+1))
    od=$(old_tick "$t" "$os"); nd=$(new_tick "$t" "$ns")
    if [ "$od" != "$nd" ]; then
      mism=$((mism+1)); detail+="  tick $tick: T=${t}C old=$od new=$nd\n"
    fi
  done
  if [ "$mism" = 0 ]; then
    pass=$((pass+1)); printf 'PASS  %-34s %d ticks, identical\n' "$name" "$tick"
  else
    fail=$((fail+1)); printf 'FAIL  %-34s %d/%d ticks differ\n' "$name" "$mism" "$tick"
    printf "$detail"
  fi
}

# --- sequences: every behaviour the old daemon was trusted for --------------
run_seq "cold start at idle"            40 40 40 40
run_seq "cold start already hot"        72 72 72
run_seq "rise through every band"       40 50 56 60 66 68 71 80 90
run_seq "fall through every band"       80 70 66 64 61 58 51 40 30
run_seq "hysteresis: sit just under 55" 56 55 54 53 52 51
run_seq "hysteresis: sit just under 65" 66 65 64 63 62 61
run_seq "hysteresis: sit just under 70" 71 70 69 68 67 66
run_seq "flutter across the 55 edge"    54 56 54 56 54 56 53 52
run_seq "flutter across the 70 edge"    69 71 69 71 69 68 67
run_seq "edge values exactly"           55 56 65 66 70 71
run_seq "step up one band at a time"    40 57 40 67 40 73
run_seq "deep idle"                     30 25 20 10 0
run_seq "steady load"                   60 60 60 60 60 60 60 60 60 60 60 60 60 60 60
run_seq "reassert window (13 ticks)"    40 40 40 40 40 40 40 40 40 40 40 40 40 40
run_seq "load then idle, long"          75 74 73 72 71 70 69 68 67 66 65 64 63 62 61 60 59 58 57 56 55 54 53 52 51 50

echo "----"
echo "parity: $pass sequences identical, $fail differing"
[ "$fail" = 0 ]

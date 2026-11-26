#!/usr/bin/env bash
# test-curve-and-cli.sh — tests curve validation, CLI flags, env precedence,
# symlink resolution through renamed links, FB_REASSERT=0, and FB_ON_EXIT.
set -u
ROOT=$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
BIN="$ROOT/bin/gpu-fan-bridge"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0

ok()  { pass=$((pass+1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail+1)); printf 'FAIL  %s\n      expected: %s\n      got:      %s\n' "$1" "$2" "$3"; }

# Base inline config for CLI tests
cat > "$TMP/inline.conf" <<EOF
FB_BACKEND="inline"
FB_CURVE="55:35 65:55 70:70 :85"
FB_STATE="$TMP/state"
backend_name()         { echo "test-inline"; }
backend_read_temp()    { echo "\${FB_TEST_TEMP:-50}"; }
backend_set_duty()     {
  if [ "\${DRY:-0}" = 1 ]; then echo "DRY:\$1" >> "$TMP/dry.log"; return 0; fi
  echo "REAL:\$1" >> "$TMP/real.log"
}
backend_restore_auto() { echo "AUTO" >> "$TMP/real.log"; }
EOF

# 1. Symlink resolution through a RENAMED symlink
ln -s "$BIN" "$TMP/custom-link-name"
out=$("$TMP/custom-link-name" --list 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q "asrock-romed8" <<<"$out" && grep -q "hwmon-pwm" <<<"$out" && ! grep -q '\.sh' <<<"$out"; then
  ok "CLI: resolves renamed symlink and --list shows modular plugins without .sh"
else
  bad "CLI symlink + --list" "rc=0, asrock-romed8, hwmon-pwm, no .sh" "rc=$rc, out=$out"
fi

# 2. --help and unknown flag handling
"$BIN" --help >/dev/null 2>&1 && ok "CLI: --help exits 0" || bad "CLI --help" "rc=0" "rc=$?"
"$BIN" --does-not-exist >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "CLI: rejects unknown option with rc=2" || bad "CLI unknown flag" "rc=2" "rc=$rc"

# 3. --dry beats FB_DRY=0 in environment (critical safety fix!)
rm -f "$TMP/real.log" "$TMP/dry.log" "$TMP/state"
echo "99" > "$TMP/state"
FB_DRY=0 FB_ONCE=1 "$BIN" --dry "$TMP/inline.conf" >/dev/null 2>&1; rc=$?
st_after=$(cat "$TMP/state")
if [ "$rc" = 0 ] && [ ! -f "$TMP/real.log" ] && [ -s "$TMP/dry.log" ] && [ "$st_after" = "99" ]; then
  ok "CLI: --dry beats FB_DRY=0 env, never writes hardware, and preserves live state file"
else
  bad "CLI --dry precedence" "no real.log, dry.log populated, state=99" "rc=$rc real=$(cat "$TMP/real.log" 2>/dev/null) dry=$(cat "$TMP/dry.log" 2>/dev/null) state=$st_after"
fi

# 4. --check obeys FB_CURVE environment override
out=$(FB_CURVE="40:25 60:60 :95" FB_TEST_TEMP=50 "$BIN" --check "$TMP/inline.conf" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q "duty 60%" <<<"$out"; then
  ok "CLI: --check applies FB_CURVE environment override (50 C -> 60%)"
else
  bad "CLI --check env override" "duty 60%" "rc=$rc, out=$out"
fi

# 5. Curve validation: missing colon, duty > 100, catch-all not last, non-ascending duties
check_bad_curve() {
  local label=$1 curve=$2
  local out rc=0
  out=$(FB_CURVE="$curve" FB_ONCE=1 "$BIN" "$TMP/inline.conf" 2>&1) || rc=$?
  if [ "$rc" = 2 ]; then
    ok "curve validation rejects: $label"
  else
    bad "curve validation: $label" "rc=2" "rc=$rc, out=$out"
  fi
}
check_bad_curve "missing colon ('55 65:55')"          "55 65:55"
check_bad_curve "duty > 100 ('55:120')"               "55:120"
check_bad_curve "catch-all before edge (':50 65:70')" ":50 65:70"
check_bad_curve "duplicate duty ('55:50 65:50')"      "55:50 65:50"
check_bad_curve "decreasing duty ('55:70 65:50')"     "55:70 65:50"

# 6. FB_REASSERT=0 does not divide by zero
rm -f "$TMP/real.log" "$TMP/state"
out=$(FB_REASSERT=0 FB_ONCE=1 "$BIN" "$TMP/inline.conf" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q "REAL:35" "$TMP/real.log"; then
  ok "control loop: FB_REASSERT=0 works without division-by-zero"
else
  bad "FB_REASSERT=0" "rc=0, REAL:35" "rc=$rc, out=$out"
fi

# 7. FB_ON_EXIT=auto calls backend_restore_auto on SIGTERM
rm -f "$TMP/real.log" "$TMP/state"
FB_ON_EXIT=auto FB_INTERVAL=0.05 "$BIN" "$TMP/inline.conf" >/dev/null 2>&1 &
PID=$!
for ((i=0; i<100; i++)); do [ -s "$TMP/real.log" ] && break; sleep 0.02; done
kill -TERM "$PID" 2>/dev/null; wait "$PID" 2>/dev/null || true
if grep -q "^AUTO$" "$TMP/real.log"; then
  ok "control loop: FB_ON_EXIT=auto restores automatic mode on SIGTERM"
else
  bad "FB_ON_EXIT=auto" "AUTO in real.log" "$(cat "$TMP/real.log" 2>/dev/null)"
fi

# 8. Syntax check EVERY shell script in the repository
syn_fail=0
while IFS= read -r script; do
  if ! bash -n "$script" 2>&1; then
    syn_fail=$((syn_fail+1))
  fi
done < <(find "$ROOT" -maxdepth 2 -type f \( -name "*.sh" -o -path "$ROOT/bin/*" \) | sort)
if [ "$syn_fail" = 0 ]; then
  ok "syntax: bash -n passes on every script in the repository"
else
  bad "syntax check" "0 syntax errors" "$syn_fail files failed bash -n"
fi

# 9. Verify setup.sh --help works non-interactively
"$ROOT/setup.sh" --help >/dev/null 2>&1 && ok "TUI: setup.sh --help exits 0" || bad "setup.sh --help" "rc=0" "rc=$?"

echo "----"
echo "curve & cli: $pass passed, $fail failed"
[ "$fail" = 0 ]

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
check_bad_curve "decreasing duty ('55:70 65:50')"     "55:70 65:50"

# Regression #6: equal duties in adjacent bands ('50:40 60:40 :100') remain valid!
out=$(FB_CURVE="50:40 60:40 :100" FB_TEST_TEMP=55 "$BIN" --check "$TMP/inline.conf" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q "duty 40%" <<<"$out"; then
  ok "curve validation: accepts backwards-compatible equal-duty bands ('50:40 60:40 :100')"
else
  bad "equal-duty curve" "rc=0, duty 40%" "rc=$rc, out=$out"
fi

# Regression #5: --check rejects invalid numeric control settings (e.g. FB_FLOOR=20%)
out=$(FB_FLOOR="20%" FB_TEST_TEMP=50 "$BIN" --check "$TMP/inline.conf" 2>&1); rc=$?
if [ "$rc" = 2 ] && grep -q "invalid FB_FLOOR" <<<"$out"; then
  ok "CLI --check: rejects invalid control settings (FB_FLOOR='20%') just like daemon"
else
  bad "CLI --check invalid FB_FLOOR" "rc=2, invalid FB_FLOOR" "rc=$rc, out=$out"
fi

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

# 10. Regression #2, #7, #8: Wizard maps legacy custom FB_RAW_SET_DUTY -> ipmi-raw
#     and preserves hidden settings (FB_IPMI, FB_NVIDIA_SMI, FB_TAG, FB_STATE,
#     FB_ASROCK_SLOTS, FB_ASROCK_OTHER_DUTY, empty FB_ASROCK_PROTECTED_FANS)
cat > "$TMP/legacy-custom.conf" <<'EOF'
FB_BACKEND="nvidia-nvidia-smi+bmc"
FB_NVIDIA_SMI="timeout 5 nvidia-smi"
FB_IPMI="timeout 10 ipmitool -I lanplus -H 10.0.0.2 -U admin"
FB_RAW_SET_DUTY="raw 0x30 0x30 0x02 0xff %s"
FB_TAG="my-custom-tag"
FB_STATE="/run/custom-fan.state"
EOF
gen_out=$(
  bash -c '
    set -u
    . "$1"
    CONF_PATH="$2"
    load_existing_config
    generate_config_text
  ' _ "$ROOT/bin/gpu-fan-bridge-setup" "$TMP/legacy-custom.conf"
)
if grep -q '^FB_CONTROLLER="ipmi-raw"' <<<"$gen_out" \
   && grep -q '^FB_RAW_SET_DUTY="raw 0x30 0x30 0x02 0xff %s"' <<<"$gen_out" \
   && grep -q '^FB_IPMI="timeout 10 ipmitool -I lanplus -H 10.0.0.2 -U admin"' <<<"$gen_out" \
   && grep -q '^FB_NVIDIA_SMI="timeout 5 nvidia-smi"' <<<"$gen_out" \
   && grep -q '^FB_TAG="my-custom-tag"' <<<"$gen_out" \
   && grep -q '^FB_STATE="/run/custom-fan.state"' <<<"$gen_out"; then
  ok "TUI wizard: legacy custom FB_RAW_SET_DUTY maps to ipmi-raw & preserves FB_IPMI/SMI/TAG/STATE"
else
  bad "TUI legacy custom round-trip" "ipmi-raw + preserved vars" "$gen_out"
fi

# 11. Regression #3: _restore_hwmon_header restores original pwm & enable
mkdir -p "$TMP/hwtest"
echo "0" > "$TMP/hwtest/pwm4"
echo "1" > "$TMP/hwtest/pwm4_enable"
bash -c '
  set -u
  . "$1"
  _restore_hwmon_header "$2/pwm4" "128" "5"
' _ "$ROOT/bin/gpu-fan-bridge-setup" "$TMP/hwtest"
if [ "$(cat "$TMP/hwtest/pwm4")" = "128" ] && [ "$(cat "$TMP/hwtest/pwm4_enable")" = "5" ]; then
  ok "TUI hwmon sweep: _restore_hwmon_header restores orig pwm (128) and enable (5)"
else
  bad "TUI _restore_hwmon_header" "128 / 5" "$(cat "$TMP/hwtest/pwm4") / $(cat "$TMP/hwtest/pwm4_enable")"
fi

# 12. Regression #10: _asrock_restore_modes preserves CFG_ASROCK_CUSTOM_MODES
cat > "$TMP/mock-ipmi-setup" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TMP/setup-ipmi.log"
EOF
chmod +x "$TMP/mock-ipmi-setup"
rm -f "$TMP/setup-ipmi.log"
bash -c '
  set -u
  . "$1"
  CFG_IPMI="$2"
  CFG_ASROCK_SLOTS=16
  CFG_ASROCK_CUSTOM_MODES="2:2"
  _asrock_restore_modes
' _ "$ROOT/bin/gpu-fan-bridge-setup" "$TMP/mock-ipmi-setup"
want_arm="raw 0x3a 0xd8 0x00 0x02 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00"
got_arm=$(cat "$TMP/setup-ipmi.log" 2>/dev/null)
if [ "$got_arm" = "$want_arm" ]; then
  ok "TUI ASRock sweep: _asrock_restore_modes preserves CFG_ASROCK_CUSTOM_MODES (FAN2=0x02)"
else
  bad "TUI _asrock_restore_modes" "$want_arm" "$got_arm"
fi

echo "----"
echo "curve & cli: $pass passed, $fail failed"
[ "$fail" = 0 ]

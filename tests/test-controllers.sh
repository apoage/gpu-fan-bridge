#!/usr/bin/env bash
# test-controllers.sh — self-contained hardware-free tests for all modular
# sensors (nvidia, atlas, multi) and fan controllers (asrock-romed8,
# huananzhi-bmc, hwmon-pwm, ipmi-raw).
set -u
ROOT=$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
BIN="$ROOT/bin/gpu-fan-bridge"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0

ok()  { pass=$((pass+1)); printf 'PASS  %s\n' "$1"; }
bad() { fail=$((fail+1)); printf 'FAIL  %s\n      expected: %s\n      got:      %s\n' "$1" "$2" "$3"; }

# --- Mock binaries in $TMP/bin ----------------------------------------------
mkdir -p "$TMP/bin"

cat > "$TMP/bin/mock-ipmitool" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TMP/ipmi.log"
if [ "\$1" = "sdr" ]; then
  echo "FAN1             | 1200 RPM          | ok"
  echo "FAN4             | 3400 RPM          | ok"
  echo "FAN5             | 3450 RPM          | ok"
fi
exit 0
EOF

cat > "$TMP/bin/mock-nvidia-smi" <<EOF
#!/usr/bin/env bash
cat "$TMP/nvidia.out"
exit "\$(cat "$TMP/nvidia.rc" 2>/dev/null || echo 0)"
EOF

cat > "$TMP/bin/mock-npu-smi" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "info" ] && [ "\${2:-}" = "" ]; then
  cat "$TMP/npu.info"
elif [ "\$1" = "info" ] && [ "\$2" = "-t" ]; then
  # args: info -t temp -i <id> -c <c>
  id=\$5; c=\$7
  cat "$TMP/npu.\${id}.\${c}" 2>/dev/null || exit 1
fi
EOF

chmod +x "$TMP/bin/mock-ipmitool" "$TMP/bin/mock-nvidia-smi" "$TMP/bin/mock-npu-smi"

# --- 1. ASRock Rack ROMED8-2T controller ------------------------------------
: > "$TMP/ipmi.log"
cat > "$TMP/asrock.conf" <<EOF
FB_SENSOR="nvidia"
FB_CONTROLLER="asrock-romed8"
FB_NVIDIA_SMI="$TMP/bin/mock-nvidia-smi"
FB_IPMI="$TMP/bin/mock-ipmitool"
FB_ASROCK_FANS="4 5 6"
FB_ASROCK_PROTECTED_FANS="1"
FB_ASROCK_MIN_DUTY=20
FB_CURVE="45:25 55:50 65:75 :100"
FB_STATE="$TMP/asrock.state"
EOF
printf '60\n52\n' > "$TMP/nvidia.out"; echo 0 > "$TMP/nvidia.rc"

out=$("$BIN" --once "$TMP/asrock.conf" 2>&1); rc=$?
line1=$(sed -n '1p' "$TMP/ipmi.log")
line2=$(sed -n '2p' "$TMP/ipmi.log")
want_mode="raw 0x3a 0xd8 0x00 0x00 0x00 0x01 0x01 0x01 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00"
want_duty="raw 0x3a 0xd6 0x32 0x32 0x32 0x4b 0x4b 0x4b 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32"
if [ "$rc" = 0 ] && [ "$line1" = "$want_mode" ] && [ "$line2" = "$want_duty" ]; then
  ok "asrock-romed8: sets ONLY pinned FAN4/5/6 manual + hex 75% (0x4b), leaves FAN1 auto"
else
  bad "asrock-romed8 pinned write" "$want_mode | $want_duty" "rc=$rc | $line1 | $line2 | out=$out"
fi

# 2. ASRock ROMED8-2T protected fan guard (refuses FAN1!)
cat > "$TMP/asrock-bad.conf" <<EOF
FB_SENSOR="nvidia"
FB_CONTROLLER="asrock-romed8"
FB_NVIDIA_SMI="$TMP/bin/mock-nvidia-smi"
FB_IPMI="$TMP/bin/mock-ipmitool"
FB_ASROCK_FANS="1 4"
FB_ASROCK_PROTECTED_FANS="1"
EOF
: > "$TMP/ipmi.log"
out=$("$BIN" --once "$TMP/asrock-bad.conf" 2>&1); rc=$?
if [ "$rc" -ne 0 ] && [ ! -s "$TMP/ipmi.log" ] && grep -qi "REFUSING" <<<"$out"; then
  ok "asrock-romed8: hard-refuses protected FAN1 without sending any IPMI command"
else
  bad "asrock-romed8 protected refusal" "rc!=0, no ipmi call, REFUSING msg" "rc=$rc, log=$(cat "$TMP/ipmi.log"), out=$out"
fi

# 3. ASRock ROMED8-2T min duty clamp + restore-auto
: > "$TMP/ipmi.log"
cat > "$TMP/asrock-min.conf" <<EOF
FB_SENSOR="nvidia"
FB_CONTROLLER="asrock-romed8"
FB_NVIDIA_SMI="$TMP/bin/mock-nvidia-smi"
FB_IPMI="$TMP/bin/mock-ipmitool"
FB_ASROCK_FANS="4"
FB_ASROCK_PROTECTED_FANS="1"
FB_ASROCK_MIN_DUTY=20
FB_ASROCK_CUSTOM_MODES="2:2"
FB_CURVE="50:10 :80"
FB_STATE="$TMP/asrock-min.state"
EOF
printf '35\n' > "$TMP/nvidia.out"
"$BIN" --once "$TMP/asrock-min.conf" >/dev/null 2>&1
line1=$(sed -n '1p' "$TMP/ipmi.log")
line2=$(sed -n '2p' "$TMP/ipmi.log")
want_m="raw 0x3a 0xd8 0x00 0x02 0x00 0x01 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00"
want_d="raw 0x3a 0xd6 0x32 0x32 0x32 0x14 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32"
if [ "$line1" = "$want_m" ] && [ "$line2" = "$want_d" ]; then
  ok "asrock-romed8: enforces MIN_DUTY=20% (0x14) and preserves custom mode FAN2=0x02"
else
  bad "asrock-romed8 min_duty+custom_mode" "$want_m | $want_d" "$line1 | $line2"
fi

: > "$TMP/ipmi.log"
"$BIN" --restore-auto "$TMP/asrock-min.conf" >/dev/null 2>&1; rc=$?
ra=$(cat "$TMP/ipmi.log")
want_ra="raw 0x3a 0xd8 0x00 0x02 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00"
if [ "$rc" = 0 ] && [ "$ra" = "$want_ra" ]; then
  ok "asrock-romed8: --restore-auto returns FAN4 to Auto (0x00) while keeping FAN2 custom (0x02)"
else
  bad "asrock-romed8 restore-auto" "$want_ra" "rc=$rc | $ra"
fi

# --- 4. Huananzhi BMC controller --------------------------------------------
: > "$TMP/ipmi.log"
cat > "$TMP/hz.conf" <<EOF
FB_SENSOR="nvidia"
FB_CONTROLLER="huananzhi-bmc"
FB_NVIDIA_SMI="$TMP/bin/mock-nvidia-smi"
FB_IPMI="$TMP/bin/mock-ipmitool"
FB_CURVE="50:35 :85"
FB_STATE="$TMP/hz.state"
EOF
printf '40\n' > "$TMP/nvidia.out"
"$BIN" --once "$TMP/hz.conf" >/dev/null 2>&1
"$BIN" --restore-auto "$TMP/hz.conf" >/dev/null 2>&1
hz1=$(sed -n '1p' "$TMP/ipmi.log")
hz2=$(sed -n '2p' "$TMP/ipmi.log")
if [ "$hz1" = "raw 0x0e 0x65 0 35" ] && [ "$hz2" = "raw 0x0e 0x65 1 0" ]; then
  ok "huananzhi-bmc: writes raw 0x0e 0x65 0 35 and restores auto via 0x0e 0x65 1 0"
else
  bad "huananzhi-bmc" "0x0e 0x65 0 35 | 0x0e 0x65 1 0" "$hz1 | $hz2"
fi

# --- 5. Linux hwmon-pwm controller (mock sysfs) -----------------------------
mkdir -p "$TMP/sysfs/hwmon0" "$TMP/sysfs/hwmon3" "$TMP/sysfs/hwmon5" "$TMP/sysfs/hwmon6"
echo "k10temp" > "$TMP/sysfs/hwmon0/name"
echo "58000"   > "$TMP/sysfs/hwmon0/temp1_input"

echo "coretemp"     > "$TMP/sysfs/hwmon3/name"
echo "Package id 0" > "$TMP/sysfs/hwmon3/temp1_label"
echo "71000"        > "$TMP/sysfs/hwmon3/temp1_input"

echo "nct6798" > "$TMP/sysfs/hwmon5/name"
echo "100" > "$TMP/sysfs/hwmon5/pwm2"; echo "5" > "$TMP/sysfs/hwmon5/pwm2_enable"
echo "100" > "$TMP/sysfs/hwmon5/pwm4"; echo "5" > "$TMP/sysfs/hwmon5/pwm4_enable"
echo "100" > "$TMP/sysfs/hwmon5/pwm5"; echo "5" > "$TMP/sysfs/hwmon5/pwm5_enable"
echo "900"  > "$TMP/sysfs/hwmon5/fan2_input"
echo "2400" > "$TMP/sysfs/hwmon5/fan4_input"

echo "it8620" > "$TMP/sysfs/hwmon6/name"
echo "100" > "$TMP/sysfs/hwmon6/pwm3"; echo "2" > "$TMP/sysfs/hwmon6/pwm3_enable"

cat > "$TMP/hwmon.conf" <<EOF
FB_SENSOR="nvidia"
FB_CONTROLLER="hwmon-pwm"
FB_NVIDIA_SMI="$TMP/bin/mock-nvidia-smi"
FB_HWMON_SYSFS="$TMP/sysfs"
FB_HWMON_CHANNELS="nct6798:pwm4 nct6798:pwm5 it8620:pwm3"
FB_HWMON_PROTECTED="nct6798:pwm2"
FB_CURVE="50:40 60:60 :100"
FB_STATE="$TMP/hwmon.state"
EOF
printf '55\n' > "$TMP/nvidia.out"   # -> 60% -> (60*255+50)/100 = 153
"$BIN" --once "$TMP/hwmon.conf" >/dev/null 2>&1; rc=$?
p4=$(cat "$TMP/sysfs/hwmon5/pwm4"); e4=$(cat "$TMP/sysfs/hwmon5/pwm4_enable")
p5=$(cat "$TMP/sysfs/hwmon5/pwm5"); e5=$(cat "$TMP/sysfs/hwmon5/pwm5_enable")
p3=$(cat "$TMP/sysfs/hwmon6/pwm3"); e3=$(cat "$TMP/sysfs/hwmon6/pwm3_enable")
p2=$(cat "$TMP/sysfs/hwmon5/pwm2"); e2=$(cat "$TMP/sysfs/hwmon5/pwm2_enable")
if [ "$rc" = 0 ] && [ "$p4" = "153" ] && [ "$e4" = "1" ] && [ "$p5" = "153" ] && [ "$e5" = "1" ] && [ "$p3" = "153" ] && [ "$e3" = "1" ] && [ "$p2" = "100" ] && [ "$e2" = "5" ]; then
  ok "hwmon-pwm: resolves nct6798+it8620 by name, sets pwm=153 enable=1, leaves pwm2 untouched"
else
  bad "hwmon-pwm write" "rc=0 p4=153/1 p5=153/1 p3=153/1 p2=100/5" "rc=$rc p4=$p4/$e4 p5=$p5/$e5 p3=$p3/$e3 p2=$p2/$e2"
fi

# 6. hwmon-pwm smart restore-auto (5 = SmartFan IV on nct6798, 2 = auto on it8620!)
"$BIN" --restore-auto "$TMP/hwmon.conf" >/dev/null 2>&1; rc=$?
e4=$(cat "$TMP/sysfs/hwmon5/pwm4_enable"); e5=$(cat "$TMP/sysfs/hwmon5/pwm5_enable"); e3=$(cat "$TMP/sysfs/hwmon6/pwm3_enable")
if [ "$rc" = 0 ] && [ "$e4" = "5" ] && [ "$e5" = "5" ] && [ "$e3" = "2" ]; then
  ok "hwmon-pwm: --restore-auto writes SmartFan IV (5) on nct6798 and auto (2) on it8620"
else
  bad "hwmon-pwm restore-auto" "rc=0 e4=5 e5=5 e3=2" "rc=$rc e4=$e4 e5=$e5 e3=$e3"
fi

# 6b. --failsafe immediately sets 100% (255)
"$BIN" --failsafe "$TMP/hwmon.conf" >/dev/null 2>&1; rc=$?
p4=$(cat "$TMP/sysfs/hwmon5/pwm4"); e4=$(cat "$TMP/sysfs/hwmon5/pwm4_enable")
if [ "$rc" = 0 ] && [ "$p4" = "255" ] && [ "$e4" = "1" ]; then
  ok "CLI --failsafe: immediately sets hwmon pwm4 to 255 (100%) in manual mode"
else
  bad "CLI --failsafe" "rc=0 p4=255 e4=1" "rc=$rc p4=$p4 e4=$e4"
fi

# 7. hwmon-pwm protected header refusal (water pump safety guard!)
cat > "$TMP/hwmon-bad.conf" <<EOF
FB_SENSOR="nvidia"
FB_CONTROLLER="hwmon-pwm"
FB_NVIDIA_SMI="$TMP/bin/mock-nvidia-smi"
FB_HWMON_SYSFS="$TMP/sysfs"
FB_HWMON_CHANNELS="nct6798:pwm2"
FB_HWMON_PROTECTED="nct6798:pwm2"
EOF
out=$("$BIN" --once "$TMP/hwmon-bad.conf" 2>&1); rc=$?
p2=$(cat "$TMP/sysfs/hwmon5/pwm2")
if [ "$rc" -ne 0 ] && [ "$p2" = "100" ] && grep -qi "REFUSING" <<<"$out"; then
  ok "hwmon-pwm: hard-refuses protected water pump header (nct6798:pwm2)"
else
  bad "hwmon-pwm protected refusal" "rc!=0, p2=100, REFUSING" "rc=$rc, p2=$p2, out=$out"
fi

# --- 8. Generic ipmi-raw controller ({HEX} + manual + auto) -----------------
: > "$TMP/ipmi.log"
cat > "$TMP/raw.conf" <<EOF
FB_SENSOR="nvidia"
FB_CONTROLLER="ipmi-raw"
FB_NVIDIA_SMI="$TMP/bin/mock-nvidia-smi"
FB_IPMI="$TMP/bin/mock-ipmitool"
FB_RAW_MANUAL_CMD="raw 0x30 0x45 0x01 0x01"
FB_RAW_SET_DUTY="raw 0x30 0x70 0x66 0x01 0x01 {HEX}"
FB_RAW_AUTO_CMD="raw 0x30 0x45 0x01 0x02"
FB_CURVE="50:32 :100"
FB_STATE="$TMP/raw.state"
EOF
printf '40\n' > "$TMP/nvidia.out"   # 32% = 0x20
"$BIN" --once "$TMP/raw.conf" >/dev/null 2>&1
"$BIN" --restore-auto "$TMP/raw.conf" >/dev/null 2>&1
r1=$(sed -n '1p' "$TMP/ipmi.log")
r2=$(sed -n '2p' "$TMP/ipmi.log")
r3=$(sed -n '3p' "$TMP/ipmi.log")
if [ "$r1" = "raw 0x30 0x45 0x01 0x01" ] && [ "$r2" = "raw 0x30 0x70 0x66 0x01 0x01 0x20" ] && [ "$r3" = "raw 0x30 0x45 0x01 0x02" ]; then
  ok "ipmi-raw: sends manual cmd, {HEX} duty (32 -> 0x20), and auto restore cmd"
else
  bad "ipmi-raw" "manual | 0x20 | auto" "$r1 | $r2 | $r3"
fi

# --- 9. NVIDIA partial blindness detection ----------------------------------
printf '45\n[N/A]\n62\n' > "$TMP/nvidia.out"; echo 0 > "$TMP/nvidia.rc"
out=$("$BIN" --check "$TMP/hz.conf" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q "max temperature = 62 C" <<<"$out" && grep -q "partially blind" <<<"$out"; then
  ok "nvidia sensor: returns hottest valid temp (62 C) and flags partial blindness (rc=2)"
else
  bad "nvidia partial blindness" "62 C + partially blind" "rc=$rc, out=$out"
fi

# --- 10. Huawei Atlas sensor (multi-die + T_LM75A immunity + partial blind) -
cat > "$TMP/npu.info" <<'EOF'
| 0     310P3               | OK            | 12.1 |
| 0     310P3               | OK            | 11.8 |
| 0     T_LM75A             | OK            | 0.0  |
EOF
echo "Temperature (C) : 48" > "$TMP/npu.0.0"
echo "Temperature (C) : 63" > "$TMP/npu.0.1"
echo "Temperature (C) : 75" > "$TMP/npu.0.2"  # trap row — must NOT be probed!
cat > "$TMP/atlas.conf" <<EOF
FB_SENSOR="atlas"
FB_CONTROLLER="huananzhi-bmc"
FB_NPU_SMI="$TMP/bin/mock-npu-smi"
FB_IPMI="$TMP/bin/mock-ipmitool"
FB_ATLAS_MODEL="310P3"
EOF
out=$("$BIN" --check "$TMP/atlas.conf" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q "max temperature = 63 C" <<<"$out" && ! grep -q "partially blind" <<<"$out"; then
  ok "atlas sensor: reads both 310P3 dies (max 63 C) and ignores T_LM75A row"
else
  bad "atlas sensor clean read" "63 C clean" "rc=$rc, out=$out"
fi

rm -f "$TMP/npu.0.1"  # simulate die 1 unreadable
out=$("$BIN" --check "$TMP/atlas.conf" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q "max temperature = 48 C" <<<"$out" && grep -q "partially blind" <<<"$out"; then
  ok "atlas sensor: detects partial blindness when 1 of 2 dies fails (48 C + warning)"
else
  bad "atlas sensor partial blindness" "48 C + partially blind" "rc=$rc, out=$out"
fi

# --- 11. Multi-sensor (NVIDIA + Atlas + CPU hwmon) --------------------------
echo "Temperature (C) : 67" > "$TMP/npu.0.1"
printf '51\n' > "$TMP/nvidia.out"; echo 0 > "$TMP/nvidia.rc"
cat > "$TMP/multi.conf" <<EOF
FB_SENSOR="multi"
FB_CONTROLLER="huananzhi-bmc"
FB_MULTI_SENSORS="nvidia atlas hwmon"
FB_NVIDIA_SMI="$TMP/bin/mock-nvidia-smi"
FB_NPU_SMI="$TMP/bin/mock-npu-smi"
FB_IPMI="$TMP/bin/mock-ipmitool"
FB_HWMON_SYSFS="$TMP/sysfs"
FB_HWMON_TEMP_CHANS="k10temp:temp1 coretemp:label=Package_id_0"
FB_HWMON_TEMP_OFFSET=0
EOF
out=$("$BIN" --check "$TMP/multi.conf" 2>&1); rc=$?
if [ "$rc" = 0 ] && grep -q "max temperature = 71 C" <<<"$out" && ! grep -q "partially blind" <<<"$out"; then
  ok "multi sensor: combines nvidia (51 C), atlas (67 C), k10temp (58 C), coretemp Package id 0 (71 C) -> max 71 C"
else
  bad "multi sensor combine" "71 C clean" "rc=$rc, out=$out"
fi

# --- 12. Regression #1: legacy backends must NOT send Huananzhi auto bytes
#         when FB_RAW_SET_DUTY is customized for another vendor's BMC --------
: > "$TMP/ipmi.log"
cat > "$TMP/legacy-dell.conf" <<EOF
FB_BACKEND="nvidia-nvidia-smi+bmc"
FB_NVIDIA_SMI="$TMP/bin/mock-nvidia-smi"
FB_IPMI="$TMP/bin/mock-ipmitool"
FB_RAW_SET_DUTY="raw 0x30 0x30 0x02 0xff %s"
EOF
out=$("$BIN" --restore-auto "$TMP/legacy-dell.conf" 2>&1); rc=$?
if [ "$rc" -ne 0 ] && [ ! -s "$TMP/ipmi.log" ]; then
  ok "legacy backend: custom FB_RAW_SET_DUTY refuses --restore-auto instead of sending Huananzhi bytes"
else
  bad "legacy backend custom restore-auto" "rc!=0, empty ipmi.log" "rc=$rc, log=$(cat "$TMP/ipmi.log"), out=$out"
fi

# --- 13. Regression #8: ASRock empty FB_ASROCK_PROTECTED_FANS="" allows FAN1 -
: > "$TMP/ipmi.log"
cat > "$TMP/asrock-unprot.conf" <<EOF
FB_SENSOR="nvidia"
FB_CONTROLLER="asrock-romed8"
FB_NVIDIA_SMI="$TMP/bin/mock-nvidia-smi"
FB_IPMI="$TMP/bin/mock-ipmitool"
FB_ASROCK_FANS="1 4"
FB_ASROCK_PROTECTED_FANS=""
FB_CURVE="50:50 :100"
FB_STATE="$TMP/asrock-unprot.state"
EOF
printf '40\n' > "$TMP/nvidia.out"
out=$("$BIN" --once "$TMP/asrock-unprot.conf" 2>&1); rc=$?
line1=$(sed -n '1p' "$TMP/ipmi.log")
want_u="raw 0x3a 0xd8 0x01 0x00 0x00 0x01 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00"
if [ "$rc" = 0 ] && [ "$line1" = "$want_u" ]; then
  ok "asrock-romed8: explicit FB_ASROCK_PROTECTED_FANS=\"\" allows driving FAN1"
else
  bad "asrock-romed8 unprotect FAN1" "rc=0 | $want_u" "rc=$rc | $line1 | out=$out"
fi

# --- 14. Regression #4: missing hwmon channel must NOT block fail-safe 100%
#         on remaining healthy channels --------------------------------------
echo "50" > "$TMP/sysfs/hwmon5/pwm4"; echo "5" > "$TMP/sysfs/hwmon5/pwm4_enable"
cat > "$TMP/hwmon-partial.conf" <<EOF
FB_SENSOR="nvidia"
FB_CONTROLLER="hwmon-pwm"
FB_NVIDIA_SMI="$TMP/bin/mock-nvidia-smi"
FB_HWMON_SYSFS="$TMP/sysfs"
FB_HWMON_CHANNELS="missingchip:pwm9 nct6798:pwm4"
FB_HWMON_PROTECTED="nct6798:pwm2"
EOF
"$BIN" --failsafe "$TMP/hwmon-partial.conf" >/dev/null 2>&1 || true
p4=$(cat "$TMP/sysfs/hwmon5/pwm4"); e4=$(cat "$TMP/sysfs/hwmon5/pwm4_enable")
if [ "$p4" = "255" ] && [ "$e4" = "1" ]; then
  ok "hwmon-pwm: one missing channel does NOT block fail-safe 100% write to healthy nct6798:pwm4"
else
  bad "hwmon-pwm partial channel failsafe" "p4=255 e4=1" "p4=$p4 e4=$e4"
fi

# --- 15. Regression #9: --check and --status work read-only (no write perm,
#         no modprobe side-effect) -------------------------------------------
cat > "$TMP/bin/modprobe" <<EOF
#!/usr/bin/env bash
echo "CALLED" >> "$TMP/modprobe.log"
exit 0
EOF
chmod +x "$TMP/bin/modprobe"
chmod 444 "$TMP/sysfs/hwmon5/pwm4" "$TMP/sysfs/hwmon5/pwm4_enable"
cat > "$TMP/hwmon-ro.conf" <<EOF
FB_SENSOR="nvidia"
FB_CONTROLLER="hwmon-pwm"
FB_NVIDIA_SMI="$TMP/bin/mock-nvidia-smi"
FB_HWMON_SYSFS="$TMP/sysfs"
FB_HWMON_CHANNELS="nct6798:pwm4"
FB_HWMON_PROTECTED="nct6798:pwm2"
FB_HWMON_MODPROBE="nct6775"
EOF
rm -f "$TMP/modprobe.log"
PATH="$TMP/bin:$PATH" "$BIN" --check "$TMP/hwmon-ro.conf" >/dev/null 2>&1; rc1=$?
PATH="$TMP/bin:$PATH" "$BIN" --status "$TMP/hwmon-ro.conf" >/dev/null 2>&1; rc2=$?
chmod 644 "$TMP/sysfs/hwmon5/pwm4" "$TMP/sysfs/hwmon5/pwm4_enable"
if [ "$rc1" = 0 ] && [ "$rc2" = 0 ] && [ ! -f "$TMP/modprobe.log" ]; then
  ok "hwmon-pwm: --check and --status succeed on read-only sysfs without calling modprobe"
else
  bad "hwmon-pwm read-only check/status" "rc1=0 rc2=0 no modprobe" "rc1=$rc1 rc2=$rc2 modprobe=$(cat "$TMP/modprobe.log" 2>/dev/null)"
fi

echo "----"
echo "controllers & sensors: $pass passed, $fail failed"
[ "$fail" = 0 ]

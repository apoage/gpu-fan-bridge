#!/usr/bin/env bash
# Sensor: Huawei Atlas / Ascend NPUs (e.g. 300I Duo / 310P3) via npu-smi.
#
# Reads the hottest AI die across every matching accelerator card.
# TESTED HARDWARE: Huawei Atlas 300I Duo (Ascend 310P3).
#
# Settings:
#   FB_ATLAS_MODEL   card model string to match in `npu-smi info` (default 310P3)
#   FB_NPU_SMI       npu-smi command                              (default "timeout 15 npu-smi")

FB_ATLAS_MODEL=${FB_ATLAS_MODEL:-310P3}
FB_NPU_SMI=${FB_NPU_SMI:-timeout 15 npu-smi}

sensor_name() { echo "atlas-npu-smi(${FB_ATLAS_MODEL})"; }

sensor_read_temp() {    # echoes hottest die temp (C)
                        # rc 0 clean | 2 partial blindness | 1 total failure
  if [ -n "${FB_TEST_TEMP:-}" ]; then
    is_uint "$FB_TEST_TEMP" || return 1
    echo "$FB_TEST_TEMP"; return 0
  fi

  local out id n c t max="" bad=0 idok idbad
  # shellcheck disable=SC2086
  out=$($FB_NPU_SMI info 2>/dev/null) || return 1

  # Chip rows for the configured model are the AI dies. NEVER probe past them:
  # the row after the dies is the board's LM75 sensor array, whose sensor
  # NAMES ("T_LM75A") leak digits into a naive number-grab (constant fake 75 C).
  while read -r id n; do
    [ -n "${id:-}" ] && is_uint "${n:-}" || continue
    idok=0; idbad=0
    for ((c=0; c<n; c++)); do
      # shellcheck disable=SC2086
      t=$($FB_NPU_SMI info -t temp -i "$id" -c "$c" 2>/dev/null \
            | awk -F: '/Temperature/ {gsub(/[^0-9]/, "", $2); if ($2 != "") print $2; exit}')
      if is_uint "$t"; then
        idok=$((idok+1))
        if [ -z "$max" ] || [ "$t" -gt "$max" ]; then max=$t; fi
      else
        idbad=$((idbad+1))
      fi
    done
    # A real card (>=1 readable die) with unreadable dies is partial blindness.
    if [ "$idok" -ge 1 ] && [ "$idbad" -ge 1 ]; then bad=1; fi
  done < <(awk -F'|' -v m="$FB_ATLAS_MODEL" \
             'index($0, m) {split($2, a, " "); cnt[a[1]]++} END {for (i in cnt) print i, cnt[i]}' <<<"$out")

  is_uint "${max:-}" || return 1
  echo "$max"
  [ "$bad" = 0 ] || return 2
}

sensor_check() {
  check_cmd_available "$FB_NPU_SMI" "sensor '$(sensor_name)'"
}

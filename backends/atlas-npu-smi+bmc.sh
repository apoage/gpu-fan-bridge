#!/usr/bin/env bash
# Backend: Huawei Atlas 300I Duo (Ascend 310P3) via npu-smi -> BMC via ipmitool.
#
# Legacy combined backend kept for backwards compatibility with existing configs
# and test-parity.sh. New setups can also use FB_SENSOR="atlas" + FB_CONTROLLER=...
#
# TESTED HARDWARE: Atlas 300I Duo (310P3), Huananzhi H12D-8D.
#
# Settings (override before loading the backend):
#   FB_ATLAS_MODEL   card model string to match in `npu-smi info`   (default 310P3)
#   FB_IPMI          ipmitool command                               (default "timeout 10 ipmitool")
#   FB_NPU_SMI       npu-smi command                                (default "timeout 15 npu-smi")
#   FB_RAW_SET_DUTY  printf-format raw command; %s = duty           (default Huananzhi group 0)
#   FB_RAW_AUTO_CMD  optional raw command to restore automatic mode (default Huananzhi auto)

FB_ATLAS_MODEL=${FB_ATLAS_MODEL:-310P3}
FB_IPMI=${FB_IPMI:-timeout 10 ipmitool}
FB_NPU_SMI=${FB_NPU_SMI:-timeout 15 npu-smi}
FB_RAW_SET_DUTY=${FB_RAW_SET_DUTY:-raw 0x0e 0x65 0 %s}
# Only default FB_RAW_AUTO_CMD to the Huananzhi auto command when the config is
# still using the Huananzhi duty command; never send Huananzhi bytes to another
# vendor's BMC.
if [ -z "${FB_RAW_AUTO_CMD+x}" ]; then
  if [ "$FB_RAW_SET_DUTY" = "raw 0x0e 0x65 0 %s" ]; then
    FB_RAW_AUTO_CMD="raw 0x0e 0x65 1 0"
  else
    FB_RAW_AUTO_CMD=""
  fi
fi

backend_name() { echo "atlas-npu-smi + ipmitool"; }

backend_read_temp() {   # echoes the hottest die temp (C)
                        # rc 0 clean | 2 temps served but a card is partially blind | 1 total failure
  if [ -n "${FB_TEST_TEMP:-}" ]; then
    is_uint "$FB_TEST_TEMP" || return 1
    echo "$FB_TEST_TEMP"; return 0
  fi

  local out id n c t max="" bad=0 idok idbad
  # shellcheck disable=SC2086
  out=$($FB_NPU_SMI info 2>/dev/null) || return 1

  # Chip rows for the configured model are the AI dies. NEVER probe past them:
  # the row after the dies is the board's LM75 sensor array, whose sensor
  # NAMES ("T_LM75A") leak digits into a naive number-grab. That produced a
  # constant fake "75 C" which pinned the duty at maximum.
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
    if [ "$idok" -ge 1 ] && [ "$idbad" -ge 1 ]; then bad=1; fi
  done < <(awk -F'|' -v m="$FB_ATLAS_MODEL" \
             'index($0, m) {split($2, a, " "); cnt[a[1]]++} END {for (i in cnt) print i, cnt[i]}' <<<"$out")

  is_uint "${max:-}" || return 1
  echo "$max"
  [ "$bad" = 0 ] || return 2
}

backend_set_duty() {    # $1 = duty percent; rc 0 on success
  local cmd
  # shellcheck disable=SC2059
  cmd=$(printf "$FB_RAW_SET_DUTY" "$1")
  if [ "$DRY" = 1 ]; then log "[DRY] $FB_IPMI $cmd"; return 0; fi
  # shellcheck disable=SC2086
  $FB_IPMI $cmd >/dev/null 2>&1
}

backend_restore_auto() {
  if [ -z "${FB_RAW_AUTO_CMD:-}" ]; then
    warn "backend '$(backend_name)': FB_RAW_AUTO_CMD is not configured for custom FB_RAW_SET_DUTY"
    return 1
  fi
  if [ "$DRY" = 1 ]; then log "[DRY] $FB_IPMI $FB_RAW_AUTO_CMD"; return 0; fi
  # shellcheck disable=SC2086
  $FB_IPMI $FB_RAW_AUTO_CMD >/dev/null 2>&1
}

backend_check() {
  check_cmd_available "$FB_NPU_SMI" "backend '$(backend_name)'" || return 1
  check_cmd_available "$FB_IPMI"    "backend '$(backend_name)'" || return 1
  return 0
}

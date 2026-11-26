#!/usr/bin/env bash
# Controller: Generic BMC via custom ipmitool raw command (Supermicro, Dell, Gigabyte, etc.).
#
# Use this for server/workstation boards not covered by a dedicated controller.
# Find and verify your board's exact raw bytes first — see docs/finding-your-board.md.
#
# Settings:
#   FB_IPMI            ipmitool command                       (default "timeout 10 ipmitool")
#   FB_RAW_MANUAL_CMD  optional raw command sent before duty  (e.g. Dell: "raw 0x30 0x30 0x01 0x00")
#   FB_RAW_SET_DUTY    required template for duty write; placeholders:
#                        {DEC} = scaled integer (0..FB_RAW_DUTY_SCALE)
#                        {HEX} = 0x-prefixed 2-digit hex (e.g. 0x32)
#                        %s / %d / %x / 0x%02x (single printf placeholder, legacy compatible)
#   FB_RAW_AUTO_CMD    optional raw command for --restore-auto (e.g. Dell: "raw 0x30 0x30 0x01 0x01")
#   FB_RAW_DUTY_SCALE  target max value for 100% duty         (default 100; set 255 if board uses 0..255)

FB_IPMI=${FB_IPMI:-timeout 10 ipmitool}
FB_RAW_MANUAL_CMD=${FB_RAW_MANUAL_CMD:-}
FB_RAW_SET_DUTY=${FB_RAW_SET_DUTY:-}
FB_RAW_AUTO_CMD=${FB_RAW_AUTO_CMD:-}
FB_RAW_DUTY_SCALE=${FB_RAW_DUTY_SCALE:-100}

controller_name() { echo "ipmi-raw"; }

controller_summary() {
  echo "Generic IPMI raw: cmd='${FB_RAW_SET_DUTY:-UNSET}' scale=0..${FB_RAW_DUTY_SCALE}"
}

_ipmi_raw_format_cmd() {
  local duty=$1 scaled hex cmd=$FB_RAW_SET_DUTY
  if [ "$FB_RAW_DUTY_SCALE" = "100" ]; then
    scaled=$duty
  else
    scaled=$(( (duty * FB_RAW_DUTY_SCALE + 50) / 100 ))
  fi
  printf -v hex '0x%02x' "$scaled"

  if [[ "$cmd" == *"{DEC}"* ]] || [[ "$cmd" == *"{HEX}"* ]]; then
    cmd=${cmd//\{DEC\}/$scaled}
    cmd=${cmd//\{HEX\}/$hex}
    printf '%s\n' "$cmd"
  else
    # Legacy printf format (%s, %d, %x, 0x%02x)
    # shellcheck disable=SC2059
    printf "$cmd\n" "$scaled"
  fi
}

controller_set_duty() {    # $1 = duty percent (0..100); rc 0 on success
  local duty=$1 cmd
  is_pct "$duty" || { warn "ipmi-raw: invalid duty '$duty'"; return 1; }
  [ -n "${FB_RAW_SET_DUTY:-}" ] || { warn "ipmi-raw: FB_RAW_SET_DUTY is not set"; return 1; }
  cmd=$(_ipmi_raw_format_cmd "$duty")

  if [ "${DRY:-0}" = 1 ]; then
    [ -n "${FB_RAW_MANUAL_CMD:-}" ] && log "[DRY] $FB_IPMI $FB_RAW_MANUAL_CMD"
    log "[DRY] $FB_IPMI $cmd"
    return 0
  fi

  if [ -n "${FB_RAW_MANUAL_CMD:-}" ]; then
    # shellcheck disable=SC2086
    $FB_IPMI $FB_RAW_MANUAL_CMD >/dev/null 2>&1 || return 1
  fi
  # shellcheck disable=SC2086
  $FB_IPMI $cmd >/dev/null 2>&1
}

controller_restore_auto() {
  [ -n "${FB_RAW_AUTO_CMD:-}" ] || {
    warn "ipmi-raw: FB_RAW_AUTO_CMD is not configured"
    return 1
  }
  if [ "${DRY:-0}" = 1 ]; then
    log "[DRY] $FB_IPMI $FB_RAW_AUTO_CMD"
    return 0
  fi
  # shellcheck disable=SC2086
  $FB_IPMI $FB_RAW_AUTO_CMD >/dev/null 2>&1
}

controller_read_rpms() {
  local _ out=""
  for _ in 1 2 3; do
    # shellcheck disable=SC2086
    out=$($FB_IPMI sdr type fan 2>/dev/null || true)
    if [ -n "$out" ]; then
      printf '%s\n' "$out"
      return 0
    fi
    sleep 0.3
  done
  return 1
}

controller_check() {
  check_cmd_available "$FB_IPMI" "controller '$(controller_name)'" || return 1
  [ -n "${FB_RAW_SET_DUTY:-}" ] || {
    warn "ipmi-raw: FB_RAW_SET_DUTY is empty — set your board's raw command (see docs/finding-your-board.md)"
    return 1
  }
  is_uint "$FB_RAW_DUTY_SCALE" && [ "$FB_RAW_DUTY_SCALE" -ge 1 ] && [ "$FB_RAW_DUTY_SCALE" -le 255 ] || {
    warn "ipmi-raw: invalid FB_RAW_DUTY_SCALE='$FB_RAW_DUTY_SCALE' (expected 1..255)"
    return 1
  }
  return 0
}

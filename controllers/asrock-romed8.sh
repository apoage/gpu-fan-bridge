#!/usr/bin/env bash
# Controller: ASRock Rack ROMED8-2T (AST2500 BMC) via ipmitool raw 0x3a 0xd8 / 0xd6.
#
# Drives ONLY the pinned fan headers (FB_ASROCK_FANS) in manual mode while
# keeping all other headers (such as FAN1 CPU cooler) in BMC automatic mode.
#
# Protocol (ASRock Rack AST2500 BMC, e.g. ROMED8-2T / ROMED8-2T/BCM, fw 3.xx):
#   Mode: ipmitool raw 0x3a 0xd8 <16 mode bytes>
#         0x00 = Auto/Default, 0x01 = Manual, 0x02 = Customize
#   Duty: ipmitool raw 0x3a 0xd6 <16 hex duty bytes>
#         0x00..0x64 (0..100% in hex; note firmware floor Fan_PWM_Min is often 20% = 0x14)
#   Physical headers on ROMED8-2T: FAN1..FAN7 (indices 1..7 of the 16-byte array).
#
# Settings:
#   FB_IPMI                   ipmitool command                  (default "timeout 10 ipmitool")
#   FB_ASROCK_FANS            space-separated 1-based fan slots to drive (e.g. "4 5 6")
#   FB_ASROCK_PROTECTED_FANS  fan slots NEVER allowed to be driven (default "1" = CPU fan)
#   FB_ASROCK_CUSTOM_MODES    optional "slot:mode" overrides for non-target fans
#                             (e.g. "2:2" keeps FAN2 in Customize mode 0x02)
#   FB_ASROCK_SLOTS           BMC fan vector length             (default 16)
#   FB_ASROCK_MIN_DUTY        hardware PWM floor %              (default 20)
#   FB_ASROCK_OTHER_DUTY      duty % placed in non-target slots (default 50; ignored in auto)

FB_IPMI=${FB_IPMI:-timeout 10 ipmitool}
FB_ASROCK_FANS=${FB_ASROCK_FANS:-}
# Use ${...-1} (no colon) so an explicit empty FB_ASROCK_PROTECTED_FANS="" can
# intentionally unprotect FAN1 while an omitted variable defaults safely to "1".
FB_ASROCK_PROTECTED_FANS=${FB_ASROCK_PROTECTED_FANS-1}
FB_ASROCK_CUSTOM_MODES=${FB_ASROCK_CUSTOM_MODES:-}
FB_ASROCK_SLOTS=${FB_ASROCK_SLOTS:-16}
FB_ASROCK_MIN_DUTY=${FB_ASROCK_MIN_DUTY:-20}
FB_ASROCK_OTHER_DUTY=${FB_ASROCK_OTHER_DUTY:-50}

controller_name() { echo "asrock-romed8-bmc"; }

controller_summary() {
  echo "ASRock Rack ROMED8-2T BMC: pinned FAN=[${FB_ASROCK_FANS:-NONE}] protected=[${FB_ASROCK_PROTECTED_FANS:-none}] min=${FB_ASROCK_MIN_DUTY}%"
}

_asrock_in_list() {
  local needle=$1 list=$2 item
  for item in $list; do
    [ "$item" = "$needle" ] && return 0
  done
  return 1
}

_asrock_custom_mode_for() {
  local idx=$1 pair
  for pair in ${FB_ASROCK_CUSTOM_MODES:-}; do
    if [ "${pair%%:*}" = "$idx" ]; then
      printf '0x%02x' "${pair#*:}"
      return 0
    fi
  done
  printf '0x00'
}

_asrock_validate_fans() {
  local f
  if [ -z "${FB_ASROCK_FANS:-}" ]; then
    warn "asrock-romed8: FB_ASROCK_FANS is empty — pin your GPU fan headers (e.g. FB_ASROCK_FANS=\"4 5 6\") or run 'gpu-fan-bridge --setup'"
    return 1
  fi
  is_uint "$FB_ASROCK_SLOTS" && [ "$FB_ASROCK_SLOTS" -ge 1 ] && [ "$FB_ASROCK_SLOTS" -le 32 ] || {
    warn "asrock-romed8: invalid FB_ASROCK_SLOTS='$FB_ASROCK_SLOTS'"
    return 1
  }
  is_pct "$FB_ASROCK_MIN_DUTY" || {
    warn "asrock-romed8: invalid FB_ASROCK_MIN_DUTY='$FB_ASROCK_MIN_DUTY'"
    return 1
  }
  is_pct "$FB_ASROCK_OTHER_DUTY" || {
    warn "asrock-romed8: invalid FB_ASROCK_OTHER_DUTY='$FB_ASROCK_OTHER_DUTY'"
    return 1
  }
  for f in $FB_ASROCK_FANS; do
    if ! is_uint "$f" || [ "$f" -lt 1 ] || [ "$f" -gt "$FB_ASROCK_SLOTS" ]; then
      warn "asrock-romed8: invalid fan slot '$f' in FB_ASROCK_FANS (expected 1..${FB_ASROCK_SLOTS})"
      return 1
    fi
    if _asrock_in_list "$f" "${FB_ASROCK_PROTECTED_FANS:-}"; then
      warn "asrock-romed8: REFUSING to drive FAN${f} — it is in FB_ASROCK_PROTECTED_FANS (${FB_ASROCK_PROTECTED_FANS})"
      return 1
    fi
  done
  return 0
}

_asrock_build_vectors() {
  # Sets _ASROCK_MODE_BYTES and _ASROCK_DUTY_BYTES for target fan list $1 and duty $2
  local target_fans=$1 duty=$2 i m d_hex other_hex
  if [ "$duty" -lt "$FB_ASROCK_MIN_DUTY" ]; then duty=$FB_ASROCK_MIN_DUTY; fi
  if [ "$duty" -gt 100 ]; then duty=100; fi
  printf -v d_hex '0x%02x' "$duty"
  printf -v other_hex '0x%02x' "$FB_ASROCK_OTHER_DUTY"

  _ASROCK_MODE_BYTES=""
  _ASROCK_DUTY_BYTES=""
  for ((i=1; i<=FB_ASROCK_SLOTS; i++)); do
    if _asrock_in_list "$i" "$target_fans"; then
      _ASROCK_MODE_BYTES="${_ASROCK_MODE_BYTES} 0x01"
      _ASROCK_DUTY_BYTES="${_ASROCK_DUTY_BYTES} ${d_hex}"
    else
      m=$(_asrock_custom_mode_for "$i")
      _ASROCK_MODE_BYTES="${_ASROCK_MODE_BYTES} ${m}"
      _ASROCK_DUTY_BYTES="${_ASROCK_DUTY_BYTES} ${other_hex}"
    fi
  done
}

controller_set_duty() {    # $1 = duty percent (0..100); rc 0 on success
  local duty=$1
  is_pct "$duty" || { warn "asrock-romed8: invalid duty '$duty'"; return 1; }
  _asrock_validate_fans || return 1
  _asrock_build_vectors "$FB_ASROCK_FANS" "$duty"

  if [ "${DRY:-0}" = 1 ]; then
    log "[DRY] $FB_IPMI raw 0x3a 0xd8${_ASROCK_MODE_BYTES}"
    log "[DRY] $FB_IPMI raw 0x3a 0xd6${_ASROCK_DUTY_BYTES}"
    return 0
  fi

  # Step 1: set pinned headers to Manual (0x01), leave non-pinned headers Auto/Custom.
  # Step 2: write hex duty values for pinned headers.
  # Sending mode + duty ensures recovery if the BMC resets to defaults.
  # shellcheck disable=SC2086
  $FB_IPMI raw 0x3a 0xd8 $_ASROCK_MODE_BYTES >/dev/null 2>&1 || return 1
  # shellcheck disable=SC2086
  $FB_IPMI raw 0x3a 0xd6 $_ASROCK_DUTY_BYTES >/dev/null 2>&1 || return 1
  return 0
}

controller_restore_auto() {
  local i m bytes=""
  is_uint "$FB_ASROCK_SLOTS" && [ "$FB_ASROCK_SLOTS" -ge 1 ] || return 1
  for ((i=1; i<=FB_ASROCK_SLOTS; i++)); do
    m=$(_asrock_custom_mode_for "$i")
    bytes="${bytes} ${m}"
  done
  if [ "${DRY:-0}" = 1 ]; then
    log "[DRY] $FB_IPMI raw 0x3a 0xd8${bytes}"
    return 0
  fi
  # shellcheck disable=SC2086
  $FB_IPMI raw 0x3a 0xd8 $bytes >/dev/null 2>&1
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
  _asrock_validate_fans || return 1
  return 0
}

#!/usr/bin/env bash
# Controller: Huananzhi H12D-8D (and compatible AMI BMC) via ipmitool raw 0x0e 0x65.
#
# TESTED HARDWARE: Huananzhi H12D-8D (ASPEED AST2500 BMC, fw 1.01.0).
# Controls BMC fan group 0 (FAN1-4 on PCB) together as one group.
# Note: CPU_FAN and SYS_FAN0 on the H12D-8D are attached to the ITE IT8613E
# Super-I/O chip, NOT the BMC — use the 'hwmon-pwm' controller with
# `modprobe it87 force_id=0x8620` if you want to drive SYS_FAN0 individually.
#
# Settings:
#   FB_IPMI               ipmitool command           (default "timeout 10 ipmitool")
#   FB_HUANANZHI_GROUP    BMC fan group selector     (default 0)

FB_IPMI=${FB_IPMI:-timeout 10 ipmitool}
FB_HUANANZHI_GROUP=${FB_HUANANZHI_GROUP:-0}

controller_name() { echo "huananzhi-bmc"; }

controller_summary() {
  echo "Huananzhi BMC group ${FB_HUANANZHI_GROUP} (FAN1-4 via raw 0x0e 0x65 ${FB_HUANANZHI_GROUP} <duty>)"
}

controller_set_duty() {    # $1 = duty percent (0..100); rc 0 on success
  local duty=$1
  is_pct "$duty" || { warn "huananzhi-bmc: invalid duty '$duty'"; return 1; }
  if [ "${DRY:-0}" = 1 ]; then
    log "[DRY] $FB_IPMI raw 0x0e 0x65 ${FB_HUANANZHI_GROUP} ${duty}"
    return 0
  fi
  # shellcheck disable=SC2086
  $FB_IPMI raw 0x0e 0x65 "$FB_HUANANZHI_GROUP" "$duty" >/dev/null 2>&1
}

controller_restore_auto() {
  if [ "${DRY:-0}" = 1 ]; then
    log "[DRY] $FB_IPMI raw 0x0e 0x65 1 0"
    return 0
  fi
  # shellcheck disable=SC2086
  $FB_IPMI raw 0x0e 0x65 1 0 >/dev/null 2>&1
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
  is_uint "$FB_HUANANZHI_GROUP" || { warn "huananzhi-bmc: invalid FB_HUANANZHI_GROUP='$FB_HUANANZHI_GROUP'"; return 1; }
  return 0
}

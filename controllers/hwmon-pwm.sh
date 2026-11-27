#!/usr/bin/env bash
# Controller: Standard motherboard Linux hwmon/PWM fan controllers (nct6775, it87, etc.).
#
# Drives PWM fan headers exposed under /sys/class/hwmon/hwmon*/pwm* by common
# motherboard Super-I/O and fan controller drivers:
#   - Nuvoton:  nct6775, nct6776, nct6779, nct6791..nct6798, nct6683, nct6687
#   - ITE:      it87, it8603, it8620, it8628, it8655, it8665, it8686, it8688, it8728
#   - Fintek / Winbond / Vendor EC / USB hubs:
#               f71882fg, w83627ehf, asus-ec-sensors, dell_smm, gigabyte_waterforce,
#               corsaircpro, nzxt_smart2, aquacomputer_d5next, etc.
#
# Channels are addressed by CHIP NAME + PWM NAME (e.g. "nct6798:pwm4"), NOT by
# volatile hwmonN numbers, so kernel probe-order changes across reboots can
# never hit the wrong fan header.
#
# Settings:
#   FB_HWMON_CHANNELS       space-separated pinned channels: "chip:pwmN" (or "chip#2:pwmN")
#                           e.g. "nct6798:pwm4 nct6798:pwm5" or "it8620:pwm3"
#   FB_HWMON_PROTECTED      space-separated channels HARD-REFUSED (e.g. CPU fan / water pump:
#                           "nct6798:pwm2"). Safety guard against accidental overwrites.
#   FB_HWMON_ENABLE_MANUAL  value written to pwmN_enable for manual control (default 1)
#   FB_HWMON_ENABLE_AUTO    value written to pwmN_enable to restore BIOS auto:
#                           "auto" (default: 5 = SmartFan IV on Nuvoton nct66*/nct67*,
#                           2 = automatic on it87 and generic chips) or an explicit integer
#   FB_HWMON_MIN_PWM        minimum raw 0..255 PWM value (default 0)
#   FB_HWMON_MODPROBE       optional kernel module + args to load if chip is missing
#                           (e.g. "nct6775" or "it87 force_id=0x8620")
#   FB_HWMON_SYSFS          sysfs root (default /sys/class/hwmon; overridable for tests)

FB_HWMON_CHANNELS=${FB_HWMON_CHANNELS:-}
FB_HWMON_PROTECTED=${FB_HWMON_PROTECTED:-}
FB_HWMON_ENABLE_MANUAL=${FB_HWMON_ENABLE_MANUAL:-1}
FB_HWMON_ENABLE_AUTO=${FB_HWMON_ENABLE_AUTO:-auto}
FB_HWMON_MIN_PWM=${FB_HWMON_MIN_PWM:-0}
FB_HWMON_MODPROBE=${FB_HWMON_MODPROBE:-}
FB_HWMON_SYSFS=${FB_HWMON_SYSFS:-/sys/class/hwmon}
_HWMON_PROBED=0

controller_name() { echo "hwmon-pwm"; }

controller_summary() {
  echo "Linux hwmon PWM: channels=[${FB_HWMON_CHANNELS:-NONE}] protected=[${FB_HWMON_PROTECTED:-none}]"
}

_hwmon_is_protected() {
  local spec=$1 p
  for p in ${FB_HWMON_PROTECTED:-}; do
    [ "$spec" = "$p" ] && return 0
  done
  return 1
}

# Resolve "chip:pwmN" (or "chip#k:pwmN" for k-th instance of identical chips,
# or direct "/sys/.../pwmN") to the full sysfs path of the pwm file.
_hwmon_resolve_channel() {
  local spec=$1 chip_part chip want_idx=1 seen=0 pwm dir name
  if [[ "$spec" == /* ]]; then
    [ -e "$spec" ] && { printf '%s\n' "$spec"; return 0; }
    return 1
  fi
  case "$spec" in
    *:*) ;;
    *) return 1 ;;
  esac
  chip_part=${spec%%:*}
  pwm=${spec#*:}
  if [[ "$chip_part" == *#* ]]; then
    chip=${chip_part%%#*}
    want_idx=${chip_part#*#}
    is_uint "$want_idx" || return 1
  else
    chip=$chip_part
  fi

  for dir in "$FB_HWMON_SYSFS"/hwmon*; do
    [ -r "$dir/name" ] || continue
    read -r name < "$dir/name" 2>/dev/null || continue
    if [ "$name" = "$chip" ]; then
      seen=$((seen+1))
      if [ "$seen" = "$want_idx" ]; then
        [ -e "$dir/$pwm" ] && { printf '%s\n' "$dir/$pwm"; return 0; }
        return 1
      fi
    fi
  done
  return 1
}

_hwmon_try_modprobe() {
  [ "$_HWMON_PROBED" = 0 ] && [ -n "${FB_HWMON_MODPROBE:-}" ] || return 1
  # Never mutate kernel modules during read-only inspection or dry runs.
  [ "${DRY:-0}" = 1 ] || [ "${FB_READONLY:-0}" = 1 ] && return 1
  _HWMON_PROBED=1
  if command -v modprobe >/dev/null 2>&1; then
    # shellcheck disable=SC2086
    modprobe $FB_HWMON_MODPROBE >/dev/null 2>&1 && sleep 1 && return 0
  fi
  return 1
}

_hwmon_auto_enable_for() {
  # Determine the right pwmN_enable value to restore BIOS auto control.
  # Nuvoton nct66xx/nct67xx chips (ASUS/MSI/ASRock desktop boards) use 5 = SmartFan IV
  # (2 is Thermal Cruise, which uses target_temp=0 and can lock fans).
  local path=$1 dir chip
  if [ "$FB_HWMON_ENABLE_AUTO" != "auto" ]; then
    echo "$FB_HWMON_ENABLE_AUTO"
    return 0
  fi
  dir=$(dirname "$path")
  chip=$(cat "$dir/name" 2>/dev/null || echo "")
  case "$chip" in
    nct67*|nct66*)
      echo "5"
      ;;
    *)
      echo "2"
      ;;
  esac
}

# Hard safety & config policy checks (never depend on sysfs availability).
_hwmon_check_policy() {
  local spec
  if [ -z "${FB_HWMON_CHANNELS:-}" ]; then
    warn "hwmon-pwm: FB_HWMON_CHANNELS is empty — pin your GPU fan header(s) (e.g. FB_HWMON_CHANNELS=\"nct6798:pwm4\") or run 'gpu-fan-bridge --setup'"
    return 1
  fi
  is_uint "$FB_HWMON_MIN_PWM" && [ "$FB_HWMON_MIN_PWM" -le 255 ] || {
    warn "hwmon-pwm: invalid FB_HWMON_MIN_PWM='$FB_HWMON_MIN_PWM' (must be 0..255)"
    return 1
  }
  for spec in $FB_HWMON_CHANNELS; do
    if _hwmon_is_protected "$spec"; then
      warn "hwmon-pwm: REFUSING to drive '${spec}' — it is listed in FB_HWMON_PROTECTED (${FB_HWMON_PROTECTED})"
      return 1
    fi
  done
  return 0
}

_hwmon_validate_channels() {
  local spec path
  _hwmon_check_policy || return 1
  for spec in $FB_HWMON_CHANNELS; do
    if ! path=$(_hwmon_resolve_channel "$spec"); then
      if _hwmon_try_modprobe && path=$(_hwmon_resolve_channel "$spec"); then
        :
      else
        warn "hwmon-pwm: cannot resolve channel '${spec}' under ${FB_HWMON_SYSFS} (is the Super-I/O kernel module loaded?)"
        return 1
      fi
    fi
    # Read-only commands (--check, --status, --dry) must work for non-root users
    # without requiring write access to /sys/class/hwmon.
    if [ "${DRY:-0}" != 1 ] && [ "${FB_READONLY:-0}" != 1 ] && [ ! -w "$path" ]; then
      warn "hwmon-pwm: '${path}' is not writable (run as root or check permissions)"
      return 1
    fi
  done
  return 0
}

_hwmon_duty_to_raw() {
  local duty=$1 raw
  if [ "$duty" -ge 100 ]; then
    raw=255
  elif [ "$duty" -le 0 ]; then
    raw=0
  else
    raw=$(( (duty * 255 + 50) / 100 ))
  fi
  [ "$raw" -lt "$FB_HWMON_MIN_PWM" ] && raw=$FB_HWMON_MIN_PWM
  [ "$raw" -gt 255 ] && raw=255
  echo "$raw"
}

controller_set_duty() {    # $1 = duty percent (0..100); rc 0 on success
  local duty=$1 raw spec path en_path rc=0
  is_pct "$duty" || { warn "hwmon-pwm: invalid duty '$duty'"; return 1; }
  # Always enforce hard safety policy (protected headers, non-empty list) before writing,
  # but DO NOT abort all headers if one channel is missing/unwritable — keep driving
  # every healthy channel so fail-safe 100% still reaches working fans.
  _hwmon_check_policy || return 1
  raw=$(_hwmon_duty_to_raw "$duty")

  for spec in $FB_HWMON_CHANNELS; do
    if ! path=$(_hwmon_resolve_channel "$spec"); then
      if _hwmon_try_modprobe && path=$(_hwmon_resolve_channel "$spec"); then
        :
      else
        warn "hwmon-pwm: cannot resolve channel '${spec}' under ${FB_HWMON_SYSFS} (skipping, continuing remaining channels)"
        rc=1
        continue
      fi
    fi
    en_path="${path}_enable"
    if [ "${DRY:-0}" = 1 ]; then
      [ -e "$en_path" ] && log "[DRY] echo ${FB_HWMON_ENABLE_MANUAL} > ${en_path} (${spec})"
      log "[DRY] echo ${raw} > ${path} (${spec}, ${duty}%)"
      continue
    fi
    if [ ! -w "$path" ]; then
      warn "hwmon-pwm: '${path}' is not writable (skipping, continuing remaining channels)"
      rc=1
      continue
    fi
    if [ -w "$en_path" ]; then
      echo "$FB_HWMON_ENABLE_MANUAL" > "$en_path" 2>/dev/null || {
        warn "hwmon-pwm: failed setting manual mode on ${en_path}"
        rc=1
        continue
      }
    fi
    echo "$raw" > "$path" 2>/dev/null || {
      warn "hwmon-pwm: failed writing ${raw} to ${path}"
      rc=1
    }
  done
  return "$rc"
}

controller_restore_auto() {
  local spec path en_path auto_val rc=0
  [ -n "${FB_HWMON_CHANNELS:-}" ] || return 1
  for spec in $FB_HWMON_CHANNELS; do
    if _hwmon_is_protected "$spec"; then
      continue
    fi
    path=$(_hwmon_resolve_channel "$spec") || { rc=1; continue; }
    en_path="${path}_enable"
    auto_val=$(_hwmon_auto_enable_for "$path")
    if [ "${DRY:-0}" = 1 ]; then
      log "[DRY] echo ${auto_val} > ${en_path} (${spec})"
      continue
    fi
    if [ -w "$en_path" ]; then
      echo "$auto_val" > "$en_path" 2>/dev/null || rc=1
    else
      warn "hwmon-pwm: no writable ${en_path} for ${spec}"
      rc=1
    fi
  done
  return "$rc"
}

controller_read_rpms() {
  local spec path dir chip f fan_name rpm pwm_file pval pen pct
  local seen_dirs=""
  for spec in ${FB_HWMON_CHANNELS:-}; do
    path=$(_hwmon_resolve_channel "$spec") || continue
    dir=$(dirname "$path")
    case " $seen_dirs " in
      *" $dir "*) continue ;;
    esac
    seen_dirs="$seen_dirs $dir"
    chip=$(cat "$dir/name" 2>/dev/null || basename "$dir")
    for f in "$dir"/fan*_input; do
      [ -r "$f" ] || continue
      fan_name=$(basename "$f" _input)
      rpm=$(cat "$f" 2>/dev/null || echo "?")
      printf '%s:%-6s = %s RPM\n' "$chip" "$fan_name" "$rpm"
    done
    for pwm_file in "$dir"/pwm[0-9] "$dir"/pwm[0-9][0-9]; do
      [ -r "$pwm_file" ] || continue
      pval=$(cat "$pwm_file" 2>/dev/null || echo "?")
      pen=$(cat "${pwm_file}_enable" 2>/dev/null || echo "?")
      if is_uint "$pval"; then
        pct=$(( (pval * 100 + 127) / 255 ))
      else
        pct="?"
      fi
      printf '%s:%-6s = %s/255 (%s%%) enable=%s\n' "$chip" "$(basename "$pwm_file")" "$pval" "$pct" "$pen"
    done
  done
  return 0
}

controller_check() {
  _hwmon_validate_channels
}

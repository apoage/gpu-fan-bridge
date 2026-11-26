#!/usr/bin/env bash
# Sensor: Combined multi-sensor (NVIDIA + Huawei Atlas + optional CPU/hwmon).
#
# Reads every sensor listed in FB_MULTI_SENSORS and returns the hottest value.
# Useful for mixed accelerator servers (e.g. NVIDIA + Huawei Atlas in one box)
# or when case fans must cool both GPU and CPU (max(GPU, CPU)).
#
# Settings:
#   FB_MULTI_SENSORS    space-separated list: nvidia, atlas, hwmon (default "nvidia atlas")
#   FB_HWMON_TEMP_CHANS space-separated chip:tempN (e.g. "k10temp:temp1 coretemp:temp1"),
#                       label match "chip:label=Package_id_0" (underscores match spaces),
#                       or direct sysfs paths (/sys/class/hwmon/hwmon0/temp1_input)
#   FB_HWMON_TEMP_OFFSET integer offset added to hwmon temp in C (default 0; e.g. -10 if
#                        CPU runs hotter than GPU curve targets)
#   FB_HWMON_SYSFS      override /sys/class/hwmon root for testing

FB_MULTI_SENSORS=${FB_MULTI_SENSORS:-nvidia atlas}
FB_HWMON_TEMP_CHANS=${FB_HWMON_TEMP_CHANS:-}
FB_HWMON_TEMP_OFFSET=${FB_HWMON_TEMP_OFFSET:-0}
FB_HWMON_SYSFS=${FB_HWMON_SYSFS:-/sys/class/hwmon}

_multi_read_hwmon_temp() {
  local spec chip chan want_lbl dir name tf lbl f raw c ok=0 bad=0 max=""
  local off=${FB_HWMON_TEMP_OFFSET:-0}
  [ -n "${FB_HWMON_TEMP_CHANS:-}" ] || return 1

  for spec in $FB_HWMON_TEMP_CHANS; do
    f=""
    if [[ "$spec" == /* ]]; then
      f="$spec"
    elif [[ "$spec" == *:* ]]; then
      chip=${spec%%:*}
      chan=${spec#*:}
      if [[ "$chan" == label=* ]]; then
        want_lbl=${chan#label=}
        want_lbl=${want_lbl//_/ }
        for dir in "$FB_HWMON_SYSFS"/hwmon*; do
          [ -r "$dir/name" ] || continue
          read -r name < "$dir/name" 2>/dev/null || continue
          [ "$name" = "$chip" ] || continue
          for tf in "$dir"/temp*_input; do
            [ -r "${tf%_input}_label" ] || continue
            read -r lbl < "${tf%_input}_label" 2>/dev/null || continue
            if [ "$lbl" = "$want_lbl" ]; then
              f="$tf"
              break 2
            fi
          done
        done
      else
        [[ "$chan" == *_input ]] || chan="${chan}_input"
        for dir in "$FB_HWMON_SYSFS"/hwmon*; do
          [ -r "$dir/name" ] || continue
          read -r name < "$dir/name" 2>/dev/null || continue
          if [ "$name" = "$chip" ] && [ -r "$dir/$chan" ]; then
            f="$dir/$chan"
            break
          fi
        done
      fi
    fi
    if [ -n "$f" ] && [ -r "$f" ]; then
      read -r raw < "$f" 2>/dev/null || raw=""
      if is_uint "$raw"; then
        # Linux hwmon temp*_input is in millidegrees Celsius
        c=$(( raw / 1000 + off ))
        [ "$c" -lt 0 ] && c=0
        ok=$((ok+1))
        if [ -z "$max" ] || [ "$c" -gt "$max" ]; then max=$c; fi
      else
        bad=$((bad+1))
      fi
    else
      bad=$((bad+1))
    fi
  done

  [ "$ok" -ge 1 ] || return 1
  echo "$max"
  [ "$bad" = 0 ] || return 2
}

sensor_name() { echo "multi(${FB_MULTI_SENSORS})"; }

sensor_read_temp() {
  if [ -n "${FB_TEST_TEMP:-}" ]; then
    is_uint "$FB_TEST_TEMP" || return 1
    echo "$FB_TEST_TEMP"; return 0
  fi

  local s t rc max="" ok=0 partial=0 failed=0
  local root="${FB_ROOT:-$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)}"

  for s in $FB_MULTI_SENSORS; do
    t=""; rc=0
    case "$s" in
      hwmon)
        t=$(_multi_read_hwmon_temp) || rc=$?
        ;;
      nvidia|atlas)
        if [ -r "$root/sensors/${s}.sh" ]; then
          # Run in subshell so sensor_read_temp doesn't overwrite our own function
          t=$(
            # shellcheck disable=SC1090
            . "$root/sensors/${s}.sh"
            sensor_read_temp
          ) || rc=$?
        else
          rc=1
        fi
        ;;
      *)
        warn "multi sensor: unknown sub-sensor '$s'"
        rc=1
        ;;
    esac

    if [ "$rc" -le 2 ] && is_uint "$t"; then
      ok=$((ok+1))
      [ "$rc" = 2 ] && partial=1
      if [ -z "$max" ] || [ "$t" -gt "$max" ]; then max=$t; fi
    else
      failed=$((failed+1))
    fi
  done

  [ "$ok" -ge 1 ] || return 1
  echo "$max"
  if [ "$partial" = 1 ] || [ "$failed" -ge 1 ]; then
    return 2
  fi
  return 0
}

sensor_check() {
  local s rc=0
  local root="${FB_ROOT:-$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)}"
  for s in $FB_MULTI_SENSORS; do
    case "$s" in
      hwmon)
        if [ -z "${FB_HWMON_TEMP_CHANS:-}" ]; then
          warn "multi sensor: 'hwmon' listed in FB_MULTI_SENSORS but FB_HWMON_TEMP_CHANS is empty"
          rc=1
        fi
        ;;
      nvidia|atlas)
        (
          # shellcheck disable=SC1090
          . "$root/sensors/${s}.sh"
          sensor_check
        ) || rc=1
        ;;
      *)
        warn "multi sensor: unknown sub-sensor '$s'"
        rc=1
        ;;
    esac
  done
  return "$rc"
}

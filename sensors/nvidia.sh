#!/usr/bin/env bash
# Sensor: NVIDIA GPUs via nvidia-smi (all cards or selected indices/UUIDs).
#
# Reads every visible NVIDIA GPU and returns the hottest die temperature.
# Detects partial blindness: if some GPUs return valid temperatures and another
# GPU fails or returns non-numeric output (e.g. [N/A] / fallen off bus), prints
# the hottest readable temp and returns rc 2 so the daemon escalates safely.
#
# Settings:
#   FB_NVIDIA_SMI    nvidia-smi command             (default "timeout 10 nvidia-smi")
#   FB_NVIDIA_GPUS   optional -i filter (e.g. "0,1" or GPU UUIDs; empty = all GPUs)

FB_NVIDIA_SMI=${FB_NVIDIA_SMI:-timeout 10 nvidia-smi}
FB_NVIDIA_GPUS=${FB_NVIDIA_GPUS:-}

sensor_name() {
  if [ -n "${FB_NVIDIA_GPUS:-}" ]; then
    echo "nvidia-smi(${FB_NVIDIA_GPUS})"
  else
    echo "nvidia-smi"
  fi
}

sensor_read_temp() {    # echoes hottest GPU temp (C); rc 0 clean | 2 partial | 1 fail
  if [ -n "${FB_TEST_TEMP:-}" ]; then
    is_uint "$FB_TEST_TEMP" || return 1
    echo "$FB_TEST_TEMP"; return 0
  fi

  local out rc=0 line val max="" ok=0 bad=0

  if [ -n "${FB_NVIDIA_GPUS:-}" ]; then
    # shellcheck disable=SC2086
    out=$($FB_NVIDIA_SMI -i "$FB_NVIDIA_GPUS" --query-gpu=temperature.gpu --format=csv,noheader,nounits 2>/dev/null) || rc=$?
  else
    # shellcheck disable=SC2086
    out=$($FB_NVIDIA_SMI --query-gpu=temperature.gpu --format=csv,noheader,nounits 2>/dev/null) || rc=$?
  fi

  while IFS= read -r line; do
    # Trim leading/trailing whitespace and CR
    val=${line//$'\r'/}
    val=${val#"${val%%[![:space:]]*}"}
    val=${val%"${val##*[![:space:]]}"}
    [ -z "$val" ] && continue
    if is_uint "$val"; then
      ok=$((ok+1))
      if [ -z "$max" ] || [ "$val" -gt "$max" ]; then max=$val; fi
    else
      bad=$((bad+1))
    fi
  done <<<"$out"

  [ "$ok" -ge 1 ] || return 1
  echo "$max"
  if [ "$bad" -ge 1 ] || [ "$rc" -ne 0 ]; then
    return 2
  fi
  return 0
}

sensor_check() {
  check_cmd_available "$FB_NVIDIA_SMI" "sensor '$(sensor_name)'"
}

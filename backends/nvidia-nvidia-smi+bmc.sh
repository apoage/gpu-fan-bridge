#!/usr/bin/env bash
# Backend: NVIDIA GPUs via nvidia-smi -> motherboard BMC fans via ipmitool.
#
# Legacy combined backend kept for backwards compatibility with existing configs.
# New setups can also use FB_SENSOR="nvidia" + FB_CONTROLLER=...
#
# Settings:
#   FB_NVIDIA_SMI    nvidia-smi command                 (default "timeout 10 nvidia-smi")
#   FB_NVIDIA_GPUS   optional -i filter                 (default empty = all GPUs)
#   FB_IPMI          ipmitool command                   (default "timeout 10 ipmitool")
#   FB_RAW_SET_DUTY  printf-format raw command; %s=duty (default Huananzhi group 0)
#   FB_RAW_AUTO_CMD  optional raw command for auto mode (default Huananzhi auto)

FB_NVIDIA_SMI=${FB_NVIDIA_SMI:-timeout 10 nvidia-smi}
FB_NVIDIA_GPUS=${FB_NVIDIA_GPUS:-}
FB_IPMI=${FB_IPMI:-timeout 10 ipmitool}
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

backend_name() { echo "nvidia-nvidia-smi + ipmitool"; }

backend_read_temp() {   # echoes the hottest GPU temp (C); rc 0 | 2 partial | 1 fail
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

backend_set_duty() {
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
  check_cmd_available "$FB_NVIDIA_SMI" "backend '$(backend_name)'" || return 1
  check_cmd_available "$FB_IPMI"       "backend '$(backend_name)'" || return 1
  return 0
}

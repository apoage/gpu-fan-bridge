#!/usr/bin/env bash
# Backend: NVIDIA GPUs via nvidia-smi -> motherboard BMC fans via ipmitool.
#
# Use this when the GPUs are passive (no fans of their own) and their heat is
# removed by chassis fans run by a BMC. For GPUs that have their own fans, see
# docs/roadmap.md (that backend is not written yet).
#
# STATUS: PORTED, NOT RE-TESTED. The temperature read below is the line that
# ran on real hardware in the older gpu-fan-control script (a multi-GPU mining
# board, 2026-10/11). It has NOT been run since being moved into this repo:
# the machine it ran on no longer has NVIDIA cards. Dry-run it first
# (FB_DRY=1) and confirm the temperature it prints before you let it write.
#
# Requirements: nvidia-smi on PATH, ipmitool on PATH, root (for the raw write).
#
# Settings:
#   FB_NVIDIA_SMI    nvidia-smi command                 (default "timeout 10 nvidia-smi")
#   FB_IPMI          ipmitool command                   (default "timeout 10 ipmitool")
#   FB_RAW_SET_DUTY  printf-format raw command; %s=duty (default Huananzhi group 0)

FB_NVIDIA_SMI=${FB_NVIDIA_SMI:-timeout 10 nvidia-smi}
FB_IPMI=${FB_IPMI:-timeout 10 ipmitool}
FB_RAW_SET_DUTY=${FB_RAW_SET_DUTY:-raw 0x0e 0x65 0 %s}

backend_name() { echo "nvidia-nvidia-smi + ipmitool"; }

backend_read_temp() {   # echoes the hottest GPU temp (C); rc 0 | 1
  if [ -n "${FB_TEST_TEMP:-}" ]; then
    is_uint "$FB_TEST_TEMP" || return 1
    echo "$FB_TEST_TEMP"; return 0
  fi
  # This is the older script's line, unchanged apart from the command variable
  # and a timeout: it follows the HOTTEST card (an earlier revision read only
  # -i 0 and so ignored every other GPU in the box).
  local T
  T=$($FB_NVIDIA_SMI --query-gpu=temperature.gpu --format=csv,noheader,nounits 2>/dev/null | sort -n | tail -1)
  is_uint "$T" || return 1
  echo "$T"
}

backend_set_duty() {
  if [ "$DRY" = 1 ]; then log "[DRY] $FB_IPMI $(printf "$FB_RAW_SET_DUTY" "$1")"; return 0; fi
  # shellcheck disable=SC2086
  $FB_IPMI $(printf "$FB_RAW_SET_DUTY" "$1") >/dev/null 2>&1
}

backend_check() {
  command -v ${FB_NVIDIA_SMI##* } >/dev/null 2>&1 || { warn "backend '$(backend_name)': '${FB_NVIDIA_SMI##* }' not found"; return 1; }
  command -v ${FB_IPMI##* } >/dev/null 2>&1 || { warn "backend '$(backend_name)': '${FB_IPMI##* }' not found"; return 1; }
  return 0
}

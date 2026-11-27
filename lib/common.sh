#!/usr/bin/env bash
# gpu-fan-bridge — shared helper functions for CLI, sensors, controllers, and loop.

# shellcheck disable=SC2034
FB_VERSION="0.2.0"

is_uint() {
  case "${1:-}" in
    ''|*[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

is_udec() {
  # Unsigned integer or decimal (e.g. 5, 0.05, 1.5) for sleep intervals.
  case "${1:-}" in
    ''|.|*[!0-9.]*|*.*.*) return 1 ;;
    *) return 0 ;;
  esac
}

is_pct() {
  is_uint "${1:-}" && [ "$1" -le 100 ]
}

# Extract the actual binary name from a command string that may start with
# wrappers like "timeout 10", "sudo", or VAR=val assignments.
extract_cmd_bin() {
  local tok skip_next=0
  for tok in $1; do
    if [ "$skip_next" = 1 ]; then
      skip_next=0
      continue
    fi
    case "$tok" in
      timeout)
        skip_next=1
        continue
        ;;
      sudo|env)
        continue
        ;;
      *=*)
        continue
        ;;
      -*)
        continue
        ;;
      *)
        printf '%s\n' "$tok"
        return 0
        ;;
    esac
  done
  return 1
}

# Check that both any leading wrapper (e.g. timeout) and the target binary exist.
check_cmd_available() {
  local cmd_str=$1 label=${2:-command} bin first
  first=${cmd_str%% *}
  if [ "$first" = "timeout" ] && ! command -v timeout >/dev/null 2>&1; then
    warn "${label}: 'timeout' not found (install coreutils or remove timeout from command)"
    return 1
  fi
  bin=$(extract_cmd_bin "$cmd_str") || {
    warn "${label}: empty command"
    return 1
  }
  if ! command -v "$bin" >/dev/null 2>&1; then
    warn "${label}: '${bin}' not found on PATH"
    return 1
  fi
  return 0
}

# Validate all numeric and enum control settings before running or in --check.
# Expects warn() to be defined by caller.
validate_control_settings() {
  local interval=${FB_INTERVAL:-5}
  local hyst=${FB_HYST:-3}
  local fail_limit=${FB_FAIL_LIMIT:-3}
  local failduty=${FB_FAILDUTY:-100}
  local floor=${FB_FLOOR:-0}
  local reassert=${FB_REASSERT:-12}
  local on_exit=${FB_ON_EXIT:-keep}

  is_udec "$interval" || { warn "invalid FB_INTERVAL='$interval'"; return 1; }
  is_uint "$hyst"     || { warn "invalid FB_HYST='$hyst'"; return 1; }
  if ! is_uint "$fail_limit" || [ "$fail_limit" -lt 1 ]; then
    warn "invalid FB_FAIL_LIMIT='$fail_limit' (must be >= 1)"
    return 1
  fi
  is_pct  "$failduty" || { warn "invalid FB_FAILDUTY='$failduty' (must be 0..100)"; return 1; }
  is_pct  "$floor"    || { warn "invalid FB_FLOOR='$floor' (must be 0..100)"; return 1; }
  is_uint "$reassert" || { warn "invalid FB_REASSERT='$reassert'"; return 1; }
  case "$on_exit" in
    keep|auto|failsafe) ;;
    *) warn "invalid FB_ON_EXIT='$on_exit' (must be keep, auto, or failsafe)"; return 1 ;;
  esac
  return 0
}

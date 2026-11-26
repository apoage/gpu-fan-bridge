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

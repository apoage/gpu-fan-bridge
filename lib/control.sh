#!/usr/bin/env bash
# gpu-fan-bridge — control loop. Hardware-independent.
#
# This file makes the CONTROL DECISIONS ONLY. It knows nothing about how to
# read a temperature or write a fan speed: those live in sensors/ + controllers/
# (or legacy backends/) and are selected by config. Every rule below exists
# because of something that went wrong on real hardware; the reason is noted
# beside each one.
#
# Contract with the backend (loaded by bin/gpu-fan-bridge before this file):
#   backend_read_temp     echoes a temperature in C. rc 0 = clean, rc 2 = a
#                         temperature was served but a device is partially
#                         blind, anything else = total read failure.
#   backend_set_duty D    writes duty D (percent 0..100). rc 0 = it worked.
#   backend_restore_auto  (optional) returns fans to BMC/BIOS automatic control.
set -u

TAG=${FB_TAG:-gpu-fan-bridge}

log()  { logger -t "$TAG" -p daemon.info "$*" 2>/dev/null || true; echo "$TAG: $*"; }
warn() { logger -t "$TAG" -p daemon.err  "$*" 2>/dev/null || true; echo "$TAG: $*" >&2; }

if [ -r "${FB_LIB_DIR:-}/common.sh" ]; then
  # shellcheck disable=SC1091
  . "$FB_LIB_DIR/common.sh"
else
  is_uint() { case "${1:-}" in ''|*[!0-9]*) return 1;; *) return 0;; esac; }
  is_udec() { case "${1:-}" in ''|.|*[!0-9.]*|*.*.*) return 1;; *) return 0;; esac; }
  is_pct()  { is_uint "${1:-}" && [ "$1" -le 100 ]; }
fi

# --- settings ---------------------------------------------------------------
# Each FB_* comes from CLI flags, the environment, the config file, or default.
# bin/gpu-fan-bridge saved CLI/env overrides into _SAVED_* before sourcing the
# config; restore them here as well in case control.sh was sourced directly.
for _v in INTERVAL HYST FAIL_LIMIT FAILDUTY FLOOR DRY STATE REASSERT ONCE CURVE ON_EXIT; do
  _s="_SAVED_$_v"
  if [ -n "${!_s+x}" ]; then
    printf -v "FB_$_v" '%s' "${!_s}"
  fi
done

INTERVAL=${FB_INTERVAL:-5}          # seconds between evaluations
HYST=${FB_HYST:-3}                  # deg C below a band edge before stepping down
FAIL_LIMIT=${FB_FAIL_LIMIT:-3}      # consecutive bad reads before fail-safe
FAILDUTY=${FB_FAILDUTY:-100}        # duty while blind
FLOOR=${FB_FLOOR:-0}                # never go below this duty (0 = off)
# shellcheck disable=SC2034
DRY=${FB_DRY:-0}                    # 1 = log writes instead of doing them
STATE=${FB_STATE:-/run/gpu-fan-bridge.state}
REASSERT=${FB_REASSERT:-12}         # re-write the duty every N good ticks (0 = disable)
ONCE=${FB_ONCE:-0}
ON_EXIT=${FB_ON_EXIT:-keep}         # keep | auto | failsafe

# Validate numeric and enum settings before touching hardware.
if declare -F validate_control_settings >/dev/null 2>&1; then
  validate_control_settings || exit 2
else
  is_udec "$INTERVAL" || { warn "invalid FB_INTERVAL='$INTERVAL'"; exit 2; }
  is_uint "$HYST"     || { warn "invalid FB_HYST='$HYST'"; exit 2; }
  is_uint "$FAIL_LIMIT" && [ "$FAIL_LIMIT" -ge 1 ] || { warn "invalid FB_FAIL_LIMIT='$FAIL_LIMIT' (must be >= 1)"; exit 2; }
  is_pct  "$FAILDUTY" || { warn "invalid FB_FAILDUTY='$FAILDUTY' (must be 0..100)"; exit 2; }
  is_pct  "$FLOOR"    || { warn "invalid FB_FLOOR='$FLOOR' (must be 0..100)"; exit 2; }
  is_uint "$REASSERT" || { warn "invalid FB_REASSERT='$REASSERT'"; exit 2; }
  case "$ON_EXIT" in
    keep|auto|failsafe) ;;
    *) warn "invalid FB_ON_EXIT='$ON_EXIT' (must be keep, auto, or failsafe)"; exit 2 ;;
  esac
fi

CURVE=${FB_CURVE:-"55:35 65:55 70:70 :85"}

# The curve code lives in its own file so --check and TUI can share it.
# shellcheck disable=SC1091
. "$FB_LIB_DIR/curve.sh"

apply_floor() { [ "$1" -lt "$FLOOR" ] && echo "$FLOOR" || echo "$1"; }

write_state() {
  [ -n "$STATE" ] && [ "$STATE" != "/dev/null" ] || return 0
  echo "$1" > "$STATE" 2>/dev/null || true
}

_on_exit() {
  local sig=$1
  trap - INT TERM
  case "$ON_EXIT" in
    auto)
      if declare -F backend_restore_auto >/dev/null 2>&1; then
        log "received $sig -> restoring fans to automatic mode (FB_ON_EXIT=auto)"
        backend_restore_auto || warn "failed to restore automatic fan control on exit"
      else
        warn "received $sig -> FB_ON_EXIT=auto requested, but backend has no restore_auto"
      fi
      ;;
    failsafe)
      log "received $sig -> setting fail-safe duty ${FAILDUTY}% on exit (FB_ON_EXIT=failsafe)"
      backend_set_duty "$FAILDUTY" || warn "failed to set fail-safe duty on exit"
      ;;
    keep)
      ;;
  esac
  exit 0
}

if [ "$ONCE" != 1 ]; then
  trap '_on_exit INT' INT
  trap '_on_exit TERM' TERM
fi

# --- main --------------------------------------------------------------------
# Refuse to run on a curve that does not parse: an empty or unordered curve
# makes every lookup return nothing, and a daemon that writes an empty duty
# is worse than one that does not start.
parse_curve || { warn "invalid curve '${CURVE}' - refusing to run"; exit 2; }

current=0
# Current duty survives restarts via the state file; anything not on the curve
# (fail-safe 100, 0, garbage) re-locks to a fresh evaluation on the next read.
[ -r "$STATE" ] && [ "$STATE" != "/dev/null" ] && read -r current < "$STATE" 2>/dev/null
is_uint "$current" || current=0

fails=0
first=1
ticks=0
write_failed=0

while :; do
  T=""; rc=0
  T=$(backend_read_temp) || rc=$?
  if [ "$rc" -le 2 ] && is_uint "$T"; then
    ticks=$((ticks+1))
    if [ "$rc" = 2 ]; then fails=$((fails+1)); else fails=0; fi

    if [ "$fails" -ge "$FAIL_LIMIT" ]; then
      # Escalate partial blindness rather than silently dropping the dark
      # device: one unreadable die on a card whose other die is fine means we
      # cannot see the hottest part.
      warn "partial sensor blindness ${fails}x consecutive -> fail-safe duty ${FAILDUTY}% (blind = max cooling)"
      if backend_set_duty "$FAILDUTY"; then
        current=$FAILDUTY; write_state "$current"; write_failed=0
      else
        write_failed=$((write_failed+1))
      fi
      if [ "$write_failed" = "$FAIL_LIMIT" ]; then
        warn "sensor partially blind AND cannot write fan duty for ${write_failed} ticks - fans are NOT under control"
      fi
      first=0; [ "$ONCE" = 1 ] && break; sleep "$INTERVAL"; continue
    fi

    target=$(curve_target "$T")
    # Off-curve duty: force a fresh WRITE this tick (0 < target always).
    band=$(band_of "$current"); [ "$band" = 0 ] && current=0
    edge=$(band_edge "$band")
    # Rise: immediately, to the curve's value.
    # Fall: only ONE band per step, and only once T is HYST below the lower
    # edge of the band we are in. band_edge is empty for the floor band (and
    # for a cold start), where there is nothing to step down to.
    if [ "$target" -gt "$current" ]; then new=$target
    elif [ -n "$edge" ] && [ "$T" -lt $((edge - HYST)) ]; then new=$(step_down "$current")
    else new=$current
    fi
    new=$(apply_floor "$new")

    reassert_due=0
    if [ "$REASSERT" -gt 0 ] && [ $((ticks % REASSERT)) = 0 ]; then
      reassert_due=1
    fi

    if [ "$new" != "$current" ] || [ "$first" = 1 ] || [ "$reassert_due" = 1 ]; then
      if backend_set_duty "$new"; then
        pnote=""; [ "$rc" = 2 ] && pnote=" (partial read)"
        log "max ${T} C${pnote}: duty ${current} -> ${new}% (curve '${CURVE}', hyst -${HYST} on step-down, floor ${FLOOR}%)"
        current=$new; write_state "$current"; write_failed=0
      else
        write_failed=$((write_failed+1))
        warn "fan duty write FAILED (max ${T} C, wanted ${new}%) - retrying next tick"
      fi
    fi
  else
    fails=$((fails+1))
    if [ "$fails" -ge "$FAIL_LIMIT" ]; then
      warn "temperature read failed ${fails}x consecutive -> fail-safe duty ${FAILDUTY}% (blind = max cooling)"
      # Re-assert EVERY tick while blind. A one-shot write dies to a controller
      # reset or a failed command and is then never retried.
      if backend_set_duty "$FAILDUTY"; then
        current=$FAILDUTY; write_state "$current"; write_failed=0
      else
        write_failed=$((write_failed+1))
      fi
    fi
  fi

  # If writes keep failing, say so loudly instead of failing in silence.
  if [ "$write_failed" = "$FAIL_LIMIT" ]; then
    if [ "$fails" -ge "$FAIL_LIMIT" ]; then
      warn "cannot read temperature AND cannot write fan duty for ${write_failed} ticks - fans are NOT under control"
    else
      warn "cannot write fan duty for ${write_failed} ticks - fans are NOT under control"
    fi
  fi

  first=0
  [ "$ONCE" = 1 ] && break
  sleep "$INTERVAL"
done

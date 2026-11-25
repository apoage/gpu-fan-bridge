#!/usr/bin/env bash
# gpu-fan-bridge — the fan curve: parsing and lookup.
#
# Shared by the control loop (lib/control.sh) and by `gpu-fan-bridge --check`,
# so that what --check says it would do is computed by the same code that does
# it. Requires: CURVE set, and the helpers warn() / is_uint() defined by the
# caller.
#
# A curve is a list of "upper-edge:duty" steps, ascending, e.g.
#     55:35 65:55 70:70 :85
# Read it as: up to 55 C -> 35%, up to 65 C -> 55%, up to 70 C -> 70%, and
# anything hotter -> 85%. A step written ":duty" has no upper edge and catches
# everything above the last edge.

# The curve is "upper edge of the band : duty", ascending. The last row may be
# ":duty" as the catch-all. Default = the curve tuned for passive dual-die
# accelerator cards; replace it in your config for other hardware.
CURVE=${FB_CURVE:-"55:35 65:55 70:70 :85"}

parse_curve() {   # sets EDGE[] and DUTY[] (1-indexed) and N; rc 1 on a bad curve
                   # CALLER MUST CHECK THE RETURN CODE: on failure EDGE/DUTY/N are
                   # unusable and every lookup below would return an empty duty.
  EDGE=(); DUTY=(); local i=0 k part prev=0
  for part in $CURVE; do
    i=$((i+1))
    EDGE[$i]=${part%%:*}; DUTY[$i]=${part##*:}
    is_uint "${DUTY[$i]}" || { warn "bad curve entry '$part': duty is not a number"; return 1; }
    # A catch-all row is written ":duty": its edge is the EMPTY string.
    case "${EDGE[$i]}" in
      "") ;;                                     # catch-all band
      *)  is_uint "${EDGE[$i]}" || { warn "bad curve entry '$part': edge is not a number or ':'"; return 1; };;
    esac
  done
  N=$i
  [ "$N" -ge 1 ] || { warn "curve is empty"; return 1; }
  for ((k=1;k<=N;k++)); do                      # edges must ascend
    [ -z "${EDGE[$k]}" ] && continue             # the catch-all has no edge
    [ "${EDGE[$k]}" -gt "$prev" ] || { warn "curve edges must ascend: $CURVE"; return 1; }
    prev=${EDGE[$k]}
  done
  return 0
}

curve_target() {   # duty for a fresh/rising evaluation at temperature $1
  local k
  for ((k=1;k<=N;k++)); do
    [ -z "${EDGE[$k]}" ] && { echo "${DUTY[$k]}"; return; }     # catch-all
    [ "$1" -le "${EDGE[$k]}" ] && { echo "${DUTY[$k]}"; return; }
  done
  echo "${DUTY[$N]}"
}

band_of() {        # index of the band a duty value sits in, or 0 if off-curve
  local k
  for ((k=1;k<=N;k++)); do [ "${DUTY[$k]}" = "$1" ] && { echo "$k"; return; }; done
  echo 0
}

band_edge() {      # the band-edge temperature that band index $1 steps down FROM
  # This is the LOWER edge of band $1 (= the upper edge of the band below it):
  # duty 55 covers 56..65 C and may only step down to 35 once T < 55 - HYST.
  # Band 1 has nothing below it, so it never steps down; return an empty
  # string for it and for "no band" (0).
  [ "$1" -ge 2 ] && [ "$1" -le "$N" ] || { echo ""; return; }
  echo "${EDGE[$(( $1 - 1 ))]}"
}

step_down() {      # one band per transition, never a cliff
  local k
  k=$(band_of "$1")
  [ "$k" -le 1 ] && { echo "$1"; return; }       # floor band: never steps down further
  echo "${DUTY[$((k-1))]}"
}

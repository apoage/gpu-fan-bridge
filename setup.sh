#!/usr/bin/env bash
# Launch the gpu-fan-bridge interactive TUI setup, fan-pinning wizard & installer.
set -u
ROOT=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
exec "$ROOT/bin/gpu-fan-bridge-setup" "$@"

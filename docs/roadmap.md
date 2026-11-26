# Roadmap

Status of features and hardware support. Implemented items are available now via
modular `FB_SENSOR` + `FB_CONTROLLER` configs and `sudo ./setup.sh`.

## Completed

- **ASRock Rack ROMED8-2T (AST2500 BMC)** (`controllers/asrock-romed8.sh`) —
  Two-step `0x3a 0xd8` (mode) + `0x3a 0xd6` (16-byte hex duty) with per-header
  pinning (`FB_ASROCK_FANS`), protected headers (`FB_ASROCK_PROTECTED_FANS`),
  hardware PWM floor, and `--restore-auto`.
- **Standard Motherboard Linux `hwmon` / PWM** (`controllers/hwmon-pwm.sh`) —
  Supports Nuvoton (`nct6775`/`nct6798`), ITE (`it87`/`it8620`), Fintek, Winbond,
  Dell, and USB controllers via reboot-safe `chip:pwmN` resolution, protected
  headers (CPU/water pump guard), RPM readback, and `--restore-auto`.
- **Generic IPMI Raw** (`controllers/ipmi-raw.sh`) —
  Supports optional manual-mode command, `{DEC}`/`{HEX}` templates, custom scale,
  and `--restore-auto` (Supermicro, Dell, Gigabyte, custom).
- **Combined Multi-Sensor** (`sensors/multi.sh`) —
  Follows hottest temperature across NVIDIA + Huawei Atlas + optional CPU `hwmon`.
- **Interactive TUI Setup, Fan-Pinning Wizard & Installer** (`setup.sh` / `bin/gpu-fan-bridge-setup`) —
  Auto-detects hardware, runs safe single-header pulse tests with before/after RPM
  deltas, protects CPU/pump headers, writes config, runs pre-flight checks, and
  installs/manages the systemd service.

## Future / Open Items

### 1. NVIDIA GPUs with their own fans (on-card fan control)

**Goal:** Control an active NVIDIA GPU's own shroud fans directly (for cards where
chassis fans aren't the target).

**What is needed:** A controller using NVML (`pynvml` / C helper) or `nvidia-settings`
(with `Coolbits`) tested on headless and desktop Linux setups.

### 2. Per-zone independent curves

**Goal:** Drive multiple independent fan zones with different curves from different
GPU subsets (e.g. front bank for GPUs 0–1, rear bank for GPUs 2–3).

**Workaround today:** Run two systemd template instances (`gpu-fan-bridge@zone1`,
`gpu-fan-bridge@zone2`) with separate `FB_STATE`, `FB_NVIDIA_GPUS`, and pinned
fan lists.

### 3. Active RPM stall / stopped-fan alarm in the daemon loop

**Goal:** Poll `controller_read_rpms` periodically inside the control loop and log a
critical alarm (or ramp healthy fans to 100%) if a pinned fan reports persistent
`0 RPM` while GPU temperature is rising.

### 4. ASRock Rack AST2600 native controller (`0x3a 0xd0`)

**Goal:** Dedicated controller preset for newer AST2600 ASRock Rack boards once
verified on physical hardware (today usable via `FB_CONTROLLER="ipmi-raw"`).

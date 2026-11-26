# gpu-fan-bridge

Drive chassis, BMC, and motherboard PWM fans from GPU / NPU temperature. A small,
zero-dependency Bash daemon + interactive TUI setup tool for machines where GPU heat
is removed by fans the card cannot control itself: passive accelerator cards (Huawei
Atlas 300I Duo, NVIDIA CMP 170HX, Tesla/A100/L40), server builds, and custom rigs.

It reads the hottest GPU/NPU temperature, maps it to a fan duty through a stepped
curve with hysteresis, and writes that duty to your pinned fan headers.

```text
  temperature (hottest GPU/NPU) ──▶ curve + hysteresis ──▶ duty ──▶ pinned fans
         │                                                             ▲
         └────────────── sensor blind/partial? ──── fail-safe: 100% ───┘
```

> [!WARNING]
> **NO WARRANTY — USE AT YOUR OWN RISK.**
> This software is provided **"AS IS"**, without warranty of any kind, express or
> implied (see [LICENSE](LICENSE)). **Fan control is a thermal safety system:**
> - Driving the wrong header can slow or stop a **CPU cooler or water-cooling pump**.
> - Sending wrong BMC/IPMI raw bytes can hit unrelated hardware registers.
> - This daemon **never** lowers GPU power limits or clocks — it only sets fan duty.
> - Hardware damage, overheating, thermal throttling, or data loss caused by
>   misconfiguration, driver failures, or stopped fans is solely your responsibility.
>
> Always run the interactive fan-pinning wizard (`sudo ./setup.sh`) or `--check` /
> `--dry` first, protect your CPU/pump headers, verify real RPMs under load, and
> keep hardware thermal shutdown enabled.

---

## Why it exists

A naive 5-line shell loop fails in real life in four ways:

| Problem | What a naive loop does | What `gpu-fan-bridge` does |
|---|---|---|
| Temp sits on a curve step | Fans audibly hunt up and down | Steps **up** immediately; steps **down** one band at a time only after cooling `FB_HYST` °C below the edge |
| Sensor read hangs or fails | Fans freeze at last duty or loop crashes | After `FB_FAIL_LIMIT` (default 3) bad reads, sets fans to `100%` and keeps re-asserting every tick until recovered |
| One die/GPU goes dark on a multi-chip box | Silently ignores the unreadable chip | Detects **partial blindness** (rc 2) and escalates to `100%` if it persists |
| BMC or Super-I/O resets to firmware default | Loop never writes again because duty didn't change | Periodically re-asserts duty every `FB_REASSERT` ticks (~60 s) |

---

## Supported Hardware

### Temperature Sensors (`sensors/`)

| Sensor (`FB_SENSOR`) | Hardware | Tool | Partial-blindness detection |
|---|---|---|---|
| `atlas` | **Huawei Atlas / Ascend NPUs** (e.g. Atlas 300I Duo / Ascend 310P3) | `npu-smi` | Yes (per-die; immune to `T_LM75A` trap) |
| `nvidia` | **NVIDIA GPUs** (passive or active, single or multi-GPU) | `nvidia-smi` | Yes (detects `[N/A]` / dropped GPU) |
| `multi` | **Mixed rigs** (NVIDIA + Huawei Atlas + optional CPU `hwmon` temp) | combined | Yes (escalates if any source fails) |

### Fan Controllers (`controllers/`)

| Controller (`FB_CONTROLLER`) | Motherboards / Hardware | Control method | Per-header pinning & CPU protection |
|---|---|---|---|
| `asrock-romed8` | **ASRock Rack ROMED8-2T / ROMED8-2T/BCM** (and compatible AST2500 BMC boards) | `ipmitool raw 0x3a 0xd8` (mode) + `0x3a 0xd6` (hex duty) | **Yes** (`FB_ASROCK_FANS="4 5 6"`, `FB_ASROCK_PROTECTED_FANS="1"`) |
| `huananzhi-bmc` | **Huananzhi H12D-8D** (AMI MegaRAC AST2500 BMC) | `ipmitool raw 0x0e 0x65 0 <pct>` (group FAN1–4) | Group-only on BMC (use `hwmon-pwm` + `it87` for `SYS_FAN0`) |
| `hwmon-pwm` | **Standard / desktop / workstation motherboards** (ASUS, MSI, Gigabyte, ASRock, Dell, USB hubs — Nuvoton `nct6775`/`nct6798`, ITE `it87`/`it8620`, Fintek `f71882fg`, `w83627ehf`, `dell_smm`, `corsaircpro`, etc.) | `/sys/class/hwmon` via **reboot-safe `chip:pwmN` names** | **Yes** (`FB_HWMON_CHANNELS`, `FB_HWMON_PROTECTED`) + live RPM readback |
| `ipmi-raw` | **Generic BMC / IPMI servers** (Supermicro, Dell PowerEdge, Gigabyte, custom) | User-supplied `ipmitool raw` templates (`{DEC}` / `{HEX}`) | Depends on board command |

Legacy combined backends (`FB_BACKEND="atlas-npu-smi+bmc"` and `FB_BACKEND="nvidia-nvidia-smi+bmc"`) remain fully supported for backwards compatibility.

---

## Requirements

- Linux with Bash 4+, `root` privileges (for IPMI/BMC, `/sys/class/hwmon`, and systemd)
- `npu-smi` (Huawei CANN) and/or `nvidia-smi` (NVIDIA driver)
- `ipmitool` for BMC controllers (`sudo apt install ipmitool`)
- `lm-sensors` / kernel Super-I/O driver (`nct6775`, `it87`, etc.) for `hwmon-pwm` motherboards
- Optional: `whiptail` or `dialog` for full-screen TUI dialogs (falls back automatically to a clean numbered terminal menu if absent — works great over SSH and IPMI SOL!)

---

## Quick Start (Interactive TUI — Recommended)

Clone the repository and launch the interactive TUI setup, fan-pinning wizard, and installer:

```bash
git clone https://github.com/apoage/gpu-fan-bridge.git
cd gpu-fan-bridge
sudo ./setup.sh
```

> Tip: pass `--plain` (`sudo ./setup.sh --plain`) if you prefer plain numbered menus over `whiptail`/`dialog`.

What the **Guided Setup Wizard** in `setup.sh` does:
1. **Detects your hardware** — motherboard model (DMI), NVIDIA GPUs, Huawei Atlas NPUs, BMC/IPMI, and Linux `hwmon` Super-I/O PWM chips.
2. **Helps you identify & pin the right GPU fan header(s)**:
   - Lets you mark **Protected headers** first (e.g. `FAN1` CPU fan on ROMED8-2T or `nct6798:pwm2` water pump on a desktop board) so neither the sweep nor the daemon can ever touch them.
   - Refuses or warns if GPUs are already hot (`>= 65 °C`).
   - Pulses candidate headers **one by one** for 5 seconds, prints a **Before → After RPM delta table** across all fan sensors, immediately restores the header, and asks whether to **Pin**, **Skip**, or **Protect** it.
   - Automatically restores fans on `Ctrl-C`.
3. **Configures sensor & fan curve** — presets for Atlas 300I Duo, NVIDIA passive / CMP 170HX, ASRock ROMED8-2T, Quiet workstation, or custom curves validated live.
4. **Writes `/etc/gpu-fan-bridge.conf`** (automatically backing up any previous config).
5. **Pre-flight tests (`--check`, `--status`, `--dry`)** before touching systemd.
6. **Installs & enables `gpu-fan-bridge.service`** directly from the TUI (and supports restarting, stopping + restoring Auto, and clean uninstall).

---

## Manual Install & CLI Usage

If you prefer not to use the TUI:

```bash
git clone https://github.com/apoage/gpu-fan-bridge.git
cd gpu-fan-bridge
sudo mkdir -p /usr/local/share/gpu-fan-bridge
sudo cp -r bin lib sensors controllers backends examples packaging /usr/local/share/gpu-fan-bridge/
sudo chmod +x /usr/local/share/gpu-fan-bridge/bin/gpu-fan-bridge /usr/local/share/gpu-fan-bridge/bin/gpu-fan-bridge-setup
sudo ln -sf /usr/local/share/gpu-fan-bridge/bin/gpu-fan-bridge /usr/local/sbin/gpu-fan-bridge
sudo ln -sf /usr/local/share/gpu-fan-bridge/bin/gpu-fan-bridge-setup /usr/local/sbin/gpu-fan-bridge-setup
```

Pick an example config closest to your hardware:

```bash
# ASRock Rack ROMED8-2T + NVIDIA GPUs:
sudo cp examples/asrock-romed8-2t-nvidia.conf /etc/gpu-fan-bridge.conf

# ASRock Rack ROMED8-2T + Huawei Atlas 300I Duo:
sudo cp examples/asrock-romed8-2t-atlas.conf /etc/gpu-fan-bridge.conf

# Normal motherboard Linux hwmon / PWM (ASUS/MSI/Gigabyte/Nuvoton/ITE):
sudo cp examples/hwmon-motherboard-pwm.conf /etc/gpu-fan-bridge.conf

# Huawei Atlas 300I Duo on Huananzhi H12D-8D BMC:
sudo cp examples/atlas-300i-duo.conf /etc/gpu-fan-bridge.conf

# Mixed NVIDIA + Huawei Atlas on Huananzhi H12D-8D BMC:
sudo cp examples/multi-gpu-huananzhi.conf /etc/gpu-fan-bridge.conf
```

Edit `/etc/gpu-fan-bridge.conf` (especially your pinned fan headers and protected headers — see [docs/finding-your-board.md](docs/finding-your-board.md)), then test step by step:

```bash
# 1. List all available sensors, controllers, and backends
gpu-fan-bridge --list

# 2. Read-only pre-flight check (writes nothing)
sudo gpu-fan-bridge --check /etc/gpu-fan-bridge.conf

# 3. Dry run (logs every command it WOULD send, touches no fans)
sudo gpu-fan-bridge --dry /etc/gpu-fan-bridge.conf

# 4. Run live in the foreground and watch RPMs in a second terminal
sudo gpu-fan-bridge /etc/gpu-fan-bridge.conf
# second terminal:
sudo gpu-fan-bridge --status /etc/gpu-fan-bridge.conf

# 5. Return fans to BMC/BIOS automatic mode at any time
sudo gpu-fan-bridge --restore-auto /etc/gpu-fan-bridge.conf

# 6. Install and start systemd service
sudo install -m 644 packaging/gpu-fan-bridge.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now gpu-fan-bridge
journalctl -f -t gpu-fan-bridge
```

---

## Configuration Reference

`/etc/gpu-fan-bridge.conf` is a plain shell file. CLI flags override environment variables, which override config file values.

### Core Control Settings

| Setting | Default | Meaning |
|---|---|---|
| `FB_SENSOR` | — | Modular sensor: `atlas`, `nvidia`, or `multi` |
| `FB_CONTROLLER` | — | Modular fan controller: `asrock-romed8`, `huananzhi-bmc`, `hwmon-pwm`, or `ipmi-raw` |
| `FB_BACKEND` | — | Legacy combined backend (`atlas-npu-smi+bmc`, `nvidia-nvidia-smi+bmc`) if not using `FB_SENSOR`+`FB_CONTROLLER` |
| `FB_CURVE` | `55:35 65:55 70:70 :85` | Ascending `upper-edge:duty` steps (`0..100`); `:duty` at end catches anything hotter |
| `FB_HYST` | `3` | °C below a band edge required before stepping down one band |
| `FB_INTERVAL` | `5` | Seconds between temperature polls |
| `FB_FAIL_LIMIT` | `3` | Consecutive failed or partially blind reads before triggering fail-safe |
| `FB_FAILDUTY` | `100` | Duty % during fail-safe |
| `FB_FLOOR` | `0` | Minimum duty % (never drops below this) |
| `FB_REASSERT` | `12` | Re-write duty every N good ticks (`0` disables periodic re-assert) |
| `FB_ON_EXIT` | `keep` | Action on `SIGINT`/`SIGTERM`: `keep` (leave duty), `auto` (restore BMC/BIOS auto), or `failsafe` |

### Controller-Specific Settings

- **ASRock Rack ROMED8-2T (`asrock-romed8`)**:
  - `FB_ASROCK_FANS="4 5 6"` — 1-based fan header indices (`FAN1..FAN7` on ROMED8-2T) driven by the daemon.
  - `FB_ASROCK_PROTECTED_FANS="1"` — headers hard-refused (default `FAN1` = CPU cooler).
  - `FB_ASROCK_MIN_DUTY=20` — minimum duty floor (matches ROMED8-2T `Fan_PWM_Min=20%`).
  - `FB_ASROCK_CUSTOM_MODES=""` — optional `slot:mode` (e.g. `"2:2"`) to preserve a BMC Customize header while untouched headers stay in Auto (`0x00`).
- **Normal Motherboards (`hwmon-pwm`)**:
  - `FB_HWMON_CHANNELS="nct6798:pwm4"` — reboot-safe `chip:pwmN` channel(s) to drive.
  - `FB_HWMON_PROTECTED="nct6798:pwm2"` — headers hard-refused (e.g. CPU fan or water pump!).
  - `FB_HWMON_ENABLE_MANUAL=1`, `FB_HWMON_ENABLE_AUTO=2`, `FB_HWMON_MIN_PWM=0`.
- **Huananzhi BMC (`huananzhi-bmc`)**:
  - `FB_HUANANZHI_GROUP=0` — BMC fan group (`raw 0x0e 0x65 0 <pct>`, auto `raw 0x0e 0x65 1 0`).
- **Generic IPMI Raw (`ipmi-raw`)**:
  - `FB_RAW_MANUAL_CMD`, `FB_RAW_SET_DUTY` (`{DEC}` / `{HEX}` or `%s` / `0x%02x`), `FB_RAW_AUTO_CMD`, `FB_RAW_DUTY_SCALE=100`.

### Choosing a Curve

Read `55:35 65:55 70:70 :85` as:
- `<= 55 °C` → `35%`
- `56–65 °C` → `55%`
- `66–70 °C` → `70%`
- `> 70 °C` → `85%`

Check your GPU's thermal limit in its specs, set your quietest acceptable idle duty, and verify under a 10-minute full-load soak rather than guessing.

---

## Hardware Safety Notes

- **Protect CPU fans & water pumps:** Always put your CPU fan and any liquid-cooling pump header in `FB_ASROCK_PROTECTED_FANS` or `FB_HWMON_PROTECTED`. Re-verify headers after any physical re-cabling.
- **High-current server fans (> 1.4 A, e.g. Delta / San Ace):** Standard motherboard headers are rated ~1 A / 12 W. Power high-amp fans directly from the PSU (Molex/SATA) and connect **only** the PWM + tach wires to the motherboard header.
- **Never run a fan sweep under GPU load:** Stop workloads and let GPUs cool below 60 °C before testing fan headers.
- **Verify real RPMs:** A BMC command returning exit code 0 does not prove a fan physically spun (a jammed or unplugged fan is invisible to a write-only command). Confirm with `gpu-fan-bridge --status`, `ipmitool sdr type fan`, or `sensors`.

---

## Testing (No GPU/Fan Hardware Needed)

All test suites are self-contained (except `test-parity.sh`, which compares against an external copy of the legacy daemon):

```bash
tests/test-failsafe.sh           # blind, partial blind, write failures, invalid curve
tests/test-controllers.sh        # ASRock ROMED8-2T, Huananzhi, hwmon-pwm, ipmi-raw, sensors
tests/test-curve-and-cli.sh      # curve bounds, CLI flags, env precedence, symlinks, TUI syntax
```

---

## Disclaimer & License

Released under the [MIT License](LICENSE).

**THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A
PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF
CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE
OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.**

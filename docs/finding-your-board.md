# Finding & Configuring Your Motherboard's Fan Control

The GPU temperature side of `gpu-fan-bridge` is portable (`nvidia-smi` / `npu-smi`).
The fan side depends on your motherboard — either a server **BMC (IPMI)** or a
standard **Linux `hwmon` Super-I/O PWM chip**.

> [!TIP]
> The fastest and safest way to identify and pin the right fan headers is the
> built-in interactive TUI wizard:
> ```bash
> sudo ./setup.sh
> ```
> It detects your board, protects CPU/pump headers, pulses candidate headers one
> at a time for 5 seconds, and shows exact before/after RPM deltas.

This guide documents each supported platform and how to discover/verify commands
by hand. **Always test with GPUs idle (< 60 °C) and know how to return fans to
automatic mode.**

---

## 1. ASRock Rack ROMED8-2T / ROMED8-2T/BCM (AST2500 BMC)

The ROMED8-2T uses an **ASPEED AST2500** BMC with ASRock Rack OEM NetFn `0x3a`.
It exposes **7 physical PWM headers (`FAN1`–`FAN7`)** mapped to the first 7
positions of a **16-byte** BMC array.

### Command Reference (BMC fw 2.xx / 3.xx, tested against fw 3.08)

- **Set Fan Mode (`0x3a 0xd8`)** — 16 bytes, one per header slot (`1..16`):
  - `0x00` = Auto / Default (BMC thermal table)
  - `0x01` = Manual (required before `0xd6` takes effect)
  - `0x02` = Customize (BMC custom open-loop table)
- **Set Fan Duty (`0x3a 0xd6`)** — 16 bytes, hexadecimal percentage `0x00`–`0x64` (`0`–`100%`):
  - Example: `0x14` = 20%, `0x32` = 50%, `0x55` = 85%, `0x64` = 100%.
  - Note: ROMED8-2T BMC firmware enforces `Fan_PWM_Min = 20%` (`0x14`) on many setups.

### Hand-Testing ONLY `FAN4` (leaving `FAN1` CPU fan in Auto!)

```bash
# 1. Read baseline RPMs
sudo ipmitool sdr type fan

# 2. Switch ONLY FAN4 (byte #4) to Manual (0x01); keep FAN1..3, FAN5..16 in Auto (0x00)
sudo ipmitool raw 0x3a 0xd8 0x00 0x00 0x00 0x01 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00

# 3. Set FAN4 to 80% (0x50); non-manual slots stay governed by BMC Auto
sudo ipmitool raw 0x3a 0xd6 0x32 0x32 0x32 0x50 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32 0x32
sleep 4
sudo ipmitool sdr type fan

# 4. Return ALL headers back to BMC Auto
sudo ipmitool raw 0x3a 0xd8 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00 0x00
```

### Daemon Config (`examples/asrock-romed8-2t-nvidia.conf`)

```bash
FB_CONTROLLER="asrock-romed8"
FB_ASROCK_FANS="4 5 6"          # pin only the headers cooling your GPUs
FB_ASROCK_PROTECTED_FANS="1"    # hard-refuse touching FAN1 (CPU cooler)
FB_ASROCK_MIN_DUTY=20
```

### Notes for Other ASRock Rack Boards

- **4-pin PWM fans required:** 3-pin DC fans on ROMED8-2T high-power headers often lock at 100% regardless of manual duty.
- **Newer AST2600 ASRock Rack boards** (e.g. GENOAD8 / TURIND8) may use `0x3a 0xd0` instead of `0xd8`/`0xd6`. Test by hand first and use `FB_CONTROLLER="ipmi-raw"` if your board uses a different command format.
- **Static BMC curves without a host daemon:** On ROMED8-2T fw 3.08+, the BMC web UI / HTTP API (`/api/asrr/settings/*`) also lets you bind `FAN4..6` to the onboard `Card Side Temp` sensor (#50). However, the board sensor lags GPU die temperature heavily (often by 30–50 °C under load), which is why `gpu-fan-bridge` reads real GPU die temperatures directly.

---

## 2. Huananzhi H12D-8D (AMI MegaRAC AST2500 BMC + IT8613E)

Tested on **Huananzhi H12D-8D (Ver2.0, AST2500 BMC fw 1.01.0)**:

| Fan headers | Hardware controller | Linux control |
|---|---|---|
| **BMC `FAN1`–`FAN4`** (chassis / GPU fans) | ASPEED BMC | `FB_CONTROLLER="huananzhi-bmc"` (`raw 0x0e 0x65 0 <pct>`, group-only; `raw 0x0e 0x65 1 0` = Auto/Full) |
| **`CPU_FAN` & `SYS_FAN0`** | ITE `IT8613E` Super-I/O @ `0xa30` | `FB_CONTROLLER="hwmon-pwm"` after loading `it87` with `force_id=0x8620` (`it8620:pwm2` = CPU, `it8620:pwm3` = `SYS_FAN0`) |

To expose `SYS_FAN0` via `hwmon-pwm` on H12D-8D:
```bash
echo "options it87 force_id=0x8620" | sudo tee /etc/modprobe.d/it87.conf
echo "it87" | sudo tee /etc/modules-load.d/it87.conf
sudo modprobe it87 force_id=0x8620
```
Then run `sudo ./setup.sh` to protect `it8620:pwm2` (CPU) and pin `it8620:pwm3` (`SYS_FAN0`).

---

## 3. Normal / Consumer / Workstation Motherboards (Linux `hwmon` / PWM)

Most standard desktop and workstation motherboards do **not** have a BMC. Instead,
their fan headers are driven by a Super-I/O chip exposed under `/sys/class/hwmon/`.

### Step 1: Load your motherboard's Super-I/O driver

Check if any non-GPU PWM channels already exist:
```bash
for d in /sys/class/hwmon/hwmon*; do
  echo "$(basename "$d") [$(cat "$d/name" 2>/dev/null)]: $(ls "$d"/pwm[0-9]* 2>/dev/null | xargs -r -n1 basename | tr '\n' ' ')"
done
```

If your motherboard Super-I/O chip is missing:

1. **Detect the chip:**
   ```bash
   sudo apt install lm-sensors
   sudo sensors-detect --auto
   ```
2. **Nuvoton chips (`NCT6775` / `NCT6779` / `NCT6791`–`NCT6798` / `NCT6687` — very common on ASUS, MSI, ASRock desktop boards):**
   ```bash
   sudo modprobe nct6775
   ```
   If `modprobe` fails with **`Device or resource busy`** (common on ASUS ROG / Prime boards due to ACPI resource conflict):
   - Add `acpi_enforce_resources=lax` to `GRUB_CMDLINE_LINUX_DEFAULT` in `/etc/default/grub`, run `sudo update-grub`, and reboot.
   - Persist module loading: `echo nct6775 | sudo tee /etc/modules-load.d/nct6775.conf` (or set `FB_HWMON_MODPROBE="nct6775"` in your config).
   - **Nuvoton BIOS Auto note (verified on ASUS Z490-F / NCT6798D):** Nuvoton `nct67xx` chips use `pwmN_enable=5` (**SmartFan IV**) for BIOS automatic curves — `2` is Thermal Cruise (whose `target_temp` is often `0`). `FB_HWMON_ENABLE_AUTO="auto"` (the default) handles this automatically by writing `5` on `nct66*`/`nct67*` and `2` on `it87`/other chips.
3. **ITE chips (`IT8728` / `IT8686` / `IT8688` / `IT8620` / `IT8613` — very common on Gigabyte and Huananzhi boards):**
   ```bash
   sudo modprobe it87
   ```
   (Some newer ITE variants require an out-of-tree `it87` DKMS driver or `force_id=...`.)
4. **Other supported drivers (work automatically if they expose `pwm*`):**
   `f71882fg` (Fintek), `w83627ehf` (Winbond), `dell_smm` (Dell Precision/OptiPlex),
   `asus-ec-sensors`, `corsaircpro`, `nzxt_smart2`, `aquacomputer_d5next`, etc.

### Step 2: Pin by Stable Chip Name (NEVER by `hwmonN` number!)

`/sys/class/hwmon/hwmon2` today can become `hwmon4` after a reboot or kernel update.
`gpu-fan-bridge` therefore addresses channels as **`chip:pwmN`**:

```bash
FB_CONTROLLER="hwmon-pwm"
FB_HWMON_CHANNELS="nct6798:pwm4"
FB_HWMON_PROTECTED="nct6798:pwm1 nct6798:pwm2"   # CPU fan / water pump — HARD REFUSED!
```

> [!CAUTION]
> On many motherboards **`pwmN` does not match `fanN`** (e.g. writing `pwm4` may
> speed up `fan3_input`), and headers move if you ever re-cable fans! Always run
> `sudo ./setup.sh` (Option 2: Identify & Pin GPU Fans) to pulse-verify each
> header and watch ALL `fan*_input` RPMs on that chip.

---

## 4. Generic BMC / IPMI Raw Boards (Supermicro, Dell, Gigabyte, etc.)

If your server board has a BMC not covered by `asrock-romed8` or `huananzhi-bmc`:

1. Confirm IPMI works:
   ```bash
   sudo ipmitool mc info
   sudo ipmitool sdr type fan
   ```
   *(If `sdr type fan` occasionally returns empty, retry a few times — some BMCs drop reads.)*
2. Find your vendor's raw fan-control bytes (manual mode + set duty + restore auto).
   Common starting references (**verify on your exact board & BMC firmware first!**):
   - **Supermicro X10 / X11 / H12:**
     - Mode Full (required before zone duty on many boards): `raw 0x30 0x45 0x01 0x01`
     - Set zone duty (`0x00` = CPU/System, `0x01` = Peripheral/GPU, duty `0x00..0x64`): `raw 0x30 0x70 0x66 0x01 0x01 {HEX}`
     - Restore Optimal/Auto: `raw 0x30 0x45 0x01 0x02`
   - **Dell PowerEdge (iDRAC 7/8/9, older fw allowing IPMI fan override):**
     - Disable automatic control: `raw 0x30 0x30 0x01 0x00`
     - Set all fans duty (`0x00..0x64`): `raw 0x30 0x30 0x02 0xff {HEX}`
     - Restore automatic control: `raw 0x30 0x30 0x01 0x01`
3. Test by hand with GPUs idle:
   ```bash
   sudo ipmitool sdr type fan
   sudo ipmitool <your-manual-mode-cmd>
   sudo ipmitool <your-set-duty-60%-cmd>
   sleep 4
   sudo ipmitool sdr type fan   # did RPM rise?
   sudo ipmitool <your-restore-auto-cmd>
   ```
4. Configure `FB_CONTROLLER="ipmi-raw"`:
   ```bash
   FB_CONTROLLER="ipmi-raw"
   FB_RAW_MANUAL_CMD="raw 0x30 0x45 0x01 0x01"
   FB_RAW_SET_DUTY="raw 0x30 0x70 0x66 0x01 0x01 {HEX}"
   FB_RAW_AUTO_CMD="raw 0x30 0x45 0x01 0x02"
   FB_RAW_DUTY_SCALE=100
   ```
   Placeholders `{DEC}` (integer `0..FB_RAW_DUTY_SCALE`) and `{HEX}` (`0x00..0xff`)
   can be used anywhere in `FB_RAW_SET_DUTY` (even multiple times).

---

## One Important Limitation (BMC Readback)

Raw IPMI duty commands do not verify that a fan physically spun (a jammed,
unplugged, or 3-pin DC fan still makes `ipmitool raw` exit 0). Always check real
RPMs with `sudo gpu-fan-bridge --status` or `watch -n1 'sudo ipmitool sdr type fan'`
after configuring a new board.

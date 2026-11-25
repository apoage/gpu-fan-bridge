# gpu-fan-bridge

Drive fans from GPU temperature. A small daemon for machines where the GPU's
heat is removed by fans the GPU cannot control itself: passive accelerator
cards, mining-style rigs, anything cooled by case or chassis fans.

It reads the hottest GPU temperature, maps it to a fan duty through a stepped
curve, and writes that duty to the fans.

```text
  temperature (hottest GPU) ──▶ curve ──▶ duty ──▶ fans
        │                                        ▲
        └──────── can't read? ──── fail-safe: 100% ─┘
```

## Why it exists

The naive version of this is a five-line loop, and it has three failure modes
that show up on real hardware:

| Problem | What the naive loop does | What this does |
|---|---|---|
| Temperature sits right on a curve step | Fans hunt up and down, audibly | Steps up at once, but steps down only after the temperature falls a few degrees further (hysteresis), one step at a time |
| A sensor read hangs or fails | Fans stick at whatever was last written, or the loop crashes | After 3 failed reads the fans go to 100% (blind means maximum cooling), and it keeps retrying |
| The fan controller resets | Fans stay at firmware default, because the loop sees no reason to write again | Re-writes the duty every minute |

It also handles a subtle case: a card with several chips where **some**
temperature sensors fail but others work. That is treated as a failure once it
persists, because the unreadable chip may be the hot one.

## What works today

| Hardware | Read temperature | Drive fans | Status |
|---|---|---|---|
| Huawei Atlas 300I Duo (Ascend 310P3) | `npu-smi` | BMC via `ipmitool raw` | **Tested.** Running on a 4-card machine |
| NVIDIA GPUs | `nvidia-smi` | BMC via `ipmitool raw` | **Ported, not re-tested.** The read line ran on real hardware before this repo existed |
| NVIDIA GPUs with their own fans | `nvidia-smi` | GPU fan control | Not written. See [roadmap](docs/roadmap.md) |
| ASRock boards | | | Planned. See [roadmap](docs/roadmap.md) |
| Generic PWM / hwmon fans | | | Planned. See [roadmap](docs/roadmap.md) |

The BMC command for writing fan duty is **board specific**. The shipped default
is for one Huananzhi board. On any other board you must find your own command
first: read [Finding your board's fan command](docs/finding-your-board.md).

## Requirements

- Linux, bash 4+, root (to talk to the BMC and install the service)
- `ipmitool` if your fans are on a BMC
- `npu-smi` or `nvidia-smi` depending on your cards
- `logger` (util-linux) for the system log

## Install

The script locates `lib/` and `backends/` by walking up from its own location,
so the directory layout has to be preserved. The simplest install copies the
whole tree to one place and links the script into your `PATH`:

```bash
git clone https://github.com/<you>/gpu-fan-bridge.git
sudo mkdir -p /usr/local/share/gpu-fan-bridge
sudo cp -r bin lib backends /usr/local/share/gpu-fan-bridge/
sudo ln -s /usr/local/share/gpu-fan-bridge/bin/gpu-fan-bridge /usr/local/sbin/gpu-fan-bridge
```

A symlink is fine: the script resolves its real location, so `lib/` and
`backends/` are found next to the real script, not next to the link.

To update later, repeat the `cp -r` and restart the service.

## Quick start

**1. Pick the example closest to your hardware and copy it to `/etc`.**

```bash
sudo cp examples/atlas-300i-duo.conf /etc/gpu-fan-bridge.conf      # Atlas cards
sudo cp examples/nvidia-bmc.conf      /etc/gpu-fan-bridge.conf     # NVIDIA, passive
```

**2. Check it can read a temperature. This writes nothing.**

```bash
sudo gpu-fan-bridge --check /etc/gpu-fan-bridge.conf
```

```text
OK  backend=atlas-npu-smi + ipmitool  max temperature = 41 C
    curve='55:35 65:55 70:70 :85' hyst=3 fail-limit=3 fail-duty=100 floor=0
    would set duty = 35% (nothing was written)
```

If it prints `FAIL`, the daemon would immediately go to its fail-safe. Fix the
read before going further: check the card model setting (`FB_ATLAS_MODEL`) or
that `nvidia-smi` works for your user.

**3. Set your board's fan command** in the config, following
[Finding your board's fan command](docs/finding-your-board.md).

**4. Dry run: it logs what it would write and touches nothing.**

```bash
sudo gpu-fan-bridge --dry /etc/gpu-fan-bridge.conf
```

**5. Run it for real, in the foreground, and watch the fans move.**

```bash
sudo gpu-fan-bridge /etc/gpu-fan-bridge.conf
# another terminal:
watch -n1 'sudo ipmitool sdr type fan'
```

**6. Install as a service.**

```bash
sudo install -m 644 packaging/gpu-fan-bridge.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now gpu-fan-bridge
journalctl -f -t gpu-fan-bridge
```

## Configure

The config is a plain shell file. The important settings:

| Setting | Default | Meaning |
|---|---|---|
| `FB_BACKEND` | (required) | Which backend to load from `backends/` |
| `FB_CURVE` | `55:35 65:55 70:70 :85` | The curve: `upper-edge:duty` steps, ascending. `:85` is the catch-all above the last edge |
| `FB_HYST` | `3` | Degrees below a step before the duty is allowed to drop |
| `FB_INTERVAL` | `5` | Seconds between readings |
| `FB_FAIL_LIMIT` | `3` | Consecutive failed readings before the fail-safe |
| `FB_FAILDUTY` | `100` | Duty during the fail-safe |
| `FB_FLOOR` | `0` | Never go below this duty. Use it for a GPU with no temperature sensor |
| `FB_REASSERT` | `12` | Re-write the duty every N good readings |

### Choosing a curve

Read it as "up to this temperature, this duty". The default:

| Temperature | Duty |
|---|---|
| up to 55 °C | 35 % |
| 56 – 65 °C | 55 % |
| 66 – 70 °C | 70 % |
| above 70 °C | 85 % |

That was tuned for passive dual-chip cards with an 75 °C hardware limit. To
set your own, find your card's maximum temperature in its specs, put your
quietest acceptable duty at idle, and make sure the top step keeps the card
below that maximum under full load. Then verify under load rather than trusting
the numbers: run your hottest workload for ten minutes and watch the
temperature settle.

## Writing a backend

A backend is a shell file that defines two functions. Everything else is the
daemon's job.

```bash
# backends/my-hardware.sh
backend_name() { echo "my hardware"; }

# Print the hottest temperature in whole degrees Celsius.
# Return 0 on success, 2 if some sensors failed but a temperature was served,
# anything else if nothing could be read.
backend_read_temp() {
  some-tool --temp | tr -d ' C'
}

# Write a duty in percent. Return 0 only if it worked.
backend_set_duty() {
  some-tool --fan "$1" >/dev/null
}
```

Set `FB_BACKEND="my-hardware"` in your config and it loads. An optional third
function, `backend_check`, can verify required tools are present.

The contract in full, with the meaning of each return code, is at the top of
[`lib/control.sh`](lib/control.sh). If your hardware fits an existing backend's
shape, you may not need a new file: both shipped backends take the sensor
command and the fan command as settings.

## Testing

Two test suites. Neither needs GPU or fan hardware.

```bash
tests/test-parity.sh /path/to/npu-fan-control.sh   # same decisions as the original daemon
tests/test-failsafe.sh                            # blind, partially blind, write failures
```

- **`test-parity.sh`** drives this loop and the original daemon through 15
  scripted temperature sequences (130 readings) and requires every fan duty to
  match. It needs a copy of the original `npu-fan-control.sh`, which is not in
  this repo. Skip it if you do not have one.
- **`test-failsafe.sh`** is self-contained. It runs the real loop against a
  simulated sensor it can make fail, and checks 11 safety cases.

```text
parity:    15 sequences identical, 0 differing
failsafe:  11 passed, 0 failed
```

## Safety

- **Fan control is a safety system.** Test with the daemon in the foreground
  before enabling the service, and have a way to put the fans back under the
  board's own control.
- **The daemon never lowers power or clocks anything.** It only changes fan
  duty.
- **It does not know the real fan speed.** The BMC command has no readback, so
  a fan that has physically stopped is invisible to it. Watch the RPMs
  yourself, and keep the GPU's own thermal shutdown as the last line.
- **A wrong BMC command can hit the wrong register.** Find yours by hand first
  ([guide](docs/finding-your-board.md)).

## Limitations

- No readback of fan speed (see above).
- One duty for all fans. Per-zone control is not implemented.
- The NVIDIA backends are ported but not re-tested, and NVIDIA on-GPU fan
  control is not written.

## Licence

MIT. See [LICENSE](LICENSE).

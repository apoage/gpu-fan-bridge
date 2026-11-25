# Roadmap

What is not built yet, in the order it is most likely to be wanted. Nothing
here is a promise; each entry says what is known and what is missing.

If you want to add hardware, start with the smallest backend that works for
your machine (see "Writing a backend" in the README) and send it as an
example. A config file that works on real hardware is worth more than a
generic one that was never run.

## 1. ASRock boards

**Goal:** a known-good `FB_RAW_SET_DUTY` (and any manual-mode command the
board needs first) for ASRock server and workstation boards.

**What is known:** nothing yet. No ASRock board has been tested.

**What is needed:** the raw bytes, found by following
[docs/finding-your-board.md](finding-your-board.md) on a real board, and a
report of which fan headers moved. If ASRock's tooling needs a second command
to take a zone out of automatic mode, that has to be added to the backend: the
current one sends a single command.

## 2. Generic fan controllers (Linux hwmon / PWM)

**Goal:** drive fans that Linux exposes as PWM channels, for boards with no
usable BMC command.

**What is known:** the usual interface is `/sys/class/hwmon/hwmonN/pwmN`
(0–255) with `pwmN_enable` selecting automatic or manual mode. This varies a
lot between controllers, and some boards do not expose it at all.

**What is needed:** a third backend that writes `pwmN_enable=1` then the duty
scaled to 0–255. Unlike the BMC path this one CAN read the fan speed back from
`fanN_input`, so it should also refuse to lower the duty if the RPM falls.

## 3. NVIDIA GPUs with their own fans

**Goal:** control the GPU's fans directly, for cards that have them.

**What is known:** `nvidia-smi` does not set fan speed; that needs
`nvidia-settings` (X session), `NVML`, or `coolbits` in `xorg.conf`.

**What is needed:** a backend for one of those routes. This is the most
requested missing piece and the one with the most ways to get it wrong, so it
should come with a tested config from a real card.

## 4. Per-zone fan control

**Goal:** different duties for different fan zones, for example the GPU shroud
and the chassis intakes.

**What is known:** the control loop assumes one duty for everything, and its
state file holds one number.

**What is needed:** the loop to track one band per zone, and the BMC command
to take a zone argument. Not started.

## 5. Reading the fan speed back

**Goal:** notice a fan that has stopped.

**What is known:** the BMC raw command has no readback, but `ipmitool sdr type
fan` gives RPMs. On the machine this was written on, that read is unreliable in
a specific way: it returns either a good list or nothing at all, about one read
in three being empty, and never a wrong number.

**What is needed:** an optional RPM check that reads in a loop, takes the first
non-empty result, and treats a persistent 0 RPM with rising GPU temperature as
a fan failure.

## 6. Make `--check` a real pre-flight

**Goal:** tell the user before the service starts whether the fan command
works.

**What is known:** today `--check` verifies the temperature read only.

**What is needed:** a safe way to test the write, which is hard because any
test write really moves the fans. The honest version is a small, brief duty
change with the RPM read before and after, done only when the GPU is cool.

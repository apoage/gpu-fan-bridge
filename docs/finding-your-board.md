# Finding your board's fan command

The temperature side of this daemon is portable. The fan side is not: writing a
fan speed is a raw command to your motherboard's BMC (baseboard management
controller), and every vendor uses different registers. The default in the
examples is for one specific board. **On any other board it will probably do
nothing, and it could hit a different register, so find your own before you
enable the service.**

Work through this in order. Every step is read-only until step 5.

## 1. Confirm you can talk to the BMC at all

```bash
sudo ipmitool mc info
```

You should see a firmware revision and "Device Available: yes". If this fails,
`ipmitool` cannot reach your BMC: check that the `ipmi_si` / `ipmi_devintf`
kernel modules are loaded (`lsmod | grep ipmi`), and that IPMI is enabled in
the BIOS.

## 2. See the fans the BMC knows about

```bash
sudo ipmitool sdr type fan
```

This lists each fan header with an RPM reading. Note which ones actually spin
(a real number) and which read `0 RPM` or `No Reading` (empty headers, which is
normal).

**Read it a few times.** Some BMCs drop reads: you may get nothing back on one
call and a good list on the next. If that happens, read in a loop and take the
first non-empty answer. An empty read means "unknown", not "fan stopped".

## 3. Find which zone or header the GPU fans are on

With the GPU idle, note the RPMs. Then put a load on the GPU for a minute and
read again. The fans whose RPM rose are the ones cooling it. If nothing
changes, the BMC may run them at a fixed duty, which is exactly the problem
this daemon solves.

## 4. Look up the raw "set duty" command

There is no standard command for this, which is why the daemon takes a raw
byte string. Where to find yours, in order of reliability:

1. **Your board's IPMI raw command reference**, if the vendor publishes one.
   Look for a "set fan duty" / "fan zone mode" command. Many boards need a
   second command first to switch the zone from automatic to manual.
2. **Open-source projects for the same board family.** Server-board fan
   daemons are a common thing to write, and the raw bytes are usually in the
   source. Search for your board model together with `ipmitool raw` and `fan`.
3. **Watching what the vendor's own tool sends.** Load the vendor's fan
   control utility, run `sudo ipmitool -I open sdr` style traffic capture
   where available, and compare.

## 5. Try it by hand, carefully

Do this with the GPU **idle**, and know how to undo it.

```bash
# Read current RPMs first, so you can tell a change
sudo ipmitool sdr type fan

# Substitute the bytes you found. This is the shape, NOT a universal command:
sudo ipmitool raw 0x0e 0x65 0 60     # example: "zone 0, duty 60%"
sleep 3
sudo ipmitool sdr type fan           # did the RPM rise?

sudo ipmitool raw 0x0e 0x65 0 30     # back down
sleep 3
sudo ipmitool sdr type fan           # did it fall?
```

What to look for:

- **RPM rises at 60 and falls at 30** — you have the right command. Note the
  byte positions: the last byte is the duty in this example, but on your board
  it may be elsewhere.
- **Nothing changes** — wrong register, or the zone is still in automatic mode.
  Look for the manual-mode command from step 4.
- **Any error, or fans stop, or RPM goes to 0** — stop. Return the zone to
  automatic (usually the same command with a special value, or a BIOS reset of
  fan settings) and do not proceed.

## 6. Turn it into the daemon's setting

`FB_RAW_SET_DUTY` is a template: everything after `raw` is sent as-is, and
`%s` is replaced with the duty.

```bash
# The example board (Huananzhi H12D-8D): "zone 0, set duty"
FB_RAW_SET_DUTY="raw 0x0e 0x65 0 %s"
```

If your command is, say, `raw 0x30 0x91 0x5a 0x1 0xff <duty>`, then:

```bash
FB_RAW_SET_DUTY="raw 0x30 0x91 0x5a 0x1 0xff %s"
```

## 7. Confirm the daemon can move the fans

Run it in the foreground with dry mode off, at a known temperature, and watch.

```bash
sudo gpu-fan-bridge /etc/gpu-fan-bridge.conf
# in another terminal:
watch -n1 'sudo ipmitool sdr type fan'
journalctl -f -t gpu-fan-bridge
```

The log prints each change it writes, e.g. `max 41 C: duty 0 -> 35%`. If the
log shows a duty change and the RPM does not move, your command is wrong: go
back to step 5.

## If your board has no usable BMC command

Some consumer boards do not expose fan control over IPMI at all. In that case
this daemon cannot drive them today. The options are a different fan backend
(hwmon/PWM under Linux, which needs writing — see `docs/roadmap.md`) or
driving the GPU's own fans instead of the case fans.

## One important limitation

The raw command has **no readback**: the daemon cannot ask the BMC what duty it
actually set. It assumes a write succeeded if the command returned zero. That
is why it re-writes the duty periodically (every `FB_REASSERT` ticks), so a BMC
reset that reverts fans to firmware defaults is corrected within a minute.

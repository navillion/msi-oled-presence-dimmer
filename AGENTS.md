# Agent guide

Notes for coding agents (and humans) working on this repo, or on the same problem: an OLED monitor
whose "OS-controlled" burn-in protection only works on Windows, while its standalone mode misbehaves on
macOS. Read this before changing anything. It records what was measured on real hardware, what was
tried and failed, and which invariants keep the app from leaving someone's monitor stuck dark.

## The problem in one paragraph

MSI QD-OLEDs with an "AI Care Sensor" have two modes. **System Mode** passes the built-in presence
sensor to the OS. Windows 11 Presence Sensing then dims or locks when the user leaves. **Monitor Mode**
lets the monitor's firmware decide on its own, and it often dims while the user is sitting there.
macOS has no presence-sensing feature, so System Mode does nothing on a Mac. This app takes the OS's
place. It watches user activity (and the sensor, if it ever reports) and dims the panel over DDC/CI.

## Hardware facts (MSI MPG 341CQR QD-OLED X36, Apple Silicon, macOS 26/27)

Measured, not assumed. Re-verify on other models with the scripts in `tools/`.

- **Video**: HDMI or USB-C (DP alt mode). DDC/CI over the M4 Pro's built-in HDMI works through
  `IOAVService` (`DCPAVServiceProxy`, `Location = External`). I2C chip `0x37`, data address `0x51`.
  - VCP `0x10` brightness (0–100), `0x12` contrast, `0x60` input source (HDMI-2 reads `18`), `0xD6` power mode.
  - Writes give no acknowledgement. Verify by reading back. Space transactions about 40–50 ms apart.
- **USB upstream** (the USB-C cable also carries USB) exposes, behind a VIA Labs hub:
  - `1462:3fa4` "MSI Monitor …": vendor HID (usage page `0xFF00`, 264-byte feature reports). This is
    MSI's OSD/Gaming Intelligence control channel. **Its protocol is not documented here and not used.**
    The app only uses its presence as a KVM signal.
  - `36ef:5450` "HPD Sensor" (EgisVision): a standard **HID Sensor** device (usage page `0x20`) with:
    - Report ID 2: Ambient Light (`0x41`). It streams lux/chromaticity about every 200 ms already. macOS's
      `AppleUserHIDEventDriver` configures it.
    - Report ID 1: Human Presence (`0x11`). Input fields: sensor state, event, `0x04B1` presence (bool),
      `0x04BD` (probably attention).
      Feature report 1 is 15 bytes:
      `[0]id [1]connection type [2]flags [3]reporting state [4]power state [5]sensor state
       [6]detection type [7..10]report interval ms (LE u32) [11..14]min interval`.
      Selector values are 0-based indexes: reporting `1` = All Events, power `1` = D0 Full Power.
    - Report ID 14: vendor page `0xFF00`, 55-byte in/out/feature. Purpose unknown. GET FEATURE fails.
  - The user's keyboard/mouse can also be on the monitor's KVM hub. They still count as normal macOS
    HID input for idle detection.

## What was tried with the presence sensor (and failed)

The goal was a true port of System Mode: read presence from the sensor.

1. Opened the device with `IOHIDManager` (non-exclusive). Feature report 1 showed reporting state =
   No Events and power = Undefined. No host had activated it.
2. Wrote reporting = All Events and power = D0, with intervals of 1000 and 500 ms. Read-back confirmed
   the writes. **No report-ID-1 input reports ever arrived.** Sensor state stayed `0` (Undefined), and
   GET_REPORT(Input, 1) returned all zeros.
3. Repeated with the OSD set to System Mode and to Monitor Mode: no change.
4. Cycled the power states (D4 → D0, D0 → D1, threshold reporting): no change.
5. Opened the device with `kIOHIDOptionsTypeSeizeDevice` (exclusive): no change.

The likely cause is a vendor handshake (report 14 on the sensor, or the MSI `1462:3fa4` channel) that
Windows-side MSI software or firmware logic performs. **Promising next step:** on a Windows machine in
System Mode, capture USB traffic with USBPcap + Wireshark from plug-in until Windows shows presence
working, then replay the vendor writes from macOS. Don't spend more time on generic HID-sensor
activation; that path is exhausted.

The app still enables the sensor on attach and listens for `0x04B1`. If it ever reports, the app uses
it automatically (`PresenceSensor` → `Dimmer.effectiveTimeout` / `sensorChanged`).

## Architecture

```
Sources/
  main.swift        CLI diagnostics (--status, --test-dim), menu bar UI, LaunchAgent login toggle
  Dimmer.swift      state machine: active → dimmed → displayOff, tick every 0.25 s
  DDC.swift         IOAVService DDC/CI read/write (private API via @_silgen_name)
  HIDWatchers.swift PresenceSensor (HID sensor activation + input values), MonitorUSBWatcher (KVM signal)
  Settings.swift    UserDefaults (domain com.local.presencedim)
tools/              standalone probes used for reverse engineering (descriptor dump, sensor, DDC)
```

Signals that block dimming: the monitor's USB device disappearing (KVM switched to another
computer), DDC input source differing from the one seen while the Mac was in use, the external display
going offline, and `PreventUserIdleDisplaySleep` power assertions (video or calls; can be turned off).

## Invariants: don't break these

- **Never leave the monitor dimmed.** Every dim path saves the original brightness and persists it in
  `Settings.pendingRestore` before writing. Launch restores a pending value. `applicationWillTerminate`
  and SIGTERM restore synchronously.
- **Cancellation token.** The fade runs on a serial DDC queue. `restore()` bumps a lock-protected token
  so an in-progress fade stops immediately. Check the token before every write.
- **No `q.sync` from the main thread.** The DDC queue calls `DispatchQueue.main.sync`, so main → q.sync
  would deadlock. `DDC` has its own lock for I2C serialization.
- **Retry restores.** After display sleep the panel ignores DDC for a moment. `restore()` writes, reads
  back, and retries up to 8 times.
- **Never dim a screen another computer is using** (shared monitor, KVM). Keep both KVM checks.
- **Idle comes from `.hidSystemState`**, i.e. real hardware events. It needs no Accessibility or Input
  Monitoring permission. Keep it that way.
- Only read brightness right before dimming. Users change brightness through the OSD, and that value
  must be the one restored.

## Building and testing

- `./build.sh` → `build/PresenceDim.app` (ad-hoc signed, arm64, macOS 13+). `./build.sh install` copies
  it to `~/Applications` and writes a LaunchAgent. That's persistent: ask the user before running it.
- `PresenceDim --status` prints every signal. `PresenceDim --test-dim 0` dims for 3 s and restores.
  **Warn the user before `--test-dim`; their screen goes dark.**
- The end-to-end check needs a human. Ask them to keep hands off for longer than the timeout, then move
  the mouse. Unified-log `NSLog` lines may be filtered from `log stream`; don't rely on them.
- There are no unit tests yet. Good candidates: pull the state machine out behind injectable
  idle/blocker/DDC protocols.

## Adapting to other monitors

1. `system_profiler SPUSBHostDataType` and `hidutil list` → find the monitor's USB devices.
2. `swiftc tools/dump_hid.swift -o /tmp/dump && /tmp/dump`: edit the VID/PID first. It dumps the report
   descriptor and elements. Look for usage page `0x20`, usage `0x11`.
3. `tools/ddc_probe.swift` → check that DDC works over the user's port. M1/M2 base-model HDMI and M2
   Pro/Max machines have had DDC problems (see MonitorControl's troubleshooting wiki).
4. Update the hard-coded IDs in `HIDWatchers.swift` (`36EF:5450`, `1462:3FA4`) and, if needed, the
   feature-report layout in `PresenceSensor.activate`.

## Hygiene

- Don't commit device serial numbers, `system_profiler` dumps, usernames or home paths. USB serials
  show up in probe output; leave them out of issues and commits.
- Not affiliated with MSI. Use the MSI and EgisVision names only to describe hardware.

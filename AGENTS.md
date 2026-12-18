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
place. It watches user activity and the presence sensor, and dims the panel over DDC/CI.

## Hardware facts (MSI MPG 341CQR QD-OLED X36, Apple Silicon, macOS 26/27)

Measured, not assumed. Re-verify on other models with the scripts in `tools/`.

- **Video**: HDMI or USB-C (DP alt mode). DDC/CI over the M4 Pro's built-in HDMI works through
  `IOAVService` (`DCPAVServiceProxy`, `Location = External`). I2C chip `0x37`, data address `0x51`.
  - VCP `0x10` brightness (0–100), `0x12` contrast, `0x60` input source (HDMI-2 reads `18`), `0x62` speaker
    volume (0–100), `0xD6` power mode. `0x8D` (mute) is unsupported, so muting sets the volume to 0.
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
      **Selector values count from 1**, although the report descriptor declares logical minimum 0:
      reporting `2` = All Events, power `2` = D0 Full Power, sensor state `2` = Ready.
      Input report 1 is 5 bytes: `[0]id [1]sensor state [2]event [3]presence [4]attention`.
    - Report ID 14: vendor page `0xFF00`, 55-byte in/out/feature. Purpose unknown. GET FEATURE fails.
  - The user's keyboard/mouse can also be on the monitor's KVM hub. They still count as normal macOS
    HID input for idle detection.

## Turning on the presence sensor

Write feature report 1 with reporting = `2` and power = `2`. Input report 1 then arrives about every
200 ms, e.g. `01 02 02 01 01` (ready, person present, attention detected). No vendor handshake or MSI
software is needed. Measured with the OSD on AI Care = System Mode.

An earlier version wrote `1`/`1`, trusting the descriptor's 0-based numbering. The firmware accepts and
reads back those values, but to it they mean "No Events" and "Undefined", so it stays silent. The clue
was the ambient light sensor on the same chip: macOS sets it to `2`/`2` and it works.

GET_REPORT(Input, 1) returns zeros and feature byte 5 (sensor state) stays `0` even while the sensor is
working. Judge it only by the interrupt reports.

The app reads raw reports, not value callbacks, because those fire only on changes. If no report
arrives for 5 s it treats the sensor as "no data" and activates it again.

## Architecture

```
Sources/
  main.swift        CLI diagnostics (--status, --test-dim), menu bar UI, LaunchAgent login toggle
  Dimmer.swift      state machine: active → dimmed → displayOff, tick every 0.25 s
  DDC.swift         IOAVService DDC/CI read/write (private API via @_silgen_name)
  Controls.swift    menu slider rows, SF Symbol choice
  LevelHUD.swift    level display for key presses, modeled on the macOS 27.2 one
  MediaKeys.swift   event tap for volume/mute/brightness keys, check for HDMI/DP audio output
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
  The optional volume/brightness keys do need Accessibility. That stays opt-in, and the event tap must ask
  for system-defined events only, never key presses, so the app can't see typing.
- **All brightness changes go through `Dimmer`.** `setBrightness` also updates the value to restore, so a
  change made while dimmed isn't undone or lost.
- Only read brightness right before dimming. Users change brightness through the OSD, and that value
  must be the one restored.

## Building and testing

- `./build.sh` → `build/PresenceDim.app` (ad-hoc signed, arm64, macOS 13+). `./build.sh install` copies
  it to `~/Applications` and writes a LaunchAgent. That's persistent: ask the user before running it.
- `PresenceDim --status` prints every signal. `PresenceDim --test-dim 0` dims for 3 s and restores.
  **Warn the user before `--test-dim`; their screen goes dark.**
- The end-to-end check needs a human. Ask them to keep hands off for longer than the timeout, then move
  the mouse. Unified-log `NSLog` lines may be filtered from `log stream`; don't rely on them.
- Ad-hoc signed builds lose their Accessibility permission whenever the binary changes. Remove the old entry
  in System Settings and add the app again.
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

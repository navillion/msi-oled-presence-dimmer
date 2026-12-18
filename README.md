# OLED Presence Dimmer for macOS

A small menu bar app that brings Windows-style **"System Mode" AI Care dimming** to macOS for MSI
QD-OLED monitors. It was built and tested on the **MSI MPG 341CQR QD-OLED X36** (34" 3440×1440, 360 Hz).

> Not affiliated with or endorsed by MSI. It uses a private Apple API for DDC/CI. Use at your own risk.

## The problem

MSI's AI Care Sensor has two control modes:

- **System Mode**: Windows 11 reads the monitor's presence sensor and dims the screen when you leave.
  **Windows only.**
- **Monitor Mode**: the monitor's firmware decides on its own. On a Mac it often dims while you're
  using it.

macOS has no presence-sensing feature, so in System Mode nothing ever dims. That's bad for OLED burn-in.

## What this does

Set the monitor to **System Mode** (so the firmware leaves you alone) and run this app instead:

- **Dims after inactivity** (default 2 min with no keyboard or mouse input). It never dims while you're
  using the Mac. Devices plugged into the monitor's KVM hub count as input.
- **Lowers the monitor's real brightness** over DDC/CI with a short fade, and restores it **as soon as**
  you touch the mouse or keyboard.
- **Doesn't dim during video or calls**: it respects apps that keep the display awake (YouTube in a
  browser, IINA, Zoom, …).
- **Leaves other computers alone**: if the KVM switches the monitor's USB away, or the monitor is
  showing another input, it doesn't dim.
- **Fails safe**: if the app quits or crashes while dimmed, the next launch restores your brightness.
- Optionally turns the display off after a further delay. A software (gamma) mode covers cases where
  DDC brightness is locked, such as some HDR modes.
- **Presence sensor support (experimental)**: the app turns on the monitor's built-in sensor the way
  Windows does. It dims sooner when you walk away and restores when you return. Idle time still applies
  while you're sitting there.
  See [AGENTS.md](AGENTS.md) for the investigation.
- **Brightness and volume controls**: sliders in the menu change the monitor's own brightness and speaker
  volume. Optionally, the keyboard's volume, mute and brightness keys do too, with a level display that
  looks like the one in macOS 27.2. This helps because macOS has no volume control for HDMI/DisplayPort audio.

## Requirements

- Apple Silicon Mac, macOS 13 or later, Xcode Command Line Tools (`xcode-select --install`)
- Monitor connected over HDMI or USB-C. For the KVM check and the sensor, the monitor's USB upstream
  (USB-C or USB-B) must also be connected.
- Some Macs have unreliable DDC on certain ports (notably base M1/M2 HDMI and M2 Pro/Max). Run
  `--status` to check yours.

## Install

```bash
git clone https://github.com/navillion/msi-oled-presence-dimmer.git
cd msi-oled-presence-dimmer
./build.sh install
open ~/Applications/PresenceDim.app
```

Or run `./build.sh install` to copy it to `~/Applications` and launch it at login (a per-user
LaunchAgent). You can also use **Launch at Login** in the menu.

Then on the monitor's OSD: **AI Care Sensor → System Mode**.

## Menu

| Item | Default |
|---|---|
| Brightness, Volume | the monitor's current values; click the speaker to mute |
| Dim Automatically | on |
| Dim After Inactivity | 2 minutes (30 s – 30 min) |
| Dim To | brightness 0 |
| Then Turn Display Off | Never (macOS display sleep still applies) |
| Don't Dim While Video Plays | on |
| Dimming Method | Monitor brightness (DDC/CI) |
| Presence Sensor (Experimental) | on, dims 30 s after you leave |
| Orange icon when I'm not looking (in the sensor menu) | off; turns the menu bar icon orange while the sensor sees nobody facing the screen |
| Volume & Brightness Keys Control Monitor | off; needs Accessibility permission. Volume keys are only taken over while sound goes to the monitor. Option+Shift makes 1% steps |
| Dim Now | for testing; move the mouse to restore |

## Diagnostics

```bash
build/PresenceDim.app/Contents/MacOS/PresenceDim --status      # idle time, assertions, sensor, KVM, brightness, volume, input
build/PresenceDim.app/Contents/MacOS/PresenceDim --test-dim 0  # dims for 3 s, then restores
```

## Other monitors

It should work with other MSI OLEDs that have the AI Care Sensor, and the idle/DDC dimming works with
any DDC-capable monitor. The USB IDs in `Sources/HIDWatchers.swift` may need changing. See
**Adapting to other monitors** in [AGENTS.md](AGENTS.md). PRs with descriptor dumps from other models
are welcome (remove serial numbers first).

## Uninstall

Quit from the menu, then delete `~/Applications/PresenceDim.app`,
`~/Library/LaunchAgents/com.local.presencedim.plist` and run `defaults delete com.local.presencedim`.

## License

MIT. See [LICENSE](LICENSE).

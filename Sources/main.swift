import AppKit
import ServiceManagement

// MARK: - CLI diagnostics (used for testing; the app normally runs as a menu bar item)

let args = CommandLine.arguments
if args.count > 1 {
    func runFor(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    switch args[1] {
    case "--status":
        let sensor = PresenceSensor(), usb = MonitorUSBWatcher()
        runFor(2)
        print("hardware idle:     \(String(format: "%.1f", Dimmer.hardwareIdle()))s")
        print("display awake by:  \(Dimmer.displayAwakeHolders())")
        print("presence sensor:   \(sensor.state.rawValue)")
        print("monitor USB (KVM): \(usb.connected ? "connected" : "not connected")")
        if let ddc = DDC() {
            print("brightness:        \(ddc.read(.brightness).map { "\($0.current)/\($0.max)" } ?? "read failed")")
            print("volume:            \(ddc.read(.volume).map { "\($0.current)/\($0.max)" } ?? "not supported")")
            print("input source:      \(ddc.read(.inputSource).map { "\($0.current)" } ?? "read failed")")
        } else { print("DDC:               no external display service") }
    case "--test-dim":
        guard let ddc = DDC(), let b = ddc.read(.brightness)?.current else { print("DDC unavailable"); exit(1) }
        let level = args.count > 2 ? Int(args[2]) ?? 0 : 0
        print("brightness \(b) -> \(level) for 3s")
        ddc.write(.brightness, level); sleep(3); ddc.write(.brightness, b)
        print("restored -> \(ddc.read(.brightness)?.current ?? -1)")
    default:
        print("usage: PresenceDim [--status | --test-dim [level]]")
    }
    exit(0)
}

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var dimmer: Dimmer!
    private let s = Settings.shared
    private let keys = MediaKeys()
    private lazy var hud: LevelHUD = {
        let h = LevelHUD()
        h.onSlide = { [weak self] kind, f in
            guard let d = self?.dimmer else { return }
            switch kind {
            case .brightness: if let m = d.brightness?.max { d.setBrightness(Int((f * Double(m)).rounded())) }
            case .volume: if let m = d.volume?.max { d.setVolume(Int((f * Double(m)).rounded())) }
            }
        }
        return h
    }()
    private var brightnessRow: SliderRow?
    private var volumeRow: SliderRow?

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        dimmer = Dimmer()
        dimmer.onUpdate = { [weak self] in self?.updateIcon() }
        dimmer.onLevelsChange = { [weak self] in self?.showLevels() }
        keys.handler = { [weak self] in self?.handleKey($0) ?? false }
        if s.mediaKeys { keys.start() }
        updateIcon()
    }

    private func showLevels() {
        if let b = dimmer.brightness { brightnessRow?.show(b.fraction) }
        if let v = dimmer.volume { volumeRow?.show(v.fraction) }
    }

    // MARK: Keyboard

    private func handleKey(_ p: MediaKeys.Press) -> Bool {
        switch p.key {
        case .volumeUp, .volumeDown, .mute:
            guard dimmer.volume != nil, AudioOutput.isMonitorWithoutVolume() else { return false }
            guard p.isDown else { return true }
            let done = { [self] in showHUD(.volume, dimmer.volume) }
            if p.key != .mute { dimmer.stepVolume(up: p.key == .volumeUp, fine: p.fine, then: done) }
            else if !p.isRepeat { dimmer.toggleMute(then: done) }
        case .brightnessUp, .brightnessDown:
            // With the MacBook open, the keys keep working on its own screen while the pointer is there.
            guard dimmer.brightness != nil, !pointerOnBuiltInScreen() else { return false }
            guard p.isDown else { return true }
            dimmer.stepBrightness(up: p.key == .brightnessUp, fine: p.fine) { [self] in showHUD(.brightness, dimmer.brightness) }
        }
        return true
    }

    private func showHUD(_ kind: LevelHUD.Kind, _ level: Dimmer.Level?) {
        guard let level else { return }
        showLevels()
        hud.show(kind, level: level.fraction, on: dimmer.externalDisplayID())
    }

    private func pointerOnBuiltInScreen() -> Bool {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
        guard let id = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
        return CGDisplayIsBuiltin(id) != 0
    }

    func applicationWillTerminate(_ n: Notification) { dimmer.restoreBlocking() }

    private func updateIcon() {
        let name: String
        switch dimmer.phase {
        case .active: name = s.enabled ? "sun.max" : "pause.circle"
        case .dimmed: name = "moon.fill"
        case .displayOff: name = "moon.zzz.fill"
        }
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "OLED Presence Dimmer")
        if s.useSensor, s.orangeWhenAway, dimmer.sensor.attentive == false {
            let orange = img?.withSymbolConfiguration(.init(paletteColors: [.systemOrange]))
            orange?.isTemplate = false // template images are always drawn in the menu bar's own color
            item.button?.image = orange
        } else {
            img?.isTemplate = true
            item.button?.image = img
        }
    }

    // Rebuilt on every open so the status lines are live.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func info(_ t: String) { let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""); i.isEnabled = false; menu.addItem(i) }
        func action(_ t: String, _ sel: Selector, on: Bool = false, tag: Int = 0, obj: Any? = nil, to m: NSMenu? = nil) {
            let i = NSMenuItem(title: t, action: sel, keyEquivalent: "")
            i.target = self; i.state = on ? .on : .off; i.tag = tag; i.representedObject = obj
            (m ?? menu).addItem(i)
        }
        func sub(_ t: String, _ build: (NSMenu) -> Void) {
            let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""); let m = NSMenu(); build(m); i.submenu = m; menu.addItem(i)
        }

        brightnessRow = nil
        volumeRow = nil
        func slider(_ row: SliderRow) -> SliderRow { let i = NSMenuItem(); i.view = row; menu.addItem(i); return row }
        if let max = dimmer.brightness?.max {
            brightnessRow = slider(SliderRow(name: "Brightness", symbol: Symbols.brightness) { [dimmer] in
                dimmer?.setBrightness(Int(($0 * Double(max)).rounded()))
            })
        }
        if let max = dimmer.volume?.max {
            volumeRow = slider(SliderRow(name: "Volume", symbol: Symbols.volume,
                                         onIcon: { [weak self] in self?.dimmer.toggleMute { self?.showLevels() } }) { [dimmer] in
                dimmer?.setVolume(Int(($0 * Double(max)).rounded()))
            })
        }
        if brightnessRow != nil || volumeRow != nil { menu.addItem(.separator()) }
        showLevels()
        dimmer.refreshLevels()

        info(dimmer.status)
        info("Presence sensor: \(dimmer.sensor.state.rawValue)")
        if !dimmer.hasDDC { info("⚠︎ No DDC — using software dimming") }
        menu.addItem(.separator())

        action("Dim Automatically", #selector(toggleEnabled), on: s.enabled)
        sub("Dim After Inactivity") { m in
            for sec in [30, 60, 120, 180, 300, 600, 900, 1800] {
                action(sec < 60 ? "\(sec) seconds" : "\(sec / 60) minute\(sec == 60 ? "" : "s")", #selector(setTimeout(_:)),
                       on: Int(s.idleTimeout) == sec, tag: sec, to: m)
            }
        }
        sub("Dim To") { m in
            for lvl in [0, 5, 10, 20, 30] {
                action("Brightness \(lvl)\(lvl == 0 ? " (darkest)" : "")", #selector(setLevel(_:)), on: s.dimLevel == lvl, tag: lvl, to: m)
            }
        }
        sub("Then Turn Display Off") { m in
            for sec in [0, 60, 300, 600, 1800] {
                action(sec == 0 ? "Never (use macOS display sleep)" : "After \(sec / 60) more minute\(sec == 60 ? "" : "s")",
                       #selector(setOff(_:)), on: Int(s.displayOffAfter) == sec, tag: sec, to: m)
            }
        }
        action("Don't Dim While Video Plays", #selector(toggleAssertions), on: s.respectAssertions)
        sub("Dimming Method") { m in
            action("Monitor brightness (DDC/CI)", #selector(setMethod(_:)), on: s.method == .hardware, obj: DimMethod.hardware.rawValue, to: m)
            action("Software (gamma) — for HDR", #selector(setMethod(_:)), on: s.method == .software, obj: DimMethod.software.rawValue, to: m)
        }
        sub("Presence Sensor (Experimental)") { m in
            action("Use AI Care sensor if it reports", #selector(toggleSensor), on: s.useSensor, to: m)
            action("Orange icon when I'm not looking", #selector(toggleOrange), on: s.orangeWhenAway, to: m)
            m.addItem(.separator())
            for sec in [15, 30, 60, 120] {
                action("Dim \(sec < 60 ? "\(sec)s" : "\(sec / 60) min") after you walk away", #selector(setAbsent(_:)),
                       on: Int(s.absentTimeout) == sec, tag: sec, to: m)
            }
        }
        menu.addItem(.separator())
        action("Volume & Brightness Keys Control Monitor", #selector(toggleKeys), on: s.mediaKeys)
        if s.mediaKeys, !keys.isWorking { action("⚠︎ Keys Need Accessibility Permission…", #selector(askPermission)) }
        action("Dim Now (move mouse to restore)", #selector(dimNow))
        action("Launch at Login", #selector(toggleLogin), on: LoginItem.isEnabled)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc private func toggleEnabled() { s.enabled.toggle(); updateIcon() }
    @objc private func setTimeout(_ i: NSMenuItem) { s.idleTimeout = TimeInterval(i.tag) }
    @objc private func setLevel(_ i: NSMenuItem) { s.dimLevel = i.tag }
    @objc private func setOff(_ i: NSMenuItem) { s.displayOffAfter = TimeInterval(i.tag) }
    @objc private func toggleAssertions() { s.respectAssertions.toggle() }
    @objc private func setMethod(_ i: NSMenuItem) { s.method = DimMethod(rawValue: i.representedObject as? String ?? "") ?? .hardware }
    @objc private func toggleSensor() { s.useSensor.toggle(); updateIcon() }
    @objc private func toggleOrange() { s.orangeWhenAway.toggle(); updateIcon() }
    @objc private func setAbsent(_ i: NSMenuItem) { s.absentTimeout = TimeInterval(i.tag) }
    @objc private func dimNow() {
        // Let the click's own mouse-up settle before dimming, or it would immediately count as activity.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.dimmer.dimNow() }
    }
    @objc private func toggleKeys() { s.mediaKeys.toggle(); s.mediaKeys ? keys.start() : keys.stop() }
    @objc private func askPermission() { MediaKeys.askForPermission() }
    @objc private func toggleLogin() { LoginItem.isEnabled.toggle() }
}

/// Per-user LaunchAgent (works for ad-hoc-signed local builds, unlike SMAppService for some setups).
enum LoginItem {
    static let label = "com.local.presencedim"
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static var isEnabled: Bool {
        get { FileManager.default.fileExists(atPath: plistURL.path) }
        set {
            if newValue {
                let plist: [String: Any] = [
                    "Label": label,
                    "ProgramArguments": [Bundle.main.executablePath ?? ""],
                    "RunAtLoad": true,
                    "LimitLoadToSessionType": "Aqua",
                    "ProcessType": "Interactive",
                ]
                try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                (plist as NSDictionary).write(to: plistURL, atomically: true)
            } else {
                try? FileManager.default.removeItem(at: plistURL)
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
signal(SIGTERM) { _ in DispatchQueue.main.async { NSApp.terminate(nil) } }
app.run()

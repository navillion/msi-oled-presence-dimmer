import AppKit
import CoreGraphics
import IOKit.pwr_mgt

/// Core logic: watch user activity (+ optional presence sensor) and dim the OLED when nobody is using it.
final class Dimmer {
    enum Phase { case active, dimmed, displayOff }

    private(set) var phase = Phase.active {
        didSet {
            guard phase != oldValue else { return }
            NSLog("PresenceDim: %@ -> %@ (idle %.1fs, saved brightness %@)", "\(oldValue)", "\(phase)",
                  Self.hardwareIdle(), savedBrightness.map(String.init) ?? "-")
            onUpdate?()
        }
    }
    private(set) var status = "Starting…"
    private(set) var savedBrightness: Int?
    var onUpdate: (() -> Void)?

    let settings = Settings.shared
    let sensor = PresenceSensor()
    let usb = MonitorUSBWatcher()
    private var ddc = DDC()                  // replaced when the monitor is reconnected; main thread only
    private let q = DispatchQueue(label: "presencedim.ddc")

    private var timer: Timer?
    private var lastIdle: TimeInterval = 0
    private var baseline = Date()            // idle is measured from max(last input, baseline)
    private var dimmedAt = Date()
    private var macInput: Int?               // monitor input-source code seen while the Mac was in use
    private var readingInput = false
    private var nextBlockerCheck = Date.distantPast
    private var cachedBlocker: String?
    private var usingGamma = false

    private let cancelLock = NSLock()
    private var cancelToken = 0

    var hasDDC: Bool { ddc != nil }

    init() {
        connect()
        sensor.onChange = { [weak self] s in self?.sensorChanged(s) }
        sensor.onAttentionChange = { [weak self] in self?.onUpdate?() }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.phase != .active { self.restore(reason: "display woke") }
            self.sensor.reactivate()
            self.connect()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.connect() }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.sensor.reactivate()
        }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: - Signals

    /// Seconds since the last real keyboard/mouse/trackpad event (includes devices on the monitor's KVM hub).
    static func hardwareIdle() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
    }

    var idle: TimeInterval { min(Self.hardwareIdle(), Date().timeIntervalSince(baseline)) }

    /// Idle time at which to dim. Once the sensor sees nobody, that's `absentTimeout` after they left
    /// (not after their last input), so a brief misreading while someone is reading doesn't dim.
    var effectiveTimeout: TimeInterval {
        guard settings.useSensor, sensor.state == .absent else { return settings.idleTimeout }
        let idleWhenLeft = max(0, idle - Date().timeIntervalSince(sensor.stateSince))
        return min(settings.idleTimeout, idleWhenLeft + settings.absentTimeout)
    }

    /// Apps holding "prevent display sleep" assertions (video players, browsers playing video, calls).
    static func displayAwakeHolders() -> [String] {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let byPid = unmanaged?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        var names: [String] = []
        for (pid, list) in byPid {
            for a in list {
                let type = a["AssertType"] as? String ?? ""
                guard type == "PreventUserIdleDisplaySleep" || type == "NoDisplaySleepAssertion" else { continue }
                if (a["AssertLevel"] as? Int ?? 255) == 0 { continue }
                let app = NSRunningApplication(processIdentifier: pid.int32Value)?.localizedName
                    ?? (a["Process Name"] as? String) ?? "pid \(pid)"
                if !names.contains(app) { names.append(app) }
            }
        }
        return names
    }

    private func blocker() -> String? {
        if Date() < nextBlockerCheck { return cachedBlocker }
        nextBlockerCheck = Date().addingTimeInterval(2)
        cachedBlocker = {
            if usb.everSeen && !usb.connected { return "monitor USB/KVM is on another computer" }
            if externalDisplayID() == nil { return "MSI monitor not detected" }
            if settings.respectAssertions {
                let holders = Self.displayAwakeHolders()
                if !holders.isEmpty { return "\(holders.joined(separator: ", ")) is keeping the display awake" }
            }
            return nil
        }()
        return cachedBlocker
    }

    // MARK: - Loop

    private func tick() {
        let idleNow = idle
        let hadInput = idleNow + 0.05 < lastIdle
        defer { lastIdle = idleNow }

        switch phase {
        case .active:
            if idleNow < 3, macInput == nil, !readingInput, let ddc { learnInput(ddc) }
            guard settings.enabled else { status = "Paused"; return }
            let timeout = effectiveTimeout
            if idleNow >= timeout {
                if let b = blocker() { status = "Not dimming: \(b)"; return }
                dim()
            } else {
                status = "Active — dims after \(fmt(timeout)) idle (idle \(fmt(idleNow)))"
            }
        case .dimmed:
            if hadInput || idleNow < 0.5 { restore(reason: "input"); return }
            let off = settings.displayOffAfter
            if off > 0, Date().timeIntervalSince(dimmedAt) >= off {
                phase = .displayOff
                status = "Display off"
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                p.arguments = ["displaysleepnow"]
                try? p.run()
            }
        case .displayOff:
            if hadInput || idleNow < 1 { restore(reason: "input") }
        }
    }

    private func sensorChanged(_ s: PresenceSensor.State) {
        onUpdate?()
        if s == .present, phase != .active, settings.useSensor { restore(reason: "you came back") }
    }

    private func learnInput(_ ddc: DDC) {
        readingInput = true
        q.async { [weak self] in
            let v = ddc.read(.inputSource)?.current
            DispatchQueue.main.async { self?.macInput = v; self?.readingInput = false }
        }
    }

    // MARK: - Brightness and volume controls

    struct Level {
        var value: Int, max: Int
        var fraction: Double { max > 0 ? Double(value) / Double(max) : 0 }
    }

    /// The monitor's own settings; nil if it doesn't offer them. While dimmed, `brightness` is the
    /// value that will be restored.
    private(set) var brightness: Level?
    private(set) var volume: Level?
    var onLevelsChange: (() -> Void)?
    private var edits = 0                    // drops readings that were overtaken by a change made here
    private var lastRead = Date.distantPast
    private var pendingWrites: [VCP: Int] = [:]
    private var connecting = false

    /// Find the monitor (again) and read its levels. The link changes when it's replugged or power cycled,
    /// and it may need a few seconds before it answers.
    private func connect(attempt: Int = 0) {
        guard !connecting else { return }
        connecting = true
        let old = ddc, seen = edits
        q.async { [weak self] in
            var link = old
            var b = link?.read(.brightness)
            if b == nil { link = DDC(); b = link?.read(.brightness) }
            let v = b == nil ? nil : link?.read(.volume)
            DispatchQueue.main.async {
                guard let self else { return }
                self.connecting = false
                self.ddc = link
                guard let b else {
                    if attempt < 5 { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.connect(attempt: attempt + 1) } }
                    return
                }
                self.store(brightness: b, volume: v, seen: seen)
                if self.phase == .active, self.savedBrightness == nil, let pending = self.settings.pendingRestore {
                    // Previous run ended while dimmed — put the brightness back.
                    self.brightness?.value = pending
                    self.send(.brightness, pending)
                    self.settings.pendingRestore = nil
                }
            }
        }
    }

    /// Re-read the levels, which can also be changed with the monitor's own buttons.
    func refreshLevels(then done: (() -> Void)? = nil) {
        let ddc = self.ddc, seen = edits, hasVolume = volume != nil
        q.async { [weak self] in
            let b = ddc?.read(.brightness), v = hasVolume ? ddc?.read(.volume) : nil
            DispatchQueue.main.async { self?.store(brightness: b, volume: v, seen: seen); done?() }
        }
    }

    private func store(brightness b: (current: Int, max: Int)?, volume v: (current: Int, max: Int)?, seen: Int) {
        guard seen == edits else { return }
        if let b, b.max > 0, phase == .active, savedBrightness == nil { brightness = Level(value: b.current, max: b.max) }
        if let v, v.max > 0 { volume = Level(value: v.current, max: v.max) }
        lastRead = Date()
        onLevelsChange?()
    }

    func setBrightness(_ value: Int) {
        guard let max = brightness?.max else { return }
        let value = min(Swift.max(value, 0), max)
        edits += 1
        brightness?.value = value
        if savedBrightness != nil { savedBrightness = value; settings.pendingRestore = value }
        if phase != .active { restore(reason: "brightness changed") }
        send(.brightness, value)
    }

    func setVolume(_ value: Int) {
        guard let max = volume?.max else { return }
        let value = min(Swift.max(value, 0), max)
        edits += 1
        volume?.value = value
        if value > 0 { settings.volumeBeforeMute = nil }
        send(.volume, value)
    }

    /// One key press: 5% (on the 5% grid), or 1% when `fine`.
    func stepBrightness(up: Bool, fine: Bool, then done: @escaping () -> Void) {
        withFreshLevels { [self] in
            if let b = brightness { setBrightness(Self.step(b, up: up, fine: fine)) }
            done()
        }
    }

    func stepVolume(up: Bool, fine: Bool, then done: @escaping () -> Void) {
        withFreshLevels { [self] in
            if up, volume?.value == 0, let before = settings.volumeBeforeMute { setVolume(before) }
            else if let v = volume { setVolume(Self.step(v, up: up, fine: fine)) }
            done()
        }
    }

    /// Muting sets the volume to 0: this monitor has no mute command (VCP 0x8D is unsupported).
    func toggleMute(then done: (() -> Void)? = nil) {
        withFreshLevels { [self] in
            if let v = volume {
                if v.value > 0 { setVolume(0); settings.volumeBeforeMute = v.value }
                else { setVolume(settings.volumeBeforeMute ?? v.max / 5) }
            }
            done?()
        }
    }

    static func step(_ l: Level, up: Bool, fine: Bool) -> Int {
        let size = fine ? 1 : max(1, l.max / 20)
        return min(l.max, max(0, up ? (l.value / size + 1) * size : (l.value - 1) / size * size))
    }

    private func withFreshLevels(_ body: @escaping () -> Void) {
        if Date().timeIntervalSince(lastRead) < 5 { lastRead = Date(); body() } else { refreshLevels(then: body) }
    }

    /// Dragging a slider produces changes faster than the monitor accepts them, so only the newest is sent.
    private func send(_ vcp: VCP, _ value: Int) {
        guard let ddc else { return }
        guard pendingWrites.updateValue(value, forKey: vcp) == nil else { return }
        q.async { [weak self] in
            guard let v = DispatchQueue.main.sync(execute: { self?.pendingWrites.removeValue(forKey: vcp) }) else { return }
            ddc.write(vcp, v)
        }
    }

    // MARK: - Dim / restore

    func dimNow() { dim() }

    private func dim() {
        guard phase == .active else { return }
        phase = .dimmed
        dimmedAt = Date()
        let target = settings.dimLevel
        status = "Dimmed — move the mouse or press a key to restore"
        guard settings.method == .hardware, let ddc else { gammaDim(); return }

        let expectInput = macInput
        let token = currentToken()
        q.async { [weak self] in
            guard let self else { return }
            if let expectInput, let cur = ddc.read(.inputSource)?.current, cur != expectInput {
                DispatchQueue.main.async {
                    // The monitor is showing another input (e.g. the KVM's other computer). Leave it alone.
                    self.phase = .active
                    self.baseline = Date()
                    self.status = "Not dimming: monitor is showing another input"
                }
                return
            }
            guard let start = ddc.read(.brightness)?.current else {
                DispatchQueue.main.async { if self.phase == .dimmed { self.gammaDim() } }
                return
            }
            DispatchQueue.main.sync {
                guard self.currentToken() == token else { return }
                self.savedBrightness = start
                self.settings.pendingRestore = start
                self.brightness?.value = start
            }
            guard start > target, self.currentToken() == token else { return }
            let steps = 6
            for i in 1...steps {
                guard self.currentToken() == token else { return }
                ddc.write(.brightness, start - (start - target) * i / steps)
                usleep(60_000)
            }
        }
    }

    func restore(reason: String) {
        guard phase != .active else { return }
        bumpToken()
        phase = .active
        baseline = Date()
        lastIdle = 0
        status = "Restored (\(reason))"
        if usingGamma {
            CGDisplayRestoreColorSyncSettings()
            usingGamma = false
        }
        guard let saved = savedBrightness, let ddc else { settings.pendingRestore = nil; return }
        let token = currentToken()
        q.async { [weak self] in
            // The panel may still be waking from display sleep; retry until it reports the right value.
            for attempt in 0..<8 {
                guard self?.currentToken() == token else { return }
                ddc.write(.brightness, saved)
                if let now = ddc.read(.brightness)?.current, now == saved { break }
                usleep(attempt < 2 ? 150_000 : 500_000)
            }
            DispatchQueue.main.async {
                guard let self, self.currentToken() == token else { return }
                self.savedBrightness = nil
                self.settings.pendingRestore = nil
            }
        }
    }

    /// Synchronous restore for app termination.
    func restoreBlocking() {
        bumpToken()
        if usingGamma { CGDisplayRestoreColorSyncSettings(); usingGamma = false }
        if let saved = savedBrightness, let ddc {
            // Not q.sync: the DDC queue may be waiting on the main thread. DDC serializes I2C itself.
            ddc.write(.brightness, saved)
            settings.pendingRestore = nil
        }
        phase = .active
    }

    private func gammaDim() {
        guard let id = externalDisplayID() else { return }
        let f: CGGammaValue = 0.25
        CGSetDisplayTransferByFormula(id, 0, f, 1, 0, f, 1, 0, f, 1)
        usingGamma = true
    }

    // MARK: - Helpers

    private func currentToken() -> Int { cancelLock.lock(); defer { cancelLock.unlock() }; return cancelToken }
    private func bumpToken() { cancelLock.lock(); cancelToken += 1; cancelLock.unlock() }

    func externalDisplayID() -> CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &n) == .success else { return nil }
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) == 0 }
    }

    func fmt(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.down))
        return s >= 60 ? String(format: "%d:%02d", s / 60, s % 60) : "\(s)s"
    }
}

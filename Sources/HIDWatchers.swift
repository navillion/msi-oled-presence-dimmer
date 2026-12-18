import Foundation
import IOKit.hid

/// The monitor's built-in "AI Care" human-presence sensor (EgisVision "HPD Sensor", USB 36ef:5450),
/// reachable when the monitor's USB-C/USB-B upstream is connected to this Mac.
///
/// It is a standard HID Sensor (usage page 0x20, Human Presence 0x11). On Windows the sensor class
/// driver powers it on; here we do the same by writing its feature report (Reporting State = All Events,
/// Power State = D0). It then reports about every 200 ms, whether or not anything changed.
///
/// The firmware numbers its selectors from 1 even though its report descriptor says they start at 0.
/// Writing the 0-based values is accepted but means "no events, power undefined", i.e. silence.
final class PresenceSensor {
    enum State: String { case notConnected = "not connected", silent = "connected, no data", present, absent }

    private(set) var state: State = .notConnected
    private(set) var stateSince = Date()
    var onChange: ((State) -> Void)?

    /// Whether the sensor thinks someone is facing the screen; nil while it isn't reporting.
    private(set) var attentive: Bool? {
        didSet { if attentive != oldValue { onAttentionChange?() } }
    }
    var onAttentionChange: (() -> Void)?

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var devices = Set<IOHIDDevice>()
    private let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var lastReport = Date.distantPast
    private var watchdog: Timer?
    private static let staleAfter: TimeInterval = 5

    init() {
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x36EF, kIOHIDProductIDKey: 0x5450] as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            Unmanaged<PresenceSensor>.fromOpaque(ctx!).takeUnretainedValue().attached(device)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            Unmanaged<PresenceSensor>.fromOpaque(ctx!).takeUnretainedValue().removed(device)
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

        // The sensor forgets its configuration when it loses power (sleep, KVM switch). Don't act on an
        // old reading: drop to "no data" and switch it on again.
        let t = Timer(timeInterval: Self.staleAfter, repeats: true) { [weak self] _ in
            guard let self, !self.devices.isEmpty,
                  Date().timeIntervalSince(self.lastReport) > Self.staleAfter else { return }
            self.set(.silent)
            self.reactivate()
        }
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    /// Re-send the power-on configuration (e.g. after system wake).
    func reactivate() { devices.forEach(activate) }

    private func set(_ s: State) {
        if s == .silent || s == .notConnected { attentive = nil }
        guard s != state else { return }
        state = s
        stateSince = Date()
        onChange?(s)
    }

    private func attached(_ device: IOHIDDevice) {
        devices.insert(device)
        if state == .notConnected { set(.silent) }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        // Raw reports, not value callbacks: those only fire on changes, so a launch while someone is
        // already sitting there would never learn the current state.
        IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, 64, { ctx, _, _, _, id, report, len in
            guard id == 1, len >= 5 else { return } // report 2 is the ambient light sensor
            Unmanaged<PresenceSensor>.fromOpaque(ctx!).takeUnretainedValue()
                .received(sensorState: report[1], presence: report[3], attention: report[4])
        }, ctx)
        activate(device)
    }

    /// Input report 1: [0]=id [1]=sensor state (2 = ready) [2]=event [3]=presence [4]=attention
    private func received(sensorState: UInt8, presence: UInt8, attention: UInt8) {
        guard sensorState == 2 else { return }
        lastReport = Date()
        set(presence != 0 ? .present : .absent)
        attentive = presence != 0 && attention != 0
    }

    private func removed(_ device: IOHIDDevice) {
        devices.remove(device)
        if devices.isEmpty { set(.notConnected) }
    }

    private func activate(_ device: IOHIDDevice) {
        // Feature report 1 layout (from the device's report descriptor):
        // [0]=id [1]=connection type [2]=flags [3]=reporting state [4]=power state [5]=sensor state
        // [6]=detection type [7..10]=report interval (ms) [11..14]=min interval
        var buf = [UInt8](repeating: 0, count: 64)
        var len = CFIndex(buf.count)
        guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &buf, &len) == kIOReturnSuccess,
              len >= 11, buf[0] == 1 else { return }
        var f = Array(buf[0..<len])
        f[3] = 2 // Reporting State: All Events (1-based, see above)
        f[4] = 2 // Power State: D0 Full Power (1-based)
        let interval = UInt32(500).littleEndian
        withUnsafeBytes(of: interval) { for i in 0..<4 { f[7 + i] = $0[i] } }
        IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 1, f, f.count)
    }
}

/// Watches for the monitor's own USB HID control interface (MSI 1462:*). When the monitor's KVM
/// switches USB to another computer, this disappears — a reliable "the Mac isn't the one being used" signal.
final class MonitorUSBWatcher {
    private(set) var connected = false
    private(set) var everSeen = false
    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var count = 0

    init() {
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x1462, kIOHIDProductIDKey: 0x3FA4] as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, _ in
            let me = Unmanaged<MonitorUSBWatcher>.fromOpaque(ctx!).takeUnretainedValue()
            me.count += 1; me.connected = true; me.everSeen = true
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, _ in
            let me = Unmanaged<MonitorUSBWatcher>.fromOpaque(ctx!).takeUnretainedValue()
            me.count = max(0, me.count - 1); me.connected = me.count > 0
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }
}

import Foundation
import IOKit.hid

/// The monitor's built-in "AI Care" human-presence sensor (EgisVision "HPD Sensor", USB 36ef:5450),
/// reachable when the monitor's USB-C/USB-B upstream is connected to this Mac.
///
/// It is a standard HID Sensor (usage page 0x20, Human Presence 0x11). On Windows the sensor class
/// driver powers it on; here we do the same by writing its feature report (Reporting State = All Events,
/// Power State = D0). Observed on firmware shipped late 2025: the sensor accepts this but never sends
/// presence data to macOS, so the app treats it as optional — idle time is the primary signal.
final class PresenceSensor {
    enum State: String { case notConnected = "not connected", silent = "connected, no data", present, absent }

    private(set) var state: State = .notConnected
    private(set) var stateSince = Date()
    var onChange: ((State) -> Void)?

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var devices = Set<IOHIDDevice>()
    private let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)

    init() {
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x36EF, kIOHIDProductIDKey: 0x5450] as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            Unmanaged<PresenceSensor>.fromOpaque(ctx!).takeUnretainedValue().attached(device)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            Unmanaged<PresenceSensor>.fromOpaque(ctx!).takeUnretainedValue().removed(device)
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// Re-send the power-on configuration (e.g. after system wake).
    func reactivate() { devices.forEach(activate) }

    private func set(_ s: State) {
        guard s != state else { return }
        state = s
        stateSince = Date()
        onChange?(s)
    }

    private func attached(_ device: IOHIDDevice) {
        devices.insert(device)
        if state == .notConnected { set(.silent) }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputValueCallback(device, { ctx, _, _, value in
            let el = IOHIDValueGetElement(value)
            guard IOHIDElementGetUsagePage(el) == 0x20, IOHIDElementGetUsage(el) == 0x04B1 else { return }
            let present = IOHIDValueGetIntegerValue(value) != 0
            Unmanaged<PresenceSensor>.fromOpaque(ctx!).takeUnretainedValue().set(present ? .present : .absent)
        }, ctx)
        activate(device)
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
        f[3] = 1 // Reporting State: All Events
        f[4] = 1 // Power State: D0 Full Power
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

import AppKit
import CoreAudio

/// Catches the keyboard's volume, mute and brightness keys. Needs Accessibility permission, because
/// macOS would otherwise also react to them (by showing that the volume can't be changed).
/// It asks only for "system defined" events, so it never sees ordinary typing.
final class MediaKeys {
    enum Key: Int { case volumeUp = 0, volumeDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7 } // NX_KEYTYPE_*
    struct Press { let key: Key, isDown: Bool, isRepeat: Bool, fine: Bool }

    /// Return true to keep the key from macOS. Called for key down and key up.
    var handler: ((Press) -> Bool)?
    var isWorking: Bool { tap != nil }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        if !AXIsProcessTrusted() { Self.askForPermission() }
        update()
        // Permission can be granted or taken away at any time, without notice.
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.update() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        removeTap()
    }

    static func askForPermission() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    static func decode(_ e: NSEvent) -> Press? {
        guard e.type == .systemDefined, e.subtype.rawValue == 8 else { return nil }
        let data = e.data1
        guard let key = Key(rawValue: (data >> 16) & 0xFFFF) else { return nil }
        return Press(key: key, isDown: (data >> 8) & 0xFF == 0x0A, isRepeat: data & 1 == 1,
                     fine: e.modifierFlags.isSuperset(of: [.option, .shift]))
    }

    private func update() {
        let trusted = AXIsProcessTrusted()
        if trusted, tap == nil { addTap() }
        if !trusted, tap != nil { removeTap() }
    }

    private func addTap() {
        let callback: CGEventTapCallBack = { _, type, event, ctx in
            let me = Unmanaged<MediaKeys>.fromOpaque(ctx!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = me.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            } else if let e = NSEvent(cgEvent: event), let press = MediaKeys.decode(e), me.handler?(press) == true {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }
        let systemDefined = CGEventMask(1 << NSEvent.EventType.systemDefined.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: systemDefined, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    private func removeTap() {
        if let tap { CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }
}

enum AudioOutput {
    /// True when sound goes to a monitor (HDMI/DisplayPort) that macOS itself can't change the volume of.
    static func isMonitorWithoutVolume() -> Bool {
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr else { return false }
        var transport = UInt32(0)
        addr.mSelector = kAudioDevicePropertyTransportType
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &transport) == noErr,
              transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort else { return false }
        addr.mSelector = kAudioDevicePropertyVolumeScalar
        addr.mScope = kAudioObjectPropertyScopeOutput
        return !(UInt32(0)...2).contains { addr.mElement = $0; return AudioObjectHasProperty(device, &addr) }
    }
}

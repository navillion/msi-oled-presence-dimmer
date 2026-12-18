import Foundation
import IOKit

// Private Apple Silicon API (same one m1ddc / BetterDisplay / Lunar use) for I2C over the display link.
@_silgen_name("IOAVServiceCreateWithService")
private func IOAVServiceCreateWithService(_ alloc: CFAllocator?, _ service: io_service_t) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOAVServiceReadI2C")
private func IOAVServiceReadI2C(_ s: CFTypeRef, _ chip: UInt32, _ offset: UInt32, _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn
@_silgen_name("IOAVServiceWriteI2C")
private func IOAVServiceWriteI2C(_ s: CFTypeRef, _ chip: UInt32, _ offset: UInt32, _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn

enum VCP: UInt8 {
    case brightness = 0x10
    case contrast = 0x12
    case inputSource = 0x60
    case volume = 0x62
}

/// DDC/CI over the first external display link. All calls are blocking; call off the main thread.
final class DDC {
    private let service: CFTypeRef
    private let lock = NSLock()

    init?() {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching("DCPAVServiceProxy"), &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        var found: CFTypeRef?
        var svc = IOIteratorNext(iter)
        while svc != 0 {
            let loc = IORegistryEntryCreateCFProperty(svc, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            if found == nil, loc == "External", let av = IOAVServiceCreateWithService(kCFAllocatorDefault, svc)?.takeRetainedValue() {
                found = av
            }
            IOObjectRelease(svc)
            svc = IOIteratorNext(iter)
        }
        guard let found else { return nil }
        service = found
    }

    func read(_ vcp: VCP) -> (current: Int, max: Int)? {
        lock.lock(); defer { lock.unlock() }
        var w: [UInt8] = [0x82, 0x01, vcp.rawValue, 0]
        w[3] = 0x6E ^ 0x51 ^ w[0] ^ w[1] ^ w[2]
        for _ in 0..<5 {
            guard IOAVServiceWriteI2C(service, 0x37, 0x51, &w, UInt32(w.count)) == kIOReturnSuccess else { usleep(40_000); continue }
            usleep(45_000)
            var r = [UInt8](repeating: 0, count: 12)
            if IOAVServiceReadI2C(service, 0x37, 0x51, &r, UInt32(r.count)) == kIOReturnSuccess,
               r[2] == 0x02, r[3] == 0x00, r[4] == vcp.rawValue {
                return (Int(r[8]) << 8 | Int(r[9]), Int(r[6]) << 8 | Int(r[7]))
            }
            usleep(40_000)
        }
        return nil
    }

    @discardableResult
    func write(_ vcp: VCP, _ value: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let v = UInt16(clamping: max(0, value))
        var w: [UInt8] = [0x84, 0x03, vcp.rawValue, UInt8(v >> 8), UInt8(v & 0xFF), 0]
        w[5] = 0x6E ^ 0x51 ^ w[0] ^ w[1] ^ w[2] ^ w[3] ^ w[4]
        var ok = false
        // Monitors occasionally drop a write; sending twice is harmless for absolute values.
        for _ in 0..<2 {
            if IOAVServiceWriteI2C(service, 0x37, 0x51, &w, UInt32(w.count)) == kIOReturnSuccess { ok = true }
            usleep(30_000)
        }
        return ok
    }
}

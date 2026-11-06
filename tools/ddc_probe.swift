import Foundation
import IOKit

typealias IOAVServiceRef = CFTypeRef
@_silgen_name("IOAVServiceCreateWithService") func IOAVServiceCreateWithService(_ alloc: CFAllocator?, _ service: io_service_t) -> Unmanaged<IOAVServiceRef>?
@_silgen_name("IOAVServiceReadI2C") func IOAVServiceReadI2C(_ s: IOAVServiceRef, _ chip: UInt32, _ offset: UInt32, _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn
@_silgen_name("IOAVServiceWriteI2C") func IOAVServiceWriteI2C(_ s: IOAVServiceRef, _ chip: UInt32, _ offset: UInt32, _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn

var iter: io_iterator_t = 0
IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching("DCPAVServiceProxy"), &iter)
var svc = IOIteratorNext(iter)
while svc != 0 {
  let loc = IORegistryEntryCreateCFProperty(svc, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
  print("DCPAVServiceProxy location=\(loc ?? "?")")
  if loc == "External", let av = IOAVServiceCreateWithService(kCFAllocatorDefault, svc)?.takeRetainedValue() {
    for vcp: UInt8 in [0x10, 0x12, 0x60, 0xD6] {
      var w: [UInt8] = [0x82, 0x01, vcp, 0]; w[3] = 0x6E ^ 0x51 ^ w[0] ^ w[1] ^ w[2]
      var ok = false
      for _ in 0..<4 {
        let wr = IOAVServiceWriteI2C(av, 0x37, 0x51, &w, 4)
        usleep(50_000)
        var r = [UInt8](repeating: 0, count: 12)
        let rr = IOAVServiceReadI2C(av, 0x37, 0x51, &r, 12)
        print(String(format: "vcp 0x%02x write=0x%x read=0x%x ", vcp, wr, rr) + r.map { String(format: "%02x", $0) }.joined(separator: " "))
        if rr == 0 && r[2] == 0x02 && r[3] == 0x00 { print("  -> current=\(Int(r[8])<<8|Int(r[9])) max=\(Int(r[6])<<8|Int(r[7]))"); ok = true; break }
        usleep(50_000)
      }
      if !ok { print("  -> no valid reply") }
    }
  }
  svc = IOIteratorNext(iter)
}

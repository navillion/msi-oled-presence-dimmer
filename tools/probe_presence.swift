import Foundation
import IOKit.hid

func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }
let mgr = IOHIDManagerCreate(kCFAllocatorDefault, 0)
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: 0x36ef, kIOHIDProductIDKey: 0x5450] as CFDictionary)
IOHIDManagerOpen(mgr, 0)
let dev = (IOHIDManagerCopyDevices(mgr) as! Set<IOHIDDevice>).first!

func getFeature(_ id: Int) -> [UInt8] {
  var buf = [UInt8](repeating: 0, count: 64); var len = CFIndex(buf.count)
  let r = IOHIDDeviceGetReport(dev, kIOHIDReportTypeFeature, id, &buf, &len)
  return r == kIOReturnSuccess ? Array(buf[0..<len]) : ["err".utf8.first!, UInt8(truncatingIfNeeded: r)]
}
var f = getFeature(1); print("feature1 before:", hex(f))
if f.count >= 15 && f[0] == 1 {
  f[3] = 2   // reporting state -> All Events (firmware counts from 1)
  f[4] = 2   // power state -> D0 Full Power (firmware counts from 1)
  if CommandLine.arguments.count > 1, let ms = UInt32(CommandLine.arguments[1]) { withUnsafeBytes(of: ms.littleEndian) { for i in 0..<4 { f[7+i] = $0[i] } } }
  let r = IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, 1, f, f.count)
  print("set:", String(format: "0x%08x", r))
}
print("feature1 after: ", hex(getFeature(1)))

let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
let start = Date()
IOHIDDeviceRegisterInputReportCallback(dev, buf, 64, { _, _, _, _, rid, report, len in
  let b = Array(UnsafeBufferPointer(start: report, count: len))
  if rid != 2 { print(String(format: "%6.1fs rid=%d ", -start.timeIntervalSinceNow, rid) + hex(b)) }
}, nil)
IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
// also poll input report 1 every 2s
Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
  var b = [UInt8](repeating: 0, count: 64); var len = CFIndex(64)
  let r = IOHIDDeviceGetReport(dev, kIOHIDReportTypeInput, 1, &b, &len); print("   feat1:", hex(getFeature(1)))
  print(String(format: "%6.1fs poll r=0x%x ", -start.timeIntervalSinceNow, r) + (r == 0 ? hex(Array(b[0..<len])) : ""))
}
RunLoop.current.run(until: Date().addingTimeInterval(Double(ProcessInfo.processInfo.environment["SECS"] ?? "12")!))

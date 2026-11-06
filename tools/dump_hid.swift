import Foundation
import IOKit.hid

let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: 0x36ef, kIOHIDProductIDKey: 0x5450] as CFDictionary)
let r = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
print("open:", String(format: "0x%08x", r))
guard let devs = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>, let dev = devs.first else { print("no device"); exit(1) }
if let d = IOHIDDeviceGetProperty(dev, kIOHIDReportDescriptorKey as CFString) as? Data {
  print("descriptor (\(d.count) bytes):")
  print(d.map { String(format: "%02x", $0) }.joined(separator: " "))
}
let els = IOHIDDeviceCopyMatchingElements(dev, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as! [IOHIDElement]
for e in els {
  let t = IOHIDElementGetType(e).rawValue
  let up = IOHIDElementGetUsagePage(e), u = IOHIDElementGetUsage(e)
  var v: Int = -999
  if t != kIOHIDElementTypeCollection.rawValue {
    var val = Unmanaged<IOHIDValue>.passUnretained(IOHIDValueCreateWithIntegerValue(nil, e, 0, 0))
    if IOHIDDeviceGetValue(dev, e, &val) == kIOReturnSuccess { v = IOHIDValueGetIntegerValue(val.takeUnretainedValue()) }
  }
  print(String(format: "type=%d page=0x%04x usage=0x%04x rid=%d size=%d count=%d min=%d max=%d val=%d",
    t, up, u, IOHIDElementGetReportID(e), IOHIDElementGetReportSize(e), IOHIDElementGetReportCount(e),
    IOHIDElementGetLogicalMin(e), IOHIDElementGetLogicalMax(e), v))
}

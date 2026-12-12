import Foundation
import IOKit.ps
import KabeCore

enum SystemPower {
  static func read() -> PowerReading {
    let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
      return PowerReading(source: .unknown, batteryPercent: nil, lowPowerMode: lowPower)
    }
    let source: PowerReading.Source
    switch IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? {
    case kIOPSBatteryPowerValue: source = .battery
    case kIOPSACPowerValue: source = .ac
    case "UPS Power": source = .ups
    default: source = .unknown
    }
    let devices = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [AnyObject] ?? []
    for device in devices {
      guard
        let properties = IOPSGetPowerSourceDescription(info, device)?.takeUnretainedValue()
          as? [String: Any],
        let percent = batteryPercent(properties)
      else { continue }
      return PowerReading(source: source, batteryPercent: percent, lowPowerMode: lowPower)
    }
    return PowerReading(source: source, batteryPercent: nil, lowPowerMode: lowPower)
  }

  static func batteryPercent(_ properties: [String: Any]) -> Int? {
    guard properties[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
      properties[kIOPSIsPresentKey] as? Bool != false,
      let current = properties[kIOPSCurrentCapacityKey] as? Int,
      let full = properties[kIOPSMaxCapacityKey] as? Int,
      full > 0, (0...full).contains(current)
    else { return nil }
    return Int(100 * Double(current) / Double(full))
  }
}

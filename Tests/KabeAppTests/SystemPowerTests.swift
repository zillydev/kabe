import Foundation
import IOKit.ps
import KabeCore
import Testing

@testable import KabeApp

@Test func internalCapacityOnly() {
  let internalBattery: [String: Any] = [
    kIOPSTypeKey: kIOPSInternalBatteryType,
    kIOPSIsPresentKey: true,
    kIOPSCurrentCapacityKey: 995,
    kIOPSMaxCapacityKey: 5000,
  ]
  #expect(SystemPower.batteryPercent(internalBattery) == 19)
  for (key, value, expected): (String, Any, Int?) in [
    (kIOPSCurrentCapacityKey, 1000, 20),
    (kIOPSCurrentCapacityKey, 0, 0),
    (kIOPSCurrentCapacityKey, -1, nil),
    (kIOPSCurrentCapacityKey, 5001, nil),
    (kIOPSMaxCapacityKey, 0, nil),
    (kIOPSIsPresentKey, false, nil),
    (kIOPSTypeKey, kIOPSUPSType, nil),
  ] {
    var description = internalBattery
    description[key] = value
    #expect(SystemPower.batteryPercent(description) == expected)
  }
  #expect(SystemPower.batteryPercent([:]) == nil)
}

@Test func nativePowerSnapshot() {
  let power = SystemPower.read()
  print(
    "Power source \(power.source.rawValue), charge \(power.batteryPercent.map(String.init) ?? "unavailable"), low power \(power.lowPowerMode)"
  )
  if let charge = power.batteryPercent { #expect((0...100).contains(charge)) }
  #expect(power.lowPowerMode == ProcessInfo.processInfo.isLowPowerModeEnabled)
}

package struct PowerReading: Codable, Equatable, Sendable {
  package enum Source: String, Codable, CaseIterable, Sendable {
    case ac, battery, ups, unknown
  }

  package let source: Source
  package let batteryPercent: Int?
  package let lowPowerMode: Bool

  package init(source: Source, batteryPercent: Int?, lowPowerMode: Bool) {
    self.source = source
    self.batteryPercent = batteryPercent
    self.lowPowerMode = lowPowerMode
  }
}

package enum PowerPolicy: String, Codable, CaseIterable, Sendable {
  case low, battery, off

  package func pauses(_ reading: PowerReading) -> Bool {
    switch self {
    case .off: false
    case .battery: reading.source == .battery
    case .low:
      reading.lowPowerMode
        || (reading.source == .battery
          && reading.batteryPercent.map { (0..<20).contains($0) } == true)
    }
  }
}

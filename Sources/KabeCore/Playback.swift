package enum PauseReason: String, Codable, CaseIterable, Sendable {
  case policy, systemSleep, displaySleep, user, battery, coverage, locked, inactive
}

package typealias PauseReasons = Set<PauseReason>

package enum PlaybackState: Equatable, Sendable {
  case stopped
  case paused(PauseReasons)
  case playing
}

package struct Playback: Sendable {
  package var loaded = false
  package var reasons: PauseReasons = []

  package init(reasons: PauseReasons = []) { self.reasons = reasons }

  package var effectiveReasons: PauseReasons {
    guard reasons.contains(.locked) else { return reasons }
    return reasons.intersection([.policy, .systemSleep, .displaySleep, .inactive])
  }

  package var state: PlaybackState {
    guard loaded else { return .stopped }
    let effective = effectiveReasons
    return effective.isEmpty ? .playing : .paused(effective)
  }
}

package struct DesktopObservation: Codable, Equatable, Sendable {
  package static let notification = "com.zillydev.kabe.desktop"
  package let videoID: String
  package let minimumCoverage: Double
  package let suspended: PauseReasons
  package let power: PowerReading?

  package init(
    videoID: String, minimumCoverage: Double, suspended: PauseReasons, power: PowerReading? = nil
  ) {
    self.videoID = videoID
    self.minimumCoverage = minimumCoverage
    self.suspended = suspended
    self.power = power
  }

}

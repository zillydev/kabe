import KabeCore
import Testing

@Test func everyCombinationRespectsPlaybackPolicy() {
  let all = PauseReason.allCases
  let maskCount = 1 << all.count
  for bits in 0..<(maskCount * 2) {
    var playback = Playback()
    playback.loaded = bits & maskCount != 0
    for (index, reason) in all.enumerated() where bits & (1 << index) != 0 {
      playback.reasons.insert(reason)
    }
    var expected = playback.reasons
    if expected.contains(.locked) {
      expected.subtract([.coverage, .locked])
    }
    let state: PlaybackState =
      !playback.loaded ? .stopped : (expected.isEmpty ? .playing : .paused(expected))
    #expect(playback.state == state, "Input mask \(bits)")
  }
}

@Test func lockKeepsBatteryAndRestoresCoverage() {
  var playback = Playback(reasons: [.coverage, .battery])
  playback.loaded = true
  #expect(playback.state == .paused([.coverage, .battery]))
  playback.reasons.insert(.locked)
  #expect(playback.state == .paused([.battery]))
  playback.reasons.remove(.battery)
  #expect(playback.state == .playing)
  playback.reasons.formUnion([.displaySleep, .systemSleep])
  playback.reasons.remove(.systemSleep)
  #expect(playback.state == .paused([.displaySleep]))
  playback.reasons.remove(.displaySleep)
  #expect(playback.state == .playing)
  playback.reasons.remove(.locked)
  #expect(playback.state == .paused([.coverage]))
  playback.loaded = false
  #expect(playback.state == .stopped)
}

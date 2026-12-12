import KabeCore
import Testing

@Test func unionMatchesPixels() {
  var seed: UInt64 = 42
  func draw(_ range: Int) -> Int {
    seed = seed &* 6_364_136_223_846_793_005 &+ 1
    return Int(seed >> 32) % range
  }
  let display = WindowRect(x: -8, y: -3, width: 10, height: 10)
  for _ in 0..<300 {
    var windows: [WindowRect] = []
    var pixels = Set<Int>()
    for _ in 0..<draw(14) {
      let x = draw(20) - 13
      let y = draw(20) - 8
      let w = draw(12)
      let h = draw(12)
      windows.append(WindowRect(x: Double(x), y: Double(y), width: Double(w), height: Double(h)))
      for row in y..<(y + h) where (-3..<7).contains(row) {
        for column in x..<(x + w) where (-8..<2).contains(column) {
          pixels.insert(10 * row + column)
        }
      }
    }
    #expect(display.coverage(windows) == Double(pixels.count))
  }
}

@Test func everyDisplayMustBeCovered() {
  let left = WindowRect(x: -100, y: 10, width: 100, height: 100)
  let right = WindowRect(x: 0, y: 0, width: 100, height: 100)
  let spanning = WindowRect(x: -100, y: 0, width: 190, height: 110)
  var cache = Coverage()
  #expect(cache.update(displays: [left, right], windows: [left, left]) == true)
  #expect(cache.minimumPercent == 0)
  #expect(cache.update(displays: [left, right], windows: [spanning, left]) == true)
  #expect(cache.minimumPercent == 90)
  #expect(cache.update(displays: [left, right], windows: [spanning, left]) == false)
  #expect(cache.update(displays: [left], windows: [spanning, left]) == true)
  #expect(cache.minimumPercent == 100)
  #expect(cache.update(displays: [], windows: [spanning]) == true)
  #expect(cache.minimumPercent == 0)
}

@Test func desktopPausesAreIndependent() {
  let movie = VideoFile(id: "a", container: .mov, name: "m")
  let play = WallpaperRequest(id: "play", video: movie, paused: false)
  let pause = WallpaperRequest(id: "pause", video: movie, paused: true, coverageThreshold: 91)
  var flags: PauseReasons = []
  func sample() -> DesktopObservation {
    DesktopObservation(videoID: "a", minimumCoverage: 90, suspended: flags)
  }
  #expect(play.pauseReasons(sample()) == [.coverage])
  #expect(pause.pauseReasons(sample()) == [.user])
  #expect(play.samplingInterval(sample()) == 1)
  #expect(pause.samplingInterval(sample()) == 15)
  flags = [.locked, .systemSleep, .displaySleep, .inactive]
  #expect(play.samplingInterval(sample()) == nil)
  flags.remove(.systemSleep)
  #expect(play.pauseReasons(sample()) == [.locked, .inactive, .displaySleep, .coverage])
  #expect(play.samplingInterval(sample()) == nil)
  flags.remove(.locked)
  flags.remove(.inactive)
  #expect(pause.pauseReasons(sample()) == [.user, .displaySleep])
  let stale = DesktopObservation(videoID: "b", minimumCoverage: 100, suspended: flags)
  #expect(play.pauseReasons(stale).isEmpty)
  #expect(pause.pauseReasons(stale) == [.user])
}

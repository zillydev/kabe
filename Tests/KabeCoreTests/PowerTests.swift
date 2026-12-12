import KabeCore
import Testing

@Test func batteryPolicyMatrix() {
  for source in PowerReading.Source.allCases {
    for charge: Int? in [nil, 0, 1, 19, 20, 21, 80, 100] {
      for lowPower in [false, true] {
        let power = PowerReading(source: source, batteryPercent: charge, lowPowerMode: lowPower)
        let onBattery = source == .battery
        #expect(!PowerPolicy.off.pauses(power))
        #expect(PowerPolicy.battery.pauses(power) == onBattery)
        let lowCharge = [0, 1, 19].contains(charge ?? -1)
        #expect(PowerPolicy.low.pauses(power) == (lowPower || (onBattery && lowCharge)))
      }
    }
  }
}

@Test func powerHoldsComposeWithDesktopPauses() {
  let video = VideoFile(id: "a", container: .mov, name: "m")
  let play = WallpaperRequest(id: "x", video: video, paused: false)
  let pause = WallpaperRequest(id: "y", video: video, paused: true)
  let off = WallpaperRequest(id: "z", video: video, paused: false, powerPolicy: .off)
  func sample(
    _ source: PowerReading.Source, covered: Bool = false,
    suspended: PauseReasons = [], id: String = "a"
  ) -> DesktopObservation {
    DesktopObservation(
      videoID: id, minimumCoverage: covered ? 90 : 10, suspended: suspended,
      power: PowerReading(source: source, batteryPercent: 19, lowPowerMode: false))
  }
  #expect(play.pauseReasons(sample(.battery)) == [.battery])
  #expect(play.samplingInterval(sample(.battery)) == 15)
  #expect(play.pauseReasons(sample(.battery, id: "stale")).isEmpty)
  #expect(play.pauseReasons(sample(.battery, covered: true)) == [.battery, .coverage])
  #expect(play.pauseReasons(sample(.ac, covered: true)) == [.coverage])
  #expect(play.samplingInterval(sample(.ac, covered: true)) == 1)
  #expect(off.pauseReasons(sample(.battery, covered: true)) == [.coverage])
  #expect(pause.pauseReasons(sample(.battery)) == [.user, .battery])
  #expect(pause.pauseReasons(sample(.ac)) == [.user])
  #expect(play.pauseReasons(sample(.ac, suspended: [.locked])) == [.locked])
  #expect(play.samplingInterval(sample(.battery, suspended: [.displaySleep])) == nil)
  #expect(play.pauseReasons(sample(.ac)).isEmpty)
}

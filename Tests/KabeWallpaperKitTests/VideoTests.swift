import AVFoundation
import Foundation
import QuartzCore
import Testing

@testable import KabeWallpaperKit

@Test func continuousTimestamps() throws {
  var loop = LoopTimeline()
  func t(_ value: Int64) -> CMTime { CMTime(value: value, timescale: 600) }
  #expect(throws: CocoaError.self) { try loop.finish() }
  for index in 0..<100 {
    let start = Int64(index) * 66
    #expect(try loop.append(t(100), duration: t(20)) == t(start))
    #expect(try loop.append(t(120), duration: t(25)) == t(start + 20))
    #expect(try loop.append(t(145), duration: t(21)) == t(start + 45))
    #expect(try loop.finish() == t(66))
  }
  _ = try loop.append(t(42), duration: t(20))
  #expect(throws: CocoaError.self) { try loop.append(t(42), duration: t(20)) }
}

@Test func frameReorderQueueSortsBFrames() throws {
  var buffer: CVPixelBuffer?
  try #require(
    CVPixelBufferCreate(
      kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
  let pixel = try #require(buffer)
  func t(_ v: Int64) -> CMTime { CMTime(value: v, timescale: 600) }
  var queue = FrameReorderQueue()
  // No B-frames: immediate zero-depth pass-through.
  queue.observeInput(pts: t(10), dts: t(10))
  queue.push(.init(pts: t(10), duration: t(20), buffer: pixel))
  #expect(queue.popReady().map(\.pts) == [t(10)])

  // B-frame stream (PTS > DTS): reorders out-of-order frames into strict PTS order.
  var emitted: [CMTime] = []
  for (pts, dts) in [
    (100, 100), (160, 120), (120, 140), (140, 160), (220, 180), (180, 200), (200, 220),
  ] {
    queue.observeInput(pts: t(Int64(pts)), dts: t(Int64(dts)))
    queue.push(.init(pts: t(Int64(pts)), duration: t(20), buffer: pixel))
    emitted.append(contentsOf: queue.popReady().map(\.pts))
  }
  emitted.append(contentsOf: queue.popReady(flushAll: true).map(\.pts))
  #expect(emitted == [100, 120, 140, 160, 180, 200, 220].map { t(Int64($0)) })
}

@MainActor private func waitFor(_ condition: () throws -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(6)
  while try !condition() {
    guard ContinuousClock.now < deadline else { throw CocoaError(.coderValueNotFound) }
    try await Task.sleep(for: .milliseconds(20))
  }
}

@Test @MainActor func moviePlayback() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mp4")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MovieFixture.write(to: url)
  let renderer = try VideoRenderer(url: url)
  defer { renderer.stop() }
  let surface = try RemoteSurface(destination: Destination(request: nil))
  let layer = surface.displayLayer(clock: renderer.clock)
  #expect(layer.videoGravity == .resizeAspectFill)
  #expect(layer.frame == surface.layer.bounds)
  CATransaction.flush()
  renderer.configure([layer], reasons: [])
  try await waitFor { renderer.status.loops >= 2 || renderer.status.error != nil }
  let playing = renderer.status
  try #require(playing.error == nil)
  #expect(playing.rate == 1)
  #expect(playing.frames >= 24)
  #expect(Double(playing.frames) / 24 - playing.seconds < 0.30)
  let lead = try #require(playing.minimumLoopLeadSeconds)
  #expect(lead > 0 && lead <= 0.24)
  renderer.configure([layer], reasons: [.coverage])
  let frozen = renderer.status
  let visible = try #require(renderer.snapshotFrame)
  #expect(visible.time.seconds <= frozen.seconds)
  #expect(frozen.seconds - visible.time.seconds < 1.0 / 24)
  #expect(frozen.rate == 0)
  try await Task.sleep(for: .milliseconds(320))
  #expect(layer.sampleBufferRenderer.status == .rendering)
  #expect(layer.isReadyForDisplay)
  #expect(renderer.status.frames == frozen.frames)
  #expect(renderer.status.seconds == frozen.seconds)
  #expect(renderer.snapshotFrame?.time == visible.time)
  renderer.configure([layer], reasons: [])
  try await waitFor { renderer.status.frames > frozen.frames }
  #expect(renderer.status.seconds > frozen.seconds)
  // Hold paused long enough to exercise decoder teardown and seek-based resume.
  renderer.configure([layer], reasons: [.coverage])
  let longFrozen = renderer.status
  try await Task.sleep(for: .milliseconds(1050))
  #expect(layer.isReadyForDisplay)
  #expect(renderer.status.frames == longFrozen.frames)
  #expect(renderer.status.seconds == longFrozen.seconds)
  #expect(renderer.snapshotFrame != nil)
  renderer.configure([layer], reasons: [])
  try await waitFor { renderer.status.frames > longFrozen.frames + 12 }
  #expect(renderer.status.seconds > longFrozen.seconds)
  #expect(renderer.status.error == nil)
  renderer.configure([layer], reasons: [.coverage])
  renderer.stop()
  let end = renderer.status
  try await Task.sleep(for: .milliseconds(80))
  #expect(renderer.status.frames == end.frames)
  #expect(renderer.status.rate == 0)
  #expect(renderer.snapshotFrame == nil)
}

@Test @MainActor func normalPlaybackWritesNoStatusFile() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let id = UUID().uuidString
  try await MovieFixture.write(to: directory.appendingPathComponent(id + ".mp4"))
  let control = directory.appendingPathComponent("control.json")
  let status = directory.appendingPathComponent("status.json")
  let message = #"{"id":"play","video":{"id":"\#(id)","container":"mp4","name":"movie.mp4"}}"#
  try Data(message.utf8).write(to: control, options: .atomic)
  let host = WallpaperHost(directory: directory)
  _ = try host.acquire("desktop" as NSString, request: nil)
  try await Task.sleep(for: .milliseconds(700))
  #expect(!FileManager.default.fileExists(atPath: status.path))
  try host.invalidate("desktop" as NSString)
  #expect(!FileManager.default.fileExists(atPath: status.path))
}

@Test @MainActor func wallpaperVideoLifecycle() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let host = WallpaperHost(directory: directory, diagnostics: true)
  let control = directory.appendingPathComponent("control.json")
  let status = directory.appendingPathComponent("status.json")
  func read() throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(contentsOf: status)) as? [String: Any])
  }
  func play(_ file: String) throws {
    let message = """
      {"id":"play","video":{"id":"\(file)","container":"mp4","name":"movie.mp4"}}
      """
    try Data(message.utf8).write(to: control, options: .atomic)
    host.refresh()
  }
  let first = UUID().uuidString
  try play(first)
  _ = try host.acquire("desktop" as NSString, request: nil)
  try await waitFor { (try read()["playback"] as? [String: Any])?["error"] != nil }
  let next = UUID().uuidString
  try await MovieFixture.write(to: directory.appendingPathComponent(next + ".mp4"))
  try play(next)
  try await waitFor { (try read()["playback"] as? [String: Any])?["rate"] as? Double == 1 }
  let fd = open(directory.path, O_RDONLY)
  try #require(fd >= 0)
  defer { close(fd) }
  try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
  func observe(_ reasons: [String], percent: Double, power: [String: Any]? = nil) throws {
    var report: [String: Any] = [
      "videoID": next, "suspended": reasons, "minimumCoverage": percent,
    ]
    report["power"] = power
    let data = try JSONSerialization.data(withJSONObject: report)
    try data.write(to: directory.appendingPathComponent("desktop.json"), options: .atomic)
    host.refresh()
  }
  let lowBattery: [String: Any] = [
    "source": "battery", "batteryPercent": 19, "lowPowerMode": false,
  ]
  let lowMode: [String: Any] = ["source": "ac", "batteryPercent": 30, "lowPowerMode": true]
  try observe([], percent: 0, power: lowBattery)
  let frozen = try #require(try read()["playback"] as? [String: Any])
  #expect(frozen["rate"] as? Double == 0)
  #expect(try read()["pausedReasons"] as? [String] == ["battery"])
  #expect(try (read()["power"] as? [String: Any])?["batteryPercent"] as? Int == 19)
  try await Task.sleep(for: .milliseconds(300))
  try observe([], percent: 95, power: lowMode)
  #expect(try read()["pausedReasons"] as? [String] == ["battery", "coverage"])
  let unchanged = try #require(try read()["playback"] as? [String: Any])
  #expect(unchanged["frames"] as? Int == frozen["frames"] as? Int)
  #expect(unchanged["seconds"] as? Double == frozen["seconds"] as? Double)
  try observe(
    [], percent: 0, power: ["source": "battery", "batteryPercent": 20, "lowPowerMode": false])
  let count = try #require(frozen["frames"] as? Int)
  try await waitFor { ((try read()["playback"] as? [String: Any])?["frames"] as? Int ?? 0) > count }
  #expect(try read()["pausedReasons"] as? [String] == [])
  try observe(["locked", "displaySleep"], percent: 95)
  let held = try #require(try read()["playback"] as? [String: Any])
  #expect(held["rate"] as? Double == 0)
  #expect(try read()["pausedReasons"] as? [String] == ["displaySleep"])
  #expect(try read()["lockScreenActive"] as? Bool == true)
  try observe(["displaySleep"], percent: 10)
  try await Task.sleep(for: .milliseconds(160))
  let sleeping = try #require(try read()["playback"] as? [String: Any])
  #expect(sleeping["frames"] as? Int == held["frames"] as? Int)
  #expect(sleeping["seconds"] as? Double == held["seconds"] as? Double)
  #expect(try read()["pausedReasons"] as? [String] == ["displaySleep"])
  try observe(["locked"], percent: 95, power: lowBattery)
  #expect(try (read()["playback"] as? [String: Any])?["rate"] as? Double == 0)
  #expect(try read()["pausedReasons"] as? [String] == ["battery"])
  try observe(["locked"], percent: 95)
  #expect(try (read()["playback"] as? [String: Any])?["rate"] as? Double == 1)
  #expect(try read()["pausedReasons"] as? [String] == [])
  try observe([], percent: 95, power: lowBattery)
  #expect(try read()["lockScreenActive"] as? Bool == false)
  #expect(try read()["pausedReasons"] as? [String] == ["battery", "coverage"])
  #expect(try (read()["playback"] as? [String: Any])?["rate"] as? Double == 0)
  try observe([], percent: 10)
  #expect(try (read()["playback"] as? [String: Any])?["rate"] as? Double == 1)
  try observe(["systemSleep"], percent: 0)
  #expect(try (read()["playback"] as? [String: Any])?["rate"] as? Double == 0)
  try #require(flock(fd, LOCK_UN) == 0)
  host.refresh()
  #expect(try (read()["playback"] as? [String: Any])?["rate"] as? Double == 1)
  try host.invalidate("desktop" as NSString)
  #expect(try read()["playback"] == nil)
  _ = try host.acquire("desktop" as NSString, request: nil)
  try Data(#"{"id":"probe","color":"coral"}"#.utf8).write(to: control, options: .atomic)
  host.refresh()
  try await Task.sleep(for: .milliseconds(100))
  #expect(try read()["playback"] == nil)
  #expect(try read()["contexts"] as? Int == 1)
}

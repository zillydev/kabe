import AVFoundation
import Foundation
import QuartzCore
import Testing
import os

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

@Test func loopTimelineReanchorsWhenClockAdvances() throws {
  var loop = LoopTimeline()
  func t(_ value: Int64) -> CMTime { CMTime(value: value, timescale: 600) }
  #expect(try loop.append(t(100), duration: t(20)) == t(0))
  #expect(try loop.append(t(120), duration: t(20)) == t(20))
  #expect(loop.end == t(40))
  let ignoredPast = loop.reanchor(to: t(30))
  #expect(!ignoredPast)
  let ignoredEqual = loop.reanchor(to: t(40))
  #expect(!ignoredEqual)
  let reanchored = loop.reanchor(to: t(600))
  #expect(reanchored)
  #expect(loop.end == t(600))
  #expect(try loop.append(t(140), duration: t(20)) == t(600))
  #expect(try loop.append(t(160), duration: t(20)) == t(620))
}

private final class FakeSampleBufferTarget: SampleBufferTarget, @unchecked Sendable {
  private let lock = NSLock()
  private var ready = true
  private var flushes = 0
  private var enqueuedPTS: [Double] = []
  private var stallAfterFrames: Int?
  private let recoverOnFlush: Bool
  private let onFlush: (@Sendable () -> Void)?

  init(
    stallAfterFrames: Int? = nil, recoverOnFlush: Bool = true,
    onFlush: (@Sendable () -> Void)? = nil
  ) {
    self.stallAfterFrames = stallAfterFrames
    self.recoverOnFlush = recoverOnFlush
    self.onFlush = onFlush
  }

  var isReadyForMoreMediaData: Bool { lock.withLock { ready } }
  var requiresFlushToResumeDecoding: Bool { false }
  var status: AVQueuedSampleBufferRenderingStatus { .rendering }
  var error: (any Error)? { nil }
  var flushCount: Int { lock.withLock { flushes } }
  var timestamps: [Double] { lock.withLock { enqueuedPTS } }

  func setReady(_ value: Bool) {
    lock.withLock { ready = value }
  }

  func enqueue(_ sampleBuffer: CMSampleBuffer) {
    lock.withLock {
      enqueuedPTS.append(CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds)
      if let limit = stallAfterFrames, enqueuedPTS.count == limit {
        ready = false
        stallAfterFrames = nil
      }
    }
  }

  func flush() {
    lock.withLock {
      flushes += 1
      if recoverOnFlush { ready = true }
    }
    onFlush?()
  }
}

@Test @MainActor func stalledRendererFlushesAndReanchors() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mp4")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MovieFixture.write(to: url, width: 160, height: 90, frames: 48)
  let renderer = try VideoRenderer(url: url, stallTimeout: .milliseconds(200))
  defer { renderer.stop() }
  let clock = renderer.clock
  let flushTime = OSAllocatedUnfairLock<Double?>(initialState: nil)
  let target = FakeSampleBufferTarget(
    stallAfterFrames: 6, recoverOnFlush: true,
    onFlush: {
      flushTime.withLock { $0 = CMTimebaseGetTime(clock).seconds }
    })
  renderer.configureTargets([target], reasons: [])
  try await waitFor { target.flushCount >= 1 && target.timestamps.count >= 12 }
  #expect(renderer.stallFlushCount >= 1)
  #expect(renderer.status.error == nil)
  #expect(renderer.status.rate == 1)
  let stamps = target.timestamps
  #expect(stamps.count >= 12)
  for index in 1..<stamps.count {
    #expect(stamps[index] > stamps[index - 1])
  }
  let flushedAt = try #require(flushTime.withLock { $0 })
  // Resumed frame lands at or after the clock time at flush instead of stamping stale past PTS.
  #expect(stamps[6] >= flushedAt)
  #expect(stamps[6] - stamps[5] > 1.0 / 24.0)
}

@Test @MainActor func permanentlyStalledRendererFailsAndNotifies() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mp4")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MovieFixture.write(to: url, width: 160, height: 90, frames: 24)
  let target = FakeSampleBufferTarget(stallAfterFrames: 3, recoverOnFlush: false)
  let stallCallbacks = OSAllocatedUnfairLock(initialState: 0)
  let renderer = try VideoRenderer(
    url: url, stallTimeout: .milliseconds(60),
    onFailure: { stallCallbacks.withLock { $0 += 1 } })
  defer { renderer.stop() }
  renderer.configureTargets([target], reasons: [])
  try await waitFor { renderer.hasFailed && stallCallbacks.withLock { $0 == 1 } }
  #expect(target.flushCount == 1)
  #expect(renderer.stallFlushCount == 1)
  #expect(renderer.status.rate == 0)
  #expect(renderer.status.error != nil)
}

@Test @MainActor func pauseDuringTransientBackpressureDoesNotStall() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mp4")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MovieFixture.write(to: url, width: 160, height: 90, frames: 36)
  let target = FakeSampleBufferTarget(stallAfterFrames: 4, recoverOnFlush: true)
  let renderer = try VideoRenderer(
    url: url, teardownDelay: .seconds(5), stallTimeout: .milliseconds(80))
  defer { renderer.stop() }
  renderer.configureTargets([target], reasons: [])
  try await waitFor { target.timestamps.count >= 4 && !target.isReadyForMoreMediaData }
  renderer.configureTargets([target], reasons: [.coverage])
  try await Task.sleep(for: .milliseconds(250))
  #expect(target.flushCount == 0)
  #expect(!renderer.hasFailed)
  target.setReady(true)
  renderer.configureTargets([target], reasons: [])
  try await waitFor { target.timestamps.count >= 10 }
  #expect(target.flushCount == 0)
  #expect(renderer.status.error == nil)
}

@Test @MainActor func wallpaperHostRebuildsRendererAfterPermanentStall() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let id = UUID().uuidString
  try await MovieFixture.write(
    to: directory.appendingPathComponent(id + ".mp4"), width: 160, height: 90, frames: 36)
  let control = directory.appendingPathComponent("control.json")
  let message = #"{"id":"play","video":{"id":"\#(id)","container":"mp4","name":"movie.mp4"}}"#
  try Data(message.utf8).write(to: control, options: .atomic)
  let host = WallpaperHost(
    directory: directory, diagnostics: true, stallTimeout: .milliseconds(60),
    recoveryDelay: .milliseconds(50))
  _ = try host.acquire("desktop" as NSString, request: nil)
  defer { try? host.invalidate("desktop" as NSString) }
  try await waitFor { (host.renderer?.status.frames ?? 0) >= 4 }
  let initial = try #require(host.renderer)
  let stuck = FakeSampleBufferTarget(recoverOnFlush: false)
  stuck.setReady(false)
  initial.configureTargets([stuck], reasons: [])
  try await waitFor {
    guard let current = host.renderer, current !== initial else { return false }
    return current.status.frames >= 4 && current.status.rate == 1 && current.status.error == nil
  }
  #expect(initial.hasFailed)
  #expect(stuck.flushCount == 1)
}

@Test @MainActor func clockJumpMidPlaybackReanchorsTimeline() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mp4")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MovieFixture.write(to: url, width: 160, height: 90, frames: 48)
  let renderer = try VideoRenderer(url: url)
  defer { renderer.stop() }
  let surface = try RemoteSurface(destination: Destination(request: nil))
  let layer = surface.displayLayer(clock: renderer.clock)
  CATransaction.flush()
  renderer.configure([layer], reasons: [])
  try await waitFor { renderer.status.frames >= 6 }
  let before = renderer.status
  let jumped = CMTime(seconds: before.seconds + 5.0, preferredTimescale: 600)
  try #require(CMTimebaseSetTime(renderer.clock, time: jumped) == noErr)
  try await Task.sleep(for: .milliseconds(350))
  let after = renderer.status
  #expect(after.error == nil)
  #expect(after.rate == 1)
  // Re-anchoring avoids bursting ~120 stale frames to catch up across the 5-second jump.
  #expect(after.frames > before.frames)
  #expect(after.frames - before.frames < 30)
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
    queue.observeInput(pts: t(Int64(pts)), dts: t(Int64(dts)), duration: t(20))
    queue.push(.init(pts: t(Int64(pts)), duration: t(20), buffer: pixel))
    emitted.append(contentsOf: queue.popReady().map(\.pts))
  }
  emitted.append(contentsOf: queue.popReady(flushAll: true).map(\.pts))
  #expect(emitted == [100, 120, 140, 160, 180, 200, 220].map { t(Int64($0)) })

  // Deep 6-frame B-pyramid (depth > 4) scales maxDepth dynamically and maintains monotonic PTS.
  var deep = FrameReorderQueue()
  let deepStream: [(Int64, Int64)] = [
    (0, 0), (140, 20), (80, 40), (40, 60), (20, 80), (60, 100), (120, 120), (100, 140),
    (280, 160), (220, 180), (180, 200), (160, 220), (200, 240), (260, 260), (240, 280),
  ]
  var deepEmitted: [CMTime] = []
  for (pts, dts) in deepStream {
    deep.observeInput(pts: t(pts), dts: t(dts), duration: t(20))
    deep.push(.init(pts: t(pts), duration: t(20), buffer: pixel))
    deepEmitted.append(contentsOf: deep.popReady().map(\.pts))
  }
  deepEmitted.append(contentsOf: deep.popReady(flushAll: true).map(\.pts))
  #expect(deep.maxDepth >= 7)
  #expect(deepEmitted == (0..<15).map { t(Int64($0 * 20)) })
}

@Test @MainActor func bFrameMovieLoopsCleanly() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mp4")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MovieFixture.write(
    to: url, width: 320, height: 180, frames: 36, allowFrameReordering: true)
  let renderer = try VideoRenderer(url: url)
  defer { renderer.stop() }
  let surface = try RemoteSurface(destination: Destination(request: nil))
  let layer = surface.displayLayer(clock: renderer.clock)
  CATransaction.flush()
  renderer.configure([layer], reasons: [])
  try await waitFor {
    renderer.status.loops >= 1 && renderer.status.frames >= 48 || renderer.status.error != nil
  }
  try #require(renderer.status.error == nil)
  #expect(renderer.status.rate == 1)
  #expect(renderer.status.loops >= 1)
}

@Test @MainActor func pauseTeardownReleasesDecoderAndSeekResumes() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mp4")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MovieFixture.write(to: url, width: 160, height: 90, frames: 48)
  let renderer = try VideoRenderer(url: url, teardownDelay: .milliseconds(150))
  defer { renderer.stop() }
  let surface = try RemoteSurface(destination: Destination(request: nil))
  let layer = surface.displayLayer(clock: renderer.clock)
  CATransaction.flush()
  renderer.configure([layer], reasons: [])
  try await waitFor { renderer.status.frames >= 10 && renderer.isDecoderActive }
  #expect(renderer.decoderReleaseCount == 0)

  renderer.configure([layer], reasons: [.coverage])
  let frozen = renderer.status
  try await waitFor { renderer.decoderReleaseCount >= 1 && !renderer.isDecoderActive }
  #expect(renderer.status.frames == frozen.frames)
  #expect(renderer.status.seconds == frozen.seconds)
  #expect(renderer.snapshotFrame != nil)

  renderer.configure([layer], reasons: [])
  try await waitFor { renderer.status.frames > frozen.frames + 10 && renderer.isDecoderActive }
  let resumedAt = try #require(renderer.lastResumeTimeSeconds)
  #expect(resumedAt > 0)
  #expect(renderer.status.error == nil)
}

@Test @MainActor func openGOPMovieResumesPastTheFirstKeyframe() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mp4")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MovieFixture.write(
    to: url, width: 320, height: 180, frames: 72, codec: .hevc, keyFrameInterval: 12,
    allowFrameReordering: true)
  try MovieFixture.hideOpenGOPs(in: url)
  let target = FakeSampleBufferTarget()
  let renderer = try VideoRenderer(url: url, teardownDelay: .milliseconds(50))
  defer { renderer.stop() }
  for (cycle, frames) in [16, 30, 45, 58].enumerated() {
    renderer.configureTargets([target], reasons: [])
    try await waitFor { target.timestamps.count >= frames || renderer.hasFailed }
    renderer.configureTargets([target], reasons: [.coverage])
    try await waitFor { renderer.decoderReleaseCount > cycle || renderer.hasFailed }
    try #require(renderer.status.error == nil)
    let held = target.timestamps.count
    renderer.configureTargets([target], reasons: [])
    try await waitFor { target.timestamps.count >= held + 4 || renderer.hasFailed }
    try #require(renderer.status.error == nil)
    #expect((renderer.lastResumeTimeSeconds ?? 0) > 0.5)
  }
  let stamps = target.timestamps
  for index in 1..<stamps.count {
    #expect(abs(stamps[index] - stamps[index - 1] - 1.0 / 24) < 0.001)
  }
}

@Test @MainActor func surfaceAddedWhilePausedShowsTheHeldFrame() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mp4")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MovieFixture.write(to: url, width: 160, height: 90, frames: 48)
  let renderer = try VideoRenderer(url: url, teardownDelay: .milliseconds(50))
  defer { renderer.stop() }
  let first = FakeSampleBufferTarget()
  renderer.configureTargets([first], reasons: [])
  try await waitFor { first.timestamps.count >= 10 }
  renderer.configureTargets([first], reasons: [.battery])

  // One joins before the decoder teardown and one after it.
  let early = FakeSampleBufferTarget()
  renderer.configureTargets([first, early], reasons: [.battery])
  try await waitFor { renderer.decoderReleaseCount == 1 }
  let late = FakeSampleBufferTarget()
  renderer.configureTargets([first, early, late], reasons: [.battery])
  let held = try #require(renderer.snapshotFrame).time.seconds
  #expect(early.timestamps.first == held)
  #expect(late.timestamps == [held])

  // Reconfiguring the same surfaces must not enqueue the frame again.
  let counts = [first, early, late].map(\.timestamps.count)
  renderer.configureTargets([first, early, late], reasons: [.battery, .coverage])
  #expect([first, early, late].map(\.timestamps.count) == counts)

  renderer.configureTargets([first, early, late], reasons: [])
  try await waitFor { late.timestamps.count >= 6 }
  #expect(Array(first.timestamps.suffix(5)) == Array(late.timestamps.suffix(5)))
  for stamps in [first, early, late].map(\.timestamps) {
    #expect(stamps == stamps.sorted() && Set(stamps).count == stamps.count)
  }
}

@Test @MainActor func wallpaperHostRebuildsRendererAfterDecodeFailure() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let id = UUID().uuidString
  let movie = directory.appendingPathComponent(id + ".mp4")
  try Data("not a movie".utf8).write(to: movie)
  let readable = movie.appendingPathExtension("tmp.mp4")
  try await MovieFixture.write(to: readable, frames: 36)
  let message = #"{"id":"play","video":{"id":"\#(id)","container":"mp4","name":"movie.mp4"}}"#
  try Data(message.utf8).write(
    to: directory.appendingPathComponent("control.json"), options: .atomic)
  let host = WallpaperHost(directory: directory, recoveryDelay: .milliseconds(400))
  _ = try host.acquire("desktop" as NSString, request: nil)
  defer { try? host.invalidate("desktop" as NSString) }
  try await waitFor { host.renderer?.hasFailed == true }
  _ = try FileManager.default.replaceItemAt(movie, withItemAt: readable)
  try await waitFor { (host.renderer?.status.frames ?? 0) >= 4 }
  #expect(host.renderer?.status.error == nil)
}

@Test @MainActor func multiDisplayPlaybackStaysInSync() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mp4")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MovieFixture.write(to: url)
  let renderer = try VideoRenderer(url: url)
  defer { renderer.stop() }
  let primary = try RemoteSurface(
    destination: Destination(size: CGSize(width: 320, height: 180), scale: 1))
  let secondary = try RemoteSurface(
    destination: Destination(size: CGSize(width: 240, height: 135), scale: 2))
  let layers = [
    primary.displayLayer(clock: renderer.clock),
    secondary.displayLayer(clock: renderer.clock),
  ]
  CATransaction.flush()
  renderer.configure(layers, reasons: [])
  try await waitFor { renderer.status.loops >= 1 || renderer.status.error != nil }
  try #require(renderer.status.error == nil)
  #expect(layers[0].isReadyForDisplay)
  #expect(layers[1].isReadyForDisplay)
  #expect(layers[0].sampleBufferRenderer.status == .rendering)
  #expect(layers[1].sampleBufferRenderer.status == .rendering)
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
  try Data("not-valid-json".utf8).write(to: control, options: .atomic)
  host.refresh()
  #expect(try read()["contexts"] as? Int == 1)
  try host.invalidate("desktop" as NSString)
  #expect(try read()["playback"] == nil)
}

@Test @MainActor func deadCompanionReleasesItsPause() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let id = UUID().uuidString
  try await MovieFixture.write(to: directory.appendingPathComponent(id + ".mp4"), frames: 36)
  let message = #"{"id":"play","video":{"id":"\#(id)","container":"mp4","name":"movie.mp4"}}"#
  try Data(message.utf8).write(
    to: directory.appendingPathComponent("control.json"), options: .atomic)
  let covered = #"{"videoID":"\#(id)","suspended":[],"minimumCoverage":95}"#
  try Data(covered.utf8).write(
    to: directory.appendingPathComponent("desktop.json"), options: .atomic)
  let companion = open(directory.path, O_RDONLY | O_CLOEXEC)
  defer { close(companion) }
  try #require(flock(companion, LOCK_EX | LOCK_NB) == 0)

  let asleep = OSAllocatedUnfairLock(initialState: true)
  let host = WallpaperHost(
    directory: directory, companionCheckInterval: .milliseconds(40),
    displayIsAsleep: { asleep.withLock { $0 } })
  _ = try host.acquire("desktop" as NSString, request: nil)
  defer { try? host.invalidate("desktop" as NSString) }
  try await waitFor { host.renderer?.status.frames == 1 }
  try await Task.sleep(for: .milliseconds(200))
  #expect(host.renderer?.status.rate == 0)

  // Nothing announces the loss: a dead companion posts no notification.
  try #require(flock(companion, LOCK_UN) == 0)
  try await Task.sleep(for: .milliseconds(200))
  #expect(host.renderer?.status.rate == 0)
  host.refresh()
  try await Task.sleep(for: .milliseconds(200))
  #expect(host.renderer?.status.rate == 0)
  try host.update("desktop" as NSString, request: nil)
  try await Task.sleep(for: .milliseconds(200))
  #expect(host.renderer?.status.rate == 0)
  asleep.withLock { $0 = false }
  try await waitFor { host.renderer?.status.rate == 1 }

  // A companion that starts at any moment must find its lock free.
  let done = OSAllocatedUnfairLock(initialState: false)
  let contender = Task.detached {
    var refusals = 0
    while !done.withLock({ $0 }) {
      if flock(companion, LOCK_EX | LOCK_NB) == 0 {
        flock(companion, LOCK_UN)
      } else {
        refusals += 1
      }
    }
    return refusals
  }
  for _ in 0..<500 { host.refresh() }
  done.withLock { $0 = true }
  #expect(await contender.value == 0)
}

@Test @MainActor func deadCompanionIsReopenedAtMostThreeTimes() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let id = UUID().uuidString
  let message = #"{"id":"play","video":{"id":"\#(id)","container":"mp4","name":"movie.mp4"}}"#
  try Data(message.utf8).write(
    to: directory.appendingPathComponent("control.json"), options: .atomic)
  let covered = #"{"videoID":"\#(id)","suspended":[],"minimumCoverage":95}"#
  try Data(covered.utf8).write(
    to: directory.appendingPathComponent("desktop.json"), options: .atomic)
  let companion = open(directory.path, O_RDONLY | O_CLOEXEC)
  defer { close(companion) }

  let opens = OSAllocatedUnfairLock(initialState: 0)
  let starts = OSAllocatedUnfairLock(initialState: true)
  var opened: Int { opens.withLock { $0 } }
  let host = WallpaperHost(
    directory: directory, companionCheckInterval: .milliseconds(40), displayIsAsleep: { false },
    openCompanion: {
      opens.withLock { $0 += 1 }
      if starts.withLock({ $0 }) { _ = flock(companion, LOCK_EX | LOCK_NB) }
    })
  _ = try host.acquire("desktop" as NSString, request: nil)

  // With launch at login turned off no companion ever ran, and none is started.
  try await Task.sleep(for: .milliseconds(300))
  #expect(opened == 0)

  try #require(flock(companion, LOCK_EX | LOCK_NB) == 0)
  host.refresh()
  try await Task.sleep(for: .milliseconds(300))
  #expect(opened == 0)
  try #require(flock(companion, LOCK_UN) == 0)
  try await waitFor { opened == 1 }
  try await Task.sleep(for: .milliseconds(300))
  #expect(opened == 1)

  // One that never comes up again uses the remaining attempts.
  starts.withLock { $0 = false }
  try #require(flock(companion, LOCK_UN) == 0)
  try await waitFor { opened == 3 }
  try await Task.sleep(for: .milliseconds(300))
  #expect(opened == 3)
  try host.invalidate("desktop" as NSString)
}

@Test func companionIsTheAppAroundTheExtension() {
  let inside = "Contents/Extensions/KabeWallpaperExtension.appex"
  #expect(
    CompanionApp.url(for: URL(fileURLWithPath: "/Users/a/Applications/Kabe.app/\(inside)"))?.path
      == "/Users/a/Applications/Kabe.app")
  #expect(CompanionApp.url(for: URL(fileURLWithPath: "/tmp/build/xctest")) == nil)
}

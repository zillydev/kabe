import AVFoundation
import AppKit
import CoreGraphics
import Foundation
import KabeCore
import Testing

@testable import KabeApp

private final class FakeDesktopState: @unchecked Sendable {
  private let lock = NSLock()
  private var power = PowerReading(source: .ac, batteryPercent: 80, lowPowerMode: false)
  private var displays = [WindowRect(x: 0, y: 0, width: 1000, height: 1000)]
  private var windows: [WindowRect] = []

  func readPower() -> PowerReading { lock.withLock { power } }
  func setPower(_ value: PowerReading) { lock.withLock { power = value } }
  func sample() -> (displays: [WindowRect], windows: [WindowRect]) {
    lock.withLock { (displays, windows) }
  }
  func setWindows(_ value: [WindowRect]) { lock.withLock { windows = value } }
}

private func writeTinyMovie(to url: URL) async throws {
  let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
  let input = AVAssetWriterInput(
    mediaType: .video,
    outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: 64, AVVideoHeightKey: 64,
      AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
    ])
  let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
  try writer.start()
  writer.startSession(atSourceTime: .zero)
  for index in 0..<4 {
    var buffer: CVPixelBuffer?
    try #require(
      CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
        == kCVReturnSuccess)
    try await receiver.append(
      CVReadOnlyPixelBuffer(unsafeBuffer: try #require(buffer)),
      with: CMTime(value: Int64(index), timescale: 24))
  }
  writer.endSession(atSourceTime: CMTime(value: 4, timescale: 24))
  receiver.finish()
  await writer.finishWriting()
  try #require(writer.status == .completed)
}

@Test @MainActor func desktopMonitorLockPreventsDuplicateInstance() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let first = try #require(try DesktopMonitor.acquire(root))
  #expect(try DesktopMonitor.acquire(root) == nil)
  try first.close()
  let reopened = try #require(try DesktopMonitor.acquire(root))
  try reopened.close()
}

@Test @MainActor func desktopMonitorLifecycleCoveragePowerSleepLockAndCoalescing() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let shared = root.appendingPathComponent("shared", isDirectory: true)
  let config = root.appendingPathComponent("config.json")
  let movie = root.appendingPathComponent("clip.mp4")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try ConfigSync.ensurePrivateDirectory(shared)
  try await writeTinyMovie(to: movie)

  try Data(#"{"video":"\#(movie.path)"}"#.utf8).write(to: config, options: .atomic)

  let state = FakeDesktopState()
  let env = DesktopMonitor.Environment(
    readPower: { state.readPower() },
    sampleDesktop: { state.sample() },
    initialSuspended: { [] },
    observeSystem: false,
    watchConfig: false)
  let monitor = DesktopMonitor(
    directory: shared, configURL: config, notify: false, environment: env)
  defer { monitor.stop() }

  monitor.start()
  await monitor.waitForPendingSync()

  let initialControl = try #require(monitor.currentControl)
  #expect(initialControl.coverageThreshold == 90)
  #expect(initialControl.powerPolicy == .low)
  #expect(monitor.currentObservation?.minimumCoverage == 0)
  #expect(monitor.scheduledInterval == 1)
  #expect(
    FileManager.default.fileExists(atPath: shared.appendingPathComponent("desktop.json").path))

  // Window covering 95% keeps 1s polling to detect exposure promptly.
  state.setWindows([WindowRect(x: 0, y: 0, width: 950, height: 1000)])
  monitor.refresh()
  #expect(monitor.currentObservation?.minimumCoverage == 95)
  #expect(monitor.scheduledInterval == 1)

  // Low battery triggers a battery hold and slows window sampling to 15s.
  state.setPower(PowerReading(source: .battery, batteryPercent: 15, lowPowerMode: false))
  monitor.powerChanged()
  #expect(monitor.currentObservation?.power?.batteryPercent == 15)
  #expect(monitor.scheduledInterval == 15)

  // Independent system and display sleep stop sampling; system wake alone keeps displaySleep.
  monitor.handleEvent(NSWorkspace.screensDidSleepNotification)
  monitor.handleEvent(NSWorkspace.willSleepNotification)
  #expect(monitor.currentObservation?.suspended == [.displaySleep, .systemSleep])
  #expect(monitor.scheduledInterval == nil)

  monitor.handleEvent(NSWorkspace.didWakeNotification)
  #expect(monitor.currentObservation?.suspended == [.displaySleep])
  #expect(monitor.scheduledInterval == nil)

  monitor.handleEvent(NSWorkspace.screensDidWakeNotification)
  #expect(monitor.currentObservation?.suspended == [])
  #expect(monitor.scheduledInterval == 15)

  // Lock and unlock toggle only the locked reason.
  monitor.handleEvent(DesktopMonitor.locked)
  #expect(monitor.currentObservation?.suspended == [.locked])
  monitor.handleEvent(DesktopMonitor.unlocked)
  #expect(monitor.currentObservation?.suspended == [])

  // Overlapping sync triggers coalesce onto the latest valid config without recopying the movie.
  try Data(
    #"{"video":"\#(movie.path)","coverage_threshold":80,"power_policy":"battery"}"#.utf8
  ).write(to: config, options: .atomic)
  monitor.syncConfig()
  try Data(
    #"{"video":"\#(movie.path)","coverage_threshold":75,"power_policy":"off"}"#.utf8
  ).write(to: config, options: .atomic)
  monitor.syncConfig()
  await monitor.waitForPendingSync()

  let finalControl = try #require(monitor.currentControl)
  #expect(finalControl.video.id == initialControl.video.id)
  #expect(finalControl.coverageThreshold == 75)
  #expect(finalControl.powerPolicy == .off)
  #expect(monitor.scheduledInterval == 1)

  // Invalid config with unknown key preserves the active selection.
  try Data(#"{"video":"\#(movie.path)","powerPolicy":"battery"}"#.utf8).write(
    to: config, options: .atomic)
  monitor.syncConfig()
  await monitor.waitForPendingSync()
  #expect(monitor.currentControl == finalControl)
}

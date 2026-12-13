import AVFoundation
import QuartzCore
import Testing
import VideoToolbox

@testable import KabeWallpaperKit

private struct Sample {
  let uptime = ProcessInfo.processInfo.systemUptime
  let cpu: Double
  let residentBytes: UInt64

  init() throws {
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw POSIXError(.EIO) }
    cpu =
      Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
      + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(
      MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { data in
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), data, &count)
      }
    }
    guard result == KERN_SUCCESS else { throw POSIXError(.EIO) }
    residentBytes = info.resident_size
  }
}

private struct Interval: Encodable {
  let seconds: Double
  let mediaSeconds: Double
  let cpuPercentOfCore: Double
  let endResidentMiB: Double
  let frames: Int
  let loops: Int
}

private struct HardwareReport: Encodable {
  let system = ProcessInfo.processInfo.operatingSystemVersionString
  let fixture = "1920x1080 H.264 24 fps"
  let hardwareDecodeSupported = VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)
  let playing: Interval
  let paused: Interval
  let resumed: Interval
}

private let hardwareReport = ProcessInfo.processInfo.environment["KABE_HARDWARE_REPORT"]

@Test(.enabled(if: hardwareReport != nil)) @MainActor func hardwarePlayback() async throws {
  let report = try #require(hardwareReport)
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mp4")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MovieFixture.write(to: url, width: 1920, height: 1080, frames: 72)
  let renderer = try VideoRenderer(url: url) {}
  defer { renderer.stop() }
  let surface = try RemoteSurface(destination: Destination(request: nil))
  let layer = surface.displayLayer(clock: renderer.clock)
  CATransaction.flush()
  renderer.configure([layer], reasons: [])
  try await Task.sleep(for: .seconds(2))
  try #require(renderer.status.rate == 1 && layer.isReadyForDisplay)

  func measure(_ seconds: Int) async throws -> Interval {
    let before = renderer.status
    let start = try Sample()
    try await Task.sleep(for: .seconds(seconds))
    let end = try Sample()
    let after = renderer.status
    try #require(after.error == nil)
    let elapsed = end.uptime - start.uptime
    return Interval(
      seconds: elapsed, mediaSeconds: after.seconds - before.seconds,
      cpuPercentOfCore: 100 * (end.cpu - start.cpu) / elapsed,
      endResidentMiB: Double(end.residentBytes) / 1_048_576,
      frames: after.frames - before.frames, loops: after.loops - before.loops)
  }

  let playing = try await measure(9)
  try #require(playing.loops >= 2 && playing.frames >= 210)
  renderer.configure([layer], reasons: [.coverage])
  let paused = try await measure(4)
  try #require(paused.frames == 0 && paused.mediaSeconds == 0)
  renderer.configure([layer], reasons: [])
  let resumed = try await measure(2)
  try #require(resumed.frames >= 42 && layer.isReadyForDisplay)
  let result = HardwareReport(playing: playing, paused: paused, resumed: resumed)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
  try encoder.encode(result).write(to: URL(fileURLWithPath: report), options: .atomic)
}

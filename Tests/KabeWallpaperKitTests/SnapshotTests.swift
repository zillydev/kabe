import AVFoundation
import Foundation
import IOSurface
import Testing

@testable import KabeWallpaperKit

private func pixel(_ surface: IOSurface, x: Int, y: Int) throws -> [UInt8] {
  try #require(surface.lock(options: .readOnly, seed: nil) == 0)
  defer { surface.unlock(options: .readOnly, seed: nil) }
  let start = surface.baseAddress.advanced(by: y * surface.bytesPerRow + x * 4)
  return (0..<4).map { start.load(fromByteOffset: $0, as: UInt8.self) }
}

private func payload(_ object: NSObject) throws -> IOSurface {
  try #require(NSStringFromClass(type(of: object)) == "WallpaperSnapshotXPC")
  let pointer = Unmanaged.passUnretained(object).toOpaque().load(
    fromByteOffset: 8, as: UnsafeRawPointer.self)
  return Unmanaged<IOSurface>.fromOpaque(pointer).takeUnretainedValue()
}

@Test @MainActor func snapshotWireAndCrop() throws {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let canvas = try #require(
    CGContext(
      data: nil, width: 300, height: 100,
      bitsPerComponent: 8, bytesPerRow: 0, space: space,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  canvas.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
  canvas.fill(CGRect(x: 0, y: 0, width: 300, height: 100))
  canvas.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
  canvas.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
  let image = try #require(canvas.makeImage())
  let snapshot = try WallpaperSnapshot(size: CGSize(width: 64, height: 64), image: image)
  let reply = try SnapshotWire.reply(snapshot.surface)
  let surface = try payload(reply)
  #expect(surface === snapshot.surface)
  #expect(surface.width == 64 && surface.height == 64)
  #expect(try pixel(surface, x: 3, y: 4) == [255, 0, 0, 255])
  #expect(try pixel(surface, x: 60, y: 60) == [255, 0, 0, 255])
  #expect(throws: CocoaError.self) { try WallpaperSnapshot(size: .zero, image: image) }
}

@Test @MainActor func pausedMovieSnapshot() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  let id = UUID().uuidString
  try await MovieFixture.write(to: folder.appendingPathComponent(id + ".mp4"))
  let fd = open(folder.path, O_RDONLY)
  try #require(fd >= 0)
  defer { close(fd) }
  try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
  let observation = """
    {"videoID":"\(id)","minimumCoverage":100,"suspended":[]}
    """
  try Data(observation.utf8).write(
    to: folder.appendingPathComponent("desktop.json"), options: .atomic)
  let host = WallpaperHost(directory: folder)
  let key = "wallpaper" as NSString
  let control = folder.appendingPathComponent("control.json")
  let command = """
    {"id":"sample","video":{"id":"\(id)","container":"mp4","name":"test"}}
    """
  try Data(command.utf8).write(to: control, options: .atomic)
  _ = try host.acquire(key, request: nil)
  let deadline = ContinuousClock.now + .seconds(5)
  var reply: NSObject?
  while reply == nil && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(40))
    reply = try? host.snapshot(key)
  }
  let first = try payload(try #require(reply))
  let second = try payload(host.snapshot(key))
  #expect(first === second)
  let sky = try pixel(first, x: first.width / 2, y: first.height / 5)
  #expect(sky[0] > sky[1] && sky[3] == 255)
  try Data(#"{"id":"probe","color":"coral"}"#.utf8).write(to: control, options: .atomic)
  host.refresh()
  let color = try payload(host.snapshot(key))
  #expect(first !== color)
  #expect(try pixel(color, x: 4, y: 4) == [78, 96, 244, 255])
  try host.invalidate(key)
  #expect(throws: CocoaError.self) { try host.snapshot(key) }
}

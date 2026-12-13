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
  let secondID = UUID().uuidString
  let secondMovie = folder.appendingPathComponent(secondID + ".mp4")
  try await MovieFixture.write(to: secondMovie)
  try Data(
    #"{"id":"next","video":{"id":"\#(secondID)","container":"mp4","name":"second"}}"#.utf8
  ).write(to: control, options: .atomic)
  host.refresh()
  let nextDeadline = ContinuousClock.now + .seconds(5)
  var switchedReply: NSObject?
  while switchedReply == nil && ContinuousClock.now < nextDeadline {
    try await Task.sleep(for: .milliseconds(40))
    switchedReply = try? host.snapshot(key)
  }
  let switched = try payload(try #require(switchedReply))
  #expect(first !== switched)
  try host.invalidate(key)
  #expect(throws: CocoaError.self) { try host.snapshot(key) }
}

@Test @MainActor func multiDisplaySnapshotsCachePerSurface() async throws {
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
  let observation = #"{"videoID":"\#(id)","minimumCoverage":100,"suspended":[]}"#
  try Data(observation.utf8).write(
    to: folder.appendingPathComponent("desktop.json"), options: .atomic)
  let host = WallpaperHost(directory: folder)
  let control = folder.appendingPathComponent("control.json")
  let command = #"{"id":"multi","video":{"id":"\#(id)","container":"mp4","name":"test"}}"#
  try Data(command.utf8).write(to: control, options: .atomic)

  let leftKey = "left" as NSString
  let rightKey = "right" as NSString
  _ = try host.acquire(
    leftKey, destination: Destination(size: CGSize(width: 120, height: 80), scale: 1))
  _ = try host.acquire(
    rightKey, destination: Destination(size: CGSize(width: 200, height: 100), scale: 1))

  let deadline = ContinuousClock.now + .seconds(5)
  var leftFirstReply: NSObject?
  while leftFirstReply == nil && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(40))
    leftFirstReply = try? host.snapshot(leftKey)
  }
  let leftFirst = try payload(try #require(leftFirstReply))
  let rightFirst = try payload(try host.snapshot(rightKey))
  let leftSecond = try payload(try host.snapshot(leftKey))
  let rightSecond = try payload(try host.snapshot(rightKey))

  #expect(leftFirst.width == 120 && leftFirst.height == 80)
  #expect(rightFirst.width == 200 && rightFirst.height == 100)
  #expect(leftFirst === leftSecond)
  #expect(rightFirst === rightSecond)
  try host.invalidate(leftKey)
  try host.invalidate(rightKey)
}

@Test func rotatedVideoSnapshotMatchesAssetImageGenerator() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mp4")
  defer { try? FileManager.default.removeItem(at: url) }

  let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
  let input = AVAssetWriterInput(
    mediaType: .video,
    outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: 160, AVVideoHeightKey: 80,
      AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
    ])
  // 90-degree clockwise rotation in top-left video coordinates (standard portrait phone recording).
  input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 80, ty: 0)
  let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
  try writer.start()
  writer.startSession(atSourceTime: .zero)

  // Paint left half red and right half blue in raw landscape buffer (160x80).
  // After 90 deg CW rotation into 80x160 portrait, red moves to top half and blue to bottom half.
  func makeHalfPaintedBuffer() throws -> CVPixelBuffer {
    var rawBuffer: CVPixelBuffer?
    try #require(
      CVPixelBufferCreate(nil, 160, 80, kCVPixelFormatType_32BGRA, nil, &rawBuffer)
        == kCVReturnSuccess)
    let buffer = try #require(rawBuffer)
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let ctx = try #require(
      CGContext(
        data: CVPixelBufferGetBaseAddress(buffer), width: 160, height: 80, bitsPerComponent: 8,
        bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
          | CGImageAlphaInfo.premultipliedFirst.rawValue))
    ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 80, height: 80))
    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 80, y: 0, width: 80, height: 80))
    return buffer
  }
  for index in 0..<6 {
    let frame = try makeHalfPaintedBuffer()
    try await receiver.append(
      CVReadOnlyPixelBuffer(unsafeBuffer: frame),
      with: CMTime(value: Int64(index), timescale: 24))
  }
  let referenceBuffer = try makeHalfPaintedBuffer()
  writer.endSession(atSourceTime: CMTime(value: 6, timescale: 24))
  receiver.finish()
  await writer.finishWriting()
  try #require(writer.status == .completed)

  // Ground truth via AVAssetImageGenerator with appliesPreferredTrackTransform = true.
  let asset = AVURLAsset(url: url)
  let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
  let generator = AVAssetImageGenerator(asset: asset)
  generator.appliesPreferredTrackTransform = true
  let (oracleImage, _) = try await generator.image(at: .zero)
  #expect(oracleImage.width == 80 && oracleImage.height == 160)

  let orientation = videoOrientationTransform(from: try await track.load(.preferredTransform))
  let snapshot = try WallpaperSnapshot(
    size: CGSize(width: 80, height: 160),
    image: try SnapshotFrame(time: .zero, buffer: referenceBuffer).image(),
    transform: orientation)
  let oracleSurface = try WallpaperSnapshot(
    size: CGSize(width: 80, height: 160), image: oracleImage)

  // BGRA pixels: top half (y=20) should be red (R > 200, B < 50); bottom half (y=140) blue (B > 200, R < 50).
  let topActual = try pixel(snapshot.surface, x: 40, y: 20)
  let topOracle = try pixel(oracleSurface.surface, x: 40, y: 20)
  let bottomActual = try pixel(snapshot.surface, x: 40, y: 140)
  let bottomOracle = try pixel(oracleSurface.surface, x: 40, y: 140)
  #expect(topActual[2] > 200 && topActual[0] < 50)
  #expect(topOracle[2] > 200 && topOracle[0] < 50)
  #expect(bottomActual[0] > 200 && bottomActual[2] < 50)
  #expect(bottomOracle[0] > 200 && bottomOracle[2] < 50)
}

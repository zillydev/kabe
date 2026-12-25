import AVFoundation
import CoreGraphics
import Foundation

enum MovieFixture {
  static func write(
    to url: URL, width: Int = 160, height: Int = 90, frames: Int = 12,
    codec: AVVideoCodecType = .h264, keyFrameInterval: Int? = nil,
    allowFrameReordering: Bool = false, transform: CGAffineTransform = .identity
  ) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    var compression: [String: Any] = [AVVideoAllowFrameReorderingKey: allowFrameReordering]
    if let keyFrameInterval { compression[AVVideoMaxKeyFrameIntervalKey] = keyFrameInterval }
    if allowFrameReordering, codec == .h264 {
      compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
    }
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: codec,
        AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: compression,
      ])
    if !transform.isIdentity { input.transform = transform }
    let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
    try writer.start()
    writer.startSession(atSourceTime: .zero)
    for index in 0..<frames {
      let phase = Double(index) * 2 * .pi / Double(frames)
      let frame = try sky(width: width, height: height, phase: phase)
      try await receiver.append(frame, with: CMTime(value: Int64(index), timescale: 24))
    }
    writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: 24))
    receiver.finish()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
  }

  // AVAssetWriter labels open-GOP keyframes in sample groups that ffmpeg's files lack.
  static func hideOpenGOPs(in url: URL) throws {
    var data = try Data(contentsOf: url)
    guard let movie = data.range(of: Data("moov".utf8)) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    for box in ["sgpd", "sbgp"] {
      guard let found = data.range(of: Data(box.utf8), in: movie.upperBound..<data.endIndex)
      else { throw CocoaError(.fileReadCorruptFile) }
      data.replaceSubrange(found, with: Data("free".utf8))
    }
    try data.write(to: url)
  }

  private static func sky(width: Int, height: Int, phase: Double) throws -> CVReadOnlyPixelBuffer {
    var buffer: CVPixelBuffer?
    guard
      CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        == kCVReturnSuccess, let buffer
    else {
      throw CocoaError(.fileWriteUnknown)
    }
    try draw(buffer, phase: phase)
    return CVReadOnlyPixelBuffer(unsafeBuffer: buffer)
  }

  private static func draw(_ buffer: CVPixelBuffer, phase: Double) throws {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    let space = CGColorSpaceCreateDeviceRGB()
    guard
      let canvas = CGContext(
        data: CVPixelBufferGetBaseAddress(buffer), width: width,
        height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
        space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
          | CGImageAlphaInfo.premultipliedFirst.rawValue)
    else { throw CocoaError(.fileWriteUnknown) }
    canvas.scaleBy(x: CGFloat(width) / 960, y: CGFloat(height) / 540)
    let dawn = (1 - cos(phase)) / 2
    let sky: [CGFloat] = [
      0.05 + dawn * 0.22, 0.07 + dawn * 0.42, 0.26 + dawn * 0.52, 1,
      0.30 + dawn * 0.67, 0.19 + dawn * 0.53, 0.57 + dawn * 0.04, 1,
      1, 0.46 + dawn * 0.42, 0.47 + dawn * 0.20, 1,
    ]
    guard
      let gradient = CGGradient(
        colorSpace: space, colorComponents: sky, locations: [0, 0.52, 1], count: 3)
    else { throw CocoaError(.fileWriteUnknown) }
    canvas.drawLinearGradient(
      gradient, start: CGPoint(x: 0, y: 540), end: CGPoint(x: 0, y: 100),
      options: .drawsAfterEndLocation)
    canvas.setFillColor(red: 1, green: 0.97, blue: 0.85, alpha: 1 - dawn)
    for i in 0..<120 {
      let diameter = Double(i % 4) * 0.55 + 0.7
      canvas.fillEllipse(
        in: CGRect(
          x: Double((i * 277) % 960), y: Double((i * i * 31) % 270 + 270), width: diameter,
          height: diameter))
    }
    let sun = CGRect(x: 516 + 136 * sin(phase), y: 121 + 176 * dawn, width: 106, height: 106)
    for radius in [54.0, 27, 0] {
      canvas.setFillColor(red: 1, green: 0.94, blue: 0.73, alpha: radius == 0 ? 1 : 0.12)
      canvas.fillEllipse(in: sun.insetBy(dx: -radius, dy: -radius))
    }
    for ridge in 0..<4 {
      let depth = Double(ridge)
      canvas.beginPath()
      canvas.move(to: .zero)
      for x in stride(from: 0.0, through: 960, by: 3) {
        let u = x / 960 + 0.028 * sin(phase + depth)
        let y =
          183 - 39 * depth + 39 * cos(7 * u + depth) + 13 * sin(21 * u + depth) + 6 * cos(52 * u)
        canvas.addLine(to: CGPoint(x: x, y: y))
      }
      canvas.addLine(to: CGPoint(x: 960, y: 0))
      canvas.setFillColor(
        red: 0.31 - depth * 0.09 + dawn * 0.10, green: 0.25 - depth * 0.06 + dawn * 0.07,
        blue: 0.49 - depth * 0.105, alpha: 1)
      canvas.fillPath()
    }
  }
}

#if GENERATE_MOVIE
  @main
  enum GenerateMovie {
    static func main() async throws {
      try await MovieFixture.write(
        to: URL(fileURLWithPath: CommandLine.arguments[1]), width: 960, height: 540, frames: 72)
    }
  }
#endif

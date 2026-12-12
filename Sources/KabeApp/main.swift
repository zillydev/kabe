import AVFoundation
import Foundation
import ImageIO
import KabeCore

private let usage = """
  Kabe local video wallpaper
  Usage: Kabe play PATH
         Kabe pause | resume
         Kabe coverage PERCENT (1-100, default 90)
         Kabe power low|battery|off
           low      Low Power Mode or below 20% on battery (default)
           battery  Whenever running on battery
           off      Ignore power changes
         Kabe login status|on|off
         Kabe status --json
         Kabe probe coral|indigo
  """

private enum CommandError: String, LocalizedError {
  case noVideo = "Select a movie with Kabe play PATH first."
  case invalid = "Choose a readable MP4, M4V or MOV with a video track."
  case unsafeDirectory = "Use a private Kabe directory owned by the current user."
  var errorDescription: String? { rawValue }
}

private func removeSelection(_ file: VideoFile, in directory: URL) {
  for name in [file.filename, file.posterFilename].compactMap({ $0 }) {
    try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
  }
}

private func writePoster(_ asset: AVURLAsset, to url: URL) async throws {
  let generator = AVAssetImageGenerator(asset: asset)
  generator.appliesPreferredTrackTransform = true
  generator.maximumSize = CGSize(width: 640, height: 640)
  let duration = try await asset.load(.duration)
  let time = duration.isNumeric ? CMTimeMultiplyByFloat64(duration, multiplier: 0.5) : .zero
  let (image, _) = try await generator.image(at: time)
  let data = NSMutableData()
  guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
  else { throw CocoaError(.fileWriteUnknown) }
  CGImageDestinationAddImage(destination, image, nil)
  guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
  try (data as Data).write(to: url, options: .atomic)
}

private func stage(_ path: String, in directory: URL, id: String) async throws -> VideoFile {
  let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
  guard let format = VideoFile.Container(rawValue: url.pathExtension.lowercased()),
    try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
  else { throw CommandError.invalid }
  let file = VideoFile(id: id, container: format, name: url.lastPathComponent)
  guard let filename = file.filename, let poster = file.posterFilename else {
    throw CommandError.invalid
  }
  let staged = directory.appendingPathComponent(filename)
  try FileManager.default.copyItem(at: url, to: staged)
  do {
    let asset = AVURLAsset(url: staged)
    guard try await asset.loadTracks(withMediaType: .video).first != nil,
      try await asset.load(.isPlayable)
    else { throw CommandError.invalid }
    try await writePoster(asset, to: directory.appendingPathComponent(poster))
    return file
  } catch {
    removeSelection(file, in: directory)
    throw error
  }
}

@MainActor private func run(_ arguments: [String]) async throws {
  let override = ProcessInfo.processInfo.environment["KABE_DIRECTORY"]
  let directory = URL(fileURLWithPath: override ?? WallpaperRequest.directory, isDirectory: true)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  let manager = FileManager.default
  if arguments.first == "login" {
    guard arguments.count == 2, let command = LoginCommand(rawValue: arguments[1]) else {
      FileHandle.standardError.write(Data((usage + "\n").utf8))
      exit(EX_USAGE)
    }
    print(try await command.run())
    return
  }
  switch arguments {
  case [] where override != nil: return
  case ["--help"], ["-h"]:
    print(usage)
    return
  case ["status", "--json"]:
    let data = try Data(contentsOf: directory.appendingPathComponent("status.json"))
    let status = try JSONDecoder().decode(WallpaperStatus.self, from: data)
    print(String(decoding: try encoder.encode(status), as: UTF8.self))
    return
  default: break
  }

  if !manager.fileExists(atPath: directory.path) {
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  let attributes = try manager.attributesOfItem(atPath: directory.path)
  guard attributes[.type] as? FileAttributeType == .typeDirectory,
    attributes[.ownerAccountID] as? UInt32 == getuid(),
    let mode = attributes[.posixPermissions] as? Int, mode & 0o077 == 0
  else { throw CommandError.unsafeDirectory }

  if arguments.isEmpty {
    try DesktopMonitor.run(in: directory)
    return
  }

  let control = directory.appendingPathComponent("control.json")
  let previous = try? JSONDecoder().decode(WallpaperRequest.self, from: Data(contentsOf: control))
  let id = UUID().uuidString
  var threshold = previous?.coverageThreshold ?? 90
  var policy = previous?.powerPolicy ?? .low
  let request: WallpaperRequest
  if arguments.count == 2, arguments[0] == "probe", let color = ProbeColor(rawValue: arguments[1]) {
    request = WallpaperRequest(
      id: id, color: color, coverageThreshold: threshold, powerPolicy: policy)
  } else {
    let video: VideoFile
    var paused = previous?.paused ?? false
    if arguments.count == 2, arguments[0] == "play" {
      video = try await stage(arguments[1], in: directory, id: id)
      paused = false
    } else {
      if arguments == ["pause"] || arguments == ["resume"] {
        paused = arguments[0] == "pause"
      } else if arguments.count == 2, arguments[0] == "coverage",
        let percent = Int(arguments[1]), (1...100).contains(percent)
      {
        threshold = percent
      } else if arguments.count == 2, arguments[0] == "power",
        let value = PowerPolicy(rawValue: arguments[1])
      {
        policy = value
      } else {
        FileHandle.standardError.write(Data((usage + "\n").utf8))
        exit(EX_USAGE)
      }
      guard let current = previous?.video else { throw CommandError.noVideo }
      video = current
    }
    request = WallpaperRequest(
      id: id, video: video, paused: paused, coverageThreshold: threshold, powerPolicy: policy)
  }
  let data = try encoder.encode(request)
  do {
    if override == nil && request.video != nil {
      try await DesktopMonitor.launchIfNeeded(in: directory)
    }
    try data.write(to: control, options: .atomic)
  } catch {
    if let video = request.video, video.id == id {
      removeSelection(video, in: directory)
    }
    throw error
  }
  if override == nil {
    CFNotificationCenterPostNotification(
      CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName(WallpaperRequest.notification as CFString), nil, nil, true)
  }
  if let old = previous?.video, old != request.video {
    removeSelection(old, in: directory)
  }
  print(String(decoding: data, as: UTF8.self))
}

do {
  try await run(Array(CommandLine.arguments.dropFirst()))
} catch {
  FileHandle.standardError.write(Data("Kabe: \(error.localizedDescription)\n".utf8))
  exit(EX_IOERR)
}

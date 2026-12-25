import AVFoundation
import Foundation
import ImageIO
import KabeCore
import os

private let configLog = Logger(subsystem: "com.zillydev.kabe", category: "config")

enum ConfigError: String, LocalizedError {
  case invalidMovie = "Choose a readable MP4, M4V or MOV with a video track."
  case unsafeDirectory = "Use a private Kabe directory owned by the current user."
  var errorDescription: String? { rawValue }
}

enum ConfigSync {
  static var defaultConfigURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".config/kabe/config.json")
  }

  static func expandPath(_ raw: String, home: URL = FileManager.default.homeDirectoryForCurrentUser)
    -> String
  {
    if raw == "~" { return home.path }
    if raw.hasPrefix("~/") { return home.appendingPathComponent(String(raw.dropFirst(2))).path }
    return raw
  }

  static func ensurePrivateDirectory(_ directory: URL) throws {
    let manager = FileManager.default
    if !manager.fileExists(atPath: directory.path) {
      try manager.createDirectory(
        at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    let attributes = try manager.attributesOfItem(atPath: directory.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory,
      attributes[.ownerAccountID] as? UInt32 == getuid(),
      let mode = attributes[.posixPermissions] as? Int, mode & 0o077 == 0
    else { throw ConfigError.unsafeDirectory }
  }

  // A copy of a movie locked in Finder is locked too, and can't be deleted until it is unlocked.
  private static func removeStaged(_ name: String, in directory: URL) {
    let path = directory.appendingPathComponent(name).path
    try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path)
    try? FileManager.default.removeItem(atPath: path)
  }

  private static func removeSelection(_ file: VideoFile, in directory: URL) {
    for name in file.stagedNames { removeStaged(name, in: directory) }
  }

  // The sync lock is held, so a staged name that nothing selects is an old selection or a copy cut
  // short with its companion.
  private static func removeUnselected(keeping names: Set<String>, in directory: URL) {
    let manager = FileManager.default
    for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? []
    where VideoFile.isStagedName(name) && !names.contains(name) {
      // Staging only creates regular files, so a folder or symlink with such a name is the user's.
      let path = directory.appendingPathComponent(name).path
      let type = try? manager.attributesOfItem(atPath: path)[.type] as? FileAttributeType
      guard type == .typeRegular else { continue }
      removeStaged(name, in: directory)
    }
  }

  private static func copyFile(from source: URL, to destination: URL) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      DispatchQueue.global(qos: .utility).async {
        do {
          try FileManager.default.copyItem(at: source, to: destination)
          continuation.resume()
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  private static func acquireSyncLock(in directory: URL) async throws -> FileHandle {
    let lockURL = directory.appendingPathComponent(".sync.lock")
    return try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        let fd = open(lockURL.path, O_CREAT | O_RDONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
          continuation.resume(throwing: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
          return
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        if flock(fd, LOCK_EX) == 0 {
          continuation.resume(returning: handle)
        } else {
          let err = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
          try? handle.close()
          continuation.resume(throwing: err)
        }
      }
    }
  }

  private static func writePoster(_ asset: AVURLAsset, to url: URL) async throws {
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

  private struct SourceMovie {
    let url: URL
    let format: VideoFile.Container
    let size: Int64
    let modified: Double
  }

  private static func inspect(_ rawPath: String) throws -> SourceMovie {
    let url = URL(fileURLWithPath: expandPath(rawPath)).resolvingSymlinksInPath()
    guard let format = VideoFile.Container(rawValue: url.pathExtension.lowercased()) else {
      throw ConfigError.invalidMovie
    }
    let values = try url.resourceValues(forKeys: [
      .isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
    ])
    guard values.isRegularFile == true,
      let size = values.fileSize,
      let modified = values.contentModificationDate
    else { throw ConfigError.invalidMovie }
    return SourceMovie(
      url: url, format: format, size: Int64(size),
      modified: modified.timeIntervalSinceReferenceDate)
  }

  private static func stagedIntact(_ video: VideoFile, for source: SourceMovie, in directory: URL)
    -> Bool
  {
    guard video.sourcePath == source.url.path,
      video.sourceSize == source.size,
      video.sourceModified == source.modified,
      let filename = video.filename,
      let poster = video.posterFilename
    else { return false }
    let manager = FileManager.default
    return manager.isReadableFile(atPath: directory.appendingPathComponent(filename).path)
      && manager.isReadableFile(atPath: directory.appendingPathComponent(poster).path)
  }

  private static func stage(_ source: SourceMovie, in directory: URL, id: String) async throws
    -> VideoFile
  {
    let file = VideoFile(
      id: id, container: source.format, name: source.url.lastPathComponent,
      sourcePath: source.url.path, sourceSize: source.size, sourceModified: source.modified)
    guard let filename = file.filename, let poster = file.posterFilename else {
      throw ConfigError.invalidMovie
    }
    let staged = directory.appendingPathComponent(filename)
    try await copyFile(from: source.url, to: staged)
    do {
      let asset = AVURLAsset(url: staged)
      guard try await asset.loadTracks(withMediaType: .video).first != nil,
        try await asset.load(.isPlayable)
      else { throw ConfigError.invalidMovie }
      try await writePoster(asset, to: directory.appendingPathComponent(poster))
      return file
    } catch {
      removeSelection(file, in: directory)
      throw error
    }
  }

  @discardableResult
  static func sync(configURL: URL, directory: URL, notify: Bool) async throws -> WallpaperRequest? {
    guard FileManager.default.fileExists(atPath: configURL.path) else { return nil }
    let syncLock = try await acquireSyncLock(in: directory)
    defer { try? syncLock.close() }
    guard FileManager.default.fileExists(atPath: configURL.path) else { return nil }
    let config = try JSONDecoder().decode(UserConfig.self, from: Data(contentsOf: configURL))
    let source = try inspect(config.video)
    let control = directory.appendingPathComponent("control.json")
    let previous = try? JSONDecoder().decode(WallpaperRequest.self, from: Data(contentsOf: control))
    func removeLeftovers(selected: VideoFile?) {
      let names = (selected?.stagedNames ?? []) + [source.url.lastPathComponent]
      removeUnselected(keeping: Set(names), in: directory)
    }
    if previous != nil || !FileManager.default.fileExists(atPath: control.path) {
      removeLeftovers(selected: previous?.video)
    }

    let id = UUID().uuidString
    let video: VideoFile
    let stagedNew: Bool
    if let existing = previous?.video, stagedIntact(existing, for: source, in: directory) {
      if previous?.coverageThreshold == config.coverageThreshold,
        previous?.powerPolicy == config.powerPolicy
      {
        return previous
      }
      video = existing
      stagedNew = false
    } else {
      video = try await stage(source, in: directory, id: id)
      stagedNew = true
    }

    let request = WallpaperRequest(
      id: id, video: video, coverageThreshold: config.coverageThreshold,
      powerPolicy: config.powerPolicy)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(request)
    do {
      try data.write(to: control, options: .atomic)
    } catch {
      if stagedNew { removeSelection(video, in: directory) }
      throw error
    }
    if notify {
      CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName(WallpaperRequest.notification as CFString), nil, nil, true)
    }
    removeLeftovers(selected: video)
    return request
  }
}

@MainActor final class ConfigWatcher {
  private let configURL: URL
  private let onChange: @MainActor () -> Void
  private struct FolderID: Equatable {
    let device: dev_t
    let inode: ino_t
    let isConfigFolder: Bool
  }
  private var folderSource: DispatchSourceFileSystemObject?
  private var watchedFolder: FolderID?
  private var fileSource: DispatchSourceFileSystemObject?
  private var debounce: Timer?

  init(configURL: URL, onChange: @escaping @MainActor () -> Void) {
    self.configURL = configURL
    self.onChange = onChange
    let parent = configURL.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    } catch {
      configLog.error(
        "Unable to create config directory \(parent.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
      )
    }
    watchFolder()
    watchFile()
  }

  func stop() {
    debounce?.invalidate()
    debounce = nil
    fileSource?.cancel()
    fileSource = nil
    folderSource?.cancel()
    folderSource = nil
    watchedFolder = nil
  }

  private func openNearestFolder() -> (fd: Int32, id: FolderID)? {
    var url = configURL.deletingLastPathComponent()
    while true {
      let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
      var info = stat()
      if fd >= 0, fstat(fd, &info) == 0 {
        let isConfigFolder = url == configURL.deletingLastPathComponent()
        return (
          fd, FolderID(device: info.st_dev, inode: info.st_ino, isConfigFolder: isConfigFolder)
        )
      }
      if fd >= 0 { close(fd) }
      guard url.path != "/" else { return nil }
      url.deleteLastPathComponent()
    }
  }

  // A deleted folder's watch never fires again, so wait for its return on the nearest one above it.
  private func watchFolder() {
    while true {
      guard let (fd, id) = openNearestFolder() else {
        configLog.error("Unable to watch \(self.configURL.path, privacy: .public): errno=\(errno)")
        return
      }
      // Looking again after each new watch catches a folder created just before it.
      guard id != watchedFolder else {
        close(fd)
        return
      }
      folderSource?.cancel()
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: fd, eventMask: [.write, .rename, .delete, .attrib, .link], queue: .main)
      source.setEventHandler { [weak self] in
        MainActor.assumeIsolated { self?.folderChanged() }
      }
      source.setCancelHandler { close(fd) }
      source.resume()
      folderSource = source
      watchedFolder = id
    }
  }

  private func folderChanged() {
    let wasPresent = watchedFolder?.isConfigFolder == true
    watchFolder()
    if wasPresent || watchedFolder?.isConfigFolder == true { schedule() }
  }

  private func watchFile() {
    fileSource?.cancel()
    fileSource = nil
    let fd = open(configURL.path, O_EVTONLY | O_CLOEXEC)
    guard fd >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend, .attrib], queue: .main)
    source.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.schedule() }
    }
    source.setCancelHandler { close(fd) }
    source.resume()
    fileSource = source
  }

  private func schedule() {
    watchFile()
    debounce?.invalidate()
    debounce = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.onChange() }
    }
  }
}

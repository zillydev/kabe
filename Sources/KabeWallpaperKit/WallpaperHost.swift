import Foundation
import ImageIO
import KabeCore
import QuartzCore
import os

private let log = Logger(subsystem: "com.zillydev.kabe.wallpaper", category: "wallpaper")

@MainActor final class WallpaperHost {
  private let directory: URL
  private let diagnostics: Bool?
  private var renderer: VideoRenderer?
  private var observation: DesktopObservation?
  private var request: WallpaperRequest?
  private var still: WallpaperSnapshot?
  private var surfaces: [String: RemoteSurface] = [:]

  static let shared: WallpaperHost = {
    let host = WallpaperHost(
      directory: URL(fileURLWithPath: WallpaperRequest.directory, isDirectory: true))
    for name in [WallpaperRequest.notification, DesktopObservation.notification] {
      CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(host).toOpaque(),
        { _, _, _, _, _ in Task { @MainActor in WallpaperHost.shared.refresh() } },
        name as CFString, nil, .deliverImmediately)
    }
    return host
  }()

  init(directory: URL, diagnostics: Bool? = nil) {
    self.directory = directory
    self.diagnostics = diagnostics
  }

  private var diagnosticsEnabled: Bool {
    if let diagnostics { return diagnostics }
    return FileManager.default.fileExists(
      atPath: directory.appendingPathComponent("diagnostics").path)
  }

  private func key(_ id: NSObject?) throws -> String {
    guard let id else { throw CocoaError(.coderInvalidValue) }
    return String(describing: Mirror(reflecting: id).children.first?.value ?? id)
  }

  func acquire(_ id: NSObject?, request: NSObject?) throws -> NSObject {
    let key = try key(id)
    let surface = try RemoteSurface(destination: Destination(request: request))
    let reply = try surface.reply()
    surfaces[key] = surface
    log.info("Acquired context \(surface.id) for \(key, privacy: .public)")
    applyControl()
    return reply
  }

  func update(_ id: NSObject?, request: NSObject?) throws {
    surfaces[try key(id)]?.resize(Destination(request: request))
    applyControl()
  }

  func invalidate(_ id: NSObject?) throws {
    surfaces.removeValue(forKey: try key(id))
    applyControl()
  }

  func refresh() {
    applyControl()
  }

  deinit {
    renderer?.stop()
  }

  private func liveObservation() -> DesktopObservation? {
    // The monitor holds an exclusive directory lock for its lifetime. Ignore orphaned files.
    let fd = open(directory.path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    guard flock(fd, LOCK_SH | LOCK_NB) != 0, errno == EWOULDBLOCK,
      let data = try? Data(contentsOf: directory.appendingPathComponent("desktop.json"))
    else { return nil }
    return try? JSONDecoder().decode(DesktopObservation.self, from: data)
  }

  private func selection() throws -> WallpaperRequest {
    let data = try Data(contentsOf: directory.appendingPathComponent("control.json"))
    return try JSONDecoder().decode(WallpaperRequest.self, from: data)
  }

  private func applyControl() {
    do {
      let next = try selection()
      if next.video != request?.video || next.color != request?.color || surfaces.isEmpty {
        still = nil
      }
      request = next
    } catch {
      log.error("Wallpaper control: \(error.localizedDescription, privacy: .public)")
    }
    guard let request else { return }
    observation = request.video == nil ? nil : liveObservation()
    let url = request.video?.filename.map { directory.appendingPathComponent($0) }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer {
      CATransaction.commit()
      CATransaction.flush()
    }
    if renderer?.url != url || surfaces.isEmpty {
      renderer?.stop()
      renderer = nil
      for surface in surfaces.values { surface.clearVideo() }
    }
    for surface in surfaces.values {
      surface.layer.backgroundColor = request.color?.cgColor
    }
    if let url, !surfaces.isEmpty {
      if renderer == nil {
        do {
          if diagnosticsEnabled {
            renderer = try VideoRenderer(url: url) { [weak self] in
              Task { @MainActor in self?.publishStatus() }
            }
          } else {
            renderer = try VideoRenderer(url: url)
          }
        } catch {
          log.error("Video clock: \(error.localizedDescription, privacy: .public)")
          return
        }
      }
      if let renderer {
        let layers = surfaces.values.map { $0.displayLayer(clock: renderer.clock) }
        renderer.configure(layers, reasons: request.pauseReasons(observation))
      }
    }
    publishStatus()
    log.info(
      "Applied \(request.color?.rawValue ?? "video", privacy: .public), contexts=\(self.surfaces.count)"
    )
  }

  private func publishStatus() {
    guard diagnosticsEnabled, let request else { return }
    let status = WallpaperStatus(
      pid: getpid(), request: request, contexts: surfaces.count, playback: renderer?.status,
      observation: observation)
    do {
      try JSONEncoder().encode(status).write(
        to: directory.appendingPathComponent("status.json"), options: .atomic)
    } catch {
      log.error("Wallpaper status: \(error.localizedDescription, privacy: .public)")
    }
  }

  func snapshot(_ id: NSObject?) throws -> NSObject {
    guard let target = surfaces[try key(id)], let request else {
      throw CocoaError(.coderValueNotFound)
    }
    let bounds = target.layer.bounds
    let scale = target.layer.contentsScale
    let size = CGSize(
      width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    let frame = renderer?.snapshotFrame
    if let still, still.size == size, still.time == frame?.time {
      return try SnapshotWire.reply(still.surface)
    }
    var image = try frame?.image()
    if image == nil, let name = request.video?.posterFilename,
      let source = CGImageSourceCreateWithURL(directory.appendingPathComponent(name) as CFURL, nil)
    {
      image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    let result = try WallpaperSnapshot(
      size: size, time: frame?.time, image: image, color: request.color?.cgColor)
    still = result
    log.info("Prepared \(request.color?.rawValue ?? "movie", privacy: .public) snapshot")
    return try SnapshotWire.reply(result.surface)
  }

  func picker() throws -> NSObject {
    if let filename = (try? selection())?.video?.posterFilename {
      let url = directory.appendingPathComponent(filename)
      if FileManager.default.isReadableFile(atPath: url.path) {
        log.info("Providing movie thumbnail")
        return try WallpaperFramework.settings(thumbnail: url)
      }
    }
    let preview = directory.appendingPathComponent("preview.png")
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let bitmap = CGContext(
        data: nil, width: 320, height: 180, bitsPerComponent: 8,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
      let destination = CGImageDestinationCreateWithURL(
        preview as CFURL, "public.png" as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    bitmap.setFillColor(ProbeColor.coral.cgColor)
    bitmap.fill(CGRect(x: 0, y: 0, width: 160, height: 180))
    bitmap.setFillColor(ProbeColor.indigo.cgColor)
    bitmap.fill(CGRect(x: 160, y: 0, width: 160, height: 180))
    guard let image = bitmap.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    log.info("Providing Kabe settings")
    return try WallpaperFramework.settings(thumbnail: preview)
  }
}

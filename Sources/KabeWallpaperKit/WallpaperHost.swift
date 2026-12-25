import Foundation
import ImageIO
import KabeCore
import QuartzCore
import os

private let log = Logger(subsystem: "com.zillydev.kabe.wallpaper", category: "wallpaper")

@MainActor final class WallpaperHost {
  private let directory: URL
  private let diagnostics: Bool?
  private let stallTimeout: Duration
  private let recoveryDelay: Duration
  private let companionCheckInterval: Duration
  private let displayIsAsleep: @MainActor () -> Bool
  private let openCompanion: (@MainActor () -> Void)?
  var renderer: VideoRenderer?
  private var observation: DesktopObservation?
  private var request: WallpaperRequest?
  private var stills: [String: WallpaperSnapshot] = [:]
  private var surfaces: [String: RemoteSurface] = [:]
  private var recoveries = 0
  private var lastRecovery: ContinuousClock.Instant?
  private var recoveryTask: Task<Void, Never>?
  private var companionWatch: Task<Void, Never>?
  private var reopenings: [ContinuousClock.Instant] = []

  static let shared: WallpaperHost = {
    let host = WallpaperHost(
      directory: URL(fileURLWithPath: WallpaperRequest.directory, isDirectory: true),
      openCompanion: CompanionApp.open)
    for name in [WallpaperRequest.notification, DesktopObservation.notification] {
      CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(host).toOpaque(),
        { _, _, _, _, _ in Task { @MainActor in WallpaperHost.shared.refresh() } },
        name as CFString, nil, .deliverImmediately)
    }
    return host
  }()

  init(
    directory: URL,
    diagnostics: Bool? = nil,
    stallTimeout: Duration = .milliseconds(500),
    recoveryDelay: Duration = .milliseconds(250),
    companionCheckInterval: Duration = .seconds(5),
    displayIsAsleep: @escaping @MainActor () -> Bool = {
      CGDisplayIsAsleep(CGMainDisplayID()) != 0
    },
    openCompanion: (@MainActor () -> Void)? = nil
  ) {
    self.directory = directory
    self.diagnostics = diagnostics
    self.stallTimeout = stallTimeout
    self.recoveryDelay = recoveryDelay
    self.companionCheckInterval = companionCheckInterval
    self.displayIsAsleep = displayIsAsleep
    self.openCompanion = openCompanion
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
    try acquire(id, destination: Destination(request: request))
  }

  func acquire(_ id: NSObject?, destination: Destination) throws -> NSObject {
    let key = try key(id)
    let surface = try RemoteSurface(destination: destination)
    let reply = try surface.reply()
    surfaces[key] = surface
    stills.removeValue(forKey: key)
    log.info("Acquired context \(surface.id) for \(key, privacy: .public)")
    applyControl()
    return reply
  }

  func update(_ id: NSObject?, request: NSObject?) throws {
    let key = try key(id)
    if let destination = Destination.parse(request) {
      surfaces[key]?.resize(destination)
      stills.removeValue(forKey: key)
    }
    applyControl()
  }

  func invalidate(_ id: NSObject?) throws {
    let key = try key(id)
    surfaces.removeValue(forKey: key)
    stills.removeValue(forKey: key)
    applyControl()
  }

  func surface(for id: NSObject?) -> RemoteSurface? {
    (try? key(id)).flatMap { surfaces[$0] }
  }

  func refresh() {
    applyControl()
  }

  deinit {
    recoveryTask?.cancel()
    companionWatch?.cancel()
    renderer?.stop()
  }

  private func scheduleRecovery() {
    guard renderer?.hasFailed == true, !surfaces.isEmpty else { return }
    let now = ContinuousClock.now
    if let last = lastRecovery, now - last > .seconds(30) {
      recoveries = 0
    }
    guard recoveries < 3 else {
      log.error("Wallpaper renderer failed repeatedly; skipping automatic rebuild")
      return
    }
    recoveries += 1
    lastRecovery = now
    log.warning(
      "Rebuilding failed wallpaper renderer (attempt \(self.recoveries))")
    recoveryTask?.cancel()
    let delay = recoveryDelay
    recoveryTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, let self, self.renderer?.hasFailed == true else { return }
      self.applyControl()
    }
  }

  // The monitor holds an exclusive directory lock for its lifetime. Taking that lock to test it could
  // turn away a companion that starts at the same moment, so ask who holds it instead.
  private var companionIsRunning: Bool {
    let fd = open(directory.path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var lock = flock()
    lock.l_type = Int16(F_RDLCK)
    lock.l_whence = Int16(SEEK_SET)
    return fcntl(fd, F_GETLK, &lock) == 0 && lock.l_type != Int16(F_UNLCK)
  }

  private func liveObservation() -> DesktopObservation? {
    guard companionIsRunning,
      let data = try? Data(contentsOf: directory.appendingPathComponent("desktop.json"))
    else { return nil }
    return try? JSONDecoder().decode(DesktopObservation.self, from: data)
  }

  // A companion that dies announces nothing, so its last pause would hold until the next XPC call.
  private func watchCompanion() {
    guard !surfaces.isEmpty else {
      companionWatch?.cancel()
      companionWatch = nil
      return
    }
    guard observation != nil, companionWatch == nil else { return }
    let interval = companionCheckInterval
    companionWatch = Task { [weak self] in
      var missed = 0
      while true {
        try? await Task.sleep(for: interval, tolerance: interval / 2)
        guard !Task.isCancelled, let self else { return }
        if self.companionIsRunning {
          missed = 0
          continue
        }
        // Nobody can see the wallpaper of a sleeping display, so leave it paused until it wakes.
        guard !self.displayIsAsleep() else { continue }
        missed += 1
        if missed == 1 {
          log.warning("Kabe companion stopped; ignoring its last pause state")
          self.applyControl()
        } else {
          // An update stops the companion for a moment, hence the second check before this.
          self.reopenCompanion()
        }
      }
    }
  }

  private func reopenCompanion() {
    let now = ContinuousClock.now
    reopenings.removeAll { now - $0 > .seconds(600) }
    guard let openCompanion, reopenings.count < 3 else { return }
    reopenings.append(now)
    openCompanion()
  }

  private func selection() throws -> WallpaperRequest {
    let data = try Data(contentsOf: directory.appendingPathComponent("control.json"))
    return try JSONDecoder().decode(WallpaperRequest.self, from: data)
  }

  private func applyControl() {
    do {
      let next = try selection()
      if next.video != request?.video || surfaces.isEmpty {
        stills.removeAll()
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveries = 0
        lastRecovery = nil
      }
      request = next
    } catch {
      log.error("Wallpaper control: \(error.localizedDescription, privacy: .public)")
    }
    guard let request else { return }
    let live = liveObservation()
    // XPC calls also arrive while the display sleeps, and must not end a dead companion's pause.
    if live != nil || observation == nil || !displayIsAsleep() { observation = live }
    watchCompanion()
    let url = request.video.filename.map { directory.appendingPathComponent($0) }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer {
      CATransaction.commit()
      CATransaction.flush()
    }
    if renderer?.url != url || renderer?.hasFailed == true || surfaces.isEmpty {
      renderer?.stop()
      renderer = nil
      for surface in surfaces.values { surface.clearVideo() }
    }
    if let url, !surfaces.isEmpty {
      if renderer == nil {
        do {
          let applyTransform: @MainActor @Sendable (CGAffineTransform) -> Void = {
            [weak self] transform in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for surface in self.surfaces.values { surface.setVideoTransform(transform) }
            CATransaction.commit()
          }
          let onFailure: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.scheduleRecovery() }
          }
          if diagnosticsEnabled {
            renderer = try VideoRenderer(
              url: url, stallTimeout: stallTimeout, onTransform: applyTransform,
              onFailure: onFailure,
              publish: { [weak self] in
                Task { @MainActor in self?.publishStatus() }
              })
          } else {
            renderer = try VideoRenderer(
              url: url, stallTimeout: stallTimeout, onTransform: applyTransform,
              onFailure: onFailure)
          }
        } catch {
          log.error("Video clock: \(error.localizedDescription, privacy: .public)")
          return
        }
      }
      if let renderer {
        let transform = renderer.orientationTransform
        let layers = surfaces.values.map {
          $0.displayLayer(clock: renderer.clock, transform: transform)
        }
        renderer.configure(layers, reasons: request.pauseReasons(observation))
      }
    }
    publishStatus()
    log.info("Applied video, contexts=\(self.surfaces.count)")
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
    let key = try key(id)
    guard let target = surfaces[key], let request else {
      throw CocoaError(.coderValueNotFound)
    }
    let bounds = target.layer.bounds
    let scale = target.layer.contentsScale
    let size = CGSize(
      width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    let frame = renderer?.snapshotFrame
    if let cached = stills[key], cached.size == size, cached.time == frame?.time {
      return try SnapshotWire.reply(cached.surface)
    }
    var image = try frame?.image()
    var transform = frame?.transform ?? .identity
    if image == nil, let name = request.video.posterFilename,
      let source = CGImageSourceCreateWithURL(directory.appendingPathComponent(name) as CFURL, nil)
    {
      image = CGImageSourceCreateImageAtIndex(source, 0, nil)
      // Staged posters already have preferredTrackTransform applied.
      transform = .identity
    }
    guard let image else { throw CocoaError(.fileReadUnknown) }
    let result = try WallpaperSnapshot(
      size: size, time: frame?.time, image: image, transform: transform)
    stills[key] = result
    log.info("Prepared movie snapshot")
    return try SnapshotWire.reply(result.surface)
  }

  func picker() throws -> NSObject {
    if let filename = (try? selection())?.video.posterFilename {
      let url = directory.appendingPathComponent(filename)
      if FileManager.default.isReadableFile(atPath: url.path) {
        log.info("Providing movie thumbnail")
        return try WallpaperFramework.settings(thumbnail: url)
      }
    }
    let preview = directory.appendingPathComponent("preview.png")
    if !FileManager.default.isReadableFile(atPath: preview.path) {
      try writePlaceholderPreview(to: preview)
    }
    log.info("Providing Kabe settings")
    return try WallpaperFramework.settings(thumbnail: preview)
  }

  private func writePlaceholderPreview(to url: URL) throws {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let bitmap = CGContext(
        data: nil, width: 320, height: 180, bitsPerComponent: 8,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
      let gradient = CGGradient(
        colorSpace: space,
        colorComponents: [0.11, 0.14, 0.20, 1, 0.19, 0.24, 0.34, 1],
        locations: [0, 1], count: 2)
    else { throw CocoaError(.fileWriteUnknown) }
    bitmap.drawLinearGradient(
      gradient, start: CGPoint(x: 0, y: 180), end: CGPoint(x: 320, y: 0), options: [])
    let data = NSMutableData()
    guard let image = bitmap.makeImage(),
      let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    try (data as Data).write(to: url, options: .atomic)
  }
}

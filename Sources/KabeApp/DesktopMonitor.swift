import AppKit
import IOKit.ps
import KabeCore
import os

extension WindowRect {
  fileprivate init(_ rect: CGRect) {
    self.init(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
  }
}

@MainActor final class DesktopMonitor: NSObject {
  private static var instance: DesktopMonitor?
  private let directory: URL
  private let configURL: URL
  private let notify: Bool
  private var watcher: ConfigWatcher?
  private var syncInFlight = false
  private var syncPending = false
  private var control: WallpaperRequest?
  private var power: PowerReading?
  private var suspended: PauseReasons = []
  private var coverage = Coverage()
  private var last: DesktopObservation?
  private var timer: Timer?
  private let log = Logger(subsystem: "com.zillydev.kabe", category: "desktop")

  private init(directory: URL, configURL: URL, notify: Bool) {
    self.directory = directory
    self.configURL = configURL
    self.notify = notify
  }

  private static func acquire(_ directory: URL) throws -> FileHandle? {
    let fd = open(directory.path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(.EACCES) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    if flock(fd, LOCK_EX | LOCK_NB) == 0 { return handle }
    if errno == EWOULDBLOCK { return nil }
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }

  static func run(in directory: URL, configURL: URL, notify: Bool) throws {
    guard let lock = try acquire(directory) else { return }
    defer { try? lock.close() }
    let app = NSApplication.shared
    let monitor = DesktopMonitor(directory: directory, configURL: configURL, notify: notify)
    instance = monitor
    monitor.observe()
    app.run()
  }

  private static let locked = Notification.Name("com.apple.screenIsLocked")
  private static let unlocked = Notification.Name("com.apple.screenIsUnlocked")

  private func observe() {
    let workspace = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
      NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
      NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.sessionDidBecomeActiveNotification,
      NSWorkspace.activeSpaceDidChangeNotification,
    ] {
      workspace.addObserver(self, selector: #selector(event), name: name, object: nil)
    }
    for name in [Self.locked, Self.unlocked] {
      DistributedNotificationCenter.default().addObserver(
        self, selector: #selector(event), name: name, object: nil,
        suspensionBehavior: .deliverImmediately)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(event), name: NSApplication.didChangeScreenParametersNotification,
      object: nil)
    CFNotificationCenterAddObserver(
      CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
      { _, _, _, _, _ in Task { @MainActor in DesktopMonitor.instance?.readControl() } },
      WallpaperRequest.notification as CFString, nil, .deliverImmediately)
    if let source = IOPSNotificationCreateRunLoopSource(
      { _ in
        Task { @MainActor in DesktopMonitor.instance?.powerChanged() }
      }, nil)?.takeRetainedValue()
    {
      CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    } else {
      log.error("Unable to observe IOKit power source changes")
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(powerModeChanged), name: .NSProcessInfoPowerStateDidChange,
      object: nil)
    if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
      if session["CGSSessionScreenIsLocked"] as? Bool == true { suspended.insert(.locked) }
      if session["kCGSSessionOnConsoleKey"] as? Bool == false { suspended.insert(.inactive) }
    }
    if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { suspended.insert(.displaySleep) }
    watcher = ConfigWatcher(configURL: configURL) { [weak self] in self?.syncConfig() }
    readControl()
    syncConfig()
  }

  private func syncConfig() {
    if syncInFlight {
      syncPending = true
      return
    }
    syncInFlight = true
    let configURL = self.configURL
    let directory = self.directory
    let notify = self.notify
    Task {
      do {
        _ = try await ConfigSync.sync(configURL: configURL, directory: directory, notify: notify)
      } catch {
        log.error("Config sync: \(error.localizedDescription, privacy: .public)")
      }
      syncInFlight = false
      readControl()
      if syncPending {
        syncPending = false
        syncConfig()
      }
    }
  }

  private func readControl() {
    guard let data = try? Data(contentsOf: directory.appendingPathComponent("control.json")),
      let request = try? JSONDecoder().decode(WallpaperRequest.self, from: data)
    else { return }
    control = request
    power = request.video == nil ? nil : SystemPower.read()
    refresh()
  }

  @objc nonisolated private func powerModeChanged(_ note: Notification) {
    Task { @MainActor in DesktopMonitor.instance?.powerChanged() }
  }

  private func powerChanged() {
    guard control?.video != nil else { return }
    let reading = SystemPower.read()
    guard reading != power else { return }
    power = reading
    refresh()
  }

  @objc private func event(_ event: Notification) {
    switch event.name {
    case NSWorkspace.willSleepNotification: suspended.insert(.systemSleep)
    case NSWorkspace.didWakeNotification: suspended.remove(.systemSleep)
    case NSWorkspace.screensDidSleepNotification: suspended.insert(.displaySleep)
    case NSWorkspace.screensDidWakeNotification: suspended.remove(.displaySleep)
    case NSWorkspace.sessionDidResignActiveNotification: suspended.insert(.inactive)
    case NSWorkspace.sessionDidBecomeActiveNotification: suspended.remove(.inactive)
    case Self.locked: suspended.insert(.locked)
    case Self.unlocked: suspended.remove(.locked)
    default: break
    }
    if event.name == NSWorkspace.didWakeNotification
      || event.name == NSWorkspace.screensDidWakeNotification
    {
      readControl()
    } else {
      refresh()
    }
  }

  private func sample() {
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success,
      let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else {
      coverage.update(displays: [], windows: [])
      return
    }
    let displays = ids.prefix(Int(count)).map { WindowRect(CGDisplayBounds($0)) }
    let windows: [WindowRect] = list.compactMap { window in
      guard window[kCGWindowLayer as String] as? Int == 0,
        (window[kCGWindowAlpha as String] as? Double ?? 0) >= 0.95,
        let bounds = window[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: bounds), !rect.isEmpty
      else { return nil }
      return WindowRect(rect)
    }
    coverage.update(displays: displays, windows: windows)
  }

  private func refresh() {
    timer?.invalidate()
    guard let control, let video = control.video else {
      last = nil
      return
    }
    if suspended.isDisjoint(with: [.systemSleep, .displaySleep]) { sample() }
    let observation = DesktopObservation(
      videoID: video.id, minimumCoverage: coverage.minimumPercent, suspended: suspended,
      power: power)
    if last != observation {
      do {
        try JSONEncoder().encode(observation).write(
          to: directory.appendingPathComponent("desktop.json"), options: .atomic)
        last = observation
        if notify {
          CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(DesktopObservation.notification as CFString), nil, nil, true)
        }
      } catch {
        log.error("Desktop observation: \(error.localizedDescription, privacy: .public)")
      }
    }
    guard let interval = control.samplingInterval(observation) else { return }
    timer = Timer.scheduledTimer(
      timeInterval: Double(interval), target: self, selector: #selector(tick), userInfo: nil,
      repeats: false)
  }

  @objc private func tick() { refresh() }
}

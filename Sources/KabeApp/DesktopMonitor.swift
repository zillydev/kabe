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
  struct Environment: Sendable {
    let readPower: @Sendable () -> PowerReading
    let sampleDesktop: @Sendable () -> (displays: [WindowRect], windows: [WindowRect])
    let initialSuspended: @Sendable () -> PauseReasons
    let observeSystem: Bool
    let watchConfig: Bool

    static let live = Environment(
      readPower: { SystemPower.read() },
      sampleDesktop: { DesktopMonitor.liveDesktopGeometry() },
      initialSuspended: { DesktopMonitor.liveInitialSuspended() },
      observeSystem: true,
      watchConfig: true)
  }

  static let locked = Notification.Name("com.apple.screenIsLocked")
  static let unlocked = Notification.Name("com.apple.screenIsUnlocked")

  private let directory: URL
  private let configURL: URL
  private let notify: Bool
  private let environment: Environment
  private var watcher: ConfigWatcher?
  private var powerRunLoopSource: CFRunLoopSource?
  private var observingSystem = false
  private var syncTask: Task<Void, Never>?
  private var syncInFlight = false
  private var syncPending = false
  private var control: WallpaperRequest?
  private var power: PowerReading?
  private var suspended: PauseReasons = []
  private var coverage = Coverage()
  private var last: DesktopObservation?
  private var timer: Timer?
  private(set) var scheduledInterval: Int?
  private let log = Logger(subsystem: "com.zillydev.kabe", category: "desktop")

  var currentObservation: DesktopObservation? { last }
  var currentControl: WallpaperRequest? { control }

  init(
    directory: URL, configURL: URL, notify: Bool, environment: Environment = .live
  ) {
    self.directory = directory
    self.configURL = configURL
    self.notify = notify
    self.environment = environment
  }

  static func acquire(_ directory: URL) throws -> FileHandle? {
    let fd = open(directory.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES) }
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
    monitor.start()
    defer { monitor.stop() }
    app.run()
  }

  func start() {
    if environment.observeSystem && !observingSystem {
      observingSystem = true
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
      let rawSelf = Unmanaged.passUnretained(self).toOpaque()
      CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), rawSelf,
        { _, observer, _, _, _ in
          guard let observer else { return }
          let monitor = Unmanaged<DesktopMonitor>.fromOpaque(observer).takeUnretainedValue()
          DispatchQueue.main.async { [weak monitor] in
            MainActor.assumeIsolated { monitor?.readControl() }
          }
        },
        WallpaperRequest.notification as CFString, nil, .deliverImmediately)
      if let source = IOPSNotificationCreateRunLoopSource(
        { context in
          guard let context else { return }
          let monitor = Unmanaged<DesktopMonitor>.fromOpaque(context).takeUnretainedValue()
          DispatchQueue.main.async { [weak monitor] in
            MainActor.assumeIsolated { monitor?.powerChanged() }
          }
        }, rawSelf)?.takeRetainedValue()
      {
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        powerRunLoopSource = source
      } else {
        log.error("Unable to observe IOKit power source changes")
      }
      NotificationCenter.default.addObserver(
        self, selector: #selector(powerModeChanged), name: .NSProcessInfoPowerStateDidChange,
        object: nil)
    }
    suspended = environment.initialSuspended()
    if environment.watchConfig {
      watcher = ConfigWatcher(configURL: configURL) { [weak self] in self?.syncConfig() }
    }
    readControl()
    syncConfig()
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    scheduledInterval = nil
    watcher?.stop()
    watcher = nil
    syncTask?.cancel()
    syncTask = nil
    if observingSystem {
      observingSystem = false
      NSWorkspace.shared.notificationCenter.removeObserver(self)
      DistributedNotificationCenter.default().removeObserver(self)
      NotificationCenter.default.removeObserver(self)
      CFNotificationCenterRemoveEveryObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
      if let source = powerRunLoopSource {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        powerRunLoopSource = nil
      }
    }
  }

  func syncConfig() {
    if syncInFlight {
      syncPending = true
      return
    }
    syncInFlight = true
    let configURL = self.configURL
    let directory = self.directory
    let notify = self.notify
    syncTask = Task {
      await runSync(configURL: configURL, directory: directory, notify: notify)
    }
  }

  func waitForPendingSync() async {
    while let task = syncTask {
      await task.value
      if !syncInFlight { break }
    }
  }

  private func runSync(configURL: URL, directory: URL, notify: Bool) async {
    var synced: WallpaperRequest?
    do {
      synced = try await ConfigSync.sync(
        configURL: configURL, directory: directory, notify: notify)
    } catch {
      log.error("Config sync: \(error.localizedDescription, privacy: .public)")
    }
    syncInFlight = false
    if let synced {
      applyControl(synced)
    } else {
      readControl()
    }
    if syncPending {
      syncPending = false
      syncConfig()
    } else {
      syncTask = nil
    }
  }

  func readControl() {
    guard let data = try? Data(contentsOf: directory.appendingPathComponent("control.json")),
      let request = try? JSONDecoder().decode(WallpaperRequest.self, from: data)
    else { return }
    applyControl(request)
  }

  private func applyControl(_ request: WallpaperRequest) {
    let freshPower = environment.readPower()
    if control == request, power == freshPower, last != nil {
      return
    }
    control = request
    power = freshPower
    refresh()
  }

  @objc nonisolated private func powerModeChanged(_ note: Notification) {
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated { self?.powerChanged() }
    }
  }

  func powerChanged() {
    guard control != nil else { return }
    let reading = environment.readPower()
    guard reading != power else { return }
    power = reading
    refresh()
  }

  @objc private func event(_ note: Notification) {
    handleEvent(note.name)
  }

  func handleEvent(_ name: Notification.Name) {
    switch name {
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
    if name == NSWorkspace.didWakeNotification || name == NSWorkspace.screensDidWakeNotification {
      power = environment.readPower()
      if let data = try? Data(contentsOf: directory.appendingPathComponent("control.json")),
        let request = try? JSONDecoder().decode(WallpaperRequest.self, from: data)
      {
        control = request
      }
    }
    refresh()
  }

  nonisolated private static func liveInitialSuspended() -> PauseReasons {
    var flags: PauseReasons = []
    if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
      if session["CGSSessionScreenIsLocked"] as? Bool == true { flags.insert(.locked) }
      if session["kCGSSessionOnConsoleKey"] as? Bool == false { flags.insert(.inactive) }
    }
    if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { flags.insert(.displaySleep) }
    return flags
  }

  nonisolated private static func liveDesktopGeometry() -> (
    displays: [WindowRect], windows: [WindowRect]
  ) {
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success,
      let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else {
      return ([], [])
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
    return (displays, windows)
  }

  private func sample() {
    let (displays, windows) = environment.sampleDesktop()
    coverage.update(displays: displays, windows: windows)
  }

  func refresh() {
    timer?.invalidate()
    timer = nil
    scheduledInterval = nil
    guard let control else {
      last = nil
      return
    }
    if suspended.isDisjoint(with: [.systemSleep, .displaySleep]) { sample() }
    let observation = DesktopObservation(
      videoID: control.video.id, minimumCoverage: coverage.minimumPercent, suspended: suspended,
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
    scheduledInterval = interval
    timer = Timer.scheduledTimer(
      timeInterval: Double(interval), target: self, selector: #selector(tick), userInfo: nil,
      repeats: false)
  }

  @objc private func tick() { refresh() }
}

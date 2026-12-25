import AppKit
import os

private let log = Logger(subsystem: "com.zillydev.kabe.wallpaper", category: "companion")

enum CompanionApp {
  static func url(for bundle: URL) -> URL? {
    let app = bundle.deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    return app.lastPathComponent == "Kabe.app" ? app : nil
  }

  @MainActor static func open() {
    guard let app = url(for: Bundle.main.bundleURL) else { return }
    let options = NSWorkspace.OpenConfiguration()
    options.activates = false
    options.addsToRecentItems = false
    options.promptsUserIfNeeded = false
    NSWorkspace.shared.openApplication(at: app, configuration: options) { _, error in
      if let error {
        log.error("Reopen companion: \(error.localizedDescription, privacy: .public)")
      } else {
        log.notice("Reopened companion")
      }
    }
  }
}

import Foundation
import Testing

@testable import KabeApp

@Test @MainActor func configWatcherDetectsAtomicReplace() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let config = root.appendingPathComponent("config.json")
  var events = 0
  let watcher = ConfigWatcher(configURL: config) { events += 1 }
  defer { watcher.stop() }

  func waitEvents(_ target: Int) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while events < target {
      guard ContinuousClock.now < deadline else { throw CocoaError(.coderValueNotFound) }
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  // First atomic creation via rename.
  try Data(#"{"video":"/tmp/a.mp4"}"#.utf8).write(to: config, options: .atomic)
  try await waitEvents(1)

  // Second atomic replacement (new inode, like Zed/Vim saves).
  let before = events
  try Data(#"{"video":"/tmp/b.mp4"}"#.utf8).write(to: config, options: .atomic)
  try await waitEvents(before + 1)
}

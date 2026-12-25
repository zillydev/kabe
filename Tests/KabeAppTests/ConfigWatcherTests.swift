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

@Test @MainActor func configWatcherFollowsARecreatedFolder() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let folder = root.appendingPathComponent("config/kabe", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let config = folder.appendingPathComponent("config.json")
  var events = 0
  let watcher = ConfigWatcher(configURL: config) { events += 1 }
  defer { watcher.stop() }

  func save(_ name: String) async throws {
    let before = events
    try Data(#"{"video":"/tmp/\#(name).mp4"}"#.utf8).write(to: config, options: .atomic)
    let deadline = ContinuousClock.now + .seconds(3)
    while events == before {
      guard ContinuousClock.now < deadline else { throw CocoaError(.coderValueNotFound) }
      try await Task.sleep(for: .milliseconds(25))
    }
    try await Task.sleep(for: .milliseconds(250))
  }
  try await save("first")

  // The folder alone, then its parent too, each gone long enough for the watcher to notice.
  for removed in [folder, folder.deletingLastPathComponent()] {
    try FileManager.default.removeItem(at: removed)
    try await Task.sleep(for: .milliseconds(400))
    let idle = events
    try Data().write(to: root.appendingPathComponent("unrelated"))
    try await Task.sleep(for: .milliseconds(250))
    #expect(events == idle)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try await Task.sleep(for: .milliseconds(400))
    try await save("after")
    try await save("again")
  }

  // Replaced in one step, as a dotfiles tool swapping a prepared folder does.
  let prepared = root.appendingPathComponent("prepared", isDirectory: true)
  try FileManager.default.createDirectory(at: prepared, withIntermediateDirectories: true)
  try Data(#"{"video":"/tmp/prepared.mp4"}"#.utf8).write(
    to: prepared.appendingPathComponent("config.json"))
  let swapped = events
  try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("old"))
  try await Task.sleep(for: .milliseconds(400))
  try FileManager.default.moveItem(at: prepared, to: folder)
  let deadline = ContinuousClock.now + .seconds(3)
  while events <= swapped + 1, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(25))
  }
  try await save("swapped")
}

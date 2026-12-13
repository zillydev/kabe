import CoreGraphics
import Foundation
import QuartzCore
import Testing

@testable import KabeWallpaperKit

@Test func wallpaperHostABI() throws {
  try #require(
    WallpaperFramework.loadError == nil, "Check WallpaperExtensionKit on the installed OS")
  #expect(WallpaperFramework.classNames.count == 15)
  _ = try WallpaperFramework.interface()
  for name in WallpaperFramework.classNames {
    #expect(NSClassFromString(name) != nil, "Check the wallpaper protocol for missing \(name)")
  }
  for (type, field) in [
    ("WallpaperRemoteContextXPC", "box"), ("WallpaperSnapshotXPC", "rawValue"),
  ] {
    let cls: AnyClass = try #require(NSClassFromString(type))
    let ivar = try #require(class_getInstanceVariable(cls, field), "Missing \(type).\(field)")
    #expect(ivar_getOffset(ivar) == 8, "Recheck arm64 layout before accessing \(type).\(field)")
  }

  let settings: AnyClass = try #require(NSClassFromString("WallpaperSettingsViewModelsXPC"))
  let response = try WallpaperFramework.settings(thumbnail: URL(fileURLWithPath: "/fixture.png"))
  #expect(response.isKind(of: settings))
}

@Test @MainActor func remoteRenderingContext() throws {
  try #require(WallpaperFramework.loadError == nil)
  let surface = try RemoteSurface(destination: Destination(request: nil))
  #expect(surface.id != 0)
  let reply = try surface.reply()
  #expect(NSStringFromClass(type(of: reply)) == "WallpaperRemoteContextXPC")
}

@Test @MainActor func controlSelectionLifecycle() throws {
  try #require(WallpaperFramework.loadError == nil)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }

  let host = WallpaperHost(directory: directory, diagnostics: true)
  _ = try host.picker()
  let preview = directory.appendingPathComponent("preview.png")
  #expect(FileManager.default.fileExists(atPath: preview.path))
  let control = directory.appendingPathComponent("control.json")
  let status = directory.appendingPathComponent("status.json")
  func check(_ id: String, _ contexts: Int) throws {
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: status)) as? [String: Any]
    #expect(json?["contexts"] as? Int == contexts)
    #expect((json?["request"] as? [String: Any])?["id"] as? String == id)
  }

  let firstID = UUID().uuidString
  let secondID = UUID().uuidString
  let first = #"{"id":"one","video":{"id":"\#(firstID)","container":"mp4","name":"one.mp4"}}"#
  try Data(first.utf8).write(to: control, options: .atomic)
  _ = try host.acquire("desktop" as NSString, request: nil)
  try check("one", 1)
  try Data("broken".utf8).write(to: control, options: .atomic)
  host.refresh()
  try check("one", 1)
  let second = #"{"id":"two","video":{"id":"\#(secondID)","container":"mp4","name":"two.mp4"}}"#
  try Data(second.utf8).write(to: control, options: .atomic)
  host.refresh()
  try check("two", 1)
  try host.invalidate("desktop" as NSString)
  try check("two", 0)
}

@Test @MainActor func xpcConnectionPreservesFIFOOrder() async throws {
  try #require(WallpaperFramework.loadError == nil)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }

  final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    private var flags: [String: Bool] = [:]

    func set(_ key: String, _ value: Bool, event: String? = nil) {
      lock.withLock {
        flags[key] = value
        if let event { events.append(event) }
      }
    }

    func append(_ event: String) {
      lock.withLock { events.append(event) }
    }

    func snapshot() -> (events: [String], flags: [String: Bool]) {
      lock.withLock { (events, flags) }
    }
  }

  let host = WallpaperHost(directory: directory, diagnostics: false)
  let connection = WallpaperConnection(hostProvider: { host })
  let recorder = Recorder()

  await withCheckedContinuation { continuation in
    connection.downloaded("default" as NSString) { value, error in
      recorder.set("downloaded", error == nil && (value as? NSNumber)?.boolValue == true)
    }
    connection.settings(nil) { value, error in
      recorder.set("settings", error == nil && value != nil, event: "settings")
    }
    connection.acquire("screen" as NSString, nil) { value, error in
      recorder.set("acquire", error == nil && value != nil, event: "acquire")
    }
    connection.update("screen" as NSString, nil) { error in
      if error == nil { recorder.append("update") }
    }
    connection.invalidate("screen" as NSString) { error in
      if error == nil { recorder.append("invalidate") }
      continuation.resume()
    }
  }

  let result = recorder.snapshot()
  #expect(result.flags["downloaded"] == true)
  #expect(result.flags["settings"] == true)
  #expect(result.flags["acquire"] == true)
  #expect(result.events == ["settings", "acquire", "update", "invalidate"])
}

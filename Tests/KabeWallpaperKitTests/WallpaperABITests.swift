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

@Test @MainActor func twoColorLifecycle() throws {
  try #require(WallpaperFramework.loadError == nil)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }

  let host = WallpaperHost(directory: directory, diagnostics: true)
  _ = try host.picker()
  let control = directory.appendingPathComponent("control.json")
  let status = directory.appendingPathComponent("status.json")
  func check(_ id: String, _ contexts: Int) throws {
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: status)) as? [String: Any]
    #expect(json?["contexts"] as? Int == contexts)
    #expect((json?["request"] as? [String: Any])?["id"] as? String == id)
  }

  let first = #"{"id":"one","color":"coral"}"#
  try Data(first.utf8).write(to: control, options: .atomic)
  _ = try host.acquire("desktop" as NSString, request: nil)
  try check("one", 1)
  try Data("broken".utf8).write(to: control, options: .atomic)
  host.refresh()
  try check("one", 1)
  let second = #"{"id":"two","color":"indigo"}"#
  try Data(second.utf8).write(to: control, options: .atomic)
  host.refresh()
  try check("two", 1)
  try host.invalidate("desktop" as NSString)
  try check("two", 0)
}

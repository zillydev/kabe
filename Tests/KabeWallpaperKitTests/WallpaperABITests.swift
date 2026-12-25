import CoreGraphics
import Foundation
import OSLog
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

private struct EncodedDestination: Encodable {
  let size: CGSize
  let colorSpace: Data
  let scaleFactor: CGFloat
  let directDisplayID: UInt32?
}

private struct EncodedUpdateRequest: Encodable {
  enum Mode: Encodable { case `default` }
  enum Activity: Encodable { case active }
  enum Appearance: Encodable { case dark }
  let presentationMode = Mode.default
  let activityState = Activity.active
  let systemAppearance = Appearance.dark
  let destination: EncodedDestination
  let debugBackgrounds = false
}

@objc(KabeUpdateRequestArchive)
private final class UpdateRequestArchive: NSObject, NSCoding {
  let destination: EncodedDestination
  init(_ destination: EncodedDestination) { self.destination = destination }
  required init?(coder: NSCoder) { nil }

  func encode(with coder: NSCoder) {
    guard let archive = coder as? NSKeyedArchiver else { return }
    do {
      try archive.encodeEncodable(
        EncodedUpdateRequest(destination: destination), forKey: "WallpaperUpdateRequest")
    } catch {
      archive.failWithError(error)
    }
  }
}

private func makeUpdateRequestXPC(
  size: CGSize, scaleFactor: CGFloat, displayID: UInt32?
) throws -> NSObject {
  let cls: AnyClass = try #require(NSClassFromString("WallpaperUpdateRequestXPC"))
  let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let plist = try #require(srgb.copyPropertyList())
  let colorSpaceData = try PropertyListSerialization.data(
    fromPropertyList: plist, format: .binary, options: 0)
  let data = try NSKeyedArchiver.archivedData(
    withRootObject: UpdateRequestArchive(
      EncodedDestination(
        size: size, colorSpace: colorSpaceData, scaleFactor: scaleFactor,
        directDisplayID: displayID)),
    requiringSecureCoding: false)
  let decoder = try NSKeyedUnarchiver(forReadingFrom: data)
  decoder.requiresSecureCoding = false
  decoder.decodingFailurePolicy = .setErrorAndReturn
  decoder.setClass(cls, forClassName: "KabeUpdateRequestArchive")
  let object = decoder.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? NSObject
  decoder.finishDecoding()
  if let error = decoder.error { throw error }
  return try #require(object)
}

@Test @MainActor func updateRequestExtractsDestinationAcrossDisplays() throws {
  try #require(WallpaperFramework.loadError == nil)
  let externalSize = CGSize(width: 2560, height: 1440)
  let updateRequest = try makeUpdateRequestXPC(
    size: externalSize, scaleFactor: 2, displayID: 42)
  let parsed = Destination(request: updateRequest)
  #expect(parsed.size == externalSize)
  #expect(parsed.scale == 2)
  #expect(parsed.display == 42)

  // Preview/virtual updates may omit directDisplayID while still providing size and scaleFactor.
  let previewSize = CGSize(width: 320, height: 180)
  let previewRequest = try makeUpdateRequestXPC(
    size: previewSize, scaleFactor: 2, displayID: nil)
  let parsedPreview = Destination(request: previewRequest)
  #expect(parsedPreview.size == previewSize)
  #expect(parsedPreview.scale == 2)
  #expect(parsedPreview.display == CGMainDisplayID())

  // Direct one-level wrapper (matching WallpaperCreationRequestXPC's rawValue layout).
  final class DirectWrapper: NSObject {
    struct Payload {
      struct Dest {
        let size: CGSize
        let scaleFactor: CGFloat
        let directDisplayID: UInt32?
      }
      let destination: Dest
    }
    let rawValue = Payload(
      destination: .init(
        size: CGSize(width: 1920, height: 1080), scaleFactor: 2, directDisplayID: 7)
    )
  }
  let created = Destination(request: DirectWrapper())
  #expect(created.size == CGSize(width: 1920, height: 1080))
  #expect(created.scale == 2)
  #expect(created.display == 7)
}

@Test @MainActor func hostUpdatePreservesGeometryOnUnrecognizedRequest() throws {
  try #require(WallpaperFramework.loadError == nil)
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }

  let host = WallpaperHost(directory: directory, diagnostics: false)
  let key = "external" as NSString
  let initial = Destination(size: CGSize(width: 2560, height: 1440), scale: 2, display: 42)
  _ = try host.acquire(key, destination: initial)
  defer { try? host.invalidate(key) }

  let resized = try makeUpdateRequestXPC(
    size: CGSize(width: 1920, height: 1080), scaleFactor: 2, displayID: 42)
  try host.update(key, request: resized)
  let afterResize = try #require(host.surface(for: key))
  #expect(afterResize.layer.bounds.size == CGSize(width: 1920, height: 1080))
  #expect(afterResize.layer.contentsScale == 2)

  // Unknown request payload must not clobber the existing display bounds or scale.
  try host.update(key, request: NSObject())
  #expect(afterResize.layer.bounds.size == CGSize(width: 1920, height: 1080))
  #expect(afterResize.layer.contentsScale == 2)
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

// `log stream` drops info entries from a process that has just launched, and proofs need this one.
@Test func acceptedConnectionIsLoggedAboveInfo() throws {
  try #require(WallpaperFramework.loadError == nil)
  let listener = NSXPCListener.anonymous()
  let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
  defer { connection.invalidate() }
  #expect(WallpaperFramework.accept(connection))
  let entries = try OSLogStore(scope: .currentProcessIdentifier).getEntries(
    matching: NSPredicate(format: "subsystem == %@", "com.zillydev.kabe.wallpaper"))
  let accepted = entries.compactMap { $0 as? OSLogEntryLog }.last {
    $0.composedMessage.hasPrefix("Accepted wallpaper connection")
  }
  #expect(accepted?.level == .notice)
}

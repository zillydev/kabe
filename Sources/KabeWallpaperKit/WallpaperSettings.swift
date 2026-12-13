// Wire format adapted from Aerial 4.2.0 (see LICENSES/Aerial-MIT.txt).
import Foundation

private struct Settings: Encodable {
  enum RefreshPolicy: Encodable { case `default` }
  enum Disposability: Encodable { case none }
  enum ContentBadge: Encodable { case video }
  enum Thumbnail: Encodable { case image(url: URL) }

  struct Identifier: Encodable { let id: String }
  struct Descriptor: Encodable {
    let provider = "com.zillydev.kabe.wallpaper"
    let identifier = "default"
    let files: [URL] = []
    let configuration = Data("default".utf8)
  }
  struct ChoiceID: Encodable {
    let id = "default"
    let descriptor = Descriptor()
  }
  struct Choice: Encodable {
    let id = ChoiceID()
    let provider = Descriptor().provider
    let identifier = Descriptor().identifier
    let name = "Kabe"
    let localizedDescription = "Local video wallpaper"
    let thumbnail: Thumbnail
    let isDownloaded = true
    let options: [String] = []
  }
  struct Item: Encodable {
    let id = ChoiceID()
    let localizedName = "Kabe"
    let thumbnail: Thumbnail
    let choice: Choice
    let contentBadge = ContentBadge.video
    let showInTopLevel = true
    let sortOrder = 0
    let disposability = Disposability.none
  }
  struct Group: Encodable {
    let id = Identifier(id: "kabe")
    let items: [Item]
    let localizedName = "Kabe"
    let disposability = Disposability.none
    let sortOrder = 0
    let sortID = Identifier(id: "com.apple.wallpaper.aerials")
    let shouldHideItemLabels = false
  }
  struct Model: Encodable {
    let groups: [Group]
    let refreshPolicy = RefreshPolicy.default
    let isModificationDisabled = false
  }
  let desktop: Model

  init(thumbnailURL: URL) {
    let thumbnail = Thumbnail.image(url: thumbnailURL)
    let item = Item(thumbnail: thumbnail, choice: Choice(thumbnail: thumbnail))
    desktop = Model(groups: [Group(items: [item])])
  }
}

@objc(KabeSettingsArchive)
private final class SettingsArchive: NSObject, NSCoding {
  let thumbnail: URL
  init(_ thumbnail: URL) { self.thumbnail = thumbnail }
  required init?(coder: NSCoder) { nil }

  func encode(with coder: NSCoder) {
    guard let archive = coder as? NSKeyedArchiver else { return }
    do {
      try archive.encodeEncodable(
        Settings(thumbnailURL: thumbnail), forKey: "WallpaperSettingsViewModels")
    } catch {
      archive.failWithError(error)
    }
  }
}

extension WallpaperFramework {
  package static func settings(thumbnail: URL) throws -> NSObject {
    guard loadError == nil, let type = NSClassFromString("WallpaperSettingsViewModelsXPC") else {
      throw CocoaError(.coderInvalidValue)
    }
    let data = try NSKeyedArchiver.archivedData(
      withRootObject: SettingsArchive(thumbnail), requiringSecureCoding: false)
    let decoder = try NSKeyedUnarchiver(forReadingFrom: data)
    decoder.requiresSecureCoding = false
    decoder.decodingFailurePolicy = .setErrorAndReturn
    decoder.setClass(type, forClassName: "KabeSettingsArchive")
    let object = decoder.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? NSObject
    decoder.finishDecoding()
    if let error = decoder.error { throw error }
    guard let object, object.isKind(of: type) else { throw CocoaError(.coderReadCorrupt) }
    return object
  }
}

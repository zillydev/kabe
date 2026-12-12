import Darwin

package enum WallpaperFramework {
  static let classNames = [
    "WallpaperIDXPC", "WallpaperCreationRequestXPC", "WallpaperUpdateRequestXPC",
    "WallpaperRemoteContextXPC", "WallpaperSnapshotXPC", "WallpaperContentTypeSetXPC",
    "WallpaperChoiceIDXPC", "WallpaperChoiceIDsXPC", "WallpaperExtensionChoiceRequestXPC",
    "WallpaperChoiceRequestAdditionResultXPC", "WallpaperDebugRequestXPC",
    "WallpaperDebugResponseXPC", "WallpaperMigrationVersionXPC",
    "WallpaperSettingsViewModelsXPC", "AuditTokenXPC",
  ]

  static let path =
    "/System/Library/PrivateFrameworks/WallpaperExtensionKit.framework/WallpaperExtensionKit"

  // Retain the framework for the lifetime of its registered Objective-C classes.
  package static let loadError: String? = {
    guard dlopen(path, RTLD_LAZY) == nil else { return nil }
    guard let error = dlerror() else { return "Could not load \(path)" }
    return String(cString: error)
  }()
}

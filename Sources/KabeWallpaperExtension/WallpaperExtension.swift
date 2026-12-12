import ExtensionFoundation
import Foundation
import KabeWallpaperKit

@main
final class WallpaperExtension: NSObject, AppExtension {
  override required init() { super.init() }

  private struct HostConfiguration: AppExtensionConfiguration {
    func accept(connection: NSXPCConnection) -> Bool {
      WallpaperFramework.accept(connection)
    }
  }

  var configuration: some AppExtensionConfiguration { HostConfiguration() }
}

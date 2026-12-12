// swift-tools-version: 6.2

import Foundation
import PackageDescription

// Command Line Tools 6.4 ships TestingMacros outside SwiftPM's default plug-in search path.
let testingPlugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSettings: [SwiftSetting] =
  FileManager.default.fileExists(atPath: testingPlugins + "/libTestingMacros.dylib")
  ? [.unsafeFlags(["-plugin-path", testingPlugins])] : []

let extensionSettings: [SwiftSetting] = [.unsafeFlags(["-application-extension"])]

let package = Package(
  name: "Kabe",
  platforms: [.macOS(.v26)],
  products: [
    .executable(name: "Kabe", targets: ["KabeApp"]),
    .executable(name: "KabeWallpaperExtension", targets: ["KabeWallpaperExtension"]),
  ],
  targets: [
    .target(name: "KabeCore"),
    .target(name: "KabeWallpaperKit", dependencies: ["KabeCore"], swiftSettings: extensionSettings),
    .executableTarget(name: "KabeApp", dependencies: ["KabeCore"]),
    .executableTarget(
      name: "KabeWallpaperExtension", dependencies: ["KabeWallpaperKit"],
      swiftSettings: extensionSettings,
      linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]),
    .testTarget(name: "KabeCoreTests", dependencies: ["KabeCore"], swiftSettings: testSettings),
    .testTarget(
      name: "KabeAppTests", dependencies: ["KabeApp", "KabeCore"], swiftSettings: testSettings),
    .testTarget(
      name: "KabeWallpaperKitTests", dependencies: ["KabeWallpaperKit"], swiftSettings: testSettings
    ),
  ]
)

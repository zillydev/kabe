import Foundation
import KabeCore

private let usage = """
  Kabe runs silently in the background and reads ~/.config/kabe/config.json.
  Configure video, coverage_threshold (1-100, default 90), and power_policy (low|battery|off).
  """

@MainActor private func run(_ arguments: [String]) async throws {
  let env = ProcessInfo.processInfo.environment
  let override = env["KABE_DIRECTORY"]
  let directory = URL(fileURLWithPath: override ?? WallpaperRequest.directory, isDirectory: true)
  let configURL =
    env["KABE_CONFIG"].map { URL(fileURLWithPath: $0) } ?? ConfigSync.defaultConfigURL

  switch arguments {
  case ["--enable-login"]:
    let outcome = try LoginRegistration.enable()
    if outcome == .requiresApproval {
      print("Approve Kabe in System Settings → General → Login Items & Extensions.")
    }
    return
  case ["--sync-once"]:
    try ConfigSync.ensurePrivateDirectory(directory)
    _ = try await ConfigSync.sync(
      configURL: configURL, directory: directory, notify: override == nil)
    return
  case [] where override != nil:
    return
  case []:
    try ConfigSync.ensurePrivateDirectory(directory)
    try DesktopMonitor.run(in: directory, configURL: configURL, notify: true)
    return
  default:
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(EX_USAGE)
  }
}

do {
  try await run(Array(CommandLine.arguments.dropFirst()))
} catch {
  FileHandle.standardError.write(Data("Kabe: \(error.localizedDescription)\n".utf8))
  exit(EX_IOERR)
}

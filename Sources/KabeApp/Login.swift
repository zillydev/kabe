import Foundation
import ServiceManagement

enum LoginRegistration {
  enum Action: Equatable {
    case register, report
  }

  enum Outcome: String, Equatable {
    case enabled
    case requiresApproval = "requires-approval"
  }

  enum Failure: String, LocalizedError {
    case install = "Enable launch at login from the installed Kabe.app in Applications."
    case missing = "macOS could not find the login item. Check the Kabe installation."
    case unchanged = "macOS did not apply the login item setting. Check Login Items."

    var errorDescription: String? { rawValue }
  }

  static func action(for state: SMAppService.Status) -> Action {
    switch state {
    case .notRegistered, .notFound: .register
    default: .report
    }
  }

  static func result(for state: SMAppService.Status) throws -> Outcome {
    switch state {
    case .enabled: return .enabled
    case .requiresApproval: return .requiresApproval
    case .notRegistered: throw Failure.unchanged
    case .notFound: throw Failure.missing
    @unknown default: throw Failure.missing
    }
  }

  @MainActor static func enable() throws -> Outcome {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let installed = [
      home.appendingPathComponent("Applications/Kabe.app").path, "/Applications/Kabe.app",
    ]
    let env = ProcessInfo.processInfo.environment
    guard env["KABE_DIRECTORY"] == nil, env["KABE_CONFIG"] == nil,
      Bundle.main.bundleIdentifier == "com.zillydev.kabe",
      installed.contains(Bundle.main.bundleURL.resolvingSymlinksInPath().path)
    else { throw Failure.install }

    let service = SMAppService.mainApp
    if action(for: service.status) == .register {
      do {
        try service.register()
      } catch {
        if service.status == .requiresApproval { return .requiresApproval }
        throw error
      }
    }
    return try result(for: service.status)
  }
}

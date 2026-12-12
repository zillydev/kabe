import Foundation
import ServiceManagement

enum LoginCommand: String {
  case status, on, off

  enum Action: Equatable {
    case register, unregister, report
  }

  enum Failure: String, LocalizedError {
    case install = "Run login commands from the installed Kabe.app in Applications."
    case approval = "Approve Kabe in System Settings → General → Login Items & Extensions."
    case missing = "macOS could not find the login item. Check the Kabe installation."
    case unchanged = "macOS did not apply the requested login setting. Check Login Items."

    var errorDescription: String? { rawValue }
  }

  func action(for state: SMAppService.Status) -> Action {
    switch (self, state) {
    case (.on, .notRegistered), (.on, .notFound): .register
    case (.off, .enabled), (.off, .requiresApproval): .unregister
    default: .report
    }
  }

  func result(for state: SMAppService.Status) throws -> String {
    switch state {
    case .enabled where self != .off: return "on"
    case .notRegistered where self != .on, .notFound where self != .on: return "off"
    case .requiresApproval where self == .status: return "requires-approval"
    case .requiresApproval where self == .on: throw Failure.approval
    case .enabled, .notRegistered, .requiresApproval: throw Failure.unchanged
    case .notFound: throw Failure.missing
    @unknown default: throw Failure.missing
    }
  }

  @MainActor func run() async throws -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let installed = [
      home.appendingPathComponent("Applications/Kabe.app").path, "/Applications/Kabe.app",
    ]
    guard ProcessInfo.processInfo.environment["KABE_DIRECTORY"] == nil,
      Bundle.main.bundleIdentifier == "com.zillydev.kabe",
      installed.contains(Bundle.main.bundleURL.resolvingSymlinksInPath().path)
    else { throw Failure.install }

    let service = SMAppService.mainApp
    switch action(for: service.status) {
    case .register:
      do {
        try service.register()
      } catch {
        if service.status == .requiresApproval { throw Failure.approval }
        throw error
      }
    case .unregister: try await service.unregister()
    case .report: break
    }
    return try result(for: service.status)
  }
}

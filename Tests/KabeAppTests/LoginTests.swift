import ServiceManagement
import Testing

@testable import KabeApp

@Test func loginDecisions() throws {
  for state in [SMAppService.Status.notRegistered, .enabled, .requiresApproval, .notFound] {
    #expect(LoginCommand.status.action(for: state) == .report)
    #expect(
      LoginCommand.on.action(for: state)
        == (state == .notRegistered || state == .notFound ? .register : .report))
    let canRemove = state == .enabled || state == .requiresApproval
    #expect(LoginCommand.off.action(for: state) == (canRemove ? .unregister : .report))
  }
  #expect(try LoginCommand.status.result(for: .notFound) == "off")
  #expect(try LoginCommand.off.result(for: .notFound) == "off")
  #expect(throws: LoginCommand.Failure.missing) { try LoginCommand.on.result(for: .notFound) }
  #expect(try LoginCommand.status.result(for: .requiresApproval) == "requires-approval")
  #expect(try LoginCommand.status.result(for: .notRegistered) == "off")
  #expect(try LoginCommand.status.result(for: .enabled) == "on")
  #expect(try LoginCommand.on.result(for: .enabled) == "on")
  #expect(try LoginCommand.off.result(for: .notRegistered) == "off")
  #expect(throws: LoginCommand.Failure.approval) {
    try LoginCommand.on.result(for: .requiresApproval)
  }
  #expect(throws: LoginCommand.Failure.unchanged) {
    try LoginCommand.on.result(for: .notRegistered)
  }
  #expect(throws: LoginCommand.Failure.unchanged) { try LoginCommand.off.result(for: .enabled) }
  #expect(throws: LoginCommand.Failure.unchanged) {
    try LoginCommand.off.result(for: .requiresApproval)
  }
}

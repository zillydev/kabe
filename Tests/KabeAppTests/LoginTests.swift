import Foundation
import ServiceManagement
import Testing

@testable import KabeApp

@Test func loginDecisions() throws {
  for state in [SMAppService.Status.notRegistered, .enabled, .requiresApproval, .notFound] {
    #expect(
      LoginRegistration.action(for: state)
        == (state == .notRegistered || state == .notFound ? .register : .report))
  }
  #expect(try LoginRegistration.result(for: .enabled) == .enabled)
  #expect(try LoginRegistration.result(for: .requiresApproval) == .requiresApproval)
  #expect(throws: LoginRegistration.Failure.unchanged) {
    try LoginRegistration.result(for: .notRegistered)
  }
  #expect(throws: LoginRegistration.Failure.missing) {
    try LoginRegistration.result(for: .notFound)
  }
}

@Test func expandPathResolvesHomePrefix() {
  let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
  #expect(ConfigSync.expandPath("~", home: home) == "/Users/example")
  #expect(
    ConfigSync.expandPath("~/Movies/loop.mp4", home: home) == "/Users/example/Movies/loop.mp4")
  #expect(ConfigSync.expandPath("/tmp/loop.mp4", home: home) == "/tmp/loop.mp4")
}

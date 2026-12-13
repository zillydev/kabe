import Foundation
import KabeCore
import Testing

@Test func userConfigDecodingAndValidation() throws {
  func decode(_ json: String) throws -> UserConfig {
    try JSONDecoder().decode(UserConfig.self, from: Data(json.utf8))
  }

  let minimal = try decode(#"{"video":"~/Movies/loop.mp4"}"#)
  #expect(
    minimal == UserConfig(video: "~/Movies/loop.mp4", coverageThreshold: 90, powerPolicy: .low))

  let full = try decode(
    #"{"video":"/tmp/clip.mov","coverage_threshold":75,"power_policy":"battery"}"#)
  #expect(full == UserConfig(video: "/tmp/clip.mov", coverageThreshold: 75, powerPolicy: .battery))

  for invalid in [
    #"{}"#,
    #"{"video":""}"#,
    #"{"video":"   "}"#,
    #"{"video":"a.mp4","coverage_threshold":0}"#,
    #"{"video":"a.mp4","coverage_threshold":101}"#,
    #"{"video":"a.mp4","power_policy":"always"}"#,
  ] {
    #expect(throws: Error.self) { _ = try decode(invalid) }
  }
}

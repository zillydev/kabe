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
    #"{"video":"\r\n\t"}"#,
    #"{"video":"a.mp4","coverage_threshold":0}"#,
    #"{"video":"a.mp4","coverage_threshold":101}"#,
    #"{"video":"a.mp4","power_policy":"always"}"#,
    #"{"video":"a.mp4","powerPolicy":"off"}"#,
    #"{"video":"a.mp4","coverageThreshold":50}"#,
    #"{"video":"a.mp4","unknown":true}"#,
  ] {
    #expect(throws: Error.self) { _ = try decode(invalid) }
  }
}

@Test func videoFileValidatesCanonicalUUID() {
  let validUpper = VideoFile(
    id: "01234567-89AB-CDEF-0123-456789ABCDEF", container: .mp4, name: "clip.mp4")
  #expect(validUpper.filename == "01234567-89AB-CDEF-0123-456789ABCDEF.mp4")

  let validLower = VideoFile(
    id: "01234567-89ab-cdef-0123-456789abcdef", container: .mov, name: "clip.mov")
  #expect(validLower.filename == "01234567-89ab-cdef-0123-456789abcdef.mov")

  for bad in [
    String(repeating: "-", count: 36),
    String(repeating: "A", count: 36),
    "01234567-89AB-CDEF-0123-456789ABCDEG",
    "012345678-9AB-CDEF-0123-456789ABCDEF",
    "../escape.mp4",
  ] {
    #expect(VideoFile(id: bad, container: .mp4, name: "bad.mp4").filename == nil)
  }
}

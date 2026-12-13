package struct UserConfig: Equatable, Sendable {
  package let video: String
  package let coverageThreshold: Int
  package let powerPolicy: PowerPolicy

  package init(video: String, coverageThreshold: Int = 90, powerPolicy: PowerPolicy = .low) {
    self.video = video
    self.coverageThreshold = coverageThreshold
    self.powerPolicy = powerPolicy
  }
}

extension UserConfig: Decodable {
  private struct AnyCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
  }

  private enum CodingKeys: String, CodingKey {
    case video
    case coverageThreshold = "coverage_threshold"
    case powerPolicy = "power_policy"
  }

  package init(from decoder: Decoder) throws {
    let raw = try decoder.container(keyedBy: AnyCodingKey.self)
    let allowed: Set<String> = [
      CodingKeys.video.rawValue,
      CodingKeys.coverageThreshold.rawValue,
      CodingKeys.powerPolicy.rawValue,
    ]
    let unknown = raw.allKeys.map(\.stringValue).filter { !allowed.contains($0) }.sorted()
    guard unknown.isEmpty else {
      throw DecodingError.dataCorrupted(
        .init(
          codingPath: decoder.codingPath,
          debugDescription: "Unknown config keys: \(unknown.joined(separator: ", "))"))
    }
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    let rawVideo = try fields.decode(String.self, forKey: .video)
    let threshold = try fields.decodeIfPresent(Int.self, forKey: .coverageThreshold) ?? 90
    let policy = try fields.decodeIfPresent(PowerPolicy.self, forKey: .powerPolicy) ?? .low
    guard !rawVideo.isEmpty,
      !rawVideo.allSatisfy(\.isWhitespace),
      (1...100).contains(threshold)
    else {
      throw DecodingError.dataCorrupted(
        .init(
          codingPath: decoder.codingPath,
          debugDescription: "Provide a video path and coverage_threshold in 1...100"))
    }
    video = rawVideo
    coverageThreshold = threshold
    powerPolicy = policy
  }
}

package enum ProbeColor: String, Codable, Sendable {
  case coral
  case indigo

  package var rgb: (Int, Int, Int) {
    switch self {
    case .coral: (244, 96, 78)
    case .indigo: (68, 64, 200)
    }
  }
}

package struct VideoFile: Codable, Equatable, Sendable {
  package enum Container: String, Codable, Sendable { case mp4, mov, m4v }
  package let id: String
  package let container: Container
  package let name: String
  package let sourcePath: String?
  package let sourceSize: Int64?
  package let sourceModified: Double?

  package init(
    id: String, container: Container, name: String, sourcePath: String? = nil,
    sourceSize: Int64? = nil, sourceModified: Double? = nil
  ) {
    self.id = id
    self.container = container
    self.name = name
    self.sourcePath = sourcePath
    self.sourceSize = sourceSize
    self.sourceModified = sourceModified
  }

  package var posterFilename: String? { filename.map { $0 + ".png" } }

  package var filename: String? {
    guard id.utf8.count == 36,
      id.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) || (65...70).contains($0) })
    else { return nil }
    return "\(id).\(container.rawValue)"
  }
}

package struct WallpaperRequest: Codable, Equatable, Sendable {
  package static let directory = "/Users/Shared/Kabe"
  package static let notification = "com.zillydev.kabe.control"

  package let id: String
  package let color: ProbeColor?
  package let video: VideoFile?
  package let coverageThreshold: Int
  package let powerPolicy: PowerPolicy

  package func pauseReasons(_ observation: DesktopObservation?) -> PauseReasons {
    guard let video else { return [] }
    var reasons: PauseReasons = []
    if let observation, observation.videoID == video.id {
      reasons.formUnion(observation.suspended)
      if let power = observation.power, powerPolicy.pauses(power) { reasons.insert(.battery) }
      if observation.minimumCoverage >= Double(coverageThreshold) { reasons.insert(.coverage) }
    }
    return reasons
  }

  package func samplingInterval(_ observation: DesktopObservation) -> Int? {
    let reasons = pauseReasons(observation)
    guard reasons.isDisjoint(with: [.systemSleep, .displaySleep]) else { return nil }
    return reasons.subtracting([.coverage]).isEmpty ? 1 : 15
  }

  package init(
    id: String, color: ProbeColor, coverageThreshold: Int = 90, powerPolicy: PowerPolicy = .low
  ) {
    self.powerPolicy = powerPolicy
    self.coverageThreshold = coverageThreshold
    self.id = id
    self.color = color
    video = nil
  }

  package init(
    id: String, video: VideoFile, coverageThreshold: Int = 90, powerPolicy: PowerPolicy = .low
  ) {
    self.powerPolicy = powerPolicy
    self.coverageThreshold = coverageThreshold
    self.id = id
    self.video = video
    color = nil
  }

  package init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    id = try fields.decode(String.self, forKey: .id)
    color = try fields.decodeIfPresent(ProbeColor.self, forKey: .color)
    video = try fields.decodeIfPresent(VideoFile.self, forKey: .video)
    powerPolicy = try fields.decodeIfPresent(PowerPolicy.self, forKey: .powerPolicy) ?? .low
    coverageThreshold = try fields.decodeIfPresent(Int.self, forKey: .coverageThreshold) ?? 90
    guard (1...100).contains(coverageThreshold),
      (color != nil && video == nil) || (color == nil && video?.filename != nil)
    else {
      throw DecodingError.dataCorrupted(
        .init(
          codingPath: decoder.codingPath, debugDescription: "Select one color or a staged video"))
    }
  }
}

package struct VideoStatus: Codable, Sendable {
  package let rate: Double
  package let seconds: Double
  package let frames: Int
  package let loops: Int
  package let minimumLoopLeadSeconds: Double?
  package let error: String?

  package init(
    rate: Double, seconds: Double, frames: Int, loops: Int, minimumLoopLeadSeconds: Double?,
    error: String?
  ) {
    self.rate = rate
    self.seconds = seconds
    self.frames = frames
    self.loops = loops
    self.minimumLoopLeadSeconds = minimumLoopLeadSeconds
    self.error = error
  }
}

package struct WallpaperStatus: Codable, Sendable {
  package let pid: Int32
  package let request: WallpaperRequest
  package let contexts: Int
  package let playback: VideoStatus?
  package let lockScreenActive: Bool?
  package let pausedReasons: [PauseReason]?
  package let minimumCoverage: Double?
  package let power: PowerReading?

  package init(
    pid: Int32, request: WallpaperRequest, contexts: Int, playback: VideoStatus? = nil,
    observation: DesktopObservation? = nil
  ) {
    let reasons = request.pauseReasons(observation)
    let effective = Playback(reasons: reasons).effectiveReasons
    lockScreenActive = playback == nil ? nil : reasons.contains(.locked)
    pausedReasons = playback == nil ? nil : PauseReason.allCases.filter { effective.contains($0) }
    let current = observation?.videoID == request.video?.id ? observation : nil
    minimumCoverage = current?.minimumCoverage
    power = current?.power
    self.pid = pid
    self.request = request
    self.contexts = contexts
    self.playback = playback
  }
}

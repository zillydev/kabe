import AVFoundation
import Foundation
import KabeCore

struct LoopTimeline {
  private var first: CMTime?
  private var previous: CMTime?
  private var offset = CMTime.zero
  private var end = CMTime.zero

  mutating func append(_ pts: CMTime, duration: CMTime) throws -> CMTime {
    guard pts.isNumeric, previous.map({ $0 < pts }) ?? true else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let step =
      duration.isNumeric && duration > .zero
      ? duration : previous.map { pts - $0 } ?? CMTime(value: 1, timescale: 30)
    if first == nil { first = pts }
    let time = offset + (pts - (first ?? pts))
    end = time + step
    previous = pts
    return time
  }

  mutating func finish() throws -> CMTime {
    guard first != nil, end > offset else { throw CocoaError(.fileReadCorruptFile) }
    let duration = end - offset
    offset = end
    first = nil
    previous = nil
    return duration
  }
}

// One producer owns the readers. The lock serializes clock changes and delivery to live surfaces.
final class VideoRenderer: @unchecked Sendable {
  let url: URL
  let clock: CMTimebase
  private let lock = NSLock()
  private var targets: [AVSampleBufferVideoRenderer] = []
  private var task: Task<Void, Never>?
  private var playback = Playback()
  private var paused: Bool { !playback.effectiveReasons.isEmpty }
  private var stopped = false
  private var waiter: CheckedContinuation<Void, Never>?
  private var pictures: [SnapshotFrame] = []
  private var frames = 0
  private var length = 0.0
  private var minimumLoopLead: Double?
  private var failure: String?
  private let publish: (@Sendable () -> Void)?

  init(url: URL, publish: (@Sendable () -> Void)? = nil) throws {
    self.url = url
    self.publish = publish
    var value: CMTimebase?
    guard
      CMTimebaseCreateWithSourceClock(
        allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &value)
        == noErr, let value, CMTimebaseSetTime(value, time: .zero) == noErr
    else { throw CocoaError(.featureUnsupported) }
    clock = value
  }

  // The producer queues future frames. Snapshot the last one due on the shared clock.
  var snapshotFrame: SnapshotFrame? {
    lock.withLock {
      let now = CMTimebaseGetTime(clock)
      return pictures.last { $0.time <= now }
    }
  }

  var status: VideoStatus {
    lock.withLock {
      let seconds = CMTimebaseGetTime(clock).seconds
      return VideoStatus(
        rate: CMTimebaseGetRate(clock), seconds: seconds, frames: frames,
        loops: length > 0 ? Int(seconds / length) : 0, minimumLoopLeadSeconds: minimumLoopLead,
        error: failure)
    }
  }

  @MainActor func configure(_ layers: [AVSampleBufferDisplayLayer], reasons: PauseReasons) {
    lock.withLock {
      guard !stopped else { return }
      targets = layers.map { $0.sampleBufferRenderer }
      playback.reasons = reasons
      updateRate()
      if !paused {
        waiter?.resume()
        waiter = nil
      }
      if task == nil {
        task = Task.detached(priority: .utility) { [weak self] in await self?.run() }
      }
    }
  }

  func stop() {
    lock.withLock {
      stopped = true
      task?.cancel()
      task = nil
      waiter?.resume()
      waiter = nil
      targets.removeAll()
      pictures.removeAll()
      updateRate()
    }
  }

  private func updateRate() {
    playback.loaded = frames > 0 && !stopped && failure == nil
    CMTimebaseSetRate(clock, rate: playback.state == .playing ? 1 : 0)
  }

  private func ready() async throws {
    while true {
      try Task.checkCancellation()
      if lock.withLock({ paused && frames > 0 }) {
        await withCheckedContinuation { continuation in
          lock.withLock {
            if paused && !stopped { waiter = continuation } else { continuation.resume() }
          }
        }
        continue
      }
      let canEnqueue = try lock.withLock {
        for target in targets where target.status == .failed {
          throw target.error ?? CocoaError(.fileReadCorruptFile)
        }
        return targets.contains(where: \.isReadyForMoreMediaData)
      }
      if canEnqueue { return }
      try await Task.sleep(for: .milliseconds(8))
    }
  }

  private func run() async {
    do {
      let asset = AVURLAsset(url: url)
      guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw CocoaError(.fileReadCorruptFile)
      }
      var timeline = LoopTimeline()
      var nextReport = 0.0
      while true {
        try await ready()
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
          track: track,
          outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String:
              kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
          ])
        output.alwaysCopiesSampleData = false
        let provider = reader.outputProvider(for: output)
        try reader.start()
        var firstFrame = true
        while let sample = try await provider.next() {
          let pts = try timeline.append(sample.presentationTimeStamp, duration: sample.duration)
          // Keep a short lead across reader restarts without decoding the whole file ahead.
          while true {
            try await ready()
            let lead = pts.seconds - CMTimebaseGetTime(clock).seconds
            if lead > 0.24 {
              try await Task.sleep(for: .seconds(min(lead - 0.15, 0.25)))
              continue
            }
            let accepted = try sample.withUnsafeSampleBuffer { buffer in
              try enqueue(buffer, at: pts, firstFrame: firstFrame)
            }
            if accepted { break }
          }
          firstFrame = false
          if let publish, pts.seconds >= nextReport {
            nextReport = pts.seconds + 0.5
            publish()
          }
          try await ready()
        }
        if let error = reader.error { throw error }
        let duration = try timeline.finish()
        lock.withLock { length = duration.seconds }
      }
    } catch {
      if Task.isCancelled { return }
      lock.withLock {
        failure = error.localizedDescription
        updateRate()
      }
      publish?()
    }
  }

  private func enqueue(_ sample: CMSampleBuffer, at time: CMTime, firstFrame: Bool) throws -> Bool {
    try lock.withLock {
      guard !stopped, !paused || frames == 0 else { return false }
      var timing = CMSampleTimingInfo(
        duration: sample.duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
      var result: CMSampleBuffer?
      guard
        CMSampleBufferCreateCopyWithNewTiming(
          allocator: kCFAllocatorDefault, sampleBuffer: sample, sampleTimingEntryCount: 1,
          sampleTimingArray: &timing, sampleBufferOut: &result) == noErr, let result
      else { throw CocoaError(.fileReadCorruptFile) }
      var sent = false
      for target in targets where target.isReadyForMoreMediaData {
        target.enqueue(result)
        sent = true
      }
      if sent {
        if firstFrame && frames > 0 {
          let lead = time.seconds - CMTimebaseGetTime(clock).seconds
          minimumLoopLead = min(minimumLoopLead ?? lead, lead)
        }
        if let buffer = sample.imageBuffer {
          let now = CMTimebaseGetTime(clock)
          pictures.append(SnapshotFrame(time: time, buffer: buffer))
          if let index = pictures.lastIndex(where: { $0.time <= now }), index > 0 {
            pictures.removeFirst(index)
          }
        }
        frames += 1
        if frames == 1 { updateRate() }
      }
      return sent
    }
  }
}

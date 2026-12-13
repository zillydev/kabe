import AVFoundation
import Foundation
import KabeCore
import VideoToolbox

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

  mutating func continueFromEnd() {
    offset = end
    first = nil
    previous = nil
  }
}

struct FrameReorderQueue {
  struct Entry: @unchecked Sendable {
    let pts: CMTime
    let duration: CMTime
    let buffer: CVPixelBuffer
  }

  private var pending: [Entry] = []
  private(set) var maxDepth = 0

  mutating func observeInput(pts: CMTime, dts: CMTime) {
    if dts.isValid && pts.isNumeric && dts.isNumeric && pts > dts {
      maxDepth = max(maxDepth, 4)
    }
  }

  mutating func push(_ entry: Entry) {
    let index = pending.firstIndex { $0.pts > entry.pts } ?? pending.endIndex
    pending.insert(entry, at: index)
  }

  mutating func popReady(flushAll: Bool = false) -> [Entry] {
    if flushAll {
      let all = pending
      pending.removeAll(keepingCapacity: true)
      return all
    }
    guard pending.count > maxDepth else { return [] }
    let count = pending.count - maxDepth
    let ready = Array(pending.prefix(count))
    pending.removeFirst(count)
    return ready
  }
}

private final class HardwareDecoder: @unchecked Sendable {
  private let lock = NSLock()
  private var session: VTDecompressionSession?
  private var inputFormat: CMFormatDescription?
  private var outputFormat: CMVideoFormatDescription?
  private var queue = FrameReorderQueue()
  private var decodeError: OSStatus = noErr

  deinit {
    invalidate()
  }

  func invalidate() {
    let current = lock.withLock { () -> VTDecompressionSession? in
      let s = session
      session = nil
      inputFormat = nil
      outputFormat = nil
      _ = queue.popReady(flushAll: true)
      return s
    }
    if let current {
      VTDecompressionSessionInvalidate(current)
    }
  }

  private func ensureSession(for format: CMFormatDescription) throws -> VTDecompressionSession {
    if let existing = lock.withLock({ () -> VTDecompressionSession? in
      guard let current = inputFormat,
        CMFormatDescriptionEqual(current, otherFormatDescription: format)
      else { return nil }
      return session
    }) {
      return existing
    }
    _ = drain()
    invalidate()
    var created: VTDecompressionSession?
    let spec: [String: Any] = [
      kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String: true
    ]
    let attrs: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
      kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
    ]
    let status = VTDecompressionSessionCreate(
      allocator: kCFAllocatorDefault,
      formatDescription: format,
      decoderSpecification: spec as CFDictionary,
      imageBufferAttributes: attrs as CFDictionary,
      outputCallback: nil,
      decompressionSessionOut: &created)
    guard status == noErr, let created else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    lock.withLock {
      session = created
      inputFormat = format
      outputFormat = nil
    }
    return created
  }

  func decode(_ sample: CMSampleBuffer, skipOutput: Bool, synchronous: Bool = false) throws
    -> [FrameReorderQueue.Entry]
  {
    let count = CMSampleBufferGetNumSamples(sample)
    guard count > 0 else { return [] }
    if count > 1 {
      var entries: [FrameReorderQueue.Entry] = []
      for index in 0..<count {
        var single: CMSampleBuffer?
        let copyStatus = CMSampleBufferCopySampleBufferForRange(
          allocator: kCFAllocatorDefault, sampleBuffer: sample,
          sampleRange: CFRange(location: index, length: 1), sampleBufferOut: &single)
        guard copyStatus == noErr, let single else {
          throw NSError(domain: NSOSStatusErrorDomain, code: Int(copyStatus))
        }
        entries.append(
          contentsOf: try decodeSingle(single, skipOutput: skipOutput, synchronous: synchronous))
      }
      return entries
    }
    return try decodeSingle(sample, skipOutput: skipOutput, synchronous: synchronous)
  }

  private func decodeSingle(_ sample: CMSampleBuffer, skipOutput: Bool, synchronous: Bool) throws
    -> [FrameReorderQueue.Entry]
  {
    guard let format = CMSampleBufferGetFormatDescription(sample) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let active = try ensureSession(for: format)
    let pts = CMSampleBufferGetPresentationTimeStamp(sample)
    let dts = CMSampleBufferGetDecodeTimeStamp(sample)
    let duration = CMSampleBufferGetDuration(sample)
    lock.withLock { queue.observeInput(pts: pts, dts: dts) }

    var flags: VTDecodeFrameFlags =
      synchronous ? [] : [._EnableAsynchronousDecompression, ._EnableTemporalProcessing]
    if skipOutput { flags.insert(._DoNotOutputFrame) }
    var info = VTDecodeInfoFlags()
    let status = VTDecompressionSessionDecodeFrame(
      active, sampleBuffer: sample, flags: flags, infoFlagsOut: &info
    ) { [weak self] err, _, imageBuffer, outPTS, outDuration in
      guard let self else { return }
      if err != noErr {
        self.lock.withLock { self.decodeError = err }
        return
      }
      guard !skipOutput, let pixelBuffer = imageBuffer else { return }
      let framePTS = outPTS.isNumeric ? outPTS : pts
      let frameDuration = outDuration.isNumeric && outDuration > .zero ? outDuration : duration
      self.lock.withLock {
        self.queue.push(
          FrameReorderQueue.Entry(pts: framePTS, duration: frameDuration, buffer: pixelBuffer))
      }
    }
    guard status == noErr else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    return try lock.withLock {
      if decodeError != noErr {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(decodeError))
      }
      return queue.popReady()
    }
  }

  func drain() -> [FrameReorderQueue.Entry] {
    if let active = lock.withLock({ session }) {
      VTDecompressionSessionWaitForAsynchronousFrames(active)
    }
    return lock.withLock { queue.popReady(flushAll: true) }
  }

  func formatDescription(for buffer: CVPixelBuffer) throws -> CMVideoFormatDescription {
    if let cached = lock.withLock({ outputFormat }) { return cached }
    var created: CMVideoFormatDescription?
    guard
      CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &created)
        == noErr, let created
    else { throw CocoaError(.fileReadCorruptFile) }
    lock.withLock { outputFormat = created }
    return created
  }
}

// One producer owns the reader and hardware decoder. The lock serializes clock changes and delivery.
final class VideoRenderer: @unchecked Sendable {
  let url: URL
  let clock: CMTimebase
  private let lock = NSLock()
  private var targets: [AVSampleBufferVideoRenderer] = []
  private var task: Task<Void, Never>?
  private var teardownTask: Task<Void, Never>?
  private var playback = Playback()
  private var paused: Bool { !playback.effectiveReasons.isEmpty }
  private var shouldReleaseDecoder = false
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
      let wasPaused = paused
      targets = layers.map { $0.sampleBufferRenderer }
      playback.reasons = reasons
      updateRate()
      if !paused {
        shouldReleaseDecoder = false
        teardownTask?.cancel()
        teardownTask = nil
        waiter?.resume()
        waiter = nil
      } else if !wasPaused && frames > 0 {
        scheduleTeardown()
      }
      if task == nil {
        task = Task.detached(priority: .utility) { [weak self] in await self?.run() }
      }
    }
  }

  func stop() {
    lock.withLock {
      stopped = true
      teardownTask?.cancel()
      teardownTask = nil
      task?.cancel()
      task = nil
      waiter?.resume()
      waiter = nil
      targets.removeAll()
      pictures.removeAll()
      updateRate()
    }
  }

  private func scheduleTeardown() {
    teardownTask?.cancel()
    teardownTask = Task.detached(priority: .utility) { [weak self] in
      try? await Task.sleep(for: .milliseconds(800))
      guard !Task.isCancelled, let self else { return }
      self.lock.withLock {
        guard self.paused, !self.stopped else { return }
        self.shouldReleaseDecoder = true
        self.waiter?.resume()
        self.waiter = nil
      }
    }
  }

  private func updateRate() {
    playback.loaded = frames > 0 && !stopped && failure == nil
    CMTimebaseSetRate(clock, rate: playback.state == .playing ? 1 : 0)
  }

  private func releaseQueuedForPause() {
    lock.withLock {
      let now = CMTimebaseGetTime(clock)
      if let current = pictures.last(where: { $0.time <= now }) {
        pictures = [current]
      }
    }
  }

  private enum ReadyState {
    case proceed
    case releaseDecoder
  }

  private func ready(hasActiveDecoder: Bool) async throws -> ReadyState {
    while true {
      try Task.checkCancellation()
      let decision: ReadyState? = lock.withLock {
        if paused && frames > 0 {
          if hasActiveDecoder && shouldReleaseDecoder { return .releaseDecoder }
          return nil
        }
        return .proceed
      }
      if decision == .releaseDecoder { return .releaseDecoder }
      if decision == nil {
        await withCheckedContinuation { continuation in
          lock.withLock {
            if paused && !stopped && !(hasActiveDecoder && shouldReleaseDecoder) {
              waiter = continuation
            } else {
              continuation.resume()
            }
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
      if canEnqueue { return .proceed }
      try await Task.sleep(for: .milliseconds(8))
    }
  }

  private func run() async {
    let decoder = HardwareDecoder()
    defer { decoder.invalidate() }
    do {
      let asset = AVURLAsset(url: url)
      guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let assetDuration = try await asset.load(.duration)
      if assetDuration.isNumeric && assetDuration.seconds > 0 {
        lock.withLock { length = assetDuration.seconds }
      }
      var timeline = LoopTimeline()
      var nextReport = 0.0
      var resumeTime: CMTime?
      var lastAssetEnd = CMTime.zero

      while true {
        if case .releaseDecoder = try await ready(hasActiveDecoder: false) { continue }
        let reader = try AVAssetReader(asset: asset)
        let isPartialPass = resumeTime != nil
        if let seekTo = resumeTime {
          reader.timeRange = CMTimeRange(start: seekTo, duration: .positiveInfinity)
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        let provider = reader.outputProvider(for: output)
        try reader.start()
        var firstFrame = !isPartialPass
        var deliveredInPass = false
        var releasedForPause = false
        let seekTarget = resumeTime
        if seekTarget != nil {
          timeline.continueFromEnd()
        }
        resumeTime = nil

        func deliver(_ entry: FrameReorderQueue.Entry) async throws -> Bool {
          if let seekTarget, entry.pts < seekTarget { return false }
          let pts = try timeline.append(entry.pts, duration: entry.duration)
          let desc = try decoder.formatDescription(for: entry.buffer)
          while true {
            if case .releaseDecoder = try await ready(hasActiveDecoder: true) {
              return true
            }
            let lead = pts.seconds - CMTimebaseGetTime(clock).seconds
            if lead > 0.12 {
              try await Task.sleep(for: .seconds(max(0.01, min(lead - 0.06, 0.12))))
              continue
            }
            let accepted = try enqueue(
              entry.buffer, format: desc, duration: entry.duration, at: pts, firstFrame: firstFrame)
            if accepted { break }
          }
          firstFrame = false
          deliveredInPass = true
          lastAssetEnd = entry.pts + entry.duration
          if let publish, pts.seconds >= nextReport {
            nextReport = pts.seconds + 0.5
            publish()
          }
          return false
        }

        while let sample = try await provider.next() {
          if case .releaseDecoder = try await ready(hasActiveDecoder: true) {
            releasedForPause = true
            break
          }
          let skip = seekTarget.map { sample.presentationTimeStamp < $0 } ?? false
          let needFirst = lock.withLock { frames == 0 }
          let decoded = try sample.withUnsafeSampleBuffer { buffer in
            try decoder.decode(buffer, skipOutput: skip, synchronous: needFirst)
          }
          for entry in decoded {
            if try await deliver(entry) {
              releasedForPause = true
              break
            }
          }
          if releasedForPause { break }
        }

        if releasedForPause {
          reader.cancelReading()
          decoder.invalidate()
          releaseQueuedForPause()
          resumeTime = lastAssetEnd < assetDuration ? lastAssetEnd : .zero
          continue
        }

        for entry in decoder.drain() {
          if try await deliver(entry) {
            releasedForPause = true
            break
          }
        }
        if releasedForPause {
          decoder.invalidate()
          releaseQueuedForPause()
          resumeTime = lastAssetEnd < assetDuration ? lastAssetEnd : .zero
          continue
        }

        if let error = reader.error { throw error }
        if deliveredInPass {
          let passDuration = try timeline.finish()
          if !isPartialPass {
            lock.withLock { length = passDuration.seconds }
          }
        } else if isPartialPass {
          timeline.continueFromEnd()
        } else {
          _ = try timeline.finish()
        }
        lastAssetEnd = .zero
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

  private func enqueue(
    _ pixelBuffer: CVPixelBuffer, format: CMVideoFormatDescription, duration: CMTime,
    at time: CMTime, firstFrame: Bool
  ) throws -> Bool {
    try lock.withLock {
      guard !stopped, !paused || frames == 0 else { return false }
      var timing = CMSampleTimingInfo(
        duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
      var result: CMSampleBuffer?
      guard
        CMSampleBufferCreateForImageBuffer(
          allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, dataReady: true,
          makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
          sampleTiming: &timing, sampleBufferOut: &result) == noErr, let result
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
        let now = CMTimebaseGetTime(clock)
        pictures.append(SnapshotFrame(time: time, buffer: pixelBuffer))
        if let index = pictures.lastIndex(where: { $0.time <= now }), index > 0 {
          pictures.removeFirst(index)
        }
        frames += 1
        if frames == 1 {
          updateRate()
          if paused { scheduleTeardown() }
        }
      }
      return sent
    }
  }
}

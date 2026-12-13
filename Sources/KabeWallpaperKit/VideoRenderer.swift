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
  private var maxInputPTS: CMTime?
  private var lastDTS: CMTime?
  private(set) var maxDepth = 0

  mutating func observeInput(pts: CMTime, dts: CMTime, duration: CMTime = .invalid) {
    let step: CMTime?
    if duration.isNumeric && duration > .zero {
      step = duration
    } else if let lastDTS, dts.isNumeric, dts > lastDTS {
      step = dts - lastDTS
    } else {
      step = nil
    }
    if dts.isNumeric { lastDTS = dts }
    guard pts.isNumeric else { return }

    var gap: CMTime?
    if dts.isValid && dts.isNumeric && pts > dts {
      gap = pts - dts
    }
    if let maxPTS = maxInputPTS, pts < maxPTS {
      let back = maxPTS - pts
      gap = gap.map { max($0, back) } ?? back
    }
    if let gap {
      let estimated = step.map { Int(ceil(gap.seconds / $0.seconds)) } ?? 4
      // Cap at the H.264/HEVC DPB maximum of 16 frames.
      maxDepth = max(maxDepth, min(16, max(4, estimated + 1)))
    }
    maxInputPTS = maxInputPTS.map { max($0, pts) } ?? pts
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
  private var generation: UInt64 = 0
  private var session: VTDecompressionSession?
  private var inputFormat: CMFormatDescription?
  private var outputFormat: CMVideoFormatDescription?
  private var queue = FrameReorderQueue()
  private var decodeError: OSStatus = noErr

  var isActive: Bool { lock.withLock { session != nil } }

  deinit {
    invalidate()
  }

  func invalidate() {
    let current = lock.withLock { () -> VTDecompressionSession? in
      generation &+= 1
      let active = session
      session = nil
      inputFormat = nil
      outputFormat = nil
      decodeError = noErr
      queue = FrameReorderQueue()
      return active
    }
    if let current {
      VTDecompressionSessionInvalidate(current)
    }
  }

  private func ensureSession(for format: CMFormatDescription) throws -> (
    session: VTDecompressionSession, generation: UInt64
  ) {
    if let existing = lock.withLock({ () -> (VTDecompressionSession, UInt64)? in
      guard let current = inputFormat,
        CMFormatDescriptionEqual(current, otherFormatDescription: format),
        let active = session
      else { return nil }
      return (active, generation)
    }) {
      return existing
    }
    _ = drain()
    invalidate()
    var created: VTDecompressionSession?
    let spec: [String: Any] = [
      kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String: true
    ]
    // Let VideoToolbox select the native IOSurface format (8-bit NV12 or 10-bit P010 for HDR).
    let attrs: [String: Any] = [
      kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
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
    let sessionGeneration = lock.withLock { () -> UInt64 in
      session = created
      inputFormat = format
      outputFormat = nil
      return generation
    }
    return (created, sessionGeneration)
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
    let (active, sessionGeneration) = try ensureSession(for: format)
    let pts = CMSampleBufferGetPresentationTimeStamp(sample)
    let dts = CMSampleBufferGetDecodeTimeStamp(sample)
    let duration = CMSampleBufferGetDuration(sample)
    lock.withLock { queue.observeInput(pts: pts, dts: dts, duration: duration) }

    var flags: VTDecodeFrameFlags =
      synchronous ? [] : [._EnableAsynchronousDecompression, ._EnableTemporalProcessing]
    if skipOutput { flags.insert(._DoNotOutputFrame) }
    var info = VTDecodeInfoFlags()
    let status = VTDecompressionSessionDecodeFrame(
      active, sampleBuffer: sample, flags: flags, infoFlagsOut: &info
    ) { [weak self] err, _, imageBuffer, outPTS, outDuration in
      guard let self else { return }
      if err != noErr {
        self.lock.withLock {
          if self.generation == sessionGeneration { self.decodeError = err }
        }
        return
      }
      guard !skipOutput, let pixelBuffer = imageBuffer else { return }
      let framePTS = outPTS.isNumeric ? outPTS : pts
      let frameDuration = outDuration.isNumeric && outDuration > .zero ? outDuration : duration
      self.lock.withLock {
        guard self.generation == sessionGeneration else { return }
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

// Convert AVFoundation top-left track orientation to macOS bottom-left CoreAnimation/CG orientation.
func videoOrientationTransform(from preferredTransform: CGAffineTransform) -> CGAffineTransform {
  let linear = CGAffineTransform(
    a: preferredTransform.a, b: -preferredTransform.b,
    c: -preferredTransform.c, d: preferredTransform.d, tx: 0, ty: 0)
  return linear.isIdentity ? .identity : linear
}

// One producer owns the reader and hardware decoder. The lock serializes clock changes and delivery.
final class VideoRenderer: @unchecked Sendable {
  let url: URL
  let clock: CMTimebase
  private let teardownDelay: Duration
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
  private var orientation = CGAffineTransform.identity
  private var decoderActive = false
  private var decoderReleases = 0
  private var lastSeekResume: Double?
  private let publish: (@Sendable () -> Void)?
  private let onTransform: (@MainActor @Sendable (CGAffineTransform) -> Void)?

  init(
    url: URL,
    teardownDelay: Duration = .milliseconds(800),
    onTransform: (@MainActor @Sendable (CGAffineTransform) -> Void)? = nil,
    publish: (@Sendable () -> Void)? = nil
  ) throws {
    self.url = url
    self.teardownDelay = teardownDelay
    self.onTransform = onTransform
    self.publish = publish
    var value: CMTimebase?
    guard
      CMTimebaseCreateWithSourceClock(
        allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &value)
        == noErr, let value, CMTimebaseSetTime(value, time: .zero) == noErr
    else { throw CocoaError(.featureUnsupported) }
    clock = value
  }

  var hasFailed: Bool { lock.withLock { failure != nil } }
  var isDecoderActive: Bool { lock.withLock { decoderActive } }
  var decoderReleaseCount: Int { lock.withLock { decoderReleases } }
  var lastResumeTimeSeconds: Double? { lock.withLock { lastSeekResume } }
  var orientationTransform: CGAffineTransform { lock.withLock { orientation } }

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
      decoderActive = false
      updateRate()
    }
  }

  private func scheduleTeardown() {
    teardownTask?.cancel()
    let delay = teardownDelay
    teardownTask = Task.detached(priority: .utility) { [weak self] in
      try? await Task.sleep(for: delay)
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
      decoderActive = false
      decoderReleases += 1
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
        for target in targets {
          if target.requiresFlushToResumeDecoding {
            target.flush()
          }
          if target.status == .failed {
            throw target.error ?? CocoaError(.fileReadCorruptFile)
          }
        }
        return !targets.isEmpty && targets.allSatisfy(\.isReadyForMoreMediaData)
      }
      if canEnqueue { return .proceed }
      try await Task.sleep(for: .milliseconds(8))
    }
  }

  private func run() async {
    let decoder = HardwareDecoder()
    defer {
      decoder.invalidate()
      lock.withLock { decoderActive = false }
    }
    do {
      let asset = AVURLAsset(url: url)
      guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let assetDuration = try await asset.load(.duration)
      let trackTransform = videoOrientationTransform(
        from: try await track.load(.preferredTransform))
      lock.withLock {
        if assetDuration.isNumeric && assetDuration.seconds > 0 {
          length = assetDuration.seconds
        }
        orientation = trackTransform
      }
      if !trackTransform.isIdentity, let onTransform {
        await onTransform(trackTransform)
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
          lock.withLock { lastSeekResume = seekTo.seconds }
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
          var nextTimeline = timeline
          let pts = try nextTimeline.append(entry.pts, duration: entry.duration)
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
              entry.buffer, format: desc, duration: entry.duration, at: pts, firstFrame: firstFrame,
              transform: trackTransform)
            if accepted { break }
          }
          // Commit timeline progression only after the frame is enqueued on all active surfaces.
          timeline = nextTimeline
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
          lock.withLock { decoderActive = decoder.isActive }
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
    at time: CMTime, firstFrame: Bool, transform: CGAffineTransform
  ) throws -> Bool {
    try lock.withLock {
      guard !stopped, !paused || frames == 0,
        !targets.isEmpty, targets.allSatisfy(\.isReadyForMoreMediaData)
      else { return false }
      var timing = CMSampleTimingInfo(
        duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
      var result: CMSampleBuffer?
      guard
        CMSampleBufferCreateForImageBuffer(
          allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, dataReady: true,
          makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
          sampleTiming: &timing, sampleBufferOut: &result) == noErr, let result
      else { throw CocoaError(.fileReadCorruptFile) }
      for target in targets {
        target.enqueue(result)
      }
      if firstFrame && frames > 0 {
        let lead = time.seconds - CMTimebaseGetTime(clock).seconds
        minimumLoopLead = min(minimumLoopLead ?? lead, lead)
      }
      let now = CMTimebaseGetTime(clock)
      pictures.append(SnapshotFrame(time: time, buffer: pixelBuffer, transform: transform))
      if let index = pictures.lastIndex(where: { $0.time <= now }), index > 0 {
        pictures.removeFirst(index)
      }
      frames += 1
      if frames == 1 {
        updateRate()
        if paused { scheduleTeardown() }
      }
      return true
    }
  }
}

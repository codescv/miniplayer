// Custom video playback for codecs stock AVPlayer cannot play from MP4 on
// iOS (VP9 / VP8 / AV1):
//
//   PracticeAudioEngine (master clock: speed, pitch, gapless A-B, background,
//   Lock Screen) ──position──▶ CustomVideoRenderer (MP4VideoDemuxer →
//   HybridVideoDecoder on a serial queue → AVSampleBufferDisplayLayer)
//
// Silent videos use `MonotonicPlaybackClock` as the master instead. In the
// background the decode loop stops completely (0% video CPU/GPU) while audio
// keeps playing; returning to the foreground flushes the layers, rebuilds the
// VideoToolbox session and seeks the video back onto the audio clock.

import AVFoundation
import CoreMedia
import CoreVideo
import QuartzCore
import SwiftUI
import UIKit

// MARK: - App lifecycle

enum AppLifecycle {
  /// The shared application, or nil in logic tests without one (KVC instead of
  /// `UIApplication.shared`, which traps there).
  static var sharedApplication: UIApplication? {
    (UIApplication.self as AnyObject).value(forKey: "sharedApplication") as? UIApplication
  }

  /// True when the app is currently in the background. Ports created while the screen is off
  /// (auto-advance, Lock Screen next) must start detached / suspended. Uses KVC so logic tests
  /// without a `UIApplication` get false.
  static var isInBackground: Bool {
    guard Thread.isMainThread, let app = sharedApplication else { return false }
    return app.applicationState == .background
  }

  /// Initial background state for an object observing `center`: injected value, else the real app
  /// state for the default center.
  static func initialBackgroundState(_ injected: Bool?, center: NotificationCenter) -> Bool {
    if let injected { return injected }
    return center === NotificationCenter.default ? isInBackground : false
  }
}

// MARK: - Silent-video clock

/// Wall-clock `PracticePlaybackPort` for videos without an audio track.
@MainActor
public final class MonotonicPlaybackClock: PracticePlaybackPort {
  public let durationMs: Int64
  public private(set) var isPlaying = false
  public weak var engine: PracticeLoopEngine?
  /// Called on main after every B→A wrap (after `engine.loopDidWrap()`).
  public var onLoopWrapped: (() -> Void)?
  public var onEnded: (() -> Void)?
  private var anchorMs: Double = 0
  private var anchorTime: TimeInterval = 0
  private var rate: Double = 1
  private var loop: ClosedRange<Int64>?
  private var timer: Timer?
  private let now: () -> TimeInterval

  public init(
    durationMs: Int64, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  ) {
    self.durationMs = max(0, durationMs)
    self.now = now
  }

  deinit { timer?.invalidate() }

  private var rawPositionMs: Double {
    isPlaying ? anchorMs + (now() - anchorTime) * 1000 * rate : anchorMs
  }

  public var currentPositionMs: Int64 {
    Int64(min(max(0, rawPositionMs), Double(durationMs)).rounded())
  }

  private func reanchor(at ms: Double) {
    anchorMs = min(max(0, ms), Double(durationMs))
    anchorTime = now()
  }

  public func seek(toMs ms: Int64) { reanchor(at: Double(ms)) }

  public func applyPlaybackParameters(speed: Double, pitchSemitones: Double) {
    reanchor(at: rawPositionMs)
    rate = PracticeMath.clampSpeed(speed)
  }

  public func configureLoop(_ region: ClosedRange<Int64>?) { loop = region }

  public func play() {
    guard !isPlaying else { return }
    if anchorMs >= Double(durationMs), loop == nil { anchorMs = 0 }
    anchorTime = now()
    isPlaying = true
    let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.checkBoundaries() }
    }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  public func pause() {
    guard isPlaying else { return }
    anchorMs = min(max(0, rawPositionMs), Double(durationMs))
    isPlaying = false
    timer?.invalidate()
    timer = nil
  }

  /// Loop wrap at B / end of media (driven by the timer; public for tests).
  public func checkBoundaries() {
    guard isPlaying else { return }
    let pos = rawPositionMs
    if let loop, loop.upperBound > loop.lowerBound, pos >= Double(loop.upperBound) {
      reanchor(at: Double(loop.lowerBound))
      engine?.loopDidWrap()
      onLoopWrapped?()
    } else if pos >= Double(durationMs) {
      pause()
      anchorMs = Double(durationMs)
      onEnded?()
    }
  }
}

// MARK: - Renderer

/// Decodes on a serial background queue and presents on the main thread, paced to a master clock.
/// Enqueues every frame to all attached `AVSampleBufferDisplayLayer`s (Now Playing + full screen).
public final class CustomVideoRenderer {
  private struct DecodedFrame {
    let pixelBuffer: CVPixelBuffer
    let ptsMs: Double
  }

  public let demuxer: MP4VideoDemuxer
  public var track: MP4VideoTrackInfo { demuxer.track }
  /// `tkhd` rotation in radians (UIKit, clockwise positive).
  public let rotationRadians: CGFloat
  /// Display aspect ratio after rotation.
  public var displayAspect: CGFloat {
    let w = CGFloat(max(1, track.displayWidth))
    let h = CGFloat(max(1, track.displayHeight))
    return w / h
  }

  // Main-thread state.
  public private(set) var isSuspended = false
  public private(set) var displayedFrameCount = 0
  public private(set) var droppedFrameCount = 0
  private var lastDropLogAt: CFAbsoluteTime = 0
  public private(set) var lastDisplayedPTSMs: Double = -1
  public private(set) var lastDisplayedPixelBuffer: CVPixelBuffer?
  private weak var clock: PracticePlaybackPort?
  private let layers = NSHashTable<AVSampleBufferDisplayLayer>.weakObjects()
  private var lastClockMs: Int64 = 0
  private var displayLink: CADisplayLink?
  private var observers: [NSObjectProtocol] = []
  private let center: NotificationCenter
  private var formatDescription: CMVideoFormatDescription?
  private var invalidated = false

  // Shared state (guarded by `lock`).
  private let lock = NSLock()
  private var generation = 0
  private var targetMs: Double = 0
  private var buffer: [DecodedFrame] = []
  private var fillScheduled = false
  private var suspendedShared = false
  private var reachedEnd = false
  private var backendName = ""

  // Decode-queue state.
  private let queue = DispatchQueue(
    label: "com.google.miniplayer.video-decode", qos: .userInitiated)
  private let decoder: HybridVideoDecoder
  private var nextIndex = 0
  private var forceKeyframeSeek = true
  private var resyncs = 0

  /// Frames decoded ahead of the clock.
  static let maxBufferedFrames = 4
  /// Clock jumps beyond this (or any backwards step) re-seek the video.
  static let jumpThresholdMs: Int64 = 1000

  public init(
    demuxer: MP4VideoDemuxer, clock: PracticePlaybackPort,
    notificationCenter: NotificationCenter = .default, allowHardwareDecode: Bool = true,
    startsInBackground: Bool? = nil
  ) throws {
    self.demuxer = demuxer
    self.clock = clock
    center = notificationCenter
    let background = AppLifecycle.initialBackgroundState(
      startsInBackground, center: notificationCenter)
    isSuspended = background
    suspendedShared = background
    decoder = try HybridVideoDecoder(track: demuxer.track, allowHardware: allowHardwareDecode)
    backendName = decoder.backend.rawValue
    rotationRadians = CGFloat(Double(demuxer.track.rotationDegrees) * .pi / 180)
  }

  deinit {
    displayLink?.invalidate()
    for o in observers { center.removeObserver(o) }
  }

  /// `videoToolbox` or `software` (may change after a hardware failure).
  public var decoderBackend: String {
    lock.lock()
    defer { lock.unlock() }
    return backendName
  }

  /// Installs background / foreground observers and the display link, and shows the frame at the
  /// clock position.
  @MainActor
  public func start() {
    observers.append(
      center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.enterBackground() } })
    observers.append(
      center.addObserver(
        forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.enterForeground() } })
    let link = CADisplayLink(
      target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.tick))
    // 60 Hz even for 24/30 fps sources: at 2x practice speed they need it.
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 60)
    link.add(to: .main, forMode: .common)
    displayLink = link
    if isSuspended {
      // Created with the screen off: decode nothing until foreground.
      link.isPaused = true
      lastClockMs = clock?.currentPositionMs ?? 0
      return
    }
    seek(toMs: clock?.currentPositionMs ?? 0)
  }

  /// Stops everything; the renderer cannot be restarted.
  @MainActor
  public func invalidate() {
    invalidated = true
    displayLink?.invalidate()
    displayLink = nil
    for o in observers { center.removeObserver(o) }
    observers.removeAll()
    lock.lock()
    generation += 1
    buffer.removeAll()
    suspendedShared = true
    fillScheduled = false
    lock.unlock()
    for layer in layers.allObjects {
      layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }
    layers.removeAllObjects()
  }

  // MARK: Layers

  public func attach(_ layer: AVSampleBufferDisplayLayer) {
    guard !layers.contains(layer) else { return }
    layers.add(layer)
    if let pb = lastDisplayedPixelBuffer, let sb = makeSampleBuffer(pb, ptsMs: lastDisplayedPTSMs) {
      enqueue(sb, to: layer)
    }
  }

  public func detach(_ layer: AVSampleBufferDisplayLayer) {
    layers.remove(layer)
  }

  public var attachedLayerCount: Int { layers.allObjects.count }

  // MARK: Seeking

  /// Seeks the video to `ms` (stss keyframe + decode-to-target) and shows the target frame as soon
  /// as it is decoded, even while paused.
  public func seek(toMs ms: Int64) {
    guard !invalidated else { return }
    lastClockMs = ms
    lock.lock()
    generation += 1
    let gen = generation
    buffer.removeAll()
    targetMs = Double(ms)
    reachedEnd = false
    let suspended = suspendedShared
    // performSeek owns decoding (and pre-roll) for this generation.
    fillScheduled = !suspended
    lock.unlock()
    guard !suspended else { return }
    queue.async { [weak self] in self?.performSeek(to: Double(ms), generation: gen) }
  }

  // MARK: Pacing (main thread)

  /// Display-link callback: follows the clock, re-seeks on discontinuities (loop wraps, external
  /// seeks), drops late frames and presents the frame due now. Public so tests can drive it without
  /// a display.
  @MainActor
  public func tick() {
    guard !isSuspended, !invalidated, let clock else { return }
    let pos = clock.currentPositionMs
    let delta = pos - lastClockMs
    if delta < -40 || delta > Self.jumpThresholdMs {
      seek(toMs: pos)
      return
    }
    lastClockMs = pos
    let now = Double(pos)
    let half = demuxer.averageFrameDurationMs / 2
    var due: DecodedFrame?
    var dropped = 0
    lock.lock()
    targetMs = now
    while let first = buffer.first, first.ptsMs <= now + half {
      if due != nil { dropped += 1 }
      due = buffer.removeFirst()
    }
    let gen = generation
    let needsFill =
      buffer.count < Self.maxBufferedFrames && !fillScheduled && !reachedEnd
      && !suspendedShared
    if needsFill { fillScheduled = true }
    lock.unlock()
    droppedFrameCount += dropped
    if dropped > 0 {
      let nowWall = CFAbsoluteTimeGetCurrent()
      if nowWall - lastDropLogAt >= 2.0 {
        lastDropLogAt = nowWall
        VibeDiagnosticLog.shared.log(
          "VIDEO_CUSTOM",
          "dropped=+\(dropped) totalDrop=\(droppedFrameCount) displayed=\(displayedFrameCount) backend=\(decoderBackend) clockMs=\(pos)"
        )
      }
    }
    if let due { display(due) }
    if needsFill { queue.async { [weak self] in self?.fill(generation: gen) } }
  }

  private func display(_ frame: DecodedFrame) {
    guard let sb = makeSampleBuffer(frame.pixelBuffer, ptsMs: frame.ptsMs) else { return }
    for layer in layers.allObjects { enqueue(sb, to: layer) }
    lastDisplayedPixelBuffer = frame.pixelBuffer
    lastDisplayedPTSMs = frame.ptsMs
    displayedFrameCount += 1
  }

  private func enqueue(_ sb: CMSampleBuffer, to layer: AVSampleBufferDisplayLayer) {
    let r = layer.sampleBufferRenderer
    if r.status == .failed || r.requiresFlushToResumeDecoding { r.flush() }
    r.enqueue(sb)
  }

  private func makeSampleBuffer(_ pb: CVPixelBuffer, ptsMs: Double) -> CMSampleBuffer? {
    if formatDescription == nil
      || !CMVideoFormatDescriptionMatchesImageBuffer(formatDescription!, imageBuffer: pb)
    {
      var fd: CMVideoFormatDescription?
      CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &fd)
      formatDescription = fd
    }
    guard let fd = formatDescription else { return nil }
    var timing = CMSampleTimingInfo(
      duration: .invalid,
      presentationTimeStamp: CMTime(value: Int64(max(0, ptsMs) * 1000), timescale: 1_000_000),
      decodeTimeStamp: .invalid)
    var sb: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(
      allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescription: fd,
      sampleTiming: &timing, sampleBufferOut: &sb)
    guard let sb else { return nil }
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
      CFArrayGetCount(attachments) > 0
    {
      let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
      CFDictionarySetValue(
        dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
        Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
    return sb
  }

  // MARK: Background / foreground

  /// Stops decoding entirely; audio (the master clock) is untouched.
  @MainActor
  public func enterBackground() {
    guard !isSuspended, !invalidated else { return }
    isSuspended = true
    displayLink?.isPaused = true
    lock.lock()
    suspendedShared = true
    generation += 1
    buffer.removeAll()
    fillScheduled = false
    lock.unlock()
  }

  /// Flushes the layers, rebuilds the hardware session and seeks the video onto the current clock
  /// position.
  @MainActor
  public func enterForeground() {
    guard isSuspended, !invalidated else { return }
    isSuspended = false
    lock.lock()
    suspendedShared = false
    lock.unlock()
    for layer in layers.allObjects { layer.sampleBufferRenderer.flush() }
    queue.async { [weak self] in
      guard let self else { return }
      self.decoder.prepareForForeground()
      self.forceKeyframeSeek = true
      self.publishBackend()
    }
    seek(toMs: clock?.currentPositionMs ?? lastClockMs)
    displayLink?.isPaused = false
  }

  // MARK: Decode queue

  private func isCurrent(_ gen: Int) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return gen == generation && !suspendedShared
  }

  /// Releases the fill token when `gen` is still current (early exits).
  private func releaseFillToken(_ gen: Int) {
    lock.lock()
    if gen == generation { fillScheduled = false }
    lock.unlock()
  }

  private func publishBackend() {
    let name = decoder.backend.rawValue
    lock.lock()
    backendName = name
    lock.unlock()
  }

  private func performSeek(to ms: Double, generation gen: Int) {
    guard isCurrent(gen) else {
      releaseFillToken(gen)
      return
    }
    let target = demuxer.sampleIndex(forPresentationTimeMs: ms)
    let key = demuxer.keyframeIndex(atOrBefore: target)
    var start: Int
    if !forceKeyframeSeek, nextIndex <= target, key < nextIndex {
      start = nextIndex  // Same GOP, forward: keep decoding.
    } else {
      decoder.flush()
      start = key
    }
    forceKeyframeSeek = false
    var frame: CVPixelBuffer?
    var i = start
    var attempts = 0
    while i <= target {
      guard isCurrent(gen) else {
        nextIndex = i
        forceKeyframeSeek = true  // Interrupted mid-GOP; next seek restarts cleanly.
        releaseFillToken(gen)
        return
      }
      do {
        let pb = try decoder.decode(demuxer.readSample(at: i), outputFrame: i == target)
        if i == target { frame = pb }
        i += 1
      } catch VideoDecodeError.needsKeyframeResync {
        publishBackend()
        attempts += 1
        if attempts > 2 { break }
        decoder.flush()
        i = key
      } catch {
        i += 1  // Corrupt sample: skip it.
      }
    }
    nextIndex = i
    if let frame {
      let f = DecodedFrame(pixelBuffer: frame, ptsMs: demuxer.presentationTimeMs(ofSample: target))
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.isCurrent(gen) else { return }
          self.display(f)
        }
      }
    }
    fill(generation: gen)  // Pre-roll; releases the fill token on exit.
  }

  /// Keeps up to `maxBufferedFrames` decoded ahead of the clock; decodes late frames without output
  /// (frame drop) and jumps to a later keyframe when far behind.
  private func fill(generation gen: Int) {
    let count = demuxer.sampleCount
    while true {
      lock.lock()
      let stale = gen != generation || suspendedShared
      let full = buffer.count >= Self.maxBufferedFrames
      let target = targetMs
      if stale || full || nextIndex >= count {
        if gen == generation {
          fillScheduled = false
          if nextIndex >= count { reachedEnd = true }
        }
        lock.unlock()
        return
      }
      lock.unlock()

      // Far behind (slow software decode): skip to the last keyframe before the clock.
      if demuxer.presentationTimeMs(ofSample: nextIndex) < target - 1500 {
        let targetIndex = demuxer.sampleIndex(forPresentationTimeMs: target)
        let k = demuxer.keyframeIndex(atOrBefore: targetIndex)
        if k > nextIndex {
          decoder.flush()
          nextIndex = k
        }
      }
      let i = nextIndex
      let late = i + 1 < count && demuxer.presentationTimeMs(ofSample: i + 1) <= target
      do {
        let pb = try decoder.decode(demuxer.readSample(at: i), outputFrame: !late)
        nextIndex = i + 1
        resyncs = 0
        if let pb {
          let f = DecodedFrame(pixelBuffer: pb, ptsMs: demuxer.presentationTimeMs(ofSample: i))
          lock.lock()
          if gen == generation { buffer.append(f) }
          lock.unlock()
        }
      } catch VideoDecodeError.needsKeyframeResync {
        publishBackend()
        resyncs += 1
        decoder.flush()
        nextIndex = resyncs > 3 ? i + 1 : demuxer.keyframeIndex(atOrBefore: i)
      } catch {
        nextIndex = i + 1
      }
    }
  }
}

/// Weak `CADisplayLink` target (the link retains its target).
private final class DisplayLinkTarget: NSObject {
  weak var renderer: CustomVideoRenderer?
  init(_ r: CustomVideoRenderer) { renderer = r }
  @objc func tick() { MainActor.assumeIsolated { renderer?.tick() } }
}

// MARK: - Port

/// `PracticePlaybackPort` for VP9 / VP8 / AV1 videos: the audio track plays through
/// `PracticeAudioEngine` (or a wall clock when silent) and drives the custom video renderer.
@MainActor
public final class CustomVideoPlaybackPort: PracticePlaybackPort {
  public let renderer: CustomVideoRenderer
  public let probe: MP4ProbeResult
  /// True when audio plays through `PracticeAudioEngine`.
  public let usesAudioEngine: Bool
  private let master: PracticePlaybackPort
  private let silentClock: MonotonicPlaybackClock?

  public weak var engine: PracticeLoopEngine? {
    didSet { silentClock?.engine = engine }
  }

  /// Silent videos only (audio wraps / ends are reported by the engine's own callbacks).
  public var onLoopWrapped: (() -> Void)? {
    didSet { silentClock?.onLoopWrapped = onLoopWrapped }
  }

  public var onEnded: (() -> Void)? {
    didSet { silentClock?.onEnded = onEnded }
  }

  public init(
    url: URL, audio: PracticeAudioEngine, notificationCenter: NotificationCenter = .default,
    allowHardwareDecode: Bool = true, startsInBackground: Bool? = nil
  ) throws {
    let demuxer = try MP4VideoDemuxer(url: url)
    guard HybridVideoDecoder.canDecode(track: demuxer.track) else {
      throw VideoDecodeError.unsupportedCodec(demuxer.track.fourCC)
    }
    probe = demuxer.probe
    if probe.audio != nil, (try? audio.load(url: url)) != nil {
      master = audio
      silentClock = nil
      usesAudioEngine = true
    } else {
      audio.unload()
      let clock = MonotonicPlaybackClock(durationMs: demuxer.probe.durationMs)
      master = clock
      silentClock = clock
      usesAudioEngine = false
    }
    renderer = try CustomVideoRenderer(
      demuxer: demuxer, clock: master, notificationCenter: notificationCenter,
      allowHardwareDecode: allowHardwareDecode, startsInBackground: startsInBackground)
    renderer.start()
  }

  deinit {
    let r = renderer
    Task { @MainActor in r.invalidate() }
  }

  public var currentPositionMs: Int64 { master.currentPositionMs }

  public var durationMs: Int64 {
    let d = master.durationMs
    return d > 0 ? d : probe.durationMs
  }

  public var isPlaying: Bool { master.isPlaying }

  public func seek(toMs ms: Int64) {
    master.seek(toMs: ms)
    renderer.seek(toMs: min(max(0, ms), max(0, durationMs)))
  }

  public func applyPlaybackParameters(speed: Double, pitchSemitones: Double) {
    master.applyPlaybackParameters(speed: speed, pitchSemitones: pitchSemitones)
  }

  public func configureLoop(_ region: ClosedRange<Int64>?) {
    master.configureLoop(region)
  }

  public func play() {
    if usesAudioEngine { PracticeAudioEngine.activateSession() }
    master.play()
  }

  public func pause() {
    master.pause()
  }

  /// Stops video rendering (the controller unloads the audio engine).
  @MainActor
  public func invalidate() {
    renderer.invalidate()
    silentClock?.pause()
  }
}

// MARK: - Display surface

/// Hosts one `AVSampleBufferDisplayLayer` fed by a `CustomVideoRenderer`, rotated by the track's
/// `tkhd` matrix.
struct SampleBufferLayerView: UIViewRepresentable {
  let renderer: CustomVideoRenderer

  final class HostView: UIView {
    let displayLayer = AVSampleBufferDisplayLayer()
    private(set) weak var renderer: CustomVideoRenderer?

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .black
      displayLayer.videoGravity = .resizeAspect
      layer.addSublayer(displayLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func bind(_ r: CustomVideoRenderer) {
      guard renderer !== r else { return }
      renderer?.detach(displayLayer)
      renderer = r
      r.attach(displayLayer)
      setNeedsLayout()
    }

    func unbind() {
      renderer?.detach(displayLayer)
      renderer = nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let rotation = renderer?.rotationRadians ?? 0
      let quarterTurns = Int((abs(rotation) / (.pi / 2)).rounded())
      let swapped = quarterTurns % 2 == 1
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      displayLayer.setAffineTransform(.identity)
      displayLayer.bounds = CGRect(
        origin: .zero,
        size: swapped ? CGSize(width: bounds.height, height: bounds.width) : bounds.size)
      displayLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
      displayLayer.setAffineTransform(CGAffineTransform(rotationAngle: rotation))
      CATransaction.commit()
    }
  }

  func makeUIView(context: Context) -> HostView {
    let v = HostView()
    v.bind(renderer)
    return v
  }

  func updateUIView(_ v: HostView, context: Context) {
    v.bind(renderer)
  }

  static func dismantleUIView(_ v: HostView, coordinator: ()) {
    v.unbind()
  }
}

// Playback orchestration: queue, AVAudioEngine practice pipeline for audio
// (and as the audio master of videos: pitch shift + 5-stem mixing), AVPlayer /
// custom decoders for video pictures, practice engine binding & preset
// persistence, Lock Screen Now Playing info and remote commands.

import AVFoundation
import Combine
import MediaPlayer
import QuartzCore
import SwiftUI
import UIKit

/// One queued item. `playlistID`/`itemID` are set when playing from a playlist
/// so practice presets persist per playlist item.
struct QueueEntry: Identifiable, Equatable {
  let id = UUID()
  var track: Track
  var playlistID: UUID?
  var itemID: UUID?
  var preset: PracticePreset?
}

// MARK: - Video ⇄ audio-clock sync policy

/// What a muted `AVPlayer` video slaved to the `PracticeAudioEngine` clock should do on a sync
/// tick.
public enum VideoSyncAction: Equatable, Sendable {
  /// |drift| inside the deadband: play at the nominal practice rate.
  case nominal(rate: Float)
  /// Soft drift: nudge the muted player's rate (proportional, clamped) to converge with no seek.
  case nudge(rate: Float)
  /// Hard drift or a backwards discontinuity (loop wrap, external seek): seek the video to `toMs`
  /// (seek-latency lead already applied).
  case resync(toMs: Int64)
}

/// Pure, unit-testable A/V drift policy (drift = audio − video; positive = video behind).
///
/// - `|drift| < deadbandMs` (35 ms, below lip-sync perception): nominal rate.
/// - `deadbandMs ≤ |drift| < hardThresholdMs` (220 ms): rate × (1 + a), `a` closing the drift in
///   `convergenceSeconds` of wall time, clamped to ±`maxRateAdjustment` (8%): stutter-free.
/// - `|drift| ≥ hardThresholdMs`, or the audio clock jumped backwards by more than
///   `backwardsJumpMs` since the previous tick (B→A wrap): seek, leading by the measured seek
///   latency so the video lands where the audio will be.
public struct VideoSyncPolicy: Equatable, Sendable {
  public var deadbandMs: Double
  public var hardThresholdMs: Double
  public var maxRateAdjustment: Double
  public var convergenceSeconds: Double
  public var backwardsJumpMs: Double
  public var maxSeekLeadMs: Double

  public init(
    deadbandMs: Double = 35, hardThresholdMs: Double = 220, maxRateAdjustment: Double = 0.08,
    convergenceSeconds: Double = 1.0, backwardsJumpMs: Double = 40, maxSeekLeadMs: Double = 300
  ) {
    self.deadbandMs = deadbandMs
    self.hardThresholdMs = hardThresholdMs
    self.maxRateAdjustment = maxRateAdjustment
    self.convergenceSeconds = convergenceSeconds
    self.backwardsJumpMs = backwardsJumpMs
    self.maxSeekLeadMs = maxSeekLeadMs
  }

  public static let standard = VideoSyncPolicy()

  /// Media-time lead for a seek issued while playing: the video keeps advancing at `nominalRate`
  /// for `seekLatencyMs` of wall time before the seek lands, so aim ahead by that much.
  public func seekLeadMs(seekLatencyMs: Double, nominalRate: Float) -> Int64 {
    let latency = min(max(0, seekLatencyMs), maxSeekLeadMs)
    return Int64((latency * Double(max(0, nominalRate))).rounded())
  }

  public func action(
    audioMs: Int64, videoMs: Int64, nominalRate: Float, previousAudioMs: Int64? = nil,
    seekLatencyMs: Double = 0
  ) -> VideoSyncAction {
    let resync = VideoSyncAction.resync(
      toMs: max(0, audioMs + seekLeadMs(seekLatencyMs: seekLatencyMs, nominalRate: nominalRate)))
    if let previousAudioMs, Double(audioMs) < Double(previousAudioMs) - backwardsJumpMs {
      return resync
    }
    let drift = Double(audioMs - videoMs)
    if abs(drift) >= hardThresholdMs { return resync }
    if abs(drift) < deadbandMs { return .nominal(rate: nominalRate) }
    let r = max(0.05, Double(nominalRate))
    let a = drift / (r * max(0.05, convergenceSeconds) * 1000)
    let clamped = min(max(a, -maxRateAdjustment), maxRateAdjustment)
    return .nudge(rate: Float(r * (1 + clamped)))
  }
}

/// Stateful, pure driver of one audio-master sync loop around `VideoSyncPolicy`: tracks the
/// previous audio position (backwards-jump detection), in-flight seeks (never overlap them; a seek
/// pending longer than `seekTimeout` stops blocking), a post-seek cooldown (nudge instead of
/// thrashing seeks), the measured seek latency (EMA, used as the resync lead) and a video track
/// that ends before the audio (hold its last frame).
public struct VideoSyncLoopState: Equatable, Sendable {
  public var policy: VideoSyncPolicy
  public private(set) var lastAudioMs: Int64?
  public private(set) var seekInFlightSince: CFTimeInterval?
  public private(set) var lastSeekFinishedAt: CFTimeInterval?
  /// Exponential moving average of completed seek latencies (ms).
  public private(set) var seekLatencyMs: Double

  public static let seekTimeout: CFTimeInterval = 1.0
  public static let resyncCooldown: CFTimeInterval = 0.25

  public init(policy: VideoSyncPolicy = .standard, initialSeekLatencyMs: Double = 80) {
    self.policy = policy
    seekLatencyMs = initialSeekLatencyMs
  }

  public var isSeekInFlight: Bool { seekInFlightSince != nil }

  /// Forget the previous audio position (after explicit seeks, loop changes, pauses).
  public mutating func resetClock() { lastAudioMs = nil }

  /// Lead for a seek issued while playing.
  public func seekLeadMs(nominalRate: Float) -> Int64 {
    policy.seekLeadMs(seekLatencyMs: seekLatencyMs, nominalRate: nominalRate)
  }

  public mutating func seekStarted(at now: CFTimeInterval) { seekInFlightSince = now }

  /// The latest seek finished (`completed` false when superseded / cancelled).
  public mutating func seekFinished(at now: CFTimeInterval, completed: Bool) {
    if completed, let since = seekInFlightSince {
      let latency = min(1000, max(0, (now - since) * 1000))
      seekLatencyMs = 0.7 * seekLatencyMs + 0.3 * latency
    }
    seekInFlightSince = nil
    lastSeekFinishedAt = now
  }

  /// One tick. nil = nothing to do (a seek is in flight, or the video track already ended before
  /// the audio and holds its last frame).
  public mutating func step(
    audioMs: Int64, videoMs: Int64, videoDurationMs: Int64, nominalRate: Float,
    now: CFTimeInterval
  ) -> VideoSyncAction? {
    if let since = seekInFlightSince {
      if now - since < Self.seekTimeout { return nil }
      seekInFlightSince = nil
    }
    if videoDurationMs > 0, audioMs >= videoDurationMs, videoMs >= videoDurationMs - 50 {
      lastAudioMs = audioMs
      return nil
    }
    let jumpedBack =
      lastAudioMs.map { Double(audioMs) < Double($0) - policy.backwardsJumpMs } ?? false
    let action = policy.action(
      audioMs: audioMs, videoMs: videoMs, nominalRate: nominalRate, previousAudioMs: lastAudioMs,
      seekLatencyMs: seekLatencyMs)
    lastAudioMs = audioMs
    if case .resync = action, !jumpedBack, let done = lastSeekFinishedAt,
      now - done < Self.resyncCooldown
    {
      // Just landed a seek: converge with the maximum nudge instead of thrashing seeks.
      let sign = audioMs > videoMs ? 1.0 : -1.0
      return .nudge(rate: Float(Double(nominalRate) * (1 + sign * policy.maxRateAdjustment)))
    }
    return action
  }
}

// MARK: - AVPlayer port

/// `PracticePlaybackPort` over `AVPlayer` for H.264 / HEVC / ProRes videos.
///
/// **Audio-master mode** (`usesAudioEngine`, when a `PracticeAudioEngine` is passed and opens the
/// file's audio track): the engine plays the audio — pitch shift (±6 st / ±50 ct), live 5-stem
/// mixing, gapless A-B loops, count-in `stopAtLoopEnd`, screen-off playback — while a *muted*
/// `AVPlayer` is only the hardware video decoder / renderer, slaved to `audio.currentPositionMs` by
/// a `CADisplayLink` running `VideoSyncPolicy`. In the background the muted player pauses (0% video
/// GPU/CPU) and re-seeks + resumes on foreground. Interruptions / route changes are handled by the
/// engine only (its `PracticeAudioEvent`s drive the video).
///
/// **Stock mode** (no engine, silent video or an audio track Core Audio cannot open): unmuted
/// `AVPlayer` with pitch-preserving speed via `audioTimePitchAlgorithm` and A-B loops via boundary
/// observers. Background audio (关掉屏幕后视频的声音可以继续播放): `.playback` session on play,
/// `audiovisualBackgroundPlaybackPolicy = .continuesIfPossible`, layers detached in the background
/// (`PlayerLayerAttachment`, Apple QA1668) and a resume if iOS still paused the player during the
/// transition. Audio interruptions and unplugged headphones pause like `PracticeAudioEngine`.
@MainActor
public final class VideoPlaybackPort: PracticePlaybackPort {
  public let player: AVPlayer
  /// The audio master in audio-master mode (nil in stock mode).
  public let audioEngine: PracticeAudioEngine?
  /// True when audio plays through `PracticeAudioEngine` (pitch shift, stems) and `player` is a
  /// muted video slave.
  public let usesAudioEngine: Bool
  public weak var engine: PracticeLoopEngine?
  /// Called on main after every B→A wrap (after `engine.loopDidWrap()`). Stock mode only: in
  /// audio-master mode wraps are reported by the engine's own `onLoopWrapped`.
  public var onLoopWrapped: (() -> Void)?
  /// 视频循环寻帧：false = 自动极速 (keyframe-tolerant), true = 强制精准帧.
  public var preciseSeek = true
  /// Drift policy of the audio-master sync loop.
  public var syncPolicy: VideoSyncPolicy {
    get { syncState.policy }
    set { syncState.policy = newValue }
  }
  private var boundaryObserver: Any?
  private var rate: Float = 1
  private var stockIsPlaying = false
  /// Stock mode only (audio-master playback end is the engine's `onPlaybackEnded`).
  public var onEnded: (() -> Void)?
  /// Play state changed outside `play()` / `pause()` (interruption, route change), on main. Stock
  /// mode only: in audio-master mode the engine's `onPlayStateChanged` reports these.
  public var onPlayStateChanged: ((Bool) -> Void)?
  /// `AVPlayerItem.status == .failed` (e.g. undecodable codec), on main, once.
  public var onFailed: ((Error?) -> Void)?
  public private(set) var isInBackground = false
  /// True between an interruption's `.began` and `.ended` (stock mode).
  public private(set) var isInterrupted = false
  private var resumeAfterInterruption = false
  private var failureReported = false
  private var invalidated = false
  private var endObserver: NSObjectProtocol?
  private var observers: [NSObjectProtocol] = []
  private var statusObservation: NSKeyValueObservation?
  private var rateObservation: NSKeyValueObservation?
  private var tracksObservation: NSKeyValueObservation?
  private var audioObserver: PracticeAudioObserverToken?
  private let center: NotificationCenter

  // Audio-master sync state (main thread).
  private var syncLink: CADisplayLink?
  /// Sync-loop state machine (pure; see `VideoSyncLoopState`).
  public private(set) var syncState = VideoSyncLoopState()
  private var seekGeneration = 0
  /// Measured seek latency (ms), used as the resync lead.
  public var seekLatencyMs: Double { syncState.seekLatencyMs }
  /// Number of hard resync seeks issued by the sync loop (diagnostics / tests).
  public private(set) var resyncCount = 0
  /// Video seeks the audio-master port asked for (issued once the item is ready; tests).
  public private(set) var videoSeekRequestCount = 0
  /// Last action applied by `syncTick()` (diagnostics / tests).
  public private(set) var lastSyncAction: VideoSyncAction?
  private var lastResyncLogAt: CFAbsoluteTime = 0

  /// Seek tolerance of resyncs while playing / imprecise scrubs (ms).
  static let playingSeekToleranceMs: Int64 = 80

  public init(
    url: URL, audio: PracticeAudioEngine? = nil, notificationCenter: NotificationCenter = .default,
    startsInBackground: Bool? = nil
  ) {
    center = notificationCenter
    isInBackground = AppLifecycle.initialBackgroundState(
      startsInBackground, center: notificationCenter)
    if let audio, (try? audio.load(url: url)) != nil {
      audioEngine = audio
      usesAudioEngine = true
    } else {
      // Silent video / unreadable audio track: never leave a previous file loaded.
      audio?.unload()
      audioEngine = nil
      usesAudioEngine = false
    }
    let item = AVPlayerItem(url: url)
    item.audioTimePitchAlgorithm = .timeDomain
    player = AVPlayer(playerItem: item)
    player.actionAtItemEnd = .pause
    // `PlaybackController.updateIdleTimer()` owns `isIdleTimerDisabled`.
    player.preventsDisplaySleepDuringVideoPlayback = false
    if usesAudioEngine {
      player.isMuted = true
      player.volume = 0
      // A slave must follow rate changes at once instead of buffering to minimize stalls.
      player.automaticallyWaitsToMinimizeStalling = false
      player.audiovisualBackgroundPlaybackPolicy = .pauses
      // AirPlay video would hand the (muted) picture to the receiver while the engine's audio
      // follows the route separately: keep the slave local (screen mirroring still works).
      player.allowsExternalPlayback = false
    } else {
      player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
    }
    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, !self.invalidated else { return }
        // Audio-master: the video track ended (maybe before the audio): hold the last frame.
        guard !self.usesAudioEngine else { return }
        self.stockIsPlaying = false
        self.onEnded?()
      }
    }
    statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
      let status = item.status
      let error = item.error
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self else { return }
          if status == .failed {
            self.handleItemFailed(error)
          } else if status == .readyToPlay {
            self.handleItemReady()
          }
        }
      }
    }
    if usesAudioEngine {
      // Muting still decodes audio: disable the item's audio tracks once they are known.
      tracksObservation = item.observe(\.tracks, options: [.initial, .new]) { item, _ in
        DispatchQueue.main.async {
          for t in item.tracks where t.assetTrack?.mediaType == .audio && t.isEnabled {
            t.isEnabled = false
          }
        }
      }
      audioObserver = audio?.addEventObserver { [weak self] event in
        self?.handleAudioEvent(event)
      }
    } else {
      rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
        guard player.rate == 0 else { return }
        // Give interruption / route-change notifications (which also stop the
        // player) time to land first so they are never overridden.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
          MainActor.assumeIsolated { self?.resumeIfSuspendedByBackground() }
        }
      }
    }
    installObservers()
  }

  deinit {
    syncLink?.invalidate()
    if let audioObserver, let audioEngine {
      Task { @MainActor in audioEngine.removeEventObserver(audioObserver) }
    }
    if let boundaryObserver { player.removeTimeObserver(boundaryObserver) }
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    for o in observers { center.removeObserver(o) }
    statusObservation?.invalidate()
    rateObservation?.invalidate()
    tracksObservation?.invalidate()
  }

  /// Stops the sync loop and removes every observer. The controller owns (and unloads) the audio
  /// engine. Idempotent.
  public func invalidate() {
    guard !invalidated else { return }
    invalidated = true
    player.pause()
    stockIsPlaying = false
    tearDown()
  }

  private func tearDown() {
    syncLink?.invalidate()
    syncLink = nil
    if let audioObserver { audioEngine?.removeEventObserver(audioObserver) }
    audioObserver = nil
    if let boundaryObserver { player.removeTimeObserver(boundaryObserver) }
    boundaryObserver = nil
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    endObserver = nil
    for o in observers { center.removeObserver(o) }
    observers.removeAll()
    statusObservation?.invalidate()
    rateObservation?.invalidate()
    tracksObservation?.invalidate()
  }

  public var isInvalidated: Bool { invalidated }

  public var isPlaying: Bool {
    if let audioEngine { return audioEngine.isPlaying }
    return stockIsPlaying
  }

  public var currentPositionMs: Int64 {
    if let audioEngine { return audioEngine.currentPositionMs }
    return videoPositionMs
  }

  /// Position of the (possibly muted) video player.
  public var videoPositionMs: Int64 {
    let t = player.currentTime()
    return t.isNumeric ? Int64(t.seconds * 1000) : 0
  }

  /// Duration of the video item (0 until known).
  public var videoDurationMs: Int64 {
    guard let d = player.currentItem?.duration, d.isNumeric else { return 0 }
    return Int64(d.seconds * 1000)
  }

  public var durationMs: Int64 {
    if let audioEngine, audioEngine.durationMs > 0 { return audioEngine.durationMs }
    return videoDurationMs
  }

  public func seek(toMs ms: Int64) {
    seek(toMs: ms, precise: true)
  }

  public func seek(toMs ms: Int64, precise: Bool) {
    guard !invalidated else { return }
    guard let audioEngine else {
      let tolerance = precise ? CMTime.zero : CMTime(value: 150, timescale: 1000)
      player.seek(
        to: CMTime(value: ms, timescale: 1000), toleranceBefore: tolerance,
        toleranceAfter: tolerance)
      return
    }
    audioEngine.seek(toMs: ms)
    syncState.resetClock()
    let target = min(max(0, ms), max(0, audioEngine.durationMs))
    // Background (Lock Screen scrub): leave the video asleep; foreground re-syncs.
    guard !isInBackground else { return }
    if audioEngine.isPlaying {
      seekVideo(toMs: target + syncState.seekLeadMs(nominalRate: rate), precise: false)
    } else {
      // Paused (waveform scrubbing): preview the exact frame.
      seekVideo(toMs: target, precise: precise)
    }
  }

  public func applyPlaybackParameters(speed: Double, pitchSemitones: Double) {
    guard !invalidated else { return }
    rate = Float(PracticeMath.clampSpeed(speed))
    if let audioEngine {
      audioEngine.applyPlaybackParameters(speed: speed, pitchSemitones: pitchSemitones)
      if audioEngine.isPlaying, !isInBackground, player.rate != 0 { player.rate = rate }
      return
    }
    if stockIsPlaying { player.rate = rate }
  }

  public func configureLoop(_ region: ClosedRange<Int64>?) {
    guard !invalidated else { return }
    if let audioEngine {
      // Gapless loop in the engine; the sync loop follows the B→A jump.
      audioEngine.configureLoop(region)
      syncState.resetClock()
      return
    }
    if let boundaryObserver { player.removeTimeObserver(boundaryObserver) }
    boundaryObserver = nil
    guard let region else { return }
    // Stock AVPlayer EOF wraps via `.AVPlayerItemDidPlayToEndTime` -> `handleEnded()`, so skip a
    // boundary observer right at EOF to prevent double-wrapping on track or final-section loops.
    let dur = durationMs
    if dur > 0, region.upperBound >= dur - 50 { return }
    let b = NSValue(time: CMTime(value: region.upperBound, timescale: 1000))
    let a = region.lowerBound
    boundaryObserver = player.addBoundaryTimeObserver(forTimes: [b], queue: .main) {
      [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.seek(toMs: a, precise: self.preciseSeek)
        self.engine?.loopDidWrap()
        self.onLoopWrapped?()
      }
    }
  }

  public func play() {
    // A stale port (failover / upgrade) never drives the shared engine again.
    guard !invalidated else { return }
    guard let audioEngine else {
      PracticeAudioEngine.activateSession()
      player.playImmediately(atRate: rate)
      stockIsPlaying = true
      return
    }
    audioEngine.play()
    startVideoFollowingAudio()
  }

  public func pause() {
    guard !invalidated else { return }
    guard let audioEngine else {
      player.pause()
      stockIsPlaying = false
      return
    }
    audioEngine.pause()
    stopVideoAtAudioPosition()
  }

  /// The playback rate `play()` uses (practice speed).
  public var playbackRate: Float { rate }

  // MARK: Audio-master sync

  /// True while the display-link sync loop runs (audio playing, app in the foreground).
  public var isSyncLoopRunning: Bool { syncLink != nil }

  private func handleAudioEvent(_ event: PracticeAudioEvent) {
    guard !invalidated, let audioEngine else { return }
    switch event {
    case .loopWrapped:
      syncState.resetClock()
      guard audioEngine.isPlaying, !isInBackground else { return }
      resyncCount += 1
      seekVideo(
        toMs: audioEngine.currentPositionMs + syncState.seekLeadMs(nominalRate: rate),
        precise: preciseSeek)
      // The video track may have ended (paused) just before B: restart it at A.
      if player.rate == 0, isItemPlayable { player.playImmediately(atRate: rate) }
      startSyncLoop()
    case .loopEndPaused:
      // Count-in: the engine parked at A.
      stopVideoAtAudioPosition()
    case .playbackEnded:
      stopSyncLoop()
      player.pause()
    case .playStateChanged(let playing):
      // Interruption / headphones unplugged / resume after a call.
      if playing {
        startVideoFollowingAudio()
      } else {
        stopVideoAtAudioPosition()
      }
    }
  }

  /// Starts the muted video on the audio clock. `forceSeek` (foreground return) always re-seeks;
  /// otherwise only a hard drift does. Issues at most one seek.
  private func startVideoFollowingAudio(forceSeek: Bool = false) {
    guard let audioEngine, audioEngine.isPlaying, !isInBackground, !invalidated else {
      stopSyncLoop()
      return
    }
    syncState.resetClock()
    let a = audioEngine.currentPositionMs
    if forceSeek || abs(a - videoPositionMs) >= Int64(syncPolicy.hardThresholdMs) {
      seekVideo(
        toMs: a + syncState.seekLeadMs(nominalRate: rate),
        precise: false)
    }
    if isItemPlayable { player.playImmediately(atRate: rate) }
    startSyncLoop()
  }

  private func stopVideoAtAudioPosition() {
    stopSyncLoop()
    player.pause()
    guard let audioEngine else { return }
    seekVideo(toMs: audioEngine.currentPositionMs, precise: true)
  }

  private var isItemPlayable: Bool { player.currentItem?.status == .readyToPlay }

  private func startSyncLoop() {
    guard syncLink == nil, !invalidated else { return }
    let link = CADisplayLink(
      target: VideoSyncLinkProxy(self), selector: #selector(VideoSyncLinkProxy.tick))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
    link.add(to: .main, forMode: .common)
    syncLink = link
  }

  private func stopSyncLoop() {
    syncLink?.invalidate()
    syncLink = nil
    syncState.resetClock()
  }

  /// One sync step: measures drift between the audio clock and the muted video and applies the
  /// policy. Driven by the display link; public so tests can drive it without a display.
  public func syncTick(now: CFTimeInterval = CACurrentMediaTime()) {
    guard let audioEngine, !invalidated, !isInBackground, audioEngine.isPlaying, isItemPlayable
    else { return }
    guard
      let action = syncState.step(
        audioMs: audioEngine.currentPositionMs, videoMs: videoPositionMs,
        videoDurationMs: videoDurationMs, nominalRate: rate, now: now)
    else { return }
    apply(action)
  }

  private func apply(_ action: VideoSyncAction) {
    lastSyncAction = action
    switch action {
    case .nominal(let r), .nudge(let r):
      if player.rate == 0 {
        player.playImmediately(atRate: r)
      } else if abs(player.rate - r) > 0.0005 {
        player.rate = r
      }
    case .resync(let ms):
      resyncCount += 1
      let now = CFAbsoluteTimeGetCurrent()
      if now - lastResyncLogAt >= 2.0 {
        lastResyncLogAt = now
        let aMs = audioEngine?.currentPositionMs ?? 0
        let vMs = videoPositionMs
        VibeDiagnosticLog.shared.log(
          "VIDEO_SYNC",
          "resync toMs=\(ms) audioMs=\(aMs) videoMs=\(vMs) driftMs=\(aMs - vMs) seekLatMs=\(Int(syncState.seekLatencyMs.rounded())) count=\(resyncCount)"
        )
      }
      seekVideo(toMs: ms, precise: preciseSeek)
      if player.rate == 0 { player.playImmediately(atRate: rate) } else { player.rate = rate }
    }
  }

  /// Seeks the muted video (audio-master mode). Overlapping seeks supersede each other: only the
  /// latest completion updates `syncState`. Before the item is ready nothing is issued
  /// (`handleItemReady` re-syncs).
  private func seekVideo(toMs ms: Int64, precise: Bool) {
    guard !invalidated else { return }
    videoSeekRequestCount += 1
    guard isItemPlayable else { return }
    var target = max(0, ms)
    let end = videoDurationMs
    if end > 0 { target = min(target, end) }
    let tolerance =
      precise ? CMTime.zero : CMTime(value: Self.playingSeekToleranceMs, timescale: 1000)
    seekGeneration += 1
    let gen = seekGeneration
    syncState.seekStarted(at: CACurrentMediaTime())
    player.seek(
      to: CMTime(value: target, timescale: 1000), toleranceBefore: tolerance,
      toleranceAfter: tolerance
    ) { [weak self] finished in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          // Superseded seeks complete (finished == false) without touching the state.
          guard let self, gen == self.seekGeneration else { return }
          self.syncState.seekFinished(at: CACurrentMediaTime(), completed: finished)
        }
      }
    }
  }

  private func handleItemReady() {
    guard !invalidated, let audioEngine else { return }
    // First frame / pending scrubs: align the video with the audio clock.
    if audioEngine.isPlaying, !isInBackground {
      startVideoFollowingAudio()
    } else {
      seekVideo(toMs: audioEngine.currentPositionMs, precise: true)
    }
  }

  // MARK: Background

  public func handleDidEnterBackground() {
    isInBackground = true
    if usesAudioEngine {
      // The engine keeps the audio playing; the muted video stops completely.
      stopSyncLoop()
      player.pause()
      return
    }
    guard stockIsPlaying else { return }
    // iOS may pause AVPlayer while the screen locks; re-check after the
    // transition settles (the rate KVO also triggers this).
    for delay in [0.3, 1.0] {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
        MainActor.assumeIsolated { self?.resumeIfSuspendedByBackground() }
      }
    }
  }

  public func handleWillEnterForeground() {
    isInBackground = false
    if let audioEngine {
      guard !invalidated else { return }
      if audioEngine.isPlaying {
        // Re-seek (once) onto the audio clock and resume.
        startVideoFollowingAudio(forceSeek: true)
      } else {
        seekVideo(toMs: audioEngine.currentPositionMs, precise: true)
      }
      return
    }
    if stockIsPlaying, !isInterrupted, player.rate == 0, player.currentItem?.status != .failed,
      !isAtEnd
    {
      player.playImmediately(atRate: rate)
    }
  }

  private var isAtEnd: Bool {
    guard let item = player.currentItem, item.duration.isNumeric else { return false }
    return player.currentTime() >= item.duration
  }

  /// Resumes playback iOS paused during the background transition (not an interruption, route
  /// change or user pause). Returns true when resumed. Stock mode only (audio-master pauses the
  /// muted video in the background on purpose).
  @discardableResult
  public func resumeIfSuspendedByBackground() -> Bool {
    guard !usesAudioEngine, !invalidated, isInBackground, stockIsPlaying, !isInterrupted,
      player.rate == 0, player.currentItem?.status != .failed, !isAtEnd
    else { return false }
    player.playImmediately(atRate: rate)
    return true
  }

  private func handleItemFailed(_ error: Error?) {
    guard !failureReported, !invalidated else { return }
    failureReported = true
    stockIsPlaying = false
    stopSyncLoop()
    onFailed?(error)
  }

  // MARK: Interruptions & route changes

  private func installObservers() {
    observers.append(
      center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.handleDidEnterBackground() } })
    observers.append(
      center.addObserver(
        forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.handleWillEnterForeground() } })
    // Audio-master: `PracticeAudioEngine` owns interruptions / route changes (no double handling).
    guard !usesAudioEngine else { return }
    observers.append(
      center.addObserver(
        forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
      ) { [weak self] note in
        MainActor.assumeIsolated {
          guard let self, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: raw)
          else { return }
          switch type {
          case .began:
            self.isInterrupted = true
            self.resumeAfterInterruption = self.stockIsPlaying
            if self.stockIsPlaying {
              self.pause()
              self.onPlayStateChanged?(false)
            }
          case .ended:
            self.isInterrupted = false
            let optRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            if self.resumeAfterInterruption
              && AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume)
            {
              self.play()
              self.onPlayStateChanged?(true)
            }
            self.resumeAfterInterruption = false
          @unknown default:
            break
          }
        }
      })
    observers.append(
      center.addObserver(
        forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
      ) { [weak self] note in
        MainActor.assumeIsolated {
          guard let self, let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
            AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
          else { return }
          // Headphones unplugged: pause like every well-behaved player.
          if self.stockIsPlaying {
            self.pause()
            self.onPlayStateChanged?(false)
          }
        }
      })
  }
}

/// Weak `CADisplayLink` target for `VideoPlaybackPort` (the link retains its target).
private final class VideoSyncLinkProxy: NSObject {
  weak var port: VideoPlaybackPort?
  init(_ port: VideoPlaybackPort) { self.port = port }
  @objc func tick() { MainActor.assumeIsolated { port?.syncTick() } }
}

/// Binds an `AVPlayerLayer` to a player except while the app is in the background (Apple QA1668): a
/// detached layer keeps iOS from pausing video playback when the screen locks; it re-attaches on
/// foreground. Assigning `player` while backgrounded (SwiftUI `updateUIView`) never re-attaches.
public final class PlayerLayerAttachment {
  public private(set) weak var layer: AVPlayerLayer?
  public var player: AVPlayer? {
    didSet { sync() }
  }
  public private(set) var isDetachedForBackground = false
  private var observers: [NSObjectProtocol] = []
  private let center: NotificationCenter

  public init(
    layer: AVPlayerLayer, notificationCenter: NotificationCenter = .default,
    startsInBackground: Bool? = nil
  ) {
    self.layer = layer
    center = notificationCenter
    isDetachedForBackground = AppLifecycle.initialBackgroundState(
      startsInBackground, center: notificationCenter)
    observers.append(
      center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { [weak self] _ in self?.enterBackground() })
    observers.append(
      center.addObserver(
        forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
      ) { [weak self] _ in self?.enterForeground() })
  }

  deinit {
    for o in observers { center.removeObserver(o) }
  }

  public func enterBackground() {
    isDetachedForBackground = true
    sync()
  }

  public func enterForeground() {
    isDetachedForBackground = false
    sync()
  }

  private func sync() {
    let wanted = isDetachedForBackground ? nil : player
    if layer?.player !== wanted { layer?.player = wanted }
  }
}

/// Isolated 10 Hz playhead clock so high-frequency `positionMs` ticks only invalidate the few views
/// that render a timeline / playhead (`WaveformLoopRuler`, `LoopScrubber`, `MiniPlayerProgressBar`,
/// `SyncedLyricsCanvas`, `FullscreenTimestampPill`) instead of the entire `NowPlayingView` /
/// `PracticeDeckView` tree during vertical scrolling.
@MainActor
public final class PlaybackClock: ObservableObject {
  @Published public internal(set) var positionMs: Int64 = 0
  @Published public internal(set) var durationMs: Int64 = 0

  public init() {}

  public func update(positionMs: Int64? = nil, durationMs: Int64? = nil) {
    if let p = positionMs, self.positionMs != p { self.positionMs = p }
    if let d = durationMs, self.durationMs != d { self.durationMs = d }
  }
}

@MainActor
final class PlaybackController: ObservableObject {
  let clock = PlaybackClock()
  @Published private(set) var queue: [QueueEntry] = []
  @Published private(set) var index: Int?
  @Published private(set) var isPlaying = false
  /// Forwarded to `clock.positionMs` (does NOT trigger `PlaybackController.objectWillChange`).
  var positionMs: Int64 {
    get { clock.positionMs }
    set { clock.update(positionMs: newValue) }
  }
  /// Forwarded to `clock.durationMs` (does NOT trigger `PlaybackController.objectWillChange`).
  var durationMs: Int64 {
    get { clock.durationMs }
    set { clock.update(durationMs: newValue) }
  }
  @Published private(set) var practiceState = PracticeState()
  @Published var practiceModeActive = false
  @Published private(set) var videoPlayer: AVPlayer?
  /// Renderer of the current VP9 / VP8 / AV1 video (custom decoder path).
  @Published private(set) var customVideoRenderer: CustomVideoRenderer?
  @Published var errorMessage: String?

  // AI 5-stem separation & mixer.
  @Published private(set) var stemStatus: StemJobStatus = .idle
  @Published private(set) var stemMix = StemMixConfig()
  @Published private(set) var stemsReady = false

  // Practice extras.
  @Published private(set) var isCountingIn = false
  @Published var videoMirror = false
  /// HTDemucs model presence, cached (validation does file IO).
  @Published private(set) var stemModelReady = false
  /// 视频循环寻帧：false = 自动极速, true = 强制精准帧.
  @Published var videoPreciseSeek = false {
    didSet { videoPort?.preciseSeek = videoPreciseSeek }
  }

  // Sleep timer.
  @Published private(set) var sleepTimerEnd: Date?
  @Published private(set) var sleepAfterCurrentTrack = false

  /// Incremented when the UI should expand Now Playing (practice folder /
  /// practice playlist auto-entering the Practice workbench).
  @Published private(set) var expandRequest = 0

  let store: LibraryStore
  let scanner: LibraryScanService
  let audio = PracticeAudioEngine()
  let practice = PracticeLoopEngine()
  let stemEngine = StemSeparationEngine()
  /// Provides the sorted `SongToneSection`s for a given `trackID` (wired by `GuitarRigController`).
  var sectionsProvider: ((_ trackID: String) -> [SongToneSection])?
  private let metronome = CountInMetronome()
  private var stemCache: StemSeparatedTrackCache?
  private var stemTask: Task<Void, Never>?
  /// Token of the current stem job; stale completions are ignored.
  private var stemJobID = UUID()
  private var stemTrackID: String?
  private var videoPort: VideoPlaybackPort?
  /// Background PCM decode that upgrades a stock `AVPlayer` video to audio-master mode.
  private var audioUpgradeTask: Task<Void, Never>?
  private var customVideoPort: CustomVideoPlaybackPort?
  private var ticker: Timer?
  private var lastTickerAt: CFAbsoluteTime = 0
  private var lastTickerHitchLogAt: CFAbsoluteTime = 0
  private var scopedRoot: URL?
  private var remoteCommandsInstalled = false
  private var artworkCache: (String, MPMediaItemArtwork)?
  private var lastLoggedPractice:
    (trackID: String, speedBucket: Int, semitone: Int, loopMode: PracticeLoopMode)?

  init(store: LibraryStore, scanner: LibraryScanService) {
    self.store = store
    self.scanner = scanner
    practice.onStateChange = { [weak self] s in
      MainActor.assumeIsolated { self?.practiceState = s }
    }
    practice.onPresetPersist = { [weak self] trackID, preset in
      MainActor.assumeIsolated { self?.persist(trackID: trackID, preset: preset) }
    }
    audio.onLoopWrapped = { [weak self] in
      MainActor.assumeIsolated {
        self?.practice.loopDidWrap()
        self?.countInAfterLoopWrap()
      }
    }
    audio.onPlaybackEnded = { [weak self] in
      MainActor.assumeIsolated { self?.handleEnded() }
    }
    audio.onPlayStateChanged = { [weak self] playing in
      MainActor.assumeIsolated {
        guard let self else { return }
        // Only when the engine is the playback clock (audio, audio-master AVPlayer video or a
        // custom video with audio); stock AVPlayer video reports via `vp.onPlayStateChanged`.
        guard self.audioDrivesPlaybackClock else { return }
        self.isPlaying = playing
        self.positionMs = self.audio.currentPositionMs
        self.updateNowPlaying()
        self.updateIdleTimer()
      }
    }
    audio.onLoopEndPaused = { [weak self] in
      MainActor.assumeIsolated { self?.handleLoopEndPaused() }
    }
    refreshStemModelReady()
  }

  // MARK: 屏幕常亮

  /// Persisted 屏幕常亮 (practice) toggle.
  var keepScreenOn: Bool {
    get { store.settings.keepScreenOnInPractice }
    set {
      store.updateSettings { $0.keepScreenOnInPractice = newValue }
      objectWillChange.send()
      updateIdleTimer()
    }
  }

  /// Practice Mode with a current item keeps the screen on (when enabled);
  /// casual mode only while a video is playing (Android `KeepScreenOnEffect`).
  func updateIdleTimer() {
    let on: Bool
    if let track = currentTrack {
      if practiceModeActive {
        on = keepScreenOn
      } else {
        on = track.kind == .video && isPlaying
      }
    } else {
      on = false
    }
    guard let app = AppLifecycle.sharedApplication else { return }
    if app.isIdleTimerDisabled != on {
      app.isIdleTimerDisabled = on
    }
  }

  var current: QueueEntry? {
    guard let index, queue.indices.contains(index) else { return nil }
    return queue[index]
  }

  var currentTrack: Track? { current?.track }

  private var port: PracticePlaybackPort? {
    customVideoPort ?? videoPort ?? (audio.currentURL != nil ? audio : nil)
  }

  /// True when `PracticeAudioEngine` is the playback clock of the current item.
  private var audioDrivesPlaybackClock: Bool {
    if let videoPort { return videoPort.usesAudioEngine }
    if let customVideoPort { return customVideoPort.usesAudioEngine }
    return true
  }

  /// True when the current item's audio plays through `PracticeAudioEngine`, so pitch shift (变调)
  /// and the live 5-stem mixer (分轨) apply: every audio track, and videos on either video port in
  /// audio-master mode. False for silent videos (or audio tracks Core Audio cannot open), which
  /// play on the stock `AVPlayer` / wall clock.
  var currentTrackSupportsAudioPractice: Bool {
    guard let track = currentTrack else { return false }
    switch track.kind {
    case .audio:
      return true
    case .video:
      if let videoPort { return videoPort.usesAudioEngine }
      if let customVideoPort { return customVideoPort.usesAudioEngine }
      // The picture failed but the engine kept the audio (audio-only practice).
      return audio.currentURL != nil
    }
  }

  private func tearDownVideoPorts() {
    audioUpgradeTask?.cancel()
    audioUpgradeTask = nil
    videoPort?.invalidate()
    videoPort = nil
    videoPlayer = nil
    customVideoPort?.invalidate()
    customVideoPort = nil
    customVideoRenderer = nil
  }

  // MARK: Queue control

  /// Plays `tracks` starting at `startIndex`. When `playlist` is a practice
  /// playlist, per-item presets are restored and the Practice Deck opens.
  ///
  /// Without a playlist, the folder rule of the started track decides the
  /// mode: 练习文件夹 → Practice Mode (Now Playing expands), otherwise casual
  /// (「不自动归类」 alone plays casually). `forcePractice` overrides both.
  func play(
    tracks: [Track], startIndex: Int, playlist: Playlist? = nil, forcePractice: Bool? = nil
  ) {
    guard tracks.indices.contains(startIndex) else { return }
    var entries: [QueueEntry] = []
    let practice: Bool
    if let playlist {
      for item in playlist.items {
        guard let t = tracks.first(where: { $0.id == item.trackID }) else { continue }
        entries.append(
          QueueEntry(track: t, playlistID: playlist.id, itemID: item.id, preset: item.preset))
      }
      practice =
        forcePractice
        ?? (playlist.isPractice
          || store.effectiveFolderRule(for: tracks[startIndex]).isPracticeFolder)
    } else {
      entries = tracks.map { QueueEntry(track: $0) }
      practice =
        forcePractice ?? store.effectiveFolderRule(for: tracks[startIndex]).isPracticeFolder
    }
    let startID = tracks[startIndex].id
    let start = entries.firstIndex { $0.track.id == startID } ?? 0
    queue = entries
    enterMode(practice: practice)
    load(index: start, autoplay: true)
  }

  private func enterMode(practice: Bool) {
    practiceModeActive = practice
    syncCountInArming()
    if practice { expandRequest += 1 }
  }

  /// Plays a specific playlist item (practice playlists restore item presets).
  func play(playlist: Playlist, itemID: UUID, tracks: [Track]) {
    var entries: [QueueEntry] = []
    for item in playlist.items {
      guard let t = tracks.first(where: { $0.id == item.trackID }) else { continue }
      entries.append(
        QueueEntry(track: t, playlistID: playlist.id, itemID: item.id, preset: item.preset))
    }
    guard let start = entries.firstIndex(where: { $0.itemID == itemID }) else { return }
    queue = entries
    enterMode(practice: playlist.isPractice)
    load(index: start, autoplay: true)
  }

  func togglePlayPause() {
    guard let port else { return }
    if isCountingIn {
      metronome.cancel()
      isCountingIn = false
      return
    }
    if port.isPlaying {
      port.pause()
      VibeDiagnosticLog.shared.log("PLAYBACK", "pause posMs=\(port.currentPositionMs)")
    } else if countInEnabled {
      VibeDiagnosticLog.shared.log(
        "PRACTICE", "countIn start beats=\(store.settings.countInMode.beats)")
      startCountIn()
      return
    } else {
      port.play()
      VibeDiagnosticLog.shared.log("PLAYBACK", "play posMs=\(port.currentPositionMs)")
    }
    isPlaying = port.isPlaying
    positionMs = port.currentPositionMs  // Fresh Lock Screen elapsed time.
    updateNowPlaying()
    updateIdleTimer()
  }

  // MARK: Count-in (4拍预备)

  private var countInEnabled: Bool {
    practiceModeActive && store.settings.countInMode != .off
  }

  /// Plays the woodblock count-in, then starts playback.
  private func startCountIn() {
    guard port != nil else { return }
    isCountingIn = true
    metronome.start(
      beats: store.settings.countInMode.beats,
      bpm: currentTrack?.bpm.map { $0 * practiceState.preset.speed }
    ) { [weak self] in
      guard let self, self.isCountingIn else { return }
      self.isCountingIn = false
      // The current port: it may have been replaced meanwhile (failover / audio upgrade).
      guard let port = self.port else { return }
      port.play()
      self.isPlaying = port.isPlaying
      self.updateNowPlaying()
      self.updateIdleTimer()
    }
  }

  /// Audio: with a count-in, loops stop at B (no blip of A) and count in.
  private func syncCountInArming() {
    audio.stopAtLoopEnd = countInEnabled
  }

  private func handleLoopEndPaused() {
    positionMs = practiceState.effectiveLoopRange?.lowerBound ?? 0
    practice.loopDidWrap()
    isPlaying = false
    if practiceState.targetReached {
      updateNowPlaying()
      return
    }
    startCountIn()
  }

  /// Video: when a count-in is enabled, every loop wrap pauses at loop start and counts in.
  private func countInAfterLoopWrap() {
    guard countInEnabled, let port, port.isPlaying, practiceState.isLoopActive,
      let a = practiceState.effectiveLoopRange?.lowerBound
    else { return }
    port.pause()
    port.seek(toMs: a)
    positionMs = a
    startCountIn()
  }

  func setCountInMode(_ mode: CountInMode) {
    store.updateSettings { $0.countInMode = mode }
    syncCountInArming()
    if mode == .off, isCountingIn {
      metronome.cancel()
      isCountingIn = false
    }
    objectWillChange.send()
  }

  var countInMode: CountInMode { store.settings.countInMode }

  // MARK: Repeat / shuffle

  var repeatMode: RepeatMode { store.settings.repeatMode }
  var shuffleEnabled: Bool { store.settings.shuffleEnabled }

  func cycleRepeatMode() {
    let next = repeatMode.next
    store.updateSettings { $0.repeatMode = next }
    objectWillChange.send()
  }

  func toggleShuffle() {
    let on = !shuffleEnabled
    store.updateSettings { $0.shuffleEnabled = on }
    objectWillChange.send()
  }

  func next() {
    guard let index, !queue.isEmpty else { return }
    if shuffleEnabled, queue.count > 1 {
      var n = index
      while n == index { n = Int.random(in: 0..<queue.count) }
      load(index: n, autoplay: true)
      return
    }
    let n = index + 1
    if n < queue.count {
      load(index: n, autoplay: true)
    } else if repeatMode == .all {
      load(index: 0, autoplay: true)
    } else {
      pauseAtEnd()
    }
  }

  /// Plain previous track (casual transport).
  func previousTrack() {
    guard let index else { return }
    if positionMs > 3000 || index == 0 {
      seek(toMs: 0)
    } else {
      load(index: index - 1, autoplay: true)
    }
  }

  // MARK: Queue sheet

  func jump(toQueueIndex i: Int) {
    guard queue.indices.contains(i) else { return }
    load(index: i, autoplay: true)
  }

  func removeFromQueue(at i: Int) {
    guard queue.indices.contains(i), let cur = index else { return }
    if i == cur {
      queue.remove(at: i)
      if queue.isEmpty {
        stop()
      } else {
        load(index: min(i, queue.count - 1), autoplay: isPlaying)
      }
    } else {
      queue.remove(at: i)
      if i < cur { index = cur - 1 }
    }
  }

  // MARK: Sleep timer

  func setSleepTimer(minutes: Int) {
    sleepAfterCurrentTrack = false
    sleepTimerEnd = Date().addingTimeInterval(TimeInterval(minutes * 60))
  }

  func setSleepAfterCurrentTrack() {
    sleepTimerEnd = nil
    sleepAfterCurrentTrack = true
  }

  func cancelSleepTimer() {
    sleepTimerEnd = nil
    sleepAfterCurrentTrack = false
  }

  /// Remaining whole minutes (rounded up) of an active sleep timer.
  var sleepRemainingMinutes: Int? {
    guard let end = sleepTimerEnd else { return nil }
    return max(1, Int((end.timeIntervalSinceNow / 60).rounded(.up)))
  }

  var isSleepTimerActive: Bool { sleepTimerEnd != nil || sleepAfterCurrentTrack }

  private func checkSleepTimer() {
    if let end = sleepTimerEnd, Date() >= end {
      sleepTimerEnd = nil
      if port?.isPlaying == true { togglePlayPause() }
    }
  }

  // MARK: Practice helpers

  /// Current track's arranged sections (sorted by `startMs`).
  var currentSections: [SongToneSection] {
    guard let trackID = currentTrack?.id else { return [] }
    return sectionsProvider?(trackID) ?? []
  }

  /// True when the current track is split into more than one section (unlocks `.section` loop).
  var hasMultipleSections: Bool { currentSections.count > 1 }

  /// Active Practice Mode 3-way loop mode (clamps `.section` to `.off` when ≤ 1 section exists).
  var effectivePracticeLoopMode: PracticeLoopMode {
    practiceState.preset.practiceLoopMode.resolved(hasMultipleSections: hasMultipleSections)
  }

  /// Section enclosing `ms` (or the current playhead).
  func currentSection(atMs ms: Int64? = nil) -> SongToneSection? {
    let sections = currentSections
    guard !sections.isEmpty else { return nil }
    let dur = max(durationMs, currentTrack?.durationMs ?? 0)
    return SongToneArrangement.sectionForLooping(
      in: sections, atMs: ms ?? positionMs, durationMs: dur)
  }

  /// Selects a Practice Mode 3-way loop mode (`.off` / `.track` / `.section`).
  func setPracticeLoopMode(_ mode: PracticeLoopMode) {
    let resolved = mode.resolved(hasMultipleSections: hasMultipleSections)
    syncPracticeLoop(atMs: positionMs, overrideMode: resolved, persist: true)
  }

  /// Cycles Practice Mode loop: `.off` → `.section` → `.track` → `.off` (or `.off` ↔ `.track` when
  /// the track has ≤ 1 section).
  func cyclePracticeLoopMode() {
    let next = effectivePracticeLoopMode.next(hasMultipleSections: hasMultipleSections)
    setPracticeLoopMode(next)
  }

  /// Recomputes and installs the active Practice Mode loop region (`.off` / `.track` / `.section`)
  /// onto `PracticeLoopEngine` and the active playback port.
  func syncPracticeLoop(
    atMs: Int64? = nil,
    overrideMode: PracticeLoopMode? = nil,
    persist: Bool = false
  ) {
    guard practiceModeActive else {
      practice.applyPracticeLoop(
        mode: practiceState.preset.practiceLoopMode, region: nil, persist: false)
      return
    }
    let sections = currentSections
    let hasMulti = sections.count > 1
    let rawMode = overrideMode ?? practiceState.preset.practiceLoopMode
    let resolvedMode = rawMode.resolved(hasMultipleSections: hasMulti)
    let dur = max(durationMs, currentTrack?.durationMs ?? 0)
    let pos = atMs ?? positionMs

    let region: ClosedRange<Int64>?
    switch resolvedMode {
    case .off:
      region = nil
    case .track:
      region = dur >= PracticeMath.minLoopSpanMs ? (0...dur) : nil
    case .section:
      if hasMulti,
        let sec = SongToneArrangement.sectionForLooping(in: sections, atMs: pos, durationMs: dur),
        let range = SongToneArrangement.resolvedRange(for: sec, in: sections, durationMs: dur)
      {
        region = range
      } else {
        region = nil
      }
    }
    let shouldPersist = persist || (resolvedMode != practiceState.preset.practiceLoopMode)
    practice.applyPracticeLoop(mode: resolvedMode, region: region, persist: shouldPersist)
  }

  /// Mini player / Now Playing practice subtitle: `0.85x · -1st · 循环分段`.
  var practiceSubtitle: String {
    let p = practiceState.preset
    var parts: [String] = [String(format: "%.2fx", p.speed)]
    if abs(p.pitchSemitones) > 0.001, currentTrackSupportsAudioPractice {
      parts.append(PitchFormat.short(p.pitchSemitones))
    }
    switch effectivePracticeLoopMode {
    case .section: parts.append(L10n.t(.practiceLoopSectionShort))
    case .track: parts.append(L10n.t(.practiceLoopTrackShort))
    case .off: break
    }
    if !stemMix.isUnity { parts.append(L10n.t(.playbackStemMixActive)) }
    return parts.joined(separator: " · ")
  }

  /// Practice transport: jump to the start of the current section (or `0:00` when single-section).
  func restartCurrentSection() {
    let target: Int64
    if hasMultipleSections, let sec = currentSection(atMs: positionMs) {
      target = sec.startMs
    } else {
      target = 0
    }
    seek(toMs: target)
  }

  /// Legacy alias kept for compatibility with callers.
  func restartFromA() {
    restartCurrentSection()
  }

  func setDownbeatOffset(_ ms: Int64?) { practice.setDownbeatOffset(ms) }

  // MARK: AI 5-stem separation

  /// Starts (or restarts) separation for the current track (audio, or a video whose audio plays
  /// through the practice engine — VP9 / AV1 MP4s via the stream-copied audio track).
  func startStemSeparation() {
    guard let track = currentTrack, let url = scanner.fileURL(for: track) else { return }
    guard currentTrackSupportsAudioPractice else {
      // Silent video (or an audio track Core Audio cannot open): say so instead of doing nothing.
      stemTask?.cancel()
      stemTask = nil
      stemJobID = UUID()
      stemStatus = .failed(message: L10n.t(.practiceVideoAudioUnavailable))
      return
    }
    stemTask?.cancel()
    let job = UUID()
    stemJobID = job
    stemTrackID = track.id
    stemStatus = .checkingModel
    let engine = stemEngine
    let sink: @Sendable (StemJobStatus) -> Void = { [weak self] status in
      Task { @MainActor in self?.applyStemProgress(status, job: job) }
    }
    // `separateTrack` is nonisolated async: it runs off the main actor and
    // inherits this task's cancellation (取消 / track change).
    stemTask = Task { [weak self] in
      do {
        let out = try await engine.separateTrack(track, fileURL: url, progress: sink)
        guard let self, self.stemJobID == job else { return }
        self.stemTask = nil
        if self.currentTrack?.id == track.id { self.bindStems(url: out) }
      } catch {
        guard let self, self.stemJobID == job else { return }
        self.stemTask = nil
        if error is CancellationError || Task.isCancelled {
          self.stemStatus = .idle
        } else {
          self.stemStatus = .failed(message: error.localizedDescription)
        }
      }
    }
  }

  func refreshStemModelReady() {
    let manager = stemEngine.modelManager
    Task.detached(priority: .utility) { [weak self] in
      let ready = manager.isModelReady
      await MainActor.run { self?.stemModelReady = ready }
    }
  }

  /// True when the HTDemucs 6s ONNX model is downloaded and valid (cached).
  var isStemModelReady: Bool { stemModelReady }

  /// Downloads the HTDemucs 6s model (~105 MB) with byte progress; optionally
  /// starts separating the current track afterwards (下载模型并分离).
  func downloadStemModel(thenSeparate: Bool) {
    stemTask?.cancel()
    let job = UUID()
    stemJobID = job
    stemStatus = .downloadingModel(progress: 0)
    let manager = stemEngine.modelManager
    let trackID = currentTrack?.id
    let sink: @Sendable (Float) -> Void = { [weak self] p in
      Task { @MainActor in self?.applyDownloadProgress(p, job: job) }
    }
    stemTask = Task { [weak self] in
      do {
        try await manager.downloadModel(
          candidateURLs: [StemModelManager.modelDownloadURL, StemModelManager.modelFallbackURL],
          onProgress: sink)
        guard let self, self.stemJobID == job else { return }
        self.stemTask = nil
        self.stemModelReady = true
        self.stemStatus = .idle
        if thenSeparate, !Task.isCancelled, self.currentTrack?.id == trackID {
          self.startStemSeparation()
        }
      } catch {
        guard let self, self.stemJobID == job else { return }
        self.stemTask = nil
        if error is CancellationError || Task.isCancelled {
          self.stemStatus = .idle
        } else {
          self.stemStatus = .failed(
            message: L10n.f(.playbackStemDownloadFailed, error.localizedDescription))
        }
        self.refreshStemModelReady()
      }
    }
  }

  private func applyStemProgress(_ status: StemJobStatus, job: UUID) {
    guard stemJobID == job, stemTask != nil else { return }
    if case .ready = status { return }  // Set once the cache is bound.
    stemStatus = status
  }

  private func applyDownloadProgress(_ p: Float, job: UUID) {
    guard stemJobID == job, stemTask != nil, case .downloadingModel = stemStatus else { return }
    stemStatus = .downloadingModel(progress: p)
  }

  func cancelStemSeparation() {
    stemTask?.cancel()
    stemTask = nil
    stemJobID = UUID()
    stemStatus = .idle
  }

  var isSeparatingStems: Bool { stemTask != nil }

  /// Updates the live mix. `immediate` reschedules from the playhead (M / S /
  /// reset); slider drags pass false and are picked up by the next buffer.
  func updateStemMix(_ mix: StemMixConfig, immediate: Bool = true) {
    stemMix = mix
    if practiceModeActive { audio.updateStemMix(mix, immediate: immediate) }
  }

  func resetStemMix() { updateStemMix(.unity) }

  func clearStemCache() {
    cancelStemSeparation()
    audio.bindStemCache(nil)
    stemCache = nil
    stemsReady = false
    stemEngine.clearStemCache()
  }

  private func bindStems(url: URL) {
    guard let cache = StemSeparatedTrackCache.open(url: url) else {
      stemStatus = .failed(message: L10n.t(.playbackStemCacheCorrupt))
      return
    }
    stemCache = cache
    stemsReady = true
    stemStatus = .ready(cacheURL: url)
    audio.bindStemCache(cache)
    audio.updateStemMix(practiceModeActive ? stemMix : .unity)
  }

  private func resetStemsForNewTrack(_ track: Track) {
    stemTask?.cancel()
    stemTask = nil
    stemJobID = UUID()
    stemCache = nil
    stemsReady = false
    stemMix = .unity
    stemStatus = .idle
    stemTrackID = track.id
    // Audio and videos alike (cached `.stems` of a video bind to its engine-played audio track).
    guard currentTrackSupportsAudioPractice, let url = stemEngine.hasCachedStems(for: track) else {
      return
    }
    bindStems(url: url)
  }

  /// Restart current section when section-looping in Practice Mode; otherwise restart the track if
  /// more than 3 s in, else go to the previous track.
  func previous() {
    if practiceModeActive && effectivePracticeLoopMode == .section {
      restartCurrentSection()
      return
    }
    guard let index else { return }
    if positionMs > 3000 || index == 0 {
      seek(toMs: 0)
    } else {
      load(index: index - 1, autoplay: true)
    }
  }

  func seek(toMs ms: Int64) {
    let dur = max(durationMs, currentTrack?.durationMs ?? 0)
    let clamped = max(0, dur > 0 ? min(ms, dur) : ms)
    if practiceModeActive, effectivePracticeLoopMode == .section {
      // Update loop region to the target section BEFORE seeking the port so `PracticeAudioEngine`
      // never clamps the seek back into the previous section.
      syncPracticeLoop(atMs: clamped)
    }
    port?.seek(toMs: clamped)
    positionMs = clamped
    updateNowPlaying()
  }

  func skip(bySeconds s: Double) {
    let target = max(0, min(durationMs, positionMs + Int64(s * 1000)))
    seek(toMs: target)
  }

  func stop() {
    metronome.cancel()
    isCountingIn = false
    ticker?.invalidate()
    tearDownVideoPorts()
    audio.unload()
    releaseScope()
    queue = []
    index = nil
    isPlaying = false
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    updateIdleTimer()
  }

  /// Updates the in-memory track (e.g. after metadata/BPM edits).
  func refreshTrack(_ track: Track) {
    for i in queue.indices where queue[i].track.id == track.id { queue[i].track = track }
    if currentTrack?.id == track.id { updateNowPlaying() }
  }

  // MARK: Loading

  private func load(index newIndex: Int, autoplay: Bool) {
    guard queue.indices.contains(newIndex) else { return }
    let entry = queue[newIndex]
    metronome.cancel()
    isCountingIn = false
    ticker?.invalidate()
    tearDownVideoPorts()
    audio.unload()
    releaseScope()

    index = newIndex
    scopedRoot = scanner.startAccess(for: entry.track)
    guard let url = scanner.fileURL(for: entry.track),
      FileManager.default.fileExists(atPath: url.path)
    else {
      VibeDiagnosticLog.shared.log(
        "PLAYBACK", "load unavailable kind=\(entry.track.kind.rawValue) id=\(entry.track.id)")
      errorMessage = L10n.f(.playbackTrackUnavailable, entry.track.displayTitle)
      isPlaying = false
      return
    }

    if entry.track.kind == .video {
      // Background audio for video starts with an active `.playback` session.
      PracticeAudioEngine.activateSession()
      let probe = MP4VideoProbe.probe(url: url)
      if let video = probe?.video, video.codec.requiresCustomDecoder {
        // VP9 / VP8 / AV1: AVPlayer would show black (or fail); decode ourselves.
        guard attachCustomVideoPort(url: url) else {
          VibeDiagnosticLog.shared.log(
            "PLAYBACK", "custom video decode failed fourCC=\(video.fourCC) id=\(entry.track.id)")
          errorMessage = L10n.f(
            .playbackCustomVideoDecodeFailed, entry.track.displayTitle, video.fourCC)
          isPlaying = false
          return
        }
        VibeDiagnosticLog.shared.log(
          "PLAYBACK", "load video custom fourCC=\(video.fourCC) id=\(entry.track.id)")
      } else {
        attachAVPlayerPort(url: url, trackID: entry.track.id)
        VibeDiagnosticLog.shared.log(
          "PLAYBACK",
          "load video avplayer audioMaster=\(videoPort?.usesAudioEngine ?? false) id=\(entry.track.id)"
        )
      }
    } else {
      do {
        try audio.load(url: url)
        VibeDiagnosticLog.shared.log(
          "PLAYBACK",
          "load audio id=\(entry.track.id) durationMs=\(audio.durationMs) practice=\(practiceModeActive)"
        )
      } catch {
        VibeDiagnosticLog.shared.log(
          "PLAYBACK", "load audio error=\(error.localizedDescription) id=\(entry.track.id)")
        errorMessage = L10n.f(
          .playbackVideoPlayFailed, entry.track.displayTitle, error.localizedDescription)
        isPlaying = false
        return
      }
      practice.port = audio
    }

    // Preset priority: playlist item preset > track preset. Casual playback
    // plays at 1.0x / 0 st without looping.
    let preset =
      (entry.playlistID != nil ? entry.preset : nil) ?? store.preset(trackID: entry.track.id)
    practice.bind(
      trackID: entry.track.id,
      preset: practiceModeActive ? preset : casualPreset(from: preset),
      ignoreLegacyABLoop: true)
    resetStemsForNewTrack(entry.track)
    durationMs = port?.durationMs ?? entry.track.durationMs
    positionMs = port?.currentPositionMs ?? 0
    syncPracticeLoop(atMs: positionMs)
    if autoplay {
      if countInEnabled {
        isPlaying = false
        startCountIn()
      } else {
        port?.play()
        isPlaying = port?.isPlaying ?? false
      }
    }
    syncCountInArming()
    installRemoteCommands()
    startTicker()
    updateNowPlaying()
    updateIdleTimer()
  }

  /// `AVPlayer` path (H.264 / HEVC / ProRes...): audio-master mode (`PracticeAudioEngine` audio
  /// with pitch shift + stems, muted `AVPlayer` video slave) when the engine opens the audio track,
  /// else stock `AVPlayer` (plus a background upgrade attempt). Falls back to the custom decoder if
  /// the item fails.
  private func attachAVPlayerPort(url: URL, trackID: String) {
    let vp = makeAVPlayerPort(url: url, trackID: trackID)
    installAVPlayerPort(vp)
    if !vp.usesAudioEngine { scheduleAudioMasterUpgrade(url: url, trackID: trackID) }
  }

  private func makeAVPlayerPort(url: URL, trackID: String) -> VideoPlaybackPort {
    let vp = VideoPlaybackPort(url: url, audio: audio)
    vp.engine = practice
    vp.preciseSeek = videoPreciseSeek
    // Stock mode only (audio-master ends / wraps / play-state changes arrive through the engine's
    // own callbacks, so nothing fires twice).
    vp.onEnded = { [weak self] in MainActor.assumeIsolated { self?.handleEnded() } }
    vp.onLoopWrapped = { [weak self] in MainActor.assumeIsolated { self?.countInAfterLoopWrap() } }
    vp.onPlayStateChanged = { [weak self, weak vp] playing in
      MainActor.assumeIsolated {
        guard let self, let vp, self.videoPort === vp else { return }
        self.isPlaying = playing
        self.positionMs = vp.currentPositionMs
        self.updateNowPlaying()
        self.updateIdleTimer()
      }
    }
    vp.onFailed = { [weak self, weak vp] error in
      MainActor.assumeIsolated {
        guard let self, let vp, self.videoPort === vp else { return }
        self.handleAVPlayerFailure(url: url, trackID: trackID, error: error)
      }
    }
    return vp
  }

  private func installAVPlayerPort(_ vp: VideoPlaybackPort) {
    videoPort = vp
    videoPlayer = vp.player
    practice.port = vp
  }

  /// Audio Core Audio cannot open on the main thread (QuickTime LPCM `.mov`...): decode it to the
  /// PCM cache in the background, then switch the stock port to audio-master mode so pitch shift
  /// and stems unlock without a reload.
  private func scheduleAudioMasterUpgrade(url: URL, trackID: String) {
    audioUpgradeTask?.cancel()
    audioUpgradeTask = nil
    guard PCMAudioTranscoder.isCandidate(url) else { return }
    if let probe = MP4VideoProbe.probe(url: url), probe.audio == nil { return }  // Silent.
    audioUpgradeTask = Task { [weak self] in
      let decoded = await Task.detached(priority: .utility) {
        (try? PCMAudioTranscoder.cachedPCMURL(for: url)) != nil
      }.value
      guard decoded, !Task.isCancelled, let self else { return }
      self.audioUpgradeTask = nil
      self.upgradeToAudioMaster(url: url, trackID: trackID)
    }
  }

  /// True while a background PCM decode may still upgrade the current video (tests).
  var isAudioUpgradePending: Bool { audioUpgradeTask != nil }

  /// Replaces the current stock `AVPlayer` port with an audio-master one, keeping position, play
  /// state, preset (speed / pitch / loop), count-in arming and cached stems. False when not
  /// applicable (other track, already audio-master, or the engine still cannot open the audio).
  @discardableResult
  func upgradeToAudioMaster(url: URL, trackID: String) -> Bool {
    guard currentTrack?.id == trackID, let old = videoPort, !old.usesAudioEngine else {
      return false
    }
    let resumeAt = old.currentPositionMs
    let wantPlay = old.isPlaying
    let vp = makeAVPlayerPort(url: url, trackID: trackID)
    guard vp.usesAudioEngine else {
      vp.invalidate()
      return false
    }
    old.invalidate()
    installAVPlayerPort(vp)
    practice.bind(trackID: trackID, preset: practice.preset, ignoreLegacyABLoop: true)
    // Stems unlock now (a running model download keeps going: no `resetStemsForNewTrack`).
    if stemTask == nil, case .failed = stemStatus { stemStatus = .idle }
    if stemCache == nil, let track = currentTrack,
      let cached = stemEngine.hasCachedStems(for: track)
    {
      bindStems(url: cached)
    } else {
      rebindStemsAfterPortChange()
    }
    syncCountInArming()
    durationMs = vp.durationMs > 0 ? vp.durationMs : durationMs
    syncPracticeLoop(atMs: resumeAt)
    vp.seek(toMs: resumeAt)
    positionMs = resumeAt
    if wantPlay { vp.play() }
    if !isCountingIn { isPlaying = vp.isPlaying }
    updateNowPlaying()
    updateIdleTimer()
    return true
  }

  /// Custom VP9 / VP8 / AV1 path: audio through `PracticeAudioEngine` (background, speed, pitch,
  /// gapless loops, Lock Screen), video through the hybrid decoder + `AVSampleBufferDisplayLayer`.
  @discardableResult
  private func attachCustomVideoPort(url: URL) -> Bool {
    let cvp: CustomVideoPlaybackPort
    do {
      cvp = try CustomVideoPlaybackPort(url: url, audio: audio)
    } catch {
      return false
    }
    cvp.engine = practice
    cvp.onEnded = { [weak self] in MainActor.assumeIsolated { self?.handleEnded() } }
    cvp.onLoopWrapped = { [weak self] in MainActor.assumeIsolated { self?.countInAfterLoopWrap() } }
    customVideoPort = cvp
    customVideoRenderer = cvp.renderer
    practice.port = cvp
    return true
  }

  /// `AVPlayerItem` failed: switch to the custom decoder when the file is a decodable MP4; else
  /// keep practising audio-only when the engine has the audio; else surface a clear error instead
  /// of a black screen.
  private func handleAVPlayerFailure(url: URL, trackID: String, error: Error?) {
    guard currentTrack?.id == trackID, let failed = videoPort else { return }
    audioUpgradeTask?.cancel()
    audioUpgradeTask = nil
    let resumeAt = positionMs
    let wantPlay = isPlaying
    let wasAudioMaster = failed.usesAudioEngine
    failed.invalidate()
    if wasAudioMaster { audio.pause() }
    videoPort = nil
    videoPlayer = nil
    // Never leak engine-side stems into the next port (re-bound below).
    audio.bindStemCache(nil)
    if let video = MP4VideoProbe.probe(url: url)?.video, HybridVideoDecoder.canDecode(track: video),
      attachCustomVideoPort(url: url)
    {
      VibeDiagnosticLog.shared.log(
        "PLAYBACK", "avplayer failed -> custom decoder fallback fourCC=\(video.fourCC)")
      practice.bind(trackID: trackID, preset: practice.preset, ignoreLegacyABLoop: true)
      rebindStemsAfterPortChange()
      syncCountInArming()
      durationMs = port?.durationMs ?? durationMs
      syncPracticeLoop(atMs: resumeAt)
      port?.seek(toMs: resumeAt)
      if wantPlay { port?.play() }
      isPlaying = port?.isPlaying ?? false
      updateNowPlaying()
      updateIdleTimer()
      return
    }
    VibeDiagnosticLog.shared.log(
      "PLAYBACK",
      "avplayer failed audioFallback=\(audio.currentURL != nil) error=\(error?.localizedDescription ?? "unknown")"
    )
    let title = currentTrack?.displayTitle ?? ""
    errorMessage = L10n.f(
      .playbackVideoPlayFailed, title,
      error?.localizedDescription ?? L10n.t(.playbackUnsupportedVideoFormat))
    if audio.currentURL != nil {
      // The picture failed but the engine still has the audio: keep practising audio-only.
      practice.port = audio
      practice.bind(trackID: trackID, preset: practice.preset, ignoreLegacyABLoop: true)
      rebindStemsAfterPortChange()
      syncCountInArming()
      syncPracticeLoop(atMs: resumeAt)
      audio.seek(toMs: resumeAt)
      positionMs = resumeAt
      if wantPlay { audio.play() }
      isPlaying = audio.isPlaying
    } else {
      audio.unload()
      stemCache = nil
      stemsReady = false
      isPlaying = false
    }
    updateNowPlaying()
    updateIdleTimer()
  }

  /// Re-binds the current track's separated stems after the engine reloaded the file.
  private func rebindStemsAfterPortChange() {
    guard currentTrackSupportsAudioPractice, let cache = stemCache else {
      if !currentTrackSupportsAudioPractice {
        stemCache = nil
        stemsReady = false
      }
      return
    }
    audio.bindStemCache(cache)
    audio.updateStemMix(practiceModeActive ? stemMix : .unity)
  }

  /// Casual playback keeps 1.0x / 0 st and no loop but preserves markers.
  private func casualPreset(from p: PracticePreset?) -> PracticePreset? {
    guard var p else { return nil }
    p.speed = 1
    p.pitchSemitones = 0
    p.loopEnabled = false
    return p
  }

  /// Switching practice mode on re-applies the saved preset; off restores
  /// neutral playback (markers kept).
  func setPracticeMode(_ on: Bool) {
    practiceModeActive = on
    VibeDiagnosticLog.shared.log("PRACTICE", "mode active=\(on)")
    syncCountInArming()
    updateIdleTimer()
    if !on, isCountingIn {
      metronome.cancel()
      isCountingIn = false
    }
    audio.updateStemMix(on ? stemMix : .unity)
    guard let entry = current else { return }
    let saved =
      entry.playlistID != nil
      ? (entry.preset ?? store.preset(trackID: entry.track.id))
      : store.preset(trackID: entry.track.id)
    let pos = positionMs
    if on {
      practice.bind(
        trackID: entry.track.id, preset: saved ?? practice.preset, ignoreLegacyABLoop: true)
    } else {
      practice.bind(
        trackID: entry.track.id, preset: casualPreset(from: practice.preset),
        ignoreLegacyABLoop: true)
    }
    syncPracticeLoop(atMs: pos)
    port?.seek(toMs: pos)
  }

  private func persist(trackID: String, preset: PracticePreset) {
    let snapshot = (
      trackID: trackID,
      speedBucket: Int((preset.speed * 20).rounded()),
      semitone: Int(preset.pitchSemitones.rounded()),
      loopMode: preset.practiceLoopMode
    )
    if lastLoggedPractice?.trackID != snapshot.trackID
      || lastLoggedPractice?.speedBucket != snapshot.speedBucket
      || lastLoggedPractice?.semitone != snapshot.semitone
      || lastLoggedPractice?.loopMode != snapshot.loopMode
    {
      lastLoggedPractice = snapshot
      VibeDiagnosticLog.shared.log(
        "PRACTICE",
        "preset speed=\(String(format: "%.2f", preset.speed)) pitch=\(String(format: "%.2f", preset.pitchSemitones)) loopMode=\(preset.practiceLoopMode.rawValue)"
      )
    }
    // Casual mode never overwrites saved speed/pitch/loopMode (see below).
    if let i = index, queue.indices.contains(i), let pid = queue[i].playlistID,
      let itemID = queue[i].itemID, queue[i].track.id == trackID,
      store.playlist(id: pid)?.isPractice == true
    {
      queue[i].preset = preset
      store.setItemPreset(playlistID: pid, itemID: itemID, preset: preset)
    } else {
      var p = preset
      if !practiceModeActive, let saved = store.preset(trackID: trackID) {
        // Casual mode: keep saved speed/pitch/loopMode.
        p.speed = saved.speed
        p.pitchSemitones = saved.pitchSemitones
        p.practiceLoopMode = saved.practiceLoopMode
      }
      store.setPreset(trackID: trackID, p)
    }
  }

  private func restartPracticeLoop(atMs targetMs: Int64, port: PracticePlaybackPort) {
    port.seek(toMs: targetMs)
    positionMs = targetMs
    practice.loopDidWrap()
    if countInEnabled {
      isPlaying = false
      startCountIn()
    } else {
      port.play()
      isPlaying = port.isPlaying
      updateNowPlaying()
      updateIdleTimer()
    }
  }

  private func handleEnded() {
    isPlaying = false
    if sleepAfterCurrentTrack {
      sleepAfterCurrentTrack = false
      pauseAtEnd()
      return
    }
    if practiceModeActive {
      switch effectivePracticeLoopMode {
      case .section:
        if let range = practiceState.effectiveLoopRange, let port {
          restartPracticeLoop(atMs: range.lowerBound, port: port)
          return
        }
        pauseAtEnd()
        return
      case .track:
        if let port {
          restartPracticeLoop(atMs: 0, port: port)
          return
        }
        pauseAtEnd()
        return
      case .off:
        pauseAtEnd()
        return
      }
    }
    if repeatMode == .one, let port {
      port.seek(toMs: 0)
      port.play()
      isPlaying = port.isPlaying
      updateNowPlaying()
      return
    }
    guard let index else { return }
    if shuffleEnabled, queue.count > 1 {
      next()
    } else if index + 1 < queue.count {
      load(index: index + 1, autoplay: true)
    } else if repeatMode == .all, !queue.isEmpty {
      load(index: 0, autoplay: true)
    } else {
      pauseAtEnd()
    }
  }

  private func pauseAtEnd() {
    port?.pause()
    isPlaying = false
    updateNowPlaying()
  }

  private func releaseScope() {
    scopedRoot?.stopAccessingSecurityScopedResource()
    scopedRoot = nil
  }

  // MARK: Ticker

  private func startTicker() {
    ticker?.invalidate()
    lastTickerAt = CFAbsoluteTimeGetCurrent()
    let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshPosition() }
    }
    RunLoop.main.add(t, forMode: .common)
    ticker = t
  }

  func refreshPosition() {
    let now = CFAbsoluteTimeGetCurrent()
    if isPlaying && lastTickerAt > 0 {
      let gapMs = (now - lastTickerAt) * 1000.0
      if gapMs >= 250.0 && now - lastTickerHitchLogAt >= 2.0 {
        lastTickerHitchLogAt = now
        VibeDiagnosticLog.shared.log(
          "UI_HITCH",
          "playbackTickerGapMs=\(Int(gapMs.rounded())) kind=\(currentTrack?.kind.rawValue ?? "none") stems=\(audio.isStemPathEngaged) guitar=\(audio.guitarGraphMode.rawValue)"
        )
      }
    }
    lastTickerAt = now
    checkSleepTimer()
    guard let port else { return }
    // Only publish real changes: views re-render on every assignment.
    let p = port.currentPositionMs
    if p != positionMs { positionMs = p }
    let d = port.durationMs
    if d > 0, d != durationMs {
      durationMs = d
      if practiceModeActive { syncPracticeLoop(atMs: positionMs) }
    }
    if isPlaying != port.isPlaying, !isCountingIn {
      isPlaying = port.isPlaying
      updateNowPlaying()
      updateIdleTimer()
    }
  }

  // MARK: Now Playing & remote commands

  private func installRemoteCommands() {
    guard !remoteCommandsInstalled else { return }
    remoteCommandsInstalled = true
    let center = MPRemoteCommandCenter.shared()
    center.playCommand.addTarget { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let port = self.port else { return .noActionableNowPlayingItem }
        if !port.isPlaying { self.togglePlayPause() }
        return .success
      }
    }
    center.pauseCommand.addTarget { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let port = self.port else { return .noActionableNowPlayingItem }
        if port.isPlaying { self.togglePlayPause() }
        return .success
      }
    }
    center.togglePlayPauseCommand.addTarget { [weak self] _ in
      MainActor.assumeIsolated {
        self?.togglePlayPause()
        return .success
      }
    }
    center.nextTrackCommand.addTarget { [weak self] _ in
      MainActor.assumeIsolated {
        self?.next()
        return .success
      }
    }
    center.previousTrackCommand.addTarget { [weak self] _ in
      MainActor.assumeIsolated {
        self?.previous()
        return .success
      }
    }
    center.changePlaybackPositionCommand.addTarget { [weak self] event in
      MainActor.assumeIsolated {
        guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
        self?.seek(toMs: Int64(e.positionTime * 1000))
        return .success
      }
    }
  }

  func updateNowPlaying() {
    guard let track = currentTrack else {
      MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
      return
    }
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: track.displayTitle,
      MPMediaItemPropertyArtist: track.displayArtist,
      MPMediaItemPropertyAlbumTitle: track.displayAlbum,
      MPMediaItemPropertyPlaybackDuration: Double(durationMs) / 1000,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(positionMs) / 1000,
      MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? practiceState.preset.speed : 0.0,
      MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
      MPNowPlayingInfoPropertyMediaType: track.kind == .video
        ? MPNowPlayingInfoMediaType.video.rawValue : MPNowPlayingInfoMediaType.audio.rawValue,
    ]
    if let bpm = track.bpm { info[MPMediaItemPropertyBeatsPerMinute] = Int(bpm.rounded()) }
    if let cached = artworkCache, cached.0 == track.id {
      info[MPMediaItemPropertyArtwork] = cached.1
    } else if let url = scanner.artworkURL(for: track),
      let image = UIImage(contentsOfFile: url.path)
    {
      let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
      artworkCache = (track.id, art)
      info[MPMediaItemPropertyArtwork] = art
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
  }
}

/// Pitch readouts: `+2st`, `+15c`, `-1st +20c`.
enum PitchFormat {
  static func split(_ semitones: Double) -> (st: Int, cents: Int) {
    let totalCents = Int((semitones * 100).rounded())
    let st = totalCents / 100
    return (st, totalCents - st * 100)
  }

  static func short(_ semitones: Double) -> String {
    let (st, c) = split(semitones)
    if c == 0 { return String(format: "%+dst", st) }
    if st == 0 { return String(format: "%+dc", c) }
    return String(format: "%+dst%+dc", st, c)
  }
}

// AVAudioEngine practice pipeline:
//
//   AVAudioFile ─▶ AVAudioPlayerNode ─▶ AVAudioUnitTimePitch ─▶ mainMixer ─▶ output
//
// - Independent pitch-preserving speed (0.25x–2.5x) and ±12 semitone pitch.
// - Sample-accurate, gapless A-B looping: the loop body is scheduled as
//   back-to-back `scheduleSegment` calls (always two queued ahead), so the wrap
//   from B to A happens inside the render graph with zero seek latency.
// - Playback position is derived from the player node's sample clock mapped
//   through a `SegmentTimeline`, which stays exact across loop wraps.

import AVFoundation
import Foundation

/// Maps the player node's monotonically increasing sample clock to file frame
/// positions across a sequence of scheduled segments. Pure value type so it
/// can be unit tested without audio hardware.
public struct SegmentTimeline: Equatable, Sendable {
  public struct Segment: Equatable, Sendable {
    public var startFrame: Int64
    public var frameCount: Int64
    /// Player sample time at which this segment starts playing.
    public var playerStart: Int64
    public var endFrame: Int64 { startFrame + frameCount }
  }

  public private(set) var segments: [Segment] = []
  public private(set) var totalScheduled: Int64 = 0

  public init() {}

  public mutating func append(startFrame: Int64, frameCount: Int64) {
    guard frameCount > 0 else { return }
    segments.append(
      Segment(startFrame: startFrame, frameCount: frameCount, playerStart: totalScheduled))
    totalScheduled += frameCount
  }

  /// Drops the oldest segment once it has been played back.
  public mutating func dropFirst() {
    if !segments.isEmpty { segments.removeFirst() }
  }

  /// File frame for a player sample time, or nil when nothing is scheduled.
  public func filePosition(forPlayerSample sample: Int64) -> Int64? {
    guard let first = segments.first, let last = segments.last else { return nil }
    if sample < first.playerStart { return first.startFrame }
    for seg in segments where sample < seg.playerStart + seg.frameCount {
      return seg.startFrame + max(0, sample - seg.playerStart)
    }
    return last.endFrame
  }

  /// Number of complete loop wraps that occurred before `sample` given the
  /// segments are loop iterations (diagnostics/tests).
  public func segmentIndex(forPlayerSample sample: Int64) -> Int? {
    segments.firstIndex { sample < $0.playerStart + $0.frameCount }
  }
}

/// Converts between milliseconds and frames.
public enum FrameMath {
  public static func frames(ms: Int64, sampleRate: Double) -> Int64 {
    Int64((Double(ms) * sampleRate / 1000).rounded())
  }

  public static func ms(frames: Int64, sampleRate: Double) -> Int64 {
    guard sampleRate > 0 else { return 0 }
    return Int64((Double(frames) * 1000 / sampleRate).rounded())
  }
}

public enum PracticeAudioEngineError: Error {
  case noFileLoaded
}

/// Playback events broadcast by `PracticeAudioEngine` to secondary observers (e.g. a muted
/// `AVPlayer` video slaved to the engine clock). Delivered on the main thread *before* the engine's
/// primary `on…` callback, so a primary callback that restarts playback (repeat-one, count-in) or
/// loads the next track always has the last word.
public enum PracticeAudioEvent: Equatable, Sendable {
  case loopWrapped
  case loopEndPaused
  case playbackEnded
  case playStateChanged(Bool)
}

/// Handle returned by `PracticeAudioEngine.addEventObserver(_:)`.
public struct PracticeAudioObserverToken: Hashable, Sendable {
  fileprivate let id: UUID
}

/// Describes a hardware audio route, engine configuration, or session lifecycle notification.
public struct AudioRouteEvent: Equatable, Sendable {
  public enum Kind: String, Equatable, Sendable {
    case engineConfigurationChange
    case routeChange
    case interruptionEnded
    case mediaServicesReset
  }

  public var kind: Kind
  public var reasonName: String
  public var requiresLiveGraphRebuild: Bool

  public init(kind: Kind, reasonName: String, requiresLiveGraphRebuild: Bool) {
    self.kind = kind
    self.reasonName = reasonName
    self.requiresLiveGraphRebuild = requiresLiveGraphRebuild
  }
}

/// Hardware/session snapshot used to detect whether an active live guitar graph actually needs a
/// destructive teardown & rebuild after a route notification.
public struct LiveGraphSignature: Equatable, Sendable {
  public var sampleRate: Double
  public var inputChannels: Int
  public var inputPortUID: String
  public var outputPortUID: String

  public init(
    sampleRate: Double, inputChannels: Int, inputPortUID: String, outputPortUID: String
  ) {
    self.sampleRate = sampleRate
    self.inputChannels = inputChannels
    self.inputPortUID = inputPortUID
    self.outputPortUID = outputPortUID
  }
}

/// Practice-capable audio player implementing `PracticePlaybackPort`. Also hosts the optional
/// low-latency live guitar amp modeling graph inside the same `AVAudioEngine` so USB audio
/// interface I/O and backing-track stems share one hardware clock with zero session contention.
/// Must be used from the main thread (`@MainActor`); render-thread callbacks hop to main.
@MainActor
public final class PracticeAudioEngine: PracticePlaybackPort {
  /// Operational mode of the attached guitar rig inside this engine.
  public enum GuitarGraphMode: String, Equatable, Sendable {
    case inactive
    /// Uses `AVAudioSourceNode` only (no mic input / `.playback` session) for built-in DI audition.
    case offlineAudition
    /// Uses `.playAndRecord` (`.measurement`) + `inputNode -> MiniPlayerGuitarAudioUnit`.
    case liveInput
  }

  private let engine = AVAudioEngine()
  private let player = AVAudioPlayerNode()
  private let timePitch = AVAudioUnitTimePitch()
  private let backingMixer = AVAudioMixerNode()
  private var guitarAudioUnit: AVAudioUnit?
  private var guitarSourceNode: AVAudioSourceNode?
  private var attachedAmpEngine: MiniPlayerAmpEngine?
  public private(set) var guitarGraphMode: GuitarGraphMode = .inactive
  private var guitarBufferFrames: Int = 64
  private var guitarAllowSpeaker: Bool = false
  private var rigGeneration: UInt64 = 0
  public private(set) var isReconfiguringGuitarRig = false
  private var activeLiveSignature: LiveGraphSignature?
  private var lastSlowStemMixLogTime: CFAbsoluteTime = 0

  /// Test hook overriding `AVAudioUnit.instantiate` in `engageGuitarRig` for deterministic off-main
  /// continuation and failure testing without audio hardware.
  public var audioUnitInstantiatorForTesting:
    ((AudioComponentDescription, @escaping @Sendable (AVAudioUnit?, Error?) -> Void) -> Void)?
  /// Test hook overriding `engine.start()` in `play()` and `engageGuitarRig` for deterministic
  /// restart-failure testing without audio hardware.
  public var engineStarterForTesting: ((AVAudioEngine) throws -> Void)?

  /// Global flag preventing `activateSession()` from downgrading `.playAndRecord` while live guitar
  /// monitoring is armed.
  private static var liveInputSessionActive = false

  /// Callback invoked on main thread (`@MainActor`) when the hardware audio route or engine config
  /// changes.
  public var onAudioRouteChanged: (@MainActor (AudioRouteEvent) -> Void)?

  /// Backing track volume (0.0 – 1.5), independent of live guitar level.
  public var backingVolume: Float = 1.0 {
    didSet {
      backingMixer.outputVolume = min(max(backingVolume, 0), 1.5)
    }
  }
  private var file: AVAudioFile?
  private var sampleRate: Double = 44_100
  private var lengthFrames: Int64 = 0
  private var timeline = SegmentTimeline()
  private var generation = 0
  private var loopFrames: (a: Int64, b: Int64)?
  private var pausedFrame: Int64 = 0
  private var connectedFormat: AVAudioFormat?
  private var observers: [NSObjectProtocol] = []
  private var resumeAfterInterruption = false

  // AI 5-stem real-time mixing.
  private var stemCache: StemSeparatedTrackCache?
  private var stemMix = StemMixConfig()
  /// Next file frame to render into a stem buffer.
  private var stemCursor: Int64 = 0
  /// True while the player renders stem buffers (may lag `isStemMixActive`
  /// during a slider drag to avoid flip-flopping around 100%).
  private var stemPathEngaged = false
  /// Frames per scheduled stem buffer (~93 ms at 44.1 kHz) and buffers kept
  /// queued ahead of the render head (~0.75 s at 1x).
  static let stemChunkFrames: AVAudioFrameCount = 4096
  static let stemBuffersAhead = 8
  /// Last valid render position (fallback when the engine stopped itself).
  private var lastKnownFrame: Int64 = 0

  /// When true, a loop plays A→B once and then pauses at A, calling
  /// `onLoopEndPaused` instead of wrapping (used for the 4-beat count-in).
  public var stopAtLoopEnd = false
  /// Invoked on the main thread (`@MainActor`) when `stopAtLoopEnd` paused playback at B.
  public var onLoopEndPaused: (@MainActor () -> Void)?

  public private(set) var isPlaying = false
  public private(set) var currentURL: URL?

  /// Invoked on the main thread (`@MainActor`) at every B→A wrap.
  public var onLoopWrapped: (@MainActor () -> Void)?
  /// Invoked on the main thread (`@MainActor`) when playback reaches the end of the file.
  public var onPlaybackEnded: (@MainActor () -> Void)?
  /// Invoked on the main thread (`@MainActor`) when play/pause state changes externally
  /// (interruption, route change, or failed restart during graph reconfiguration).
  public var onPlayStateChanged: (@MainActor (Bool) -> Void)?

  private var eventObservers:
    [(token: PracticeAudioObserverToken, handler: @MainActor (PracticeAudioEvent) -> Void)] =
      []

  public init() {
    engine.attach(player)
    engine.attach(timePitch)
    engine.attach(backingMixer)
    timePitch.rate = 1
    timePitch.pitch = 0
    timePitch.overlap = 8
    // Bypass AUNewTimePitch at neutral 1.0x / 0st so its STFT overlap-add bursts never compete
    // with 64-frame real-time guitar DSP callbacks on the CoreAudio IO thread.
    timePitch.bypass = true
    backingMixer.outputVolume = 1.0
    installObservers()
  }

  deinit {
    for o in observers { NotificationCenter.default.removeObserver(o) }
  }

  // MARK: Event observers

  /// Registers a secondary observer of playback events (main thread). Primary `on…` callbacks stay
  /// owned by the playback controller; remove the observer with `removeEventObserver(_:)`.
  @discardableResult
  public func addEventObserver(_ handler: @escaping @MainActor (PracticeAudioEvent) -> Void)
    -> PracticeAudioObserverToken
  {
    let token = PracticeAudioObserverToken(id: UUID())
    eventObservers.append((token, handler))
    return token
  }

  public func removeEventObserver(_ token: PracticeAudioObserverToken) {
    eventObservers.removeAll { $0.token == token }
  }

  public var eventObserverCount: Int { eventObservers.count }

  /// Secondary observers first (snapshot: observers added or removed meanwhile are not affected by
  /// this event), then the primary callback.
  private func emit(_ event: PracticeAudioEvent) {
    for entry in eventObservers { entry.handler(event) }
    switch event {
    case .loopWrapped: onLoopWrapped?()
    case .loopEndPaused: onLoopEndPaused?()
    case .playbackEnded: onPlaybackEnded?()
    case .playStateChanged(let playing): onPlayStateChanged?(playing)
    }
  }

  /// Test hook: broadcasts `event` exactly like the render pipeline would.
  public func simulateEventForTesting(_ event: PracticeAudioEvent) { emit(event) }

  // MARK: Diagnostics (read-only)

  /// Current `AVAudioUnitTimePitch.pitch` in cents.
  public var pitchCents: Float { timePitch.pitch }
  /// Current `AVAudioUnitTimePitch.rate` (practice speed).
  public var timePitchRate: Float { timePitch.rate }
  /// True when `AVAudioUnitTimePitch` is bypassed (neutral 1.0x speed and 0 cents pitch).
  public var isTimePitchBypassed: Bool { timePitch.bypass }
  /// True when the underlying `AVAudioEngine` is currently running.
  public var isEngineRunning: Bool { engine.isRunning }
  /// True while the player node is currently rendering 5-stem mixed buffers.
  public var isStemPathEngaged: Bool { stemPathEngaged }
  /// Processing sample rate of the loaded backing file, if any.
  public var loadedFileSampleRate: Double? { file != nil ? sampleRate : nil }
  /// Installed loop region in ms (nil without a loop).
  public var loopRegionMs: ClosedRange<Int64>? {
    guard let l = loopFrames else { return nil }
    return FrameMath.ms(
      frames: l.a, sampleRate: sampleRate)...FrameMath.ms(
        frames: l.b, sampleRate: sampleRate)
  }
  /// True when separated stems are bound to the loaded file.
  public var hasStemCache: Bool { stemCache != nil }
  /// The live stem mix.
  public var currentStemMix: StemMixConfig { stemMix }

  /// Returns whether an `AVAudioSession.RouteChangeReason` raw value indicates a real hardware or
  /// format topology change that may require rebuilding the live guitar graph (false for
  /// self-triggered `.categoryChange` notifications).
  nonisolated public static func routeChangeRequiresRebuild(reasonRawValue: UInt) -> Bool {
    #if os(iOS)
      guard let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRawValue) else {
        return false
      }
      switch reason {
      case .newDeviceAvailable, .oldDeviceUnavailable, .override, .wakeFromSleep,
        .routeConfigurationChange:
        return true
      case .unknown, .categoryChange, .noSuitableRouteForCategory:
        return false
      @unknown default:
        return false
      }
    #else
      return false
    #endif
  }

  nonisolated public static func routeChangeReasonName(rawValue: UInt) -> String {
    #if os(iOS)
      guard let reason = AVAudioSession.RouteChangeReason(rawValue: rawValue) else {
        return "raw(\(rawValue))"
      }
      switch reason {
      case .unknown: return "unknown"
      case .newDeviceAvailable: return "newDeviceAvailable"
      case .oldDeviceUnavailable: return "oldDeviceUnavailable"
      case .categoryChange: return "categoryChange"
      case .override: return "override"
      case .wakeFromSleep: return "wakeFromSleep"
      case .noSuitableRouteForCategory: return "noSuitableRouteForCategory"
      case .routeConfigurationChange: return "routeConfigurationChange"
      @unknown default: return "other(\(rawValue))"
      }
    #else
      return "raw(\(rawValue))"
    #endif
  }

  /// Captures the current hardware audio session signature (`sampleRate`, `inputChannels`,
  /// `inputPortUID`, `outputPortUID`) for live-graph rebuild deduplication.
  public func currentSessionLiveSignature() -> LiveGraphSignature {
    #if os(iOS)
      let s = AVAudioSession.sharedInstance()
      let route = s.currentRoute
      return LiveGraphSignature(
        sampleRate: s.sampleRate > 1000 ? s.sampleRate : 48_000,
        inputChannels: max(1, Int(s.inputNumberOfChannels)),
        inputPortUID: route.inputs.first?.uid ?? "",
        outputPortUID: route.outputs.first?.uid ?? ""
      )
    #else
      return LiveGraphSignature(
        sampleRate: 48_000, inputChannels: 2, inputPortUID: "", outputPortUID: "")
    #endif
  }

  /// True when live monitoring should rebuild the `AVAudioEngine` graph (not in `.liveInput`,
  /// engine stopped, or hardware SR/channels/ports diverged from the active live graph).
  public func needsLiveGraphRebuildForCurrentSession() -> Bool {
    guard guitarGraphMode == .liveInput, engine.isRunning else { return true }
    guard let active = activeLiveSignature else { return true }
    let cur = currentSessionLiveSignature()
    return abs(cur.sampleRate - active.sampleRate) > 1.0
      || cur.inputChannels != active.inputChannels
      || cur.inputPortUID != active.inputPortUID
      || cur.outputPortUID != active.outputPortUID
  }

  /// Compact one-line summary of the active `AVAudioSession` & `AVAudioEngine` state for logs.
  public func audioSessionDiagnosticSummary() -> String {
    #if os(iOS)
      let s = AVAudioSession.sharedInstance()
      let inPort = s.currentRoute.inputs.first?.portName ?? "none"
      let outPort = s.currentRoute.outputs.first?.portName ?? "none"
      let ioMs = s.ioBufferDuration * 1000.0
      let ioFrames = Int((s.ioBufferDuration * s.sampleRate).rounded())
      let inLatMs = s.inputLatency * 1000.0
      let outLatMs = s.outputLatency * 1000.0
      return
        "cat=\(s.category.rawValue) mode=\(s.mode.rawValue) sr=\(Int(s.sampleRate)) ioBuf=\(String(format: "%.2f", ioMs))ms(\(ioFrames)f) inLat=\(String(format: "%.2f", inLatMs))ms outLat=\(String(format: "%.2f", outLatMs))ms inCh=\(s.inputNumberOfChannels) outCh=\(s.outputNumberOfChannels) in=\"\(inPort)\" out=\"\(outPort)\" engRun=\(engine.isRunning) guitar=\(guitarGraphMode.rawValue) tpBypass=\(timePitch.bypass) stems=\(stemPathEngaged)"
    #else
      return
        "engRun=\(engine.isRunning) guitar=\(guitarGraphMode.rawValue) tpBypass=\(timePitch.bypass) stems=\(stemPathEngaged)"
    #endif
  }

  // MARK: Audio session

  /// Configures the shared audio session for background playback (preserves `.playAndRecord` when
  /// live guitar monitoring is currently armed, reactivating it after interruptions).
  public static func activateSession() {
    #if os(iOS)
      let session = AVAudioSession.sharedInstance()
      if liveInputSessionActive {
        try? session.setActive(true)
        return
      }
      try? session.setCategory(.playback, mode: .default, options: [])
      try? session.setActive(true)
    #endif
  }

  /// Configures `.playAndRecord` + `.measurement` low-latency I/O for live USB guitar monitoring.
  public static func activateLiveGuitarSession(
    bufferFrames: Int = 64, allowSpeakerOverride: Bool = false
  ) throws {
    #if os(iOS)
      let session = AVAudioSession.sharedInstance()
      let opts: AVAudioSession.CategoryOptions = allowSpeakerOverride ? [.defaultToSpeaker] : []
      try session.setCategory(.playAndRecord, mode: .measurement, options: opts)
      try? session.setPreferredSampleRate(48_000)
      let clampedFrames = max(32, min(512, bufferFrames))
      try? session.setPreferredIOBufferDuration(Double(clampedFrames) / 48_000.0)
      try session.setActive(true)
      liveInputSessionActive = true
    #endif
  }

  /// Releases `.playAndRecord` back to casual `.playback` when guitar monitoring turns off.
  public static func deactivateLiveGuitarSession() {
    #if os(iOS)
      liveInputSessionActive = false
      let session = AVAudioSession.sharedInstance()
      try? session.setCategory(.playback, mode: .default, options: [])
      try? session.setActive(true)
    #endif
  }

  // MARK: Unified Guitar Amp Graph

  /// Engages the guitar amp DSP graph inside this shared `AVAudioEngine`.
  /// - `liveInput == true`: attaches `inputNode -> MiniPlayerGuitarAudioUnit -> mainMixerNode` with
  ///   `.playAndRecord (.measurement)` and `bufferFrames` hardware latency.
  /// - `liveInput == false`: attaches a pure `AVAudioSourceNode` (no microphone input needed) so
  ///   built-in DI riffs can be auditioned over any speaker or Bluetooth headphones.
  public func engageGuitarRig(
    ampEngine: MiniPlayerAmpEngine,
    liveInput: Bool,
    bufferFrames: Int = 64,
    allowSpeakerOverride: Bool = false,
    forceRebuild: Bool = false
  ) async throws {
    let targetMode: GuitarGraphMode = liveInput ? .liveInput : .offlineAudition
    if !forceRebuild, guitarGraphMode == targetMode, attachedAmpEngine === ampEngine,
      guitarBufferFrames == bufferFrames, guitarAllowSpeaker == allowSpeakerOverride,
      engine.isRunning
    {
      return
    }

    rigGeneration &+= 1
    let myGen = rigGeneration
    let previousMode = guitarGraphMode
    let wasPlaying = isPlaying
    let savedFrame = currentFrame
    let t0 = CFAbsoluteTimeGetCurrent()
    isReconfiguringGuitarRig = true
    defer {
      if myGen == rigGeneration { isReconfiguringGuitarRig = false }
    }
    VibeDiagnosticLog.shared.log(
      "AUDIO",
      "engageGuitarRig start target=\(targetMode.rawValue) prev=\(previousMode.rawValue) reqBuf=\(bufferFrames)f allowSpk=\(allowSpeakerOverride) force=\(forceRebuild) wasPlaying=\(wasPlaying) fileSR=\(file != nil ? Int(sampleRate) : 0)"
    )
    if wasPlaying { pause() }

    detachGuitarNodesInternal()
    engine.stop()

    attachedAmpEngine = ampEngine
    guitarBufferFrames = bufferFrames
    guitarAllowSpeaker = allowSpeakerOverride

    do {
      if liveInput {
        try Self.activateLiveGuitarSession(
          bufferFrames: bufferFrames, allowSpeakerOverride: allowSpeakerOverride)
        MiniPlayerAmpEngine.registerAudioUnitIfNeeded()
        let desc = MiniPlayerAmpEngine.audioUnitComponentDescription()
        let instantiator = audioUnitInstantiatorForTesting
        let unit: AVAudioUnit = try await withCheckedThrowingContinuation { cont in
          let complete: @Sendable (AVAudioUnit?, Error?) -> Void = { au, err in
            if let err {
              cont.resume(throwing: err)
            } else if let au {
              cont.resume(returning: au)
            } else {
              cont.resume(throwing: PracticeAudioEngineError.noFileLoaded)
            }
          }
          if let instantiator {
            instantiator(desc, complete)
          } else {
            AVAudioUnit.instantiate(with: desc, options: [], completionHandler: complete)
          }
        }
        // Discard stale instantiation if another engage/disengage superseded us while awaiting.
        guard myGen == rigGeneration else { return }

        _ = ampEngine.attach(to: unit)
        let hwInFmt = engine.inputNode.outputFormat(forBus: 0)
        let sr = hwInFmt.sampleRate > 1000 ? hwInFmt.sampleRate : 48_000
        let stereoFmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        ampEngine.prepare(withSampleRate: sr, maxBlockSize: 4096)
        engine.attach(unit)
        if hwInFmt.channelCount > 0 && hwInFmt.sampleRate > 1000 {
          engine.connect(engine.inputNode, to: unit, format: hwInFmt)
        }
        engine.connect(unit, to: engine.mainMixerNode, format: stereoFmt)
        guitarAudioUnit = unit
        guitarGraphMode = .liveInput
        activeLiveSignature = currentSessionLiveSignature()
        VibeDiagnosticLog.shared.log(
          "AUDIO",
          "engageGuitarRig liveNodes hwInSR=\(Int(hwInFmt.sampleRate)) hwInCh=\(hwInFmt.channelCount) interleaved=\(hwInFmt.isInterleaved) outSR=\(Int(engine.outputNode.outputFormat(forBus: 0).sampleRate))"
        )
      } else {
        if previousMode == .liveInput || Self.liveInputSessionActive {
          Self.deactivateLiveGuitarSession()
        }
        let outSR = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let sr = outSR > 1000 ? outSR : 48_000
        let stereoFmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        ampEngine.prepare(withSampleRate: sr, maxBlockSize: 4096)
        let renderBlock = ampEngine.makeOfflineAuditionRenderBlock()
        let srcNode = AVAudioSourceNode(format: stereoFmt, renderBlock: renderBlock)
        engine.attach(srcNode)
        engine.connect(srcNode, to: engine.mainMixerNode, format: stereoFmt)
        guitarSourceNode = srcNode
        guitarGraphMode = .offlineAudition
        activeLiveSignature = nil
      }

      // Reconnect backing path cleanly if a file is currently loaded.
      reconnectBackingGraphInternal()

      engine.prepare()
      try startAudioEngine()

      if wasPlaying {
        pausedFrame = savedFrame
        play()
        if !isPlaying { emit(.playStateChanged(false)) }
      }
      let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded())
      VibeDiagnosticLog.shared.log(
        "AUDIO",
        "engageGuitarRig done elapsedMs=\(elapsedMs) \(audioSessionDiagnosticSummary())"
      )
    } catch {
      VibeDiagnosticLog.shared.log(
        "AUDIO",
        "engageGuitarRig error=\(error.localizedDescription) \(audioSessionDiagnosticSummary())"
      )
      if myGen == rigGeneration {
        detachGuitarNodesInternal()
        engine.stop()
        if liveInput || Self.liveInputSessionActive {
          Self.deactivateLiveGuitarSession()
        }
        reconnectBackingGraphInternal()
        engine.prepare()
        if wasPlaying {
          pausedFrame = savedFrame
          play()
          if !isPlaying { emit(.playStateChanged(false)) }
        }
      }
      throw error
    }
  }

  /// Disengages the guitar DSP nodes and returns `AVAudioSession` to casual `.playback` when
  /// leaving `.liveInput` mode.
  public func disengageGuitarRig() {
    rigGeneration &+= 1
    let previousMode = guitarGraphMode
    guard previousMode != .inactive || guitarAudioUnit != nil || guitarSourceNode != nil else {
      return
    }
    let wasPlaying = isPlaying
    let savedFrame = currentFrame
    isReconfiguringGuitarRig = true
    defer { isReconfiguringGuitarRig = false }
    if wasPlaying { pause() }

    detachGuitarNodesInternal()
    engine.stop()
    if previousMode == .liveInput || Self.liveInputSessionActive {
      Self.deactivateLiveGuitarSession()
    }

    reconnectBackingGraphInternal()

    engine.prepare()
    if wasPlaying {
      pausedFrame = savedFrame
      play()
      if !isPlaying { emit(.playStateChanged(false)) }
    }
    VibeDiagnosticLog.shared.log(
      "AUDIO",
      "disengageGuitarRig prev=\(previousMode.rawValue) wasPlaying=\(wasPlaying) \(audioSessionDiagnosticSummary())"
    )
  }

  private func reconnectBackingGraphInternal() {
    guard let format = connectedFormat else { return }
    engine.disconnectNodeOutput(player)
    engine.disconnectNodeOutput(timePitch)
    engine.disconnectNodeOutput(backingMixer)
    engine.connect(player, to: timePitch, format: format)
    engine.connect(timePitch, to: backingMixer, format: format)
    engine.connect(backingMixer, to: engine.mainMixerNode, format: format)
  }

  private func detachGuitarNodesInternal() {
    if let au = guitarAudioUnit {
      engine.disconnectNodeInput(au)
      engine.disconnectNodeOutput(au)
      engine.detach(au)
      guitarAudioUnit = nil
    }
    if let src = guitarSourceNode {
      engine.disconnectNodeOutput(src)
      engine.detach(src)
      guitarSourceNode = nil
    }
    guitarGraphMode = .inactive
    activeLiveSignature = nil
  }

  // MARK: Loading

  /// Loads `url`. Video containers Core Audio cannot open directly (VP9 / AV1 MP4) play their
  /// stream-copied audio track (`PlayableAudioSource`).
  public func load(url: URL) throws {
    stopInternal()
    let f = try PlayableAudioSource.openAudioFile(url)
    file = f
    currentURL = url
    sampleRate = f.processingFormat.sampleRate
    lengthFrames = f.length
    pausedFrame = 0
    loopFrames = nil
    let format = f.processingFormat
    let formatChanged = (connectedFormat != format)
    if formatChanged {
      engine.disconnectNodeOutput(player)
      engine.disconnectNodeOutput(timePitch)
      engine.disconnectNodeOutput(backingMixer)
      engine.connect(player, to: timePitch, format: format)
      engine.connect(timePitch, to: backingMixer, format: format)
      engine.connect(backingMixer, to: engine.mainMixerNode, format: format)
      connectedFormat = format
    }
    if !engine.isRunning || formatChanged {
      engine.prepare()
    }
    VibeDiagnosticLog.shared.log(
      "AUDIO",
      "load fileSR=\(Int(sampleRate)) ch=\(format.channelCount) durMs=\(durationMs) fmtChanged=\(formatChanged) \(audioSessionDiagnosticSummary())"
    )
  }

  public func unload() {
    stopInternal()
    file = nil
    currentURL = nil
    lengthFrames = 0
    pausedFrame = 0
    stemCache = nil
    stemMix = StemMixConfig()
  }

  // MARK: AI 5-stem mixing

  /// True when playback renders the separated stems instead of the file.
  public var isStemMixActive: Bool { stemCache != nil && !stemMix.isUnity }

  /// Binds (or clears) the separated stems of the loaded file.
  public func bindStemCache(_ cache: StemSeparatedTrackCache?) {
    let wasActive = isStemMixActive
    stemCache = cache
    if wasActive != isStemMixActive { restartSchedulingFromPlayhead() }
  }

  /// Applies a new stem mix. Switching between the original file and the stem
  /// mix (or `immediate`, e.g. M / S toggles) reschedules from the playhead so
  /// the change is heard at once; slider drags only update the gains, which
  /// the next queued buffer (≤ ~0.3 s) picks up without clicks.
  public func updateStemMix(_ mix: StemMixConfig, immediate: Bool = true) {
    stemMix = mix
    let want = isStemMixActive
    if want != stemPathEngaged {
      // Hysteresis: while dragging back to 100% keep rendering stems.
      if !want && !immediate { return }
      restartSchedulingFromPlayhead()
    } else if immediate && want {
      restartSchedulingFromPlayhead()
    }
  }

  private func restartSchedulingFromPlayhead() {
    guard isPlaying else { return }
    let f = currentFrame
    generation += 1
    player.stop()
    reschedule(from: f)
    playPlayerNodeIfEngineRunning()
  }

  // MARK: PracticePlaybackPort

  public var durationMs: Int64 { FrameMath.ms(frames: lengthFrames, sampleRate: sampleRate) }

  public var currentPositionMs: Int64 { FrameMath.ms(frames: currentFrame, sampleRate: sampleRate) }

  private func startAudioEngine() throws {
    if let starter = engineStarterForTesting {
      try starter(engine)
    } else {
      try engine.start()
    }
  }

  private func playPlayerNodeIfEngineRunning() {
    if engine.isRunning { player.play() }
  }

  public func play() {
    guard file != nil, !isPlaying else { return }
    Self.activateSession()
    if !engine.isRunning {
      do {
        try startAudioEngine()
      } catch {
        VibeDiagnosticLog.shared.log(
          "AUDIO",
          "engine.start failed on play error=\(error.localizedDescription) \(audioSessionDiagnosticSummary())"
        )
        return
      }
    }
    if pausedFrame >= lengthFrames && loopFrames == nil { pausedFrame = 0 }
    reschedule(from: pausedFrame)
    playPlayerNodeIfEngineRunning()
    isPlaying = true
    VibeDiagnosticLog.shared.log(
      "AUDIO",
      "play start frame=\(pausedFrame) fileSR=\(Int(sampleRate)) \(audioSessionDiagnosticSummary())"
    )
  }

  public func pause() {
    guard isPlaying else { return }
    pausedFrame = currentFrame
    generation += 1
    player.stop()
    isPlaying = false
  }

  public func seek(toMs ms: Int64) {
    let target = min(
      max(0, FrameMath.frames(ms: ms, sampleRate: sampleRate)), max(0, lengthFrames - 1))
    let wasPlaying = isPlaying
    generation += 1
    player.stop()
    pausedFrame = target
    if wasPlaying {
      reschedule(from: target)
      playPlayerNodeIfEngineRunning()
    }
  }

  public func applyPlaybackParameters(speed: Double, pitchSemitones: Double) {
    let clampedRate = Float(PracticeMath.clampSpeed(speed))
    let cents = PracticeMath.pitchCents(semitones: pitchSemitones)
    let wantBypass = abs(clampedRate - 1.0) < 0.0005 && abs(cents) < 0.5
    let bypassChanged = (timePitch.bypass != wantBypass)
    timePitch.rate = clampedRate
    timePitch.pitch = cents
    if bypassChanged {
      timePitch.bypass = wantBypass
      VibeDiagnosticLog.shared.log(
        "AUDIO",
        "timePitch bypass=\(wantBypass) rate=\(String(format: "%.3f", clampedRate)) pitchCents=\(String(format: "%.1f", cents))"
      )
    }
  }

  public func configureLoop(_ region: ClosedRange<Int64>?) {
    let newLoop: (a: Int64, b: Int64)? = region.map { r in
      let a = min(max(0, FrameMath.frames(ms: r.lowerBound, sampleRate: sampleRate)), lengthFrames)
      let b = min(
        max(a + 1, FrameMath.frames(ms: r.upperBound, sampleRate: sampleRate)), lengthFrames)
      return (a, b)
    }
    let changed = newLoop?.a != loopFrames?.a || newLoop?.b != loopFrames?.b
    guard changed else { return }
    loopFrames = newLoop
    if isPlaying {
      let f = currentFrame
      generation += 1
      player.stop()
      reschedule(from: f)
      playPlayerNodeIfEngineRunning()
    }
  }

  // MARK: Position

  private var currentFrame: Int64 {
    guard isPlaying else { return pausedFrame }
    guard let nodeTime = player.lastRenderTime, nodeTime.isSampleTimeValid,
      let playerTime = player.playerTime(forNodeTime: nodeTime),
      let f = timeline.filePosition(forPlayerSample: playerTime.sampleTime)
    else { return lastKnownFrame }
    lastKnownFrame = f
    return f
  }

  // MARK: Scheduling

  private func reschedule(from frame: Int64) {
    guard let file else { return }
    timeline = SegmentTimeline()
    let gen = generation
    lastKnownFrame = frame
    stemPathEngaged = isStemMixActive
    if stemPathEngaged {
      var start = min(max(0, frame), lengthFrames)
      if let loop = loopFrames, loop.b > loop.a, start < loop.a || start >= loop.b {
        start = loop.a
      }
      stemCursor = start
      for _ in 0..<Self.stemBuffersAhead { scheduleNextStemBuffer(generation: gen) }
      return
    }
    if let loop = loopFrames, loop.b > loop.a {
      var start = frame
      if start < loop.a || start >= loop.b { start = loop.a }
      schedule(file, start: start, count: loop.b - start, generation: gen, looping: true)
      if !stopAtLoopEnd {
        schedule(file, start: loop.a, count: loop.b - loop.a, generation: gen, looping: true)
        schedule(file, start: loop.a, count: loop.b - loop.a, generation: gen, looping: true)
      }
    } else {
      let start = min(max(0, frame), lengthFrames)
      schedule(file, start: start, count: lengthFrames - start, generation: gen, looping: false)
    }
  }

  private func schedule(
    _ file: AVAudioFile, start: Int64, count: Int64, generation gen: Int, looping: Bool
  ) {
    guard count > 0 else {
      if !looping {
        DispatchQueue.main.async { [weak self] in
          MainActor.assumeIsolated { self?.handleEnded(generation: gen) }
        }
      }
      return
    }
    timeline.append(startFrame: start, frameCount: count)
    player.scheduleSegment(
      file, startingFrame: AVAudioFramePosition(start), frameCount: AVAudioFrameCount(count),
      at: nil, completionCallbackType: .dataPlayedBack
    ) { [weak self] _ in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, self.generation == gen else { return }
          if looping {
            self.handleLoopSegmentFinished(generation: gen)
          } else {
            self.handleEnded(generation: gen)
          }
        }
      }
    }
  }

  /// Renders the next chunk of the 5-stem mix (file frame domain, linear
  /// resampling from the 44.1 kHz cache) and schedules it, wrapping at B.
  private func scheduleNextStemBuffer(generation gen: Int) {
    guard let cache = stemCache, let format = connectedFormat else { return }
    var endLimit = lengthFrames
    var looping = false
    if let loop = loopFrames, loop.b > loop.a {
      looping = true
      // Count-in mode: stop queueing at B; the end-of-loop pause re-arms.
      if stopAtLoopEnd, stemCursor >= loop.b { return }
      if stemCursor >= loop.b || stemCursor < loop.a { stemCursor = loop.a }
      endLimit = loop.b
    }
    let remaining = endLimit - stemCursor
    guard remaining > 0 else {
      if !looping, timeline.segments.isEmpty {
        DispatchQueue.main.async { [weak self] in
          MainActor.assumeIsolated { self?.handleEnded(generation: gen) }
        }
      }
      return
    }
    let n = AVAudioFrameCount(min(Int64(Self.stemChunkFrames), remaining))
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n),
      let channels = buffer.floatChannelData
    else { return }
    buffer.frameLength = n
    let step = Double(cache.sampleRate) / max(1, sampleRate)
    let gains = stemMix.effectiveGains
    let channelCount = Int(format.channelCount)
    let start = stemCursor
    let mixT0 = CFAbsoluteTimeGetCurrent()
    if channelCount >= 2 {
      cache.mixFramesToFloatStereo(
        startCursor: Double(start) * step, step: step, frameCount: Int(n), gains: gains,
        outLeft: channels[0], outRight: channels[1])
      for ch in 2..<max(2, channelCount) { channels[ch].update(repeating: 0, count: Int(n)) }
    } else {
      let right = UnsafeMutablePointer<Float>.allocate(capacity: Int(n))
      defer { right.deallocate() }
      cache.mixFramesToFloatStereo(
        startCursor: Double(start) * step, step: step, frameCount: Int(n), gains: gains,
        outLeft: channels[0], outRight: right)
      for i in 0..<Int(n) { channels[0][i] = 0.5 * (channels[0][i] + right[i]) }
    }
    let mixElapsedMs = (CFAbsoluteTimeGetCurrent() - mixT0) * 1000.0
    if mixElapsedMs >= 6.0 {
      let now = CFAbsoluteTimeGetCurrent()
      if now - lastSlowStemMixLogTime >= 2.0 {
        lastSlowStemMixLogTime = now
        VibeDiagnosticLog.shared.log(
          "AUDIO",
          "slowStemMix elapsedMs=\(String(format: "%.2f", mixElapsedMs)) frames=\(n) step=\(String(format: "%.4f", step))"
        )
      }
    }
    stemCursor = start + Int64(n)
    let endsAtB = looping && stemCursor >= endLimit
    let endsFile = !looping && stemCursor >= lengthFrames
    timeline.append(startFrame: start, frameCount: Int64(n))
    player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) {
      [weak self] _ in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, self.generation == gen else { return }
          self.timeline.dropFirst()
          if endsFile {
            self.handleEnded(generation: gen)
            return
          }
          if endsAtB, self.stopAtLoopEnd {
            self.pauseAtLoopEnd()
            return
          }
          self.scheduleNextStemBuffer(generation: gen)
          if endsAtB { self.emit(.loopWrapped) }
        }
      }
    }
  }

  /// Count-in mode: B reached → stop, park at A and let the controller count in.
  private func pauseAtLoopEnd() {
    generation += 1
    player.stop()
    isPlaying = false
    pausedFrame = loopFrames?.a ?? 0
    lastKnownFrame = pausedFrame
    emit(.loopEndPaused)
  }

  private func handleLoopSegmentFinished(generation gen: Int) {
    guard let file, let loop = loopFrames else { return }
    if stopAtLoopEnd {
      pauseAtLoopEnd()
      return
    }
    timeline.dropFirst()
    // Keep two loop iterations queued ahead of the render head.
    schedule(file, start: loop.a, count: loop.b - loop.a, generation: gen, looping: true)
    emit(.loopWrapped)
  }

  private func handleEnded(generation gen: Int) {
    guard gen == generation, isPlaying else { return }
    generation += 1
    player.stop()
    isPlaying = false
    pausedFrame = lengthFrames
    emit(.playbackEnded)
  }

  private func stopInternal() {
    generation += 1
    player.stop()
    isPlaying = false
    timeline = SegmentTimeline()
  }

  // MARK: Interruptions & route changes

  private func installObservers() {
    let nc = NotificationCenter.default
    observers.append(
      nc.addObserver(
        forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          if self.isReconfiguringGuitarRig {
            VibeDiagnosticLog.shared.log(
              "AUDIO",
              "configChange ignored=reconfiguring \(self.audioSessionDiagnosticSummary())"
            )
            return
          }
          VibeDiagnosticLog.shared.log(
            "AUDIO",
            "configChange wasPlaying=\(self.isPlaying) \(self.audioSessionDiagnosticSummary())"
          )
          // When live guitar monitoring is active and a controller observer is wired, let
          // `GuitarRigController` perform a single clean rebuild instead of double-restarting.
          if self.guitarGraphMode == .liveInput, let handler = self.onAudioRouteChanged {
            handler(
              AudioRouteEvent(
                kind: .engineConfigurationChange,
                reasonName: "AVAudioEngineConfigurationChange",
                requiresLiveGraphRebuild: true))
            return
          }
          // Engine stopped itself (e.g. sample-rate change or USB interface plug/unplug): restart.
          let wasPlaying = self.isPlaying
          if wasPlaying { self.pause() }
          self.engine.prepare()
          if wasPlaying {
            self.play()
          } else if self.guitarGraphMode == .offlineAudition {
            try? self.engine.start()
          }
          self.onAudioRouteChanged?(
            AudioRouteEvent(
              kind: .engineConfigurationChange,
              reasonName: "AVAudioEngineConfigurationChange",
              requiresLiveGraphRebuild: true))
        }
      })
    #if os(iOS)
      observers.append(
        nc.addObserver(
          forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
          MainActor.assumeIsolated {
            guard let self, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw)
            else { return }
            switch type {
            case .began:
              VibeDiagnosticLog.shared.log(
                "AUDIO",
                "interruption began wasPlaying=\(self.isPlaying) \(self.audioSessionDiagnosticSummary())"
              )
              self.resumeAfterInterruption = self.isPlaying
              if self.isPlaying {
                self.pause()
                self.emit(.playStateChanged(false))
              }
            case .ended:
              let optRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
              let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(
                .shouldResume)
              VibeDiagnosticLog.shared.log(
                "AUDIO",
                "interruption ended shouldResume=\(shouldResume) resumeWasPlaying=\(self.resumeAfterInterruption) \(self.audioSessionDiagnosticSummary())"
              )
              if Self.liveInputSessionActive {
                try? AVAudioSession.sharedInstance().setActive(true)
              }
              if self.resumeAfterInterruption && shouldResume {
                self.play()
                if self.isPlaying {
                  self.emit(.playStateChanged(true))
                }
              } else if self.guitarGraphMode != .inactive {
                self.engine.prepare()
                try? self.engine.start()
                self.onAudioRouteChanged?(
                  AudioRouteEvent(
                    kind: .interruptionEnded,
                    reasonName: "interruptionEnded",
                    requiresLiveGraphRebuild: self.needsLiveGraphRebuildForCurrentSession()))
              }
              self.resumeAfterInterruption = false
            @unknown default:
              break
            }
          }
        })
      observers.append(
        nc.addObserver(
          forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
          MainActor.assumeIsolated {
            guard let self else { return }
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            let reasonName = Self.routeChangeReasonName(rawValue: raw)
            let shouldRebuild =
              !self.isReconfiguringGuitarRig
              && Self.routeChangeRequiresRebuild(reasonRawValue: raw)
            VibeDiagnosticLog.shared.log(
              "AUDIO",
              "routeChange reason=\(reasonName) rebuild=\(shouldRebuild) reconfig=\(self.isReconfiguringGuitarRig) \(self.audioSessionDiagnosticSummary())"
            )
            if !self.isReconfiguringGuitarRig {
              self.onAudioRouteChanged?(
                AudioRouteEvent(
                  kind: .routeChange,
                  reasonName: reasonName,
                  requiresLiveGraphRebuild: shouldRebuild))
            }
            guard AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
            else { return }
            // Headphones unplugged: pause like every well-behaved player.
            if self.isPlaying {
              self.pause()
              self.emit(.playStateChanged(false))
            }
          }
        })
      observers.append(
        nc.addObserver(
          forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated {
            guard let self else { return }
            VibeDiagnosticLog.shared.log(
              "AUDIO",
              "mediaServicesWereReset \(self.audioSessionDiagnosticSummary())"
            )
            self.onAudioRouteChanged?(
              AudioRouteEvent(
                kind: .mediaServicesReset,
                reasonName: "mediaServicesWereReset",
                requiresLiveGraphRebuild: true))
          }
        })
    #endif
  }
}

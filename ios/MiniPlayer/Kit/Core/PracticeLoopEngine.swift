// Practice Mode math helpers and the A-B loop / practice-preset state machine.
//
// `PracticeLoopEngine` is UI- and AVFoundation-agnostic: it drives any
// `PracticePlaybackPort` (the AVAudioEngine audio pipeline or the AVPlayer
// video surface) and is fully unit tested with a fake port.

import Foundation

public enum PracticeMath {
  public static let minSpeed = 0.25
  public static let maxSpeed = 2.5
  public static let speedStep = 0.05
  public static let minPitch = -12.0
  public static let maxPitch = 12.0
  /// Smallest A-B span accepted (ms).
  public static let minLoopSpanMs: Int64 = 200
  /// Fine nudge step for A/B markers (ms).
  public static let nudgeStepMs: Int64 = 500

  /// Clamps and snaps the speed to 0.01 resolution.
  public static func clampSpeed(_ s: Double) -> Double {
    guard s.isFinite else { return 1.0 }
    let clamped = min(max(s, minSpeed), maxSpeed)
    return (clamped * 100).rounded() / 100
  }

  /// Clamps the pitch shift to ±12 semitones at 0.01 st (1 cent) resolution so
  /// fine cent-level offsets survive persistence.
  public static func clampPitch(_ p: Double) -> Double {
    guard p.isFinite else { return 0 }
    let clamped = min(max(p, minPitch), maxPitch)
    return (clamped * 100).rounded() / 100
  }

  /// `AVAudioUnitTimePitch.pitch` is expressed in cents.
  public static func pitchCents(semitones: Double) -> Float {
    Float(clampPitch(semitones) * 100)
  }

  /// Orders, clamps and validates loop markers against the media duration.
  /// Returns nil when the span is shorter than `minLoopSpanMs`.
  public static func normalizeLoopPoints(_ a: Int64, _ b: Int64, durationMs: Int64) -> (
    Int64, Int64
  )? {
    var lo = min(a, b)
    var hi = max(a, b)
    lo = max(0, lo)
    if durationMs > 0 {
      hi = min(hi, durationMs)
      lo = min(lo, durationMs)
    }
    guard hi - lo >= minLoopSpanMs else { return nil }
    return (lo, hi)
  }

  /// Formats milliseconds as `m:ss.t` (e.g. `1:05.3`).
  public static func formatTimestamp(_ ms: Int64) -> String {
    let clamped = max(0, ms)
    let tenths = (clamped / 100) % 10
    let totalSeconds = clamped / 1000
    return String(format: "%d:%02d.%d", totalSeconds / 60, totalSeconds % 60, tenths)
  }

  /// Formats milliseconds as `m:ss`.
  public static func formatDuration(_ ms: Int64) -> String {
    let s = max(0, ms) / 1000
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
  }

  /// Number of bars spanned by the loop for a given BPM and beats per bar.
  public static func barsInLoop(spanMs: Int64, bpm: Double, beatsPerBar: Int = 4) -> Double? {
    guard bpm > 0, beatsPerBar > 0, spanMs > 0 else { return nil }
    let barMs = 60_000.0 / bpm * Double(beatsPerBar)
    return Double(spanMs) / barMs
  }
}

/// Abstract playback backend driven by the practice engine.
@MainActor
public protocol PracticePlaybackPort: AnyObject {
  var currentPositionMs: Int64 { get }
  var durationMs: Int64 { get }
  var isPlaying: Bool { get }
  func seek(toMs: Int64)
  func applyPlaybackParameters(speed: Double, pitchSemitones: Double)
  /// Installs (or removes, when nil) a gapless loop region. The port must call
  /// `PracticeLoopEngine.loopDidWrap()` each time playback wraps from B to A.
  func configureLoop(_ region: ClosedRange<Int64>?)
  func play()
  func pause()
}

public enum LoopPhase: String, Codable, Sendable {
  case idle  // No markers.
  case pointASet  // A set, waiting for B.
  case looping  // A-B active.
  case suspended  // Markers kept, loop disabled.
}

/// Observable state of the practice engine.
public struct PracticeState: Equatable, Sendable {
  public var trackID: String?
  public var preset: PracticePreset
  public var completedLoops: Int
  public var targetReached: Bool
  /// Ephemeral loop region installed by Practice Mode's 3-way loop mode (`.section` / `.track`).
  public var activeLoopRange: ClosedRange<Int64>?

  public init(
    trackID: String? = nil, preset: PracticePreset = .neutral, completedLoops: Int = 0,
    targetReached: Bool = false, activeLoopRange: ClosedRange<Int64>? = nil
  ) {
    self.trackID = trackID
    self.preset = preset
    self.completedLoops = completedLoops
    self.targetReached = targetReached
    self.activeLoopRange = activeLoopRange
  }

  public var phase: LoopPhase {
    switch (preset.loopAMs, preset.loopBMs) {
    case (nil, _): return .idle
    case (.some, nil): return .pointASet
    case (.some, .some): return preset.loopEnabled ? .looping : .suspended
    }
  }

  /// Effective loop region installed on the playback port (Practice Mode section/track loop or
  /// legacy A-B loop).
  public var effectiveLoopRange: ClosedRange<Int64>? {
    activeLoopRange ?? (phase == .looping ? preset.loopRange : nil)
  }

  /// True when any playback loop (section, track, or legacy A-B) is actively armed.
  public var isLoopActive: Bool {
    activeLoopRange != nil || phase == .looping
  }
}

/// A-B loop + speed/pitch + loop counter state machine.
@MainActor
public final class PracticeLoopEngine {
  public private(set) var state = PracticeState() {
    didSet {
      if state != oldValue { onStateChange?(state) }
    }
  }

  public weak var port: PracticePlaybackPort?
  /// Called on every state change (UI binding).
  public var onStateChange: ((PracticeState) -> Void)?
  /// Called when the preset changes and should be persisted.
  public var onPresetPersist: ((String, PracticePreset) -> Void)?

  public init(port: PracticePlaybackPort? = nil) {
    self.port = port
  }

  // MARK: Binding

  /// Binds a new track with its saved preset (from the track, or from the practice playlist item).
  /// Applies speed/pitch and loop immediately. Pass `ignoreLegacyABLoop: true` in Practice Mode UI
  /// so pre-v1.3.2 A-B markers do not hijack playback (looping is driven by
  /// `applyPracticeLoop(mode:region:persist:)` instead).
  public func bind(trackID: String, preset: PracticePreset?, ignoreLegacyABLoop: Bool = false) {
    var p = preset ?? .neutral
    p.speed = PracticeMath.clampSpeed(p.speed)
    p.pitchSemitones = PracticeMath.clampPitch(p.pitchSemitones)
    if ignoreLegacyABLoop {
      p.loopAMs = nil
      p.loopBMs = nil
      p.loopEnabled = false
    } else if let a = p.loopAMs, let b = p.loopBMs {
      if let (na, nb) = PracticeMath.normalizeLoopPoints(a, b, durationMs: port?.durationMs ?? 0) {
        p.loopAMs = na
        p.loopBMs = nb
      } else {
        p.loopAMs = nil
        p.loopBMs = nil
        p.loopEnabled = false
      }
    } else if p.loopBMs != nil {
      p.loopBMs = nil
    }
    if p.loopBMs == nil { p.loopEnabled = false }
    state = PracticeState(
      trackID: trackID, preset: p, completedLoops: 0, targetReached: false, activeLoopRange: nil)
    applyParameters()
    syncLoopToPort()
    if !ignoreLegacyABLoop, let a = p.loopAMs, p.loopEnabled { port?.seek(toMs: a) }
  }

  /// Applies Practice Mode's 3-way loop mode (`.off` / `.track` / `.section`) and installs the
  /// resolved loop region (`nil` for `.off`, `0...durationMs` for `.track`, or the active section
  /// range for `.section`) onto the playback port.
  public func applyPracticeLoop(
    mode: PracticeLoopMode,
    region: ClosedRange<Int64>?,
    persist: Bool = true
  ) {
    let normalized: ClosedRange<Int64>? = {
      guard mode != .off, let r = region,
        let (lo, hi) = PracticeMath.normalizeLoopPoints(
          r.lowerBound, r.upperBound, durationMs: port?.durationMs ?? 0)
      else { return nil }
      return lo...hi
    }()
    let regionChanged = state.activeLoopRange != normalized
    let modeChanged = state.preset.practiceLoopMode != mode
    if modeChanged || regionChanged {
      var next = state
      let beforePreset = next.preset
      next.preset.practiceLoopMode = mode
      next.activeLoopRange = normalized
      if regionChanged {
        next.completedLoops = 0
        next.targetReached = false
      }
      state = next
      if persist, next.preset != beforePreset, let id = next.trackID {
        onPresetPersist?(id, next.preset)
      }
    }
    port?.configureLoop(normalized)
  }

  public var preset: PracticePreset { state.preset }

  // MARK: Speed & pitch

  public func setSpeed(_ speed: Double) {
    mutate { $0.preset.speed = PracticeMath.clampSpeed(speed) }
    applyParameters()
  }

  public func stepSpeed(by delta: Double) { setSpeed(state.preset.speed + delta) }
  public func resetSpeed() { setSpeed(1.0) }

  public func setPitch(_ semitones: Double) {
    mutate { $0.preset.pitchSemitones = PracticeMath.clampPitch(semitones) }
    applyParameters()
  }

  public func stepPitch(by delta: Double) { setPitch(state.preset.pitchSemitones + delta) }
  public func resetPitch() { setPitch(0) }

  // MARK: A-B loop

  /// Sets marker A (defaults to the current position). Clears B when the new A
  /// is not before it.
  public func setA(atMs: Int64? = nil) {
    let a = max(0, atMs ?? port?.currentPositionMs ?? 0)
    mutate { s in
      s.preset.loopAMs = a
      if let b = s.preset.loopBMs, b - a < PracticeMath.minLoopSpanMs {
        s.preset.loopBMs = nil
        s.preset.loopEnabled = false
      }
      s.completedLoops = 0
      s.targetReached = false
    }
    syncLoopToPort()
  }

  /// Sets marker B (defaults to the current position) and activates the loop.
  /// When A is missing, A defaults to 0. Markers are re-ordered if needed.
  @discardableResult
  public func setB(atMs: Int64? = nil) -> Bool {
    let b = atMs ?? port?.currentPositionMs ?? 0
    let a = state.preset.loopAMs ?? 0
    guard
      let (na, nb) = PracticeMath.normalizeLoopPoints(a, b, durationMs: port?.durationMs ?? 0)
    else { return false }
    mutate { s in
      s.preset.loopAMs = na
      s.preset.loopBMs = nb
      s.preset.loopEnabled = true
      s.completedLoops = 0
      s.targetReached = false
    }
    syncLoopToPort()
    if let pos = port?.currentPositionMs, pos < na || pos >= nb { port?.seek(toMs: na) }
    return true
  }

  /// Sets both markers at once (waveform drag / bookmark / Web Studio).
  @discardableResult
  public func setLoop(aMs: Int64, bMs: Int64, enabled: Bool = true) -> Bool {
    guard
      let (na, nb) = PracticeMath.normalizeLoopPoints(aMs, bMs, durationMs: port?.durationMs ?? 0)
    else { return false }
    mutate { s in
      s.preset.loopAMs = na
      s.preset.loopBMs = nb
      s.preset.loopEnabled = enabled
      s.completedLoops = 0
      s.targetReached = false
    }
    syncLoopToPort()
    return true
  }

  public func clearLoop() {
    mutate { s in
      s.preset.loopAMs = nil
      s.preset.loopBMs = nil
      s.preset.loopEnabled = false
      s.completedLoops = 0
      s.targetReached = false
    }
    syncLoopToPort()
  }

  /// Non-destructive loop suspend / resume (markers are kept).
  public func toggleLoopEnabled() {
    guard state.preset.loopAMs != nil, state.preset.loopBMs != nil else { return }
    mutate { s in
      s.preset.loopEnabled.toggle()
      s.targetReached = false
      if s.preset.loopEnabled { s.completedLoops = 0 }
    }
    syncLoopToPort()
    if state.preset.loopEnabled, let r = state.preset.loopRange, let pos = port?.currentPositionMs,
      !r.contains(pos)
    {
      port?.seek(toMs: r.lowerBound)
    }
  }

  /// Fine-nudges marker A by `deltaMs`, keeping at least `minLoopSpanMs` to B.
  public func nudgeA(by deltaMs: Int64) {
    guard let a = state.preset.loopAMs else { return }
    let duration = port?.durationMs ?? 0
    var maxA = duration > 0 ? duration : Int64.max
    if let b = state.preset.loopBMs { maxA = max(0, b - PracticeMath.minLoopSpanMs) }
    let next = min(max(0, a + deltaMs), maxA)
    mutate { $0.preset.loopAMs = next }
    syncLoopToPort()
  }

  /// Fine-nudges marker B by `deltaMs`, keeping at least `minLoopSpanMs` after A.
  public func nudgeB(by deltaMs: Int64) {
    guard let a = state.preset.loopAMs, let b = state.preset.loopBMs else { return }
    let duration = port?.durationMs ?? 0
    let maxB = duration > 0 ? duration : Int64.max
    let minB = a + PracticeMath.minLoopSpanMs
    let next = min(max(minB, b + deltaMs), maxB)
    mutate { $0.preset.loopBMs = next }
    syncLoopToPort()
  }

  /// Sets (or clears) the first-downbeat position used for bar ticks and
  /// bar snapping (第1拍 calibration).
  public func setDownbeatOffset(_ ms: Int64?) {
    mutate { $0.preset.downbeatOffsetMs = ms.map { max(0, $0) } }
  }

  /// Binds (or unbinds) a guitar TonePreset ID to the active track's PracticePreset.
  public func setTonePresetID(_ id: UUID?) {
    mutate { $0.preset.tonePresetID = id }
  }

  /// Moves marker A only (drag handle); keeps at least `minLoopSpanMs` to B.
  public func moveA(toMs ms: Int64) {
    guard state.preset.loopAMs != nil else { return }
    nudgeA(by: ms - (state.preset.loopAMs ?? 0))
  }

  /// Moves marker B only (drag handle); keeps at least `minLoopSpanMs` after A.
  public func moveB(toMs ms: Int64) {
    guard let b = state.preset.loopBMs else { return }
    nudgeB(by: ms - b)
  }

  /// Number of loop repetitions after which playback pauses (0 = endless).
  public func setTargetRepeats(_ n: Int) {
    mutate { s in
      s.preset.targetRepeats = max(0, min(n, 999))
      s.targetReached = false
    }
  }

  /// Jumps back to A (or 0 when no loop).
  public func restartFromA() {
    let target = state.preset.loopAMs ?? 0
    port?.seek(toMs: target)
    mutate { $0.targetReached = false }
  }

  /// Called by the port every time playback wraps from loop end back to loop start.
  public func loopDidWrap() {
    guard state.isLoopActive else { return }
    let target = state.preset.targetRepeats
    // After a target was reached and the user resumed, start a fresh round.
    let count = (state.targetReached ? 0 : state.completedLoops) + 1
    let reached = target > 0 && count >= target
    var next = state
    next.completedLoops = count
    next.targetReached = reached
    state = next
    if reached { port?.pause() }
  }

  /// Fallback for ports without native loop scheduling (e.g. polling): wraps to loop start when the
  /// position has crossed loop end. Returns true when a wrap happened.
  @discardableResult
  public func handlePositionTick(_ positionMs: Int64) -> Bool {
    guard state.isLoopActive, let r = state.effectiveLoopRange else { return false }
    guard positionMs >= r.upperBound else { return false }
    port?.seek(toMs: r.lowerBound)
    loopDidWrap()
    return true
  }

  // MARK: Bookmarks

  /// Creates a bookmark from the current loop (or the current position).
  public func makeBookmark(label: String) -> PracticeBookmark? {
    guard let trackID = state.trackID else { return nil }
    let a = state.preset.loopAMs ?? port?.currentPositionMs ?? 0
    let name = label.nonBlank ?? "Cue \(PracticeMath.formatTimestamp(a))"
    return PracticeBookmark(trackID: trackID, label: name, aMs: a, bMs: state.preset.loopBMs)
  }

  /// Activates a bookmark: loop when it has a B marker, otherwise just seek.
  public func activate(_ bookmark: PracticeBookmark) {
    if let b = bookmark.bMs, setLoop(aMs: bookmark.aMs, bMs: b, enabled: true) {
      port?.seek(toMs: min(bookmark.aMs, b))
    } else {
      port?.seek(toMs: bookmark.aMs)
    }
  }

  // MARK: Private

  private func mutate(_ body: (inout PracticeState) -> Void) {
    var s = state
    let before = s.preset
    body(&s)
    state = s
    if s.preset != before, let id = s.trackID { onPresetPersist?(id, s.preset) }
  }

  private func applyParameters() {
    port?.applyPlaybackParameters(
      speed: state.preset.speed, pitchSemitones: state.preset.pitchSemitones)
  }

  private func syncLoopToPort() {
    port?.configureLoop(state.effectiveLoopRange)
  }
}

/// Tap-tempo BPM estimator (fallback when acoustic detection is unsure).
public struct TapTempo: Sendable {
  public private(set) var taps: [TimeInterval] = []
  public var maxTaps = 9
  /// Gap after which the tap sequence restarts.
  public var resetInterval: TimeInterval = 2.0

  public init() {}

  /// Registers a tap at `time` (seconds, monotonic). Returns the current BPM
  /// estimate once at least two taps exist.
  public mutating func tap(at time: TimeInterval) -> Double? {
    if let last = taps.last, time - last > resetInterval || time <= last { taps.removeAll() }
    taps.append(time)
    if taps.count > maxTaps { taps.removeFirst(taps.count - maxTaps) }
    return bpm
  }

  public mutating func reset() { taps.removeAll() }

  /// Median-interval BPM rounded to 0.1.
  public var bpm: Double? {
    guard taps.count >= 2 else { return nil }
    var intervals: [Double] = []
    for i in 1..<taps.count { intervals.append(taps[i] - taps[i - 1]) }
    intervals.sort()
    let mid = intervals.count / 2
    let median =
      intervals.count % 2 == 0 ? (intervals[mid - 1] + intervals[mid]) / 2 : intervals[mid]
    guard median > 0 else { return nil }
    return (60.0 / median * 10).rounded() / 10
  }
}

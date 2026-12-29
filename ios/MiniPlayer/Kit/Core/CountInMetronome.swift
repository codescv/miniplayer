// Pre-roll count-in: plays N synthesized woodblock clicks (accent on beat 1)
// at the track tempo through a private AVAudioEngine, then fires a completion
// on the main queue so playback can start exactly on the next downbeat.

import AVFoundation
import Foundation

public final class CountInMetronome {
  public static let defaultBpm = 100.0
  static let sampleRate = 44_100.0

  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var completion: (() -> Void)?
  private var workItem: DispatchWorkItem?
  /// Incremented on every start/cancel so stale callbacks are dropped.
  private var generation = 0

  public init() {}

  deinit {
    workItem?.cancel()
    player?.stop()
    engine?.stop()
  }

  public var isRunning: Bool { completion != nil }

  /// Plays `beats` clicks at `bpm` (default 100 when nil/invalid), then calls
  /// `completion` on main. Calling `start` again cancels the previous run.
  public func start(beats: Int, bpm: Double?, completion: @escaping () -> Void) {
    cancel()
    let count = max(0, beats)
    var tempo = bpm ?? Self.defaultBpm
    if !tempo.isFinite || tempo <= 0 { tempo = Self.defaultBpm }
    tempo = min(max(tempo, 30), 300)
    let interval = 60.0 / tempo
    guard count > 0 else {
      DispatchQueue.main.async(execute: completion)
      return
    }
    self.completion = completion
    generation += 1
    let gen = generation

    scheduleClicks(count: count, interval: interval)

    let item = DispatchWorkItem { [weak self] in
      guard let self, self.generation == gen, let done = self.completion else { return }
      self.completion = nil
      self.workItem = nil
      self.stopAudio()
      done()
    }
    workItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + interval * Double(count), execute: item)
  }

  public func cancel() {
    generation += 1
    workItem?.cancel()
    workItem = nil
    completion = nil
    stopAudio()
  }

  private func stopAudio() {
    player?.stop()
    engine?.stop()
  }

  /// Builds one buffer containing all clicks so they are sample-accurately spaced.
  private func scheduleClicks(count: Int, interval: Double) {
    let sr = Self.sampleRate
    guard let format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1) else { return }
    let step = Int((interval * sr).rounded())
    let accent = Self.synthesizeClick(sampleRate: sr, accent: true)
    let normal = Self.synthesizeClick(sampleRate: sr, accent: false)
    let total = step * (count - 1) + max(accent.count, normal.count)
    guard total > 0,
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total)),
      let data = buffer.floatChannelData?[0]
    else { return }
    buffer.frameLength = AVAudioFrameCount(total)
    for i in 0..<total { data[i] = 0 }
    for beat in 0..<count {
      let click = beat == 0 ? accent : normal
      let start = beat * step
      for (j, s) in click.enumerated() where start + j < total { data[start + j] = s }
    }

    do {
      #if os(iOS)
        // The count-in may run before the player ever activated the session;
        // without `.playback` the clicks would be muted by the silent switch.
        // Never downgrade `.playAndRecord` when live guitar monitoring is active.
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback && session.category != .playAndRecord {
          try? session.setCategory(.playback, mode: .default, options: [])
        }
        try? session.setActive(true)
        VibeDiagnosticLog.shared.log(
          "AUDIO",
          "countIn clicks=\(count) cat=\(session.category.rawValue) sr=\(Int(session.sampleRate)) ioBufMs=\(String(format: "%.2f", session.ioBufferDuration * 1000))"
        )
      #endif
      let engine = self.engine ?? AVAudioEngine()
      let player = self.player ?? AVAudioPlayerNode()
      if self.engine == nil {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        self.engine = engine
        self.player = player
      }
      if !engine.isRunning {
        engine.prepare()
        try engine.start()
      }
      player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
      player.play()
    } catch {
      // Audio unavailable (e.g. session interrupted): the completion still fires on time.
    }
  }

  /// ~30 ms decaying woodblock click (two damped partials, short raised-cosine attack).
  public static func synthesizeClick(sampleRate: Double, accent: Bool) -> [Float] {
    guard sampleRate > 0, sampleRate.isFinite else { return [] }
    let durationS = 0.030
    let total = max(1, Int(sampleRate * durationS))
    let attack = max(1, Int(sampleRate * 0.002))
    let primary = accent ? 1_800.0 : 1_200.0
    let overtone = accent ? 3_600.0 : 2_640.0
    let amplitude = accent ? 0.9 : 0.6
    var out = [Float](repeating: 0, count: total)
    for i in 0..<total {
      let t = Double(i) / sampleRate
      let attackEnv = i < attack ? 0.5 * (1 - cos(Double.pi * Double(i) / Double(attack))) : 1
      let decayEnv = exp(-t * 150)
      let wave = 0.76 * sin(2 * .pi * primary * t) + 0.24 * sin(2 * .pi * overtone * t)
      out[i] = Float(wave * attackEnv * decayEnv * amplitude)
    }
    return out
  }
}

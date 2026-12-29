// Automatic BPM detection: log-compressed spectral-flux onset envelope
// (vDSP FFT) + mean-removed autocorrelation + harmonic comb scoring with a
// log-normal tempo prior, refined to 0.1 BPM by fractional-lag interpolation.
//
// All heavy lifting uses Accelerate (vDSP / vForce).

import AVFoundation
import Accelerate
import Foundation

public struct BPMEstimate: Equatable, Sendable {
  /// Tempo in beats per minute (rounded to 0.1).
  public var bpm: Double
  /// Normalized autocorrelation peak height (0...1). Higher is clearer.
  public var confidence: Double

  public init(bpm: Double, confidence: Double) {
    self.bpm = bpm
    self.confidence = confidence
  }

  /// Integer BPM for display/tag persistence.
  public var roundedBPM: Int { Int(bpm.rounded()) }
}

public enum BPMDetectorError: Error {
  case unreadableFile
}

/// Which library tracks Practice Mode's audio analysis (BPM检测, 分轨) applies to.
public enum PracticeAudioSupport {
  /// Audio and video tracks alike: videos are analysed through their audio track
  /// (`PlayableAudioSource`: direct `AVAudioFile`, stream-copied `.m4a` for VP9 / AV1 MP4s or an
  /// `AVAssetReader` PCM decode). Silent videos simply yield no estimate.
  public static func canAnalyzeAudio(of track: Track) -> Bool {
    switch track.kind {
    case .audio, .video: return true
    }
  }

  /// Tracks the background BPM pass should try, in library order: analysable, no BPM yet, not
  /// attempted this session and not already being detected.
  public static func missingBPMCandidates(
    _ tracks: [Track], attempted: Set<String>, inProgress: Set<String>, limit: Int = 200
  ) -> [Track] {
    Array(
      tracks.lazy.filter {
        canAnalyzeAudio(of: $0) && $0.bpm == nil && !attempted.contains($0.id)
          && !inProgress.contains($0.id)
      }.prefix(limit))
  }
}

public enum BPMDetector {
  public static let targetEnvelopeRate = 100.0
  public static let minBPM = 45.0
  public static let maxBPM = 220.0
  public static let tempoPriorCenterBPM = 118.0
  public static let tempoPriorSigmaOctaves = 0.72
  public static let minDurationSeconds = 2.5
  public static let minClarity = 0.15
  /// Minimum mean onset strength; rejects steady tones and near-silence.
  public static let minEnvelopeMean: Float = 2.5
  /// Analysis sample rate after integer decimation.
  public static let analysisSampleRate = 22_050.0

  // MARK: Public API

  /// Detects BPM from mono PCM samples. Returns nil for silence, noise, or
  /// clips that are too short.
  public static func detect(samples: [Float], sampleRate: Double) -> BPMEstimate? {
    guard sampleRate > 0, Double(samples.count) / sampleRate >= minDurationSeconds else {
      return nil
    }
    let (envelope, envelopeRate) = onsetEnvelope(samples: samples, sampleRate: sampleRate)
    return estimateTempo(envelope: envelope, envelopeRate: envelopeRate)
  }

  /// Decodes an audio file with `AVAudioFile` (up to `maxSeconds`, starting at
  /// `startSeconds`) and detects its BPM. Runs synchronously; call off the main
  /// thread.
  public static func detect(fileURL: URL, startSeconds: Double = 0, maxSeconds: Double = 120)
    throws -> BPMEstimate?
  {
    let (mono, rate) = try decodeMono(
      fileURL: fileURL, startSeconds: startSeconds, maxSeconds: maxSeconds)
    return detect(samples: mono, sampleRate: rate)
  }

  /// Decodes (part of) an audio file into decimated mono float samples.
  public static func decodeMono(fileURL: URL, startSeconds: Double = 0, maxSeconds: Double)
    throws -> ([Float], Double)
  {
    let file: AVAudioFile
    do {
      file = try PlayableAudioSource.openAudioFile(fileURL)
    } catch {
      throw BPMDetectorError.unreadableFile
    }
    let format = file.processingFormat
    let sr = format.sampleRate
    let channels = Int(format.channelCount)
    guard sr > 0, channels > 0 else { throw BPMDetectorError.unreadableFile }
    let decimation = max(1, Int(sr / analysisSampleRate))
    let startFrame = AVAudioFramePosition(max(0, startSeconds) * sr)
    if startFrame > 0 && startFrame < file.length { file.framePosition = startFrame }
    let maxFrames = AVAudioFramePosition(maxSeconds * sr)
    let chunk: AVAudioFrameCount = 32_768
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
      throw BPMDetectorError.unreadableFile
    }
    var mono: [Float] = []
    mono.reserveCapacity(Int(min(maxFrames, file.length)) / decimation + 1)
    var readTotal: AVAudioFramePosition = 0
    var scratch = [Float](repeating: 0, count: Int(chunk))
    var carry: [Float] = []
    while readTotal < maxFrames {
      do {
        try file.read(into: buffer, frameCount: chunk)
      } catch {
        break
      }
      let n = Int(buffer.frameLength)
      if n == 0 { break }
      readTotal += AVAudioFramePosition(n)
      guard let data = buffer.floatChannelData else { throw BPMDetectorError.unreadableFile }
      // Downmix to mono.
      scratch.withUnsafeMutableBufferPointer { out in
        memcpy(out.baseAddress!, data[0], n * MemoryLayout<Float>.size)
        for c in 1..<max(1, channels) {
          vDSP_vadd(data[c], 1, out.baseAddress!, 1, out.baseAddress!, 1, vDSP_Length(n))
        }
        if channels > 1 {
          var scale = 1 / Float(channels)
          vDSP_vsmul(out.baseAddress!, 1, &scale, out.baseAddress!, 1, vDSP_Length(n))
        }
      }
      // Boxcar decimation (sufficient low-pass for onset detection).
      carry.append(contentsOf: scratch[0..<n])
      let usable = (carry.count / decimation) * decimation
      if decimation == 1 {
        mono.append(contentsOf: carry)
        carry.removeAll(keepingCapacity: true)
      } else if usable > 0 {
        var i = 0
        while i < usable {
          var acc: Float = 0
          for j in 0..<decimation { acc += carry[i + j] }
          mono.append(acc / Float(decimation))
          i += decimation
        }
        carry.removeFirst(usable)
      }
    }
    return (mono, sr / Double(decimation))
  }

  // MARK: Onset envelope

  /// Computes a half-wave-rectified, locally mean-removed log spectral-flux
  /// onset envelope at ~100 Hz. Returns the envelope and its exact frame rate.
  public static func onsetEnvelope(samples: [Float], sampleRate: Double) -> ([Float], Double) {
    let hop = max(1, Int((sampleRate / targetEnvelopeRate).rounded()))
    let envelopeRate = sampleRate / Double(hop)
    var frameSize = 256
    while frameSize < 2 * hop { frameSize *= 2 }
    guard samples.count >= frameSize else { return ([], envelopeRate) }
    let frameCount = (samples.count - frameSize) / hop + 1
    let half = frameSize / 2
    let log2n = vDSP_Length(log2(Double(frameSize)).rounded())
    guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
      return ([], envelopeRate)
    }
    defer { vDSP_destroy_fftsetup(setup) }

    var window = [Float](repeating: 0, count: frameSize)
    vDSP_hann_window(&window, vDSP_Length(frameSize), Int32(vDSP_HANN_NORM))

    var flux = [Float](repeating: 0, count: frameCount)
    // Raw buffers avoid Swift exclusivity conflicts for in-place vDSP calls.
    let windowed = UnsafeMutablePointer<Float>.allocate(capacity: frameSize)
    let real = UnsafeMutablePointer<Float>.allocate(capacity: half)
    let imag = UnsafeMutablePointer<Float>.allocate(capacity: half)
    var mags = UnsafeMutablePointer<Float>.allocate(capacity: half)
    var prev = UnsafeMutablePointer<Float>.allocate(capacity: half)
    let diff = UnsafeMutablePointer<Float>.allocate(capacity: half)
    defer {
      windowed.deallocate()
      real.deallocate()
      imag.deallocate()
      mags.deallocate()
      prev.deallocate()
      diff.deallocate()
    }
    prev.initialize(repeating: 0, count: half)
    mags.initialize(repeating: 0, count: half)
    // vDSP_fft_zrip output is scaled by 2, so 500 here equals log1p(1000|X|).
    var compression: Float = 500
    var zero: Float = 0
    var halfCount = Int32(half)
    var split = DSPSplitComplex(realp: real, imagp: imag)
    let len = vDSP_Length(half)

    samples.withUnsafeBufferPointer { src in
      for f in 0..<frameCount {
        let start = f * hop
        vDSP_vmul(src.baseAddress! + start, 1, window, 1, windowed, 1, vDSP_Length(frameSize))
        windowed.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
          vDSP_ctoz(cp, 2, &split, 1, len)
        }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        vDSP_zvabs(&split, 1, mags, 1, len)
        mags[0] = 0  // Packed DC/Nyquist bin.
        // Log compression: log(1 + C * |X|).
        vDSP_vsmul(mags, 1, &compression, mags, 1, len)
        vvlog1pf(mags, mags, &halfCount)
        if f > 0 {
          vDSP_vsub(prev, 1, mags, 1, diff, 1, len)  // diff = mags - prev
          vDSP_vthr(diff, 1, &zero, diff, 1, len)  // max(diff, 0)
          var sum: Float = 0
          vDSP_sve(diff, 1, &sum, len)
          flux[f] = sum
        }
        swap(&prev, &mags)
      }
    }

    // Local mean removal (~0.5 s window) + half-wave rectification.
    let radius = max(1, Int(envelopeRate * 0.25))
    var prefix = [Double](repeating: 0, count: frameCount + 1)
    for i in 0..<frameCount { prefix[i + 1] = prefix[i] + Double(flux[i]) }
    var envelope = [Float](repeating: 0, count: frameCount)
    for i in 0..<frameCount {
      let lo = max(0, i - radius)
      let hi = min(frameCount, i + radius + 1)
      let mean = (prefix[hi] - prefix[lo]) / Double(hi - lo)
      envelope[i] = max(0, flux[i] - Float(mean))
    }
    // Light [1 2 1]/4 smoothing so peaks interpolate well across frames.
    if frameCount >= 3 {
      var smoothed = envelope
      for i in 1..<(frameCount - 1) {
        smoothed[i] = 0.25 * envelope[i - 1] + 0.5 * envelope[i] + 0.25 * envelope[i + 1]
      }
      envelope = smoothed
    }
    return (envelope, envelopeRate)
  }

  // MARK: Tempo estimation

  /// Estimates the tempo from an onset envelope sampled at `envelopeRate` Hz.
  public static func estimateTempo(envelope: [Float], envelopeRate: Double) -> BPMEstimate? {
    let n = envelope.count
    guard n > 0, Double(n) / envelopeRate >= minDurationSeconds else { return nil }

    // Mean-removed copy so the autocorrelation is centred on zero.
    var mean: Float = 0
    vDSP_meanv(envelope, 1, &mean, vDSP_Length(n))
    guard mean >= minEnvelopeMean else { return nil }  // No onsets.
    var negMean = -mean
    var centered = [Float](repeating: 0, count: n)
    vDSP_vsadd(envelope, 1, &negMean, &centered, 1, vDSP_Length(n))

    var energy: Float = 0
    vDSP_dotpr(centered, 1, centered, 1, &energy, vDSP_Length(n))
    let ac0 = Double(energy) / Double(n)
    guard ac0 > 1e-9 else { return nil }  // Silence / DC.

    let maxPeriodLag = envelopeRate * 60 / minBPM
    let maxLag = min(n - 2, Int((maxPeriodLag * 8).rounded(.up)) + 2)
    let minLag = max(1, Int((envelopeRate * 60 / maxBPM).rounded(.down)))
    guard maxLag > minLag else { return nil }

    // Unbiased normalized autocorrelation r[l] in [-1, 1].
    var ac = [Double](repeating: 0, count: maxLag + 1)
    centered.withUnsafeBufferPointer { p in
      for lag in 1...maxLag {
        var dot: Float = 0
        vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &dot, vDSP_Length(n - lag))
        ac[lag] = Double(dot) / Double(n - lag) / ac0
      }
    }
    ac[0] = 1

    func acAt(_ lag: Double) -> Double {
      guard lag >= 0 else { return 0 }
      let i = Int(lag)
      guard i + 1 <= maxLag else { return 0 }
      let frac = lag - Double(i)
      return ac[i] * (1 - frac) + ac[i + 1] * frac
    }

    let harmonicWeights: [Double] = [1.0, 0.5, 0.33, 0.25]
    // Fine scan sums 8 equally weighted harmonics for sub-frame precision.
    let fineWeights = [Double](repeating: 1, count: 8)
    func combScore(_ bpm: Double, _ weights: [Double] = harmonicWeights) -> Double {
      let period = envelopeRate * 60 / bpm
      var s = 0.0
      var wsum = 0.0
      for (k, w) in weights.enumerated() {
        let lag = period * Double(k + 1)
        if lag > Double(maxLag - 1) { break }
        s += w * acAt(lag)
        wsum += w
      }
      return wsum > 0 ? s / wsum : 0
    }

    func prior(_ bpm: Double) -> Double {
      let octaves = log2(bpm / tempoPriorCenterBPM) / tempoPriorSigmaOctaves
      return exp(-0.5 * octaves * octaves)
    }

    // Coarse scan.
    var bestBPM = 0.0
    var bestScore = -Double.infinity
    var bpm = minBPM
    while bpm <= maxBPM {
      let s = max(0, combScore(bpm)) * prior(bpm)
      if s > bestScore {
        bestScore = s
        bestBPM = bpm
      }
      bpm += 0.5
    }
    guard bestBPM > 0 else { return nil }

    // Fine scan without the prior (prior only resolves octave ambiguity).
    var fineBPM = bestBPM
    var fineScore = combScore(bestBPM, fineWeights)
    var b = max(minBPM, bestBPM - 1.0)
    while b <= min(maxBPM, bestBPM + 1.0) {
      let s = combScore(b, fineWeights)
      if s > fineScore {
        fineScore = s
        fineBPM = b
      }
      b += 0.02
    }

    let clarity = acAt(envelopeRate * 60 / fineBPM)
    guard clarity >= minClarity else { return nil }
    return BPMEstimate(bpm: (fineBPM * 10).rounded() / 10, confidence: min(1, max(0, clarity)))
  }

  // MARK: Tag parsing

  /// Parses an embedded TBPM / tmpo string ("120", "120.5", "120 BPM").
  public static func parseTag(_ raw: String?) -> Double? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return nil
    }
    let digits = raw.lowercased().replacingOccurrences(of: "bpm", with: "")
      .replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
    guard let v = Double(digits), v >= 30, v <= 300 else { return nil }
    return v
  }

  // MARK: Test signal synthesis

  /// Synthesizes a click track (decaying 1.5 kHz bursts with an accented
  /// downbeat) at `bpm`, used by unit tests and the Settings self-test.
  public static func synthesizeClickTrack(
    bpm: Double, seconds: Double, sampleRate: Double = 44_100, beatsPerBar: Int = 4,
    noiseLevel: Float = 0
  ) -> [Float] {
    let count = Int(seconds * sampleRate)
    var out = [Float](repeating: 0, count: count)
    let period = 60.0 / bpm * sampleRate
    let clickLength = Int(0.03 * sampleRate)
    var beat = 0
    var pos = 0.0
    while Int(pos) < count {
      let start = Int(pos.rounded())
      let accent: Float = (beat % max(1, beatsPerBar) == 0) ? 1.0 : 0.6
      for i in 0..<clickLength where start + i < count {
        let t = Double(i) / sampleRate
        let env = Float(exp(-t * 120))
        out[start + i] += accent * env * Float(sin(2 * Double.pi * 1500 * t))
      }
      beat += 1
      pos += period
    }
    if noiseLevel > 0 {
      var seed: UInt32 = 0x1234_5678
      for i in 0..<count {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        out[i] += noiseLevel * (Float(seed >> 8) / Float(1 << 24) * 2 - 1)
      }
    }
    return out
  }
}

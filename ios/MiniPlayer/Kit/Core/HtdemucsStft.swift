// MiniPlayer (Play) for iOS — exact HTDemucs STFT front/back end.
//
// Port of Android `HtdemucsStft.kt` (Meta Research `HTDemucs._spec` / `_ispec`
// with `cac = True`, 44.1 kHz, nfft 4096, hop 1024, `normalized = True`) using
// Accelerate's packed real FFT. Also holds the `demucs.apply.apply_model`
// segmentation helpers (triangular transition weights, `TensorChunk.padded`).

import Accelerate
import Foundation

public enum HtdemucsStft {
  public static let sampleRate = 44_100
  public static let nFFT = 4096
  public static let hopLength = 1024
  /// NFFT / 2 (the Nyquist bin 2048 is dropped by HTDemucs).
  public static let freqBins = 2048
  /// `int(7.8 * 44100)`.
  public static let segmentSamples = 343_980
  /// `ceil(343980 / 1024)`.
  public static let segmentFrames = 336
  /// `(hop / 2) * 3`.
  public static let padLeft = 1536
  public static let defaultOverlap: Float = 0.25
  /// `int((1 - 0.25) * 343980)`.
  public static let defaultStride = 257_985
  /// `[VOCALS, GUITAR, BASS, DRUMS, OTHER]`.
  public static let numAppStems = 5

  static let log2n: vDSP_Length = 12
  static let invSqrtNFFT: Float = 1.0 / 64.0
  /// `nfft / 2` (torch.istft center trim) + `padLeft`.
  static let olaTrimOffset = nFFT / 2 + padLeft

  /// Periodic Hann window matching `torch.hann_window(4096, periodic=True)`.
  public static let periodicHann: [Float] = (0..<nFFT).map {
    Float(0.5 * (1.0 - cos(2.0 * Double.pi * Double($0) / Double(nFFT))))
  }

  /// Number of STFT frames HTDemucs keeps for `length` samples (`ceil(length / hop)`).
  public static func frameCount(length: Int) -> Int { (length + hopLength - 1) / hopLength }

  /// Reusable FFT setup + scratch buffers (one per worker; not thread-safe).
  public final class Scratch {
    let setup: FFTSetup
    let window: UnsafeMutablePointer<Float>
    let frame: UnsafeMutablePointer<Float>
    let re: UnsafeMutablePointer<Float>
    let im: UnsafeMutablePointer<Float>
    private(set) var paddedL: UnsafeMutablePointer<Float>
    private(set) var paddedR: UnsafeMutablePointer<Float>
    private(set) var paddedCap: Int
    private(set) var olaL: UnsafeMutablePointer<Float>
    private(set) var olaR: UnsafeMutablePointer<Float>
    private(set) var olaCap: Int
    private var winSumFrames = -1
    private(set) var winSum: UnsafeMutablePointer<Float>
    private var winSumCap: Int

    public init() {
      let n = HtdemucsStft.nFFT
      setup = vDSP_create_fftsetup(HtdemucsStft.log2n, FFTRadix(kFFTRadix2))!
      window = .allocate(capacity: n)
      for i in 0..<n { window[i] = HtdemucsStft.periodicHann[i] }
      frame = .allocate(capacity: n)
      re = .allocate(capacity: n / 2)
      im = .allocate(capacity: n / 2)
      paddedCap = HtdemucsStft.segmentFrames * HtdemucsStft.hopLength + 2 * HtdemucsStft.padLeft
      paddedL = .allocate(capacity: paddedCap)
      paddedR = .allocate(capacity: paddedCap)
      olaCap = (HtdemucsStft.segmentFrames + 3) * HtdemucsStft.hopLength + n
      olaL = .allocate(capacity: olaCap)
      olaR = .allocate(capacity: olaCap)
      winSumCap = olaCap
      winSum = .allocate(capacity: winSumCap)
    }

    deinit {
      vDSP_destroy_fftsetup(setup)
      for p in [window, frame, re, im, paddedL, paddedR, olaL, olaR, winSum] { p.deallocate() }
    }

    func ensurePadded(_ count: Int) {
      guard count > paddedCap else { return }
      paddedL.deallocate()
      paddedR.deallocate()
      paddedCap = count
      paddedL = .allocate(capacity: count)
      paddedR = .allocate(capacity: count)
    }

    func ensureOla(_ count: Int) {
      guard count > olaCap else { return }
      olaL.deallocate()
      olaR.deallocate()
      olaCap = count
      olaL = .allocate(capacity: count)
      olaR = .allocate(capacity: count)
    }

    /// Σ window² envelope for `totalFrames` frames at hop 1024 (cached per frame count).
    func windowSum(totalFrames: Int) -> UnsafeMutablePointer<Float> {
      let hop = HtdemucsStft.hopLength
      let n = HtdemucsStft.nFFT
      let len = (totalFrames - 1) * hop + n
      if totalFrames == winSumFrames { return winSum }
      if len > winSumCap {
        winSum.deallocate()
        winSumCap = len
        winSum = .allocate(capacity: len)
      }
      winSum.initialize(repeating: 0, count: len)
      for k in 0..<totalFrames {
        let b = winSum + k * hop
        vDSP_vma(window, 1, window, 1, b, 1, b, 1, vDSP_Length(n))
      }
      winSumFrames = totalFrames
      return winSum
    }
  }

  /// Exact port of `demucs.hdemucs.pad1d(x, (left, right), mode="reflect")`, including the
  /// small-input zero pre-padding guard when `length <= max(left, right)`.
  public static func reflectPad1d(
    _ src: UnsafePointer<Float>, length: Int, paddingLeft: Int, paddingRight: Int,
    dst: UnsafeMutablePointer<Float>
  ) {
    precondition(length > 0, "Invalid input length \(length)")
    var pLeft = paddingLeft
    var pRight = paddingRight
    let maxPad = max(pLeft, pRight)
    if length <= maxPad {
      let extraPad = maxPad - length + 1
      let extraRight = min(pRight, extraPad)
      let extraLeft = extraPad - extraRight
      let workLen = length + extraLeft + extraRight
      let work = UnsafeMutablePointer<Float>.allocate(capacity: workLen)
      defer { work.deallocate() }
      work.initialize(repeating: 0, count: workLen)
      (work + extraLeft).update(from: src, count: length)
      pLeft -= extraLeft
      pRight -= extraRight
      reflectCopy(work, workLen, pLeft, pRight, dst)
    } else {
      reflectCopy(src, length, pLeft, pRight, dst)
    }
  }

  private static func reflectCopy(
    _ src: UnsafePointer<Float>, _ len: Int, _ pLeft: Int, _ pRight: Int,
    _ dst: UnsafeMutablePointer<Float>
  ) {
    (dst + pLeft).update(from: src, count: len)
    for k in 0..<pLeft { dst[pLeft - 1 - k] = src[1 + k] }
    for k in 0..<pRight { dst[pLeft + len + k] = src[len - 2 - k] }
  }

  /// `HTDemucs._spec(xt)` with `cac = True`: writes `[L_re, L_im, R_re, R_im]` × `[2048]` × `[le]`
  /// (row-major `[1, 4, 2048, le]`, `le = ceil(length / 1024)`) into `out`.
  public static func specCacStereo(
    left: UnsafePointer<Float>, right: UnsafePointer<Float>, length: Int,
    out: UnsafeMutablePointer<Float>, scratch: Scratch
  ) {
    precondition(length > 0)
    let hop = hopLength
    let n = nFFT
    let half = n / 2
    let le = frameCount(length: length)
    let padRight = padLeft + le * hop - length
    let paddedLen = length + padLeft + padRight
    scratch.ensurePadded(paddedLen)
    reflectPad1d(
      left, length: length, paddingLeft: padLeft, paddingRight: padRight, dst: scratch.paddedL)
    reflectPad1d(
      right, length: length, paddingLeft: padLeft, paddingRight: padRight, dst: scratch.paddedR)

    let chStride = freqBins * le
    // vDSP's forward real FFT returns 2 × DFT; torch `normalized=True` scales by 1/sqrt(nfft).
    let scale: Float = 0.5 * invSqrtNFFT
    let re = scratch.re
    let im = scratch.im
    for t in 0..<le {
      for c in 0..<2 {
        let src = (c == 0 ? scratch.paddedL : scratch.paddedR) + t * hop
        vDSP_vmul(src, 1, scratch.window, 1, scratch.frame, 1, vDSP_Length(n))
        var split = DSPSplitComplex(realp: re, imagp: im)
        scratch.frame.withMemoryRebound(to: DSPComplex.self, capacity: half) {
          vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
        }
        vDSP_fft_zrip(scratch.setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
        let reOut = out + (c * 2) * chStride + t
        let imOut = out + (c * 2 + 1) * chStride + t
        reOut[0] = re[0] * scale  // DC (imagp[0] holds the dropped Nyquist bin)
        imOut[0] = 0
        var f = 1
        while f < freqBins {
          reOut[f * le] = re[f] * scale
          imOut[f * le] = im[f] * scale
          f += 1
        }
      }
    }
  }

  /// `HTDemucs._ispec(z, length)` (`cac = True`) for one stereo stem whose CaC spectrum starts at
  /// `spec` (`[4][2048][le]`), writing `length` samples per channel; optionally adds the time-branch
  /// waveform `addWave` (`[2][length]`, L then R).
  public static func ispecCacStereoStem(
    spec: UnsafePointer<Float>, length: Int, outLeft: UnsafeMutablePointer<Float>,
    outRight: UnsafeMutablePointer<Float>, addWave: UnsafePointer<Float>?, scratch: Scratch
  ) {
    let hop = hopLength
    let n = nFFT
    let half = n / 2
    let le = frameCount(length: length)
    let totalFrames = le + 4
    let olaLen = (totalFrames - 1) * hop + n
    scratch.ensureOla(olaLen)
    let olaL = scratch.olaL
    let olaR = scratch.olaR
    olaL.initialize(repeating: 0, count: olaLen)
    olaR.initialize(repeating: 0, count: olaLen)
    let winSum = scratch.windowSum(totalFrames: totalFrames)

    let chStride = freqBins * le
    let re = scratch.re
    let im = scratch.im
    // vDSP's inverse real FFT returns the unnormalized IDFT; torch `normalized=True` → × 1/sqrt(nfft).
    var synth = [Float](repeating: 0, count: n)
    vDSP_vsmul(scratch.window, 1, [invSqrtNFFT], &synth, 1, vDSP_Length(n))
    synth.withUnsafeBufferPointer { synthBuf in
      let sw = synthBuf.baseAddress!
      for t in 0..<le {
        for c in 0..<2 {
          let reIn = spec + (c * 2) * chStride + t
          let imIn = spec + (c * 2 + 1) * chStride + t
          re[0] = reIn[0]
          im[0] = 0  // Nyquist bin (zero-padded by HTDemucs)
          var f = 1
          while f < freqBins {
            re[f] = reIn[f * le]
            im[f] = imIn[f * le]
            f += 1
          }
          var split = DSPSplitComplex(realp: re, imagp: im)
          vDSP_fft_zrip(scratch.setup, &split, 1, log2n, FFTDirection(kFFTDirection_Inverse))
          scratch.frame.withMemoryRebound(to: DSPComplex.self, capacity: half) {
            vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(half))
          }
          let ola = (c == 0 ? olaL : olaR) + (t + 2) * hop
          vDSP_vma(scratch.frame, 1, sw, 1, ola, 1, ola, 1, vDSP_Length(n))
        }
      }
    }
    let off = olaTrimOffset
    vDSP_vdiv(winSum + off, 1, olaL + off, 1, outLeft, 1, vDSP_Length(length))
    vDSP_vdiv(winSum + off, 1, olaR + off, 1, outRight, 1, vDSP_Length(length))
    if let wave = addWave {
      vDSP_vadd(outLeft, 1, wave, 1, outLeft, 1, vDSP_Length(length))
      vDSP_vadd(outRight, 1, wave + length, 1, outRight, 1, vDSP_Length(length))
    }
  }

  /// Array convenience wrapper around `specCacStereo` (tests / tooling).
  public static func specCacStereo(left: [Float], right: [Float]) -> [Float] {
    let length = min(left.count, right.count)
    var out = [Float](repeating: 0, count: 4 * freqBins * frameCount(length: length))
    let scratch = Scratch()
    left.withUnsafeBufferPointer { l in
      right.withUnsafeBufferPointer { r in
        out.withUnsafeMutableBufferPointer { o in
          specCacStereo(
            left: l.baseAddress!, right: r.baseAddress!, length: length, out: o.baseAddress!,
            scratch: scratch)
        }
      }
    }
    return out
  }

  /// Array convenience wrapper around `ispecCacStereoStem` (tests / tooling).
  public static func ispecCacStereoStem(spec: [Float], length: Int) -> (
    left: [Float], right: [Float]
  ) {
    precondition(spec.count >= 4 * freqBins * frameCount(length: length))
    var l = [Float](repeating: 0, count: length)
    var r = [Float](repeating: 0, count: length)
    let scratch = Scratch()
    spec.withUnsafeBufferPointer { s in
      l.withUnsafeMutableBufferPointer { lp in
        r.withUnsafeMutableBufferPointer { rp in
          ispecCacStereoStem(
            spec: s.baseAddress!, length: length, outLeft: lp.baseAddress!,
            outRight: rp.baseAddress!, addWave: nil, scratch: scratch)
        }
      }
    }
    return (l, r)
  }

  /// `demucs.apply.apply_model` triangular transition weight (`transition_power = 1`):
  /// `[1, 2, ..., L/2, L - L/2, ..., 1] / max`.
  public static func triangularSegmentWeight(_ segmentLength: Int = segmentSamples) -> [Float] {
    let half = segmentLength / 2
    let rem = segmentLength - half
    let maxVal = max(Float(max(half, rem)), 1)
    var w = [Float](repeating: 0, count: segmentLength)
    for i in 0..<half { w[i] = Float(i + 1) / maxVal }
    for i in 0..<rem { w[half + i] = Float(rem - i) / maxVal }
    return w
  }

  /// `TensorChunk(mix, offset, chunkLength).padded(targetLength)` + `center_trim` geometry.
  public struct CenteredChunkWindow: Equatable, Sendable {
    public let sourceStartFrame: Int
    public let sourceEndFrame: Int
    public let padLeftFrames: Int
    public let padRightFrames: Int
    public let centerTrimOffset: Int
    public let chunkLength: Int
    public let targetLength: Int
  }

  public static func centeredChunkWindow(
    totalFrames: Int, offset: Int, chunkLength: Int, targetLength: Int = segmentSamples
  ) -> CenteredChunkWindow {
    let delta = targetLength - chunkLength
    precondition(delta >= 0, "targetLength must be >= chunkLength")
    let start = offset - delta / 2
    let end = start + targetLength
    let correctStart = max(0, start)
    let correctEnd = min(totalFrames, end)
    return CenteredChunkWindow(
      sourceStartFrame: correctStart, sourceEndFrame: correctEnd,
      padLeftFrames: correctStart - start, padRightFrames: end - correctEnd,
      centerTrimOffset: delta / 2, chunkLength: chunkLength, targetLength: targetLength)
  }
}

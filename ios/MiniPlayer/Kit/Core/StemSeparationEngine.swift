// MiniPlayer (Play) for iOS — 5-stem separation engine and memory-mapped BFP10
// `.stems` cache (byte-compatible with the Android `StemSeparatedTrackCache`).
//
// Separation runs Meta Research's `htdemucs_6s.onnx` (downloaded on demand by
// `StemModelManager`) through the in-process Accelerate ONNX executor
// (`Sources/Core/Onnx`), segment by segment exactly like `demucs.apply`.

import AVFoundation
import Accelerate
import Foundation

// MARK: - Memory-mapped BFP10 stems cache

/// Memory-mapped Block-Floating-Point 10-bit 5-stem stereo audio cache.
///
/// File layout (little-endian), identical to Android format version 2:
/// - Header (32 bytes): `"MPST"`, `Int32 version = 2`, `Int64 itemId`,
///   `Int32 sampleRate`, `Int32 totalFrames`, `Int16 blockFrames = 64`,
///   `UInt8 numStems = 5`, `UInt8 channels = 2`, `Int32 flags = 2` (linear BFP10).
/// - `ceil(totalFrames / 64)` blocks of 820 bytes:
///   - 20 B: 10 `uint16` per-stem-channel peak scales (`peak / 4.0 * 65535`).
///   - 640 B: signed int8 upper 8 bits of the q10 sample (`q10 >> 2`).
///   - 160 B: packed 2-bit lower bits (`q10 & 3`), 4 per byte, LSB first.
///   Element order per frame: `[V_L, V_R, G_L, G_R, B_L, B_R, D_L, D_R, O_L, O_R]`.
public final class StemSeparatedTrackCache: @unchecked Sendable {
  public static let headerBytes = 32
  public static let blockFrames = 64
  public static let numStems = 5
  public static let stemChannels = 10
  public static let scaleHeaderBytes = 20
  public static let msbBytes = 640
  public static let lsbBytes = 160
  public static let blockBytes = 820
  public static let formatVersion: Int32 = 2
  public static let flagLinearBFP10: Int32 = 2
  public static let maxStemPeak: Float = 4.0

  static let q10Max: Float = 511.0
  static let peakToU16: Float = 65535.0 / maxStemPeak
  static let u16ToPeak: Float = maxStemPeak / 65535.0
  static let u16ToQ10Unit: Float = maxStemPeak / (Float(65535.0) * q10Max)
  static let magic: [UInt8] = [0x4D, 0x50, 0x53, 0x54]  // "MPST"

  public let itemID: Int64
  public let sampleRate: Int
  public let totalFrames: Int
  public let numBlocks: Int

  private let storage: NSData
  private let base: UnsafePointer<UInt8>

  public var durationMs: Int64 {
    sampleRate > 0 ? Int64(totalFrames) * 1000 / Int64(sampleRate) : 0
  }

  private init(storage: NSData, itemID: Int64, sampleRate: Int, totalFrames: Int) {
    self.storage = storage
    self.base = storage.bytes.assumingMemoryBound(to: UInt8.self)
    self.itemID = itemID
    self.sampleRate = sampleRate
    self.totalFrames = totalFrames
    self.numBlocks = (totalFrames + Self.blockFrames - 1) / Self.blockFrames
  }

  // MARK: Opening / creating

  /// Memory-maps an existing `.stems` file. Returns nil if the header or size is invalid.
  public static func open(url: URL) -> StemSeparatedTrackCache? {
    guard let data = try? NSData(contentsOf: url, options: .alwaysMapped) else { return nil }
    return parse(data, requireNonEmpty: true)
  }

  /// Encodes `stems[5][2][frames]` (file stem order) into a complete `.stems` file image.
  public static func encode(stems: [[[Float]]], sampleRate: Int, itemID: Int64) -> Data {
    precondition(
      stems.count == numStems && stems.allSatisfy { $0.count >= 2 }, "Expected [5][2][frames]")
    let total = stems[0][0].count
    let blocks = (total + blockFrames - 1) / blockFrames
    var data = Data(count: headerBytes + blocks * blockBytes)
    data.withUnsafeMutableBytes { raw in
      let p = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
      writeHeader(p, itemID: itemID, sampleRate: sampleRate, totalFrames: total)
      var stage = [Float](repeating: 0, count: stemChannels * blockFrames)
      stage.withUnsafeMutableBufferPointer { st in
        let sp = st.baseAddress!
        for b in 0..<blocks {
          let start = b * blockFrames
          let valid = min(blockFrames, total - start)
          for s in 0..<numStems {
            for c in 0..<2 {
              let arr = stems[s][c]
              let dst = sp + (s * 2 + c) * blockFrames
              let n = max(0, min(valid, arr.count - start))
              arr.withUnsafeBufferPointer { src in
                for i in 0..<n { dst[i] = src[start + i] }
              }
              for i in n..<valid { dst[i] = 0 }
            }
          }
          encodeStagedBlock(sp, validFrames: valid, into: p + headerBytes + b * blockBytes)
        }
      }
    }
    return data
  }

  /// Encodes stems into an in-memory (heap-backed) cache. Used by tests and previews.
  public static func fromFloatStemsInMemory(
    stems: [[[Float]]], sampleRate: Int = 44100, itemID: Int64 = 0
  ) -> StemSeparatedTrackCache {
    let data = encode(stems: stems, sampleRate: sampleRate, itemID: itemID)
    return parse(NSData(data: data), requireNonEmpty: false)!
  }

  /// Writes stems atomically (`<url>.tmp` + rename) and returns the memory-mapped cache.
  @discardableResult
  public static func write(
    stems: [[[Float]]], sampleRate: Int, itemID: Int64, to url: URL
  ) throws -> StemSeparatedTrackCache {
    let data = encode(stems: stems, sampleRate: sampleRate, itemID: itemID)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let tmp = url.appendingPathExtension("tmp")
    do {
      try data.write(to: tmp)
    } catch {
      try? FileManager.default.removeItem(at: tmp)
      throw StemSeparationError.writeFailed(error.localizedDescription)
    }
    try atomicReplace(from: tmp, to: url)
    guard let cache = open(url: url) else {
      throw StemSeparationError.writeFailed(
        "Written stems file is invalid: \(url.lastPathComponent)")
    }
    return cache
  }

  // MARK: Reading

  /// All 10 stem-channel samples `[V_L, V_R, G_L, G_R, B_L, B_R, D_L, D_R, O_L, O_R]` at `frame`
  /// (zeros outside `[0, totalFrames)`).
  public func readFrameStems(_ frame: Int) -> [Float] {
    var out = [Float](repeating: 0, count: Self.stemChannels)
    guard frame >= 0 && frame < totalFrames else { return out }
    let blockOffset = Self.headerBytes + (frame >> 6) * Self.blockBytes
    let msbBase = blockOffset + Self.scaleHeaderBytes
    let lsbBase = msbBase + Self.msbBytes
    let elemBase = (frame & 63) * Self.stemChannels
    for sc in 0..<Self.stemChannels {
      let unit = Float(Self.readU16(base, blockOffset + sc * 2)) * Self.u16ToQ10Unit
      if unit != 0 {
        out[sc] = Self.decodeQ10(base, msbBase, lsbBase, elemBase + sc) * unit
      }
    }
    return out
  }

  /// Mixes 5 stems with gains (file order, count 5) into separate L/R float buffers. `step` =
  /// cacheRate/outputRate (1.0 = 1:1 fast block path; otherwise linear interpolation like Android
  /// mixFramesToPcm16). Frames outside [0,totalFrames) produce 0. NO soft clipping (float output).
  /// Returns the advanced cursor.
  @discardableResult
  public func mixFramesToFloatStereo(
    startCursor: Double, step: Double, frameCount: Int, gains: [Float],
    outLeft: UnsafeMutablePointer<Float>, outRight: UnsafeMutablePointer<Float>
  ) -> Double {
    mixCore(
      startCursor: startCursor, step: step, frameCount: frameCount, gains: gains,
      outLeft: outLeft, outRight: outRight, outStride: 1)
  }

  /// Convenience interleaved 1:1 variant (`outStereo` holds `2 * frameCount` floats, L/R interleaved).
  public func mixFramesToFloatStereo(
    startFrame: Int, frameCount: Int, gains: [Float], outStereo: UnsafeMutablePointer<Float>
  ) {
    mixCore(
      startCursor: Double(startFrame), step: 1, frameCount: frameCount, gains: gains,
      outLeft: outStereo, outRight: outStereo + 1, outStride: 2)
  }

  @discardableResult
  private func mixCore(
    startCursor: Double, step: Double, frameCount: Int, gains: [Float],
    outLeft: UnsafeMutablePointer<Float>, outRight: UnsafeMutablePointer<Float>, outStride: Int
  ) -> Double {
    guard frameCount > 0 else { return startCursor }
    guard startCursor.isFinite, step.isFinite, abs(startCursor) < 1e12, abs(step) < 1e6 else {
      for i in 0..<frameCount {
        outLeft[i * outStride] = 0
        outRight[i * outStride] = 0
      }
      return startCursor
    }
    let gainCount = gains.count
    let p = base
    let total = totalFrames
    return withUnsafeTemporaryAllocation(of: Float.self, capacity: 15) { tmp -> Double in
      let g = tmp.baseAddress!
      let sc = g + 5
      for s in 0..<5 { g[s] = s < gainCount ? gains[s] : 1 }
      for i in 0..<10 { sc[i] = 0 }
      var cachedBlock = -1

      func frameMix(_ f: Int) -> (Float, Float) {
        if f < 0 || f >= total { return (0, 0) }
        let b = f >> 6
        let blockOffset = Self.headerBytes + b * Self.blockBytes
        if b != cachedBlock {
          cachedBlock = b
          for i in 0..<10 {
            sc[i] = Float(Self.readU16(p, blockOffset + 2 * i)) * Self.u16ToQ10Unit * g[i >> 1]
          }
        }
        let msbBase = blockOffset + Self.scaleHeaderBytes
        let lsbBase = msbBase + Self.msbBytes
        let e = (f & 63) * Self.stemChannels
        var l: Float = 0
        var r: Float = 0
        var i = 0
        while i < 10 {
          if sc[i] != 0 { l += Self.decodeQ10(p, msbBase, lsbBase, e + i) * sc[i] }
          if sc[i + 1] != 0 { r += Self.decodeQ10(p, msbBase, lsbBase, e + i + 1) * sc[i + 1] }
          i += 2
        }
        return (l, r)
      }

      let nearest = (startCursor + 0.5).rounded(.down)
      if abs(step - 1.0) < 1e-6 && abs(startCursor - nearest) < 1e-3 {
        var f = Int(nearest)
        for i in 0..<frameCount {
          let (l, r) = frameMix(f)
          outLeft[i * outStride] = l
          outRight[i * outStride] = r
          f += 1
        }
        return Double(f)
      }
      var pos = startCursor
      for i in 0..<frameCount {
        let fl = pos.rounded(.down)
        let f0 = Int(fl)
        let frac = Float(pos - fl)
        let a = frameMix(f0)
        let b = frameMix(f0 + 1)
        outLeft[i * outStride] = a.0 + (b.0 - a.0) * frac
        outRight[i * outStride] = a.1 + (b.1 - a.1) * frac
        pos += step
      }
      return pos
    }
  }

  // MARK: Format helpers

  @inline(__always)
  static func decodeQ10(
    _ p: UnsafePointer<UInt8>, _ msbBase: Int, _ lsbBase: Int, _ e: Int
  ) -> Float {
    let msb = Int32(Int8(bitPattern: p[msbBase + e]))
    let lsb = (Int32(p[lsbBase + (e >> 2)]) >> Int32((e & 3) << 1)) & 0x03
    return Float((msb << 2) | lsb)
  }

  @inline(__always)
  static func readU16(_ p: UnsafePointer<UInt8>, _ o: Int) -> UInt16 {
    UInt16(p[o]) | (UInt16(p[o + 1]) << 8)
  }

  static func readI32(_ p: UnsafePointer<UInt8>, _ o: Int) -> Int32 {
    Int32(
      bitPattern: UInt32(p[o]) | (UInt32(p[o + 1]) << 8) | (UInt32(p[o + 2]) << 16)
        | (UInt32(p[o + 3]) << 24))
  }

  static func readI64(_ p: UnsafePointer<UInt8>, _ o: Int) -> Int64 {
    var v: UInt64 = 0
    for i in 0..<8 { v |= UInt64(p[o + i]) << UInt64(8 * i) }
    return Int64(bitPattern: v)
  }

  static func putU16(_ p: UnsafeMutablePointer<UInt8>, _ o: Int, _ v: UInt16) {
    p[o] = UInt8(truncatingIfNeeded: v)
    p[o + 1] = UInt8(truncatingIfNeeded: v >> 8)
  }

  static func putI32(_ p: UnsafeMutablePointer<UInt8>, _ o: Int, _ v: Int32) {
    let u = UInt32(bitPattern: v)
    for i in 0..<4 { p[o + i] = UInt8(truncatingIfNeeded: u >> UInt32(8 * i)) }
  }

  static func putI64(_ p: UnsafeMutablePointer<UInt8>, _ o: Int, _ v: Int64) {
    let u = UInt64(bitPattern: v)
    for i in 0..<8 { p[o + i] = UInt8(truncatingIfNeeded: u >> UInt64(8 * i)) }
  }

  static func writeHeader(
    _ p: UnsafeMutablePointer<UInt8>, itemID: Int64, sampleRate: Int, totalFrames: Int
  ) {
    for i in 0..<4 { p[i] = magic[i] }
    putI32(p, 4, formatVersion)
    putI64(p, 8, itemID)
    putI32(p, 16, Int32(truncatingIfNeeded: sampleRate))
    putI32(p, 20, Int32(truncatingIfNeeded: totalFrames))
    putU16(p, 24, UInt16(blockFrames))
    p[26] = UInt8(numStems)
    p[27] = 2
    putI32(p, 28, flagLinearBFP10)
  }

  static func headerData(itemID: Int64, sampleRate: Int, totalFrames: Int) -> Data {
    var d = Data(count: headerBytes)
    d.withUnsafeMutableBytes { raw in
      writeHeader(
        raw.baseAddress!.assumingMemoryBound(to: UInt8.self), itemID: itemID,
        sampleRate: sampleRate, totalFrames: totalFrames)
    }
    return d
  }

  /// Validates a header against the total byte length; returns (itemID, sampleRate, totalFrames).
  static func parseHeader(
    _ p: UnsafePointer<UInt8>, length: Int, requireNonEmpty: Bool
  ) -> (Int64, Int, Int)? {
    guard length >= headerBytes else { return nil }
    for i in 0..<4 where p[i] != magic[i] { return nil }
    guard readI32(p, 4) == formatVersion else { return nil }
    let itemID = readI64(p, 8)
    let sampleRate = Int(readI32(p, 16))
    let totalFrames = Int(readI32(p, 20))
    let blockFramesHdr = Int(readU16(p, 24))
    let stems = Int(p[26])
    let channels = Int(p[27])
    let flags = readI32(p, 28)
    guard sampleRate >= 8000, totalFrames >= (requireNonEmpty ? 1 : 0),
      blockFramesHdr == blockFrames, stems == numStems, channels == 2,
      flags == flagLinearBFP10
    else { return nil }
    let blocks = (totalFrames + blockFrames - 1) / blockFrames
    guard length >= headerBytes + blocks * blockBytes else { return nil }
    return (itemID, sampleRate, totalFrames)
  }

  private static func parse(_ data: NSData, requireNonEmpty: Bool) -> StemSeparatedTrackCache? {
    let len = data.length
    guard len >= headerBytes else { return nil }
    let p = data.bytes.assumingMemoryBound(to: UInt8.self)
    guard let (itemID, sr, frames) = parseHeader(p, length: len, requireNonEmpty: requireNonEmpty)
    else { return nil }
    return StemSeparatedTrackCache(
      storage: data, itemID: itemID, sampleRate: sr, totalFrames: frames)
  }

  /// Cheap validity check (header + size) without mapping the whole file.
  static func isValidFile(_ url: URL) -> Bool {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
      let size = (attrs[.size] as? NSNumber)?.intValue, size >= headerBytes,
      let fh = try? FileHandle(forReadingFrom: url)
    else { return false }
    defer { try? fh.close() }
    guard let hdr = try? fh.read(upToCount: headerBytes), hdr.count == headerBytes else {
      return false
    }
    return hdr.withUnsafeBytes { raw in
      parseHeader(
        raw.baseAddress!.assumingMemoryBound(to: UInt8.self), length: size, requireNonEmpty: true)
        != nil
    }
  }

  static func atomicReplace(from tmp: URL, to dst: URL) throws {
    if rename(tmp.path, dst.path) != 0 {
      let err = String(cString: strerror(errno))
      try? FileManager.default.removeItem(at: tmp)
      throw StemSeparationError.writeFailed("rename failed: \(err)")
    }
  }

  /// Encodes one block from a planar staging buffer (`stage[sc * 64 + i]`) into 820 bytes at `dst`.
  /// Same math as Android `encodeSingleBlock` (Kotlin `roundToInt` = floor(x + 0.5)).
  static func encodeStagedBlock(
    _ stage: UnsafePointer<Float>, validFrames: Int, into dst: UnsafeMutablePointer<UInt8>
  ) {
    memset(dst, 0, blockBytes)
    withUnsafeTemporaryAllocation(of: Float.self, capacity: stemChannels) { invBuf in
      let inv = invBuf.baseAddress!
      for sc in 0..<stemChannels {
        let ch = stage + sc * blockFrames
        var peak: Float = 0
        for i in 0..<validFrames {
          let a = abs(ch[i])
          if a > peak { peak = a }
        }
        let clamped = min(max(peak, 0), maxStemPeak)
        let u16 = min(max(Int((clamped * peakToU16 + 0.5).rounded(.down)), 0), 65535)
        putU16(dst, sc * 2, UInt16(u16))
        let dequantPeak = Float(u16) * u16ToPeak
        inv[sc] = dequantPeak > 1e-8 ? q10Max / dequantPeak : 0
      }
      let msbBase = scaleHeaderBytes
      let lsbBase = scaleHeaderBytes + msbBytes
      for i in 0..<validFrames {
        let elemBase = i * stemChannels
        for sc in 0..<stemChannels {
          let iv = inv[sc]
          if iv > 0 {
            let raw = stage[sc * blockFrames + i]
            var q10 = 0
            if raw.isFinite {
              let x = min(max(raw * iv, -q10Max), q10Max)
              q10 = Int((x + 0.5).rounded(.down))
            }
            let e = elemBase + sc
            dst[msbBase + e] = UInt8(bitPattern: Int8(truncatingIfNeeded: q10 >> 2))
            let lsb = q10 & 0x03
            if lsb != 0 {
              dst[lsbBase + (e >> 2)] |= UInt8(lsb << ((e & 3) << 1))
            }
          }
        }
      }
    }
  }
}

/// Streams BFP10 blocks to `<dest>.tmp` while separation runs, so stems never sit in memory.
final class StemFileStreamWriter {
  private let url: URL
  private let totalFrames: Int
  private let handle: FileHandle
  private var stage = [Float](repeating: 0, count: StemSeparatedTrackCache.stemChannels * 64)
  private var block = [UInt8](repeating: 0, count: StemSeparatedTrackCache.blockBytes)
  private var pending = Data()
  private var staged = 0
  private var framesWritten = 0
  private var closed = false

  init(url: URL, itemID: Int64, sampleRate: Int, totalFrames: Int) throws {
    self.url = url
    self.totalFrames = totalFrames
    let fm = FileManager.default
    try? fm.removeItem(at: url)
    guard fm.createFile(atPath: url.path, contents: nil) else {
      throw StemSeparationError.writeFailed("Cannot create \(url.lastPathComponent)")
    }
    handle = try FileHandle(forWritingTo: url)
    pending.append(
      StemSeparatedTrackCache.headerData(
        itemID: itemID, sampleRate: sampleRate, totalFrames: totalFrames))
  }

  /// Appends `count` frames from 10 planar stem-channel buffers (file order).
  func append(_ channels: [UnsafeMutablePointer<Float>], count: Int) throws {
    var i = 0
    while i < count {
      let take = min(64 - staged, count - i)
      stage.withUnsafeMutableBufferPointer { st in
        for sc in 0..<10 {
          let dst = st.baseAddress! + sc * 64 + staged
          let src = channels[sc] + i
          for k in 0..<take { dst[k] = src[k] }
        }
      }
      staged += take
      i += take
      if staged == 64 { try encodeStaged() }
    }
  }

  private func encodeStaged() throws {
    let valid = staged
    stage.withUnsafeBufferPointer { st in
      block.withUnsafeMutableBufferPointer { b in
        StemSeparatedTrackCache.encodeStagedBlock(
          st.baseAddress!, validFrames: valid, into: b.baseAddress!)
      }
    }
    pending.append(contentsOf: block)
    framesWritten += valid
    staged = 0
    if pending.count >= 1 << 18 { try flush() }
  }

  private func flush() throws {
    guard !pending.isEmpty else { return }
    try handle.write(contentsOf: pending)
    pending.removeAll(keepingCapacity: true)
  }

  /// Flushes, closes and verifies the size. The caller renames the file into place.
  func finish() throws {
    if staged > 0 { try encodeStaged() }
    try flush()
    try handle.close()
    closed = true
    guard framesWritten == totalFrames else {
      throw StemSeparationError.writeFailed("Incomplete stems: \(framesWritten) != \(totalFrames)")
    }
  }

  func abort() {
    if !closed {
      closed = true
      try? handle.close()
    }
    try? FileManager.default.removeItem(at: url)
  }
}

// MARK: - Engine status / errors

public enum StemJobStatus: Equatable, Sendable {
  case idle
  case checkingModel
  case downloadingModel(progress: Float)
  case decodingAudio
  case runningInference(chunkIndex: Int, totalChunks: Int, progress: Float)
  case ready(cacheURL: URL)
  case failed(message: String)
}

public enum StemSeparationError: Error, LocalizedError {
  case modelNotReady
  case unreadableAudio(String)
  case decodingFailed(String)
  case emptyAudio
  case inferenceFailed(String)
  case writeFailed(String)

  public var errorDescription: String? {
    switch self {
    case .modelNotReady: return L10n.t(.stemErrModelNotReady)
    case .unreadableAudio(let m): return L10n.f(.stemErrUnreadableAudio, m)
    case .decodingFailed(let m): return L10n.f(.stemErrDecodingFailed, m)
    case .emptyAudio: return L10n.t(.stemErrEmptyAudio)
    case .inferenceFailed(let m): return L10n.f(.stemErrInferenceFailed, m)
    case .writeFailed(let m): return L10n.f(.stemErrWriteFailed, m)
    }
  }
}

/// One HTDemucs forward pass over a 7.8 s segment:
/// `xt` `[1, 2, 343980]`, `x` `[1, 4, 2048, 336]` → `out_spec` `[1, 5, 4, 2048, 336]`,
/// `out_wave` `[1, 5, 2, 343980]` (stems `[VOCALS, GUITAR, BASS, DRUMS, OTHER]`).
public typealias HtdemucsSegmentRunner = (
  _ xt: UnsafeBufferPointer<Float>, _ x: UnsafeBufferPointer<Float>,
  _ outSpec: UnsafeMutableBufferPointer<Float>, _ outWave: UnsafeMutableBufferPointer<Float>
) throws -> Void

// MARK: - Engine

/// Offline on-device 5-stem separator powered by Meta Research's `htdemucs_6s.onnx`, executed by
/// the in-process Accelerate ONNX executor (`OnnxModel`). Mirrors Android `StemSeparationEngine`:
/// 7.8 s segments, overlap 0.25, triangular transition weights, exact `_spec` / `_ispec`, streamed
/// BFP10 `.stems` output.
public final class StemSeparationEngine: @unchecked Sendable {
  public static let sampleRate = 44100
  public static let fftSize = 4096
  public static let hopSize = 1024
  public static let cacheFilePrefix = "stems_v2_"
  public static let cacheFileExtension = "stems"
  /// Separated tracks kept on disk (LRU by modification date), like Android (~600 MB).
  public static let maxCacheBytes: Int64 = 600 * 1024 * 1024

  public let cacheDirectory: URL
  public let modelManager: StemModelManager

  private let modelLock = NSLock()
  private var loadedModel: OnnxModel?
  private var loadedModelKey: String?

  public init(
    cacheDirectory: URL = StemSeparationEngine.defaultCacheDirectory(),
    modelManager: StemModelManager = StemModelManager()
  ) {
    self.cacheDirectory = cacheDirectory
    self.modelManager = modelManager
    try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
  }

  /// `Caches/MiniPlayer/stems` (created on demand).
  public static func defaultCacheDirectory() -> URL {
    let fm = FileManager.default
    let caches =
      fm.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    let dir = caches.appendingPathComponent("MiniPlayer", isDirectory: true)
      .appendingPathComponent("stems", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  /// Lowercase hex SHA-1 of the UTF-8 bytes of `string`.
  public static func sha1Hex(_ string: String) -> String {
    SHA1.digest(Array(string.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  /// Stable 64-bit item id stored in the `.stems` header (first 8 bytes of SHA-1(track.id)).
  public static func itemID(for track: Track) -> Int64 {
    let d = SHA1.digest(Array(track.id.utf8))
    var v: UInt64 = 0
    for i in 0..<8 { v = (v << 8) | UInt64(d[i]) }
    return Int64(bitPattern: v)
  }

  /// `stems_v2_<sha1(track.id|fileSize|modifiedAtMs)>.stems`.
  public func cacheURL(for track: Track) -> URL {
    let ms = Int64((track.modifiedAt.timeIntervalSince1970 * 1000).rounded())
    let key = "\(track.id)|\(track.fileSize)|\(ms)"
    return cacheDirectory.appendingPathComponent(
      "\(Self.cacheFilePrefix)\(Self.sha1Hex(key)).\(Self.cacheFileExtension)")
  }

  /// URL of a complete, header-valid stems cache for `track`, or nil.
  public func hasCachedStems(for track: Track) -> URL? {
    let url = cacheURL(for: track)
    return StemSeparatedTrackCache.isValidFile(url) ? url : nil
  }

  public func clearStemCache() {
    let fm = FileManager.default
    guard
      let files = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)
    else { return }
    for f in files { try? fm.removeItem(at: f) }
  }

  public func cacheSizeBytes() -> Int64 {
    let fm = FileManager.default
    guard
      let files = try? fm.contentsOfDirectory(
        at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey])
    else { return 0 }
    var total: Int64 = 0
    for f in files {
      total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    return total
  }

  /// Separates `track` with the installed HTDemucs 6s model. Throws `.modelNotReady` when the
  /// model is missing (never fakes separation). Progress: `.checkingModel` → `.decodingAudio` →
  /// `.runningInference(segment x / y, smooth progress)` → `.ready`. Honors Task cancellation
  /// (throws CancellationError and deletes temporary files). Returns the existing cache if valid.
  public func separateTrack(
    _ track: Track, fileURL: URL, progress: @escaping @Sendable (StemJobStatus) -> Void
  ) async throws -> URL {
    try Task.checkCancellation()
    if let cached = hasCachedStems(for: track) {
      touch(cached)
      progress(.ready(cacheURL: cached))
      return cached
    }
    progress(.checkingModel)
    let modelURL = modelManager.modelFileURL
    guard StemModelManager.validateOnnxModelFile(modelURL) else {
      throw StemSeparationError.modelNotReady
    }
    return try await runOffCooperativePool { token in
      try self.runPipeline(track, fileURL: fileURL, progress: progress, token: token) { relay in
        try self.makeOnnxRunner(modelURL: modelURL, relay: relay, token: token)
      }
    }
  }

  /// Same pipeline as `separateTrack(_:fileURL:progress:)` with an injected segment runner
  /// (tests / tooling; Android `separateMappedPcmWithRunner`). Does not require the model.
  public func separateTrack(
    _ track: Track, fileURL: URL, segmentRunner: @escaping HtdemucsSegmentRunner,
    progress: @escaping @Sendable (StemJobStatus) -> Void
  ) async throws -> URL {
    try Task.checkCancellation()
    return try await runOffCooperativePool { token in
      try self.runPipeline(track, fileURL: fileURL, progress: progress, token: token) { _ in
        segmentRunner
      }
    }
  }

  /// Serial worker queue: the executor blocks for minutes and fans out with concurrentPerform,
  /// so it must not occupy a Swift-concurrency cooperative thread.
  private static let workQueue = DispatchQueue(
    label: "com.miniplayer.stems.separation", qos: .userInitiated)

  /// Runs `body` on `workQueue`, bridging Task cancellation into a `StemCancellationToken`.
  private func runOffCooperativePool<T>(
    _ body: @escaping (StemCancellationToken) throws -> T
  ) async throws -> T {
    let token = StemCancellationToken()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
        Self.workQueue.async {
          do {
            if token.isCancelled { throw CancellationError() }
            cont.resume(returning: try body(token))
          } catch {
            cont.resume(throwing: token.isCancelled ? CancellationError() : error)
          }
        }
      }
    } onCancel: {
      token.cancel()
    }
  }

  private func runPipeline(
    _ track: Track, fileURL: URL, progress: @escaping @Sendable (StemJobStatus) -> Void,
    token: StemCancellationToken,
    makeRunner: (SegmentProgressRelay) throws -> HtdemucsSegmentRunner
  ) throws -> URL {
    let fm = FileManager.default
    try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    let dest = cacheURL(for: track)
    pruneCacheDirectory(keeping: dest)
    let pcmURL = cacheDirectory.appendingPathComponent(dest.lastPathComponent + ".pcm.tmp")
    defer { try? fm.removeItem(at: pcmURL) }

    progress(.decodingAudio)
    let frames = try Self.decodeToStereo44k(
      fileURL, pcmURL: pcmURL, isCancelled: { token.isCancelled })
    try token.check()
    guard frames > 0 else { throw StemSeparationError.emptyAudio }
    let pcm: NSData
    do {
      pcm = try NSData(contentsOf: pcmURL, options: .alwaysMapped)
    } catch {
      throw StemSeparationError.decodingFailed(error.localizedDescription)
    }
    guard pcm.length >= frames * 2 * MemoryLayout<Float>.size else {
      throw StemSeparationError.decodingFailed(L10n.t(.stemErrPcmIncomplete))
    }

    let relay = SegmentProgressRelay(progress: progress)
    let runner = try makeRunner(relay)
    try Self.separateMappedPcmWithRunner(
      interleavedStereo: pcm.bytes.assumingMemoryBound(to: Float.self), totalFrames: frames,
      itemID: Self.itemID(for: track), outputURL: dest, segmentRunner: runner,
      onSegmentProgress: { seg, total, frac in
        try token.check()
        relay.begin(segment: seg, of: total, baseProgress: frac)
      }, isCancelled: { token.isCancelled })
    guard StemSeparatedTrackCache.isValidFile(dest) else {
      throw StemSeparationError.writeFailed(L10n.t(.stemErrCacheVerifyFailed))
    }
    progress(.ready(cacheURL: dest))
    return dest
  }

  /// Exact `demucs.apply.apply_model` overlapping-segment separation (L = 343,980,
  /// overlap 0.25, stride 257,985, triangular weights, `TensorChunk.padded` + `center_trim`) over
  /// interleaved 44.1 kHz stereo float PCM, streaming BFP10 blocks to `outputURL` (atomic rename).
  /// `onSegmentProgress(segment (1-based), totalSegments, overallFraction)` runs before and after
  /// each segment and may throw to cancel.
  public static func separateMappedPcmWithRunner(
    interleavedStereo pcm: UnsafePointer<Float>, totalFrames: Int, itemID: Int64, outputURL: URL,
    segmentRunner: HtdemucsSegmentRunner,
    onSegmentProgress: (_ segment: Int, _ totalSegments: Int, _ progress: Float) throws -> Void = {
      _, _, _ in
    },
    isCancelled: () -> Bool = { false }
  ) throws {
    func cancelled() -> Bool { Task.isCancelled || isCancelled() }
    guard totalFrames > 0 else { throw StemSeparationError.emptyAudio }
    let segLen = HtdemucsStft.segmentSamples
    let stride = HtdemucsStft.defaultStride
    let numStems = HtdemucsStft.numAppStems
    let totalSegments = max(1, (totalFrames + stride - 1) / stride)
    let specCount = 4 * HtdemucsStft.freqBins * HtdemucsStft.segmentFrames
    let waveStride = 2 * segLen
    let blockFrames = StemSeparatedTrackCache.blockFrames
    let accCap = segLen + blockFrames * 2

    let weight = HtdemucsStft.triangularSegmentWeight(segLen)
    let scratch = HtdemucsStft.Scratch()
    func alloc(_ n: Int) -> UnsafeMutablePointer<Float> {
      let p = UnsafeMutablePointer<Float>.allocate(capacity: n)
      p.initialize(repeating: 0, count: n)
      return p
    }
    let xt = alloc(2 * segLen)  // [L | R] = segment input
    let specIn = alloc(specCount)
    let outSpec = alloc(numStems * specCount)
    let outWave = alloc(numStems * waveStride)
    let stemL = alloc(segLen)
    let stemR = alloc(segLen)
    let acc = (0..<(numStems * 2)).map { _ in alloc(accCap) }
    let accWeight = alloc(accCap)
    let inv = alloc(accCap)
    defer {
      for p in [xt, specIn, outSpec, outWave, stemL, stemR, accWeight, inv] { p.deallocate() }
      for p in acc { p.deallocate() }
    }

    let tmpURL = outputURL.appendingPathExtension("tmp")
    let writer = try StemFileStreamWriter(
      url: tmpURL, itemID: itemID, sampleRate: HtdemucsStft.sampleRate, totalFrames: totalFrames)

    func normalize(_ count: Int) {
      for i in 0..<count {
        let w = accWeight[i]
        inv[i] = w > 1e-8 ? 1 / w : 0
      }
      for ch in acc { vDSP_vmul(ch, 1, inv, 1, ch, 1, vDSP_Length(count)) }
    }

    func shiftLeft(_ shiftBy: Int, keep: Int) {
      for buf in acc + [accWeight] {
        if keep > 0 { memmove(buf, buf + shiftBy, keep * MemoryLayout<Float>.size) }
        (buf + keep).initialize(repeating: 0, count: shiftBy)
      }
    }

    do {
      var accBase = 0
      var segIndex = 0
      var offset = 0
      let segL = xt
      let segR = xt + segLen
      while offset < totalFrames {
        if cancelled() { throw CancellationError() }
        let segNum = segIndex + 1
        try onSegmentProgress(segNum, totalSegments, Float(segIndex) / Float(totalSegments))

        let chunkLength = min(totalFrames - offset, segLen)
        let win = HtdemucsStft.centeredChunkWindow(
          totalFrames: totalFrames, offset: offset, chunkLength: chunkLength, targetLength: segLen)
        segL.initialize(repeating: 0, count: segLen)
        segR.initialize(repeating: 0, count: segLen)
        let copyCount = win.sourceEndFrame - win.sourceStartFrame
        if copyCount > 0 {
          let src = pcm + win.sourceStartFrame * 2
          // De-interleave L/R with strided copies.
          cblas_scopy(Int32(copyCount), src, 2, segL + win.padLeftFrames, 1)
          cblas_scopy(Int32(copyCount), src + 1, 2, segR + win.padLeftFrames, 1)
        }

        HtdemucsStft.specCacStereo(
          left: segL, right: segR, length: segLen, out: specIn, scratch: scratch)

        try segmentRunner(
          UnsafeBufferPointer(start: xt, count: 2 * segLen),
          UnsafeBufferPointer(start: specIn, count: specCount),
          UnsafeMutableBufferPointer(start: outSpec, count: numStems * specCount),
          UnsafeMutableBufferPointer(start: outWave, count: numStems * waveStride))
        if cancelled() { throw CancellationError() }

        let localStart = offset - accBase
        let trim = win.centerTrimOffset
        weight.withUnsafeBufferPointer { wb in
          let w = wb.baseAddress!
          let aw = accWeight + localStart
          vDSP_vadd(aw, 1, w, 1, aw, 1, vDSP_Length(chunkLength))
          for s in 0..<numStems {
            HtdemucsStft.ispecCacStereoStem(
              spec: outSpec + s * specCount, length: segLen, outLeft: stemL, outRight: stemR,
              addWave: outWave + s * waveStride, scratch: scratch)
            let dl = acc[s * 2] + localStart
            let dr = acc[s * 2 + 1] + localStart
            vDSP_vma(stemL + trim, 1, w, 1, dl, 1, dl, 1, vDSP_Length(chunkLength))
            vDSP_vma(stemR + trim, 1, w, 1, dr, 1, dr, 1, vDSP_Length(chunkLength))
          }
        }

        let nextOffset = offset + stride
        if nextOffset < totalFrames {
          // Flush complete 64-frame blocks strictly before the next segment's start.
          let safeEnd = (nextOffset / blockFrames) * blockFrames
          let flushCount = safeEnd - accBase
          if flushCount > 0 {
            normalize(flushCount)
            try writer.append(acc, count: flushCount)
            let remainingValid = (offset + chunkLength) - safeEnd
            shiftLeft(flushCount, keep: max(0, remainingValid))
            accBase = safeEnd
          }
        } else {
          let finalRemaining = totalFrames - accBase
          if finalRemaining > 0 {
            normalize(finalRemaining)
            try writer.append(acc, count: finalRemaining)
            accBase = totalFrames
          }
        }
        segIndex += 1
        offset = nextOffset
        try onSegmentProgress(segNum, totalSegments, Float(segIndex) / Float(totalSegments))
      }
      try writer.finish()
      if cancelled() { throw CancellationError() }
      try StemSeparatedTrackCache.atomicReplace(from: tmpURL, to: outputURL)
    } catch {
      writer.abort()
      throw error
    }
  }

  // MARK: Model execution

  private func loadModel(_ url: URL) throws -> OnnxModel {
    let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
    let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    let key = "\(url.path)|\(mtime)|\(size)"
    modelLock.lock()
    defer { modelLock.unlock() }
    if let m = loadedModel, loadedModelKey == key { return m }
    loadedModel = nil
    do {
      let m = try OnnxModel(contentsOf: url)
      loadedModel = m
      loadedModelKey = key
      return m
    } catch {
      throw StemSeparationError.inferenceFailed(
        L10n.f(.stemErrModelLoadFailed, error.localizedDescription))
    }
  }

  private func makeOnnxRunner(
    modelURL: URL, relay: SegmentProgressRelay, token: StemCancellationToken
  ) throws
    -> HtdemucsSegmentRunner
  {
    let model = try loadModel(modelURL)
    let segLen = HtdemucsStft.segmentSamples
    let nodes = max(1, model.executedNodeCount)
    return { xt, x, outSpec, outWave in
      var done = 0
      do {
        try model.run(
          floatInputs: [
            "xt": (shape: [1, 2, segLen], data: xt),
            "x": (shape: [1, 4, HtdemucsStft.freqBins, HtdemucsStft.segmentFrames], data: x),
          ],
          outputs: ["out_spec": outSpec, "out_wave": outWave],
          shouldCancel: {
            done += 1
            relay.update(fraction: Float(done) / Float(nodes))
            return token.isCancelled
          })
      } catch let e as CancellationError {
        throw e
      } catch {
        throw StemSeparationError.inferenceFailed(error.localizedDescription)
      }
    }
  }

  // MARK: Cache housekeeping

  private func touch(_ url: URL) {
    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
  }

  /// Deletes orphaned temp files and evicts least-recently-used `.stems` beyond `maxCacheBytes`.
  private func pruneCacheDirectory(keeping keep: URL) {
    let fm = FileManager.default
    let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
    guard
      let files = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: keys)
    else { return }
    var stems: [(url: URL, size: Int64, date: Date)] = []
    for f in files {
      if f.pathExtension == "tmp" {
        try? fm.removeItem(at: f)
        continue
      }
      guard f.pathExtension == Self.cacheFileExtension,
        f.lastPathComponent != keep.lastPathComponent
      else { continue }
      let v = try? f.resourceValues(forKeys: Set(keys))
      stems.append((f, Int64(v?.fileSize ?? 0), v?.contentModificationDate ?? .distantPast))
    }
    var total = stems.reduce(Int64(0)) { $0 + $1.size }
    for entry in stems.sorted(by: { $0.date < $1.date }) {
      if total <= Self.maxCacheBytes { break }
      if (try? fm.removeItem(at: entry.url)) != nil { total -= entry.size }
    }
  }

  // MARK: Decoding

  /// Streams `url` through AVAudioConverter to interleaved 44.1 kHz stereo float32 in `pcmURL`.
  /// Returns the number of frames written.
  static func decodeToStereo44k(
    _ url: URL, pcmURL: URL, isCancelled: () -> Bool = { false }
  ) throws -> Int {
    let file: AVAudioFile
    do {
      file = try PlayableAudioSource.openAudioFile(url)
    } catch {
      throw StemSeparationError.unreadableAudio(error.localizedDescription)
    }
    let inFormat = file.processingFormat
    let inChannels = Int(inFormat.channelCount)
    guard inChannels >= 1, inFormat.sampleRate > 0 else {
      throw StemSeparationError.unreadableAudio(L10n.t(.stemErrUnsupportedAudioFormat))
    }
    let outChannels: AVAudioChannelCount = inChannels == 1 ? 1 : 2
    guard
      let outFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: outChannels,
        interleaved: false),
      let converter = AVAudioConverter(from: inFormat, to: outFormat)
    else {
      throw StemSeparationError.decodingFailed(L10n.t(.stemErrCreateConverterFailed))
    }
    if inChannels > 2 { converter.downmix = true }
    converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue

    let inCapacity: AVAudioFrameCount = 16384
    let outCapacity =
      AVAudioFrameCount(Double(inCapacity) * Double(sampleRate) / inFormat.sampleRate) + 2048
    guard let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: inCapacity),
      let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity)
    else {
      throw StemSeparationError.decodingFailed(L10n.t(.stemErrAllocBufferFailed))
    }

    let fm = FileManager.default
    try? fm.removeItem(at: pcmURL)
    guard fm.createFile(atPath: pcmURL.path, contents: nil) else {
      throw StemSeparationError.writeFailed(L10n.t(.stemErrCreatePcmFailed))
    }
    let handle = try FileHandle(forWritingTo: pcmURL)
    defer { try? handle.close() }

    var interleaved = [Float](repeating: 0, count: Int(outCapacity) * 2)
    var total = 0
    var inputDone = false
    var readFailure: Error?
    var writeFailure: Error?
    while true {
      if Task.isCancelled || isCancelled() { throw CancellationError() }
      outBuffer.frameLength = 0
      var convError: NSError?
      let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
        if inputDone {
          outStatus.pointee = .endOfStream
          return nil
        }
        do {
          try file.read(into: inBuffer, frameCount: inCapacity)
        } catch {
          readFailure = error
          inBuffer.frameLength = 0
        }
        if inBuffer.frameLength == 0 {
          inputDone = true
          outStatus.pointee = .endOfStream
          return nil
        }
        outStatus.pointee = .haveData
        return inBuffer
      }
      if status == .error {
        throw StemSeparationError.decodingFailed(
          convError?.localizedDescription ?? L10n.t(.stemErrConverterFailed))
      }
      let n = Int(outBuffer.frameLength)
      if n > 0, let ch = outBuffer.floatChannelData {
        let l = ch[0]
        let r = outChannels > 1 ? ch[1] : ch[0]
        interleaved.withUnsafeMutableBufferPointer { dst in
          for i in 0..<n {
            dst[2 * i] = l[i]
            dst[2 * i + 1] = r[i]
          }
          let data = Data(
            bytesNoCopy: dst.baseAddress!, count: n * 2 * MemoryLayout<Float>.size,
            deallocator: .none)
          do {
            try handle.write(contentsOf: data)
          } catch {
            writeFailure = error
          }
        }
        if let e = writeFailure { throw StemSeparationError.writeFailed(e.localizedDescription) }
        total += n
      }
      if status == .endOfStream || (n == 0 && inputDone) { break }
    }
    if total == 0, let e = readFailure {
      throw StemSeparationError.decodingFailed(e.localizedDescription)
    }
    return total
  }
}

/// Thread-safe cancellation flag bridged from Swift-concurrency Task cancellation.
final class StemCancellationToken: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false

  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  func cancel() {
    lock.lock()
    cancelled = true
    lock.unlock()
  }

  func check() throws {
    if isCancelled { throw CancellationError() }
  }
}

/// Converts per-segment + per-node progress into throttled `.runningInference` statuses.
final class SegmentProgressRelay: @unchecked Sendable {
  private let progress: @Sendable (StemJobStatus) -> Void
  private let lock = NSLock()
  private var segment = 0
  private var total = 1
  private var base: Float = 0
  private var lastSent: Float = -1

  init(progress: @escaping @Sendable (StemJobStatus) -> Void) {
    self.progress = progress
  }

  /// Called by the segment loop before/after each segment (`baseProgress` = segIndex / total).
  func begin(segment: Int, of total: Int, baseProgress: Float) {
    lock.lock()
    self.segment = segment
    self.total = max(1, total)
    base = baseProgress
    lastSent = baseProgress
    lock.unlock()
    progress(
      .runningInference(chunkIndex: segment, totalChunks: max(1, total), progress: baseProgress))
  }

  /// Intra-segment fraction (0...1) from the model executor; throttled to 0.5 % steps.
  func update(fraction: Float) {
    lock.lock()
    let p = min(base + min(max(fraction, 0), 1) / Float(total), 0.999)
    let send = p - lastSent >= 0.005
    if send { lastSent = p }
    let seg = segment
    let tot = total
    lock.unlock()
    if send { progress(.runningInference(chunkIndex: seg, totalChunks: tot, progress: p)) }
  }
}

// MARK: - SHA-1 (cache keys only; not for security)

enum SHA1 {
  static func digest(_ message: [UInt8]) -> [UInt8] {
    var h0: UInt32 = 0x6745_2301
    var h1: UInt32 = 0xEFCD_AB89
    var h2: UInt32 = 0x98BA_DCFE
    var h3: UInt32 = 0x1032_5476
    var h4: UInt32 = 0xC3D2_E1F0
    var m = message
    let bitLength = UInt64(message.count) &* 8
    m.append(0x80)
    while m.count % 64 != 56 { m.append(0) }
    for i in (0..<8).reversed() { m.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(i * 8))) }

    @inline(__always) func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }

    var w = [UInt32](repeating: 0, count: 80)
    var chunk = 0
    while chunk < m.count {
      for i in 0..<16 {
        let o = chunk + 4 * i
        w[i] =
          (UInt32(m[o]) << 24) | (UInt32(m[o + 1]) << 16) | (UInt32(m[o + 2]) << 8)
          | UInt32(m[o + 3])
      }
      for i in 16..<80 { w[i] = rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1) }
      var a = h0
      var b = h1
      var c = h2
      var d = h3
      var e = h4
      for i in 0..<80 {
        let f: UInt32
        let k: UInt32
        switch i {
        case 0..<20:
          f = (b & c) | (~b & d)
          k = 0x5A82_7999
        case 20..<40:
          f = b ^ c ^ d
          k = 0x6ED9_EBA1
        case 40..<60:
          f = (b & c) | (b & d) | (c & d)
          k = 0x8F1B_BCDC
        default:
          f = b ^ c ^ d
          k = 0xCA62_C1D6
        }
        let temp = rotl(a, 5) &+ f &+ e &+ k &+ w[i]
        e = d
        d = c
        c = rotl(b, 30)
        b = a
        a = temp
      }
      h0 = h0 &+ a
      h1 = h1 &+ b
      h2 = h2 &+ c
      h3 = h3 &+ d
      h4 = h4 &+ e
      chunk += 64
    }
    var out = [UInt8]()
    out.reserveCapacity(20)
    for h in [h0, h1, h2, h3, h4] {
      out.append(UInt8(truncatingIfNeeded: h >> 24))
      out.append(UInt8(truncatingIfNeeded: h >> 16))
      out.append(UInt8(truncatingIfNeeded: h >> 8))
      out.append(UInt8(truncatingIfNeeded: h))
    }
    return out
  }
}

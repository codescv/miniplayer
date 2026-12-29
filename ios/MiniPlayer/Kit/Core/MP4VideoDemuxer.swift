// Pure-Swift ISOBMFF (MP4 / M4V / MOV) probe and streaming video demuxer.
//
// - `MP4VideoProbe.probe(url:)` reads only the top-level box headers and the
//   `moov` box (never `mdat`) to report the video FourCC (`vp09`, `vp08`,
//   `av01`, `avc1`, `hvc1`, ...), its `vpcC` / `av1C` / `colr` configuration,
//   coded and display size (`tkhd` rotation), duration and the audio codec.
// - `MP4VideoDemuxer` expands the full video sample table (`stts`, `ctts`,
//   `stss`, `stsc`, `stsz` / `stz2`, `stco` / `co64`, `elst`, `mdhd` / `mvhd`)
//   and reads compressed frames on demand with POSIX `pread`, so even a
//   multi-GB file is never loaded into memory.
//
// Stock `AVPlayer` cannot play VP9 / VP8 (and AV1 without hardware support)
// inside MP4 on iOS; this is the container half of MiniPlayer's own decoder.

import Foundation

/// Saturating Double → Int64 (corrupt 64-bit durations must not trap).
@inline(__always)
func mp4ClampedInt64(_ v: Double) -> Int64 {
  guard v.isFinite else { return 0 }
  if v >= 9.2e18 { return Int64.max / 2 }
  if v <= -9.2e18 { return Int64.min / 2 }
  return Int64(v.rounded())
}

/// Upper bound on samples per track (24 h at 240 fps); larger counts are corrupt.
let mp4MaxSampleCount = 20_000_000

public enum MP4Error: Error, Equatable {
  case unreadable
  case notISOBMFF
  case missingMovieBox
  case noVideoTrack
  case noAudioTrack
  case malformed(String)
}

// MARK: - Public models

public enum MP4VideoCodec: String, Sendable, Equatable {
  case vp8, vp9, av1, h264, hevc, other

  public init(fourCC: String) {
    switch fourCC {
    case "vp08": self = .vp8
    case "vp09": self = .vp9
    case "av01": self = .av1
    case "avc1", "avc3": self = .h264
    case "hvc1", "hev1", "dvh1", "dvhe": self = .hevc
    default: self = .other
    }
  }

  /// Codecs that stock `AVPlayer` cannot play from MP4 on iOS (decoded by MiniPlayer's hybrid
  /// VideoToolbox + libvpx / dav1d decoder instead).
  public var requiresCustomDecoder: Bool { self == .vp8 || self == .vp9 || self == .av1 }
}

/// `colr` (`nclx` / `nclc`) colour description, ISO/IEC 23091-4 code points.
public struct MP4ColorInformation: Equatable, Sendable {
  public var colorPrimaries: UInt16
  public var transferCharacteristics: UInt16
  public var matrixCoefficients: UInt16
  public var fullRange: Bool

  public init(
    colorPrimaries: UInt16, transferCharacteristics: UInt16, matrixCoefficients: UInt16,
    fullRange: Bool
  ) {
    self.colorPrimaries = colorPrimaries
    self.transferCharacteristics = transferCharacteristics
    self.matrixCoefficients = matrixCoefficients
    self.fullRange = fullRange
  }

  /// BT.709 limited range (the overwhelmingly common HD default).
  public static let bt709 = MP4ColorInformation(
    colorPrimaries: 1, transferCharacteristics: 1, matrixCoefficients: 1, fullRange: false)
}

/// VP codec configuration record (`vpcC`, VP9 / VP8 in ISOBMFF).
public struct MP4VPCodecConfiguration: Equatable, Sendable {
  public var version: UInt8
  public var profile: UInt8
  public var level: UInt8
  public var bitDepth: UInt8
  public var chromaSubsampling: UInt8
  public var fullRange: Bool
  public var colorPrimaries: UInt8
  public var transferCharacteristics: UInt8
  public var matrixCoefficients: UInt8

  /// The 12-byte version-1 FullBox payload VideoToolbox expects under
  /// `SampleDescriptionExtensionAtoms["vpcC"]` (same layout as Hamplayer's
  /// `SetVPCodecConfigurationRecord`).
  public var videoToolboxPayload: Data {
    var b = [UInt8](repeating: 0, count: 12)
    b[0] = 1
    b[4] = profile
    b[5] = level
    b[6] = (bitDepth << 4) | ((chromaSubsampling & 0x7) << 1) | (fullRange ? 1 : 0)
    b[7] = colorPrimaries
    b[8] = transferCharacteristics
    b[9] = matrixCoefficients
    return Data(b)
  }

  /// Parses a `vpcC` box body (FullBox header included).
  static func parse(_ r: ByteReader, _ range: Range<Int>) -> MP4VPCodecConfiguration? {
    guard range.count >= 8 else { return nil }
    let o = range.lowerBound
    let version = r.u8(o)
    let profile = r.u8(o + 4)
    let level = r.u8(o + 5)
    if version >= 1 {
      let packed = r.u8(o + 6)
      guard range.count >= 10 else { return nil }
      return MP4VPCodecConfiguration(
        version: version, profile: profile, level: level, bitDepth: packed >> 4,
        chromaSubsampling: (packed >> 1) & 0x7, fullRange: packed & 1 == 1,
        colorPrimaries: r.u8(o + 7), transferCharacteristics: r.u8(o + 8),
        matrixCoefficients: r.u8(o + 9))
    }
    // Version 0 (pre-standard draft): bitDepth:4 colorSpace:4, chroma:4 transfer:3 range:1.
    let a = r.u8(o + 6)
    let b = r.u8(o + 7)
    return MP4VPCodecConfiguration(
      version: 0, profile: profile, level: level, bitDepth: a >> 4,
      chromaSubsampling: b >> 4, fullRange: b & 1 == 1, colorPrimaries: 2,
      transferCharacteristics: 2, matrixCoefficients: 2)
  }
}

/// AV1 codec configuration record (`av1C`).
public struct MP4AV1CodecConfiguration: Equatable, Sendable {
  /// Raw `av1C` payload (marker/version byte onwards, config OBUs included), passed verbatim to
  /// VideoToolbox.
  public var payload: Data
  public var seqProfile: UInt8
  public var seqLevelIdx0: UInt8
  public var seqTier0: UInt8
  public var highBitdepth: Bool
  public var twelveBit: Bool
  public var monochrome: Bool
  public var chromaSubsamplingX: Bool
  public var chromaSubsamplingY: Bool
  public var chromaSamplePosition: UInt8
  public var configOBUs: Data

  public var bitDepth: Int { twelveBit ? 12 : (highBitdepth ? 10 : 8) }

  static func parse(_ r: ByteReader, _ range: Range<Int>) -> MP4AV1CodecConfiguration? {
    guard range.count >= 4 else { return nil }
    let o = range.lowerBound
    let b0 = r.u8(o)
    guard b0 & 0x80 != 0 else { return nil }  // marker bit
    let b1 = r.u8(o + 1)
    let b2 = r.u8(o + 2)
    return MP4AV1CodecConfiguration(
      payload: r.data(range), seqProfile: b1 >> 5, seqLevelIdx0: b1 & 0x1F,
      seqTier0: b2 >> 7, highBitdepth: (b2 >> 6) & 1 == 1, twelveBit: (b2 >> 5) & 1 == 1,
      monochrome: (b2 >> 4) & 1 == 1, chromaSubsamplingX: (b2 >> 3) & 1 == 1,
      chromaSubsamplingY: (b2 >> 2) & 1 == 1, chromaSamplePosition: b2 & 0x3,
      configOBUs: r.data((o + 4)..<range.upperBound))
  }
}

/// 2D part of the `tkhd` transformation matrix (`a b c d tx ty`).
public struct MP4Matrix: Equatable, Sendable {
  public var a, b, c, d, tx, ty: Double

  public static let identity = MP4Matrix(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

  public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
    (self.a, self.b, self.c, self.d, self.tx, self.ty) = (a, b, c, d, tx, ty)
  }

  /// Clockwise rotation in UIKit (y-down) coordinates, snapped to 0/90/180/270
  /// (`AVAssetTrack.preferredTransform` convention: iPhone portrait = 90).
  public var rotationDegrees: Int {
    let deg = atan2(b, a) * 180 / .pi
    let snapped = Int((deg / 90).rounded()) * 90
    return ((snapped % 360) + 360) % 360
  }
}

public struct MP4VideoTrackInfo: Equatable, Sendable {
  public var trackID: UInt32
  public var fourCC: String
  public var codec: MP4VideoCodec
  /// Coded size from the visual sample entry.
  public var width: Int
  public var height: Int
  public var matrix: MP4Matrix
  public var rotationDegrees: Int
  public var timescale: UInt32
  public var durationMs: Int64
  public var sampleCount: Int
  public var vpcC: MP4VPCodecConfiguration?
  public var av1C: MP4AV1CodecConfiguration?
  public var colr: MP4ColorInformation?

  /// Size after applying the `tkhd` rotation (what the viewer sees).
  public var displayWidth: Int { rotationDegrees % 180 == 0 ? width : height }
  public var displayHeight: Int { rotationDegrees % 180 == 0 ? height : width }

  public var bitDepth: Int {
    if let vpcC, vpcC.bitDepth > 0 { return Int(vpcC.bitDepth) }
    if let av1C { return av1C.bitDepth }
    return 8
  }

  /// Colour description: `vpcC` (when specified) → `colr` → BT.709 limited.
  public var effectiveColor: MP4ColorInformation {
    if let vpcC, vpcC.version >= 1, vpcC.colorPrimaries != 2 || vpcC.matrixCoefficients != 2 {
      return MP4ColorInformation(
        colorPrimaries: UInt16(vpcC.colorPrimaries),
        transferCharacteristics: UInt16(vpcC.transferCharacteristics),
        matrixCoefficients: UInt16(vpcC.matrixCoefficients), fullRange: vpcC.fullRange)
    }
    if let colr { return colr }
    if let vpcC {
      return MP4ColorInformation(
        colorPrimaries: 1, transferCharacteristics: 1, matrixCoefficients: 1,
        fullRange: vpcC.fullRange)
    }
    return .bt709
  }
}

public struct MP4AudioTrackInfo: Equatable, Sendable {
  public var trackID: UInt32
  public var fourCC: String
  public var channelCount: Int
  public var sampleRate: Double
  public var timescale: UInt32
  public var durationMs: Int64
  public var sampleCount: Int
}

public struct MP4ProbeResult: Equatable, Sendable {
  public var majorBrand: String
  public var durationMs: Int64
  public var video: MP4VideoTrackInfo?
  public var audio: MP4AudioTrackInfo?

  public var hasVideoTrack: Bool { video != nil }
  /// True when stock `AVPlayer` cannot render this file's video track.
  public var requiresCustomVideoDecoder: Bool { video?.codec.requiresCustomDecoder ?? false }
}

// MARK: - Probe

public enum MP4VideoProbe {
  /// Probes `url` (moov only). Nil when the file is not ISOBMFF or has no parsable `moov`.
  public static func probe(url: URL) -> MP4ProbeResult? {
    guard let movie = try? MP4Movie.parse(url: url) else { return nil }
    return movie.probeResult()
  }
}

// MARK: - Demuxer

/// One compressed video sample (decode order).
public struct MP4VideoSample: Equatable, Sendable {
  public let offset: Int64
  public let size: Int
  /// Decode timestamp in media timescale ticks.
  public let decodeTime: Int64
  /// Presentation timestamp in media timescale ticks, edit-list adjusted.
  public let presentationTime: Int64
  public let isSync: Bool
}

/// Streaming video demuxer: immutable after init, so `readSample` can be called from any (single)
/// decode thread while the main thread queries timing.
public final class MP4VideoDemuxer: @unchecked Sendable {
  public let probe: MP4ProbeResult
  public let track: MP4VideoTrackInfo
  public let samples: [MP4VideoSample]
  public let keyframeIndices: [Int]
  public let timescale: Int64
  /// Average frame duration (ms), used for display pacing.
  public let averageFrameDurationMs: Double
  private let reader: MP4FileReader
  private let ptsMs: [Double]
  private let monotonicPTS: Bool

  public init(url: URL) throws {
    let movie = try MP4Movie.parse(url: url)
    guard let result = movie.probeResult(), let video = result.video,
      let parsed = movie.tracks.first(where: { $0.trackID == video.trackID })
    else { throw MP4Error.noVideoTrack }
    let table = try parsed.sampleTable(movie.bytes)
    guard !table.isEmpty else { throw MP4Error.malformed("empty video sample table") }
    probe = result
    track = video
    reader = movie.reader
    timescale = Int64(max(1, parsed.timescale))
    let editOffset = parsed.editOffsetTicks(movieTimescale: movie.movieTimescale)
    var out: [MP4VideoSample] = []
    out.reserveCapacity(table.count)
    var keys: [Int] = []
    for (i, s) in table.enumerated() {
      out.append(
        MP4VideoSample(
          offset: s.offset, size: s.size, decodeTime: s.dts,
          presentationTime: s.dts &+ s.ctsOffset &+ editOffset, isSync: s.isSync))
      if s.isSync { keys.append(i) }
    }
    if keys.first != 0 { keys.insert(0, at: 0) }  // Decoding must start somewhere.
    samples = out
    keyframeIndices = keys
    let scale = 1000 / Double(timescale)
    let pts = out.map { Double($0.presentationTime) * scale }
    ptsMs = pts
    monotonicPTS = zip(pts, pts.dropFirst()).allSatisfy { $0 <= $1 }
    if out.count > 1 {
      averageFrameDurationMs = max(1, (pts.last! - pts.first!) / Double(out.count - 1))
    } else {
      averageFrameDurationMs = 1000.0 / 30
    }
  }

  public var sampleCount: Int { samples.count }

  public func presentationTimeMs(ofSample i: Int) -> Double { ptsMs[i] }

  /// Index (decode order) of the last sample presented at or before `ms`; 0 when `ms` precedes the
  /// first frame.
  public func sampleIndex(forPresentationTimeMs ms: Double) -> Int {
    if monotonicPTS {
      var lo = 0
      var hi = ptsMs.count - 1
      if ms < ptsMs[0] { return 0 }
      while lo < hi {
        let mid = (lo + hi + 1) / 2
        if ptsMs[mid] <= ms { lo = mid } else { hi = mid - 1 }
      }
      return lo
    }
    var best = 0
    var bestPTS = -Double.infinity
    for (i, p) in ptsMs.enumerated() where p <= ms && p >= bestPTS {
      best = i
      bestPTS = p
    }
    return best
  }

  /// Last keyframe (stss sync sample) at or before decode index `i`.
  public func keyframeIndex(atOrBefore i: Int) -> Int {
    var lo = 0
    var hi = keyframeIndices.count - 1
    while lo < hi {
      let mid = (lo + hi + 1) / 2
      if keyframeIndices[mid] <= i { lo = mid } else { hi = mid - 1 }
    }
    return keyframeIndices[lo]
  }

  /// First keyframe strictly after decode index `i`.
  public func nextKeyframeIndex(after i: Int) -> Int? {
    keyframeIndices.first { $0 > i }
  }

  /// Reads one compressed sample with `pread` (thread-safe, no shared offset).
  public func readSample(at i: Int) throws -> Data {
    let s = samples[i]
    return try reader.readData(offset: s.offset, count: s.size)
  }
}

// MARK: - File reader

/// Random-access POSIX reader (`pread`), safe to share across threads.
final class MP4FileReader: @unchecked Sendable {
  private let fd: Int32
  let fileSize: Int64

  init(url: URL) throws {
    let fd = open(url.path, O_RDONLY)
    guard fd >= 0 else { throw MP4Error.unreadable }
    var st = stat()
    guard fstat(fd, &st) == 0 else {
      close(fd)
      throw MP4Error.unreadable
    }
    self.fd = fd
    fileSize = Int64(st.st_size)
  }

  deinit { close(fd) }

  func read(into base: UnsafeMutableRawPointer, offset: Int64, count: Int) throws {
    guard offset >= 0, count >= 0, offset <= fileSize, Int64(count) <= fileSize - offset else {
      throw MP4Error.malformed("read past end of file")
    }
    var done = 0
    while done < count {
      let n = pread(fd, base + done, count - done, off_t(offset + Int64(done)))
      if n < 0 {
        if errno == EINTR { continue }
        throw MP4Error.unreadable
      }
      if n == 0 { throw MP4Error.malformed("unexpected end of file") }
      done += n
    }
  }

  func readData(offset: Int64, count: Int) throws -> Data {
    var d = Data(count: count)
    guard count > 0 else { return d }
    try d.withUnsafeMutableBytes { raw in
      try read(into: raw.baseAddress!, offset: offset, count: count)
    }
    return d
  }

  func readBytes(offset: Int64, count: Int) throws -> [UInt8] {
    var b = [UInt8](repeating: 0, count: count)
    guard count > 0 else { return b }
    try b.withUnsafeMutableBytes { raw in
      try read(into: raw.baseAddress!, offset: offset, count: count)
    }
    return b
  }
}

// MARK: - Byte reader & box walking

struct ByteReader {
  let bytes: [UInt8]

  func u8(_ o: Int) -> UInt8 { o < bytes.count ? bytes[o] : 0 }

  func u16(_ o: Int) -> UInt16 {
    guard o + 2 <= bytes.count else { return 0 }
    return UInt16(bytes[o]) << 8 | UInt16(bytes[o + 1])
  }

  func u32(_ o: Int) -> UInt32 {
    guard o + 4 <= bytes.count else { return 0 }
    return UInt32(bytes[o]) << 24 | UInt32(bytes[o + 1]) << 16 | UInt32(bytes[o + 2]) << 8
      | UInt32(bytes[o + 3])
  }

  func i32(_ o: Int) -> Int32 { Int32(bitPattern: u32(o)) }

  func u64(_ o: Int) -> UInt64 { UInt64(u32(o)) << 32 | UInt64(u32(o + 4)) }

  func fourCC(_ o: Int) -> String {
    guard o + 4 <= bytes.count else { return "" }
    return String(decoding: bytes[o..<o + 4], as: UTF8.self)
  }

  func data(_ r: Range<Int>) -> Data {
    let lo = max(0, min(r.lowerBound, bytes.count))
    let hi = max(lo, min(r.upperBound, bytes.count))
    return Data(bytes[lo..<hi])
  }
}

struct MP4Box {
  let type: String
  /// Offset of the box header within the buffer.
  let start: Int
  let headerSize: Int
  let size: Int
  var body: Range<Int> { (start + headerSize)..<(start + size) }
  var range: Range<Int> { start..<(start + size) }
}

extension ByteReader {
  /// Child boxes inside `range` (stops at the first malformed header).
  func boxes(in range: Range<Int>) -> [MP4Box] {
    var out: [MP4Box] = []
    var pos = range.lowerBound
    while pos + 8 <= range.upperBound {
      var size = Int(u32(pos))
      let type = fourCC(pos + 4)
      var header = 8
      if size == 1 {
        guard pos + 16 <= range.upperBound else { break }
        let big = u64(pos + 8)
        guard big <= UInt64(Int.max) else { break }
        size = Int(big)
        header = 16
      } else if size == 0 {
        size = range.upperBound - pos
      }
      guard size >= header, size <= range.upperBound - pos else { break }
      out.append(MP4Box(type: type, start: pos, headerSize: header, size: size))
      pos += size
    }
    return out
  }

  func first(_ type: String, in range: Range<Int>) -> MP4Box? {
    boxes(in: range).first { $0.type == type }
  }
}

// MARK: - Movie / track parsing

struct MP4EditEntry: Equatable {
  var segmentDuration: UInt64  // movie timescale
  var mediaTime: Int64  // media timescale, -1 = empty edit
}

struct MP4RawSample {
  var offset: Int64
  var size: Int
  var dts: Int64
  var ctsOffset: Int64
  var isSync: Bool
}

struct MP4Chunk: Equatable {
  var offset: Int64
  var size: Int64
}

/// One parsed `trak` (boxes are ranges inside the shared moov buffer).
struct MP4ParsedTrack {
  var trackID: UInt32 = 0
  var handler = ""
  var matrix = MP4Matrix.identity
  var tkhdDuration: UInt64 = 0
  var timescale: UInt32 = 0
  var mediaDuration: UInt64 = 0
  var edits: [MP4EditEntry] = []
  var sampleEntryType = ""
  var sampleEntry: MP4Box?
  // Raw boxes (for stream-copy remuxing).
  var tkhd: MP4Box?
  var edts: MP4Box?
  var mdhd: MP4Box?
  var hdlr: MP4Box?
  var stsd: MP4Box?
  var stts: MP4Box?
  var ctts: MP4Box?
  var stss: MP4Box?
  var stsc: MP4Box?
  var stsz: MP4Box?
  var stz2: MP4Box?
  var stco: MP4Box?
  var co64: MP4Box?
  var sampleGroups: [MP4Box] = []  // sgpd / sbgp

  /// Media ticks to add to (dts + cts) for movie-timeline presentation.
  func editOffsetTicks(movieTimescale: UInt32) -> Int64 {
    guard !edits.isEmpty, movieTimescale > 0 else { return 0 }
    var emptyMovieTicks: UInt64 = 0
    for e in edits {
      if e.mediaTime == -1 {
        emptyMovieTicks += e.segmentDuration
        continue
      }
      let empty = mp4ClampedInt64(
        Double(emptyMovieTicks) * Double(timescale) / Double(movieTimescale))
      return empty &- e.mediaTime
    }
    return 0
  }

  var durationMs: Int64 {
    guard timescale > 0 else { return 0 }
    return mp4ClampedInt64(Double(mediaDuration) * 1000 / Double(timescale))
  }

  /// Chunk offsets in file order of `stco` / `co64`.
  func chunkOffsets(_ r: ByteReader) throws -> [Int64] {
    if let co64 {
      guard co64.body.count >= 8 else { throw MP4Error.malformed("co64") }
      let n = Int(r.u32(co64.body.lowerBound + 4))
      guard co64.body.lowerBound + 8 + n * 8 <= co64.body.upperBound else {
        throw MP4Error.malformed("co64")
      }
      return (0..<n).map { Int64(bitPattern: r.u64(co64.body.lowerBound + 8 + $0 * 8)) }
    }
    guard let stco, stco.body.count >= 8 else { throw MP4Error.malformed("missing stco") }
    let n = Int(r.u32(stco.body.lowerBound + 4))
    guard stco.body.lowerBound + 8 + n * 4 <= stco.body.upperBound else {
      throw MP4Error.malformed("stco")
    }
    return (0..<n).map { Int64(r.u32(stco.body.lowerBound + 8 + $0 * 4)) }
  }

  func sampleSizes(_ r: ByteReader) throws -> [Int] {
    if let stsz {
      guard stsz.body.count >= 12 else { throw MP4Error.malformed("stsz") }
      let o = stsz.body.lowerBound
      let fixed = Int(r.u32(o + 4))
      let n = Int(r.u32(o + 8))
      guard n <= mp4MaxSampleCount else { throw MP4Error.malformed("stsz count") }
      if fixed != 0 { return [Int](repeating: fixed, count: n) }
      guard o + 12 + n * 4 <= stsz.body.upperBound else { throw MP4Error.malformed("stsz") }
      return (0..<n).map { Int(r.u32(o + 12 + $0 * 4)) }
    }
    if let stz2 {
      guard stz2.body.count >= 12 else { throw MP4Error.malformed("stz2") }
      let o = stz2.body.lowerBound
      let field = Int(r.u8(o + 7))
      let n = Int(r.u32(o + 8))
      guard n <= mp4MaxSampleCount else { throw MP4Error.malformed("stz2 count") }
      var out: [Int] = []
      out.reserveCapacity(n)
      switch field {
      case 4:
        guard o + 12 + (n + 1) / 2 <= stz2.body.upperBound else { throw MP4Error.malformed("stz2") }
        for i in 0..<n {
          let b = r.u8(o + 12 + i / 2)
          out.append(Int(i % 2 == 0 ? b >> 4 : b & 0xF))
        }
      case 8:
        guard o + 12 + n <= stz2.body.upperBound else { throw MP4Error.malformed("stz2") }
        for i in 0..<n { out.append(Int(r.u8(o + 12 + i))) }
      case 16:
        guard o + 12 + n * 2 <= stz2.body.upperBound else { throw MP4Error.malformed("stz2") }
        for i in 0..<n { out.append(Int(r.u16(o + 12 + i * 2))) }
      default:
        throw MP4Error.malformed("stz2 field size \(field)")
      }
      return out
    }
    throw MP4Error.malformed("missing stsz")
  }

  /// (firstChunk, samplesPerChunk) runs from `stsc`.
  func sampleToChunk(_ r: ByteReader) throws -> [(firstChunk: Int, samplesPerChunk: Int)] {
    guard let stsc, stsc.body.count >= 8 else { throw MP4Error.malformed("missing stsc") }
    let o = stsc.body.lowerBound
    let n = Int(r.u32(o + 4))
    guard o + 8 + n * 12 <= stsc.body.upperBound else { throw MP4Error.malformed("stsc") }
    return (0..<n).map {
      (Int(r.u32(o + 8 + $0 * 12)), Int(r.u32(o + 8 + $0 * 12 + 4)))
    }
  }

  /// Samples per chunk for every chunk (1-based runs expanded).
  func samplesPerChunk(_ r: ByteReader, chunkCount: Int) throws -> [Int] {
    let runs = try sampleToChunk(r)
    var out = [Int](repeating: 0, count: chunkCount)
    for (i, run) in runs.enumerated() {
      let first = max(1, run.firstChunk)
      let last = i + 1 < runs.count ? runs[i + 1].firstChunk - 1 : chunkCount
      let end = min(last, chunkCount)
      guard first <= end else { continue }
      for c in first...end { out[c - 1] = run.samplesPerChunk }
    }
    return out
  }

  /// Chunk layout (offset + byte size) for stream-copy remuxing.
  func chunks(_ r: ByteReader) throws -> [MP4Chunk] {
    let offsets = try chunkOffsets(r)
    let sizes = try sampleSizes(r)
    let perChunk = try samplesPerChunk(r, chunkCount: offsets.count)
    var out: [MP4Chunk] = []
    out.reserveCapacity(offsets.count)
    var s = 0
    for (c, off) in offsets.enumerated() {
      var bytes: Int64 = 0
      for _ in 0..<min(perChunk[c], sizes.count - s) {
        bytes += Int64(sizes[s])
        s += 1
      }
      out.append(MP4Chunk(offset: off, size: bytes))
    }
    guard s == sizes.count else { throw MP4Error.malformed("stsc/stsz mismatch") }
    return out
  }

  /// Fully expanded sample table in decode order.
  func sampleTable(_ r: ByteReader) throws -> [MP4RawSample] {
    let offsets = try chunkOffsets(r)
    let sizes = try sampleSizes(r)
    let perChunk = try samplesPerChunk(r, chunkCount: offsets.count)
    let count = sizes.count
    var out: [MP4RawSample] = []
    out.reserveCapacity(count)
    // Offsets.
    var s = 0
    for (c, base) in offsets.enumerated() {
      var off = base
      for _ in 0..<min(perChunk[c], count - s) {
        out.append(MP4RawSample(offset: off, size: sizes[s], dts: 0, ctsOffset: 0, isSync: true))
        off = off &+ Int64(sizes[s])
        s += 1
      }
    }
    guard out.count == count else { throw MP4Error.malformed("stsc/stsz mismatch") }
    // Decode times (stts).
    if let stts, stts.body.count >= 8 {
      let o = stts.body.lowerBound
      let n = Int(r.u32(o + 4))
      guard o + 8 + n * 8 <= stts.body.upperBound else { throw MP4Error.malformed("stts") }
      var i = 0
      var t: Int64 = 0
      for e in 0..<n {
        let c = Int(r.u32(o + 8 + e * 8))
        let delta = Int64(r.u32(o + 8 + e * 8 + 4))
        for _ in 0..<min(c, count - i) {
          out[i].dts = t
          t = t &+ delta
          i += 1
        }
      }
      // Pad samples not covered by stts with the last delta.
      while i < count {
        out[i].dts = t
        i += 1
      }
    }
    // Composition offsets (ctts).
    if let ctts, ctts.body.count >= 8 {
      let o = ctts.body.lowerBound
      let version = r.u8(o)
      let n = Int(r.u32(o + 4))
      guard o + 8 + n * 8 <= ctts.body.upperBound else { throw MP4Error.malformed("ctts") }
      var i = 0
      for e in 0..<n {
        let c = Int(r.u32(o + 8 + e * 8))
        let raw = r.u32(o + 8 + e * 8 + 4)
        // Version 0 is nominally unsigned, but negative offsets are common in
        // the wild; interpret as signed when the high bit is set.
        let off = version == 0 && raw < 0x8000_0000 ? Int64(raw) : Int64(Int32(bitPattern: raw))
        for _ in 0..<min(c, count - i) {
          out[i].ctsOffset = off
          i += 1
        }
      }
    }
    // Sync samples (stss; absent = every sample is sync).
    if let stss, stss.body.count >= 8 {
      let o = stss.body.lowerBound
      let n = Int(r.u32(o + 4))
      guard o + 8 + n * 4 <= stss.body.upperBound else { throw MP4Error.malformed("stss") }
      for i in 0..<count { out[i].isSync = false }
      for e in 0..<n {
        let idx = Int(r.u32(o + 8 + e * 4)) - 1
        if idx >= 0 && idx < count { out[idx].isSync = true }
      }
    }
    return out
  }
}

/// Parsed `moov` (plus the reader for sample access).
struct MP4Movie {
  let reader: MP4FileReader
  let majorBrand: String
  let bytes: ByteReader
  let mvhd: MP4Box?
  let movieTimescale: UInt32
  let movieDuration: UInt64
  let tracks: [MP4ParsedTrack]

  /// Largest `moov` accepted (sample tables of multi-hour files are ~10s of MB).
  static let maxMovieBoxSize: Int64 = 256 << 20

  static func parse(url: URL) throws -> MP4Movie {
    let reader = try MP4FileReader(url: url)
    var pos: Int64 = 0
    var majorBrand = ""
    var moov: [UInt8]?
    var sawFtypOrMoov = false
    var boxesSeen = 0
    while pos + 8 <= reader.fileSize, boxesSeen < 4096 {
      boxesSeen += 1
      let h = try reader.readBytes(offset: pos, count: Int(min(16, reader.fileSize - pos)))
      let hr = ByteReader(bytes: h)
      var size = Int64(hr.u32(0))
      let type = hr.fourCC(4)
      var header: Int64 = 8
      if size == 1 {
        guard h.count >= 16 else { break }
        size = Int64(bitPattern: hr.u64(8))
        header = 16
      } else if size == 0 {
        size = reader.fileSize - pos
      }
      // The first box must look like ISOBMFF.
      if boxesSeen == 1 {
        let known: Set<String> = [
          "ftyp", "moov", "mdat", "free", "skip", "wide", "pnot", "uuid", "styp", "sidx",
        ]
        guard known.contains(type) else { throw MP4Error.notISOBMFF }
      }
      guard size >= header else { throw MP4Error.malformed("box \(type) size") }
      if size > reader.fileSize - pos {
        // A truncated trailing mdat is tolerated (moov must precede it).
        guard type == "mdat" else { throw MP4Error.malformed("box \(type) overruns file") }
        break
      }
      switch type {
      case "ftyp":
        sawFtypOrMoov = true
        if size >= 12 {
          majorBrand = ByteReader(bytes: try reader.readBytes(offset: pos + header, count: 4))
            .fourCC(0)
        }
      case "moov":
        sawFtypOrMoov = true
        guard size <= maxMovieBoxSize else { throw MP4Error.malformed("moov too large") }
        moov = try reader.readBytes(offset: pos, count: Int(size))
      default:
        break
      }
      if moov != nil { break }
      pos += size
    }
    guard sawFtypOrMoov else { throw MP4Error.notISOBMFF }
    guard let moovBytes = moov else { throw MP4Error.missingMovieBox }
    let r = ByteReader(bytes: moovBytes)
    let top = r.boxes(in: 0..<moovBytes.count)
    guard let moovBox = top.first, moovBox.type == "moov" else { throw MP4Error.missingMovieBox }
    let children = r.boxes(in: moovBox.body)
    var timescale: UInt32 = 0
    var duration: UInt64 = 0
    let mvhd = children.first { $0.type == "mvhd" }
    if let mvhd {
      let o = mvhd.body.lowerBound
      if r.u8(o) == 1 {
        timescale = r.u32(o + 20)
        duration = r.u64(o + 24)
      } else {
        timescale = r.u32(o + 12)
        duration = UInt64(r.u32(o + 16))
      }
    }
    let tracks = children.filter { $0.type == "trak" }.map { parseTrack(r, $0) }
    return MP4Movie(
      reader: reader, majorBrand: majorBrand, bytes: r, mvhd: mvhd, movieTimescale: timescale,
      movieDuration: duration, tracks: tracks)
  }

  static func parseTrack(_ r: ByteReader, _ trak: MP4Box) -> MP4ParsedTrack {
    var t = MP4ParsedTrack()
    for box in r.boxes(in: trak.body) {
      switch box.type {
      case "tkhd":
        t.tkhd = box
        let o = box.body.lowerBound
        let v1 = r.u8(o) == 1
        t.trackID = r.u32(o + (v1 ? 20 : 12))
        t.tkhdDuration = v1 ? r.u64(o + 28) : UInt64(r.u32(o + 20))
        // matrix follows: reserved(8) layer(2) alt(2) volume(2) reserved(2).
        let m = o + (v1 ? 36 : 24) + 16
        let fixed = { (i: Int) -> Double in Double(r.i32(m + i * 4)) / 65536 }
        t.matrix = MP4Matrix(
          a: fixed(0), b: fixed(1), c: fixed(3), d: fixed(4), tx: fixed(6), ty: fixed(7))
      case "edts":
        t.edts = box
        if let elst = r.first("elst", in: box.body), elst.body.count >= 8 {
          let o = elst.body.lowerBound
          let v1 = r.u8(o) == 1
          let w = v1 ? 20 : 12
          let n = min(Int(r.u32(o + 4)), (elst.body.count - 8) / w)
          for e in 0..<n {
            let p = o + 8 + e * w
            if v1 {
              t.edits.append(
                MP4EditEntry(
                  segmentDuration: r.u64(p), mediaTime: Int64(bitPattern: r.u64(p + 8))))
            } else {
              t.edits.append(
                MP4EditEntry(segmentDuration: UInt64(r.u32(p)), mediaTime: Int64(r.i32(p + 4))))
            }
          }
        }
      case "mdia":
        parseMedia(r, box, into: &t)
      default:
        break
      }
    }
    return t
  }

  static func parseMedia(_ r: ByteReader, _ mdia: MP4Box, into t: inout MP4ParsedTrack) {
    for box in r.boxes(in: mdia.body) {
      switch box.type {
      case "mdhd":
        t.mdhd = box
        let o = box.body.lowerBound
        if r.u8(o) == 1 {
          t.timescale = r.u32(o + 20)
          t.mediaDuration = r.u64(o + 24)
        } else {
          t.timescale = r.u32(o + 12)
          t.mediaDuration = UInt64(r.u32(o + 16))
        }
      case "hdlr":
        t.hdlr = box
        t.handler = r.fourCC(box.body.lowerBound + 8)
      case "minf":
        guard let stbl = r.first("stbl", in: box.body) else { continue }
        for s in r.boxes(in: stbl.body) {
          switch s.type {
          case "stsd":
            guard s.body.count >= 8 else { continue }
            t.stsd = s
            // FullBox(4) + entry_count(4), then the first sample entry.
            if let entry = r.boxes(in: (s.body.lowerBound + 8)..<s.body.upperBound).first {
              t.sampleEntry = entry
              t.sampleEntryType = entry.type
            }
          case "stts": t.stts = s
          case "ctts": t.ctts = s
          case "stss": t.stss = s
          case "stsc": t.stsc = s
          case "stsz": t.stsz = s
          case "stz2": t.stz2 = s
          case "stco": t.stco = s
          case "co64": t.co64 = s
          case "sgpd", "sbgp": t.sampleGroups.append(s)
          default: break
          }
        }
      default:
        break
      }
    }
  }

  var durationMs: Int64 {
    if movieTimescale > 0, movieDuration > 0 {
      return mp4ClampedInt64(Double(movieDuration) * 1000 / Double(movieTimescale))
    }
    return tracks.map(\.durationMs).max() ?? 0
  }

  func probeResult() -> MP4ProbeResult? {
    var video: MP4VideoTrackInfo?
    var audio: MP4AudioTrackInfo?
    let r = bytes
    for t in tracks {
      guard let entry = t.sampleEntry else { continue }
      let count: Int = {
        if let s = t.stsz, s.body.count >= 12 { return Int(r.u32(s.body.lowerBound + 8)) }
        if let s = t.stz2, s.body.count >= 12 { return Int(r.u32(s.body.lowerBound + 8)) }
        return 0
      }()
      if t.handler == "vide", video == nil {
        // VisualSampleEntry: reserved(6) dri(2) predef(2) reserved(2) predef(12) w(2) h(2) ...
        let o = entry.body.lowerBound
        let width = Int(r.u16(o + 24))
        let height = Int(r.u16(o + 26))
        var info = MP4VideoTrackInfo(
          trackID: t.trackID, fourCC: t.sampleEntryType,
          codec: MP4VideoCodec(fourCC: t.sampleEntryType), width: width, height: height,
          matrix: t.matrix, rotationDegrees: t.matrix.rotationDegrees, timescale: t.timescale,
          durationMs: t.durationMs, sampleCount: count, vpcC: nil, av1C: nil, colr: nil)
        let childStart = o + 78
        if childStart < entry.body.upperBound {
          for c in r.boxes(in: childStart..<entry.body.upperBound) {
            switch c.type {
            case "vpcC": info.vpcC = MP4VPCodecConfiguration.parse(r, c.body)
            case "av1C": info.av1C = MP4AV1CodecConfiguration.parse(r, c.body)
            case "colr":
              let p = c.body.lowerBound
              let kind = r.fourCC(p)
              if kind == "nclx" || kind == "nclc", c.body.count >= 10 {
                info.colr = MP4ColorInformation(
                  colorPrimaries: r.u16(p + 4), transferCharacteristics: r.u16(p + 6),
                  matrixCoefficients: r.u16(p + 8),
                  fullRange: kind == "nclx" && c.body.count >= 11 && r.u8(p + 10) & 0x80 != 0)
              }
            default: break
            }
          }
        }
        video = info
      } else if t.handler == "soun", audio == nil {
        // AudioSampleEntry: reserved(6) dri(2) version(2) ... channels(2) bits(2) ... rate(4).
        let o = entry.body.lowerBound
        let channels = Int(r.u16(o + 16))
        var rate = Double(r.u32(o + 24) >> 16)
        if r.u16(o + 8) == 2, entry.body.count >= 48 {
          // QuickTime SoundDescriptionV2: 64-bit float sample rate at +32.
          rate = Double(bitPattern: r.u64(o + 32))
        }
        audio = MP4AudioTrackInfo(
          trackID: t.trackID, fourCC: t.sampleEntryType, channelCount: channels,
          sampleRate: rate > 0 ? rate : Double(t.timescale), timescale: t.timescale,
          durationMs: t.durationMs, sampleCount: count)
      }
    }
    var duration = durationMs
    if duration <= 0 { duration = max(video?.durationMs ?? 0, audio?.durationMs ?? 0) }
    return MP4ProbeResult(majorBrand: majorBrand, durationMs: duration, video: video, audio: audio)
  }
}

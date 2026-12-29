// Audio access for video containers Core Audio cannot open directly.
//
// `AVAudioFile` (ExtAudioFile) reads the AAC track of most MP4 videos, but a
// container whose video track is VP9 / AV1 (or whose layout Core Audio
// rejects) may fail to open. `PlayableAudioSource` then falls back to
// `MP4AudioExtractor`: a stream-copy remux of only the audio `trak` (sample
// entry, timing, sample groups and edit list copied verbatim, chunk offsets
// rewritten) into a cached `.m4a` under `Caches/MiniPlayer/audio_extract/`,
// keyed by path + file size + mtime. No re-encoding, so it is fast and
// bit-exact, and `PracticeAudioEngine`, `WaveformExtractor`, `BPMDetector`
// and stem separation all keep working on these videos.
//
// Containers whose audio track cannot be stream-copied into an `.m4a` Core Audio
// accepts (QuickTime `.mov` sound descriptions, LPCM / ALAC / AC-3 tracks) are
// decoded once with `AVAssetReader` into a cached PCM `.caf`
// (`PCMAudioTranscoder`, off the main thread only).

import AVFoundation
import CoreMedia
import Foundation

public enum PlayableAudioSource {
  /// Opens `url` for PCM reading, in order:
  /// 1. directly when Core Audio can (`AVAudioFile`: audio files, most H.264/HEVC + AAC MP4s);
  /// 2. the cached stream-copied `.m4a` of its MP4 audio track (VP9 / AV1 MP4s);
  /// 3. a cached 44.1 kHz 16-bit PCM `.caf` decoded with `AVAssetReader` (tricky QuickTime `.mov`
  ///    sound descriptions, LPCM / ALAC / AC-3 tracks Core Audio's MP4 parser rejects).
  ///
  /// Step 3 decodes the whole track, so it only runs when `allowTranscode` is true (default: off
  /// the main thread — BPM detection, waveform, stem separation). On the main thread (playback
  /// load) an existing PCM cache is still used, otherwise the call throws and the caller falls back
  /// (stock `AVPlayer` audio for videos).
  public static func openAudioFile(_ url: URL, allowTranscode: Bool? = nil) throws -> AVAudioFile {
    let directError: Error
    do {
      let f = try AVAudioFile(forReading: url)
      if f.length > 0 { return f }
      directError = MP4Error.noAudioTrack
    } catch {
      directError = error
    }
    if MP4AudioExtractor.isCandidate(url),
      let extracted = try? MP4AudioExtractor.cachedAudioURL(
        for: url),
      let f = try? AVAudioFile(forReading: extracted), f.length > 0
    {
      return f
    }
    guard PCMAudioTranscoder.isCandidate(url) else { throw directError }
    if let cached = PCMAudioTranscoder.existingCacheURL(for: url),
      let f = try? AVAudioFile(forReading: cached), f.length > 0
    {
      return f
    }
    guard allowTranscode ?? !Thread.isMainThread else { throw directError }
    if let decoded = try? PCMAudioTranscoder.cachedPCMURL(for: url),
      let f = try? AVAudioFile(forReading: decoded), f.length > 0
    {
      return f
    }
    throw directError
  }

  /// True when `AVAudioFile` opens `url` itself (diagnostics / tests).
  public static func opensDirectly(_ url: URL) -> Bool {
    guard let f = try? AVAudioFile(forReading: url) else { return false }
    return f.length > 0
  }

  /// Caches of derived audio: stream-copied `.m4a` (`audio_extract`) and decoded PCM `.caf`
  /// (`audio_pcm`).
  public static var derivedCacheDirectories: [URL] {
    [MP4AudioExtractor.cacheDirectory, PCMAudioTranscoder.cacheDirectory]
  }

  /// Bytes used by the derived-audio caches (including leftover hidden temp files).
  public static func derivedCacheSizeBytes() -> Int64 {
    let fm = FileManager.default
    var total: Int64 = 0
    for dir in derivedCacheDirectories {
      guard
        let files = try? fm.contentsOfDirectory(
          at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [])
      else { continue }
      for f in files {
        let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
      }
    }
    return total
  }

  /// Deletes every derived-audio file (Settings › 清理缓存). Unlinking is safe while a reader still
  /// holds the file open; an in-flight extraction / decode simply fails its rename and the next
  /// open re-derives.
  public static func clearDerivedCaches() {
    let fm = FileManager.default
    for dir in derivedCacheDirectories {
      guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
      else { continue }
      for f in files { try? fm.removeItem(at: f) }
    }
  }
}

/// Last-resort audio access: decodes the first audio track of any container AVFoundation can read
/// (`AVAssetReader`) into a cached 44.1 kHz stereo 16-bit PCM `.caf` under
/// `Caches/MiniPlayer/audio_pcm/`, keyed like `MP4AudioExtractor` (path + size + mtime). Covers
/// QuickTime `.mov` sound descriptions (v1/v2, `lpcm` / `twos` / `sowt`, ALAC, AC-3) that the
/// stream-copied `.m4a` cannot carry. Synchronous; call off the main thread.
public enum PCMAudioTranscoder {
  /// `Caches/MiniPlayer/audio_pcm`.
  public static var cacheDirectory: URL {
    MP4AudioExtractor.cacheDirectory.deletingLastPathComponent()
      .appendingPathComponent("audio_pcm", isDirectory: true)
  }

  /// PCM is large (~10 MB / min): keep only a few.
  static let maxCachedFiles = 8
  public static let outputSampleRate: Double = 44_100

  /// Containers AVFoundation can read.
  public static func isCandidate(_ url: URL) -> Bool {
    ["mp4", "m4v", "mov", "qt", "3gp", "3g2", "m4a"].contains(url.pathExtension.lowercased())
  }

  static func cacheFileName(for url: URL) -> String? {
    MP4AudioExtractor.cacheKey(for: url).map { ($0 as NSString).deletingPathExtension + ".caf" }
  }

  /// The cached PCM of `source` when it was already decoded (cheap: one `stat`).
  public static func existingCacheURL(for source: URL) -> URL? {
    guard let name = cacheFileName(for: source) else { return nil }
    let dest = cacheDirectory.appendingPathComponent(name)
    guard
      let size = (try? FileManager.default.attributesOfItem(atPath: dest.path))?[.size]
        as? NSNumber, size.int64Value > 0
    else { return nil }
    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
    return dest
  }

  /// Returns the cached PCM `.caf` for `source`, decoding it first when missing. Safe to call
  /// concurrently (atomic rename into place).
  public static func cachedPCMURL(for source: URL) throws -> URL {
    if let existing = existingCacheURL(for: source) { return existing }
    guard let name = cacheFileName(for: source) else { throw MP4Error.unreadable }
    let fm = FileManager.default
    let dir = cacheDirectory
    let dest = dir.appendingPathComponent(name)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    // `AVAudioFile` picks the file type from the extension: keep `.caf`.
    let tmp = dir.appendingPathComponent(".\(UUID().uuidString).tmp.caf")
    defer { try? fm.removeItem(at: tmp) }
    try transcode(from: source, to: tmp)
    do {
      try fm.moveItem(at: tmp, to: dest)
    } catch {
      guard fm.fileExists(atPath: dest.path) else { throw error }
    }
    prune(keeping: dest)
    return dest
  }

  /// Decodes the first audio track of `source` to 44.1 kHz stereo 16-bit PCM at `dest` (`.caf`).
  public static func transcode(from source: URL, to dest: URL) throws {
    let asset = AVURLAsset(url: source)
    let track = try firstAudioTrack(of: asset)
    let reader = try AVAssetReader(asset: asset)
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVSampleRateKey: outputSampleRate,
      AVNumberOfChannelsKey: 2,
      AVLinearPCMBitDepthKey: 16,
      AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ]
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw MP4Error.unreadable }
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? MP4Error.unreadable }
    defer { if reader.status == .reading { reader.cancelReading() } }
    guard
      let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: outputSampleRate, channels: 2, interleaved: true)
    else { throw MP4Error.unreadable }
    try? FileManager.default.removeItem(at: dest)
    var written: Int64 = 0
    do {
      let file = try AVAudioFile(
        forWriting: dest, settings: format.settings, commonFormat: .pcmFormatInt16,
        interleaved: true)
      let bytesPerFrame = 4
      while let sample = output.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
        let frames = CMBlockBufferGetDataLength(block) / bytesPerFrame
        guard frames > 0,
          let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
          let dst = pcm.int16ChannelData?[0]
        else { continue }
        let status = CMBlockBufferCopyDataBytes(
          block, atOffset: 0, dataLength: frames * bytesPerFrame, destination: dst)
        guard status == kCMBlockBufferNoErr else { throw MP4Error.unreadable }
        pcm.frameLength = AVAudioFrameCount(frames)
        try file.write(from: pcm)
        written += Int64(frames)
      }
    }  // `file` closes here.
    if reader.status == .failed { throw reader.error ?? MP4Error.unreadable }
    guard written > 0 else { throw MP4Error.noAudioTrack }
  }

  private final class TrackBox: @unchecked Sendable {
    var tracks: [AVAssetTrack]?
    var error: Error?
  }

  /// First audio track via the non-deprecated async loader, bridged synchronously (the completion
  /// runs on an arbitrary queue, never the caller's).
  static func firstAudioTrack(of asset: AVURLAsset) throws -> AVAssetTrack {
    let box = TrackBox()
    let done = DispatchSemaphore(value: 0)
    asset.loadTracks(withMediaType: .audio) { tracks, error in
      box.tracks = tracks
      box.error = error
      done.signal()
    }
    guard done.wait(timeout: .now() + 15) == .success else { throw MP4Error.unreadable }
    if let error = box.error { throw error }
    guard let track = box.tracks?.first else { throw MP4Error.noAudioTrack }
    return track
  }

  /// Removes least recently used decodes beyond `maxCachedFiles`.
  static func prune(keeping keep: URL) {
    let fm = FileManager.default
    guard
      let files = try? fm.contentsOfDirectory(
        at: cacheDirectory, includingPropertiesForKeys: [.contentModificationDateKey],
        options: [.skipsHiddenFiles])
    else { return }
    let caf = files.filter { $0.pathExtension == "caf" }
    guard caf.count > maxCachedFiles else { return }
    let dated = caf.map { url -> (URL, Date) in
      let d =
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
        .contentModificationDate ?? .distantPast
      return (url, d)
    }.sorted { $0.1 < $1.1 }
    for (url, _) in dated.prefix(caf.count - maxCachedFiles) where url != keep {
      try? fm.removeItem(at: url)
    }
  }
}

public enum MP4AudioExtractor {
  /// `Caches/MiniPlayer/audio_extract`.
  public static var cacheDirectory: URL {
    let caches =
      FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return caches.appendingPathComponent("MiniPlayer/audio_extract", isDirectory: true)
  }

  /// Extracted files kept (least recently used are pruned beyond this).
  static let maxCachedFiles = 24

  /// ISOBMFF-looking extensions worth a remux attempt.
  static func isCandidate(_ url: URL) -> Bool {
    ["mp4", "m4v", "mov", "3gp", "m4a"].contains(url.pathExtension.lowercased())
  }

  /// Stable cache file name: FNV-1a(path) + size + mtime (ms).
  public static func cacheKey(for url: URL) -> String? {
    let path = url.standardizedFileURL.path
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
      let size = (attrs[.size] as? NSNumber)?.int64Value
    else { return nil }
    let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for b in path.utf8 {
      hash ^= UInt64(b)
      hash = hash &* 0x0000_0100_0000_01b3
    }
    return String(format: "%016llx-%lld-%lld.m4a", hash, size, Int64((mtime * 1000).rounded()))
  }

  /// Returns the cached audio-only `.m4a` for `source`, extracting it first when missing. Safe to
  /// call concurrently (atomic rename into place).
  public static func cachedAudioURL(for source: URL) throws -> URL {
    guard let key = cacheKey(for: source) else { throw MP4Error.unreadable }
    let fm = FileManager.default
    let dir = cacheDirectory
    let dest = dir.appendingPathComponent(key)
    if let size = (try? fm.attributesOfItem(atPath: dest.path))?[.size] as? NSNumber,
      size.int64Value > 0
    {
      try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
      return dest
    }
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let tmp = dir.appendingPathComponent(".\(UUID().uuidString).tmp")
    defer { try? fm.removeItem(at: tmp) }
    try extractAudioTrack(from: source, to: tmp)
    do {
      try fm.moveItem(at: tmp, to: dest)
    } catch {
      // Another thread won the race: use its file.
      guard fm.fileExists(atPath: dest.path) else { throw error }
    }
    prune(keeping: dest)
    return dest
  }

  /// Removes least recently used extractions beyond `maxCachedFiles`.
  static func prune(keeping keep: URL) {
    let fm = FileManager.default
    guard
      let files = try? fm.contentsOfDirectory(
        at: cacheDirectory, includingPropertiesForKeys: [.contentModificationDateKey],
        options: [.skipsHiddenFiles])
    else { return }
    let m4a = files.filter { $0.pathExtension == "m4a" }
    guard m4a.count > maxCachedFiles else { return }
    let dated = m4a.map { url -> (URL, Date) in
      let d =
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
        .contentModificationDate ?? .distantPast
      return (url, d)
    }.sorted { $0.1 < $1.1 }
    for (url, _) in dated.prefix(m4a.count - maxCachedFiles) where url != keep {
      try? fm.removeItem(at: url)
    }
  }

  /// Stream-copies the first audio track of `source` into a standalone, moov-first `.m4a` at `dest`
  /// (overwritten).
  public static func extractAudioTrack(from source: URL, to dest: URL) throws {
    let movie = try MP4Movie.parse(url: source)
    guard let track = movie.tracks.first(where: { $0.handler == "soun" && $0.sampleEntry != nil })
    else { throw MP4Error.noAudioTrack }
    let r = movie.bytes
    let chunks = try track.chunks(r)
    guard !chunks.isEmpty else { throw MP4Error.noAudioTrack }
    let payload = chunks.reduce(Int64(0)) { $0 + $1.size }
    let ftyp = MP4Writer.box(
      "ftyp",
      MP4Writer.fourCC("M4A ") + MP4Writer.u32(0x200)
        + MP4Writer.fourCC("M4A ") + MP4Writer.fourCC("isom") + MP4Writer.fourCC("iso2")
        + MP4Writer.fourCC("mp41"))
    let mdatLarge = payload + 8 > Int64(UInt32.max)
    let mdatHeaderSize: Int64 = mdatLarge ? 16 : 8
    // Upper bound of the output size: the new moov is at most the source moov
    // plus 8 bytes per chunk offset.
    let moovBound = Int64(movie.bytes.bytes.count) + Int64(chunks.count) * 8 + 4096
    let useCo64 =
      Int64(ftyp.count) + moovBound + mdatHeaderSize + payload > Int64(UInt32.max)

    // Pass 1 sizes the moov (offset table width is fixed), pass 2 fills offsets.
    let probeMoov = try buildMoov(
      movie: movie, track: track, chunkOffsets: [Int64](repeating: 0, count: chunks.count),
      useCo64: useCo64)
    let dataStart = Int64(ftyp.count + probeMoov.count) + mdatHeaderSize
    var offsets: [Int64] = []
    offsets.reserveCapacity(chunks.count)
    var cursor = dataStart
    for c in chunks {
      offsets.append(cursor)
      cursor += c.size
    }
    guard useCo64 || cursor <= Int64(UInt32.max) else { throw MP4Error.malformed("stco overflow") }
    let moov = try buildMoov(movie: movie, track: track, chunkOffsets: offsets, useCo64: useCo64)
    guard moov.count == probeMoov.count else { throw MP4Error.malformed("moov size changed") }

    let fm = FileManager.default
    try? fm.removeItem(at: dest)
    guard fm.createFile(atPath: dest.path, contents: nil) else { throw MP4Error.unreadable }
    let out = try FileHandle(forWritingTo: dest)
    defer { try? out.close() }
    var header = ftyp + moov
    if mdatLarge {
      header += MP4Writer.u32(1) + MP4Writer.fourCC("mdat") + MP4Writer.u64(UInt64(payload + 16))
    } else {
      header += MP4Writer.u32(UInt32(payload + 8)) + MP4Writer.fourCC("mdat")
    }
    try out.write(contentsOf: Data(header))

    // Copy chunk bytes, coalescing physically contiguous chunks.
    let blockLimit: Int64 = 1 << 20
    var buffer = [UInt8](repeating: 0, count: Int(blockLimit))
    var i = 0
    while i < chunks.count {
      let start = chunks[i].offset
      var end = start + chunks[i].size
      var j = i + 1
      while j < chunks.count, chunks[j].offset == end, end - start < blockLimit * 8 {
        end += chunks[j].size
        j += 1
      }
      var pos = start
      while pos < end {
        let n = Int(min(blockLimit, end - pos))
        try buffer.withUnsafeMutableBytes { raw in
          try movie.reader.read(into: raw.baseAddress!, offset: pos, count: n)
        }
        try out.write(contentsOf: Data(buffer[0..<n]))
        pos += Int64(n)
      }
      i = j
    }
  }

  private static func buildMoov(
    movie: MP4Movie, track: MP4ParsedTrack, chunkOffsets: [Int64], useCo64: Bool
  ) throws -> [UInt8] {
    let r = movie.bytes
    func raw(_ box: MP4Box?) -> [UInt8] {
      guard let box else { return [] }
      return Array(r.bytes[box.range])
    }
    guard let tkhd = track.tkhd, let mdhd = track.mdhd, let hdlr = track.hdlr,
      let stsd = track.stsd, let stts = track.stts, let stsc = track.stsc,
      track.stsz != nil || track.stz2 != nil
    else { throw MP4Error.malformed("incomplete audio track") }

    // tkhd: copied, renumbered to track 1 and forced enabled.
    var tkhdBytes = raw(tkhd)
    let tkhdBody = tkhd.headerSize
    guard tkhdBytes.count >= tkhdBody + 4 else { throw MP4Error.malformed("tkhd") }
    let v1 = tkhdBytes[tkhdBody] == 1
    tkhdBytes[tkhdBody + 3] |= 0x01
    let idOffset = tkhdBody + (v1 ? 20 : 12)
    guard tkhdBytes.count >= idOffset + 4 else { throw MP4Error.malformed("tkhd") }
    tkhdBytes.replaceSubrange(idOffset..<idOffset + 4, with: MP4Writer.u32(1))

    // Movie timescale is preserved so the copied tkhd / elst stay valid.
    let movieTimescale = movie.movieTimescale > 0 ? movie.movieTimescale : track.timescale
    var duration = track.tkhdDuration
    if duration == 0, track.timescale > 0 {
      duration = UInt64(
        (Double(track.mediaDuration) * Double(movieTimescale) / Double(track.timescale)).rounded())
    }
    let mvhd = MP4Writer.mvhd(timescale: movieTimescale, duration: duration, nextTrackID: 2)

    var stbl = raw(stsd) + raw(stts) + raw(track.ctts) + raw(track.stss) + raw(stsc)
    stbl += raw(track.stsz) + raw(track.stz2)
    if useCo64 {
      var body = MP4Writer.u32(0) + MP4Writer.u32(UInt32(chunkOffsets.count))
      body.reserveCapacity(8 + chunkOffsets.count * 8)
      for o in chunkOffsets { body += MP4Writer.u64(UInt64(o)) }
      stbl += MP4Writer.box("co64", body)
    } else {
      var body = MP4Writer.u32(0) + MP4Writer.u32(UInt32(chunkOffsets.count))
      body.reserveCapacity(8 + chunkOffsets.count * 4)
      for o in chunkOffsets { body += MP4Writer.u32(UInt32(o)) }
      stbl += MP4Writer.box("stco", body)
    }
    for g in track.sampleGroups { stbl += raw(g) }

    let smhd = MP4Writer.box("smhd", MP4Writer.u32(0) + MP4Writer.u32(0))
    let urlBox = MP4Writer.box("url ", MP4Writer.u32(1))  // flags=1: media in this file
    let dref = MP4Writer.box("dref", MP4Writer.u32(0) + MP4Writer.u32(1) + urlBox)
    let dinf = MP4Writer.box("dinf", dref)
    let minf = MP4Writer.box("minf", smhd + dinf + MP4Writer.box("stbl", stbl))
    let mdia = MP4Writer.box("mdia", raw(mdhd) + raw(hdlr) + minf)
    let trak = MP4Writer.box("trak", tkhdBytes + raw(track.edts) + mdia)
    return MP4Writer.box("moov", mvhd + trak)
  }
}

/// Big-endian ISOBMFF box writer.
enum MP4Writer {
  static func u16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }

  static func u32(_ v: UInt32) -> [UInt8] {
    [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
  }

  static func u64(_ v: UInt64) -> [UInt8] { u32(UInt32(v >> 32)) + u32(UInt32(v & 0xFFFF_FFFF)) }

  static func fourCC(_ s: String) -> [UInt8] {
    let b = Array(s.utf8)
    return Array((b + [0x20, 0x20, 0x20, 0x20]).prefix(4))
  }

  static func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
    let size = body.count + 8
    if size <= Int(UInt32.max) { return u32(UInt32(size)) + fourCC(type) + body }
    return u32(1) + fourCC(type) + u64(UInt64(size + 8)) + body
  }

  static func mvhd(timescale: UInt32, duration: UInt64, nextTrackID: UInt32) -> [UInt8] {
    let v1 = duration > UInt64(UInt32.max)
    var b: [UInt8] = v1 ? [1, 0, 0, 0] + u64(0) + u64(0) : [0, 0, 0, 0] + u32(0) + u32(0)
    b += u32(timescale)
    b += v1 ? u64(duration) : u32(UInt32(duration))
    b += u32(0x0001_0000)  // rate 1.0
    b += u16(0x0100)  // volume 1.0
    b += [UInt8](repeating: 0, count: 10)
    for m: UInt32 in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] { b += u32(m) }
    b += [UInt8](repeating: 0, count: 24)
    b += u32(nextTrackID)
    return box("mvhd", b)
  }
}

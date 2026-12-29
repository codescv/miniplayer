// Embedded lyrics reader for local audio files (MP3 first, any container as a fallback):
//   - ID3v2.2 / v2.3 / v2.4 at the start of the file (up to 4 stacked tags) and an appended
//     ID3v2.4 tag located through its `3DI` footer (at EOF or before a 128-byte ID3v1 `TAG`):
//     `USLT`/`ULT` unsynced lyrics, `SYLT`/`SLT` synced lyrics (converted to canonical LRC)
//     and `TXXX`/`TXX` user text frames named `LYRICS` / `UNSYNCEDLYRICS` / `LRC`...
//     Handles extended headers, tag- and frame-level unsynchronisation, zlib-compressed
//     frames, data length indicators, grouping bytes and buggy non-syncsafe v2.4 sizes.
//   - Lyrics3v2 (`LYRICSBEGIN` ... `LYR` ... `LYRICS200`) and APEv2 (`APETAGEX`) footers.
//   - `AVURLAsset` (`.lyrics`, ID3 / iTunes lyric metadata) when no tag yielded lyrics
//     (e.g. `.m4a` `©lyr`).
// The tag reader streams through a `FileHandle` (never loading the audio into memory),
// seeks past unrelated frames such as large `APIC` covers and caps every read, so
// truncated or corrupt files can neither crash nor exhaust memory.

import AVFoundation
import Foundation

/// One lyrics text found in a media file plus its source-frame priority (lower is better).
public struct EmbeddedLyricsCandidate: Equatable, Sendable {
  public var text: String
  public var priority: Int
  public var source: String

  public init(text: String, priority: Int, source: String) {
    self.text = text
    self.priority = priority
    self.source = source
  }
}

public enum EmbeddedLyricsExtractor {
  /// Largest lyrics frame / item payload that is read into memory.
  static let maxPayloadBytes = 8 << 20
  /// Largest compressed frame that is inflated (bounds zlib output size).
  static let maxCompressedBytes = 512 << 10
  /// Largest declared decompressed size accepted for a compressed frame.
  static let maxDecompressedBytes = 16 << 20
  /// Largest tag body read whole for v2.2 / v2.3 tag-level unsynchronisation.
  static let maxUnsyncTagBytes = 32 << 20
  /// Maximum number of consecutive `ID3` tags read from the start of the file.
  static let maxStackedTags = 4

  /// Priorities used to break ties between equally good candidates.
  enum Priority {
    static let sylt = 0
    static let uslt = 1
    static let txxx = 2
    static let lyrics3 = 3
    static let ape = 4
    static let asset = 5
  }

  static let txxxLyricsNames: Set<String> = [
    "lyrics", "unsyncedlyrics", "unsynced lyrics", "syncedlyrics", "synced lyrics", "lyric", "lrc",
  ]
  static let apeLyricsKeys: Set<String> = ["lyrics", "unsyncedlyrics", "syncedlyrics", "lrc"]

  // MARK: Public API

  /// Best lyrics (LRC or plain text) embedded in `url`: tag frames first, then `AVURLAsset`.
  public static func lyrics(for url: URL) async -> String? {
    if let text = extractTagLyrics(from: url) { return text }
    return await assetLyrics(for: url)
  }

  /// Best lyrics from ID3v2 / Lyrics3v2 / APEv2 tags (synchronous, pure Swift).
  public static func extractTagLyrics(from url: URL) -> String? {
    bestLRC(candidates(in: url))
  }

  /// Every non-empty lyrics text found in the tags of `url`, in file order.
  public static func candidates(in url: URL) -> [EmbeddedLyricsCandidate] {
    guard url.isFileURL, let reader = FileReader(url: url) else { return [] }
    return candidates(reader: reader)
  }

  /// Picks the best candidate: synced beats plain, then more non-empty lines, then the frame
  /// priority (`SYLT` < `USLT` < `TXXX` < Lyrics3 < APE), then file order.
  public static func bestLRC(_ candidates: [EmbeddedLyricsCandidate]) -> String? {
    var best: (key: (Int, Int, Int, Int), text: String)?
    for (index, c) in candidates.enumerated() {
      let doc = LrcParser.parse(c.text)
      if doc.isEmpty { continue }
      let nonEmpty = doc.lines.filter {
        !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }.count
      let key = (doc.isSynced ? 0 : 1, -nonEmpty, c.priority, index)
      if best == nil || key < best!.key { best = (key, c.text) }
    }
    return best?.text
  }

  /// Lyrics exposed by AVFoundation (`©lyr`, QuickTime / ID3 lyric metadata).
  public static func assetLyrics(for url: URL) async -> String? {
    let asset = AVURLAsset(url: url)
    var found: [EmbeddedLyricsCandidate] = []
    if let text = try? await asset.load(.lyrics),
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      found.append(EmbeddedLyricsCandidate(text: text, priority: Priority.asset, source: "asset"))
    }
    if let items = try? await asset.load(.metadata) {
      for item in items {
        guard
          item.identifier == .id3MetadataUnsynchronizedLyric
            || item.identifier == .iTunesMetadataLyrics
        else { continue }
        if let text = try? await item.load(.stringValue),
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          found.append(
            EmbeddedLyricsCandidate(text: text, priority: Priority.asset, source: "metadata"))
        }
      }
    }
    return bestLRC(found)
  }

  // MARK: File access

  /// Bounded random-access reads through a `FileHandle`.
  final class FileReader {
    let handle: FileHandle
    let size: Int

    init?(url: URL) {
      guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
      guard let end = try? h.seekToEnd(), end <= UInt64(Int.max) else {
        try? h.close()
        return nil
      }
      handle = h
      size = Int(end)
    }

    deinit { try? handle.close() }

    /// Exactly `length` bytes at `offset`, or nil when out of range / unreadable / too big.
    func read(_ offset: Int, _ length: Int) -> [UInt8]? {
      guard offset >= 0, length >= 0, offset <= size, length <= size - offset,
        length <= EmbeddedLyricsExtractor.maxUnsyncTagBytes
      else { return nil }
      if length == 0 { return [] }
      do {
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: length), data.count == length else {
          return nil
        }
        return [UInt8](data)
      } catch {
        return nil
      }
    }
  }

  /// A readable window (a tag body on disk or a de-unsynchronised copy in memory).
  struct ByteSource {
    let count: Int
    let read: (Int, Int) -> [UInt8]?

    static func file(_ reader: FileReader, base: Int, count: Int) -> ByteSource {
      ByteSource(count: count) { offset, length in
        guard offset >= 0, length >= 0, offset <= count, length <= count - offset else {
          return nil
        }
        return reader.read(base + offset, length)
      }
    }

    static func memory(_ bytes: [UInt8]) -> ByteSource {
      ByteSource(count: bytes.count) { offset, length in
        guard offset >= 0, length >= 0, offset <= bytes.count, length <= bytes.count - offset
        else { return nil }
        return Array(bytes[offset..<(offset + length)])
      }
    }
  }

  // MARK: Tag discovery

  static func candidates(reader: FileReader) -> [EmbeddedLyricsCandidate] {
    var out: [EmbeddedLyricsCandidate] = []
    var parsedTagStarts = Set<Int>()

    // 1. ID3v2 tags at the start of the file (some taggers stack several).
    var offset = 0
    for _ in 0..<maxStackedTags {
      guard let length = parseID3Tag(reader: reader, at: offset, into: &out) else { break }
      parsedTagStarts.insert(offset)
      offset += length
    }

    // 2. Appended tags, walking backwards from EOF / the 128-byte ID3v1 tag.
    var end = reader.size
    if end >= 128, let tag = reader.read(end - 128, 3), tag == Array("TAG".utf8) { end -= 128 }
    for _ in 0..<4 {
      if let start = appendedID3Start(reader: reader, end: end) {
        if !parsedTagStarts.contains(start) {
          _ = parseID3Tag(reader: reader, at: start, into: &out)
          parsedTagStarts.insert(start)
        }
        end = start
        continue
      }
      if let start = parseAPE(reader: reader, end: end, into: &out) {
        end = start
        continue
      }
      if let start = parseLyrics3v2(reader: reader, end: end, into: &out) {
        end = start
        continue
      }
      break
    }
    return out
  }

  /// Start of an ID3v2.4 tag whose `3DI` footer ends at `end`.
  static func appendedID3Start(reader: FileReader, end: Int) -> Int? {
    guard end >= 20, let footer = reader.read(end - 10, 10), footer[0] == 0x33,
      footer[1] == 0x44, footer[2] == 0x49, (2...4).contains(footer[3]),
      let size = syncsafe(footer[6..<10])
    else { return nil }
    let start = end - 20 - size
    guard start >= 0, let header = reader.read(start, 3), header == Array("ID3".utf8) else {
      return nil
    }
    return start
  }

  // MARK: ID3v2

  /// Parses the ID3v2 tag at `offset`; returns its total length (nil when there is none).
  @discardableResult
  static func parseID3Tag(
    reader: FileReader, at offset: Int, into out: inout [EmbeddedLyricsCandidate]
  ) -> Int? {
    guard let header = reader.read(offset, 10), header[0] == 0x49, header[1] == 0x44,
      header[2] == 0x33, (2...4).contains(header[3]), header[4] != 0xFF,
      let tagSize = syncsafe(header[6..<10])
    else { return nil }
    let major = Int(header[3])
    let flags = header[5]
    let hasFooter = major == 4 && flags & 0x10 != 0
    let total = 10 + tagSize + (hasFooter ? 10 : 0)
    let bodyStart = offset + 10
    let bodyCount = max(0, min(tagSize, reader.size - bodyStart))  // tolerate truncation
    let headerUnsync = flags & 0x80 != 0

    // v2.2 tag-level compression has no defined scheme: skip the tag.
    if major == 2 && flags & 0x40 != 0 { return total }

    let source: ByteSource
    if headerUnsync && major < 4 {
      guard bodyCount <= maxUnsyncTagBytes, let raw = reader.read(bodyStart, bodyCount) else {
        return total
      }
      source = .memory(deUnsynchronise(raw))
    } else {
      source = .file(reader, base: bodyStart, count: bodyCount)
    }

    var pos = 0
    if major >= 3 && flags & 0x40 != 0 {
      guard let ext = source.read(0, 4) else { return total }
      let skip: Int
      if major == 3 {
        skip = 4 + be32(ext[0..<4])
      } else {
        guard let ss = syncsafe(ext[0..<4]) else { return total }
        skip = ss
      }
      guard skip >= 4, skip <= source.count else { return total }
      pos = skip
    }

    parseFrames(source, from: pos, major: major, headerUnsync: headerUnsync, into: &out)
    return total
  }

  static func parseFrames(
    _ src: ByteSource, from start: Int, major: Int, headerUnsync: Bool,
    into out: inout [EmbeddedLyricsCandidate]
  ) {
    let idLength = major == 2 ? 3 : 4
    let headerLength = major == 2 ? 6 : 10
    var pos = start
    var guardCount = 0
    while pos + headerLength <= src.count, guardCount < 100_000 {
      guardCount += 1
      guard let h = src.read(pos, headerLength) else { return }
      if h[0] == 0 { return }  // padding
      let idBytes = h[0..<idLength]
      guard isValidFrameID(idBytes) else { return }
      let id = String(decoding: idBytes, as: UTF8.self)
      var size: Int
      var formatFlags: UInt8 = 0
      switch major {
      case 2:
        size = Int(h[3]) << 16 | Int(h[4]) << 8 | Int(h[5])
      case 3:
        size = be32(h[4..<8])
        formatFlags = h[9]
      default:
        size = v24FrameSize(src, at: pos, raw: h[4..<8], idLength: idLength)
        formatFlags = h[9]
      }
      let dataStart = pos + headerLength
      let available = src.count - dataStart
      let truncated = size > available
      if truncated { size = available }

      if let kind = frameKind(id), size > 0, size <= maxPayloadBytes,
        let payload = src.read(dataStart, size),
        let data = framePayload(
          payload, major: major, formatFlags: formatFlags, headerUnsync: headerUnsync)
      {
        let candidate: EmbeddedLyricsCandidate?
        switch kind {
        case .uslt: candidate = parseUSLT(data)
        case .sylt: candidate = parseSYLT(data)
        case .txxx: candidate = parseTXXX(data)
        }
        if let candidate { out.append(candidate) }
      }
      if truncated { return }
      pos = dataStart + size
    }
  }

  enum FrameKind { case uslt, sylt, txxx }

  static func frameKind(_ id: String) -> FrameKind? {
    switch id {
    case "USLT", "ULT": return .uslt
    case "SYLT", "SLT": return .sylt
    case "TXXX", "TXX": return .txxx
    default: return nil
    }
  }

  static func isValidFrameID<C: Collection>(_ bytes: C) -> Bool where C.Element == UInt8 {
    !bytes.isEmpty && bytes.allSatisfy { (0x41...0x5A).contains($0) || (0x30...0x39).contains($0) }
  }

  /// ID3v2.4 frame size: syncsafe per spec, but some taggers (old iTunes) write plain big-endian
  /// sizes. Pick whichever lands on the next frame / padding / tag end.
  static func v24FrameSize(_ src: ByteSource, at pos: Int, raw: ArraySlice<UInt8>, idLength: Int)
    -> Int
  {
    let be = be32(raw)
    guard let ss = syncsafe(raw) else { return be }
    if ss == be { return ss }
    if plausibleNextFrame(src, at: pos + 10 + ss, idLength: idLength) { return ss }
    if plausibleNextFrame(src, at: pos + 10 + be, idLength: idLength) { return be }
    return ss
  }

  static func plausibleNextFrame(_ src: ByteSource, at next: Int, idLength: Int) -> Bool {
    if next == src.count { return true }
    guard next < src.count else { return false }
    let available = min(10, src.count - next)
    guard let b = src.read(next, available) else { return false }
    if b.allSatisfy({ $0 == 0 }) { return true }  // padding
    guard available >= idLength + 4, isValidFrameID(b[0..<idLength]) else { return false }
    return true
  }

  /// Strips per-frame extras (grouping, encryption, data length indicator), undoes
  /// unsynchronisation and inflates compressed frames. Nil for encrypted / broken frames.
  static func framePayload(_ payload: [UInt8], major: Int, formatFlags f: UInt8, headerUnsync: Bool)
    -> [UInt8]?
  {
    switch major {
    case 2:
      return payload
    case 3:
      let compressed = f & 0x80 != 0
      if f & 0x40 != 0 { return nil }  // encrypted
      var cursor = 0
      var declared: Int?
      if compressed {
        guard payload.count >= 4 else { return nil }
        declared = be32(payload[0..<4])
        cursor += 4
      }
      if f & 0x20 != 0 { cursor += 1 }  // grouping identity
      guard cursor <= payload.count else { return nil }
      let body = Array(payload[cursor...])
      if compressed {
        guard let declared, declared <= maxDecompressedBytes else { return nil }
        return inflateZlib(body)
      }
      return body
    default:
      if f & 0x04 != 0 { return nil }  // encrypted
      var cursor = 0
      if f & 0x40 != 0 { cursor += 1 }  // grouping identity
      var declared: Int?
      if f & 0x01 != 0 {  // data length indicator
        guard cursor + 4 <= payload.count else { return nil }
        declared = syncsafe(payload[cursor..<(cursor + 4)]) ?? be32(payload[cursor..<(cursor + 4)])
        cursor += 4
      }
      guard cursor <= payload.count else { return nil }
      var body = Array(payload[cursor...])
      if f & 0x02 != 0 || headerUnsync { body = deUnsynchronise(body) }
      if f & 0x08 != 0 {
        if let declared, declared > maxDecompressedBytes { return nil }
        return inflateZlib(body)
      }
      return body
    }
  }

  // MARK: Frame bodies

  static func parseUSLT(_ d: [UInt8]) -> EmbeddedLyricsCandidate? {
    guard d.count >= 4 else { return nil }
    let enc = d[0]
    let language = languageCode(d[1..<4])
    let (descriptor, next) = terminatedField(d, from: 4, encoding: enc)
    let bom = bomEndianness(descriptor)
    let text = decodeText(
      Array(d[next...]), encoding: enc, language: language, defaultLittleEndian: bom ?? true)
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return EmbeddedLyricsCandidate(text: text, priority: Priority.uslt, source: "USLT")
  }

  static func parseTXXX(_ d: [UInt8]) -> EmbeddedLyricsCandidate? {
    guard d.count >= 2 else { return nil }
    let enc = d[0]
    let (descBytes, next) = terminatedField(d, from: 1, encoding: enc)
    let bom = bomEndianness(descBytes)
    let description = decodeText(descBytes, encoding: enc, language: "", defaultLittleEndian: true)
      .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard txxxLyricsNames.contains(description) else { return nil }
    let text = decodeText(
      Array(d[next...]), encoding: enc, language: "", defaultLittleEndian: bom ?? true)
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return EmbeddedLyricsCandidate(text: text, priority: Priority.txxx, source: "TXXX")
  }

  static func parseSYLT(_ d: [UInt8]) -> EmbeddedLyricsCandidate? {
    guard d.count >= 6 else { return nil }
    let enc = d[0]
    let language = languageCode(d[1..<4])
    let timestampFormat = d[4]
    let contentType = d[5]
    guard timestampFormat == 2, contentType <= 2 else { return nil }
    let (descriptor, first) = terminatedField(d, from: 6, encoding: enc)
    var littleEndian = bomEndianness(descriptor) ?? true
    var entries: [(text: String, ms: Int)] = []
    var pos = first
    while pos < d.count, entries.count < 100_000 {
      let (raw, next) = terminatedField(d, from: pos, encoding: enc)
      guard next + 4 <= d.count else { break }
      if let bom = bomEndianness(raw) { littleEndian = bom }
      let text = decodeText(
        raw, encoding: enc, language: language, defaultLittleEndian: littleEndian)
      entries.append((text, be32(d[next..<(next + 4)])))
      pos = next + 4
    }
    guard let lrc = syltToLRC(entries) else { return nil }
    return EmbeddedLyricsCandidate(text: lrc, priority: Priority.sylt, source: "SYLT")
  }

  /// Converts SYLT `(text, ms)` entries to `[mm:ss.xxx]text` lines. Entries without newlines are
  /// one line each; otherwise entries are syllables joined into lines that break at `\n` (leading
  /// `\n` = syllable mode, trailing `\n` = line mode).
  public static func syltToLRC(_ entries: [(text: String, ms: Int)]) -> String? {
    guard !entries.isEmpty else { return nil }
    let normalized = entries.map {
      (
        text: $0.text.replacingOccurrences(of: "\r\n", with: "\n")
          .replacingOccurrences(of: "\r", with: "\n"),
        ms: max(0, $0.ms)
      )
    }
    var lines: [(ms: Int, text: String)] = []
    if !normalized.contains(where: { $0.text.contains("\n") }) {
      lines = normalized.map { ($0.ms, $0.text) }
    } else {
      var current: (ms: Int, text: String)?
      for entry in normalized {
        let parts = entry.text.components(separatedBy: "\n")
        for (i, part) in parts.enumerated() {
          if i > 0, let line = current {
            lines.append(line)
            current = nil
          }
          if part.isEmpty { continue }
          if current == nil {
            current = (entry.ms, part)
          } else {
            current!.text += part
          }
        }
      }
      if let current { lines.append(current) }
    }
    let rendered = lines.map { line -> String in
      let text = line.text.trimmingCharacters(in: .whitespaces)
      return "[\(formatTimestamp(line.ms))]\(text)"
    }
    guard lines.contains(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) else {
      return nil
    }
    return rendered.joined(separator: "\n")
  }

  static func formatTimestamp(_ ms: Int) -> String {
    let minutes = ms / 60_000
    let seconds = (ms / 1_000) % 60
    let millis = ms % 1_000
    return String(format: "%02ld:%02ld.%03ld", minutes, seconds, millis)
  }

  // MARK: APEv2

  /// Parses an APEv2 tag whose footer ends at `end`; returns the tag start.
  static func parseAPE(reader: FileReader, end: Int, into out: inout [EmbeddedLyricsCandidate])
    -> Int?
  {
    guard end >= 32, let footer = reader.read(end - 32, 32),
      footer[0..<8].elementsEqual("APETAGEX".utf8)
    else { return nil }
    let tagSize = le32(footer[12..<16])
    let itemCount = le32(footer[16..<20])
    let flags = le32(footer[20..<24])
    guard tagSize >= 32, tagSize <= end else { return nil }
    let itemsStart = end - tagSize
    let itemsEnd = end - 32
    var tagStart = itemsStart
    if flags & 0x8000_0000 != 0, itemsStart >= 32 { tagStart = itemsStart - 32 }

    var pos = itemsStart
    for _ in 0..<min(itemCount, 10_000) {
      guard pos + 8 <= itemsEnd, let h = reader.read(pos, 8) else { break }
      let valueSize = le32(h[0..<4])
      let itemFlags = le32(h[4..<8])
      let keyStart = pos + 8
      guard let keyWindow = reader.read(keyStart, min(256, itemsEnd - keyStart)),
        let nul = keyWindow.firstIndex(of: 0)
      else { break }
      let key = String(decoding: keyWindow[0..<nul], as: UTF8.self).lowercased()
      let valueStart = keyStart + nul + 1
      guard valueSize >= 0, valueStart <= itemsEnd, valueSize <= itemsEnd - valueStart else {
        break
      }
      let isText = (itemFlags >> 1) & 0x3 == 0
      if isText, apeLyricsKeys.contains(key), valueSize <= maxPayloadBytes,
        let value = reader.read(valueStart, valueSize)
      {
        let text = stripTrailingNULs(
          String(data: Data(value), encoding: .utf8) ?? decodeLegacy(value, language: ""))
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          out.append(EmbeddedLyricsCandidate(text: text, priority: Priority.ape, source: "APE"))
        }
      }
      pos = valueStart + valueSize
    }
    return tagStart
  }

  // MARK: Lyrics3v2

  /// Parses a Lyrics3v2 block ending at `end`; returns the block start.
  static func parseLyrics3v2(
    reader: FileReader, end: Int, into out: inout [EmbeddedLyricsCandidate]
  ) -> Int? {
    guard end >= 15 + 11, let trailer = reader.read(end - 15, 15),
      trailer[6..<15].elementsEqual("LYRICS200".utf8),
      let size = asciiNumber(trailer[0..<6])
    else { return nil }
    let start = end - 15 - size
    guard start >= 0, size >= 11, let block = reader.read(start, size),
      block[0..<11].elementsEqual("LYRICSBEGIN".utf8)
    else { return nil }
    var pos = 11
    while pos + 8 <= block.count {
      let id = String(decoding: block[pos..<(pos + 3)], as: UTF8.self)
      guard let fieldSize = asciiNumber(block[(pos + 3)..<(pos + 8)]),
        pos + 8 + fieldSize <= block.count
      else { break }
      let value = Array(block[(pos + 8)..<(pos + 8 + fieldSize)])
      if id == "LYR" {
        let text = stripTrailingNULs(decodeLegacy(value, language: ""))
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          out.append(
            EmbeddedLyricsCandidate(text: text, priority: Priority.lyrics3, source: "Lyrics3"))
        }
      }
      pos += 8 + fieldSize
    }
    return start
  }

  // MARK: Text decoding

  /// Splits a NUL-terminated field starting at `start`. UTF-16 encodings (1, 2) use a 2-byte
  /// `00 00` terminator aligned to the field start; others a single `00`.
  static func terminatedField(_ d: [UInt8], from start: Int, encoding: UInt8) -> ([UInt8], Int) {
    guard start < d.count else { return ([], d.count) }
    if encoding == 1 || encoding == 2 {
      var i = start
      while i + 1 < d.count {
        if d[i] == 0 && d[i + 1] == 0 { return (Array(d[start..<i]), i + 2) }
        i += 2
      }
      return (Array(d[start...]), d.count)
    }
    if let nul = d[start...].firstIndex(of: 0) { return (Array(d[start..<nul]), nul + 1) }
    return (Array(d[start...]), d.count)
  }

  /// `true` = little endian, `false` = big endian, nil = no UTF-16 BOM.
  static func bomEndianness(_ b: [UInt8]) -> Bool? {
    guard b.count >= 2 else { return nil }
    if b[0] == 0xFF && b[1] == 0xFE { return true }
    if b[0] == 0xFE && b[1] == 0xFF { return false }
    return nil
  }

  /// Decodes an ID3 text field (`0` legacy / `1` UTF-16 BOM / `2` UTF-16BE / `3` UTF-8).
  public static func decodeText(
    _ bytes: [UInt8], encoding: UInt8, language: String, defaultLittleEndian: Bool = true
  ) -> String {
    var text: String
    switch encoding {
    case 1:
      var body = bytes
      var little = defaultLittleEndian
      if let bom = bomEndianness(body) {
        little = bom
        body.removeFirst(2)
      }
      text = decodeUTF16(body, littleEndian: little)
    case 2:
      var body = bytes
      var little = false
      if let bom = bomEndianness(body) {  // tolerate a stray BOM
        little = bom
        body.removeFirst(2)
      }
      text = decodeUTF16(body, littleEndian: little)
    case 3:
      var body = bytes
      if body.starts(with: [0xEF, 0xBB, 0xBF]) { body.removeFirst(3) }
      text = String(decoding: body, as: UTF8.self)
    default:
      text = decodeLegacy(bytes, language: language)
    }
    if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
    return stripTrailingNULs(text)
  }

  static func decodeUTF16(_ bytes: [UInt8], littleEndian: Bool) -> String {
    let even = bytes.count & ~1
    guard even > 0 else { return "" }
    var units: [UInt16] = []
    units.reserveCapacity(even / 2)
    var i = 0
    while i < even {
      let a = UInt16(bytes[i])
      let b = UInt16(bytes[i + 1])
      units.append(littleEndian ? (a | b << 8) : (a << 8 | b))
      i += 2
    }
    return String(decoding: units, as: UTF16.self)
  }

  static let gb18030 = cfEncoding(.GB_18030_2000)
  static let big5 = cfEncoding(.big5)
  static let eucKR = cfEncoding(.EUC_KR)

  static func cfEncoding(_ e: CFStringEncodings) -> String.Encoding {
    String.Encoding(
      rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue)))
  }

  /// CJK-aware decoder for ID3 encoding `0` (nominally ISO-8859-1, in practice often the tagger's
  /// ANSI code page): ASCII / strict UTF-8 first, then by language: Chinese GB18030 → Big5,
  /// Japanese Shift-JIS → EUC-JP → GB18030, Korean EUC-KR → GB18030; unknown languages accept
  /// GB18030 only for valid text with adjacent high-byte pairs (so Latin-1 such as
  /// `Café über naïve` stays Latin-1); ISO-8859-1 otherwise.
  public static func decodeLegacy(_ bytes: [UInt8], language: String) -> String {
    if bytes.allSatisfy({ $0 < 0x80 }) { return String(decoding: bytes, as: UTF8.self) }
    let data = Data(bytes)
    if let s = String(data: data, encoding: .utf8) { return s }
    let chain: [String.Encoding]
    switch language.lowercased() {
    case "zho", "chi", "cmn", "yue": chain = [gb18030, big5]
    case "jpn": chain = [.shiftJIS, .japaneseEUC, gb18030]
    case "kor": chain = [eucKR, gb18030]
    default:
      chain = hasAdjacentHighBytePair(bytes) ? [gb18030] : []
    }
    for encoding in chain {
      if let s = strictDecode(data, encoding) { return s }
    }
    return String(data: data, encoding: .isoLatin1) ?? String(decoding: bytes, as: UTF8.self)
  }

  /// Decodes only when the bytes are valid in `encoding` (no replacement characters and a lossless
  /// round trip).
  static func strictDecode(_ data: Data, _ encoding: String.Encoding) -> String? {
    guard let s = String(data: data, encoding: encoding), !s.contains("\u{FFFD}"),
      let back = s.data(using: encoding, allowLossyConversion: false), back == data
    else { return nil }
    return s
  }

  static func hasAdjacentHighBytePair(_ b: [UInt8]) -> Bool {
    guard b.count >= 2 else { return false }
    for i in 0..<(b.count - 1)
    where (0x81...0xFE).contains(b[i]) && (0x80...0xFE).contains(b[i + 1]) {
      return true
    }
    return false
  }

  static func stripTrailingNULs(_ s: String) -> String {
    var t = s
    while t.hasSuffix("\0") { t.removeLast() }
    return t
  }

  static func languageCode(_ b: ArraySlice<UInt8>) -> String {
    String(decoding: b.filter { $0 >= 0x20 && $0 < 0x7F }, as: UTF8.self)
      .trimmingCharacters(in: .whitespaces).lowercased()
  }

  // MARK: Byte helpers

  /// Undoes ID3 unsynchronisation (`FF 00` → `FF`).
  public static func deUnsynchronise(_ b: [UInt8]) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(b.count)
    var i = 0
    while i < b.count {
      out.append(b[i])
      if b[i] == 0xFF && i + 1 < b.count && b[i + 1] == 0x00 {
        i += 2
      } else {
        i += 1
      }
    }
    return out
  }

  /// Inflates a zlib stream (RFC 1950). Apple's `.zlib` algorithm expects raw DEFLATE, so the
  /// 2-byte header, optional FDICT id and Adler-32 trailer are stripped first.
  static func inflateZlib(_ b: [UInt8]) -> [UInt8]? {
    guard !b.isEmpty, b.count <= maxCompressedBytes else { return nil }
    var start = 0
    var end = b.count
    if b.count >= 2, b[0] & 0x0F == 8, (UInt16(b[0]) << 8 | UInt16(b[1])) % 31 == 0 {
      start = 2
      if b[1] & 0x20 != 0 { start += 4 }
      if end - start >= 4 { end -= 4 }
    }
    guard start < end else { return nil }
    let raw = Data(b[start..<end]) as NSData
    guard let out = try? raw.decompressed(using: .zlib) else { return nil }
    return [UInt8](out as Data)
  }

  static func syncsafe(_ b: ArraySlice<UInt8>) -> Int? {
    guard b.count == 4, b.allSatisfy({ $0 < 0x80 }) else { return nil }
    return b.reduce(0) { $0 << 7 | Int($1) }
  }

  static func be32(_ b: ArraySlice<UInt8>) -> Int {
    b.reduce(0) { $0 << 8 | Int($1) }
  }

  static func le32(_ b: ArraySlice<UInt8>) -> Int {
    b.reversed().reduce(0) { $0 << 8 | Int($1) }
  }

  static func asciiNumber(_ b: ArraySlice<UInt8>) -> Int? {
    guard !b.isEmpty, b.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
    return Int(String(decoding: b, as: UTF8.self))
  }
}

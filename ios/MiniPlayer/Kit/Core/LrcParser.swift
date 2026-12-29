// Parser for `.lrc` time-synced and plain lyrics (port of the Android
// `LrcParser`):
//   - `[mm:ss.xx]`, `[mm:ss.xxx]`, `[mm:ss:xx]`, `[mm:ss,xx]` and `[mm:ss]` timestamps
//   - multi-timestamp compressed chorus lines (`[00:18.20][01:42.50]text`)
//   - global `[offset:+/-ms]` calibration header (applied as `raw - offset`)
//   - `[ti:]` / `[ar:]` tags (other ID tags are skipped)
//   - inline word-level `<mm:ss.xx>` karaoke tags are stripped
// Text without any timestamp yields an unsynced document (`isSynced == false`).

import Foundation

/// One lyric line. `timeMs` already has the document offset applied.
public struct LrcLine: Equatable, Sendable, Identifiable {
  public var id: Int
  public var timeMs: Int64
  public var text: String

  public init(id: Int, timeMs: Int64, text: String) {
    self.id = id
    self.timeMs = timeMs
    self.text = text
  }
}

/// Parsed lyrics document.
public struct LrcDocument: Equatable, Sendable {
  public var lines: [LrcLine]
  public var isSynced: Bool
  public var title: String?
  public var artist: String?
  /// Raw `[offset:]` value (ms); already applied to `lines[].timeMs`.
  public var offsetMs: Int64

  public init(
    lines: [LrcLine], isSynced: Bool, title: String? = nil, artist: String? = nil,
    offsetMs: Int64 = 0
  ) {
    self.lines = lines
    self.isSynced = isSynced
    self.title = title
    self.artist = artist
    self.offsetMs = offsetMs
  }

  public var isEmpty: Bool { lines.isEmpty }

  /// Plain text of all lines joined by newlines.
  public var plainText: String { lines.map(\.text).joined(separator: "\n") }

  /// Index of the last line whose `timeMs <= atMs` (binary search); nil before
  /// the first line, for empty documents and for unsynced lyrics.
  public func activeLineIndex(atMs pos: Int64) -> Int? {
    guard isSynced, let first = lines.first, pos >= first.timeMs else { return nil }
    var lo = 0
    var hi = lines.count - 1
    var ans = 0
    while lo <= hi {
      let mid = (lo + hi) / 2
      if lines[mid].timeMs <= pos {
        ans = mid
        lo = mid + 1
      } else {
        hi = mid - 1
      }
    }
    return ans
  }
}

public enum LrcParser {
  private static let timeTag = try! NSRegularExpression(
    pattern: #"\[(\d{1,3}):(\d{1,2})(?:[.:,](\d{1,3}))?\]"#)
  private static let karaokeTag = try! NSRegularExpression(
    pattern: #"<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>"#)
  private static let idTag = try! NSRegularExpression(
    pattern: #"^\[\s*([A-Za-z]+)\s*:([^\]]*)\]$"#)

  public static func parse(_ text: String) -> LrcDocument {
    var cleaned = text
    if cleaned.hasPrefix("\u{FEFF}") { cleaned.removeFirst() }
    cleaned = cleaned.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")

    var offset: Int64 = 0
    var title: String?
    var artist: String?
    var stamped: [(raw: Int64, order: Int, text: String)] = []
    var plain: [String] = []

    for rawLine in cleaned.components(separatedBy: "\n") {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.isEmpty { continue }
      let ns = line as NSString
      let full = NSRange(location: 0, length: ns.length)

      let matches = timeTag.matches(in: line, range: full)
      // Leading timestamps only (a run of tags at the start of the line).
      var leading: [NSTextCheckingResult] = []
      var cursor = 0
      for m in matches {
        // Allow whitespace between consecutive tags.
        let gap = ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
        if !gap.trimmingCharacters(in: .whitespaces).isEmpty { break }
        leading.append(m)
        cursor = m.range.location + m.range.length
      }

      if leading.isEmpty {
        if let id = idTag.firstMatch(in: line, range: full) {
          let key = ns.substring(with: id.range(at: 1)).lowercased()
          let value = ns.substring(with: id.range(at: 2)).trimmingCharacters(in: .whitespaces)
          switch key {
          case "offset":
            offset = Int64(value.replacingOccurrences(of: "+", with: "")) ?? 0
          case "ti":
            title = value.isEmpty ? nil : value
          case "ar":
            artist = value.isEmpty ? nil : value
          default:
            break
          }
          continue
        }
        plain.append(line)
        continue
      }

      var lyric = ns.substring(from: cursor)
      lyric = karaokeTag.stringByReplacingMatches(
        in: lyric, range: NSRange(location: 0, length: (lyric as NSString).length),
        withTemplate: ""
      ).trimmingCharacters(in: .whitespaces)

      for m in leading {
        let minutes = Int64(ns.substring(with: m.range(at: 1))) ?? 0
        let seconds = Int64(ns.substring(with: m.range(at: 2))) ?? 0
        var millis: Int64 = 0
        if m.range(at: 3).location != NSNotFound {
          let frac = ns.substring(with: m.range(at: 3))
          let v = Int64(frac) ?? 0
          switch frac.count {
          case 1: millis = v * 100
          case 2: millis = v * 10
          default: millis = v
          }
        }
        let raw = minutes * 60_000 + seconds * 1_000 + millis
        stamped.append((raw, stamped.count, lyric))
      }
    }

    if !stamped.isEmpty {
      let sorted = stamped.sorted { ($0.raw, $0.order) < ($1.raw, $1.order) }
      let lines = sorted.enumerated().map { idx, s in
        LrcLine(id: idx, timeMs: max(0, s.raw - offset), text: s.text)
      }
      return LrcDocument(
        lines: lines, isSynced: true, title: title, artist: artist, offsetMs: offset)
    }
    let lines = plain.enumerated().map { LrcLine(id: $0.offset, timeMs: 0, text: $0.element) }
    return LrcDocument(
      lines: lines, isSynced: false, title: title, artist: artist, offsetMs: offset)
  }
}

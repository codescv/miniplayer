// Smart filename parser used when embedded tags are missing and to build
// online metadata search queries (port of Android `SmartFilenameParser.kt`).
//
// - Strips quality/codec/watermark noise (`[320k]`, `[FLAC]`, `(Official Video)`).
// - Detects backing-track markers (`(Backing Track)`, `(伴奏)`) so the online
//   query title excludes them.
// - Extracts leading track numbers (`01 - `, `04. `, `Track 02 - `).
// - Splits `Artist - Title`.

import Foundation

public struct ParsedFilename: Equatable, Sendable {
  public var title: String
  /// Title with backing-track markers removed (used for online search).
  public var queryTitle: String
  public var artist: String?
  public var trackNumber: Int?
  public var isBackingTrack: Bool
  public var backingSuffix: String?
}

public enum SmartFilenameParser {
  private static let qualityNoise = try! NSRegularExpression(
    pattern:
      #"[\[\(（【]\s*(?:\d{2,4}\s*k(?:bps)?|flac|wav|mp3|aac|m4a|ape|alac|ogg|opus|hi-?res|lossless|无损|高音质|\d{2}\s*bit(?:\s*[-/·]\s*\d+(?:\.\d+)?\s*k(?:hz)?)?|\d+(?:\.\d+)?\s*khz|official\s*(?:music\s*)?(?:video|audio|mv|lyric\s*video)|lyrics?|mv|hd|uhd|fhd|4k|2k|1080p|720p|480p|60fps|web-?dl|webrip|cd\s*rip|remaster(?:ed)?(?:\s*\d{4})?|(?:www\.|[a-z0-9-]+\.(?:com|net|org|cn|cc|vip))[^\]\)】）\n]*)\s*[\]\)）】]"#,
    options: [.caseInsensitive])

  private static let backingBracket = try! NSRegularExpression(
    pattern:
      #"[\[\(（【]\s*((?:[a-z\s/-]*?\b(?:backing\s*track|jam\s*track|guitar\s*backing|minus\s*(?:guitar|vocals?|drums?|bass)|no\s*(?:guitar|vocals?)|karaoke|instrumental)\b[a-z0-9\s#♭♯/-]*)|(?:[^\]\)）】]*?(?:无吉他伴奏|吉他伴奏|贝斯伴奏|鼓伴奏|乐队伴奏|原版伴奏|纯伴奏|伴奏版|伴奏)))\s*[\]\)）】]"#,
    options: [.caseInsensitive])

  private static let backingTrailing = try! NSRegularExpression(
    pattern:
      #"(?:\s*[-_–—]\s*|\s+)(backing\s*track|guitar\s*backing(?:\s*track)?|jam\s*track|minus\s*guitar|无吉他伴奏|吉他伴奏|原版伴奏|伴奏)\s*$"#,
    options: [.caseInsensitive])

  private static let leadingTrack = try! NSRegularExpression(
    pattern:
      #"^\s*(?:(?:cd|disc|disk)\s*\d+\s*[-_.]\s*)?(?:track\s*)?#?(\d{1,3})\s*(?:[-_.–—)\]]\s+|\s+-\s+)"#,
    options: [.caseInsensitive])

  private static let blindTrack = try! NSRegularExpression(
    pattern: #"^(?:track|audio|曲目|音轨)\s*[-_ ]?\s*(\d{1,3})$"#, options: [.caseInsensitive])

  private static let multiSpace = try! NSRegularExpression(pattern: #"\s{2,}"#)

  /// Parses a file name (with or without extension).
  public static func parse(_ fileName: String) -> ParsedFilename {
    let stem = stripExtension(fileName).trimmingCharacters(in: .whitespaces)
    if stem.isEmpty {
      return ParsedFilename(
        title: fileName, queryTitle: fileName, artist: nil, trackNumber: nil,
        isBackingTrack: false, backingSuffix: nil)
    }
    if let m = blindTrack.firstMatch(in: stem, range: nsRange(stem)),
      let r = Range(m.range(at: 1), in: stem)
    {
      let cleaned = stem.replacingOccurrences(of: "_", with: " ")
      return ParsedFilename(
        title: cleaned, queryTitle: cleaned, artist: nil, trackNumber: Int(stem[r]),
        isBackingTrack: false, backingSuffix: nil)
    }

    var working = replace(qualityNoise, in: stem, with: " ")
    var backingSuffix: String?
    if let m = backingBracket.firstMatch(in: working, range: nsRange(working)),
      let inner = Range(m.range(at: 1), in: working), let whole = Range(m.range, in: working)
    {
      backingSuffix = "(" + working[inner].trimmingCharacters(in: .whitespaces) + ")"
      working.removeSubrange(whole)
    } else if let m = backingTrailing.firstMatch(in: working, range: nsRange(working)),
      let inner = Range(m.range(at: 1), in: working), let whole = Range(m.range, in: working)
    {
      backingSuffix = "(" + working[inner].trimmingCharacters(in: .whitespaces) + ")"
      working.removeSubrange(whole)
    }
    working = replace(qualityNoise, in: working, with: " ")

    var trackNumber: Int?
    if let m = leadingTrack.firstMatch(in: working, range: nsRange(working)),
      let numRange = Range(m.range(at: 1), in: working),
      let whole = Range(m.range, in: working)
    {
      let rest = working[whole.upperBound...]
      // Only treat as a track number when something meaningful follows.
      if rest.trimmingCharacters(in: .whitespaces).count > 0 {
        trackNumber = Int(working[numRange])
        working = String(rest)
      }
    }

    working = working.replacingOccurrences(of: "_", with: " ")
    working = replace(multiSpace, in: working, with: " ")

    var artist: String?
    var title = working
    for sep in [" - ", " – ", " — ", " -- "] {
      if let r = working.range(of: sep) {
        let left = working[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        let right = working[r.upperBound...].trimmingCharacters(in: .whitespaces)
        if !left.isEmpty && !right.isEmpty {
          artist = left
          title = right
        }
        break
      }
    }
    title = title.trimmingCharacters(
      in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-_.")))
    if title.isEmpty { title = stem }
    let displayTitle = backingSuffix.map { title + " " + $0 } ?? title
    return ParsedFilename(
      title: displayTitle, queryTitle: title, artist: artist, trackNumber: trackNumber,
      isBackingTrack: backingSuffix != nil, backingSuffix: backingSuffix)
  }

  public static func stripExtension(_ name: String) -> String {
    let ext = (name as NSString).pathExtension
    guard !ext.isEmpty, ext.count <= 5, !ext.contains(" ") else { return name }
    return (name as NSString).deletingPathExtension
  }

  private static func nsRange(_ s: String) -> NSRange { NSRange(s.startIndex..., in: s) }

  private static func replace(_ re: NSRegularExpression, in s: String, with t: String) -> String {
    re.stringByReplacingMatches(in: s, range: nsRange(s), withTemplate: t)
      .trimmingCharacters(in: .whitespaces)
  }
}

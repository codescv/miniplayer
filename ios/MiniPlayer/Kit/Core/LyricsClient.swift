// Zero-key synced lyrics from LRCLIB (https://lrclib.net):
//   1. `/api/get?track_name&artist_name[&album_name]&duration` exact lookup
//   2. `/api/search?track_name[&artist_name]` fallback, best hit by duration
// `syncedLyrics` is preferred over `plainLyrics`; instrumental hits are skipped.
// `LyricsStore` caches raw LRC text under Caches/MiniPlayer/lyrics, finds
// sidecar `.lrc` files next to local media and reads lyrics embedded in the
// media itself (`EmbeddedLyricsExtractor`).

import Foundation

public struct LyricsClient: Sendable {
  public var fetcher: HTTPFetching
  public var baseURL = "https://lrclib.net"

  public init(fetcher: HTTPFetching = URLSessionFetcher()) {
    self.fetcher = fetcher
  }

  /// Fetches lyrics for a track. Returns nil when nothing usable was found.
  public func fetchSynced(title: String, artist: String?, album: String?, durationMs: Int64?)
    async throws -> LrcDocument?
  {
    guard
      let raw = try await fetchRaw(
        title: title, artist: artist, album: album, durationMs: durationMs)
    else { return nil }
    let doc = LrcParser.parse(raw)
    return doc.isEmpty ? nil : doc
  }

  /// Same as `fetchSynced` but returns the raw LRC / plain text (for caching).
  /// Placeholder artists (未知歌手) are ignored.
  public func fetchRaw(title: String, artist: String?, album: String?, durationMs: Int64?)
    async throws -> String?
  {
    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanTitle.isEmpty else { return nil }
    let cleanArtist = artist?.trimmingCharacters(in: .whitespacesAndNewlines)
      .nilIfEmpty.flatMap { $0 == LibraryIndex.unknownArtist ? nil : $0 }
    let cleanAlbum = album?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
      .flatMap { $0 == LibraryIndex.unknownAlbum ? nil : $0 }
    let durationSec = durationMs.flatMap { $0 > 0 ? Int((Double($0) / 1000).rounded()) : nil }

    if let getURL = Self.getURL(
      base: baseURL, title: cleanTitle, artist: cleanArtist, album: cleanAlbum,
      durationSec: durationSec)
    {
      let (data, resp) = try await fetcher.fetch(request(getURL))
      if (200..<300).contains(resp.statusCode),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let text = Self.lyricsText(obj)
      {
        return text
      }
      // 404 / malformed → fall through to search.
    }

    guard let searchURL = Self.searchURL(base: baseURL, title: cleanTitle, artist: cleanArtist)
    else { return nil }
    let (data, resp) = try await fetcher.fetch(request(searchURL))
    guard (200..<300).contains(resp.statusCode) else {
      if resp.statusCode == 404 { return nil }
      throw MetadataClientError.badStatus(resp.statusCode)
    }
    guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
      return nil
    }
    let hits = arr.filter { ($0["instrumental"] as? Bool) != true && Self.lyricsText($0) != nil }
    guard !hits.isEmpty else { return nil }
    let ranked: [[String: Any]]
    if let target = durationMs, target > 0 {
      ranked = hits.sorted { a, b in
        let sa = Self.hasSynced(a) ? 0 : 1
        let sb = Self.hasSynced(b) ? 0 : 1
        let da = Self.durationDiff(a, target)
        let db = Self.durationDiff(b, target)
        // Prefer close-duration synced hits; tolerate ±3 s before falling to plain.
        let ka = (da <= 3000 ? 0 : 1, sa, da)
        let kb = (db <= 3000 ? 0 : 1, sb, db)
        return ka < kb
      }
    } else {
      ranked = hits.sorted { (Self.hasSynced($0) ? 0 : 1) < (Self.hasSynced($1) ? 0 : 1) }
    }
    return ranked.first.flatMap(Self.lyricsText)
  }

  /// Fetches using a `MetadataQuery` (use `MetadataQuery.from(track)`: its
  /// title has backing-track markers like 「(伴奏)」 stripped and unknown
  /// artists are nil, which LRCLIB matches far better than display values).
  public func fetchRaw(query: MetadataQuery) async throws -> String? {
    try await fetchRaw(
      title: query.title, artist: query.artist, album: query.album, durationMs: query.durationMs)
  }

  public func fetchSynced(query: MetadataQuery) async throws -> LrcDocument? {
    try await fetchSynced(
      title: query.title, artist: query.artist, album: query.album, durationMs: query.durationMs)
  }

  private func request(_ url: URL) -> URLRequest {
    var req = URLRequest(url: url)
    req.setValue(OnlineMetadataClient.userAgent, forHTTPHeaderField: "User-Agent")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    return req
  }

  // MARK: URL building & JSON helpers

  public static func getURL(
    base: String, title: String, artist: String?, album: String?, durationSec: Int?
  ) -> URL? {
    guard let artist else { return nil }
    var comps = URLComponents(string: base.trimmingSuffix("/") + "/api/get")
    var items = [
      URLQueryItem(name: "track_name", value: title),
      URLQueryItem(name: "artist_name", value: artist),
    ]
    if let album { items.append(URLQueryItem(name: "album_name", value: album)) }
    if let durationSec { items.append(URLQueryItem(name: "duration", value: String(durationSec))) }
    comps?.queryItems = items
    return comps?.url
  }

  public static func searchURL(base: String, title: String, artist: String?) -> URL? {
    var comps = URLComponents(string: base.trimmingSuffix("/") + "/api/search")
    var items = [URLQueryItem(name: "track_name", value: title)]
    if let artist { items.append(URLQueryItem(name: "artist_name", value: artist)) }
    comps?.queryItems = items
    return comps?.url
  }

  static func hasSynced(_ obj: [String: Any]) -> Bool {
    ((obj["syncedLyrics"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines))?
      .isEmpty == false
  }

  static func lyricsText(_ obj: [String: Any]) -> String? {
    if (obj["instrumental"] as? Bool) == true { return nil }
    if let s = obj["syncedLyrics"] as? String,
      !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      return s
    }
    if let p = obj["plainLyrics"] as? String,
      !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      return p
    }
    return nil
  }

  static func durationDiff(_ obj: [String: Any], _ targetMs: Int64) -> Int64 {
    guard let d = (obj["duration"] as? NSNumber)?.doubleValue else { return Int64.max / 2 }
    return abs(Int64(d * 1000) - targetMs)
  }
}

/// Disk cache for fetched lyrics plus sidecar `.lrc` discovery.
public enum LyricsStore {
  static let lock = NSLock()

  public static var directory: URL {
    let caches =
      FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return caches.appendingPathComponent("MiniPlayer/lyrics", isDirectory: true)
  }

  public static func cachedLyricsURL(trackID: String) -> URL {
    directory.appendingPathComponent(sanitize(trackID) + ".lrc")
  }

  public static func load(trackID: String) -> LrcDocument? {
    guard let raw = loadRaw(trackID: trackID) else { return nil }
    let doc = LrcParser.parse(raw)
    return doc.isEmpty ? nil : doc
  }

  public static func loadRaw(trackID: String) -> String? {
    lock.withLock {
      guard let data = try? Data(contentsOf: cachedLyricsURL(trackID: trackID)) else { return nil }
      return String(data: data, encoding: .utf8)
    }
  }

  public static func save(_ raw: String, trackID: String) {
    lock.withLock {
      let url = cachedLyricsURL(trackID: trackID)
      try? FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? Data(raw.utf8).write(to: url, options: .atomic)
    }
  }

  public static func remove(trackID: String) {
    lock.withLock { try? FileManager.default.removeItem(at: cachedLyricsURL(trackID: trackID)) }
  }

  /// Total bytes of cached lyrics.
  public static func cacheSizeBytes() -> Int64 {
    lock.withLock {
      guard
        let files = try? FileManager.default.contentsOfDirectory(
          at: directory, includingPropertiesForKeys: [.fileSizeKey])
      else { return 0 }
      return files.reduce(Int64(0)) {
        $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
      }
    }
  }

  /// Deletes every cached lyrics file.
  public static func clearCache() {
    lock.withLock { try? FileManager.default.removeItem(at: directory) }
  }

  /// Reads `<media basename>.lrc` (any case of the extension) next to the
  /// media file, decoding UTF-8 / UTF-16 (BOM) / GB18030.
  public static func sidecarLRC(for mediaURL: URL) -> String? {
    guard mediaURL.isFileURL else { return nil }
    let base = mediaURL.deletingPathExtension()
    for ext in ["lrc", "LRC", "Lrc"] {
      let candidate = base.appendingPathExtension(ext)
      if let data = try? Data(contentsOf: candidate), let text = decode(data) {
        return text
      }
    }
    return nil
  }

  /// Lyrics embedded in the media file itself (ID3 `SYLT` / `USLT` / `TXXX`, Lyrics3v2, APEv2, then
  /// `AVURLAsset` lyric metadata), as LRC or plain text.
  public static func embeddedLRC(for mediaURL: URL) async -> String? {
    guard mediaURL.isFileURL else { return nil }
    return await EmbeddedLyricsExtractor.lyrics(for: mediaURL)
  }

  /// Local lyrics for a track, in priority order:
  /// 1. sidecar `.lrc` next to the media file;
  /// 2. embedded **synced** lyrics (beat the LRCLIB cache);
  /// 3. cached LRCLIB lyrics;
  /// 4. embedded plain (unsynced) lyrics.
  public static func loadLocalLyrics(trackID: String, mediaURL: URL?) async -> LrcDocument? {
    var embeddedPlain: LrcDocument?
    if let mediaURL {
      if let raw = sidecarLRC(for: mediaURL) {
        let doc = LrcParser.parse(raw)
        if !doc.isEmpty { return doc }
      }
      if let raw = await embeddedLRC(for: mediaURL) {
        let doc = LrcParser.parse(raw)
        if !doc.isEmpty {
          if doc.isSynced { return doc }
          embeddedPlain = doc
        }
      }
    }
    if let cached = load(trackID: trackID) { return cached }
    return embeddedPlain
  }

  static func decode(_ data: Data) -> String? {
    if data.starts(with: [0xEF, 0xBB, 0xBF]) {
      return String(data: data.dropFirst(3), encoding: .utf8)
    }
    if data.starts(with: [0xFF, 0xFE]) { return String(data: data, encoding: .utf16LittleEndian) }
    if data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16BigEndian) }
    if let s = String(data: data, encoding: .utf8) { return s }
    let gb = CFStringConvertEncodingToNSStringEncoding(
      CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
    if let s = String(data: data, encoding: String.Encoding(rawValue: gb)) { return s }
    return String(data: data, encoding: .isoLatin1)
  }

  static func sanitize(_ id: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
    let s = String(id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    return s.isEmpty ? "_" : s
  }
}

extension String {
  fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
  fileprivate func trimmingSuffix(_ suffix: String) -> String {
    var s = self
    while s.hasSuffix(suffix) { s.removeLast(suffix.count) }
    return s
  }
}

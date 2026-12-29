// Zero-key online metadata & cover-art completion:
//   - MusicBrainz recording search (JSON, polite User-Agent, no API key)
//   - Cover Art Archive front covers for MusicBrainz releases
//   - iTunes Search API (songs, 1000x1000 artwork)
// Candidates are merged, scored against the local track (title/artist
// similarity + duration proximity) and presented in a picker; the chosen one is
// persisted as a `TagOverride`.

import Foundation

/// One online metadata candidate.
public struct MetadataCandidate: Identifiable, Codable, Hashable, Sendable {
  public enum Source: String, Codable, Sendable {
    case musicBrainz
    case iTunes
  }

  public var id: String
  public var source: Source
  public var title: String
  public var artist: String
  public var album: String?
  public var year: Int?
  public var genre: String?
  public var trackNumber: Int?
  public var durationMs: Int64?
  public var coverURL: String?
  /// MusicBrainz release MBID (used to build the Cover Art Archive URL).
  public var releaseID: String?
  public var score: Double

  public init(
    id: String, source: Source, title: String, artist: String, album: String? = nil,
    year: Int? = nil, genre: String? = nil, trackNumber: Int? = nil, durationMs: Int64? = nil,
    coverURL: String? = nil, releaseID: String? = nil, score: Double = 0
  ) {
    self.id = id
    self.source = source
    self.title = title
    self.artist = artist
    self.album = album
    self.year = year
    self.genre = genre
    self.trackNumber = trackNumber
    self.durationMs = durationMs
    self.coverURL = coverURL
    self.releaseID = releaseID
    self.score = score
  }

  /// Converts the candidate into a persisted tag override.
  public func asOverride() -> TagOverride {
    TagOverride(
      title: title, artist: artist, album: album, albumArtist: nil, year: year, genre: genre,
      trackNumber: trackNumber, coverURL: coverURL)
  }
}

/// Search query derived from a local track.
public struct MetadataQuery: Equatable, Sendable {
  public var title: String
  public var artist: String?
  public var album: String?
  public var durationMs: Int64?

  public init(title: String, artist: String? = nil, album: String? = nil, durationMs: Int64? = nil)
  {
    self.title = title
    self.artist = artist
    self.album = album
    self.durationMs = durationMs
  }

  /// Builds a query from embedded tags, falling back to the smart filename
  /// parser (backing-track markers stripped).
  public static func from(_ track: Track) -> MetadataQuery {
    let parsed = SmartFilenameParser.parse(track.location.fileName)
    let title = track.override?.title?.nonBlank ?? track.title?.nonBlank ?? parsed.queryTitle
    let artist = track.override?.artist?.nonBlank ?? track.artist?.nonBlank ?? parsed.artist
    let album = track.override?.album?.nonBlank ?? track.album?.nonBlank
    return MetadataQuery(
      title: title, artist: artist, album: album,
      durationMs: track.durationMs > 0 ? track.durationMs : nil)
  }
}

/// Minimal HTTP abstraction so the clients can be unit tested offline.
public protocol HTTPFetching: Sendable {
  func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public enum MetadataClientError: Error, Equatable {
  case badStatus(Int)
  case invalidResponse
}

/// `URLSession`-backed fetcher with a size cap and timeout.
public struct URLSessionFetcher: HTTPFetching {
  public var session: URLSession
  public var maxBytes: Int

  public init(session: URLSession = .shared, maxBytes: Int = 8 * 1024 * 1024) {
    self.session = session
    self.maxBytes = maxBytes
  }

  public func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    var req = request
    if req.timeoutInterval > 15 { req.timeoutInterval = 15 }
    let (data, response) = try await session.data(for: req)
    guard let http = response as? HTTPURLResponse else { throw MetadataClientError.invalidResponse }
    guard data.count <= maxBytes else { throw MetadataClientError.invalidResponse }
    return (data, http)
  }
}

/// MusicBrainz + Cover Art Archive + iTunes metadata completer.
public struct OnlineMetadataClient: Sendable {
  public static let userAgent = "MiniPlayer-iOS/1.0 (https://github.com/codescv/miniplayer)"

  public var fetcher: HTTPFetching
  public var musicBrainzBase = "https://musicbrainz.org/ws/2"
  public var coverArtBase = "https://coverartarchive.org"
  public var iTunesBase = "https://itunes.apple.com"
  public var iTunesCountry = "US"

  public init(fetcher: HTTPFetching = URLSessionFetcher()) {
    self.fetcher = fetcher
  }

  // MARK: Search

  /// Queries both providers concurrently and returns de-duplicated candidates
  /// sorted by descending score. Provider failures are tolerated.
  public func searchCandidates(for query: MetadataQuery, limit: Int = 12) async
    -> [MetadataCandidate]
  {
    async let mb = (try? await searchMusicBrainz(query)) ?? []
    async let it = (try? await searchITunes(query)) ?? []
    let merged = await mb + it
    return Self.rank(merged, against: query, limit: limit)
  }

  public func searchMusicBrainz(_ query: MetadataQuery) async throws -> [MetadataCandidate] {
    guard let url = Self.musicBrainzURL(base: musicBrainzBase, query: query) else { return [] }
    var req = URLRequest(url: url)
    req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, resp) = try await fetcher.fetch(req)
    guard (200..<300).contains(resp.statusCode) else {
      throw MetadataClientError.badStatus(resp.statusCode)
    }
    return try Self.parseMusicBrainz(data, coverArtBase: coverArtBase)
  }

  public func searchITunes(_ query: MetadataQuery) async throws -> [MetadataCandidate] {
    guard let url = Self.iTunesURL(base: iTunesBase, query: query, country: iTunesCountry) else {
      return []
    }
    var req = URLRequest(url: url)
    req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
    let (data, resp) = try await fetcher.fetch(req)
    guard (200..<300).contains(resp.statusCode) else {
      throw MetadataClientError.badStatus(resp.statusCode)
    }
    return try Self.parseITunes(data)
  }

  /// Downloads cover art bytes (follows Cover Art Archive redirects).
  public func downloadCover(_ urlString: String) async throws -> Data {
    guard let url = URL(string: urlString), url.scheme == "https" || url.scheme == "http" else {
      throw MetadataClientError.invalidResponse
    }
    var req = URLRequest(url: url)
    req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
    let (data, resp) = try await fetcher.fetch(req)
    guard (200..<300).contains(resp.statusCode), !data.isEmpty else {
      throw MetadataClientError.badStatus(resp.statusCode)
    }
    return data
  }

  // MARK: URL builders

  public static func musicBrainzURL(base: String, query: MetadataQuery, limit: Int = 10) -> URL? {
    var lucene = "recording:\"\(escapeLucene(query.title))\""
    if let artist = query.artist?.nonBlank {
      lucene += " AND artist:\"\(escapeLucene(artist))\""
    }
    if let album = query.album?.nonBlank {
      lucene += " AND release:\"\(escapeLucene(album))\""
    }
    var comps = URLComponents(string: base + "/recording")
    comps?.queryItems = [
      URLQueryItem(name: "query", value: lucene),
      URLQueryItem(name: "fmt", value: "json"),
      URLQueryItem(name: "limit", value: String(limit)),
    ]
    return comps?.url
  }

  public static func iTunesURL(base: String, query: MetadataQuery, country: String, limit: Int = 10)
    -> URL?
  {
    let term = [query.artist?.nonBlank, query.title.nonBlank].compactMap { $0 }.joined(
      separator: " ")
    guard !term.isEmpty else { return nil }
    var comps = URLComponents(string: base + "/search")
    comps?.queryItems = [
      URLQueryItem(name: "term", value: term),
      URLQueryItem(name: "entity", value: "song"),
      URLQueryItem(name: "media", value: "music"),
      URLQueryItem(name: "limit", value: String(limit)),
      URLQueryItem(name: "country", value: country),
    ]
    return comps?.url
  }

  public static func coverArtURL(base: String, releaseID: String) -> String {
    "\(base)/release/\(releaseID)/front-500"
  }

  /// Upgrades `.../100x100bb.jpg` iTunes artwork URLs to 1000x1000.
  public static func upgradeITunesArtwork(_ url: String?) -> String? {
    guard let url else { return nil }
    let re = try! NSRegularExpression(pattern: #"/\d+x\d+(bb)?\.(jpg|png)$"#)
    let range = NSRange(url.startIndex..., in: url)
    return re.stringByReplacingMatches(in: url, range: range, withTemplate: "/1000x1000bb.$2")
  }

  static func escapeLucene(_ s: String) -> String {
    var out = ""
    for ch in s {
      if "+-&|!(){}[]^\"~*?:\\/".contains(ch) { out.append("\\") }
      out.append(ch)
    }
    return out
  }

  // MARK: JSON parsing

  private struct MBResponse: Decodable {
    struct Recording: Decodable {
      struct Credit: Decodable {
        var name: String
        var joinphrase: String?
      }
      struct Release: Decodable {
        struct Group: Decodable {
          var primaryType: String?
          enum CodingKeys: String, CodingKey { case primaryType = "primary-type" }
        }
        struct Medium: Decodable {
          struct T: Decodable { var number: String? }
          var track: [T]?
        }
        var id: String
        var title: String
        var date: String?
        var status: String?
        var releaseGroup: Group?
        var media: [Medium]?
        enum CodingKeys: String, CodingKey {
          case id, title, date, status, media
          case releaseGroup = "release-group"
        }
      }
      struct Tag: Decodable {
        var name: String
        var count: Int?
      }
      var id: String
      var title: String
      var length: Int64?
      var score: Int?
      var artistCredit: [Credit]?
      var releases: [Release]?
      var tags: [Tag]?
      enum CodingKeys: String, CodingKey {
        case id, title, length, score, releases, tags
        case artistCredit = "artist-credit"
      }
    }
    var recordings: [Recording]
  }

  /// Parses a MusicBrainz `/ws/2/recording?fmt=json` response. Prefers
  /// official album releases for the album/cover.
  public static func parseMusicBrainz(
    _ data: Data, coverArtBase: String = "https://coverartarchive.org"
  )
    throws -> [MetadataCandidate]
  {
    let resp = try JSONDecoder().decode(MBResponse.self, from: data)
    return resp.recordings.map { rec in
      let artist = (rec.artistCredit ?? []).map { $0.name + ($0.joinphrase ?? "") }.joined()
        .trimmingCharacters(in: .whitespaces)
      let releases = rec.releases ?? []
      let preferred =
        releases.first {
          $0.status?.lowercased() == "official"
            && $0.releaseGroup?.primaryType?.lowercased() == "album"
        } ?? releases.first { $0.status?.lowercased() == "official" } ?? releases.first
      let trackNo = preferred?.media?.first?.track?.first?.number.flatMap { Int($0) }
      let genre = rec.tags?.max { ($0.count ?? 0) < ($1.count ?? 0) }?.name.capitalized
      return MetadataCandidate(
        id: "mb:" + rec.id, source: .musicBrainz, title: rec.title,
        artist: artist.isEmpty ? LibraryIndex.unknownArtist : artist, album: preferred?.title,
        year: extractYear(preferred?.date), genre: genre, trackNumber: trackNo,
        durationMs: rec.length,
        coverURL: preferred.map { coverArtURL(base: coverArtBase, releaseID: $0.id) },
        releaseID: preferred?.id, score: Double(rec.score ?? 0) / 100)
    }
  }

  private struct ITunesResponse: Decodable {
    struct Item: Decodable {
      var trackId: Int64?
      var trackName: String?
      var artistName: String?
      var collectionName: String?
      var artworkUrl100: String?
      var releaseDate: String?
      var trackTimeMillis: Int64?
      var primaryGenreName: String?
      var trackNumber: Int?
      var kind: String?
    }
    var results: [Item]
  }

  /// Parses an iTunes Search API response (songs only).
  public static func parseITunes(_ data: Data) throws -> [MetadataCandidate] {
    let resp = try JSONDecoder().decode(ITunesResponse.self, from: data)
    return resp.results.compactMap { item in
      guard let title = item.trackName, let artist = item.artistName else { return nil }
      if let kind = item.kind, kind != "song" { return nil }
      return MetadataCandidate(
        id: "it:" + String(item.trackId ?? Int64(abs(title.hashValue % 1_000_000))),
        source: .iTunes, title: title, artist: artist, album: item.collectionName,
        year: extractYear(item.releaseDate), genre: item.primaryGenreName,
        trackNumber: item.trackNumber, durationMs: item.trackTimeMillis,
        coverURL: upgradeITunesArtwork(item.artworkUrl100), releaseID: nil, score: 0)
    }
  }

  static func extractYear(_ raw: String?) -> Int? {
    guard let raw, raw.count >= 4, let y = Int(raw.prefix(4)), (1000...2999).contains(y) else {
      return nil
    }
    return y
  }

  // MARK: Scoring

  /// Scores a candidate in [0, 1]: 50% title similarity, 30% artist
  /// similarity, 20% duration proximity (full within 3 s, zero beyond 20 s).
  public static func score(_ c: MetadataCandidate, against q: MetadataQuery) -> Double {
    let titleSim = similarity(c.title, q.title)
    let artistSim: Double
    if let a = q.artist?.nonBlank {
      // Multi-artist credits: best match among split names or the full credit.
      let names = LibraryIndex.splitArtists(c.artist) + [c.artist]
      artistSim = names.map { similarity($0, a) }.max() ?? 0
    } else {
      artistSim = 0.5
    }
    var durationScore = 0.5
    if let qd = q.durationMs, let cd = c.durationMs, qd > 0, cd > 0 {
      let delta = Double(abs(qd - cd)) / 1000
      durationScore = delta <= 3 ? 1 : max(0, 1 - (delta - 3) / 17)
    }
    var s = 0.5 * titleSim + 0.3 * artistSim + 0.2 * durationScore
    if c.coverURL != nil { s += 0.01 }  // Tie-break towards candidates with art.
    return min(1, s)
  }

  /// Scores, de-duplicates (same normalized title+artist+album) and sorts.
  public static func rank(_ candidates: [MetadataCandidate], against q: MetadataQuery, limit: Int)
    -> [MetadataCandidate]
  {
    var best: [String: MetadataCandidate] = [:]
    for var c in candidates {
      c.score = score(c, against: q)
      let key = [
        normalizeForCompare(c.title), normalizeForCompare(c.artist),
        normalizeForCompare(c.album ?? ""),
      ]
      .joined(separator: "|")
      if let existing = best[key] {
        // Keep the higher score; inherit cover art if the winner lacks it.
        var winner = existing.score >= c.score ? existing : c
        if winner.coverURL == nil { winner.coverURL = existing.coverURL ?? c.coverURL }
        best[key] = winner
      } else {
        best[key] = c
      }
    }
    return Array(
      best.values.sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }.prefix(
        limit))
  }

  /// Normalized Levenshtein similarity in [0, 1].
  public static func similarity(_ a: String, _ b: String) -> Double {
    let x = Array(normalizeForCompare(a))
    let y = Array(normalizeForCompare(b))
    if x.isEmpty && y.isEmpty { return 1 }
    if x.isEmpty || y.isEmpty { return 0 }
    if x == y { return 1 }
    var prev = Array(0...y.count)
    var cur = [Int](repeating: 0, count: y.count + 1)
    for i in 1...x.count {
      cur[0] = i
      for j in 1...y.count {
        cur[j] = Swift.min(
          prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
      }
      swap(&prev, &cur)
    }
    return 1 - Double(prev[y.count]) / Double(Swift.max(x.count, y.count))
  }

  /// Lowercases, folds diacritics/width, removes bracketed suffixes
  /// ("(Remastered 2011)") and punctuation.
  public static func normalizeForCompare(_ s: String) -> String {
    var t = s.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    if let re = try? NSRegularExpression(pattern: #"\s*[\(\[（【][^\)\]）】]*[\)\]）】]"#) {
      t = re.stringByReplacingMatches(
        in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
    }
    let allowed = CharacterSet.alphanumerics.union(.whitespaces)
    t = String(String.UnicodeScalarView(t.unicodeScalars.filter { allowed.contains($0) }))
    return t.split(separator: " ").joined(separator: " ")
  }
}

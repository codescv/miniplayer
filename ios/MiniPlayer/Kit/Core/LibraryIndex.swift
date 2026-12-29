// Library grouping, search and sorting (Tracks / Albums / Artists / Videos /
// Folders views). Pure functions over `[Track]` so they are trivially testable.

import Foundation

public enum TrackSortOrder: String, CaseIterable, Codable, Sendable, Identifiable {
  case title
  case artist
  case album
  case recentlyAdded
  case duration
  case bpm

  public var id: String { rawValue }

  public var label: String {
    switch self {
    case .title: return L10n.t(.sortTitle)
    case .artist: return L10n.t(.sortArtist)
    case .album: return L10n.t(.sortAlbum)
    case .recentlyAdded: return L10n.t(.sortRecentlyAdded)
    case .duration: return L10n.t(.sortDuration)
    case .bpm: return L10n.t(.sortBpm)
    }
  }
}

public struct AlbumGroup: Identifiable, Hashable, Sendable {
  public var id: String { StableID.fnv1a64("album|" + title + "|" + albumArtist) }
  public var title: String
  public var albumArtist: String
  public var year: Int?
  public var tracks: [Track]
  public var isUnknown: Bool

  /// First track with artwork (used as the album cover).
  public var coverTrack: Track? { tracks.first { $0.artworkFile != nil } ?? tracks.first }
  public var totalDurationMs: Int64 { tracks.reduce(0) { $0 + $1.durationMs } }
}

public struct ArtistGroup: Identifiable, Hashable, Sendable {
  public var id: String { StableID.fnv1a64("artist|" + name) }
  public var name: String
  public var tracks: [Track]
  public var albums: [AlbumGroup]
}

public struct FolderGroup: Identifiable, Hashable, Sendable {
  public var id: String { rootID + "|" + path }
  public var rootID: String
  public var path: String
  public var tracks: [Track]

  public var displayName: String {
    path.isEmpty ? "/" : (path as NSString).lastPathComponent
  }
}

/// A subfolder entry in the hierarchical folder browser.
public struct FolderNode: Identifiable, Hashable, Sendable {
  public var id: String { rootID + "|" + path }
  public var rootID: String
  /// Normalized root-relative path ("" = the root itself).
  public var path: String
  public var name: String
  /// Number of media files in this folder and all its descendants.
  public var trackCount: Int
  public var subfolderCount: Int

  public init(rootID: String, path: String, name: String, trackCount: Int, subfolderCount: Int) {
    self.rootID = rootID
    self.path = path
    self.name = name
    self.trackCount = trackCount
    self.subfolderCount = subfolderCount
  }
}

/// Contents of one folder in the hierarchical browser.
public struct FolderListing: Hashable, Sendable {
  public var rootID: String
  public var path: String
  /// Direct subfolders (natural order).
  public var subfolders: [FolderNode]
  /// Media files directly inside this folder (natural file-name order).
  public var tracks: [Track]
  /// Every media file in this folder and its descendants (natural path order).
  public var allTracks: [Track]

  /// Breadcrumb components: `[("", rootName?), ("A", "A"), ("A/B", "B")]` minus the root.
  public var breadcrumb: [(path: String, name: String)] {
    var out: [(String, String)] = []
    var acc = ""
    for comp in path.split(separator: "/") {
      acc = acc.isEmpty ? String(comp) : acc + "/" + comp
      out.append((acc, String(comp)))
    }
    return out
  }
}

public enum LibraryIndex {
  public static var unknownAlbum: String { L10n.t(.unknownAlbum) }
  public static var unknownArtist: String { L10n.t(.unknownArtist) }

  /// Artist names that contain separator characters but must not be split.
  public static let bandAllowlist: Set<String> = [
    "ac/dc", "simon & garfunkel", "earth, wind & fire", "hall & oates",
    "crosby, stills, nash & young",
    "mumford & sons", "florence + the machine", "years & years", "+/-", "k/da", "salt-n-pepa",
  ]

  private static let artistSeparator = try! NSRegularExpression(
    pattern: #"\s*(?:/|;|、|\bfeat\.|\bfeat\b|\bft\.|\bfeaturing\b)\s*"#,
    options: [.caseInsensitive])

  // MARK: Natural ordering

  /// Finder-style natural comparison ("Track 2" < "Track 10"), case and
  /// diacritic insensitive.
  public static func naturalLess(_ a: String, _ b: String) -> Bool {
    a.localizedStandardCompare(b) == .orderedAscending
  }

  // MARK: Artist splitting

  /// Splits a multi-artist credit ("A feat. B", "A / B", "A、B") into names,
  /// keeping allowlisted band names (e.g. "AC/DC") intact.
  public static func splitArtists(_ credit: String) -> [String] {
    let trimmed = credit.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    if bandAllowlist.contains(trimmed.lowercased()) { return [trimmed] }

    // Protect allowlisted names embedded in a longer credit.
    var protected = trimmed
    var placeholders: [String: String] = [:]
    for (i, band) in bandAllowlist.enumerated() {
      if let r = protected.range(of: band, options: [.caseInsensitive]) {
        let key = "\u{E000}\(i)\u{E001}"
        placeholders[key] = String(protected[r])
        protected.replaceSubrange(r, with: key)
      }
    }
    let ns = protected as NSString
    var parts: [String] = []
    var last = 0
    for m in artistSeparator.matches(in: protected, range: NSRange(location: 0, length: ns.length))
    {
      parts.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
      last = m.range.location + m.range.length
    }
    parts.append(ns.substring(from: last))

    var seen = Set<String>()
    var out: [String] = []
    for var p in parts {
      for (k, v) in placeholders { p = p.replacingOccurrences(of: k, with: v) }
      p = p.trimmingCharacters(
        in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "()（）")))
      guard !p.isEmpty, seen.insert(p.lowercased()).inserted else { continue }
      out.append(p)
    }
    return out.isEmpty ? [trimmed] : out
  }

  // MARK: Folder rules

  /// Drops tracks living under a practice folder or a 「不自动归类」 folder.
  public static func filterAutoGrouped(_ tracks: [Track], folderRules: [String: FolderRule])
    -> [Track]
  {
    guard !folderRules.isEmpty else { return tracks }
    var cache: [String: Bool] = [:]
    return tracks.filter { t in
      let key = t.location.rootID + "|" + t.location.folderPath
      if let hidden = cache[key] { return !hidden }
      let hidden = FolderRule.effective(
        rootID: t.location.rootID, relativeFolderPath: t.location.folderPath, rules: folderRules
      ).hidesFromAutoGrouping
      cache[key] = hidden
      return !hidden
    }
  }

  public static func effectiveFolderRule(
    rootID: String, relativeFolderPath: String, rules: [String: FolderRule]
  ) -> FolderRule {
    FolderRule.effective(rootID: rootID, relativeFolderPath: relativeFolderPath, rules: rules)
  }

  public static func albums(from tracks: [Track], folderRules: [String: FolderRule])
    -> [AlbumGroup]
  {
    albums(filterAutoGrouped(tracks, folderRules: folderRules))
  }

  public static func artists(from tracks: [Track], folderRules: [String: FolderRule])
    -> [ArtistGroup]
  {
    artists(filterAutoGrouped(tracks, folderRules: folderRules))
  }

  public static func videos(from tracks: [Track], folderRules: [String: FolderRule]) -> [Track] {
    videos(filterAutoGrouped(tracks, folderRules: folderRules))
  }

  // MARK: Hierarchical folders

  /// Lists one folder of a root: its direct subfolders and direct files.
  /// Folder rules never hide anything here.
  public static func browseFolder(_ tracks: [Track], rootID: String, path: String)
    -> FolderListing
  {
    let base = FolderRule.normalizeFolderPath(path)
    let prefix = base.isEmpty ? "" : base + "/"
    var direct: [Track] = []
    var all: [Track] = []
    var subCounts: [String: Int] = [:]
    var subSubs: [String: Set<String>] = [:]
    for t in tracks where t.location.rootID == rootID {
      let folder = FolderRule.normalizeFolderPath(t.location.folderPath)
      if folder == base {
        direct.append(t)
        all.append(t)
        continue
      }
      guard base.isEmpty || folder.hasPrefix(prefix) else { continue }
      all.append(t)
      let rest = String(folder.dropFirst(prefix.count))
      let comps = rest.split(separator: "/", maxSplits: 2).map(String.init)
      guard let first = comps.first else { continue }
      subCounts[first, default: 0] += 1
      if comps.count > 1 { subSubs[first, default: []].insert(comps[1]) }
    }
    let subs = subCounts.map { name, count in
      FolderNode(
        rootID: rootID, path: prefix + name, name: name, trackCount: count,
        subfolderCount: subSubs[name]?.count ?? 0)
    }.sorted { naturalLess($0.name, $1.name) }
    direct.sort { naturalLess($0.location.fileName, $1.location.fileName) }
    all.sort { naturalLess($0.location.relativePath, $1.location.relativePath) }
    return FolderListing(
      rootID: rootID, path: base, subfolders: subs, tracks: direct, allTracks: all)
  }

  // MARK: Grouping

  public static func albums(_ tracks: [Track]) -> [AlbumGroup] {
    var buckets: [String: [Track]] = [:]
    var keys: [String: (String, String, Bool)] = [:]
    for t in tracks where t.kind == .audio {
      let unknown = t.hasUnknownAlbum
      let title = t.displayAlbum
      let artist = unknown ? "" : t.displayAlbumArtist
      let key = title.lowercased() + "\u{1F}" + artist.lowercased()
      buckets[key, default: []].append(t)
      if keys[key] == nil { keys[key] = (title, artist, unknown) }
    }
    var groups = buckets.map { key, list -> AlbumGroup in
      let (title, artist, unknown) = keys[key]!
      let sorted = list.sorted(by: albumTrackOrder)
      return AlbumGroup(
        title: title, albumArtist: unknown ? unknownArtist : artist,
        year: sorted.compactMap(\.displayYear).min(), tracks: sorted, isUnknown: unknown)
    }
    groups.sort { a, b in
      if a.isUnknown != b.isUnknown { return !a.isUnknown }  // Unknown bucket last.
      let c = a.title.localizedStandardCompare(b.title)
      if c != .orderedSame { return c == .orderedAscending }
      return naturalLess(a.albumArtist, b.albumArtist)
    }
    return groups
  }

  public static func artists(_ tracks: [Track]) -> [ArtistGroup] {
    var buckets: [String: (name: String, tracks: [Track])] = [:]
    for t in tracks where t.kind == .audio {
      for name in splitArtists(t.displayArtist) {
        let key = name.lowercased()
        if buckets[key] == nil { buckets[key] = (name, []) }
        buckets[key]!.tracks.append(t)
      }
    }
    return buckets.values.map { entry in
      ArtistGroup(
        name: entry.name, tracks: entry.tracks.sorted(by: titleOrder),
        albums: albums(entry.tracks))
    }.sorted { a, b in
      if (a.name == unknownArtist) != (b.name == unknownArtist) { return b.name == unknownArtist }
      return naturalLess(a.name, b.name)
    }
  }

  public static func videos(_ tracks: [Track]) -> [Track] {
    tracks.filter { $0.kind == .video }.sorted(by: titleOrder)
  }

  public static func folders(_ tracks: [Track]) -> [FolderGroup] {
    var buckets: [String: FolderGroup] = [:]
    for t in tracks {
      let key = t.location.rootID + "|" + t.location.folderPath
      if buckets[key] == nil {
        buckets[key] = FolderGroup(
          rootID: t.location.rootID, path: t.location.folderPath, tracks: [])
      }
      buckets[key]!.tracks.append(t)
    }
    return buckets.values.map { g in
      var g = g
      g.tracks.sort { naturalLess($0.location.fileName, $1.location.fileName) }
      return g
    }.sorted { a, b in
      if a.rootID != b.rootID { return a.rootID < b.rootID }
      return naturalLess(a.path, b.path)
    }
  }

  // MARK: Search & sort

  /// Case/diacritic/width-insensitive multi-token search across title, artist,
  /// album, genre and file name. Every token must match some field.
  public static func search(_ tracks: [Track], query: String) -> [Track] {
    let tokens = normalize(query).split(separator: " ").map(String.init).filter { !$0.isEmpty }
    guard !tokens.isEmpty else { return tracks }
    return tracks.filter { t in
      let haystack = normalize(
        [
          t.displayTitle, t.displayArtist, t.displayAlbum, t.displayAlbumArtist,
          t.displayGenre ?? "", t.location.fileName,
        ].joined(separator: " "))
      return tokens.allSatisfy { haystack.contains($0) }
    }
  }

  public static func sorted(_ tracks: [Track], by order: TrackSortOrder) -> [Track] {
    switch order {
    case .title:
      return tracks.sorted(by: titleOrder)
    case .artist:
      return tracks.sorted { a, b in
        let c = a.displayArtist.localizedStandardCompare(b.displayArtist)
        return c == .orderedSame ? titleOrder(a, b) : c == .orderedAscending
      }
    case .album:
      return tracks.sorted { a, b in
        let c = a.displayAlbum.localizedStandardCompare(b.displayAlbum)
        return c == .orderedSame ? albumTrackOrder(a, b) : c == .orderedAscending
      }
    case .recentlyAdded:
      return tracks.sorted { a, b in
        a.addedAt == b.addedAt ? titleOrder(a, b) : a.addedAt > b.addedAt
      }
    case .duration:
      return tracks.sorted { a, b in
        a.durationMs == b.durationMs ? titleOrder(a, b) : a.durationMs < b.durationMs
      }
    case .bpm:
      // Tracks without BPM go last.
      return tracks.sorted { a, b in
        switch (a.bpm, b.bpm) {
        case (let x?, let y?): return x == y ? titleOrder(a, b) : x < y
        case (.some, nil): return true
        case (nil, .some): return false
        default: return titleOrder(a, b)
        }
      }
    }
  }

  public static func titleOrder(_ a: Track, _ b: Track) -> Bool {
    let c = a.displayTitle.localizedStandardCompare(b.displayTitle)
    if c != .orderedSame { return c == .orderedAscending }
    return a.id < b.id
  }

  public static func albumTrackOrder(_ a: Track, _ b: Track) -> Bool {
    let da = a.discNumber ?? 1
    let db = b.discNumber ?? 1
    if da != db { return da < db }
    switch (a.displayTrackNumber, b.displayTrackNumber) {
    case (let x?, let y?) where x != y: return x < y
    case (.some, nil): return true
    case (nil, .some): return false
    default: return naturalLess(a.location.fileName, b.location.fileName)
    }
  }

  static func normalize(_ s: String) -> String {
    s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

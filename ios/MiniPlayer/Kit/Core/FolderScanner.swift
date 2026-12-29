// Scoped folder scanning: the sandbox `Documents` folder (Files app / iTunes
// File Sharing / LAN uploads) plus user-added folders persisted as
// security-scoped bookmarks (iCloud Drive, On My iPhone, USB/SD drives).
//
// Only explicitly added folders are scanned (no system-wide media query).

import AVFoundation
import CoreGraphics
import Foundation

public enum MediaFileTypes {
  public static let audioExtensions: Set<String> = [
    "mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "aifc", "caf", "flac", "alac",
  ]
  public static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "3gp"]

  public static func kind(forFileName name: String) -> MediaKind? {
    let ext = (name as NSString).pathExtension.lowercased()
    if audioExtensions.contains(ext) { return .audio }
    if videoExtensions.contains(ext) { return .video }
    return nil
  }

  public static func mimeType(forFileName name: String) -> String {
    switch (name as NSString).pathExtension.lowercased() {
    case "mp3": return "audio/mpeg"
    case "m4a", "m4b", "alac": return "audio/mp4"
    case "aac": return "audio/aac"
    case "wav": return "audio/wav"
    case "aif", "aiff", "aifc": return "audio/aiff"
    case "caf": return "audio/x-caf"
    case "flac": return "audio/flac"
    case "mp4", "m4v": return "video/mp4"
    case "mov": return "video/quicktime"
    case "3gp": return "video/3gpp"
    case "jpg", "jpeg": return "image/jpeg"
    case "png": return "image/png"
    default: return "application/octet-stream"
    }
  }
}

/// A media file found on disk (before metadata extraction).
public struct ScannedFile: Hashable, Sendable {
  public var rootID: String
  public var relativePath: String
  public var url: URL
  public var kind: MediaKind
  public var fileSize: Int64
  public var modifiedAt: Date
}

/// Embedded metadata extracted with AVFoundation.
public struct ExtractedMetadata: Sendable {
  public var title: String?
  public var artist: String?
  public var album: String?
  public var albumArtist: String?
  public var genre: String?
  public var year: Int?
  public var trackNumber: Int?
  public var discNumber: Int?
  public var bpm: Double?
  public var durationMs: Int64 = 0
  public var videoWidth: Int = 0
  public var videoHeight: Int = 0
  public var hasVideoTrack = false
  public var artwork: Data?

  public init() {}
}

public enum FolderScanner {
  /// Recursively enumerates media files under `root` (skipping hidden files and
  /// package contents). Deterministic natural order.
  public static func enumerate(root: URL, rootID: String, excludingSubpaths: Set<String> = [])
    -> [ScannedFile]
  {
    let fm = FileManager.default
    let keys: [URLResourceKey] = [
      .isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
    ]
    guard
      let enumerator = fm.enumerator(
        at: root, includingPropertiesForKeys: keys,
        options: [.skipsHiddenFiles, .skipsPackageDescendants])
    else { return [] }
    let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
    var out: [ScannedFile] = []
    for case let url as URL in enumerator {
      guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
      let rel = relativePath(of: url, rootPath: rootPath)
      if values.isDirectory == true {
        if excludingSubpaths.contains(rel) { enumerator.skipDescendants() }
        continue
      }
      guard values.isRegularFile == true,
        let kind = MediaFileTypes.kind(forFileName: url.lastPathComponent)
      else { continue }
      out.append(
        ScannedFile(
          rootID: rootID, relativePath: rel, url: url, kind: kind,
          fileSize: Int64(values.fileSize ?? 0),
          modifiedAt: values.contentModificationDate ?? Date(timeIntervalSince1970: 0)))
    }
    out.sort { LibraryIndex.naturalLess($0.relativePath, $1.relativePath) }
    return out
  }

  static func relativePath(of url: URL, rootPath: String) -> String {
    let path = url.standardizedFileURL.resolvingSymlinksInPath().path
    if path.hasPrefix(rootPath + "/") { return String(path.dropFirst(rootPath.count + 1)) }
    if path == rootPath { return "" }
    // Fallback (e.g. /private prefix differences): strip common prefix by components.
    let a = url.standardizedFileURL.pathComponents
    let b = URL(fileURLWithPath: rootPath).pathComponents
    var i = 0
    while i < min(a.count, b.count) && a[i] == b[i] { i += 1 }
    return a[i...].joined(separator: "/")
  }

  /// Builds a `Track` from a scanned file and its extracted metadata.
  public static func makeTrack(
    _ file: ScannedFile, metadata m: ExtractedMetadata, now: Date = Date()
  )
    -> Track
  {
    let kind: MediaKind = (file.kind == .video || m.hasVideoTrack) ? .video : .audio
    return Track(
      id: StableID.trackID(rootID: file.rootID, relativePath: file.relativePath),
      location: TrackLocation(rootID: file.rootID, relativePath: file.relativePath), kind: kind,
      title: m.title?.nonBlank, artist: m.artist?.nonBlank, album: m.album?.nonBlank,
      albumArtist: m.albumArtist?.nonBlank, genre: m.genre?.nonBlank, year: m.year,
      trackNumber: m.trackNumber, discNumber: m.discNumber, durationMs: m.durationMs,
      fileSize: file.fileSize, modifiedAt: file.modifiedAt, addedAt: now,
      videoWidth: m.videoWidth, videoHeight: m.videoHeight, bpm: m.bpm,
      bpmSource: m.bpm != nil ? .tag : nil)
  }
}

extension FolderScanner {
  /// Library entries for VP9 / AV1 MP4s scanned by builds without the MP4 probe have no duration or
  /// size; their (size, mtime) never changes, so incremental scans must repair them explicitly.
  public static func needsVideoMetadataRepair(_ t: Track) -> Bool {
    t.kind == .video && (t.durationMs <= 0 || t.videoWidth <= 0 || t.videoHeight <= 0)
  }

  /// Backfills duration / size only (user-edited tags, BPM and `addedAt` are untouched). Returns
  /// true when anything changed.
  @discardableResult
  public static func repairVideoMetadata(_ t: inout Track, with m: ExtractedMetadata) -> Bool {
    var changed = false
    if t.durationMs <= 0, m.durationMs > 0 {
      t.durationMs = m.durationMs
      changed = true
    }
    if t.videoWidth <= 0 || t.videoHeight <= 0, m.videoWidth > 0, m.videoHeight > 0 {
      t.videoWidth = m.videoWidth
      t.videoHeight = m.videoHeight
      changed = true
    }
    return changed
  }
}

/// AVFoundation ID3 / MP4 (iTunes) / QuickTime metadata + artwork extraction.
public enum MetadataExtractor {
  public static func extract(url: URL) async -> ExtractedMetadata {
    var out = ExtractedMetadata()
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
    if let duration = try? await asset.load(.duration), duration.isNumeric {
      out.durationMs = Int64((duration.seconds * 1000).rounded())
    }
    if let videoTracks = try? await asset.loadTracks(withMediaType: .video),
      let v = videoTracks.first
    {
      out.hasVideoTrack = true
      if let size = try? await v.load(.naturalSize),
        let transform = try? await v.load(.preferredTransform)
      {
        let r = CGRect(origin: .zero, size: size).applying(transform)
        out.videoWidth = Int(abs(r.width).rounded())
        out.videoHeight = Int(abs(r.height).rounded())
      }
    }
    applyMP4ProbeFallback(&out, url: url)

    var collected: [AVMetadataItem] = []
    if let common = try? await asset.load(.commonMetadata) { collected += common }
    if let all = try? await asset.load(.metadata) { collected += all }
    let items = collected

    func string(_ ids: [AVMetadataIdentifier]) async -> String? {
      for id in ids {
        for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id) {
          if let s = try? await item.load(.stringValue), let v = s.nonBlank { return v }
          if let n = try? await item.load(.numberValue) { return n.stringValue }
        }
      }
      return nil
    }

    func data(_ ids: [AVMetadataIdentifier]) async -> Data? {
      for id in ids {
        for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id) {
          if let d = try? await item.load(.dataValue), !d.isEmpty { return d }
        }
      }
      return nil
    }

    out.title = await string([
      .commonIdentifierTitle, .id3MetadataTitleDescription, .iTunesMetadataSongName,
      .quickTimeMetadataTitle,
    ])
    out.artist = await string([
      .commonIdentifierArtist, .id3MetadataLeadPerformer, .iTunesMetadataArtist,
      .quickTimeMetadataArtist,
    ])
    out.album = await string([
      .commonIdentifierAlbumName, .id3MetadataAlbumTitle, .iTunesMetadataAlbum,
      .quickTimeMetadataAlbum,
    ])
    out.albumArtist = await string([.iTunesMetadataAlbumArtist, .id3MetadataBand])
    out.genre = await string([
      .iTunesMetadataUserGenre, .id3MetadataContentType, .quickTimeMetadataGenre,
    ]).map(cleanID3Genre)
    if let y = await string([
      .id3MetadataYear, .id3MetadataRecordingTime, .iTunesMetadataReleaseDate,
      .commonIdentifierCreationDate, .quickTimeMetadataYear, .id3MetadataOriginalReleaseYear,
    ]) {
      out.year = OnlineMetadataClient.extractYear(y)
    }
    if let tn = await string([.id3MetadataTrackNumber]) {
      out.trackNumber = parseIndex(tn)
    } else if let d = await data([.iTunesMetadataTrackNumber]) {
      out.trackNumber = parseMP4Index(d)
    }
    if let dn = await string([.id3MetadataPartOfASet]) {
      out.discNumber = parseIndex(dn)
    } else if let d = await data([.iTunesMetadataDiscNumber]) {
      out.discNumber = parseMP4Index(d)
    }
    out.bpm = BPMDetector.parseTag(
      await string([.id3MetadataBeatsPerMinute, .iTunesMetadataBeatsPerMin]))
    out.artwork = await data([
      .commonIdentifierArtwork, .id3MetadataAttachedPicture, .iTunesMetadataCoverArt,
      .quickTimeMetadataArtwork,
    ])
    return out
  }

  /// `AVURLAsset` cannot read VP9 / AV1 MP4 video tracks on iOS (no duration, no video track or a
  /// zero size): fill the gaps from the pure-Swift ISOBMFF probe for `.mp4` / `.m4v` / `.mov` /
  /// `.3gp`.
  public static func applyMP4ProbeFallback(_ out: inout ExtractedMetadata, url: URL) {
    guard MediaFileTypes.videoExtensions.contains(url.pathExtension.lowercased()),
      out.durationMs <= 0 || !out.hasVideoTrack || out.videoWidth <= 0 || out.videoHeight <= 0,
      let probe = MP4VideoProbe.probe(url: url)
    else { return }
    if out.durationMs <= 0 { out.durationMs = probe.durationMs }
    if let v = probe.video {
      out.hasVideoTrack = true
      if out.videoWidth <= 0 || out.videoHeight <= 0 {
        out.videoWidth = v.displayWidth
        out.videoHeight = v.displayHeight
      }
    }
  }

  /// "3/12" → 3, "07" → 7.
  public static func parseIndex(_ raw: String) -> Int? {
    let head = raw.split(separator: "/").first.map(String.init) ?? raw
    guard let v = Int(head.trimmingCharacters(in: .whitespaces)), v > 0 else { return nil }
    return v
  }

  /// MP4 `trkn` / `disk` atoms: 2 reserved bytes then big-endian UInt16 index.
  public static func parseMP4Index(_ d: Data) -> Int? {
    let bytes = [UInt8](d)
    guard bytes.count >= 4 else { return nil }
    let v = Int(bytes[2]) << 8 | Int(bytes[3])
    return v > 0 ? v : nil
  }

  /// ID3v1-style "(17)" genre references → names for the common ones.
  public static func cleanID3Genre(_ raw: String) -> String {
    let id3Genres = [
      "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz",
      "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno",
      "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno",
      "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance", "Classical",
      "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise", "AlternRock",
      "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock",
      "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance",
      "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta", "Top 40", "Christian Rap",
      "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychadelic", "Rave",
      "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro",
      "Musical", "Rock & Roll", "Hard Rock",
    ]
    let t = raw.trimmingCharacters(in: .whitespaces)
    if t.hasPrefix("("), let close = t.firstIndex(of: ")"),
      let n = Int(t[t.index(after: t.startIndex)..<close]), n >= 0, n < id3Genres.count
    {
      let rest = t[t.index(after: close)...].trimmingCharacters(in: .whitespaces)
      return rest.isEmpty ? id3Genres[n] : rest
    }
    if let n = Int(t), n >= 0, n < id3Genres.count { return id3Genres[n] }
    return t
  }
}

/// Security-scoped bookmark helpers for user-picked folders.
public enum SecurityScopedFolders {
  /// Creates bookmark data for a URL returned by `fileImporter` (must be called
  /// while the resource is being accessed).
  public static func makeBookmark(for url: URL) throws -> Data {
    let started = url.startAccessingSecurityScopedResource()
    defer { if started { url.stopAccessingSecurityScopedResource() } }
    return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
  }

  /// Resolves bookmark data. Returns the URL plus refreshed data when stale.
  public static func resolve(_ data: Data) -> (url: URL, refreshed: Data?)? {
    var stale = false
    guard
      let url = try? URL(
        resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
    else { return nil }
    var refreshed: Data?
    if stale {
      let started = url.startAccessingSecurityScopedResource()
      refreshed = try? url.bookmarkData(
        options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
      if started { url.stopAccessingSecurityScopedResource() }
    }
    return (url, refreshed)
  }

  /// Runs `body` while the security scope of `url` is held.
  public static func withAccess<T>(_ url: URL, _ body: () throws -> T) rethrows -> T {
    let started = url.startAccessingSecurityScopedResource()
    defer { if started { url.stopAccessingSecurityScopedResource() } }
    return try body()
  }
}

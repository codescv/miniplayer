// Incremental library scanning across the Documents root and all
// security-scoped folder roots. Unchanged files (same size + mtime) reuse their
// existing `Track` without re-reading metadata.

import Foundation

public struct ScanSummary: Equatable, Sendable {
  public var scannedFiles = 0
  public var newOrChanged = 0
  public var removed = 0
  public var offlineRoots: [String] = []

  public init() {}
}

public final class LibraryScanService: @unchecked Sendable {
  public let store: LibraryStore
  public let documentsURL: URL
  public let artworkDirectory: URL
  private let lock = NSLock()
  private var scanning = false

  public init(store: LibraryStore, documentsURL: URL, artworkDirectory: URL) {
    self.store = store
    self.documentsURL = documentsURL
    self.artworkDirectory = artworkDirectory
    try? FileManager.default.createDirectory(
      at: artworkDirectory, withIntermediateDirectories: true)
  }

  /// Standard app directories.
  public static func defaultDocumentsURL() -> URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
  }

  public static func defaultArtworkDirectory() -> URL {
    let caches =
      FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    return caches.appendingPathComponent("Artwork", isDirectory: true)
  }

  // MARK: URL resolution

  /// Resolves a root to a file URL (nil when offline / unresolvable).
  public func rootURL(_ root: LibraryRoot) -> URL? {
    if root.id == LibraryRoot.documentsID { return documentsURL }
    guard let data = root.bookmarkData, let resolved = SecurityScopedFolders.resolve(data) else {
      return nil
    }
    if let refreshed = resolved.refreshed { store.updateRootBookmark(id: root.id, data: refreshed) }
    return resolved.url
  }

  /// Absolute file URL of a track. Callers reading files from bookmarked roots
  /// must hold the root's security scope (see `withFileAccess`).
  public func fileURL(for track: Track) -> URL? {
    if track.location.rootID == LibraryRoot.documentsID {
      return documentsURL.appendingPathComponent(track.location.relativePath)
    }
    guard let root = store.roots.first(where: { $0.id == track.location.rootID }),
      let base = rootURL(root)
    else { return nil }
    return base.appendingPathComponent(track.location.relativePath)
  }

  /// Runs `body` with the track's file URL while its security scope is held.
  public func withFileAccess<T>(_ track: Track, _ body: (URL) throws -> T) rethrows -> T? {
    guard let url = fileURL(for: track) else { return nil }
    if track.location.rootID == LibraryRoot.documentsID { return try body(url) }
    guard let root = store.roots.first(where: { $0.id == track.location.rootID }),
      let base = rootURL(root)
    else { return nil }
    return try SecurityScopedFolders.withAccess(base) { try body(url) }
  }

  /// Async variant of `withFileAccess`: the root's security scope stays open across every `await`
  /// inside `body`. Returns nil when the track's root is offline.
  public func withAsyncFileAccess<T>(_ track: Track, _ body: (URL) async throws -> T)
    async rethrows -> T?
  {
    guard let url = fileURL(for: track) else { return nil }
    let scoped = startAccess(for: track)
    defer { scoped?.stopAccessingSecurityScopedResource() }
    return try await body(url)
  }

  /// Starts (and returns) the security scope for a track's root so streaming
  /// playback can keep reading; call `stopAccess` when done.
  public func startAccess(for track: Track) -> URL? {
    guard track.location.rootID != LibraryRoot.documentsID,
      let root = store.roots.first(where: { $0.id == track.location.rootID }),
      let base = rootURL(root)
    else { return nil }
    return base.startAccessingSecurityScopedResource() ? base : nil
  }

  public func artworkURL(for track: Track) -> URL? {
    guard let f = track.artworkFile else { return nil }
    let url = artworkDirectory.appendingPathComponent(f)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  // MARK: Roots

  /// Adds a user-picked folder (from `fileImporter`). Returns the new root.
  @discardableResult
  public func addFolder(_ url: URL) throws -> LibraryRoot {
    let data = try SecurityScopedFolders.makeBookmark(for: url)
    let id = "bm-" + StableID.fnv1a64(url.standardizedFileURL.path)
    let root = LibraryRoot(id: id, displayName: url.lastPathComponent, bookmarkData: data)
    store.addRoot(root)
    return root
  }

  /// Ensures the Documents root exists in the store.
  public func ensureDocumentsRoot() {
    if !store.roots.contains(where: { $0.id == LibraryRoot.documentsID }) {
      store.addRoot(
        LibraryRoot(
          id: LibraryRoot.documentsID, displayName: "On My iPhone · Play", bookmarkData: nil))
    }
  }

  // MARK: Scanning

  /// Scans every root. Returns nil when a scan is already running.
  public func scanAll() async -> ScanSummary? {
    guard beginScan() else { return nil }
    defer { endScan() }
    ensureDocumentsRoot()
    var summary = ScanSummary()
    for root in store.roots {
      await scan(root: root, into: &summary)
    }
    return summary
  }

  /// Scans a single root.
  public func scan(rootID: String) async -> ScanSummary {
    var summary = ScanSummary()
    if let root = store.roots.first(where: { $0.id == rootID }) {
      await scan(root: root, into: &summary)
    }
    return summary
  }

  private func scan(root: LibraryRoot, into summary: inout ScanSummary) async {
    guard let base = rootURL(root) else {
      // Offline Volume Guard: keep tracks/playlists/bookmarks, mark offline.
      store.setRootOffline(id: root.id, offline: true)
      summary.offlineRoots.append(root.displayName)
      return
    }
    let isScoped = root.id != LibraryRoot.documentsID
    let started = isScoped ? base.startAccessingSecurityScopedResource() : false
    defer { if started { base.stopAccessingSecurityScopedResource() } }
    if isScoped && !FileManager.default.fileExists(atPath: base.path) {
      store.setRootOffline(id: root.id, offline: true)
      summary.offlineRoots.append(root.displayName)
      return
    }
    if root.isOffline { store.setRootOffline(id: root.id, offline: false) }

    let files = FolderScanner.enumerate(root: base, rootID: root.id, excludingSubpaths: [".Trash"])
    summary.scannedFiles += files.count
    var existing: [String: Track] = [:]
    for t in store.tracks where t.location.rootID == root.id { existing[t.id] = t }
    var result: [Track] = []
    result.reserveCapacity(files.count)
    let now = Date()
    for file in files {
      let id = StableID.trackID(rootID: file.rootID, relativePath: file.relativePath)
      if var old = existing[id], old.fileSize == file.fileSize,
        abs(old.modifiedAt.timeIntervalSince(file.modifiedAt)) < 1
      {
        // Artwork cache was cleared: re-extract the embedded cover.
        if let art = old.artworkFile,
          !FileManager.default.fileExists(atPath: artworkDirectory.appendingPathComponent(art).path)
        {
          let meta = await MetadataExtractor.extract(url: file.url)
          old.artworkFile = meta.artwork.flatMap { saveArtwork($0, trackID: id) }
        }
        // Heal videos scanned before VP9 / AV1 support (no duration / size).
        if FolderScanner.needsVideoMetadataRepair(old) {
          let meta = await MetadataExtractor.extract(url: file.url)
          if FolderScanner.repairVideoMetadata(&old, with: meta) { summary.newOrChanged += 1 }
          if old.artworkFile == nil, let art = meta.artwork {
            old.artworkFile = saveArtwork(art, trackID: id)
          }
        }
        result.append(old)
        continue
      }
      let meta = await MetadataExtractor.extract(url: file.url)
      var track = FolderScanner.makeTrack(file, metadata: meta, now: now)
      if let art = meta.artwork { track.artworkFile = saveArtwork(art, trackID: id) }
      result.append(track)
      summary.newOrChanged += 1
    }
    let keptIDs = Set(result.map(\.id))
    summary.removed += existing.keys.filter { !keptIDs.contains($0) }.count
    store.replaceTracks(forRoot: root.id, with: result)
  }

  /// Imports a single file (e.g. a LAN upload into Documents) without a full scan.
  public func importDocumentsFile(_ url: URL) async -> Track? {
    let rootPath = documentsURL.standardizedFileURL.resolvingSymlinksInPath().path
    let rel = FolderScanner.relativePath(of: url, rootPath: rootPath)
    guard let kind = MediaFileTypes.kind(forFileName: url.lastPathComponent),
      let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
    else { return nil }
    ensureDocumentsRoot()
    let file = ScannedFile(
      rootID: LibraryRoot.documentsID, relativePath: rel, url: url, kind: kind,
      fileSize: Int64(values.fileSize ?? 0),
      modifiedAt: values.contentModificationDate ?? Date())
    let meta = await MetadataExtractor.extract(url: url)
    var track = FolderScanner.makeTrack(file, metadata: meta)
    if let art = meta.artwork { track.artworkFile = saveArtwork(art, trackID: track.id) }
    store.upsertTracks([track])
    return track
  }

  /// Suffix of user-chosen covers (PhotosPicker / online pick); these survive
  /// 清理缓存 and rescans.
  public static let customArtworkSuffix = ".custom.img"

  /// Stores a user-chosen cover; returns the file name.
  @discardableResult
  public func saveCustomArtwork(_ data: Data, trackID: String) -> String? {
    let name = trackID + Self.customArtworkSuffix
    do {
      try data.write(to: artworkDirectory.appendingPathComponent(name), options: [.atomic])
      return name
    } catch {
      return nil
    }
  }

  /// Stores artwork bytes in the cache; returns the file name.
  @discardableResult
  public func saveArtwork(_ data: Data, trackID: String) -> String? {
    let name = trackID + ".img"
    do {
      try data.write(to: artworkDirectory.appendingPathComponent(name), options: [.atomic])
      return name
    } catch {
      return nil
    }
  }

  private func beginScan() -> Bool {
    lock.withLock {
      if scanning { return false }
      scanning = true
      return true
    }
  }

  private func endScan() {
    lock.withLock { scanning = false }
  }
}

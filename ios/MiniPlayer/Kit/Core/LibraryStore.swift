// Thread-safe JSON-backed library store: tracks, folder roots, playlists,
// practice presets, practice cue bookmarks, tag overrides and settings.
//
// Shared by the SwiftUI app (main actor) and the LAN Web Studio server (its own
// queue), so every access goes through an `NSLock`. Persistence is coalesced
// onto a background queue and written atomically.

import Foundation

/// Serializable library state.
public struct LibrarySnapshot: Codable, Sendable {
  public var version: Int
  public var roots: [LibraryRoot]
  public var tracks: [String: Track]
  public var playlists: [Playlist]
  public var presets: [String: PracticePreset]
  public var bookmarks: [PracticeBookmark]
  public var settings: AppSettings
  /// Folder rules keyed by `FolderRule.key(rootID:relativeFolderPath:)`.
  public var folderRules: [String: FolderRule]

  public init(
    version: Int = 1, roots: [LibraryRoot] = [], tracks: [String: Track] = [:],
    playlists: [Playlist] = [], presets: [String: PracticePreset] = [:],
    bookmarks: [PracticeBookmark] = [], settings: AppSettings = AppSettings(),
    folderRules: [String: FolderRule] = [:]
  ) {
    self.version = version
    self.roots = roots
    self.tracks = tracks
    self.playlists = playlists
    self.presets = presets
    self.bookmarks = bookmarks
    self.settings = settings
    self.folderRules = folderRules
  }

  private enum CodingKeys: String, CodingKey {
    case version, roots, tracks, playlists, presets, bookmarks, settings, folderRules
  }

  /// Backward compatible with 1.0.17 snapshots (no `folderRules`).
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
    roots = try c.decodeIfPresent([LibraryRoot].self, forKey: .roots) ?? []
    tracks = try c.decodeIfPresent([String: Track].self, forKey: .tracks) ?? [:]
    playlists = try c.decodeIfPresent([Playlist].self, forKey: .playlists) ?? []
    presets = try c.decodeIfPresent([String: PracticePreset].self, forKey: .presets) ?? [:]
    bookmarks = try c.decodeIfPresent([PracticeBookmark].self, forKey: .bookmarks) ?? []
    settings = (try? c.decodeIfPresent(AppSettings.self, forKey: .settings)) ?? AppSettings()
    folderRules =
      (try? c.decodeIfPresent([String: FolderRule].self, forKey: .folderRules)) ?? [:]
  }
}

public final class LibraryStore: @unchecked Sendable {
  private let lock = NSLock()
  private var state: LibrarySnapshot
  private let fileURL: URL?
  private let saveQueue = DispatchQueue(label: "miniplayer.library.save", qos: .utility)
  private var saveScheduled = false
  private var changeHandlers: [UUID: @Sendable () -> Void] = [:]

  /// - Parameter fileURL: JSON file to load/persist; nil keeps everything in
  ///   memory (unit tests).
  public init(fileURL: URL?) {
    self.fileURL = fileURL
    if let fileURL, let data = try? Data(contentsOf: fileURL) {
      if let decoded = try? Self.decoder.decode(LibrarySnapshot.self, from: data) {
        state = decoded
      } else {
        // Never silently overwrite an unreadable library: keep a backup.
        let backup = fileURL.deletingLastPathComponent().appendingPathComponent(
          "library.corrupt-\(Int(Date().timeIntervalSince1970)).json")
        try? data.write(to: backup, options: [.atomic])
        state = LibrarySnapshot()
      }
    } else {
      state = LibrarySnapshot()
    }
  }

  /// Default on-disk location: `Application Support/MiniPlayer/library.json`.
  public static func defaultFileURL() -> URL {
    let base =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    let dir = base.appendingPathComponent("MiniPlayer", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("library.json")
  }

  // MARK: Change observation

  /// Registers a change handler (invoked synchronously on the mutating thread).
  @discardableResult
  public func addChangeHandler(_ handler: @escaping @Sendable () -> Void) -> UUID {
    let id = UUID()
    withLock { changeHandlers[id] = handler }
    return id
  }

  public func removeChangeHandler(_ id: UUID) {
    withLock { _ = changeHandlers.removeValue(forKey: id) }
  }

  // MARK: Snapshot

  public func snapshot() -> LibrarySnapshot { withLock { state } }

  // MARK: Tracks

  /// All tracks sorted by natural title order.
  public var tracks: [Track] {
    LibraryIndex.sorted(withLock { Array(state.tracks.values) }, by: .title)
  }

  public func track(id: String) -> Track? { withLock { state.tracks[id] } }

  public func tracks(ids: [String]) -> [Track] {
    withLock { ids.compactMap { state.tracks[$0] } }
  }

  public func upsertTracks(_ tracks: [Track]) {
    guard !tracks.isEmpty else { return }
    mutate { s in
      for t in tracks { s.tracks[t.id] = t }
    }
  }

  /// Replaces all tracks of `rootID` with the freshly scanned set, preserving
  /// user data (overrides, BPM, addedAt, artwork) for files that still exist.
  public func replaceTracks(forRoot rootID: String, with scanned: [Track]) {
    mutate { s in
      var preserved: [String: Track] = [:]
      for (id, t) in s.tracks where t.location.rootID == rootID { preserved[id] = t }
      for id in preserved.keys { s.tracks.removeValue(forKey: id) }
      for var t in scanned {
        if let old = preserved[t.id] {
          t.override = t.override ?? old.override
          t.addedAt = old.addedAt
          if t.bpm == nil || (old.bpmSource != nil && old.bpmSource != .tag) {
            if old.bpm != nil {
              t.bpm = old.bpm
              t.bpmSource = old.bpmSource
            }
          }
          if t.artworkFile == nil
            || old.artworkFile?.hasSuffix(LibraryScanService.customArtworkSuffix) == true
          {
            t.artworkFile = old.artworkFile
          }
        }
        s.tracks[t.id] = t
      }
    }
  }

  public func removeTracks(ids: [String]) {
    mutate { s in
      for id in ids { s.tracks.removeValue(forKey: id) }
    }
  }

  /// Replaces the tag override (nil clears it). Returns the updated track.
  @discardableResult
  public func setOverride(trackID: String, _ override: TagOverride?) -> Track? {
    var result: Track?
    mutate { s in
      guard var t = s.tracks[trackID] else { return }
      t.override = (override?.isEmpty ?? true) ? nil : override
      s.tracks[trackID] = t
      result = t
    }
    return result
  }

  /// Merges non-nil fields of `patch` into the existing override.
  @discardableResult
  public func mergeOverride(trackID: String, patch: TagOverride) -> Track? {
    var result: Track?
    mutate { s in
      guard var t = s.tracks[trackID] else { return }
      var o = t.override ?? TagOverride()
      if let v = patch.title { o.title = v.nonBlank }
      if let v = patch.artist { o.artist = v.nonBlank }
      if let v = patch.album { o.album = v.nonBlank }
      if let v = patch.albumArtist { o.albumArtist = v.nonBlank }
      if let v = patch.year { o.year = v > 0 ? v : nil }
      if let v = patch.genre { o.genre = v.nonBlank }
      if let v = patch.trackNumber { o.trackNumber = v > 0 ? v : nil }
      if let v = patch.coverURL { o.coverURL = v.nonBlank }
      t.override = o.isEmpty ? nil : o
      s.tracks[trackID] = t
      result = t
    }
    return result
  }

  @discardableResult
  public func setBPM(trackID: String, bpm: Double?, source: BPMSource?) -> Track? {
    var result: Track?
    mutate { s in
      guard var t = s.tracks[trackID] else { return }
      if let bpm, bpm >= 20, bpm <= 400 {
        t.bpm = (bpm * 10).rounded() / 10
        t.bpmSource = source
      } else {
        t.bpm = nil
        t.bpmSource = nil
      }
      s.tracks[trackID] = t
      result = t
    }
    return result
  }

  public func setArtworkFile(trackID: String, file: String?) {
    mutate { s in s.tracks[trackID]?.artworkFile = file }
  }

  // MARK: Roots

  public var roots: [LibraryRoot] { withLock { state.roots } }

  public func addRoot(_ root: LibraryRoot) {
    mutate { s in
      if let i = s.roots.firstIndex(where: { $0.id == root.id }) {
        s.roots[i] = root
      } else {
        s.roots.append(root)
      }
    }
  }

  /// Removes a root and its tracks (playlists keep their item references).
  public func removeRoot(id: String) {
    mutate { s in
      s.roots.removeAll { $0.id == id }
      s.tracks = s.tracks.filter { $0.value.location.rootID != id }
      s.folderRules = s.folderRules.filter { !$0.key.hasPrefix(id + "|") }
    }
  }

  public func setRootOffline(id: String, offline: Bool) {
    mutate { s in
      if let i = s.roots.firstIndex(where: { $0.id == id }) { s.roots[i].isOffline = offline }
    }
  }

  public func updateRootBookmark(id: String, data: Data) {
    mutate { s in
      if let i = s.roots.firstIndex(where: { $0.id == id }) { s.roots[i].bookmarkData = data }
    }
  }

  // MARK: Playlists

  public var playlists: [Playlist] { withLock { state.playlists } }

  public func playlist(id: UUID) -> Playlist? {
    withLock { state.playlists.first { $0.id == id } }
  }

  @discardableResult
  public func createPlaylist(name: String, isPractice: Bool) -> Playlist {
    let lang = withLock { state.settings.language.resolved() }
    let p = Playlist(
      name: name.nonBlank ?? L10n.t(.untitledPlaylist, language: lang), isPractice: isPractice)
    mutate { $0.playlists.append(p) }
    return p
  }

  @discardableResult
  public func renamePlaylist(id: UUID, name: String) -> Bool {
    guard let n = name.nonBlank else { return false }
    return updatePlaylist(id: id) { $0.name = n }
  }

  @discardableResult
  public func setPracticeMode(playlistID: UUID, isPractice: Bool) -> Bool {
    updatePlaylist(id: playlistID) { $0.isPractice = isPractice }
  }

  @discardableResult
  public func deletePlaylist(id: UUID) -> Bool {
    var removed = false
    mutate { s in
      let before = s.playlists.count
      s.playlists.removeAll { $0.id == id }
      removed = s.playlists.count != before
    }
    return removed
  }

  @discardableResult
  public func addItem(playlistID: UUID, trackID: String, preset: PracticePreset? = nil)
    -> PlaylistItem?
  {
    guard track(id: trackID) != nil else { return nil }
    let item = PlaylistItem(trackID: trackID, preset: preset)
    return updatePlaylist(id: playlistID, { $0.items.append(item) }) ? item : nil
  }

  @discardableResult
  public func removeItem(playlistID: UUID, itemID: UUID) -> Bool {
    var found = false
    _ = updatePlaylist(id: playlistID) { p in
      let before = p.items.count
      p.items.removeAll { $0.id == itemID }
      found = p.items.count != before
    }
    return found
  }

  /// Reorders items to match `itemIDs`; unknown IDs are ignored and missing
  /// items keep their relative order at the end.
  @discardableResult
  public func reorderItems(playlistID: UUID, itemIDs: [UUID]) -> Bool {
    updatePlaylist(id: playlistID) { p in
      var byID: [UUID: PlaylistItem] = [:]
      for item in p.items { byID[item.id] = item }
      var ordered: [PlaylistItem] = []
      for id in itemIDs { if let it = byID.removeValue(forKey: id) { ordered.append(it) } }
      ordered += p.items.filter { byID[$0.id] != nil }
      p.items = ordered
    }
  }

  @discardableResult
  public func moveItems(playlistID: UUID, from source: IndexSet, to destination: Int) -> Bool {
    updatePlaylist(id: playlistID) { p in
      let moving = source.sorted().filter { $0 < p.items.count }.map { p.items[$0] }
      let before = source.filter { $0 < destination }.count
      for i in source.sorted(by: >) where i < p.items.count { p.items.remove(at: i) }
      let insertAt = min(max(0, destination - before), p.items.count)
      p.items.insert(contentsOf: moving, at: insertAt)
    }
  }

  @discardableResult
  public func setItemPreset(playlistID: UUID, itemID: UUID, preset: PracticePreset?) -> Bool {
    var found = false
    _ = updatePlaylist(id: playlistID) { p in
      if let i = p.items.firstIndex(where: { $0.id == itemID }) {
        p.items[i].preset = preset
        found = true
      }
    }
    return found
  }

  // MARK: Practice presets & bookmarks

  public func preset(trackID: String) -> PracticePreset? { withLock { state.presets[trackID] } }

  public func setPreset(trackID: String, _ preset: PracticePreset?) {
    mutate { s in
      if let preset, !preset.isNeutral || preset.targetRepeats > 0 || preset.downbeatOffsetMs != nil
      {
        s.presets[trackID] = preset
      } else {
        s.presets.removeValue(forKey: trackID)
      }
    }
  }

  public var allPresets: [String: PracticePreset] { withLock { state.presets } }

  public func bookmarks(trackID: String) -> [PracticeBookmark] {
    withLock { state.bookmarks.filter { $0.trackID == trackID }.sorted { $0.aMs < $1.aMs } }
  }

  public var allBookmarks: [PracticeBookmark] { withLock { state.bookmarks } }

  public func addBookmark(_ bookmark: PracticeBookmark) {
    mutate { s in
      s.bookmarks.removeAll { $0.id == bookmark.id }
      s.bookmarks.append(bookmark)
    }
  }

  @discardableResult
  public func deleteBookmark(id: UUID) -> Bool {
    var removed = false
    mutate { s in
      let before = s.bookmarks.count
      s.bookmarks.removeAll { $0.id == id }
      removed = before != s.bookmarks.count
    }
    return removed
  }

  /// Track IDs that have at least one bookmark (the "With Cues" filter).
  public var bookmarkedTrackIDs: Set<String> { withLock { Set(state.bookmarks.map(\.trackID)) } }

  // MARK: Folder rules

  public var folderRules: [String: FolderRule] { withLock { state.folderRules } }

  /// The rule stored on exactly this folder (not inherited).
  public func folderRule(rootID: String, relativeFolderPath: String) -> FolderRule {
    withLock {
      state.folderRules[FolderRule.key(rootID: rootID, relativeFolderPath: relativeFolderPath)]
        ?? .none
    }
  }

  /// Rule after inheritance from all ancestor folders up to the root.
  public func effectiveFolderRule(rootID: String, relativeFolderPath: String) -> FolderRule {
    let rules = folderRules
    return FolderRule.effective(
      rootID: rootID, relativeFolderPath: relativeFolderPath, rules: rules)
  }

  public func effectiveFolderRule(for track: Track) -> FolderRule {
    effectiveFolderRule(
      rootID: track.location.rootID, relativeFolderPath: track.location.folderPath)
  }

  public func setFolderPracticeFlag(rootID: String, relativeFolderPath: String, enabled: Bool) {
    updateFolderRule(rootID: rootID, relativeFolderPath: relativeFolderPath) {
      $0.isPracticeFolder = enabled
    }
  }

  public func setFolderExcludeFromGroupingFlag(
    rootID: String, relativeFolderPath: String, enabled: Bool
  ) {
    updateFolderRule(rootID: rootID, relativeFolderPath: relativeFolderPath) {
      $0.isExcludedFromAutoGrouping = enabled
    }
  }

  private func updateFolderRule(
    rootID: String, relativeFolderPath: String, _ body: (inout FolderRule) -> Void
  ) {
    let key = FolderRule.key(rootID: rootID, relativeFolderPath: relativeFolderPath)
    mutate { s in
      var rule = s.folderRules[key] ?? FolderRule()
      body(&rule)
      if rule.isEmpty {
        s.folderRules.removeValue(forKey: key)
      } else {
        s.folderRules[key] = rule
      }
    }
  }

  // MARK: Settings

  public var settings: AppSettings { withLock { state.settings } }

  public func updateSettings(_ body: (inout AppSettings) -> Void) {
    mutate { body(&$0.settings) }
  }

  // MARK: Persistence

  /// Writes pending changes synchronously (call on background / termination).
  /// Serialized on `saveQueue` so a delayed autosave can never overwrite a
  /// newer snapshot written by an explicit flush.
  public func flush() {
    guard fileURL != nil else { return }
    saveQueue.sync { writeNow() }
  }

  /// Must run on `saveQueue`.
  private func writeNow() {
    guard let fileURL else { return }
    let data: Data? = withLock {
      saveScheduled = false
      return try? Self.encoder.encode(state)
    }
    if let data { try? data.write(to: fileURL, options: [.atomic]) }
  }

  // MARK: Private

  private static let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .secondsSince1970
    return e
  }()

  private static let decoder: JSONDecoder = {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .secondsSince1970
    return d
  }()

  private func withLock<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }

  @discardableResult
  private func updatePlaylist(id: UUID, _ body: (inout Playlist) -> Void) -> Bool {
    var found = false
    mutate { s in
      guard let i = s.playlists.firstIndex(where: { $0.id == id }) else { return }
      body(&s.playlists[i])
      s.playlists[i].updatedAt = Date()
      found = true
    }
    return found
  }

  private func mutate(_ body: (inout LibrarySnapshot) -> Void) {
    let handlers: [@Sendable () -> Void] = withLock {
      body(&state)
      if fileURL != nil && !saveScheduled {
        saveScheduled = true
        saveQueue.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.writeNow() }
      }
      return Array(changeHandlers.values)
    }
    for h in handlers { h() }
  }
}

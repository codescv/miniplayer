// App-wide state: library store, scanning, playback, BPM detection, online
// metadata completion and the LAN Web Studio.

import Combine
import Foundation
import SwiftUI
import UIKit

@MainActor
final class AppModel: ObservableObject {
  @Published private(set) var tracks: [Track] = []
  @Published private(set) var playlists: [Playlist] = []
  @Published private(set) var roots: [LibraryRoot] = []
  @Published private(set) var bookmarkedTrackIDs: Set<String> = []
  @Published private(set) var settings: AppSettings
  @Published private(set) var isScanning = false
  @Published private(set) var lastScan: ScanSummary?
  @Published private(set) var bpmInProgress: Set<String> = []
  @Published private(set) var folderRules: [String: FolderRule] = [:]
  /// Progress of a batch operation (批量自动补全标签与封面): (done, total).
  @Published private(set) var batchProgress: (done: Int, total: Int)?
  @Published var banner: String?
  /// Presents the Settings sheet (gear icon in 媒体库).
  @Published var showSettings = false
  /// Incremented when Practice Mode asks to dismiss Now Playing and jump to the Tone Studio tab.
  @Published var openToneTabRequest = 0

  let store: LibraryStore
  let scanner: LibraryScanService
  let playback: PlaybackController
  let guitar: GuitarRigController
  let metadataClient = OnlineMetadataClient()
  let studio: StudioController
  private var reloadPending = false
  private var isDetectingMissingBPM = false
  /// Tracks already analysed without a steady beat (not retried this session).
  private var bpmAttempted: Set<String> = []
  private var lastOfflineRoots: [String] = []
  private var playbackForward: AnyCancellable?
  private var guitarForward: AnyCancellable?
  private var guitarNoticeForward: AnyCancellable?

  init(store: LibraryStore? = nil) {
    let s = store ?? LibraryStore(fileURL: LibraryStore.defaultFileURL())
    self.store = s
    scanner = LibraryScanService(
      store: s, documentsURL: LibraryScanService.defaultDocumentsURL(),
      artworkDirectory: LibraryScanService.defaultArtworkDirectory())
    playback = PlaybackController(store: s, scanner: scanner)
    guitar = GuitarRigController(playback: playback)
    settings = s.settings
    L10n.setLanguage(s.settings.language)
    let guitarRef = guitar
    studio = StudioController(
      store: s, scanner: scanner, metadataClient: metadataClient,
      toneStore: guitar.store,
      onTonePresetsImported: { selectID in
        await MainActor.run {
          guitarRef.reloadFromStore(selectPresetID: selectID)
        }
      },
      onToneArrangementsImported: { _ in
        await MainActor.run {
          guitarRef.reloadArrangementsFromStore()
        }
      })
    scanner.ensureDocumentsRoot()
    reload()
    s.addChangeHandler { [weak self] in
      Task { @MainActor in self?.scheduleReload() }
    }
    // Re-publish only coarse playback changes (current item, mode, errors,
    // expand requests) so library views refresh — never the 10 Hz position.
    let p = playback
    let index = p.$index.removeDuplicates().map { _ in () }
    let queue = p.$queue.map { $0.map(\.track.id) }.removeDuplicates().map { _ in () }
    let mode = p.$practiceModeActive.removeDuplicates().map { _ in () }
    let error = p.$errorMessage.removeDuplicates().map { _ in () }
    let expand = p.$expandRequest.removeDuplicates().map { _ in () }
    playbackForward = index.merge(with: queue, mode, error, expand)
      .sink { [weak self] _ in self?.objectWillChange.send() }

    // Re-publish coarse live monitor state so the root tab dock LED dot updates cleanly.
    guitarForward = guitar.$liveMonitorEnabled.removeDuplicates()
      .sink { [weak self] _ in self?.objectWillChange.send() }

    // Surface guitar errors / permission notices reliably via the global LuminousToast banner.
    guitarNoticeForward = guitar.$statusNotice
      .compactMap { $0 }
      .sink { [weak self] notice in
        guard let self else { return }
        self.banner = notice
        self.guitar.statusNotice = nil
      }
  }

  // MARK: Lifecycle

  func onLaunch() async {
    if settings.rescanOnLaunch || tracks.isEmpty { await rescan() }
  }

  func flush() {
    store.flush()
    guitar.store.flush()
  }

  private func scheduleReload() {
    guard !reloadPending else { return }
    reloadPending = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
      MainActor.assumeIsolated {
        self?.reloadPending = false
        self?.reload()
      }
    }
  }

  var resolvedLanguage: ResolvedLanguage { settings.language.resolved() }

  func setLanguage(_ language: AppLanguage) {
    L10n.setLanguage(language)
    store.updateSettings { $0.language = language }
    settings = store.settings
    playback.objectWillChange.send()
    guitar.objectWillChange.send()
    studio.objectWillChange.send()
    VibeDiagnosticLog.shared.log(
      "APP", "language changed setting=\(language.rawValue) resolved=\(resolvedLanguage.rawValue)")
  }

  private func reload() {
    tracks = store.tracks
    playlists = store.playlists
    roots = store.roots
    bookmarkedTrackIDs = store.bookmarkedTrackIDs
    settings = store.settings
    L10n.setLanguage(settings.language)
    folderRules = store.folderRules
    if let current = playback.currentTrack, let fresh = store.track(id: current.id),
      fresh != current
    {
      playback.refreshTrack(fresh)
    }
  }

  func track(id: String) -> Track? { store.track(id: id) }

  // MARK: Folders & scanning

  func rescan() async {
    guard !isScanning else { return }
    isScanning = true
    VibeDiagnosticLog.shared.log("SCAN", "rescan start roots=\(roots.count)")
    let summary = await scanner.scanAll()
    isScanning = false
    if let summary {
      lastScan = summary
      VibeDiagnosticLog.shared.log(
        "SCAN",
        "rescan done changed=\(summary.newOrChanged) offline=\(summary.offlineRoots.count)"
      )
      if !summary.offlineRoots.isEmpty, summary.offlineRoots != lastOfflineRoots {
        banner = L10n.f(
          .bannerOfflineRoots, language: resolvedLanguage,
          summary.offlineRoots.joined(separator: ", "))
      }
      lastOfflineRoots = summary.offlineRoots
    }
    reload()
    if settings.autoDetectBPM { await detectMissingBPM() }
  }

  func addFolder(_ url: URL) async {
    do {
      let root = try scanner.addFolder(url)
      isScanning = true
      let summary = await scanner.scan(rootID: root.id)
      isScanning = false
      reload()
      VibeDiagnosticLog.shared.log(
        "SCAN", "addFolder ok root=\(root.id) changed=\(summary.newOrChanged)")
      banner = L10n.f(.bannerAddedFolder, language: resolvedLanguage, displayName(for: root))
      if settings.autoDetectBPM { await detectMissingBPM() }
    } catch {
      VibeDiagnosticLog.shared.log("SCAN", "addFolder error=\(error.localizedDescription)")
      banner = L10n.f(
        .bannerAddFolderFailed, language: resolvedLanguage, error.localizedDescription)
    }
  }

  func removeRoot(_ root: LibraryRoot) {
    guard root.id != LibraryRoot.documentsID else { return }
    store.removeRoot(id: root.id)
  }

  /// 增量重新扫描 for one root folder.
  func rescanRoot(_ root: LibraryRoot) async {
    guard !isScanning else { return }
    isScanning = true
    let summary = await scanner.scan(rootID: root.id)
    isScanning = false
    lastScan = summary
    reload()
    banner = L10n.f(
      .bannerRescannedRoot, language: resolvedLanguage, displayName(for: root),
      summary.newOrChanged)
    if settings.autoDetectBPM { await detectMissingBPM() }
  }

  func displayName(for root: LibraryRoot) -> String {
    if root.id == LibraryRoot.documentsID {
      return L10n.t(.libraryDocumentsRootName, language: resolvedLanguage)
    }
    return root.displayName
  }

  func rootName(_ rootID: String) -> String {
    if rootID == LibraryRoot.documentsID {
      return L10n.t(.libraryDocumentsRootName, language: resolvedLanguage)
    }
    return roots.first { $0.id == rootID }?.displayName ?? rootID
  }

  // MARK: Folder rules (练习文件夹 / 不自动归类)

  /// Rule stored on exactly this folder.
  func folderRule(rootID: String, path: String) -> FolderRule {
    folderRules[FolderRule.key(rootID: rootID, relativeFolderPath: path)] ?? .none
  }

  /// Rule inherited from the folder and all of its ancestors.
  func effectiveFolderRule(rootID: String, path: String) -> FolderRule {
    FolderRule.effective(rootID: rootID, relativeFolderPath: path, rules: folderRules)
  }

  func effectiveFolderRule(for track: Track) -> FolderRule {
    effectiveFolderRule(rootID: track.location.rootID, path: track.location.folderPath)
  }

  func setFolderPractice(rootID: String, path: String, enabled: Bool) {
    store.setFolderPracticeFlag(rootID: rootID, relativeFolderPath: path, enabled: enabled)
    folderRules = store.folderRules
    banner = L10n.t(
      enabled ? .bannerFolderPracticeOn : .bannerFolderPracticeOff, language: resolvedLanguage)
  }

  func setFolderExclude(rootID: String, path: String, enabled: Bool) {
    store.setFolderExcludeFromGroupingFlag(
      rootID: rootID, relativeFolderPath: path, enabled: enabled)
    folderRules = store.folderRules
    banner = L10n.t(
      enabled ? .bannerFolderExcludeOn : .bannerFolderExcludeOff, language: resolvedLanguage)
  }

  /// Tracks shown in 专辑 / 歌手 / 视频 (folder rules applied).
  var autoGroupedTracks: [Track] {
    LibraryIndex.filterAutoGrouped(tracks, folderRules: folderRules)
  }

  func updateSettings(_ body: (inout AppSettings) -> Void) {
    store.updateSettings(body)
    settings = store.settings
  }

  // MARK: BPM

  /// Detects BPM for one track (audio or video: its audio track) off the main thread and persists
  /// it.
  func detectBPM(_ track: Track) async {
    guard PracticeAudioSupport.canAnalyzeAudio(of: track), !bpmInProgress.contains(track.id) else {
      return
    }
    bpmInProgress.insert(track.id)
    defer { bpmInProgress.remove(track.id) }
    let scanner = self.scanner
    let estimate: BPMEstimate? = await Task.detached(priority: .utility) {
      scanner.withFileAccess(track) { url in
        try? BPMDetector.detect(fileURL: url, startSeconds: 0, maxSeconds: 90)
      } ?? nil
    }.value
    if let estimate {
      setBPM(track, bpm: estimate.bpm, source: .detected)
    } else {
      banner = L10n.f(.bannerBpmNotDetected, language: resolvedLanguage, track.displayTitle)
    }
  }

  /// Background pass over tracks (audio and video) without BPM (sequential, low priority).
  func detectMissingBPM() async {
    guard !isDetectingMissingBPM else { return }
    isDetectingMissingBPM = true
    defer { isDetectingMissingBPM = false }
    let pending = PracticeAudioSupport.missingBPMCandidates(
      tracks, attempted: bpmAttempted, inProgress: bpmInProgress)
    for t in pending {
      if Task.isCancelled { break }
      bpmAttempted.insert(t.id)
      let scanner = self.scanner
      let estimate: BPMEstimate? = await Task.detached(priority: .background) {
        scanner.withFileAccess(t) { url in
          try? BPMDetector.detect(fileURL: url, startSeconds: 0, maxSeconds: 60)
        } ?? nil
      }.value
      // Skip results that raced a manual / tapped BPM; refresh the playing item at once.
      if let estimate, store.track(id: t.id)?.bpm == nil {
        setBPM(t, bpm: estimate.bpm, source: .detected)
      }
    }
  }

  func setBPM(_ track: Track, bpm: Double?, source: BPMSource) {
    store.setBPM(trackID: track.id, bpm: bpm, source: source)
    if let fresh = store.track(id: track.id) { playback.refreshTrack(fresh) }
  }

  // MARK: Metadata

  func searchCandidates(for track: Track, query: MetadataQuery? = nil) async -> [MetadataCandidate]
  {
    await metadataClient.searchCandidates(for: query ?? MetadataQuery.from(track))
  }

  /// Applies an online candidate: persists the tag override and caches cover art.
  func apply(_ candidate: MetadataCandidate, to track: Track) async {
    store.setOverride(trackID: track.id, candidate.asOverride())
    if let cover = candidate.coverURL, let data = try? await metadataClient.downloadCover(cover),
      UIImage(data: data) != nil
    {
      saveCustomCover(data, for: [track])
    }
    banner = L10n.f(.bannerCandidateApplied, language: resolvedLanguage, candidate.title)
  }

  func saveOverride(_ override: TagOverride?, for track: Track) {
    store.setOverride(trackID: track.id, override)
  }

  /// Downloads a remote cover and stores it as the track artwork.
  @discardableResult
  func downloadCover(_ urlString: String, for tracks: [Track]) async -> Bool {
    guard let data = try? await metadataClient.downloadCover(urlString), UIImage(data: data) != nil
    else { return false }
    saveCustomCover(data, for: tracks)
    return true
  }

  /// Stores user-picked cover image data (PhotosPicker / online pick) as
  /// artwork that survives cache clearing and rescans.
  func saveCustomCover(_ data: Data, for tracks: [Track]) {
    let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.9) ?? data
    for t in tracks {
      if let name = scanner.saveCustomArtwork(jpeg, trackID: t.id) {
        store.setArtworkFile(trackID: t.id, file: name)
      }
    }
  }

  /// 批量编辑标签: applies non-empty fields to every track (title / track
  /// number are locked in batch mode and never touched).
  func applyBatchEdit(_ patch: TagOverride, to tracks: [Track]) {
    var p = patch
    p.title = nil
    p.trackNumber = nil
    for t in tracks { store.mergeOverride(trackID: t.id, patch: p) }
    banner = L10n.f(.bannerBatchUpdatedTags, language: resolvedLanguage, tracks.count)
  }

  /// 批量自动补全标签与封面: best online match per track + cover download.
  func batchAutoMatch(_ list: [Track]) async {
    let targets = list.filter { $0.kind == .audio }
    guard !targets.isEmpty, batchProgress == nil else { return }
    batchProgress = (0, targets.count)
    var matched = 0
    var coverCache: [String: Data] = [:]
    for (i, t) in targets.enumerated() {
      if Task.isCancelled { break }
      // MusicBrainz asks for <= 1 request/second.
      if i > 0 { try? await Task.sleep(nanoseconds: 1_100_000_000) }
      let candidates = await metadataClient.searchCandidates(for: MetadataQuery.from(t), limit: 3)
      if let best = candidates.first, best.score >= 0.55 {
        var o = best.asOverride()
        // Keep a localized backing-track suffix when the file is a backing track.
        if MetadataEditorSupport.looksLikeBacking(t), let title = o.title,
          !MetadataEditorSupport.hasBackingSuffix(title)
        {
          o.title = title + MetadataEditorSupport.backingSuffix
        }
        store.mergeOverride(trackID: t.id, patch: o)
        if let cover = best.coverURL {
          if let data = coverCache[cover] {
            saveCustomCover(data, for: [t])
          } else if let data = try? await metadataClient.downloadCover(cover),
            UIImage(data: data) != nil
          {
            coverCache[cover] = data
            saveCustomCover(data, for: [t])
          }
        }
        matched += 1
      }
      batchProgress = (i + 1, targets.count)
    }
    batchProgress = nil
    banner = L10n.f(.bannerBatchMatchDone, language: resolvedLanguage, matched, targets.count)
  }

  // MARK: Caches

  /// Total size of artwork, waveform, lyrics and stem caches.
  func cacheSizeBytes() -> Int64 {
    var total = Self.directorySize(scanner.artworkDirectory)
    total += WaveformExtractor.shared.cacheSizeBytes()
    total += playback.stemEngine.cacheSizeBytes()
    total += LyricsStore.cacheSizeBytes()
    total += PlayableAudioSource.derivedCacheSizeBytes()
    return total
  }

  /// 清理本地封面、波形、分轨与视频音轨 (`audio_extract` / `audio_pcm`) 缓存. User-chosen covers (`*.custom.img`) are
  /// kept; embedded covers are re-extracted by the following rescan.
  func clearCaches() {
    let fm = FileManager.default
    if let files = try? fm.contentsOfDirectory(
      at: scanner.artworkDirectory, includingPropertiesForKeys: nil)
    {
      for f in files where !f.lastPathComponent.hasSuffix(LibraryScanService.customArtworkSuffix) {
        try? fm.removeItem(at: f)
      }
    }
    WaveformExtractor.shared.clearCache()
    LyricsStore.clearCache()
    playback.clearStemCache()
    PlayableAudioSource.clearDerivedCaches()
    banner = L10n.t(.bannerCachesCleared, language: resolvedLanguage)
    Task { await rescan() }
  }

  static func directorySize(_ url: URL) -> Int64 {
    let fm = FileManager.default
    guard
      let e = fm.enumerator(
        at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [])
    else { return 0 }
    var total: Int64 = 0
    for case let f as URL in e {
      let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
    }
    return total
  }

  /// Human readable byte size (KB / MB / GB).
  static func formatByteSize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }

  // MARK: Diagnostics & export

  /// Playback & library diagnostics attached to Agent feedback.
  func diagnosticsText() -> String {
    let lang = resolvedLanguage
    var lines: [String] = []
    lines.append(L10n.f(.diagnosticsAppLine, language: lang, AppInfo.version, AppInfo.build))
    lines.append(
      L10n.f(
        .diagnosticsDeviceLine, language: lang, UIDevice.current.model,
        UIDevice.current.systemVersion))
    lines.append(
      L10n.f(
        .diagnosticsLibraryLine, language: lang, tracks.count, roots.count, playlists.count,
        folderRules.count))
    if let t = playback.currentTrack {
      let p = playback.practiceState.preset
      lines.append(
        L10n.f(.diagnosticsNowPlayingLine, language: lang, t.location.fileName, t.kind.rawValue))
      lines.append(
        L10n.f(
          .diagnosticsPracticeLine, language: lang,
          L10n.t(playback.practiceModeActive ? .diagnosticsOn : .diagnosticsOff, language: lang),
          p.speed, p.pitchSemitones,
          playback.effectivePracticeLoopMode.rawValue))
      lines.append(
        L10n.f(
          .diagnosticsStemsLine, language: lang,
          L10n.t(playback.stemsReady ? .diagnosticsReady : .diagnosticsNone, language: lang),
          L10n.t(playback.stemMix.isUnity ? .diagnosticsOn : .diagnosticsOff, language: lang)))
    }
    lines.append(contentsOf: guitar.diagnosticsLines())
    return lines.joined(separator: "\n")
  }

  /// Flushes any pending real-time audio telemetry and exports the recent diagnostic log as a
  /// shareable `.txt` file (`miniplayer-ios-diag-YYYYMMDD-HHMMSS.txt`).
  func exportDiagnosticLogFile() async -> URL? {
    guitar.flushRenderTelemetryIfNeeded(force: true, reason: "export")
    let diagText = diagnosticsText()
    do {
      return try await FeedbackSupport.exportDiagnosticLogFile(
        diagnosticsText: diagText,
        diagnosticLog: .shared,
        includeOSLog: true)
    } catch {
      banner = error.localizedDescription
      return nil
    }
  }

  /// Writes an `.m3u8` playlist to a temporary file for sharing.
  func exportM3U8(_ playlist: Playlist) -> URL? {
    var out = "#EXTM3U\n#PLAYLIST:\(playlist.name)\n"
    for item in playlist.items {
      guard let t = track(id: item.trackID) else { continue }
      let secs = Int((Double(t.durationMs) / 1000).rounded())
      out += "#EXTINF:\(secs),\(t.displayArtist) - \(t.displayTitle)\n"
      out += t.location.relativePath + "\n"
    }
    let safe = playlist.name.replacingOccurrences(of: "/", with: "_")
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).m3u8")
    do {
      try Data(out.utf8).write(to: url, options: .atomic)
      return url
    } catch {
      return nil
    }
  }

  // MARK: Playlists

  @discardableResult
  func createPlaylist(name: String, isPractice: Bool) -> Playlist {
    store.createPlaylist(name: name, isPractice: isPractice)
  }

  func deletePlaylist(_ p: Playlist) { store.deletePlaylist(id: p.id) }
  func renamePlaylist(_ p: Playlist, to name: String) { store.renamePlaylist(id: p.id, name: name) }
  func setPractice(_ p: Playlist, _ on: Bool) {
    store.setPracticeMode(playlistID: p.id, isPractice: on)
  }

  /// Adds a track; practice playlists snapshot the track's current preset.
  func add(_ track: Track, to playlist: Playlist) {
    let preset: PracticePreset?
    if playlist.isPractice {
      if playback.currentTrack?.id == track.id {
        preset = playback.practiceState.preset
      } else {
        preset = store.preset(trackID: track.id)
      }
    } else {
      preset = nil
    }
    store.addItem(playlistID: playlist.id, trackID: track.id, preset: preset)
    banner = L10n.f(.bannerAddedToPlaylist, language: resolvedLanguage, playlist.name)
  }

  func add(_ tracks: [Track], to playlist: Playlist) {
    for t in tracks {
      store.addItem(
        playlistID: playlist.id, trackID: t.id,
        preset: playlist.isPractice ? store.preset(trackID: t.id) : nil)
    }
    banner = L10n.f(
      .bannerAddedTracksToPlaylist, language: resolvedLanguage, tracks.count, playlist.name)
  }

  func removeItems(_ offsets: IndexSet, from playlist: Playlist) {
    for i in offsets where playlist.items.indices.contains(i) {
      store.removeItem(playlistID: playlist.id, itemID: playlist.items[i].id)
    }
  }

  func moveItems(_ from: IndexSet, to: Int, in playlist: Playlist) {
    store.moveItems(playlistID: playlist.id, from: from, to: to)
  }

  func setItemPreset(_ preset: PracticePreset?, item: PlaylistItem, in playlist: Playlist) {
    store.setItemPreset(playlistID: playlist.id, itemID: item.id, preset: preset)
  }

  // MARK: Bookmarks

  func bookmarks(for trackID: String) -> [PracticeBookmark] { store.bookmarks(trackID: trackID) }

  func saveBookmark(label: String) {
    guard let bm = playback.practice.makeBookmark(label: label) else { return }
    store.addBookmark(bm)
    banner = L10n.f(.bannerBookmarkSaved, language: resolvedLanguage, bm.label)
  }

  func deleteBookmark(_ bm: PracticeBookmark) { store.deleteBookmark(id: bm.id) }

  func renameBookmark(_ bm: PracticeBookmark, to label: String) {
    guard let name = label.nonBlank else { return }
    var b = bm
    b.label = name
    store.addBookmark(b)
  }

  /// 用当前 A-B 更新范围.
  func updateBookmarkRange(_ bm: PracticeBookmark) {
    let p = playback.practiceState.preset
    guard let a = p.loopAMs else { return }
    var b = bm
    b.aMs = a
    b.bMs = p.loopBMs
    store.addBookmark(b)
    banner = L10n.f(.bannerBookmarkUpdated, language: resolvedLanguage, bm.label)
  }

  // MARK: Derived views

  var audioTracks: [Track] { tracks.filter { $0.kind == .audio } }

  func tracks(in playlist: Playlist) -> [Track] {
    store.tracks(ids: playlist.items.map(\.trackID))
  }

  func artworkURL(for track: Track) -> URL? { scanner.artworkURL(for: track) }
}

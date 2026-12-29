// MiniPlayer (Play) for iOS — core data model.
//
// All model types are value types, `Codable` for JSON persistence / LAN Studio
// REST payloads, and `Sendable` so they can cross the LAN server queue and the
// main actor safely.

import Foundation

/// Kind of a library item.
public enum MediaKind: String, Codable, Sendable, CaseIterable {
  case audio
  case video
}

/// Where a BPM value came from. Higher priority sources win when merging.
public enum BPMSource: String, Codable, Sendable {
  case tag  // Embedded TBPM / tmpo tag.
  case detected  // Acoustic onset/autocorrelation detection.
  case tapped  // Tap-tempo by the user.
  case manual  // Typed in by the user (Web Studio / editor).
}

/// Physical location of a media file: a library root plus a POSIX relative path.
///
/// Storing a root identifier instead of an absolute URL keeps the library valid
/// across app updates (the sandbox container path changes) and across
/// security-scoped bookmark re-resolution.
public struct TrackLocation: Codable, Hashable, Sendable {
  public var rootID: String
  public var relativePath: String

  public init(rootID: String, relativePath: String) {
    self.rootID = rootID
    self.relativePath = relativePath
  }

  /// Last path component (file name with extension).
  public var fileName: String {
    (relativePath as NSString).lastPathComponent
  }

  /// Parent folder relative path ("" for files at the root).
  public var folderPath: String {
    (relativePath as NSString).deletingLastPathComponent
  }
}

/// User-supplied tag overrides (from the metadata editor, online completion or
/// the LAN Web Studio). `nil` fields fall back to the embedded tags.
public struct TagOverride: Codable, Hashable, Sendable {
  public var title: String?
  public var artist: String?
  public var album: String?
  public var albumArtist: String?
  public var year: Int?
  public var genre: String?
  public var trackNumber: Int?
  /// Remote cover-art URL chosen in the candidate picker (downloaded lazily).
  public var coverURL: String?

  public init(
    title: String? = nil, artist: String? = nil, album: String? = nil,
    albumArtist: String? = nil, year: Int? = nil, genre: String? = nil,
    trackNumber: Int? = nil, coverURL: String? = nil
  ) {
    self.title = title
    self.artist = artist
    self.album = album
    self.albumArtist = albumArtist
    self.year = year
    self.genre = genre
    self.trackNumber = trackNumber
    self.coverURL = coverURL
  }

  public var isEmpty: Bool {
    title == nil && artist == nil && album == nil && albumArtist == nil && year == nil
      && genre == nil && trackNumber == nil && coverURL == nil
  }
}

/// A single scanned audio or video file.
public struct Track: Identifiable, Codable, Hashable, Sendable {
  public var id: String
  public var location: TrackLocation
  public var kind: MediaKind

  // Embedded tags (from AVURLAsset metadata).
  public var title: String?
  public var artist: String?
  public var album: String?
  public var albumArtist: String?
  public var genre: String?
  public var year: Int?
  public var trackNumber: Int?
  public var discNumber: Int?

  public var durationMs: Int64
  public var fileSize: Int64
  public var modifiedAt: Date
  public var addedAt: Date

  /// Video pixel size (0 for audio).
  public var videoWidth: Int
  public var videoHeight: Int

  public var bpm: Double?
  public var bpmSource: BPMSource?

  /// File name of cached artwork inside the artwork cache directory.
  public var artworkFile: String?

  public var override: TagOverride?

  public init(
    id: String, location: TrackLocation, kind: MediaKind, title: String? = nil,
    artist: String? = nil, album: String? = nil, albumArtist: String? = nil,
    genre: String? = nil, year: Int? = nil, trackNumber: Int? = nil, discNumber: Int? = nil,
    durationMs: Int64 = 0, fileSize: Int64 = 0, modifiedAt: Date = Date(timeIntervalSince1970: 0),
    addedAt: Date = Date(), videoWidth: Int = 0, videoHeight: Int = 0, bpm: Double? = nil,
    bpmSource: BPMSource? = nil, artworkFile: String? = nil, override: TagOverride? = nil
  ) {
    self.id = id
    self.location = location
    self.kind = kind
    self.title = title
    self.artist = artist
    self.album = album
    self.albumArtist = albumArtist
    self.genre = genre
    self.year = year
    self.trackNumber = trackNumber
    self.discNumber = discNumber
    self.durationMs = durationMs
    self.fileSize = fileSize
    self.modifiedAt = modifiedAt
    self.addedAt = addedAt
    self.videoWidth = videoWidth
    self.videoHeight = videoHeight
    self.bpm = bpm
    self.bpmSource = bpmSource
    self.artworkFile = artworkFile
    self.override = override
  }

  // MARK: Display values (override > embedded tag > filename heuristics)

  public var displayTitle: String {
    if let t = override?.title?.nonBlank { return t }
    if let t = title?.nonBlank { return t }
    return SmartFilenameParser.parse(location.fileName).title
  }

  public var displayArtist: String {
    if let a = override?.artist?.nonBlank { return a }
    if let a = artist?.nonBlank { return a }
    return SmartFilenameParser.parse(location.fileName).artist ?? LibraryIndex.unknownArtist
  }

  public var displayAlbum: String {
    if let a = override?.album?.nonBlank { return a }
    if let a = album?.nonBlank { return a }
    return LibraryIndex.unknownAlbum
  }

  public var displayAlbumArtist: String {
    if let a = override?.albumArtist?.nonBlank { return a }
    if let a = albumArtist?.nonBlank { return a }
    return displayArtist
  }

  public var displayYear: Int? { override?.year ?? year }
  public var displayGenre: String? { override?.genre?.nonBlank ?? genre?.nonBlank }
  public var displayTrackNumber: Int? { override?.trackNumber ?? trackNumber }

  /// True when the album tag is missing (no override and no embedded tag).
  public var hasUnknownAlbum: Bool {
    override?.album?.nonBlank == nil && album?.nonBlank == nil
  }
}

/// Practice Mode playback loop mode (3-way toggle replacing A-B loop).
public enum PracticeLoopMode: String, Codable, Hashable, Sendable, CaseIterable {
  case off  // 不循环
  case track  // 循环单曲
  case section  // 循环当前分段 (available only when track has > 1 section)

  public func label(in language: ResolvedLanguage) -> String {
    switch self {
    case .off: return L10n.t(.practiceLoopModeOffFull, language: language)
    case .track: return L10n.t(.practiceLoopModeTrackFull, language: language)
    case .section: return L10n.t(.practiceLoopModeSectionFull, language: language)
    }
  }

  public func shortLabel(in language: ResolvedLanguage) -> String {
    switch self {
    case .off: return L10n.t(.practiceLoopModeOff, language: language)
    case .track: return L10n.t(.practiceLoopModeTrack, language: language)
    case .section: return L10n.t(.practiceLoopModeSection, language: language)
    }
  }

  /// Cycles through available modes:
  /// - With > 1 section: `.off` → `.section` → `.track` → `.off`
  /// - With ≤ 1 section: `.off` ↔ `.track`
  public func next(hasMultipleSections: Bool) -> PracticeLoopMode {
    if !hasMultipleSections {
      return self == .track ? .off : .track
    }
    switch self {
    case .off: return .section
    case .section: return .track
    case .track: return .off
    }
  }

  /// Downgrades `.section` to `.off` when the track does not have more than one section.
  public func resolved(hasMultipleSections: Bool) -> PracticeLoopMode {
    if self == .section && !hasMultipleSections { return .off }
    return self
  }
}

/// Persisted per-track (or per-playlist-item) practice preset.
public struct PracticePreset: Codable, Hashable, Sendable {
  public var speed: Double
  public var pitchSemitones: Double
  public var loopAMs: Int64?
  public var loopBMs: Int64?
  public var loopEnabled: Bool
  /// 3-way Practice Mode loop setting (`.off` / `.track` / `.section`).
  public var practiceLoopMode: PracticeLoopMode
  /// Number of loop repetitions after which playback pauses (0 = endless).
  public var targetRepeats: Int
  /// Position of the first downbeat (第1拍) used for bar ticks / bar snapping.
  public var downbeatOffsetMs: Int64?
  /// Optional bound guitar TonePreset ID remembered for this track in Practice Mode.
  public var tonePresetID: UUID?

  public init(
    speed: Double = 1.0, pitchSemitones: Double = 0, loopAMs: Int64? = nil,
    loopBMs: Int64? = nil, loopEnabled: Bool = false, practiceLoopMode: PracticeLoopMode = .off,
    targetRepeats: Int = 0, downbeatOffsetMs: Int64? = nil, tonePresetID: UUID? = nil
  ) {
    self.speed = speed
    self.pitchSemitones = pitchSemitones
    self.loopAMs = loopAMs
    self.loopBMs = loopBMs
    self.loopEnabled = loopEnabled
    self.practiceLoopMode = practiceLoopMode
    self.targetRepeats = targetRepeats
    self.downbeatOffsetMs = downbeatOffsetMs
    self.tonePresetID = tonePresetID
  }

  private enum CodingKeys: String, CodingKey {
    case speed, pitchSemitones, loopAMs, loopBMs, loopEnabled, practiceLoopMode, targetRepeats
    case downbeatOffsetMs, tonePresetID
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1.0
    pitchSemitones = try c.decodeIfPresent(Double.self, forKey: .pitchSemitones) ?? 0
    loopAMs = try c.decodeIfPresent(Int64.self, forKey: .loopAMs)
    loopBMs = try c.decodeIfPresent(Int64.self, forKey: .loopBMs)
    loopEnabled = try c.decodeIfPresent(Bool.self, forKey: .loopEnabled) ?? false
    practiceLoopMode =
      (try? c.decodeIfPresent(PracticeLoopMode.self, forKey: .practiceLoopMode)) ?? .off
    targetRepeats = try c.decodeIfPresent(Int.self, forKey: .targetRepeats) ?? 0
    downbeatOffsetMs = try c.decodeIfPresent(Int64.self, forKey: .downbeatOffsetMs)
    tonePresetID = try c.decodeIfPresent(UUID.self, forKey: .tonePresetID)
  }

  public static let neutral = PracticePreset()

  /// True when the preset changes nothing from casual playback.
  public var isNeutral: Bool {
    abs(speed - 1.0) < 0.0001 && abs(pitchSemitones) < 0.0001 && loopAMs == nil && loopBMs == nil
      && practiceLoopMode == .off && tonePresetID == nil
  }

  /// Valid A-B loop span when both markers exist and B > A.
  public var loopRange: ClosedRange<Int64>? {
    guard let a = loopAMs, let b = loopBMs, b > a else { return nil }
    return a...b
  }
}

/// Saved practice cue (e.g. "Chorus", "Solo 1") for a track.
public struct PracticeBookmark: Identifiable, Codable, Hashable, Sendable {
  public var id: UUID
  public var trackID: String
  public var label: String
  public var aMs: Int64
  public var bMs: Int64?
  public var createdAt: Date

  public init(
    id: UUID = UUID(), trackID: String, label: String, aMs: Int64, bMs: Int64? = nil,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.trackID = trackID
    self.label = label
    self.aMs = aMs
    self.bMs = bMs
    self.createdAt = createdAt
  }

  /// Suggested labels offered by the bookmark sheet, localized to the active app language.
  public static var suggestedLabels: [String] {
    suggestedLabels(in: L10n.resolvedLanguage)
  }

  public static func suggestedLabels(in language: ResolvedLanguage) -> [String] {
    [
      .bookmarkPresetIntro, .bookmarkPresetVerse, .bookmarkPresetPreChorus,
      .bookmarkPresetChorus, .bookmarkPresetBridge, .bookmarkPresetSolo1,
      .bookmarkPresetSolo2, .bookmarkPresetOutro,
    ].map { L10n.t($0, language: language) }
  }
}

/// One entry in a playlist. Practice playlists may carry a per-item preset that
/// overrides the track-level preset when played from that playlist.
public struct PlaylistItem: Identifiable, Codable, Hashable, Sendable {
  public var id: UUID
  public var trackID: String
  public var preset: PracticePreset?

  public init(id: UUID = UUID(), trackID: String, preset: PracticePreset? = nil) {
    self.id = id
    self.trackID = trackID
    self.preset = preset
  }
}

/// User playlist. `isPractice` playlists open the Practice Deck automatically
/// and restore per-item speed / pitch / A-B presets.
public struct Playlist: Identifiable, Codable, Hashable, Sendable {
  public var id: UUID
  public var name: String
  public var isPractice: Bool
  public var items: [PlaylistItem]
  public var createdAt: Date
  public var updatedAt: Date

  public init(
    id: UUID = UUID(), name: String, isPractice: Bool = false, items: [PlaylistItem] = [],
    createdAt: Date = Date(), updatedAt: Date = Date()
  ) {
    self.id = id
    self.name = name
    self.isPractice = isPractice
    self.items = items
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

/// A user-added folder (security-scoped bookmark) or the app Documents folder.
public struct LibraryRoot: Identifiable, Codable, Hashable, Sendable {
  public static let documentsID = "documents"

  public var id: String
  public var displayName: String
  /// Security-scoped bookmark data (nil for the sandbox Documents root).
  public var bookmarkData: Data?
  public var addedAt: Date
  /// Set when the bookmark could not be resolved (e.g. unplugged USB drive).
  public var isOffline: Bool

  public init(
    id: String, displayName: String, bookmarkData: Data?, addedAt: Date = Date(),
    isOffline: Bool = false
  ) {
    self.id = id
    self.displayName = displayName
    self.bookmarkData = bookmarkData
    self.addedAt = addedAt
    self.isOffline = isOffline
  }
}

/// Count-in played before playback starts or before each loop wrap back to A.
public enum CountInMode: String, Codable, Sendable, CaseIterable {
  case off
  case beat4

  public var beats: Int { self == .beat4 ? 4 : 0 }
}

/// Library folder view style in the 文件夹 tab.
public enum FolderDisplayMode: String, Codable, Sendable, CaseIterable {
  case tree  // 层级目录树
  case flat  // 平铺视图
}

/// What happens when the queue reaches the end (casual transport).
public enum RepeatMode: String, Codable, Sendable, CaseIterable {
  case all  // 列表循环
  case one  // 单曲循环
  case off  // 顺序播完即停

  public var label: String { label(in: L10n.resolvedLanguage) }

  public func label(in language: ResolvedLanguage) -> String {
    switch self {
    case .all: return L10n.t(.repeatAll, language: language)
    case .one: return L10n.t(.repeatOne, language: language)
    case .off: return L10n.t(.repeatOff, language: language)
    }
  }

  public var next: RepeatMode {
    switch self {
    case .all: return .one
    case .one: return .off
    case .off: return .all
    }
  }
}

/// User settings persisted with the library.
public struct AppSettings: Codable, Hashable, Sendable {
  public var lanPort: UInt16
  /// Optional PIN required by the LAN Web Studio (`X-Studio-Pin` header).
  public var lanPin: String?
  public var rescanOnLaunch: Bool
  public var autoDetectBPM: Bool
  /// Snap dragged A/B handles to the nearest bar boundary when BPM is known.
  public var barSnapEnabled: Bool
  public var countInMode: CountInMode
  public var folderDisplayMode: FolderDisplayMode
  public var repeatMode: RepeatMode
  public var shuffleEnabled: Bool
  /// Persisted 「Agent 反馈邮箱」 for the feedback sheet.
  public var feedbackEmail: String?
  /// 屏幕常亮 in Practice Mode (Android `keepScreenOnInPractice`, default on).
  public var keepScreenOnInPractice: Bool
  /// UI language preference (`.system` by default).
  public var language: AppLanguage

  public init(
    lanPort: UInt16 = 8088, lanPin: String? = nil, rescanOnLaunch: Bool = true,
    autoDetectBPM: Bool = true, barSnapEnabled: Bool = true, countInMode: CountInMode = .off,
    folderDisplayMode: FolderDisplayMode = .tree, repeatMode: RepeatMode = .all,
    shuffleEnabled: Bool = false, feedbackEmail: String? = nil,
    keepScreenOnInPractice: Bool = true, language: AppLanguage = .system
  ) {
    self.lanPort = lanPort
    self.lanPin = lanPin
    self.rescanOnLaunch = rescanOnLaunch
    self.autoDetectBPM = autoDetectBPM
    self.barSnapEnabled = barSnapEnabled
    self.countInMode = countInMode
    self.folderDisplayMode = folderDisplayMode
    self.repeatMode = repeatMode
    self.shuffleEnabled = shuffleEnabled
    self.feedbackEmail = feedbackEmail
    self.keepScreenOnInPractice = keepScreenOnInPractice
    self.language = language
  }

  private enum CodingKeys: String, CodingKey {
    case lanPort, lanPin, rescanOnLaunch, autoDetectBPM, barSnapEnabled, countInMode
    case folderDisplayMode, repeatMode, shuffleEnabled, feedbackEmail, keepScreenOnInPractice
    case language
  }

  /// Backward compatible: settings written by earlier versions lack newer keys.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let d = AppSettings()
    lanPort = try c.decodeIfPresent(UInt16.self, forKey: .lanPort) ?? d.lanPort
    lanPin = try c.decodeIfPresent(String.self, forKey: .lanPin)
    rescanOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .rescanOnLaunch) ?? d.rescanOnLaunch
    autoDetectBPM = try c.decodeIfPresent(Bool.self, forKey: .autoDetectBPM) ?? d.autoDetectBPM
    barSnapEnabled = try c.decodeIfPresent(Bool.self, forKey: .barSnapEnabled) ?? d.barSnapEnabled
    countInMode = (try? c.decodeIfPresent(CountInMode.self, forKey: .countInMode)) ?? d.countInMode
    folderDisplayMode =
      (try? c.decodeIfPresent(FolderDisplayMode.self, forKey: .folderDisplayMode))
      ?? d.folderDisplayMode
    repeatMode = (try? c.decodeIfPresent(RepeatMode.self, forKey: .repeatMode)) ?? d.repeatMode
    shuffleEnabled = try c.decodeIfPresent(Bool.self, forKey: .shuffleEnabled) ?? d.shuffleEnabled
    feedbackEmail = try c.decodeIfPresent(String.self, forKey: .feedbackEmail)
    keepScreenOnInPractice =
      try c.decodeIfPresent(Bool.self, forKey: .keepScreenOnInPractice)
      ?? d.keepScreenOnInPractice
    language = (try? c.decodeIfPresent(AppLanguage.self, forKey: .language)) ?? d.language
  }
}

// MARK: - Folder rules (练习文件夹 / 不自动归类)

/// Per-folder behaviour flags. Rules are inherited by every subfolder.
public struct FolderRule: Codable, Equatable, Hashable, Sendable {
  /// Playing any file below this folder opens the Practice workbench.
  public var isPracticeFolder: Bool
  /// Files below this folder are hidden from 专辑 / 歌手 / 视频.
  public var isExcludedFromAutoGrouping: Bool

  public init(isPracticeFolder: Bool = false, isExcludedFromAutoGrouping: Bool = false) {
    self.isPracticeFolder = isPracticeFolder
    self.isExcludedFromAutoGrouping = isExcludedFromAutoGrouping
  }

  public static let none = FolderRule()

  public var isEmpty: Bool { !isPracticeFolder && !isExcludedFromAutoGrouping }

  /// True when tracks below the folder must not appear in auto-grouped views.
  public var hidesFromAutoGrouping: Bool { isPracticeFolder || isExcludedFromAutoGrouping }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    isPracticeFolder = try c.decodeIfPresent(Bool.self, forKey: .isPracticeFolder) ?? false
    isExcludedFromAutoGrouping =
      try c.decodeIfPresent(Bool.self, forKey: .isExcludedFromAutoGrouping) ?? false
  }

  private enum CodingKeys: String, CodingKey {
    case isPracticeFolder, isExcludedFromAutoGrouping
  }

  /// Normalizes a root-relative folder path: no leading/trailing slashes,
  /// collapsed duplicate separators, "." and "/" mean the root ("").
  public static func normalizeFolderPath(_ path: String) -> String {
    let parts = path.split(separator: "/").filter { !$0.isEmpty && $0 != "." }
    return parts.joined(separator: "/")
  }

  /// Storage key: `"<rootID>|<normalized relative folder>"`.
  public static func key(rootID: String, relativeFolderPath: String) -> String {
    rootID + "|" + normalizeFolderPath(relativeFolderPath)
  }

  /// The folder itself followed by all its ancestors up to the root ("").
  public static func ancestorPaths(_ relativeFolderPath: String) -> [String] {
    let norm = normalizeFolderPath(relativeFolderPath)
    var out: [String] = [norm]
    var cur = norm
    while !cur.isEmpty {
      if let slash = cur.lastIndex(of: "/") {
        cur = String(cur[..<slash])
      } else {
        cur = ""
      }
      out.append(cur)
    }
    return out
  }

  /// Effective rule for a folder: any ancestor (or the folder itself) flagged
  /// as practice / excluded makes the folder practice / excluded.
  public static func effective(
    rootID: String, relativeFolderPath: String, rules: [String: FolderRule]
  ) -> FolderRule {
    guard !rules.isEmpty else { return .none }
    var r = FolderRule()
    for p in ancestorPaths(relativeFolderPath) {
      guard let rule = rules[rootID + "|" + p] else { continue }
      if rule.isPracticeFolder { r.isPracticeFolder = true }
      if rule.isExcludedFromAutoGrouping { r.isExcludedFromAutoGrouping = true }
      if r.isPracticeFolder && r.isExcludedFromAutoGrouping { break }
    }
    return r
  }
}

// MARK: - AI 5-stem separation

/// The five separated stems, in on-disk order `[VOCALS, GUITAR, BASS, DRUMS, OTHER]`.
public enum StemType: String, Codable, CaseIterable, Sendable, Hashable {
  case vocals = "VOCALS"
  case guitar = "GUITAR"
  case bass = "BASS"
  case drums = "DRUMS"
  case other = "OTHER"

  public var label: String { label(in: L10n.resolvedLanguage) }

  public func label(in language: ResolvedLanguage) -> String {
    switch self {
    case .vocals: return L10n.t(.stemVocals, language: language)
    case .guitar: return L10n.t(.stemGuitar, language: language)
    case .bass: return L10n.t(.stemBass, language: language)
    case .drums: return L10n.t(.stemDrums, language: language)
    case .other: return L10n.t(.stemOther, language: language)
    }
  }

  public var shortTag: String {
    switch self {
    case .vocals: return "VOX"
    case .guitar: return "GTR"
    case .bass: return "BAS"
    case .drums: return "DRM"
    case .other: return "OTH"
    }
  }

  /// Index in the `.stems` file / gain arrays.
  public var index: Int { StemType.allCases.firstIndex(of: self)! }
}

/// Real-time 5-stem mixer state (gain 0%–150%, mute, solo).
public struct StemMixConfig: Codable, Equatable, Sendable {
  public static let minGain: Float = 0
  public static let maxGain: Float = 1.5

  public var gains: [StemType: Float]
  public var mutedStems: Set<StemType>
  public var soloStem: StemType?

  public init(
    gains: [StemType: Float] = Dictionary(uniqueKeysWithValues: StemType.allCases.map { ($0, 1) }),
    mutedStems: Set<StemType> = [], soloStem: StemType? = nil
  ) {
    self.gains = gains
    self.mutedStems = mutedStems
    self.soloStem = soloStem
  }

  public static let unity = StemMixConfig()

  /// True when the mix reproduces the original audio (all 100%, no mute/solo).
  public var isUnity: Bool {
    soloStem == nil && mutedStems.isEmpty
      && StemType.allCases.allSatisfy { abs((gains[$0] ?? 1.0) - 1.0) < 0.005 }
  }

  public func gain(for stem: StemType) -> Float {
    min(max(gains[stem] ?? 1.0, Self.minGain), Self.maxGain)
  }

  /// Gain actually applied when mixing (solo and mute aware).
  public func effectiveGain(for stem: StemType) -> Float {
    if let solo = soloStem, solo != stem { return 0 }
    if mutedStems.contains(stem) { return 0 }
    return gain(for: stem)
  }

  /// Effective gains in file order `[VOCALS, GUITAR, BASS, DRUMS, OTHER]`.
  public var effectiveGains: [Float] { StemType.allCases.map { effectiveGain(for: $0) } }

  public mutating func setGain(_ g: Float, for stem: StemType) {
    gains[stem] = min(max(g, Self.minGain), Self.maxGain)
  }

  public mutating func toggleMute(_ stem: StemType) {
    if mutedStems.contains(stem) { mutedStems.remove(stem) } else { mutedStems.insert(stem) }
  }

  public mutating func toggleSolo(_ stem: StemType) {
    soloStem = soloStem == stem ? nil : stem
  }
}

extension String {
  /// The trimmed string, or nil when it is empty / whitespace only.
  public var nonBlank: String? {
    let t = trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
  }
}

/// Deterministic, process-independent identifiers (Swift `hashValue` is seeded
/// per process, so it must never be persisted).
public enum StableID {
  /// 64-bit FNV-1a over UTF-8, rendered as 16 lowercase hex digits.
  public static func fnv1a64(_ s: String) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in s.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x0000_0100_0000_01b3
    }
    let hex = String(hash, radix: 16)
    return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
  }

  /// Track identifier for a root-relative path.
  public static func trackID(rootID: String, relativePath: String) -> String {
    fnv1a64(rootID + "/" + relativePath)
  }
}

/// App version shown in Settings, feedback, model downloader, and the LAN Web Studio.
public enum AppInfo {
  public static let version = "1.4.12"
  public static let build = "10412"
}

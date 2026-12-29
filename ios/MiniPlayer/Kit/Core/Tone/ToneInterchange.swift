// Decoupled PlayTone Interchange Specification v1:
// 1. Pure Tone Preset (`.playtone.json`, `schema: "miniplayer.tone.preset.v1"`) — strictly
//    tone-only (zero song timestamps/metadata), with 4-tier AssetRef resolution and optional
//    base64 embedded assets.
// 2. Song Tone Arrangement (`.playarr.json`, `schema: "miniplayer.tone.arrangement.v1"`) —
//    song-level section timeline referencing pure `TonePreset`s for Practice Mode auto-switching.

import CryptoKit
import Foundation

// MARK: - Song Tone Arrangement Models (Decoupled from TonePreset)

/// One timed section inside a song arrangement referencing a pure `TonePreset`.
public struct SongToneSection: Identifiable, Codable, Equatable, Hashable, Sendable {
  public var id: String
  public var label: String
  public var startMs: Int64
  public var endMs: Int64
  public var presetID: UUID?
  public var presetName: String
  public var levelOffsetDb: Float
  public var pan: Float
  public var muteTail: Bool

  enum CodingKeys: String, CodingKey {
    case id
    case label
    case startMs = "start_ms"
    case endMs = "end_ms"
    case presetID = "preset_id"
    case presetName = "preset_name"
    case levelOffsetDb = "level_offset_db"
    case pan
    case muteTail = "mute_tail"
  }

  public init(
    id: String = UUID().uuidString,
    label: String,
    startMs: Int64,
    endMs: Int64,
    presetID: UUID?,
    presetName: String,
    levelOffsetDb: Float = 0,
    pan: Float = 0,
    muteTail: Bool = false
  ) {
    self.id = id
    self.label = label
    self.startMs = max(0, startMs)
    self.endMs = max(self.startMs, endMs)
    self.presetID = presetID
    self.presetName = presetName
    self.levelOffsetDb = min(12, max(-12, levelOffsetDb))
    self.pan = min(1, max(-1, pan))
    self.muteTail = muteTail
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decode(String.self, forKey: .id))?.nonBlank ?? UUID().uuidString
    label = (try? c.decode(String.self, forKey: .label))?.nonBlank ?? "Section"
    let rawStart = (try? c.decode(Int64.self, forKey: .startMs)) ?? 0
    startMs = max(0, rawStart)
    let rawEnd = (try? c.decode(Int64.self, forKey: .endMs)) ?? startMs
    endMs = max(startMs, rawEnd)
    if let uuidStr = try? c.decodeIfPresent(String.self, forKey: .presetID) {
      presetID = UUID(uuidString: uuidStr)
    } else {
      presetID = nil
    }
    presetName = (try? c.decode(String.self, forKey: .presetName)) ?? ""
    let rawLvl = (try? c.decode(Float.self, forKey: .levelOffsetDb)) ?? 0
    levelOffsetDb = min(12, max(-12, rawLvl.isFinite ? rawLvl : 0))
    let rawPan = (try? c.decode(Float.self, forKey: .pan)) ?? 0
    pan = min(1, max(-1, rawPan.isFinite ? rawPan : 0))
    muteTail = (try? c.decode(Bool.self, forKey: .muteTail)) ?? false
  }
}

/// Song-level tone arrangement mapping time ranges to pure reusable `TonePreset`s.
public struct SongToneArrangement: Identifiable, Codable, Equatable, Hashable, Sendable {
  public var id: UUID
  public var trackID: String
  public var trackTitle: String
  public var trackArtist: String
  public var bpm: Double?
  public var defaultPresetID: UUID?
  public var defaultPresetName: String?
  public var autoSwitchEnabled: Bool
  public var sections: [SongToneSection]
  public var updatedAt: Date

  enum CodingKeys: String, CodingKey {
    case id
    case trackID = "track_id"
    case trackTitle = "track_title"
    case trackArtist = "track_artist"
    case bpm
    case defaultPresetID = "default_preset_id"
    case defaultPresetName = "default_preset_name"
    case autoSwitchEnabled = "auto_switch_enabled"
    case sections
    case updatedAt = "updated_at"
  }

  public init(
    id: UUID = UUID(),
    trackID: String,
    trackTitle: String = "",
    trackArtist: String = "",
    bpm: Double? = nil,
    defaultPresetID: UUID? = nil,
    defaultPresetName: String? = nil,
    autoSwitchEnabled: Bool = true,
    sections: [SongToneSection] = [],
    updatedAt: Date = Date()
  ) {
    self.id = id
    self.trackID = trackID
    self.trackTitle = trackTitle
    self.trackArtist = trackArtist
    self.bpm = bpm
    self.defaultPresetID = defaultPresetID
    self.defaultPresetName = defaultPresetName
    self.autoSwitchEnabled = autoSwitchEnabled
    self.sections = sections.sorted { $0.startMs < $1.startMs }
    self.updatedAt = updatedAt
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    if let idStr = try? c.decode(String.self, forKey: .id), let parsed = UUID(uuidString: idStr) {
      id = parsed
    } else {
      id = UUID()
    }
    trackID = (try? c.decode(String.self, forKey: .trackID)) ?? ""
    trackTitle = (try? c.decode(String.self, forKey: .trackTitle)) ?? ""
    trackArtist = (try? c.decode(String.self, forKey: .trackArtist)) ?? ""
    bpm = try? c.decodeIfPresent(Double.self, forKey: .bpm)
    if let pidStr = try? c.decodeIfPresent(String.self, forKey: .defaultPresetID) {
      defaultPresetID = UUID(uuidString: pidStr)
    } else {
      defaultPresetID = nil
    }
    defaultPresetName = try? c.decodeIfPresent(String.self, forKey: .defaultPresetName)
    autoSwitchEnabled = (try? c.decode(Bool.self, forKey: .autoSwitchEnabled)) ?? true
    let decodedSections = (try? c.decode([SongToneSection].self, forKey: .sections)) ?? []
    sections = decodedSections.sorted { $0.startMs < $1.startMs }
    updatedAt = (try? c.decode(Date.self, forKey: .updatedAt)) ?? Date()
  }

  /// Deterministically finds the active section for a given playhead position (ms). When ranges
  /// overlap, prefers the section with the latest `startMs`.
  public func activeSection(atMs positionMs: Int64) -> SongToneSection? {
    let clamped = max(0, positionMs)
    var best: SongToneSection?
    for sec in sections {
      let inRange: Bool
      if sec.endMs > sec.startMs {
        inRange = clamped >= sec.startMs && clamped < sec.endMs
      } else {
        // Open-ended section from `startMs` onward.
        inRange = clamped >= sec.startMs
      }
      if inRange {
        if let cur = best {
          if sec.startMs >= cur.startMs { best = sec }
        } else {
          best = sec
        }
      }
    }
    return best
  }

  /// Resolves the target `TonePreset` for a section (or falls back to `defaultPreset`).
  public func resolvePreset(for section: SongToneSection?, in presets: [TonePreset]) -> TonePreset?
  {
    if let sec = section {
      if let pid = sec.presetID, let hit = presets.first(where: { $0.id == pid }) {
        return hit
      }
      let targetName = sec.presetName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if !targetName.isEmpty,
        let hit = presets.first(where: {
          $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == targetName
        })
      {
        return hit
      }
    }
    if let defID = defaultPresetID, let hit = presets.first(where: { $0.id == defID }) {
      return hit
    }
    if let defName = defaultPresetName?.trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased(),
      !defName.isEmpty,
      let hit = presets.first(where: {
        $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == defName
      })
    {
      return hit
    }
    return nil
  }

  /// Minimum duration (ms) for each section half when adding a split divider. Prevents placing a
  /// divider at the start (`0`), at the end (`durationMs`), or right on top of an existing divider.
  public static let minSplitSectionSpanMs: Int64 = 500

  /// Effective `[startMs, endMs]` range of `section` within a track of length `durationMs`.
  public static func resolvedRange(
    for section: SongToneSection,
    in sections: [SongToneSection],
    durationMs: Int64
  ) -> ClosedRange<Int64>? {
    let start = max(0, section.startMs)
    let end: Int64
    if section.endMs > section.startMs {
      end = durationMs > 0 ? min(section.endMs, durationMs) : section.endMs
    } else {
      let sorted = sections.sorted { $0.startMs < $1.startMs }
      if let idx = sorted.firstIndex(where: { $0.id == section.id }), idx + 1 < sorted.count {
        end = max(start, sorted[idx + 1].startMs)
      } else {
        end = max(start, durationMs)
      }
    }
    guard end > start else { return nil }
    return start...end
  }

  public func resolvedRange(for section: SongToneSection, durationMs: Int64) -> ClosedRange<Int64>?
  {
    Self.resolvedRange(for: section, in: sections, durationMs: durationMs)
  }

  /// Finds the section corresponding to `positionMs` for Practice Mode display & section looping,
  /// including gracefully handling a playhead parked at the exact end of the track (`durationMs`).
  public static func sectionForLooping(
    in sections: [SongToneSection],
    atMs positionMs: Int64,
    durationMs: Int64
  ) -> SongToneSection? {
    guard !sections.isEmpty else { return nil }
    let clamped = max(0, positionMs)
    let sorted = sections.sorted { $0.startMs < $1.startMs }
    var best: SongToneSection?
    for sec in sorted {
      guard let range = resolvedRange(for: sec, in: sorted, durationMs: durationMs) else {
        continue
      }
      if clamped >= range.lowerBound && clamped < range.upperBound {
        if let cur = best {
          if sec.startMs >= cur.startMs { best = sec }
        } else {
          best = sec
        }
      }
    }
    if let best { return best }
    if let last = sorted.last, clamped >= last.startMs { return last }
    if let before = sorted.last(where: { $0.startMs <= clamped }) { return before }
    return sorted.first
  }

  public func sectionForLooping(atMs positionMs: Int64, durationMs: Int64) -> SongToneSection? {
    Self.sectionForLooping(in: sections, atMs: positionMs, durationMs: durationMs)
  }

  /// Internal helper returning the enclosing section (or gap in a legacy arrangement) around `pos`.
  private static func enclosingInterval(
    in sorted: [SongToneSection],
    atMs pos: Int64,
    durationMs: Int64
  ) -> (start: Int64, end: Int64, sectionIndex: Int?) {
    if sorted.isEmpty { return (0, durationMs, nil) }

    var matchedIndex: Int?
    var matchedRange: ClosedRange<Int64>?
    for (idx, sec) in sorted.enumerated() {
      guard let r = resolvedRange(for: sec, in: sorted, durationMs: durationMs) else { continue }
      if pos >= r.lowerBound && pos < r.upperBound {
        if let prevIdx = matchedIndex {
          if sec.startMs >= sorted[prevIdx].startMs {
            matchedIndex = idx
            matchedRange = r
          }
        } else {
          matchedIndex = idx
          matchedRange = r
        }
      }
    }
    if let idx = matchedIndex, let r = matchedRange {
      return (r.lowerBound, r.upperBound, idx)
    }

    // Fallback for legacy arrangements that have gaps between sections: find enclosing gap bounds.
    var gapStart: Int64 = 0
    var gapEnd: Int64 = durationMs
    for sec in sorted {
      guard let r = resolvedRange(for: sec, in: sorted, durationMs: durationMs) else { continue }
      if r.upperBound <= pos { gapStart = max(gapStart, r.upperBound) }
      if r.lowerBound >= pos { gapEnd = min(gapEnd, r.lowerBound) }
    }
    return (gapStart, max(gapStart, gapEnd), nil)
  }

  /// True when a split divider can be added at `positionMs` (disallowed at start `0`, at end
  /// `durationMs`, or within `minSpanMs` of any existing section boundary).
  public static func canSplit(
    sections: [SongToneSection],
    atMs positionMs: Int64,
    durationMs: Int64,
    minSpanMs: Int64 = SongToneArrangement.minSplitSectionSpanMs
  ) -> Bool {
    guard minSpanMs > 0, durationMs >= minSpanMs * 2 else { return false }
    guard positionMs >= minSpanMs, positionMs <= durationMs - minSpanMs else { return false }
    let sorted = sections.sorted { $0.startMs < $1.startMs }
    if sorted.isEmpty { return true }
    let interval = enclosingInterval(in: sorted, atMs: positionMs, durationMs: durationMs)
    return (positionMs - interval.start) >= minSpanMs && (interval.end - positionMs) >= minSpanMs
  }

  /// Returns the smallest unused sequential `"S<N>"` label.
  private static func nextAutoSectionLabel(existing: [SongToneSection]) -> String {
    let used = Set(existing.map { $0.label.trimmingCharacters(in: .whitespacesAndNewlines) })
    var k = 1
    while used.contains("S\(k)") { k += 1 }
    return "S\(k)"
  }

  /// Adds a divider at `positionMs`, splitting the enclosing section into two contiguous sections.
  /// - When `sections` is empty, partitions `[0, durationMs]` into `S1 [0, positionMs]`
  ///   (`defaultPreset`) and `S2 [positionMs, durationMs]` (`newSectionPreset`).
  /// - Otherwise splits the containing section `[secStart, secEnd]` into `[secStart, positionMs]`
  ///   (preserving its label, preset, and mix settings) and a new right-hand section
  ///   `[positionMs, secEnd]` (`newSectionPreset`). Returns the newly created right-hand section,
  ///   or `nil` when splitting at `positionMs` is invalid.
  @discardableResult
  public mutating func splitSection(
    atMs positionMs: Int64,
    durationMs: Int64,
    defaultPreset: TonePreset,
    newSectionPreset: TonePreset,
    minSpanMs: Int64 = SongToneArrangement.minSplitSectionSpanMs
  ) -> SongToneSection? {
    sections.sort { $0.startMs < $1.startMs }
    guard
      Self.canSplit(
        sections: sections, atMs: positionMs, durationMs: durationMs, minSpanMs: minSpanMs)
    else { return nil }

    if sections.isEmpty {
      let left = SongToneSection(
        label: "S1",
        startMs: 0,
        endMs: positionMs,
        presetID: defaultPreset.id,
        presetName: defaultPreset.name
      )
      let right = SongToneSection(
        label: "S2",
        startMs: positionMs,
        endMs: durationMs,
        presetID: newSectionPreset.id,
        presetName: newSectionPreset.name
      )
      sections = [left, right]
      updatedAt = Date()
      return right
    }

    let interval = Self.enclosingInterval(in: sections, atMs: positionMs, durationMs: durationMs)
    if let idx = interval.sectionIndex {
      let original = sections[idx]
      sections[idx].endMs = positionMs
      let rightLabel = Self.nextAutoSectionLabel(existing: sections)
      let right = SongToneSection(
        label: rightLabel,
        startMs: positionMs,
        endMs: interval.end,
        presetID: newSectionPreset.id,
        presetName: newSectionPreset.name,
        levelOffsetDb: original.levelOffsetDb,
        pan: original.pan,
        muteTail: original.muteTail
      )
      sections.insert(right, at: idx + 1)
      sections.sort { $0.startMs < $1.startMs }
      updatedAt = Date()
      return right
    }

    // Legacy arrangement with a gap containing `positionMs`: fill the gap with two contiguous
    // halves.
    let leftLabel = Self.nextAutoSectionLabel(existing: sections)
    let left = SongToneSection(
      label: leftLabel,
      startMs: interval.start,
      endMs: positionMs,
      presetID: defaultPreset.id,
      presetName: defaultPreset.name
    )
    sections.append(left)
    let rightLabel = Self.nextAutoSectionLabel(existing: sections)
    let right = SongToneSection(
      label: rightLabel,
      startMs: positionMs,
      endMs: interval.end,
      presetID: newSectionPreset.id,
      presetName: newSectionPreset.name
    )
    sections.append(right)
    sections.sort { $0.startMs < $1.startMs }
    updatedAt = Date()
    return right
  }

  /// Removes a section and merges its time range cleanly into its adjacent section so the timeline
  /// remains a contiguous partition (removing the sole remaining section leaves `sections` empty).
  @discardableResult
  public mutating func removeSectionAndMerge(id: String) -> Bool {
    sections.sort { $0.startMs < $1.startMs }
    guard let idx = sections.firstIndex(where: { $0.id == id }) else { return false }
    if sections.count <= 1 {
      sections.remove(at: idx)
      updatedAt = Date()
      return true
    }
    let removed = sections.remove(at: idx)
    if idx > 0 {
      if removed.endMs > removed.startMs {
        sections[idx - 1].endMs = max(sections[idx - 1].endMs, removed.endMs)
      } else {
        sections[idx - 1].endMs = sections[idx - 1].startMs
      }
    } else {
      sections[0].startMs = min(sections[0].startMs, removed.startMs)
    }
    updatedAt = Date()
    return true
  }
}

// MARK: - Pure Tone Preset Interchange Schema (`miniplayer.tone.preset.v1`)

public struct PlayTone3000Ref: Codable, Equatable, Hashable, Sendable {
  public var toneID: String?
  public var modelID: String?
  public var name: String?

  enum CodingKeys: String, CodingKey {
    case toneID = "tone_id"
    case modelID = "model_id"
    case name
  }

  public init(toneID: String? = nil, modelID: String? = nil, name: String? = nil) {
    self.toneID = toneID
    self.modelID = modelID
    self.name = name
  }
}

public struct PlayToneAssetRef: Codable, Equatable, Hashable, Sendable {
  public var assetID: String?
  public var fileName: String?
  public var kind: ToneAssetKind?
  public var sha256: String?
  public var tone3000: PlayTone3000Ref?

  enum CodingKeys: String, CodingKey {
    case assetID = "asset_id"
    case fileName = "file_name"
    case kind
    case sha256
    case tone3000
  }

  public init(
    assetID: String? = nil, fileName: String? = nil, kind: ToneAssetKind? = nil,
    sha256: String? = nil, tone3000: PlayTone3000Ref? = nil
  ) {
    self.assetID = assetID
    self.fileName = fileName
    self.kind = kind
    self.sha256 = sha256
    self.tone3000 = tone3000
  }
}

public struct PlayToneEmbeddedAsset: Codable, Equatable, Sendable {
  public var assetID: String?
  public var fileName: String
  public var kind: ToneAssetKind
  public var name: String?
  public var author: String?
  public var architecture: String?
  public var encoding: String?
  public var dataBase64: String

  enum CodingKeys: String, CodingKey {
    case assetID = "asset_id"
    case fileName = "file_name"
    case kind
    case name
    case author
    case architecture
    case encoding
    case dataBase64 = "data_base64"
  }

  public init(
    assetID: String? = nil, fileName: String, kind: ToneAssetKind, name: String? = nil,
    author: String? = nil, architecture: String? = nil, encoding: String? = "base64",
    dataBase64: String
  ) {
    self.assetID = assetID
    self.fileName = fileName
    self.kind = kind
    self.name = name
    self.author = author
    self.architecture = architecture
    self.encoding = encoding
    self.dataBase64 = dataBase64
  }
}

public struct PlayToneLocalizedText: Codable, Equatable, Sendable {
  public var zh: String?
  public var en: String?
  public var ja: String?

  public init(zh: String? = nil, en: String? = nil, ja: String? = nil) {
    self.zh = zh
    self.en = en
    self.ja = ja
  }
}

public struct PlayToneIOHint: Codable, Equatable, Sendable {
  public var interfaceDbu: Float?
  public var calibrateToModel: Bool?
  public var inputGainDb: Float?

  enum CodingKeys: String, CodingKey {
    case interfaceDbu = "interface_dbu"
    case calibrateToModel = "calibrate_to_model"
    case inputGainDb = "input_gain_db"
  }

  public init(interfaceDbu: Float? = nil, calibrateToModel: Bool? = nil, inputGainDb: Float? = nil)
  {
    self.interfaceDbu = interfaceDbu
    self.calibrateToModel = calibrateToModel
    self.inputGainDb = inputGainDb
  }
}

public struct PlayToneGatePayload: Codable, Equatable, Sendable {
  public var enabled: Bool?
  public var thresholdDb: Float?
  public var releaseMs: Float?

  enum CodingKeys: String, CodingKey {
    case enabled
    case thresholdDb = "threshold_db"
    case releaseMs = "release_ms"
  }
}

public struct PlayToneDrivePayload: Codable, Equatable, Sendable {
  public var enabled: Bool?
  public var mode: String?
  public var amount: Float?
  public var tone: Float?
  public var levelDb: Float?
  public var pedalNamInputDb: Float?
  public var pedalNamMix: Float?
  public var pedalNamTone: Float?
  public var pedalAsset: PlayToneAssetRef?

  enum CodingKeys: String, CodingKey {
    case enabled
    case mode
    case amount
    case tone
    case levelDb = "level_db"
    case pedalNamInputDb = "pedal_nam_input_db"
    case pedalNamMix = "pedal_nam_mix"
    case pedalNamTone = "pedal_nam_tone"
    case pedalAsset = "pedal_asset"
  }
}

public struct PlayToneAmpPayload: Codable, Equatable, Sendable {
  public var enabled: Bool?
  public var inputTrimDb: Float?
  public var outputDb: Float?
  public var slimRatio: Float?
  public var asset: PlayToneAssetRef?

  enum CodingKeys: String, CodingKey {
    case enabled
    case inputTrimDb = "input_trim_db"
    case outputDb = "output_db"
    case slimRatio = "slim_ratio"
    case asset
  }
}

public struct PlayToneCabPayload: Codable, Equatable, Sendable {
  public var enabled: Bool?
  public var hpfHz: Float?
  public var lpfHz: Float?
  public var steepLpf48Db: Bool?
  public var levelDb: Float?
  public var asset: PlayToneAssetRef?

  enum CodingKeys: String, CodingKey {
    case enabled
    case hpfHz = "hpf_hz"
    case lpfHz = "lpf_hz"
    case steepLpf48Db = "steep_lpf_48db"
    case levelDb = "level_db"
    case asset
  }
}

public struct PlayToneEQPayload: Codable, Equatable, Sendable {
  public var enabled: Bool?
  public var bassDb: Float?
  public var midDb: Float?
  public var trebleDb: Float?
  public var presenceDb: Float?

  enum CodingKeys: String, CodingKey {
    case enabled
    case bassDb = "bass_db"
    case midDb = "mid_db"
    case trebleDb = "treble_db"
    case presenceDb = "presence_db"
  }
}

public struct PlayToneCompPayload: Codable, Equatable, Sendable {
  public var enabled: Bool?
  public var thresholdDb: Float?
  public var ratio: Float?

  enum CodingKeys: String, CodingKey {
    case enabled
    case thresholdDb = "threshold_db"
    case ratio
  }
}

public struct PlayToneDelayPayload: Codable, Equatable, Sendable {
  public var enabled: Bool?
  public var pingPong: Bool?
  public var syncBpm: Bool?
  public var subdivision: String?
  public var timeMs: Float?
  public var feedback: Float?
  public var toneHz: Float?
  public var mix: Float?

  enum CodingKeys: String, CodingKey {
    case enabled
    case pingPong = "ping_pong"
    case syncBpm = "sync_bpm"
    case subdivision
    case timeMs = "time_ms"
    case feedback
    case toneHz = "tone_hz"
    case mix
  }
}

public struct PlayToneReverbPayload: Codable, Equatable, Sendable {
  public var enabled: Bool?
  public var decay: Float?
  public var damping: Float?
  public var mix: Float?
}

public struct PlayToneSpacePayload: Codable, Equatable, Sendable {
  public var enabled: Bool?
  public var delay: PlayToneDelayPayload?
  public var reverb: PlayToneReverbPayload?
}

public struct PlayToneChainPayload: Codable, Equatable, Sendable {
  public var gate: PlayToneGatePayload?
  public var drive: PlayToneDrivePayload?
  public var amp: PlayToneAmpPayload?
  public var cab: PlayToneCabPayload?
  public var eq: PlayToneEQPayload?
  public var comp: PlayToneCompPayload?
  public var space: PlayToneSpacePayload?
}

/// Strictly tone-only preset entry in a `.playtone.json` document (no song timestamps).
public struct PlayTonePresetPayload: Codable, Equatable, Sendable {
  public var id: String?
  public var name: String
  public var category: String?
  public var description: PlayToneLocalizedText?
  public var ioHint: PlayToneIOHint?
  public var chain: PlayToneChainPayload

  enum CodingKeys: String, CodingKey {
    case id
    case name
    case category
    case description
    case ioHint = "io_hint"
    case chain
  }
}

public struct PlayTonePresetDocument: Codable, Equatable, Sendable {
  public static let schemaV1 = "miniplayer.tone.preset.v1"

  public var schema: String
  public var exportedAt: String?
  public var sourceApp: String?
  public var presets: [PlayTonePresetPayload]
  public var embeddedAssets: [PlayToneEmbeddedAsset]?

  enum CodingKeys: String, CodingKey {
    case schema
    case exportedAt = "exported_at"
    case sourceApp = "source_app"
    case presets
    case embeddedAssets = "embedded_assets"
  }

  public init(
    schema: String = PlayTonePresetDocument.schemaV1,
    exportedAt: String? = ISO8601DateFormatter().string(from: Date()),
    sourceApp: String? = "Play-iOS/\(AppInfo.version)",
    presets: [PlayTonePresetPayload],
    embeddedAssets: [PlayToneEmbeddedAsset]? = nil
  ) {
    self.schema = schema
    self.exportedAt = exportedAt
    self.sourceApp = sourceApp
    self.presets = presets
    self.embeddedAssets = embeddedAssets
  }
}

/// Top-level `.playarr.json` document (`schema: "miniplayer.tone.arrangement.v1"`).
public struct PlayToneArrangementDocument: Codable, Equatable, Sendable {
  public static let schemaV1 = "miniplayer.tone.arrangement.v1"

  public var schema: String
  public var exportedAt: String?
  public var sourceApp: String?
  public var arrangements: [SongToneArrangement]

  enum CodingKeys: String, CodingKey {
    case schema
    case exportedAt = "exported_at"
    case sourceApp = "source_app"
    case arrangements
  }

  public init(
    schema: String = PlayToneArrangementDocument.schemaV1,
    exportedAt: String? = ISO8601DateFormatter().string(from: Date()),
    sourceApp: String? = "Play-iOS/\(AppInfo.version)",
    arrangements: [SongToneArrangement]
  ) {
    self.schema = schema
    self.exportedAt = exportedAt
    self.sourceApp = sourceApp
    self.arrangements = arrangements
  }
}

// MARK: - Interchange Codec & 4-Tier Asset Resolver

public enum PlayToneImportConflictPolicy: Sendable {
  case overwriteCustom
  case keepBoth
}

public struct PlayToneImportReport: Equatable, Sendable {
  public var importedPresets: [TonePreset]
  public var importedAssetsCount: Int
  public var unresolvedTone3000Refs: [PlayTone3000Ref]
}

public struct PlayArrangementImportReport: Equatable, Sendable {
  public var importedArrangements: [SongToneArrangement]
  public var unmatchedTrackTitles: [String]
}

public enum ToneInterchangeError: Error, LocalizedError, Equatable {
  case unsupportedSchema(String)
  case emptyPayload
  case invalidEmbeddedAsset(String)

  public var errorDescription: String? {
    switch self {
    case .unsupportedSchema(let s): return "Unsupported schema: \(s)"
    case .emptyPayload: return "File contains no presets or arrangements."
    case .invalidEmbeddedAsset(let msg): return "Invalid embedded asset: \(msg)"
    }
  }
}

public enum ToneInterchange {
  private static let maxEmbeddedAssetBytes = 64 * 1024 * 1024
  private static let maxEmbeddedAssetCount = 16
  private static let maxCumulativeEmbeddedBytes = 64 * 1024 * 1024

  // MARK: - Preset Export (Pure Tone Only)

  public static func makePresetDocument(
    presets: [TonePreset],
    store: TonePresetStore,
    embedCustomAssets: Bool = false,
    sourceApp: String = "Play-iOS/\(AppInfo.version)"
  ) -> PlayTonePresetDocument {
    var embeddedMap: [String: PlayToneEmbeddedAsset] = [:]

    func assetRef(for assetID: String?) -> PlayToneAssetRef? {
      guard let assetID, !assetID.isEmpty else { return nil }
      guard let desc = store.asset(id: assetID) else {
        return PlayToneAssetRef(assetID: assetID)
      }
      var fileName: String?
      var t3k: PlayTone3000Ref?
      switch desc.source {
      case .bundled(let relPath):
        fileName = (relPath as NSString).lastPathComponent
      case .cached(let fn, let toneID, let modelID):
        fileName = fn
        if toneID != nil || modelID != nil {
          t3k = PlayTone3000Ref(toneID: toneID, modelID: modelID, name: desc.name)
        }
      case .imported(let fn):
        fileName = fn
      }

      var shaHex: String?
      if case .bundled = desc.source {
        // Built-in assets are bundled deterministically in every Play installation.
      } else if let diskURL = store.resolveFileURL(for: desc),
        let data = try? Data(contentsOf: diskURL), data.count <= maxEmbeddedAssetBytes
      {
        shaHex = sha256Hex(data)
        if embedCustomAssets && embeddedMap[desc.id] == nil {
          embeddedMap[desc.id] = PlayToneEmbeddedAsset(
            assetID: desc.id,
            fileName: fileName ?? "\(desc.id).\(desc.kind == .ir ? "wav" : "nam")",
            kind: desc.kind,
            name: desc.name,
            author: desc.author,
            architecture: desc.architecture,
            encoding: "base64",
            dataBase64: data.base64EncodedString()
          )
        }
      }

      return PlayToneAssetRef(
        assetID: desc.id, fileName: fileName, kind: desc.kind, sha256: shaHex, tone3000: t3k)
    }

    let io = store.ioSettings
    let payloads: [PlayTonePresetPayload] = presets.map { p in
      let descObj: PlayToneLocalizedText? =
        (p.descriptionZh.isEmpty && p.descriptionEn.isEmpty && p.descriptionJa.isEmpty)
        ? nil
        : PlayToneLocalizedText(
          zh: p.descriptionZh.nonBlank, en: p.descriptionEn.nonBlank, ja: p.descriptionJa.nonBlank)

      let chain = PlayToneChainPayload(
        gate: PlayToneGatePayload(
          enabled: p.gateEnabled, thresholdDb: p.gateThresholdDb, releaseMs: p.gateReleaseMs),
        drive: PlayToneDrivePayload(
          enabled: p.driveEnabled,
          mode: encodeDriveMode(p.driveMode),
          amount: p.driveAmount,
          tone: p.driveTone,
          levelDb: p.driveLevelDb,
          pedalNamInputDb: p.pedalNamInputDb,
          pedalNamMix: p.pedalNamMix,
          pedalNamTone: p.pedalNamTone,
          pedalAsset: assetRef(for: p.pedalNamAssetID)
        ),
        amp: PlayToneAmpPayload(
          enabled: p.ampEnabled,
          inputTrimDb: p.ampInputTrimDb,
          outputDb: p.ampOutputDb,
          slimRatio: p.ampSlimRatio,
          asset: assetRef(for: p.ampNamAssetID)
        ),
        cab: PlayToneCabPayload(
          enabled: p.cabEnabled,
          hpfHz: p.cabHpfHz,
          lpfHz: p.cabLpfHz,
          steepLpf48Db: p.cabSteepLpf,
          levelDb: p.cabLevelDb,
          asset: assetRef(for: p.cabIrAssetID)
        ),
        eq: PlayToneEQPayload(
          enabled: p.eqEnabled, bassDb: p.eqBassDb, midDb: p.eqMidDb, trebleDb: p.eqTrebleDb,
          presenceDb: p.eqPresenceDb),
        comp: PlayToneCompPayload(
          enabled: p.compEnabled, thresholdDb: p.compThresholdDb, ratio: p.compRatio),
        space: PlayToneSpacePayload(
          enabled: p.spaceEnabled,
          delay: PlayToneDelayPayload(
            enabled: p.delayEnabled,
            pingPong: p.delayPingPong,
            syncBpm: p.delaySyncBpm,
            subdivision: encodeSubdivision(p.delaySubdivision),
            timeMs: p.delayTimeMs,
            feedback: p.delayFeedback,
            toneHz: p.delayToneHz,
            mix: p.delayMix
          ),
          reverb: PlayToneReverbPayload(
            enabled: p.reverbEnabled, decay: p.reverbDecay, damping: p.reverbDamping,
            mix: p.reverbMix)
        )
      )

      return PlayTonePresetPayload(
        id: p.id.uuidString,
        name: p.name,
        category: encodeCategory(p.category),
        description: descObj,
        ioHint: PlayToneIOHint(
          interfaceDbu: io.interfaceDbu, calibrateToModel: io.calibrateToModel,
          inputGainDb: io.inputGainDb),
        chain: chain
      )
    }

    let embeddedList = embeddedMap.values.sorted { ($0.assetID ?? "") < ($1.assetID ?? "") }
    return PlayTonePresetDocument(
      sourceApp: sourceApp,
      presets: payloads,
      embeddedAssets: embeddedList.isEmpty ? nil : embeddedList
    )
  }

  public static func exportPresetsJSON(
    presets: [TonePreset],
    store: TonePresetStore,
    embedCustomAssets: Bool = false
  ) throws -> Data {
    let doc = makePresetDocument(
      presets: presets, store: store, embedCustomAssets: embedCustomAssets)
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try enc.encode(doc)
  }

  // MARK: - Preset Import (4-Tier AssetRef Resolution)

  public static func importPresetsJSON(
    _ data: Data,
    into store: TonePresetStore,
    conflictPolicy: PlayToneImportConflictPolicy = .keepBoth
  ) throws -> PlayToneImportReport {
    let doc = try JSONDecoder().decode(PlayTonePresetDocument.self, from: data)
    guard doc.schema == PlayTonePresetDocument.schemaV1 else {
      throw ToneInterchangeError.unsupportedSchema(doc.schema)
    }
    guard !doc.presets.isEmpty else { throw ToneInterchangeError.emptyPayload }

    // Validate ALL embedded assets in memory upfront (atomic: zero orphaned files on failure).
    let rawEmbedded = doc.embeddedAssets ?? []
    guard rawEmbedded.count <= maxEmbeddedAssetCount else {
      throw ToneInterchangeError.invalidEmbeddedAsset(
        "Too many embedded assets (max \(maxEmbeddedAssetCount))")
    }
    var validatedEmbedded: [(emb: PlayToneEmbeddedAsset, raw: Data)] = []
    validatedEmbedded.reserveCapacity(rawEmbedded.count)
    var cumulativeBytes = 0
    let maxBase64Chars = (maxEmbeddedAssetBytes * 4) / 3 + 128

    for emb in rawEmbedded {
      let enc = (emb.encoding ?? "base64").lowercased()
      guard enc == "base64" else {
        throw ToneInterchangeError.invalidEmbeddedAsset("Unsupported encoding: \(enc)")
      }
      guard emb.dataBase64.utf8.count <= maxBase64Chars else {
        throw ToneInterchangeError.invalidEmbeddedAsset("Embedded asset too large: \(emb.fileName)")
      }
      guard let raw = Data(base64Encoded: emb.dataBase64, options: .ignoreUnknownCharacters),
        !raw.isEmpty, raw.count <= maxEmbeddedAssetBytes
      else {
        throw ToneInterchangeError.invalidEmbeddedAsset("Bad base64 payload for \(emb.fileName)")
      }
      cumulativeBytes += raw.count
      guard cumulativeBytes <= maxCumulativeEmbeddedBytes else {
        throw ToneInterchangeError.invalidEmbeddedAsset("Total embedded assets exceed 64 MB limit")
      }
      if emb.kind == .ir {
        guard isValidWavHeader(raw) else {
          throw ToneInterchangeError.invalidEmbeddedAsset("Not a RIFF WAVE file: \(emb.fileName)")
        }
      } else {
        guard isValidNamJsonHeader(raw) else {
          throw ToneInterchangeError.invalidEmbeddedAsset("Not a valid NAM JSON: \(emb.fileName)")
        }
      }
      validatedEmbedded.append((emb, raw))
    }

    var importedEmbeddedByOldID: [String: String] = [:]
    var importedEmbeddedByFile: [String: String] = [:]
    var importedAssetsCount = 0

    for item in validatedEmbedded {
      let emb = item.emb
      let desc = try store.saveAssetData(
        item.raw,
        suggestedFileName: emb.fileName,
        name: emb.name ?? (emb.fileName as NSString).deletingPathExtension,
        author: emb.author ?? "PlayTone Import",
        kind: emb.kind,
        architecture: emb.architecture ?? (emb.kind == .ir ? "IR WAV" : "NAM")
      )
      importedAssetsCount += 1
      if let oldID = emb.assetID, !oldID.isEmpty {
        importedEmbeddedByOldID[oldID] = desc.id
      }
      let baseName = (emb.fileName as NSString).lastPathComponent.lowercased()
      importedEmbeddedByFile[baseName] = desc.id
    }

    let allLocal = store.allAssets
    var shaLookup: [String: String]?
    var unresolvedT3K: [PlayTone3000Ref] = []

    func resolveAssetRef(_ ref: PlayToneAssetRef?) -> String? {
      guard let ref else { return nil }
      // Tier 1: Exact asset_id match (local built-in or custom)
      if let aid = ref.assetID?.nonBlank {
        if store.asset(id: aid) != nil { return aid }
        if let mapped = importedEmbeddedByOldID[aid] { return mapped }
      }
      // Tier 2a: file_name case-insensitive match
      if let fn = ref.fileName?.nonBlank?.lowercased() {
        let baseName = (fn as NSString).lastPathComponent
        if let hit = allLocal.first(where: { assetFileName($0).lowercased() == baseName }) {
          return hit.id
        }
        if let mapped = importedEmbeddedByFile[baseName] { return mapped }
      }
      // Tier 2b: SHA-256 content match
      if let wantSha = ref.sha256?.nonBlank?.lowercased() {
        if shaLookup == nil {
          var map: [String: String] = [:]
          for a in allLocal {
            if let u = store.resolveFileURL(for: a), let bytes = try? Data(contentsOf: u) {
              map[sha256Hex(bytes)] = a.id
            }
          }
          shaLookup = map
        }
        if let hitID = shaLookup?[wantSha] { return hitID }
      }
      // Tier 3 already checked via importedEmbeddedByOldID / importedEmbeddedByFile.
      // Tier 4: Preserve TONE3000 reference for deferred download.
      if let t3k = ref.tone3000, t3k.toneID != nil || t3k.modelID != nil {
        unresolvedT3K.append(t3k)
      }
      return nil
    }

    var imported: [TonePreset] = []
    for entry in doc.presets {
      let parsedUUID = entry.id.flatMap(UUID.init(uuidString:))
      let finalID: UUID
      if let parsedUUID {
        if TonePackCatalog.isAnyKnownBuiltInPresetID(parsedUUID) {
          finalID = UUID()
        } else if let existing = store.preset(id: parsedUUID) {
          if existing.isBuiltIn || conflictPolicy == .keepBoth {
            finalID = UUID()
          } else {
            finalID = parsedUUID
          }
        } else {
          finalID = parsedUUID
        }
      } else {
        finalID = UUID()
      }

      let c = entry.chain
      let preset = TonePreset(
        id: finalID,
        name: entry.name.nonBlank ?? "Imported Tone",
        category: decodeCategory(entry.category),
        isBuiltIn: false,
        updatedAt: Date(),
        descriptionZh: entry.description?.zh ?? "",
        descriptionEn: entry.description?.en ?? "",
        descriptionJa: entry.description?.ja ?? "",
        gateEnabled: c.gate?.enabled ?? true,
        gateThresholdDb: clampFloat(c.gate?.thresholdDb ?? -52, -80, -20),
        gateReleaseMs: clampFloat(c.gate?.releaseMs ?? 90, 20, 400),
        driveEnabled: c.drive?.enabled ?? false,
        driveMode: decodeDriveMode(c.drive?.mode),
        driveAmount: clampFloat(c.drive?.amount ?? 0.45, 0, 1),
        driveTone: clampFloat(c.drive?.tone ?? 0.55, 0, 1),
        driveLevelDb: clampFloat(c.drive?.levelDb ?? 0, -12, 12),
        pedalNamAssetID: resolveAssetRef(c.drive?.pedalAsset),
        pedalNamInputDb: clampFloat(c.drive?.pedalNamInputDb ?? 0, -18, 18),
        pedalNamMix: clampFloat(c.drive?.pedalNamMix ?? 1.0, 0, 1),
        pedalNamTone: clampFloat(c.drive?.pedalNamTone ?? 0.5, 0, 1),
        ampEnabled: c.amp?.enabled ?? true,
        ampNamAssetID: resolveAssetRef(c.amp?.asset),
        ampInputTrimDb: clampFloat(c.amp?.inputTrimDb ?? 0, -24, 24),
        ampOutputDb: clampFloat(c.amp?.outputDb ?? 0, -24, 24),
        ampSlimRatio: clampFloat(c.amp?.slimRatio ?? 1.0, 0.25, 1.0),
        cabEnabled: c.cab?.enabled ?? true,
        cabIrAssetID: resolveAssetRef(c.cab?.asset),
        cabHpfHz: clampFloat(c.cab?.hpfHz ?? 85, 20, 250),
        cabLpfHz: clampFloat(c.cab?.lpfHz ?? 8500, 3000, 16000),
        cabSteepLpf: c.cab?.steepLpf48Db ?? false,
        cabLevelDb: clampFloat(c.cab?.levelDb ?? 0, -12, 12),
        eqEnabled: c.eq?.enabled ?? true,
        eqBassDb: clampFloat(c.eq?.bassDb ?? 0, -12, 12),
        eqMidDb: clampFloat(c.eq?.midDb ?? 0, -12, 12),
        eqTrebleDb: clampFloat(c.eq?.trebleDb ?? 0, -12, 12),
        eqPresenceDb: clampFloat(c.eq?.presenceDb ?? 0, -12, 12),
        compEnabled: c.comp?.enabled ?? false,
        compThresholdDb: clampFloat(c.comp?.thresholdDb ?? -18, -36, 0),
        compRatio: clampFloat(c.comp?.ratio ?? 3.0, 1.0, 10.0),
        spaceEnabled: c.space?.enabled ?? true,
        delayEnabled: c.space?.delay?.enabled ?? false,
        delayPingPong: c.space?.delay?.pingPong ?? true,
        delaySyncBpm: c.space?.delay?.syncBpm ?? true,
        delaySubdivision: decodeSubdivision(c.space?.delay?.subdivision),
        delayTimeMs: clampFloat(c.space?.delay?.timeMs ?? 240, 40, 1000),
        delayFeedback: clampFloat(c.space?.delay?.feedback ?? 0.25, 0, 0.85),
        delayToneHz: clampFloat(c.space?.delay?.toneHz ?? 4000, 1200, 10000),
        delayMix: clampFloat(c.space?.delay?.mix ?? 0.14, 0, 0.80),
        reverbEnabled: c.space?.reverb?.enabled ?? true,
        reverbDecay: clampFloat(c.space?.reverb?.decay ?? 0.50, 0.1, 0.92),
        reverbDamping: clampFloat(c.space?.reverb?.damping ?? 0.45, 0.05, 0.95),
        reverbMix: clampFloat(c.space?.reverb?.mix ?? 0.16, 0, 0.80)
      )
      store.savePreset(preset, select: false)
      imported.append(preset)
    }

    return PlayToneImportReport(
      importedPresets: imported,
      importedAssetsCount: importedAssetsCount,
      unresolvedTone3000Refs: unresolvedT3K
    )
  }

  // MARK: - Song Arrangement Export / Import (`.playarr.json`)

  public static func exportArrangementsJSON(
    arrangements: [SongToneArrangement],
    sourceApp: String = "Play-iOS/\(AppInfo.version)"
  ) throws -> Data {
    let doc = PlayToneArrangementDocument(sourceApp: sourceApp, arrangements: arrangements)
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    enc.dateEncodingStrategy = .iso8601
    return try enc.encode(doc)
  }

  public static func importArrangementsJSON(
    _ data: Data,
    into store: TonePresetStore,
    tracks: [Track],
    targetTrackID: String? = nil,
    forceTargetTrack: Bool = false
  ) throws -> PlayArrangementImportReport {
    let dec = JSONDecoder()
    dec.dateDecodingStrategy = .iso8601
    let doc = try dec.decode(PlayToneArrangementDocument.self, from: data)
    guard doc.schema == PlayToneArrangementDocument.schemaV1 else {
      throw ToneInterchangeError.unsupportedSchema(doc.schema)
    }
    guard !doc.arrangements.isEmpty else { throw ToneInterchangeError.emptyPayload }

    let currentPresets = store.presets
    let singleEntry = doc.arrangements.count == 1
    var imported: [SongToneArrangement] = []
    var unmatched: [String] = []

    for var arr in doc.arrangements {
      // Match track: explicit forced single-track target -> exact trackID -> normalized
      // (title, artist) -> fallback to targetTrackID only for single-arrangement files.
      let matchedTrack: Track?
      if forceTargetTrack, singleEntry, let forced = targetTrackID?.nonBlank,
        let t = tracks.first(where: { $0.id == forced })
      {
        matchedTrack = t
      } else if !arr.trackID.isEmpty, let t = tracks.first(where: { $0.id == arr.trackID }) {
        matchedTrack = t
      } else if let byMeta = matchTrackByMetadata(
        title: arr.trackTitle, artist: arr.trackArtist, in: tracks)
      {
        matchedTrack = byMeta
      } else if singleEntry, let fallbackID = targetTrackID?.nonBlank,
        let t = tracks.first(where: { $0.id == fallbackID })
      {
        matchedTrack = t
      } else {
        matchedTrack = nil
      }

      if let matchedTrack {
        arr.trackID = matchedTrack.id
        if arr.trackTitle.isEmpty { arr.trackTitle = matchedTrack.displayTitle }
        if arr.trackArtist.isEmpty { arr.trackArtist = matchedTrack.displayArtist }
      } else if forceTargetTrack, singleEntry, let forced = targetTrackID?.nonBlank {
        arr.trackID = forced
      } else {
        if arr.trackID.isEmpty {
          let slug = StableID.fnv1a64(
            "\(arr.trackTitle.lowercased())|\(arr.trackArtist.lowercased())")
          arr.trackID = "unmatched_\(slug)"
        }
        if !arr.trackTitle.isEmpty { unmatched.append(arr.trackTitle) }
      }

      // Link section presetIDs strictly by the section's own ID/name (NEVER fall back to
      // defaultPreset, so unresolved section presets remain name-linkable once imported later).
      for i in arr.sections.indices {
        let sec = arr.sections[i]
        if let pid = sec.presetID, let hit = currentPresets.first(where: { $0.id == pid }) {
          arr.sections[i].presetID = hit.id
          if arr.sections[i].presetName.isEmpty { arr.sections[i].presetName = hit.name }
        } else {
          let wantName = sec.presetName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
          if !wantName.isEmpty,
            let hit = currentPresets.first(where: {
              $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wantName
            })
          {
            arr.sections[i].presetID = hit.id
          } else {
            arr.sections[i].presetID = nil
          }
        }
      }
      if let defResolved = arr.resolvePreset(for: nil, in: currentPresets) {
        arr.defaultPresetID = defResolved.id
        arr.defaultPresetName = defResolved.name
      }

      arr.sections.sort { $0.startMs < $1.startMs }
      arr.updatedAt = Date()
      store.saveArrangement(arr)
      imported.append(arr)
    }

    return PlayArrangementImportReport(
      importedArrangements: imported,
      unmatchedTrackTitles: unmatched
    )
  }

  /// Auto-detects whether raw JSON data is a `.playtone.json` or `.playarr.json` document.
  public static func detectSchema(in data: Data) -> String? {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let schema = obj["schema"] as? String
    else { return nil }
    return schema
  }

  // MARK: - Helpers

  private static func matchTrackByMetadata(title: String, artist: String, in tracks: [Track])
    -> Track?
  {
    let normTitle = normalizeKey(title)
    guard !normTitle.isEmpty else { return nil }
    let normArtist = normalizeKey(artist)
    if !normArtist.isEmpty,
      let exactBoth = tracks.first(where: {
        normalizeKey($0.displayTitle) == normTitle && normalizeKey($0.displayArtist) == normArtist
      })
    {
      return exactBoth
    }
    return tracks.first(where: { normalizeKey($0.displayTitle) == normTitle })
  }

  private static func normalizeKey(_ s: String) -> String {
    s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  private static func assetFileName(_ asset: ToneAssetDescriptor) -> String {
    switch asset.source {
    case .bundled(let relPath): return (relPath as NSString).lastPathComponent
    case .cached(let fn, _, _), .imported(let fn): return fn
    }
  }

  private static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func isValidWavHeader(_ data: Data) -> Bool {
    guard data.count >= 12 else { return false }
    let bytes = [UInt8](data.prefix(12))
    return bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46  // RIFF
      && bytes[8] == 0x57 && bytes[9] == 0x41 && bytes[10] == 0x56 && bytes[11] == 0x45  // WAVE
  }

  private static func isValidNamJsonHeader(_ data: Data) -> Bool {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return false
    }
    return obj["architecture"] is String && obj["config"] is [String: Any]
  }

  private static func clampFloat(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
    guard v.isFinite else { return lo }
    return min(hi, max(lo, v))
  }

  private static func encodeDriveMode(_ m: ToneDriveMode) -> String {
    switch m {
    case .builtInTS808: return "built_in_ts808"
    case .builtInBD2: return "built_in_bd2"
    case .builtInRAT: return "built_in_rat"
    case .builtInCleanBoost: return "built_in_clean_boost"
    case .pedalNam: return "pedal_nam"
    }
  }

  private static func decodeDriveMode(_ raw: String?) -> ToneDriveMode {
    switch (raw ?? "").lowercased() {
    case "pedal_nam", "pedalnam": return .pedalNam
    case "built_in_bd2", "builtinbd2", "bd2", "bd-2": return .builtInBD2
    case "built_in_rat", "builtinrat", "rat": return .builtInRAT
    case "built_in_clean_boost", "builtincleanboost", "clean_boost": return .builtInCleanBoost
    default: return .builtInTS808
    }
  }

  private static func encodeCategory(_ c: TonePresetCategory) -> String {
    switch c {
    case .jrock: return "jrock"
    case .blues: return "blues"
    case .clean: return "clean"
    case .highGain: return "high_gain"
    case .custom: return "custom"
    }
  }

  private static func decodeCategory(_ raw: String?) -> TonePresetCategory {
    switch (raw ?? "").lowercased() {
    case "jrock", "j-rock": return .jrock
    case "blues": return .blues
    case "clean": return .clean
    case "high_gain", "highgain": return .highGain
    default: return .custom
    }
  }

  private static func encodeSubdivision(_ s: DelaySubdivision) -> String {
    switch s {
    case .quarter: return "quarter"
    case .eighth: return "eighth"
    case .dottedEighth: return "dotted_eighth"
    }
  }

  private static func decodeSubdivision(_ raw: String?) -> DelaySubdivision {
    switch (raw ?? "").lowercased() {
    case "quarter", "1/4": return .quarter
    case "eighth", "1/8": return .eighth
    default: return .dottedEighth
    }
  }
}

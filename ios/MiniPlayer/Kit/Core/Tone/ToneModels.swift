// Core data models for MiniPlayer's NAM Guitar Tone Studio, curated TonePack catalog,
// audio interface calibration presets (Audient iD14, RØDE AI-1, etc.), and TonePreset persistence.

import Foundation

/// Category of a NAM or IR audio asset.
public enum ToneAssetKind: String, Codable, CaseIterable, Sendable, Hashable {
  case amp
  case fullRig
  case pedal
  case ir
}

/// Where a tone model or IR file lives on disk.
public enum ToneAssetSource: Codable, Equatable, Hashable, Sendable {
  case bundled(relativePath: String)
  case cached(fileName: String, toneID: String?, modelID: String?)
  case imported(fileName: String)
}

/// Metadata + localized description for a bundled, cached, or imported NAM/IR asset.
public struct ToneAssetDescriptor: Identifiable, Codable, Equatable, Hashable, Sendable {
  public var id: String
  public var name: String
  public var author: String
  public var kind: ToneAssetKind
  public var architecture: String
  public var source: ToneAssetSource
  public var sampleRate: Double
  public var inputLevelDbu: Double?
  public var tags: [String]
  public var summaryZh: String
  public var summaryEn: String
  public var summaryJa: String
  public var imageFileName: String?
  public var remoteImageURL: String?
  /// Optional Gear Family grouping (e.g. Marshall JCM900 Clean / Edge / Crunch / Lead).
  public var familyID: String?
  public var familyName: String?
  public var stageLabel: String?
  public var stageOrder: Int
  /// Relative output gain compensation (dB) so switching stages within a family stays
  /// volume-matched.
  public var stageGainCompensationDb: Float

  public init(
    id: String, name: String, author: String, kind: ToneAssetKind, architecture: String,
    source: ToneAssetSource, sampleRate: Double = 48_000, inputLevelDbu: Double? = nil,
    tags: [String] = [], summaryZh: String = "", summaryEn: String = "", summaryJa: String = "",
    imageFileName: String? = nil, remoteImageURL: String? = nil,
    familyID: String? = nil, familyName: String? = nil, stageLabel: String? = nil,
    stageOrder: Int = 0, stageGainCompensationDb: Float = 0
  ) {
    self.id = id
    self.name = name
    self.author = author
    self.kind = kind
    self.architecture = architecture
    self.source = source
    self.sampleRate = sampleRate
    self.inputLevelDbu = inputLevelDbu
    self.tags = tags
    self.summaryZh = summaryZh
    self.summaryEn = summaryEn
    self.summaryJa = summaryJa
    self.imageFileName = imageFileName
    self.remoteImageURL = remoteImageURL
    self.familyID = familyID
    self.familyName = familyName
    self.stageLabel = stageLabel
    self.stageOrder = stageOrder
    self.stageGainCompensationDb = stageGainCompensationDb
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    author = (try? c.decodeIfPresent(String.self, forKey: .author)) ?? ""
    kind = try c.decode(ToneAssetKind.self, forKey: .kind)
    architecture = (try? c.decodeIfPresent(String.self, forKey: .architecture)) ?? "NAM"
    source = try c.decode(ToneAssetSource.self, forKey: .source)
    sampleRate = (try? c.decodeIfPresent(Double.self, forKey: .sampleRate)) ?? 48_000
    inputLevelDbu = try? c.decodeIfPresent(Double.self, forKey: .inputLevelDbu)
    tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
    summaryZh = (try? c.decodeIfPresent(String.self, forKey: .summaryZh)) ?? ""
    summaryEn = (try? c.decodeIfPresent(String.self, forKey: .summaryEn)) ?? ""
    summaryJa = (try? c.decodeIfPresent(String.self, forKey: .summaryJa)) ?? ""
    imageFileName = try? c.decodeIfPresent(String.self, forKey: .imageFileName)
    remoteImageURL = try? c.decodeIfPresent(String.self, forKey: .remoteImageURL)
    familyID = try? c.decodeIfPresent(String.self, forKey: .familyID)
    familyName = try? c.decodeIfPresent(String.self, forKey: .familyName)
    stageLabel = try? c.decodeIfPresent(String.self, forKey: .stageLabel)
    stageOrder = (try? c.decodeIfPresent(Int.self, forKey: .stageOrder)) ?? 0
    stageGainCompensationDb =
      (try? c.decodeIfPresent(Float.self, forKey: .stageGainCompensationDb)) ?? 0
  }

  /// Stable family identifier: explicit `familyID`, else `tone3000.<toneID>` for multi-variant
  /// TONE3000 packs, else unique per-asset `id`.
  public var effectiveFamilyID: String {
    if let fid = familyID?.nonBlank { return fid }
    if case .cached(_, let toneID, _) = source, let tid = toneID?.nonBlank {
      return "tone3000.\(tid)"
    }
    return id
  }

  public var displayFamilyName: String {
    familyName?.nonBlank ?? name
  }

  public var displayStageLabel: String {
    if let explicit = stageLabel?.nonBlank { return explicit }
    if let open = name.range(of: "(", options: .backwards),
      let close = name.range(of: ")", options: .backwards),
      open.upperBound < close.lowerBound
    {
      let inner = String(name[open.upperBound..<close.lowerBound]).trimmingCharacters(
        in: .whitespaces)
      if !inner.isEmpty { return inner }
    }
    return name
  }

  public func summary(in language: ResolvedLanguage) -> String {
    switch language {
    case .zh: return summaryZh.nonBlank ?? summaryEn
    case .en: return summaryEn.nonBlank ?? summaryZh
    case .ja: return summaryJa.nonBlank ?? summaryEn
    }
  }
}

/// Logical Gear Family collapsing multiple gain/channel captures of the same amp head or pedal into
/// a single browseable card with clickable stage pills.
public struct ToneAssetFamily: Identifiable, Equatable, Hashable, Sendable {
  public var id: String
  public var name: String
  public var author: String
  public var kind: ToneAssetKind
  public var stages: [ToneAssetDescriptor]

  public var representative: ToneAssetDescriptor { stages[0] }
  public var isMultiStage: Bool { stages.count > 1 }

  public static func group(_ assets: [ToneAssetDescriptor]) -> [ToneAssetFamily] {
    var order: [String] = []
    var buckets: [String: [ToneAssetDescriptor]] = [:]
    for asset in assets {
      let slotBucket = (asset.kind == .fullRig) ? ToneAssetKind.amp.rawValue : asset.kind.rawValue
      let key = "\(slotBucket)::\(asset.effectiveFamilyID)"
      if buckets[key] == nil { order.append(key) }
      buckets[key, default: []].append(asset)
    }
    return order.compactMap { key in
      guard let list = buckets[key], !list.isEmpty else { return nil }
      let sorted = list.sorted {
        if $0.stageOrder != $1.stageOrder { return $0.stageOrder < $1.stageOrder }
        return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
      }
      let rep = sorted[0]
      let resolvedName: String = {
        if let explicit = sorted.compactMap({ $0.familyName?.nonBlank }).first {
          return explicit
        }
        if sorted.count > 1, let paren = rep.name.range(of: " (", options: .backwards) {
          let prefix = String(rep.name[..<paren.lowerBound]).trimmingCharacters(in: .whitespaces)
          if !prefix.isEmpty { return prefix }
        }
        return rep.name
      }()
      return ToneAssetFamily(
        id: rep.effectiveFamilyID,
        name: resolvedName,
        author: rep.author,
        kind: rep.kind,
        stages: sorted
      )
    }
  }
}

/// Musical grouping for Tone Presets.
public enum TonePresetCategory: String, Codable, CaseIterable, Sendable, Hashable {
  case jrock
  case blues
  case clean
  case highGain
  case custom
}

/// Multi-mode Drive block setting (Built-in C++ DSP circuits vs TONE3000 Pedal NAM).
public enum ToneDriveMode: String, Codable, CaseIterable, Sendable, Hashable {
  case builtInTS808
  case builtInBD2
  case builtInRAT
  case builtInCleanBoost
  case pedalNam

  public var dspMode: MiniPlayerDriveMode {
    switch self {
    case .builtInTS808: return .builtInTS808
    case .builtInBD2: return .builtInBD2
    case .builtInRAT: return .builtInRAT
    case .builtInCleanBoost: return .builtInCleanBoost
    case .pedalNam: return .pedalNam
    }
  }
}

/// Rhythmic subdivision when Delay syncs to the active track's BPM.
public enum DelaySubdivision: String, Codable, CaseIterable, Sendable, Hashable {
  case quarter
  case eighth
  case dottedEighth

  /// Delay duration in milliseconds for a given BPM.
  public func milliseconds(forBPM bpm: Double) -> Float {
    let safeBpm = max(40.0, min(260.0, bpm))
    let quarterMs = 60_000.0 / safeBpm
    switch self {
    case .quarter: return Float(min(1000.0, max(40.0, quarterMs)))
    case .eighth: return Float(min(1000.0, max(40.0, quarterMs * 0.5)))
    case .dottedEighth: return Float(min(1000.0, max(40.0, quarterMs * 0.75)))
    }
  }

  public var shortLabel: String {
    switch self {
    case .quarter: return "1/4"
    case .eighth: return "1/8"
    case .dottedEighth: return "1/8·"
    }
  }
}

/// Built-in DI audition riff or user recorded dry loop.
public enum ToneAuditionMode: String, Codable, CaseIterable, Sendable, Hashable {
  case liveInput
  case builtInJRock
  case builtInLead
  case builtInBlues
  case builtInClean
  case recordedDI

  public var dspSource: MiniPlayerAuditionSource {
    switch self {
    case .liveInput: return .liveInput
    case .builtInJRock: return .builtInJRock
    case .builtInLead: return .builtInLead
    case .builtInBlues: return .builtInBlues
    case .builtInClean: return .builtInClean
    case .recordedDI: return .recordedDI
    }
  }
}

/// Quick hardware calibration presets for popular USB audio interfaces.
public enum AudioInterfacePreset: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
  case audientID14Mk2
  case audientID14Mk1
  case rodeAI1
  case scarlettGen4
  case custom

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .audientID14Mk2: return "Audient iD14 MKII"
    case .audientID14Mk1: return "Audient iD14 MKI"
    case .rodeAI1: return "RØDE AI-1"
    case .scarlettGen4: return "Focusrite Scarlett 4th Gen"
    case .custom: return "Custom"
    }
  }

  public var defaultChannel: Int {
    switch self {
    case .audientID14Mk2, .audientID14Mk1, .rodeAI1, .custom: return 0  // Ch 1
    case .scarlettGen4: return 1  // Ch 2 (Solo/2i2 Hi-Z)
    }
  }

  public var defaultDbu: Float {
    switch self {
    case .audientID14Mk2: return 10.0
    case .audientID14Mk1: return 9.0
    case .rodeAI1: return 12.0
    case .scarlettGen4: return 12.5
    case .custom: return 12.0
    }
  }

  public func hint(in language: ResolvedLanguage) -> String {
    switch self {
    case .audientID14Mk2:
      switch language {
      case .zh: return "接入前面板 JFET D.I. 孔（Ch 1），物理 Gain 旋钮归零，满幅 +10.0 dBu。"
      case .en: return "Plug into front JFET D.I. (Ch 1) with hardware gain at 0 (+10.0 dBu max)."
      case .ja: return "前面 JFET D.I.（Ch 1）に接続し、ゲインを最小（+10.0 dBu）に設定。"
      }
    case .audientID14Mk1:
      switch language {
      case .zh: return "接入前面板 JFET D.I. 孔（Ch 1），物理 Gain 旋钮归零，满幅 +9.0 dBu。"
      case .en: return "Plug into front JFET D.I. (Ch 1) with hardware gain at 0 (+9.0 dBu max)."
      case .ja: return "前面 JFET D.I.（Ch 1）に接続し、ゲインを最小（+9.0 dBu）に設定。"
      }
    case .rodeAI1:
      switch language {
      case .zh: return "接入前面板 6.35mm 乐器口（Ch 1），物理 Gain 旋钮归零，满幅 +12.0 dBu。"
      case .en:
        return "Plug into front 1/4\" instrument input (Ch 1) with gain at 0 (+12.0 dBu max)."
      case .ja: return "前面 6.35mm 楽器入力（Ch 1）に接続し、ゲイン最小（+12.0 dBu）。"
      }
    case .scarlettGen4:
      switch language {
      case .zh: return "开启 Inst 高阻模式（Ch 2），物理 Gain 归零，满幅 +12.5 dBu。"
      case .en: return "Enable Inst Hi-Z (Ch 2) with hardware gain at 0 (+12.5 dBu max)."
      case .ja: return "Inst モード（Ch 2）をオン、ゲイン最小（+12.5 dBu）。"
      }
    case .custom:
      switch language {
      case .zh: return "手动选择声卡乐器通道与 0 dBFS 对应 dBu 标定值。"
      case .en: return "Manually pick your interface channel and 0 dBFS dBu calibration."
      case .ja: return "入力チャンネルと 0 dBFS の dBu 校正値を手動設定します。"
      }
    }
  }
}

/// Complete, editable, persistable guitar rig preset.
public struct TonePreset: Identifiable, Codable, Equatable, Hashable, Sendable {
  public var id: UUID
  public var name: String
  public var category: TonePresetCategory
  public var isBuiltIn: Bool
  public var updatedAt: Date

  public var descriptionZh: String
  public var descriptionEn: String
  public var descriptionJa: String

  // Gate
  public var gateEnabled: Bool
  public var gateThresholdDb: Float
  public var gateReleaseMs: Float

  // Drive (Multi-mode: Built-in TS808/BD-2/RAT/Boost or Pedal NAM)
  public var driveEnabled: Bool
  public var driveMode: ToneDriveMode
  public var driveAmount: Float
  public var driveTone: Float
  public var driveLevelDb: Float
  public var pedalNamAssetID: String?
  public var pedalNamInputDb: Float
  public var pedalNamMix: Float
  public var pedalNamTone: Float

  // Amp (NAM)
  public var ampEnabled: Bool
  public var ampNamAssetID: String?
  public var ampInputTrimDb: Float
  public var ampOutputDb: Float
  public var ampSlimRatio: Float

  // IR Cabinet
  public var cabEnabled: Bool
  public var cabIrAssetID: String?
  public var cabHpfHz: Float
  public var cabLpfHz: Float
  public var cabSteepLpf: Bool
  public var cabLevelDb: Float

  // Post-Comp & 4-Band EQ
  public var eqEnabled: Bool
  public var eqBassDb: Float
  public var eqMidDb: Float
  public var eqTrebleDb: Float
  public var eqPresenceDb: Float
  public var compEnabled: Bool
  public var compThresholdDb: Float
  public var compRatio: Float

  // Space (Delay + Reverb)
  public var spaceEnabled: Bool
  public var delayEnabled: Bool
  public var delayPingPong: Bool
  public var delaySyncBpm: Bool
  public var delaySubdivision: DelaySubdivision
  public var delayTimeMs: Float
  public var delayFeedback: Float
  public var delayToneHz: Float
  public var delayMix: Float
  public var reverbEnabled: Bool
  public var reverbDecay: Float
  public var reverbDamping: Float
  public var reverbMix: Float

  public init(
    id: UUID = UUID(),
    name: String,
    category: TonePresetCategory = .custom,
    isBuiltIn: Bool = false,
    updatedAt: Date = Date(),
    descriptionZh: String = "",
    descriptionEn: String = "",
    descriptionJa: String = "",
    gateEnabled: Bool = true,
    gateThresholdDb: Float = -52,
    gateReleaseMs: Float = 90,
    driveEnabled: Bool = false,
    driveMode: ToneDriveMode = .builtInTS808,
    driveAmount: Float = 0.45,
    driveTone: Float = 0.55,
    driveLevelDb: Float = 0,
    pedalNamAssetID: String? = nil,
    pedalNamInputDb: Float = 0,
    pedalNamMix: Float = 1.0,
    pedalNamTone: Float = 0.5,
    ampEnabled: Bool = true,
    ampNamAssetID: String? = nil,
    ampInputTrimDb: Float = 0,
    ampOutputDb: Float = 0,
    ampSlimRatio: Float = 1.0,
    cabEnabled: Bool = true,
    cabIrAssetID: String? = nil,
    cabHpfHz: Float = 85,
    cabLpfHz: Float = 8500,
    cabSteepLpf: Bool = false,
    cabLevelDb: Float = 0,
    eqEnabled: Bool = true,
    eqBassDb: Float = 0,
    eqMidDb: Float = 0,
    eqTrebleDb: Float = 0,
    eqPresenceDb: Float = 0,
    compEnabled: Bool = false,
    compThresholdDb: Float = -18,
    compRatio: Float = 3.0,
    spaceEnabled: Bool = true,
    delayEnabled: Bool = true,
    delayPingPong: Bool = true,
    delaySyncBpm: Bool = true,
    delaySubdivision: DelaySubdivision = .dottedEighth,
    delayTimeMs: Float = 236.8,
    delayFeedback: Float = 0.30,
    delayToneHz: Float = 4200,
    delayMix: Float = 0.14,
    reverbEnabled: Bool = true,
    reverbDecay: Float = 0.55,
    reverbDamping: Float = 0.45,
    reverbMix: Float = 0.16
  ) {
    self.id = id
    self.name = name
    self.category = category
    self.isBuiltIn = isBuiltIn
    self.updatedAt = updatedAt
    self.descriptionZh = descriptionZh
    self.descriptionEn = descriptionEn
    self.descriptionJa = descriptionJa
    self.gateEnabled = gateEnabled
    self.gateThresholdDb = gateThresholdDb
    self.gateReleaseMs = gateReleaseMs
    self.driveEnabled = driveEnabled
    self.driveMode = driveMode
    self.driveAmount = driveAmount
    self.driveTone = driveTone
    self.driveLevelDb = driveLevelDb
    self.pedalNamAssetID = pedalNamAssetID
    self.pedalNamInputDb = pedalNamInputDb
    self.pedalNamMix = pedalNamMix
    self.pedalNamTone = pedalNamTone
    self.ampEnabled = ampEnabled
    self.ampNamAssetID = ampNamAssetID
    self.ampInputTrimDb = ampInputTrimDb
    self.ampOutputDb = ampOutputDb
    self.ampSlimRatio = ampSlimRatio
    self.cabEnabled = cabEnabled
    self.cabIrAssetID = cabIrAssetID
    self.cabHpfHz = cabHpfHz
    self.cabLpfHz = cabLpfHz
    self.cabSteepLpf = cabSteepLpf
    self.cabLevelDb = cabLevelDb
    self.eqEnabled = eqEnabled
    self.eqBassDb = eqBassDb
    self.eqMidDb = eqMidDb
    self.eqTrebleDb = eqTrebleDb
    self.eqPresenceDb = eqPresenceDb
    self.compEnabled = compEnabled
    self.compThresholdDb = compThresholdDb
    self.compRatio = compRatio
    self.spaceEnabled = spaceEnabled
    self.delayEnabled = delayEnabled
    self.delayPingPong = delayPingPong
    self.delaySyncBpm = delaySyncBpm
    self.delaySubdivision = delaySubdivision
    self.delayTimeMs = delayTimeMs
    self.delayFeedback = delayFeedback
    self.delayToneHz = delayToneHz
    self.delayMix = delayMix
    self.reverbEnabled = reverbEnabled
    self.reverbDecay = reverbDecay
    self.reverbDamping = reverbDamping
    self.reverbMix = reverbMix
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
    name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Tone"
    category = (try? c.decodeIfPresent(TonePresetCategory.self, forKey: .category)) ?? .custom
    isBuiltIn = (try? c.decodeIfPresent(Bool.self, forKey: .isBuiltIn)) ?? false
    updatedAt = (try? c.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? Date()
    descriptionZh = (try? c.decodeIfPresent(String.self, forKey: .descriptionZh)) ?? ""
    descriptionEn = (try? c.decodeIfPresent(String.self, forKey: .descriptionEn)) ?? ""
    descriptionJa = (try? c.decodeIfPresent(String.self, forKey: .descriptionJa)) ?? ""

    gateEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .gateEnabled)) ?? true
    gateThresholdDb = (try? c.decodeIfPresent(Float.self, forKey: .gateThresholdDb)) ?? -52
    gateReleaseMs = (try? c.decodeIfPresent(Float.self, forKey: .gateReleaseMs)) ?? 90

    driveEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .driveEnabled)) ?? false
    driveMode = (try? c.decodeIfPresent(ToneDriveMode.self, forKey: .driveMode)) ?? .builtInTS808
    driveAmount = (try? c.decodeIfPresent(Float.self, forKey: .driveAmount)) ?? 0.45
    driveTone = (try? c.decodeIfPresent(Float.self, forKey: .driveTone)) ?? 0.55
    driveLevelDb = (try? c.decodeIfPresent(Float.self, forKey: .driveLevelDb)) ?? 0
    pedalNamAssetID = try? c.decodeIfPresent(String.self, forKey: .pedalNamAssetID)
    pedalNamInputDb = (try? c.decodeIfPresent(Float.self, forKey: .pedalNamInputDb)) ?? 0
    pedalNamMix = (try? c.decodeIfPresent(Float.self, forKey: .pedalNamMix)) ?? 1.0
    pedalNamTone = (try? c.decodeIfPresent(Float.self, forKey: .pedalNamTone)) ?? 0.5

    ampEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .ampEnabled)) ?? true
    ampNamAssetID = try? c.decodeIfPresent(String.self, forKey: .ampNamAssetID)
    ampInputTrimDb = (try? c.decodeIfPresent(Float.self, forKey: .ampInputTrimDb)) ?? 0
    ampOutputDb = (try? c.decodeIfPresent(Float.self, forKey: .ampOutputDb)) ?? 0
    ampSlimRatio = (try? c.decodeIfPresent(Float.self, forKey: .ampSlimRatio)) ?? 1.0

    cabEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .cabEnabled)) ?? true
    cabIrAssetID = try? c.decodeIfPresent(String.self, forKey: .cabIrAssetID)
    cabHpfHz = (try? c.decodeIfPresent(Float.self, forKey: .cabHpfHz)) ?? 85
    cabLpfHz = (try? c.decodeIfPresent(Float.self, forKey: .cabLpfHz)) ?? 8500
    cabSteepLpf = (try? c.decodeIfPresent(Bool.self, forKey: .cabSteepLpf)) ?? false
    cabLevelDb = (try? c.decodeIfPresent(Float.self, forKey: .cabLevelDb)) ?? 0

    eqEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .eqEnabled)) ?? true
    eqBassDb = (try? c.decodeIfPresent(Float.self, forKey: .eqBassDb)) ?? 0
    eqMidDb = (try? c.decodeIfPresent(Float.self, forKey: .eqMidDb)) ?? 0
    eqTrebleDb = (try? c.decodeIfPresent(Float.self, forKey: .eqTrebleDb)) ?? 0
    eqPresenceDb = (try? c.decodeIfPresent(Float.self, forKey: .eqPresenceDb)) ?? 0
    compEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .compEnabled)) ?? false
    compThresholdDb = (try? c.decodeIfPresent(Float.self, forKey: .compThresholdDb)) ?? -18
    compRatio = (try? c.decodeIfPresent(Float.self, forKey: .compRatio)) ?? 3.0

    spaceEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .spaceEnabled)) ?? true
    delayEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .delayEnabled)) ?? true
    delayPingPong = (try? c.decodeIfPresent(Bool.self, forKey: .delayPingPong)) ?? true
    delaySyncBpm = (try? c.decodeIfPresent(Bool.self, forKey: .delaySyncBpm)) ?? true
    delaySubdivision =
      (try? c.decodeIfPresent(DelaySubdivision.self, forKey: .delaySubdivision)) ?? .dottedEighth
    delayTimeMs = (try? c.decodeIfPresent(Float.self, forKey: .delayTimeMs)) ?? 236.8
    delayFeedback = (try? c.decodeIfPresent(Float.self, forKey: .delayFeedback)) ?? 0.30
    delayToneHz = (try? c.decodeIfPresent(Float.self, forKey: .delayToneHz)) ?? 4200
    delayMix = (try? c.decodeIfPresent(Float.self, forKey: .delayMix)) ?? 0.14
    reverbEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .reverbEnabled)) ?? true
    reverbDecay = (try? c.decodeIfPresent(Float.self, forKey: .reverbDecay)) ?? 0.55
    reverbDamping = (try? c.decodeIfPresent(Float.self, forKey: .reverbDamping)) ?? 0.45
    reverbMix = (try? c.decodeIfPresent(Float.self, forKey: .reverbMix)) ?? 0.16
  }

  public func description(in language: ResolvedLanguage) -> String {
    switch language {
    case .zh: return descriptionZh.nonBlank ?? descriptionEn
    case .en: return descriptionEn.nonBlank ?? descriptionZh
    case .ja: return descriptionJa.nonBlank ?? descriptionEn
    }
  }

  /// Resolves delay time in ms (syncing to track BPM when `delaySyncBpm` is on and BPM is valid).
  public func effectiveDelayMs(trackBPM: Double?) -> Float {
    if delaySyncBpm, let bpm = trackBPM, bpm > 30 {
      return delaySubdivision.milliseconds(forBPM: bpm)
    }
    return delayTimeMs
  }

  /// Builds the low-level C++ parameter snapshot.
  public func toAmpParameters(
    io: ToneIOSettings,
    monitorEnabled: Bool,
    tunerMute: Bool,
    auditionMode: ToneAuditionMode,
    recordDI: Bool,
    trackBPM: Double?,
    sectionLevelOffsetDb: Float = 0,
    sectionPan: Float = 0
  ) -> MiniPlayerAmpParameters {
    let p = MiniPlayerAmpParameters()
    p.monitorEnabled = monitorEnabled
    p.tunerMute = tunerMute
    p.inputChannel = MiniPlayerInputChannelMode(rawValue: io.inputChannel) ?? .channel1
    p.interfaceDbu = io.interfaceDbu
    p.calibrateToModel = io.calibrateToModel
    p.inputGainDb = io.inputGainDb
    p.masterGainLinear = io.guitarMixLevel
    p.auditionSource = auditionMode.dspSource
    p.recordDI = recordDI

    p.gateEnabled = gateEnabled
    p.gateThresholdDb = gateThresholdDb
    p.gateReleaseMs = gateReleaseMs

    p.driveEnabled = driveEnabled
    p.driveMode = driveMode.dspMode
    p.driveAmount = driveAmount
    p.driveTone = driveTone
    p.driveLevelDb = driveLevelDb
    p.pedalNamInputDb = pedalNamInputDb
    p.pedalNamMix = pedalNamMix
    p.pedalNamTone = pedalNamTone

    p.ampEnabled = ampEnabled
    p.ampInputTrimDb = ampInputTrimDb
    p.ampOutputDb = ampOutputDb
    p.ampSlimRatio = ampSlimRatio

    p.cabEnabled = cabEnabled
    p.cabHpfHz = cabHpfHz
    p.cabLpfHz = cabLpfHz
    p.cabSteepLpf = cabSteepLpf
    p.cabLevelDb = cabLevelDb

    p.eqEnabled = eqEnabled
    p.eqBassDb = eqBassDb
    p.eqMidDb = eqMidDb
    p.eqTrebleDb = eqTrebleDb
    p.eqPresenceDb = eqPresenceDb
    p.compEnabled = compEnabled
    p.compThresholdDb = compThresholdDb
    p.compRatio = compRatio

    p.spaceEnabled = spaceEnabled
    p.delayEnabled = delayEnabled
    p.delayPingPong = delayPingPong
    p.delayTimeMs = effectiveDelayMs(trackBPM: trackBPM)
    p.delayFeedback = delayFeedback
    p.delayToneHz = delayToneHz
    p.delayMix = delayMix
    p.reverbEnabled = reverbEnabled
    p.reverbDecay = reverbDecay
    p.reverbDamping = reverbDamping
    p.reverbMix = reverbMix
    p.sectionLevelOffsetDb = sectionLevelOffsetDb
    p.sectionPan = sectionPan
    return p
  }
}

/// Persisted global audio I/O & calibration settings for the guitar rig.
public struct ToneIOSettings: Codable, Equatable, Hashable, Sendable {
  public var interfacePreset: AudioInterfacePreset
  public var inputChannel: Int  // 0 = Ch 1, 1 = Ch 2, 2 = Stereo Sum
  public var interfaceDbu: Float
  public var calibrateToModel: Bool
  public var inputGainDb: Float
  public var bufferFrames: Int  // 32 / 64 / 128 / 256
  public var guitarMixLevel: Float  // 0.0 ... 1.5
  public var backingMixLevel: Float  // 0.0 ... 1.5
  public var allowSpeakerOverride: Bool

  public init(
    interfacePreset: AudioInterfacePreset = .audientID14Mk2,
    inputChannel: Int = 0,
    interfaceDbu: Float = 10.0,
    calibrateToModel: Bool = false,
    inputGainDb: Float = 0.0,
    bufferFrames: Int = 64,
    guitarMixLevel: Float = 1.0,
    backingMixLevel: Float = 0.85,
    allowSpeakerOverride: Bool = false
  ) {
    self.interfacePreset = interfacePreset
    self.inputChannel = inputChannel
    self.interfaceDbu = interfaceDbu
    self.calibrateToModel = calibrateToModel
    self.inputGainDb = inputGainDb
    self.bufferFrames = bufferFrames
    self.guitarMixLevel = guitarMixLevel
    self.backingMixLevel = backingMixLevel
    self.allowSpeakerOverride = allowSpeakerOverride
  }

  public mutating func applyInterfacePreset(_ preset: AudioInterfacePreset) {
    interfacePreset = preset
    if preset != .custom {
      inputChannel = preset.defaultChannel
      interfaceDbu = preset.defaultDbu
    }
  }
}

/// Logarithmic dBFS math for Tone Studio IN / OUT meters (maps -60...0 dBFS onto a 0...1 bar so a
/// typical -30 dBFS guitar DI fills half the meter instead of 3 % of a linear one).
public enum AudioMeterMath {
  /// Bottom of the visible meter range (dBFS).
  public static let minDb: Float = -60.0
  /// Top of the visible meter range (dBFS).
  public static let maxDb: Float = 0.0
  /// Floor value reported for silence.
  public static let silenceDb: Float = -80.0

  /// Converts a linear amplitude to dBFS (`-80` for silence / `linear <= 1e-4`).
  public static func linearToDb(_ linear: Float) -> Float {
    guard linear.isFinite, linear > 1e-4 else { return silenceDb }
    return 20.0 * log10(linear)
  }

  /// Maps a dBFS value onto the 0...1 meter bar (linear in dB over `minDb...maxDb`, clamped).
  public static func normalizedLevel(fromDb db: Float) -> Float {
    guard db.isFinite else { return 0 }
    let t = (db - minDb) / (maxDb - minDb)
    return min(1.0, max(0.0, t))
  }

  /// Maps a linear amplitude onto the 0...1 logarithmic meter bar.
  public static func normalizedLevel(fromLinear linear: Float) -> Float {
    normalizedLevel(fromDb: linearToDb(linear))
  }

  /// Peak-hold ballistics: jumps instantly to louder peaks, otherwise falls by `decayDbPerTick`
  /// (1.5 dB per 30 Hz tick = 45 dB/s, close to IEC PPM fall-back).
  public static func decayedDb(
    currentDb: Float, incomingLinear: Float, decayDbPerTick: Float = 1.5
  ) -> Float {
    let incomingDb = linearToDb(incomingLinear)
    let fallen = max(silenceDb, (currentDb.isFinite ? currentDb : silenceDb) - decayDbPerTick)
    return max(incomingDb, fallen)
  }

  /// Compact readout for the meter side label: `"-∞"` below -59.5 dBFS, else e.g. `"-18"`.
  public static func formatDb(_ db: Float) -> String {
    guard db.isFinite, db >= -59.5 else { return "-∞" }
    let rounded = Int(db.rounded())
    return rounded >= 0 ? "0" : "\(rounded)"
  }
}

/// Musical note formatter for chromatic tuner readout.
public enum TunerNoteFormatter {
  private static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

  public static func noteLabel(midiNote: Int) -> String {
    guard midiNote >= 0, midiNote <= 127 else { return "--" }
    let pitchClass = ((midiNote % 12) + 12) % 12
    let octave = (midiNote / 12) - 1
    return "\(names[pitchClass])\(octave)"
  }
}

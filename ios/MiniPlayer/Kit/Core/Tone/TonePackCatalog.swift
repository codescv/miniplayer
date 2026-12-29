// Curated 100% pure TONE3000 NAM A2 TonePack catalog:
// - 48 Amp Head & Full-Rig NAM A2 captures across 19 iconic Gear Families
// - 16 Drive / Fuzz Pedal NAM A2 captures across 7 Gear Families
// - 12 Studio Cabinet IRs (48 kHz mono PCM24, trimmed <= 250 ms, from TONE3000)
// - 4 MIT-licensed TONE3000 real studio DI audition loops
// - 10 level-matched read-only signature presets (J-Rock Rhythm, J-Rock Clean, Mayer Clean,
//   Mayer Solo, Clapton Cream, Clapton Tweed, SRV Pride & Joy, Jimi Voodoo, Mayer 3-Amp Trio,
//   J-Rock Solo)
//   covering Bocchi the Rock!, MyGO!!!!!, John Mayer, Eric Clapton, SRV, and Jimi Hendrix.

import Foundation

public enum TonePackCatalog {
  // MARK: - Stable Built-In Preset UUIDs (10 Read-Only Curated Presets)

  public static let presetJRockID = UUID(uuidString: "A1000013-4E41-4D00-8001-000000000013")!
  public static let presetJRockCleanID = UUID(uuidString: "A1000010-4E41-4D00-8001-000000000010")!
  public static let presetMayerCleanID = UUID(uuidString: "A1000005-4E41-4D00-8001-000000000005")!
  public static let presetMayerSoloID = UUID(uuidString: "A1000014-4E41-4D00-8001-000000000014")!
  public static let presetClaptonCreamID = UUID(uuidString: "A1000015-4E41-4D00-8001-000000000015")!
  public static let presetClaptonTweedID = UUID(uuidString: "A1000016-4E41-4D00-8001-000000000016")!
  public static let presetSRVPrideAndJoyID = UUID(
    uuidString: "A1000017-4E41-4D00-8001-000000000017")!
  public static let presetJimiVoodooID = UUID(uuidString: "A1000018-4E41-4D00-8001-000000000018")!
  public static let presetMayer3AmpTrioID = UUID(
    uuidString: "A1000019-4E41-4D00-8001-000000000019")!
  public static let presetJRockSoloID = UUID(
    uuidString: "A1000020-4E41-4D00-8001-000000000020")!

  /// Legacy v1.1–v1.3.0 factory preset IDs retired in v1.3.1, mapped to their closest successor for
  /// seamless migration of saved selections, track bindings, and song tone arrangements.
  public static let retiredBuiltInPresetMigrationMap: [UUID: UUID] = [
    UUID(uuidString: "A1000001-4E41-4D00-8001-000000000001")!: presetJRockID,
    UUID(uuidString: "A1000002-4E41-4D00-8001-000000000002")!: presetJRockID,
    UUID(uuidString: "A1000003-4E41-4D00-8001-000000000003")!: presetJRockID,
    UUID(uuidString: "A1000004-4E41-4D00-8001-000000000004")!: presetJRockID,
    UUID(uuidString: "A1000009-4E41-4D00-8001-000000000009")!: presetJRockID,
    UUID(uuidString: "A1000007-4E41-4D00-8001-000000000007")!: presetJRockCleanID,
    UUID(uuidString: "A1000008-4E41-4D00-8001-000000000008")!: presetJRockCleanID,
    UUID(uuidString: "A1000006-4E41-4D00-8001-000000000006")!: presetMayerSoloID,
    UUID(uuidString: "A1000011-4E41-4D00-8001-000000000011")!: presetClaptonTweedID,
    UUID(uuidString: "A1000012-4E41-4D00-8001-000000000012")!: presetMayerSoloID,
  ]

  /// Legacy v1.1–v1.3.3 built-in asset IDs remapped to their pure TONE3000 NAM A2 / IR successors
  /// so user custom presets migrate cleanly across the v1.4.0 pure-A2 TonePack upgrade.
  public static let retiredBuiltInAssetMigrationMap: [String: String] = [
    // Amps
    "builtin.amp.jcm900_cha_g4": "builtin.amp.jcm900_clean",
    "builtin.amp.jcm900_cha_g8": "builtin.amp.jcm900_edge",
    "builtin.amp.jcm900_chb_g12": "builtin.amp.jcm900_crunch",
    "builtin.amp.jcm900_chb_g20": "builtin.amp.jcm900_lead",
    "builtin.amp.crunch_jcm800_2203": "builtin.amp.jcm800_crunch",
    "builtin.amp.clean_dirty_shirley": "builtin.amp.be100_edge",
    "builtin.amp.edge_dirty_shirley_klon": "builtin.amp.be100_edge",
    "builtin.amp.crunch_dirty_shirley_g6": "builtin.amp.be100_crunch",
    "builtin.amp.crunch_dirty_shirley_g8": "builtin.amp.be100_lead",
    "builtin.amp.clean_jvm_gr": "builtin.amp.jvm410_clean",
    "builtin.amp.crunch_jvm_or": "builtin.amp.jvm410_crunch",
    "builtin.amp.higain_jvm_od1": "builtin.amp.jvm410_od1",
    "builtin.amp.higain_jvm_od2_rd": "builtin.amp.jvm410_od2",
    "builtin.amp.clean_jcm2000": "builtin.amp.jcm900_clean",
    "builtin.amp.crunch_jcm2000": "builtin.amp.jcm900_crunch",
    "builtin.amp.lead_jcm2000_g8": "builtin.amp.jcm900_lead",
    "builtin.amp.clean_roland_jc120": "builtin.amp.jc120_clean",
    "builtin.amp.clean_fender_twin_norm": "builtin.amp.twin_norm",
    "builtin.amp.clean_fender_twin_vib": "builtin.amp.twin_vib",
    "builtin.amp.clean_fender_deluxe_reverb": "builtin.amp.deluxe_clean",
    "builtin.amp.edge_dumble_ods": "builtin.amp.dumble_bluesy",
    "builtin.amp.clean_vox_ac15_tb": "builtin.amp.ac30_clean",
    "builtin.amp.clean_vox_ac15_clean": "builtin.amp.ac30_edge",
    "builtin.amp.crunch_vox_ac10_a2": "builtin.amp.ac30_crunch",
    "builtin.amp.higain_evh3_blue": "builtin.amp.evh5153_blue",
    "builtin.amp.higain_evh3_blue_boost": "builtin.amp.evh5153_blue",
    "builtin.amp.higain_evh3_red": "builtin.amp.evh5153_red",
    "builtin.amp.higain_5150_noboost": "builtin.amp.evh5153_blue",
    "builtin.amp.higain_5150_boosted": "builtin.amp.evh5153_red",
    // Pedals
    "builtin.pedal.klon_bb_low": "builtin.pedal.klon_mayer",
    "builtin.pedal.klon_bb_mid": "builtin.pedal.klon_bb_stack",
    "builtin.pedal.klon_bb_high": "builtin.pedal.klon_bb_stack",
    "builtin.pedal.ts_boost": "builtin.pedal.ts9_boost",
    "builtin.pedal.ts_mid": "builtin.pedal.ts9_mid",
    "builtin.pedal.ts9": "builtin.pedal.ts9_mid",
    "builtin.pedal.ts9_driven": "builtin.pedal.ts9_hot",
    "builtin.pedal.klone": "builtin.pedal.klon_mayer",
    "builtin.pedal.klone_max": "builtin.pedal.klon_bb_stack",
    "builtin.pedal.sd1": "builtin.pedal.sd1_boost",
    "builtin.pedal.ds1_g6": "builtin.pedal.ds1_crunch",
    "builtin.pedal.ds1_max": "builtin.pedal.ds1_crunch",
    "builtin.pedal.ep_boost": "builtin.pedal.klon_mayer",
    "builtin.pedal.ep_boost_fat": "builtin.pedal.klon_mayer",
    // IRs
    "builtin.ir.lt_tv_mix7": "builtin.ir.marsh_greenback",
    "builtin.ir.bogren_lead_hair": "builtin.ir.mesa_v30_tf",
    "builtin.ir.ml_best_v30": "builtin.ir.mesa_v30_tf",
    "builtin.ir.mesa_os_57_m160": "builtin.ir.mesa_os_v30",
    "builtin.ir.bogren_rhythm_gates": "builtin.ir.mesa_v30_tf",
    "builtin.ir.brit_greenback": "builtin.ir.marsh_greenback",
    "builtin.ir.fender_deluxe_p12n": "builtin.ir.fender_deluxe_c12na",
    "builtin.ir.fender_tweed_p10n": "builtin.ir.fender_tweed_pro",
    "builtin.ir.vox_ac30_g12": "builtin.ir.vox_ac30_blue",
    "builtin.ir.bogren_clean_telo": "builtin.ir.roland_jc120",
  ]

  public static let builtInPresetIDs: Set<UUID> = [
    presetJRockID,
    presetJRockCleanID,
    presetMayerCleanID,
    presetMayerSoloID,
    presetClaptonCreamID,
    presetClaptonTweedID,
    presetSRVPrideAndJoyID,
    presetJimiVoodooID,
    presetMayer3AmpTrioID,
    presetJRockSoloID,
  ]

  public static func isBuiltInPresetID(_ id: UUID) -> Bool {
    builtInPresetIDs.contains(id)
  }

  public static func isAnyKnownBuiltInPresetID(_ id: UUID) -> Bool {
    builtInPresetIDs.contains(id) || retiredBuiltInPresetMigrationMap[id] != nil
  }

  public static func migratedLegacyPresetID(_ id: UUID) -> UUID? {
    retiredBuiltInPresetMigrationMap[id]
  }

  public static func migratedLegacyAssetID(_ id: String) -> String? {
    retiredBuiltInAssetMigrationMap[id]
  }

  // MARK: - Real Studio DI Audition Loops (MIT Licensed from TONE3000)

  public static func bundledAuditionSampleURL(
    for source: ToneAuditionMode,
    searchBundles: [Bundle] = []
  ) -> URL? {
    let relativePath: String?
    switch source {
    case .builtInJRock: relativePath = "TonePack/di/di_jrock.wav"
    case .builtInLead: relativePath = "TonePack/di/di_lead.wav"
    case .builtInBlues: relativePath = "TonePack/di/di_blues.wav"
    case .builtInClean: relativePath = "TonePack/di/di_clean.wav"
    case .liveInput, .recordedDI: relativePath = nil
    }
    guard let relativePath else { return nil }
    return bundledFileURL(relativePath: relativePath, searchBundles: searchBundles)
  }

  // MARK: - Bundle Resolution

  /// Resolves a bundled TonePack file (`TonePack/nam/...` or `TonePack/ir/...`) from `Bundle.main`
  /// or any loaded framework/test bundle.
  public static func bundledFileURL(relativePath: String, searchBundles: [Bundle] = []) -> URL? {
    var bundles = searchBundles
    bundles.append(.main)
    bundles.append(contentsOf: Bundle.allBundles)
    let clean = relativePath.hasPrefix("/") ? String(relativePath.dropFirst()) : relativePath
    let fileName = (clean as NSString).lastPathComponent
    let ext = (fileName as NSString).pathExtension
    let stem = (fileName as NSString).deletingPathExtension
    let subDir = (clean as NSString).deletingLastPathComponent

    for bundle in bundles {
      if let resRoot = bundle.resourceURL {
        let direct = resRoot.appendingPathComponent(clean)
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
      }
      if let url = bundle.url(forResource: stem, withExtension: ext, subdirectory: subDir) {
        return url
      }
      if let url = bundle.url(forResource: stem, withExtension: ext) {
        return url
      }
    }
    return nil
  }

  // MARK: - Built-in Amp Head NAM A2 Models (39 captures across 15 Gear Families)

  public static let builtInAmps: [ToneAssetDescriptor] = [
    ToneAssetDescriptor(
      id: "builtin.amp.jcm900_clean",
      name: "Marshall JCM900 4100 (Clean)",
      author: "TONE3000 · deathblossomaudio",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jcm900_clean.nam"),
      tags: ["J-Rock", "Bocchi", "Marshall", "NAM A2", "Clean"],
      summaryZh:
        "下北泽 STARRY（孤独摇滚）舞台经典 JCM900 4100 清音档（TONE3000 NAM A2，ESR 0.00017），清脆利落，极适合挂 BD-2 / RAT 单块弹主歌。",
      summaryEn:
        "Shimokitazawa STARRY / Bocchi the Rock! staple JCM900 4100 Clean (TONE3000 NAM A2). Crisp British pedal platform for BD-2 or RAT.",
      summaryJa: "下北沢 STARRY（ぼっち・ざ・ろっく！）定番 JCM900 4100 クリーン（NAM A2）。BD-2 や RAT との相性抜群。",
      familyID: "builtin.family.jcm900",
      familyName: "Marshall JCM900 4100",
      stageLabel: "Clean",
      stageOrder: 0,
      stageGainCompensationDb: -1.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jcm900_edge",
      name: "Marshall JCM900 4100 (Edge)",
      author: "TONE3000 · deathblossomaudio",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jcm900_edge.nam"),
      tags: ["J-Rock", "Bocchi", "Marshall", "NAM A2", "Edge"],
      summaryZh: "JCM900 4100 轻推微破档（NAM A2，ESR 0.00078），轻弹通透、扫弦起英式颗粒，配合 BD-2 还原结束乐队导歌推进感。",
      summaryEn:
        "JCM900 4100 Crunch 01 edge-of-breakup (TONE3000 NAM A2). Dynamic British grit that blooms with a BD-2.",
      summaryJa: "JCM900 4100 軽めのクランチ（NAM A2）。ピッキングニュアンスが際立つ J-Rock バッキングに最適。",
      familyID: "builtin.family.jcm900",
      familyName: "Marshall JCM900 4100",
      stageLabel: "Edge",
      stageOrder: 1,
      stageGainCompensationDb: 1.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jcm900_crunch",
      name: "Marshall JCM900 4100 (Crunch)",
      author: "TONE3000 · deathblossomaudio",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jcm900_crunch.nam"),
      tags: ["J-Rock", "Bocchi", "MyGO", "Marshall", "NAM A2", "Crunch"],
      summaryZh:
        "孤独摇滚 / 日摇 Livehouse 核心失真通道！JCM900 4100 Crunch 03（NAM A2，ESR 0.0014），紧凑中高频咆哮，搭 BD-2 / Greenback 极有现场张力。",
      summaryEn:
        "Authentic Japanese livehouse rock crunch (JCM900 4100 Crunch 03, TONE3000 NAM A2). Tight upper-mid Marshall bite for Bocchi / MyGO rhythm.",
      summaryJa: "日本のライブハウス定番 JCM900 4100 クランチ（NAM A2）。抜けの良い中高域で邦ロックのリフに最適。",
      familyID: "builtin.family.jcm900",
      familyName: "Marshall JCM900 4100",
      stageLabel: "Crunch",
      stageOrder: 2,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jcm900_lead",
      name: "Marshall JCM900 4100 (Lead)",
      author: "TONE3000 · deathblossomaudio",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jcm900_lead.nam"),
      tags: ["J-Rock", "Bocchi", "Marshall", "NAM A2", "Lead"],
      summaryZh: "JCM900 4100 高饱和主音档（Rhythm 03，NAM A2，ESR 0.0032），饱满泛音与长延音，轻松驾驭高把位日摇 Solo。",
      summaryEn:
        "Saturated JCM900 4100 lead voicing (TONE3000 NAM A2) with singing harmonics and sustain for J-Rock solos.",
      summaryJa: "飽和感のある JCM900 4100 リード（NAM A2）。豊かな倍音とサステインで激しいギターソロに対応。",
      familyID: "builtin.family.jcm900",
      familyName: "Marshall JCM900 4100",
      stageLabel: "Lead",
      stageOrder: 3,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jcm800_crunch",
      name: "Marshall JCM800 2203 (Crunch)",
      author: "TONE3000 · sarcobe",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jcm800_crunch.nam"),
      tags: ["J-Rock", "Marshall", "NAM A2", "Classic"],
      summaryZh: "经典真实负载箱捕获的 Marshall JCM800 2203 过载档（TONE3000 NAM A2），中频咆哮紧凑有力，硬摇与日摇教科书底座。",
      summaryEn:
        "Real-loadbox Marshall JCM800 2203 Crunch (TONE3000 NAM A2). Indispensable British midrange roar for classic rock and J-Rock.",
      summaryJa: "実ロードボックス収録の王道 JCM800 2203 クランチ（NAM A2）。ロック史の基準となる中域の押し出し。",
      familyID: "builtin.family.jcm800",
      familyName: "Marshall JCM800 2203",
      stageLabel: "Crunch",
      stageOrder: 0,
      stageGainCompensationDb: -1.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jcm800_hot",
      name: "Marshall JCM800 2203 (Hot)",
      author: "TONE3000 · sarcobe",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jcm800_hot.nam"),
      tags: ["J-Rock", "Marshall", "NAM A2", "Lead"],
      summaryZh: "TS 预推版 JCM800 2203 高增益档（NAM A2），低频紧致、泛音凌厉，副歌与主音直接穿出混音。",
      summaryEn:
        "TS-boosted Marshall JCM800 2203 Hi-Gain (TONE3000 NAM A2)—tight lows and searing British lead saturation.",
      summaryJa: "TS ブースト済みの JCM800 2203 ハイゲイン（NAM A2）。タイトな低域でリードが抜けます。",
      familyID: "builtin.family.jcm800",
      familyName: "Marshall JCM800 2203",
      stageLabel: "Hot",
      stageOrder: 1,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jvm410_clean",
      name: "Marshall JVM410H (Clean)",
      author: "TONE3000 · ampspedalspickups",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jvm410_clean.nam"),
      tags: ["Clean", "Marshall", "MyGO", "NAM A2"],
      summaryZh:
        "Marshall JVM410H Clean Orange 原生 NAM A2（ESR 0.00066），现代宽阔清音，与同家族 Crunch / OD 通道切换零违和。",
      summaryEn:
        "Native NAM A2 Marshall JVM410H Clean Orange—open modern Marshall clean that switches seamlessly into Crunch and OD.",
      summaryJa: "ネイティブ NAM A2 の JVM410H クリーン。同シリーズのクランチ／OD との切替が自然です。",
      familyID: "builtin.family.jvm410h",
      familyName: "Marshall JVM410H",
      stageLabel: "Clean",
      stageOrder: 0,
      stageGainCompensationDb: -4.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jvm410_crunch",
      name: "Marshall JVM410H (Crunch)",
      author: "TONE3000 · ampspedalspickups",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jvm410_crunch.nam"),
      tags: ["J-Rock", "MyGO", "Marshall", "NAM A2"],
      summaryZh: "JVM410H Crunch Orange（NAM A2，ESR 0.00092），孤独摇滚 / MyGO 现代日摇中高频咬合颗粒感极佳。",
      summaryEn:
        "JVM410H Crunch Orange (TONE3000 NAM A2)—snappy upper-mid bite tailored for modern anime rock and J-Rock.",
      summaryJa: "現代 J-Rock 定番の JVM410H クランチ Orange（NAM A2）。歯切れの良いバッキングに最適。",
      familyID: "builtin.family.jvm410h",
      familyName: "Marshall JVM410H",
      stageLabel: "Crunch",
      stageOrder: 1,
      stageGainCompensationDb: -1.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jvm410_od1",
      name: "Marshall JVM410H (OD1)",
      author: "TONE3000 · ampspedalspickups",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jvm410_od1.nam"),
      tags: ["J-Rock", "MyGO", "Lead", "NAM A2"],
      summaryZh: "JVM410H OD1 Orange 现代日摇主音通道（NAM A2），顺滑压缩与丰沛泛音，Solo 省力又抓耳。",
      summaryEn:
        "JVM410H OD1 Orange lead channel (TONE3000 NAM A2)—smooth sustain and vocal harmonics that cut through dense mixes.",
      summaryJa: "伸びやかなサステインの JVM410H OD1 Orange（NAM A2）。バンドアンサンブルで抜群に抜けるリード。",
      familyID: "builtin.family.jvm410h",
      familyName: "Marshall JVM410H",
      stageLabel: "OD1",
      stageOrder: 2,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jvm410_od2",
      name: "Marshall JVM410H (OD2)",
      author: "TONE3000 · ampspedalspickups",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jvm410_od2.nam"),
      tags: ["High Gain", "Lead", "Marshall", "NAM A2"],
      summaryZh: "JVM410H OD2 Red 满载高增益通道（NAM A2），厚实现代饱和度，适合重型副歌与速弹主音。",
      summaryEn:
        "JVM410H OD2 Red high-gain voicing (TONE3000 NAM A2)—liquid saturation for heavy choruses and shred leads.",
      summaryJa: "JVM410H 最強ゲインの OD2 Red（NAM A2）。重厚なサビと速弾きリードに対応。",
      familyID: "builtin.family.jvm410h",
      familyName: "Marshall JVM410H",
      stageLabel: "OD2",
      stageOrder: 3,
      stageGainCompensationDb: 0.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.be100_edge",
      name: "Friedman BE-100 (Edge)",
      author: "TONE3000 · deathblossomaudio",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_be100_edge.nam"),
      tags: ["MyGO", "J-Rock", "Boutique", "NAM A2"],
      summaryZh: "精品热改英式 Friedman BE-100 低增益微破档（NAM A2），通透立体、和弦分离度极高，适合 MyGO 前奏与主歌分解。",
      summaryEn:
        "Friedman BE-100 Gain 2 edge-of-breakup (TONE3000 NAM A2)—articulate boutique British chime for J-Rock intros and verses.",
      summaryJa: "ブティック英国系 Friedman BE-100 の軽クランチ（NAM A2）。コード分離が抜群です。",
      familyID: "builtin.family.be100",
      familyName: "Friedman BE-100",
      stageLabel: "Edge",
      stageOrder: 0,
      stageGainCompensationDb: 1.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.be100_crunch",
      name: "Friedman BE-100 (Crunch)",
      author: "TONE3000 · deathblossomaudio",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_be100_crunch.nam"),
      tags: ["MyGO", "J-Rock", "Boutique", "NAM A2"],
      summaryZh: "Friedman BE-100 黄金 Gain 5 节奏档（NAM A2），丝滑中频与紧实冲劲兼备，MyGO / 现代日摇主力箱头。",
      summaryEn:
        "Friedman BE-100 Gain 5 sweet-spot crunch (TONE3000 NAM A2)—creamy boutique British authority for MyGO and modern J-Rock.",
      summaryJa: "BE-100 黄金の Gain 5 クランチ（NAM A2）。滑らかな中域と力強いリズムで現代邦ロックに最適。",
      familyID: "builtin.family.be100",
      familyName: "Friedman BE-100",
      stageLabel: "Crunch",
      stageOrder: 1,
      stageGainCompensationDb: 0.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.be100_lead",
      name: "Friedman BE-100 (Lead)",
      author: "TONE3000 · deathblossomaudio",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_be100_lead.nam"),
      tags: ["MyGO", "J-Rock", "Lead", "NAM A2"],
      summaryZh: "Friedman BE-100 HBE Fat 高增益主音档（NAM A2），浓郁歌唱性中频与饱满延音，高潮 Solo 一气呵成。",
      summaryEn:
        "Friedman BE-100 HBE Fat lead channel (TONE3000 NAM A2)—thick, singing midrange sustain for soaring rock solos.",
      summaryJa: "濃密な HBE Fat リードチャンネル（NAM A2）。歌うような中域でソロが映えます。",
      familyID: "builtin.family.be100",
      familyName: "Friedman BE-100",
      stageLabel: "Lead",
      stageOrder: 2,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jc120_clean",
      name: "Roland JC-120 (Clean)",
      author: "TONE3000 · autoguitarrig",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jc120_clean.nam"),
      tags: ["Clean", "J-Rock", "Bocchi", "MyGO", "NAM A2"],
      summaryZh:
        "日本 Livehouse 绝对标配 Roland JC-120 晶莹清音（TONE3000 NAM A2），零失真极速瞬态，孤独摇滚 / MyGO / 喜多郁代清音首选。",
      summaryEn:
        "Japanese livehouse solid-state clean icon—Roland JC-120 Clean (TONE3000 NAM A2). Crystalline headroom and fast transient snap.",
      summaryJa: "日本のライブハウス絶対定番 Roland JC-120 クリーン（NAM A2）。透明感と速い立ち上がりが魅力。",
      familyID: "builtin.family.jc120",
      familyName: "Roland JC-120 Jazz Chorus",
      stageLabel: "Clean",
      stageOrder: 0,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jc120_bright",
      name: "Roland JC-120 (Bright)",
      author: "TONE3000 · autoguitarrig",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jc120_bright.nam"),
      tags: ["Clean", "J-Rock", "Bright", "NAM A2"],
      summaryZh: "Roland JC-120 开启 Bright 开关档（NAM A2），高频闪烁空气感更突出，适合清音切分扫弦与后摇分解。",
      summaryEn:
        "Roland JC-120 with Bright switch engaged (TONE3000 NAM A2)—extra top-end shimmer for sparkling J-Rock arpeggios.",
      summaryJa: "Bright スイッチオンの JC-120（NAM A2）。煌びやかなアルペジオやカッティングに最適。",
      familyID: "builtin.family.jc120",
      familyName: "Roland JC-120 Jazz Chorus",
      stageLabel: "Bright",
      stageOrder: 1,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.ac30_clean",
      name: "Vox AC30 Top Boost (Clean)",
      author: "TONE3000 · slamminmofo",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_ac30_clean.nam"),
      tags: ["Chime", "MyGO", "Indie", "NAM A2"],
      summaryZh: "Hyper Accuracy+ 捕获的 Vox AC30 Top Boost 清音档（NAM A2），英伦铃铛泛音通透空气感十足。",
      summaryEn:
        "Hyper-Accuracy Vox AC30 Top Boost Clean (TONE3000 NAM A2)—glassy British chime and shimmering open highs.",
      summaryJa: "高精度 Vox AC30 Top Boost クリーン（NAM A2）。英国特有のベルのような高域の煌めき。",
      familyID: "builtin.family.vox_ac30",
      familyName: "Vox AC30 Top Boost",
      stageLabel: "Clean",
      stageOrder: 0,
      stageGainCompensationDb: -1.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.ac30_edge",
      name: "Vox AC30 Top Boost (Edge)",
      author: "TONE3000 · slamminmofo",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_ac30_edge.nam"),
      tags: ["Chime", "MyGO", "Indie", "NAM A2"],
      summaryZh: "Vox AC30 Top Boost 轻推微破档（NAM A2），EL84 电子管自然跳跃颗粒，MyGO / 英伦独立摇滚节奏绝配。",
      summaryEn:
        "Vox AC30 Top Boost pushed edge-of-breakup (TONE3000 NAM A2)—lively EL84 sparkle for indie rock and J-Rock chords.",
      summaryJa: "EL84 管の弾力ある微クランチ（NAM A2）。インディー＆邦ロックのコードバッキングに最適。",
      familyID: "builtin.family.vox_ac30",
      familyName: "Vox AC30 Top Boost",
      stageLabel: "Edge",
      stageOrder: 1,
      stageGainCompensationDb: 1.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.ac30_crunch",
      name: "Vox AC30 Top Boost (Crunch)",
      author: "TONE3000 · slamminmofo",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_ac30_crunch.nam"),
      tags: ["Chime", "Crunch", "Indie", "NAM A2"],
      summaryZh: "Vox AC30 Top Boost 推开过载档（NAM A2），火热紧实的英伦中高频咆哮，弹副歌扫弦极具辨识度。",
      summaryEn:
        "Cranked Vox AC30 Top Boost crunch (TONE3000 NAM A2)—fiery British Class-A grind that slices right through mixes.",
      summaryJa: "ドライブさせた AC30 クランチ（NAM A2）。抜けの良いクラス A 歪みで存在感抜群。",
      familyID: "builtin.family.vox_ac30",
      familyName: "Vox AC30 Top Boost",
      stageLabel: "Crunch",
      stageOrder: 2,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.evh5153_blue",
      name: "EVH 5150 III (Blue)",
      author: "TONE3000 · ampspedalspickups",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_evh5153_blue.nam"),
      tags: ["High Gain", "MyGO", "Modern", "NAM A2"],
      summaryZh: "EVH 5150 III Ivory Blue 通道（TONE3000 9.6 万下载爆款 NAM A2），低频收束极快、颗粒犀利，重型日摇副歌与闷音利器。",
      summaryEn:
        "EVH 5150 III Ivory Blue channel (TONE3000 NAM A2)—razor-tight low end and crisp articulation for heavy rock choruses.",
      summaryJa: "タイトな低域と分離感の EVH 5150 III Blue（NAM A2）。重厚なサビや刻みリフに最適。",
      familyID: "builtin.family.evh5153",
      familyName: "EVH 5150 III",
      stageLabel: "Blue",
      stageOrder: 0,
      stageGainCompensationDb: -1.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.evh5153_red",
      name: "EVH 5150 III (Red)",
      author: "TONE3000 · ampspedalspickups",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_evh5153_red.nam"),
      tags: ["High Gain", "Lead", "Metal", "NAM A2"],
      summaryZh: "EVH 5150 III Ivory Red 极致饱和主音通道（NAM A2），丝滑压缩与无限泛音延音，速弹与金属主音毫不费力。",
      summaryEn:
        "EVH 5150 III Ivory Red channel (TONE3000 NAM A2)—liquid high-gain saturation and effortless shred sustain.",
      summaryJa: "圧倒的なサステインの EVH 5150 III Red（NAM A2）。速弾きソロやメタルリードに最適。",
      familyID: "builtin.family.evh5153",
      familyName: "EVH 5150 III",
      stageLabel: "Red",
      stageOrder: 1,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.tworock_clean",
      name: "Two-Rock Studio (Clean)",
      author: "TONE3000 · danielnguyen",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_tworock_clean.nam"),
      tags: ["John Mayer", "Clean", "Boutique", "NAM A2"],
      summaryZh:
        "John Mayer 御用血统 Two-Rock Studio Signature 清音档（TONE3000 NAM A2），黑脸玻璃感中带着丝绒般宽阔中低频动态。",
      summaryEn:
        "Two-Rock Studio Signature Blackface-voiced Clean (TONE3000 NAM A2)—velvety John Mayer headroom and three-dimensional bloom.",
      summaryJa: "John Mayer 御用達 Two-Rock の極上クリーン（NAM A2）。立体的で艶のあるヘッドルーム。",
      familyID: "builtin.family.tworock",
      familyName: "Two-Rock",
      stageLabel: "Clean",
      stageOrder: 0,
      stageGainCompensationDb: -0.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.tworock_edge",
      name: "Two-Rock Traditional (Edge)",
      author: "TONE3000 · amalgamaudio",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_tworock_edge.nam"),
      tags: ["John Mayer", "Blues", "Boutique", "NAM A2"],
      summaryZh: "Amalgam Audio 捕获的 Two-Rock Traditional Clean 微破档（NAM A2），饱满中频与极其细腻的拨弦动态响应。",
      summaryEn:
        "Two-Rock Traditional Clean edge-of-breakup (Amalgam Audio, TONE3000 NAM A2)—full boutique mids and touch-sensitive bloom.",
      summaryJa: "Two-Rock Traditional Clean の絶妙な微クランチ（NAM A2）。豊かな中域と極上のタッチレスポンス。",
      familyID: "builtin.family.tworock",
      familyName: "Two-Rock",
      stageLabel: "Edge",
      stageOrder: 1,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.dumble_clean",
      name: "Dumble ODS #102 (Clean)",
      author: "TONE3000 · slamminmofo",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_dumble_clean.nam"),
      tags: ["John Mayer", "Blues", "Boutique", "NAM A2"],
      summaryZh:
        "传奇 Robben Ford Dumble ODS #102 清音档（TONE3000 5.6 万下载 NAM A2），温润丰满、极适合前级挂 Klon+Bluesbreaker 推子。",
      summaryEn:
        "Legendary Dumble ODS #102 Clean (TONE3000 NAM A2)—warm, vocal boutique clean built to shine under Klon + Bluesbreaker.",
      summaryJa: "伝説の Dumble ODS #102 クリーン（NAM A2）。温かく立体的なペダル土台に最適。",
      familyID: "builtin.family.dumble_ods",
      familyName: "Dumble ODS #102",
      stageLabel: "Clean",
      stageOrder: 0,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.dumble_bluesy",
      name: "Dumble ODS #102 (Bluesy)",
      author: "TONE3000 · slamminmofo",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_dumble_bluesy.nam"),
      tags: ["John Mayer", "Blues", "Lead", "NAM A2"],
      summaryZh:
        "Dumble ODS #102 黄金蓝调过载档（NAM A2），John Mayer *Gravity* / *Slow Dancing* Solo 灵魂丝绒中频与人声哭腔感。",
      summaryEn:
        "Dumble ODS #102 Bluesy OD (TONE3000 NAM A2)—creamy, vocal sustain tailored for John Mayer Slow Dancing / Gravity solos.",
      summaryJa: "艶やかで歌うような Dumble ODS #102 ブルースドライブ（NAM A2）。John Mayer 風ソロの核。",
      familyID: "builtin.family.dumble_ods",
      familyName: "Dumble ODS #102",
      stageLabel: "Bluesy",
      stageOrder: 1,
      stageGainCompensationDb: 0.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.dumble_lead",
      name: "Dumble ODS #102 (Lead)",
      author: "TONE3000 · slamminmofo",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_dumble_lead.nam"),
      tags: ["John Mayer", "Blues", "Lead", "NAM A2"],
      summaryZh: "Dumble ODS #102 Smooth 主音通道（NAM A2），丝滑圆润长延音、高把位推弦不发毛不刺耳。",
      summaryEn:
        "Dumble ODS #102 Smooth Lead (TONE3000 NAM A2)—liquid boutique overdrive with singing sustain across the upper register.",
      summaryJa: "滑らかで粘りのある Dumble ODS #102 スムースリード（NAM A2）。高音域のチョーキングが絶品。",
      familyID: "builtin.family.dumble_ods",
      familyName: "Dumble ODS #102",
      stageLabel: "Lead",
      stageOrder: 2,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.mayer_trio_3in1",
      name: "John Mayer 3-Amp Trio (3-in-1)",
      author: "TONE3000 · fabiozani",
      kind: .fullRig,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/fullrig_mayer_trio_3in1.nam"),
      tags: ["John Mayer", "3-Amp", "Full Rig", "NAM A2"],
      summaryZh:
        "复刻 John Mayer 招牌三箱并联全链路（纯 NAM A2 Full Rig，内置三箱体无需外挂 IR）：1964 Fender Vibroverb + Dumble Steel String Singer #002 + Two-Rock Signature #83 同时融合，通透立体 3D 声墙！",
      summaryEn:
        "John Mayer 3-in-1 parallel amp rig capture (TONE3000 NAM A2 Full Rig, cab baked in): '64 Fender Vibroverb + Dumble Steel String Singer #002 + Two-Rock Signature #83 fused into one lush 3D soundstage.",
      summaryJa:
        "John Mayer 3アンプ並列サウンド（純 NAM A2 Full Rig／キャビ内蔵）：'64 Vibroverb + Dumble SSS #002 + Two-Rock #83 の立体的な音壁。",
      familyID: "builtin.family.mayer_trio",
      familyName: "John Mayer 3-Amp Trio",
      stageLabel: "3-in-1",
      stageOrder: 0,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.mayer_trio_od",
      name: "John Mayer 3-Amp Trio (OD)",
      author: "TONE3000 · fabiossousa",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_mayer_trio_od.nam"),
      tags: ["John Mayer", "3-Amp", "Blues", "NAM A2"],
      summaryZh:
        "John Mayer 三箱融合过载纯箱头（Vibroverb + Dumble + Two-Rock，纯 NAM A2 Amp，需搭配箱体 IR，切至此档会自动开启箱体），饱满温暖的 Trio 现场蓝调推弦过载。",
      summaryEn:
        "John Mayer 3-amp fused Overdrive amp head (Vibroverb + Dumble + Two-Rock, pure NAM A2 Amp—requires Cab IR, auto-enabled on switch) for warm, singing Trio-era blues drive.",
      summaryJa:
        "Vibroverb + Dumble + Two-Rock 融合オーバードライブ・アンプヘッド（純 NAM A2 Amp／キャビ IR 必須）。温かく粘るリード。",
      familyID: "builtin.family.mayer_trio",
      familyName: "John Mayer 3-Amp Trio",
      stageLabel: "OD",
      stageOrder: 1,
      stageGainCompensationDb: -4.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.mayer_trio_lead",
      name: "John Mayer 3-Amp Trio (Lead)",
      author: "TONE3000 · fabiossousa",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_mayer_trio_lead.nam"),
      tags: ["John Mayer", "3-Amp", "Lead", "NAM A2"],
      summaryZh:
        "John Mayer 三箱融合主音纯箱头（纯 NAM A2 Amp，需搭配箱体 IR，切至此档会自动开启箱体），绵长泛音与紧实人声中频，专为高潮 Solo 推弦打造。",
      summaryEn:
        "John Mayer 3-amp fused Lead amp head (pure NAM A2 Amp—requires Cab IR, auto-enabled on switch) with vocal midrange saturation and singing sustain for climactic solos.",
      summaryJa: "3アンプ融合リード・アンプヘッド（純 NAM A2 Amp／キャビ IR 必須）。艶やかなサスティンと歌う中域。",
      familyID: "builtin.family.mayer_trio",
      familyName: "John Mayer 3-Amp Trio",
      stageLabel: "Lead",
      stageOrder: 2,
      stageGainCompensationDb: -3.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.tworock_sss_clean",
      name: "Two-Rock SSS (Ultimate Clean)",
      author: "TONE3000 · amalgamaudio",
      kind: .fullRig,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/fullrig_tworock_sss_clean.nam"),
      tags: ["John Mayer", "Clean", "Full Rig", "NAM A2"],
      summaryZh:
        "Amalgam Audio 6.9 万下载王牌 Two-Rock SSS 全链路清音（纯 NAM A2 Full Rig，含原厂 Two-Rock 2x12 箱体 R121+M160+U87 拾音），极致动态余量。",
      summaryEn:
        "Amalgam Audio's 69k-download Two-Rock SSS Ultimate Clean (TONE3000 NAM A2 Full Rig with Two-Rock 2x12 R121/M160/U87 mics).",
      summaryJa: "Amalgam Audio 定番 Two-Rock SSS クリーン（NAM A2 Full Rig／2x12 キャビ込み）。",
      familyID: "builtin.family.tworock_sss",
      familyName: "Two-Rock SSS",
      stageLabel: "Clean",
      stageOrder: 0,
      stageGainCompensationDb: 3.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.vibroverb64_clean",
      name: "Fender '64 Vibroverb (Clean)",
      author: "TONE3000 · tonejunkie",
      kind: .fullRig,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/fullrig_vibroverb64_clean.nam"),
      tags: ["John Mayer", "SRV", "Full Rig", "NAM A2"],
      summaryZh:
        "ToneJunkie 实采 1964 Fender Vibroverb AA763 亮清音（纯 NAM A2 Full Rig，含 15 寸 JBL D130F 喇叭），John Mayer / SRV 标志性宽松深沉低频与晶莹高频。",
      summaryEn:
        "1964 Fender Vibroverb AA763 Bright Clean (ToneJunkie, TONE3000 NAM A2 Full Rig with 15\" JBL D130F)—huge, glassy Blackface depth.",
      summaryJa: "1964 年製 Vibroverb AA763 ブライトクリーン（NAM A2 Full Rig／15インチ JBL 込み）。",
      familyID: "builtin.family.vibroverb64",
      familyName: "Fender '64 Vibroverb",
      stageLabel: "Clean",
      stageOrder: 0,
      stageGainCompensationDb: 2.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.vibroverb64_od",
      name: "Fender '64 Vibroverb (OD)",
      author: "TONE3000 · tonejunkie",
      kind: .fullRig,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/fullrig_vibroverb64_od.nam"),
      tags: ["John Mayer", "SRV", "Full Rig", "NAM A2"],
      summaryZh:
        "1964 Fender Vibroverb Vibrato 通道推开微破档（NAM A2 Full Rig，含 15 寸 JBL 喇叭），弹性十足的蓝调颗粒与厚实低音。",
      summaryEn:
        "Driven 1964 Fender Vibroverb Vibrato channel (ToneJunkie, TONE3000 NAM A2 Full Rig with 15\" JBL)—chewy blues breakup.",
      summaryJa: "ドライブさせた '64 Vibroverb Vibrato チャンネル（NAM A2 Full Rig）。太く弾むブルースクランチ。",
      familyID: "builtin.family.vibroverb64",
      familyName: "Fender '64 Vibroverb",
      stageLabel: "OD",
      stageOrder: 1,
      stageGainCompensationDb: -1.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.dumble_sss_clean",
      name: "Dumble SSS (Clean)",
      author: "TONE3000 · wendycabs",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_dumble_sss_clean.nam"),
      tags: ["John Mayer", "SRV", "Boutique", "NAM A2"],
      summaryZh:
        "传奇 Dumble Steel String Singer 箱头清音（TONE3000 NAM A2，ESR 0.00009 超高精度），极高动态余量，推荐搭配 EVM12L 1x12 箱体 IR。",
      summaryEn:
        "Dumble Steel String Singer Clean head (TONE3000 NAM A2, 0.00009 ESR)—massive headroom and punch, ideal with EVM12L 1x12 IR.",
      summaryJa: "伝説の Dumble Steel String Singer クリーン（NAM A2）。EVM12L キャビとの組み合わせが絶品。",
      familyID: "builtin.family.dumble_sss",
      familyName: "Dumble Steel String Singer",
      stageLabel: "Clean",
      stageOrder: 0,
      stageGainCompensationDb: 3.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.dumble_sss_drive1",
      name: "Dumble SSS (Drive 1)",
      author: "TONE3000 · wendycabs",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_dumble_sss_drive1.nam"),
      tags: ["John Mayer", "SRV", "Blues", "NAM A2"],
      summaryZh:
        "Dumble Steel String Singer 一阶推开过载（NAM A2），拨片力度越大颗粒越饱满，单线圈清微破极品。",
      summaryEn:
        "Dumble Steel String Singer Drive 1 (TONE3000 NAM A2)—touch-sensitive edge-of-breakup with muscular low-end authority.",
      summaryJa: "Dumble Steel String Singer ドライブ1（NAM A2）。ピッキングニュアンスが際立つ微クランチ。",
      familyID: "builtin.family.dumble_sss",
      familyName: "Dumble Steel String Singer",
      stageLabel: "Drive 1",
      stageOrder: 1,
      stageGainCompensationDb: -1.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.dumble_sss_drive2",
      name: "Dumble SSS (Drive 2)",
      author: "TONE3000 · wendycabs",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_dumble_sss_drive2.nam"),
      tags: ["John Mayer", "SRV", "Lead", "NAM A2"],
      summaryZh:
        "Dumble Steel String Singer 二阶高动态过载（NAM A2），浑厚立体的现代蓝调主音，不糊不散。",
      summaryEn:
        "Dumble Steel String Singer Drive 2 (TONE3000 NAM A2)—bold, articulate boutique overdrive with effortless sustain.",
      summaryJa: "Dumble Steel String Singer ドライブ2（NAM A2）。芯が崩れない力強いブルースリード。",
      familyID: "builtin.family.dumble_sss",
      familyName: "Dumble Steel String Singer",
      stageLabel: "Drive 2",
      stageOrder: 2,
      stageGainCompensationDb: -3.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.twin_norm",
      name: "Fender Twin Reverb (Normal)",
      author: "TONE3000 · mick8187",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_twin_norm.nam"),
      tags: ["Clean", "John Mayer", "Blues", "NAM A2"],
      summaryZh:
        "真实负载箱捕获的 Blackface 改造 Fender Twin Reverb Normal 通道（TONE3000 NAM A2），温暖厚实的经典美式清音底座。",
      summaryEn:
        "Blackfaced Fender Twin Reverb Normal channel via reactive loadbox (TONE3000 NAM A2)—warm, bold American clean foundation.",
      summaryJa: "ブラックフェイス仕様 Twin Reverb Normal チャンネル（NAM A2）。温かく芯のある王道クリーン。",
      familyID: "builtin.family.fender_twin",
      familyName: "Fender Twin Reverb",
      stageLabel: "Normal",
      stageOrder: 0,
      stageGainCompensationDb: 0.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.twin_vib",
      name: "Fender Twin Reverb (Vibrato)",
      author: "TONE3000 · mick8187",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_twin_vib.nam"),
      tags: ["Clean", "John Mayer", "Blues", "NAM A2"],
      summaryZh: "Fender Twin Reverb Vibrato 通道（TONE3000 NAM A2），标志性黑脸玻璃光泽与高频空气感，John Mayer 清音标配。",
      summaryEn:
        "Blackfaced Fender Twin Reverb Vibrato channel (TONE3000 NAM A2)—shimmering Blackface glass and chime for John Mayer cleans.",
      summaryJa: "煌びやかなブラックフェイス高域を持つ Twin Reverb Vibrato（NAM A2）。John Mayer クリーンの定番。",
      familyID: "builtin.family.fender_twin",
      familyName: "Fender Twin Reverb",
      stageLabel: "Vibrato",
      stageOrder: 1,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.deluxe_clean",
      name: "Fender '65 Deluxe Reverb (Clean)",
      author: "TONE3000 · augctor",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_deluxe_clean.nam"),
      tags: ["Clean", "Blues", "Classic", "NAM A2"],
      summaryZh:
        "1965 Fender Deluxe Reverb 清音档（Hyper Accuracy NAM A2，ESR 0.00058），22W 6V6 电子管甜美弹性，单线圈清音绝配。",
      summaryEn:
        "1965 Fender Deluxe Reverb Clean (Hyper Accuracy NAM A2, ESR 0.00058)—sweet 22W 6V6 sparkle and effortless pedal response.",
      summaryJa: "1965 年製 Deluxe Reverb クリーン（NAM A2，ESR 0.00058）。6V6 管ならではの甘い煌めき。",
      familyID: "builtin.family.fender_deluxe",
      familyName: "Fender '65 Deluxe Reverb",
      stageLabel: "Clean",
      stageOrder: 0,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.deluxe_cranked",
      name: "Fender '65 Deluxe Reverb (Cranked)",
      author: "TONE3000 · augctor",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_deluxe_cranked.nam"),
      tags: ["Blues", "Edge", "Classic", "NAM A2"],
      summaryZh: "1965 Fender Deluxe Reverb 推满过载档（NAM A2，ESR 0.00073），自然压缩与经典复古美式蓝调颗粒感。",
      summaryEn:
        "Cranked 1965 Fender Deluxe Reverb (TONE3000 NAM A2, ESR 0.00073)—organic 6V6 breakup and vintage blues grit.",
      summaryJa: "フルドライブさせた '65 Deluxe Reverb（NAM A2）。心地よい 6V6 管のコンプ感と歪み。",
      familyID: "builtin.family.fender_deluxe",
      familyName: "Fender '65 Deluxe Reverb",
      stageLabel: "Cranked",
      stageOrder: 1,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.super_clean",
      name: "1964 Fender Super Reverb (Clean)",
      author: "TONE3000 · maestrodimusica",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_super_clean.nam"),
      tags: ["SRV", "Blues", "Clean", "NAM A2"],
      summaryZh:
        "原版 1964 Pre-CBS 黑脸 Fender Super Reverb 清音档（TONE3000 NAM A2），通透宽阔，适合 SRV *Lenny* / *Riviera Paradise*。",
      summaryEn:
        "Original 1964 Pre-CBS Blackface Fender Super Reverb Clean (TONE3000 NAM A2)—glossy Texas blues clarity for Lenny and ballad cleans.",
      summaryJa: "オリジナル 1964 年製 Super Reverb クリーン（NAM A2）。SRV のバラード系クリーンに最適。",
      familyID: "builtin.family.fender_super",
      familyName: "Fender '64 Super Reverb",
      stageLabel: "Clean",
      stageOrder: 0,
      stageGainCompensationDb: -0.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.super_pushed",
      name: "1964 Fender Super Reverb (Pushed)",
      author: "TONE3000 · maestrodimusica",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_super_pushed.nam"),
      tags: ["SRV", "Blues", "Texas", "NAM A2"],
      summaryZh:
        "SRV *Pride and Joy* / *Texas Flood* 核心灵魂！1964 Super Reverb Vibrato 通道推至 V6 微破（NAM A2），前面踩 TS9 就是纯正德州蓝调咆哮。",
      summaryEn:
        "Stevie Ray Vaughan Pride & Joy foundation! 1964 Super Reverb Vibrato pushed to Vol 6 (TONE3000 NAM A2)—pair with TS9 for authentic Texas blues bite.",
      summaryJa: "SRV『Pride and Joy』の核！Vol 6 まで押し上げた '64 Super Reverb（NAM A2）。TS9 と組めば王道テキサス・ブルース。",
      familyID: "builtin.family.fender_super",
      familyName: "Fender '64 Super Reverb",
      stageLabel: "Pushed",
      stageOrder: 1,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.super_bright",
      name: "1964 Fender Super Reverb (Bright)",
      author: "TONE3000 · maestrodimusica",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_super_bright.nam"),
      tags: ["SRV", "Blues", "Bright", "NAM A2"],
      summaryZh: "1964 Super Reverb Vibrato Bright 推开档（NAM A2），拨片起音更锋利清脆，适合琴颈单线圈猛扫德州 Shuffle 节奏。",
      summaryEn:
        "1964 Super Reverb Vibrato Bright pushed (TONE3000 NAM A2)—snappy Strat attack built for aggressive Texas blues shuffles.",
      summaryJa: "Bright オンの '64 Super Reverb（NAM A2）。ストラトの力強いシャッフル刻みに抜群のキレ。",
      familyID: "builtin.family.fender_super",
      familyName: "Fender '64 Super Reverb",
      stageLabel: "Bright",
      stageOrder: 2,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.tweed_edge",
      name: "Fender Tweed Deluxe 5E3 (Edge)",
      author: "TONE3000 · orangepeeled",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_tweed_edge.nam"),
      tags: ["Clapton", "Blues", "Tweed", "NAM A2"],
      summaryZh: "经典 5E3 花呢小箱微破档（TONE3000 NAM A2），温暖木质中频与松软电子管弹性，还原 Clapton 后期复古蓝调触感。",
      summaryEn:
        "Vintage 5E3 Tweed Deluxe edge-of-breakup (TONE3000 NAM A2)—woody midrange sag and touch-sensitive blues dynamics.",
      summaryJa: "ビンテージ 5E3 ツイードの微クランチ（NAM A2）。温かく粘りのあるブルースダイナミクス。",
      familyID: "builtin.family.fender_tweed",
      familyName: "Fender Tweed Deluxe 5E3",
      stageLabel: "Edge",
      stageOrder: 0,
      stageGainCompensationDb: -1.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.tweed_crunch",
      name: "Fender Tweed Deluxe 5E3 (Crunch)",
      author: "TONE3000 · amalgamaudio",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_tweed_crunch.nam"),
      tags: ["Clapton", "Blues", "Tweed", "NAM A2"],
      summaryZh:
        "Amalgam Audio 捕获的 1957 Fender Tweed Deluxe 过载档（NAM A2），Eric Clapton *From the Cradle* / *Old Love* 经典花呢嘶吼。",
      summaryEn:
        "1957 Fender Tweed Deluxe Crunch (Amalgam Audio, TONE3000 NAM A2)—raw, singing Tweed breakup for Clapton's Tweed-era blues.",
      summaryJa: "1957 年仕様 Tweed Deluxe クランチ（NAM A2）。Clapton ツイード期ブルースの熱い歪み。",
      familyID: "builtin.family.fender_tweed",
      familyName: "Fender Tweed Deluxe 5E3",
      stageLabel: "Crunch",
      stageOrder: 1,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jtm45_blend",
      name: "Marshall JTM45 (Blend)",
      author: "TONE3000 · fatdracula",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jtm45_blend.nam"),
      tags: ["Clapton", "Blues", "British", "NAM A2"],
      summaryZh: "1966 Marshall JTM45 双通道跳线微破档（TONE3000 NAM A2），兼顾 Normal 暖度与 Treble 光泽，英伦复古蓝调底座。",
      summaryEn:
        "Marshall JTM45 Normal+Treble blended channel (TONE3000 NAM A2)—warm, vocal 1960s British blues platform.",
      summaryJa: "Normal と Treble をブレンドした JTM45（NAM A2）。温かみのある 60 年代ブリティッシュ・ブルース。",
      familyID: "builtin.family.jtm45",
      familyName: "Marshall JTM45",
      stageLabel: "Blend",
      stageOrder: 0,
      stageGainCompensationDb: -1.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.jtm45_crunch",
      name: "Marshall JTM45 (Crunch)",
      author: "TONE3000 · amalgamaudio",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_jtm45_crunch.nam"),
      tags: ["Clapton", "Blues", "British", "NAM A2"],
      summaryZh:
        "Amalgam Audio 1966 Marshall JTM45 过载档（NAM A2），Eric Clapton *Beano* / Cream 时期正统 Bluesbreaker Woman Tone 灵魂！",
      summaryEn:
        "1966 Marshall JTM45 Crunch (Amalgam Audio, TONE3000 NAM A2)—authentic Eric Clapton Beano & Cream Bluesbreaker Woman Tone.",
      summaryJa: "1966 年製 JTM45 クランチ（NAM A2）。Clapton『Beano』＆ Cream 期の王道ウーマントーン。",
      familyID: "builtin.family.jtm45",
      familyName: "Marshall JTM45",
      stageLabel: "Crunch",
      stageOrder: 1,
      stageGainCompensationDb: 0.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.plexi_edge",
      name: "Marshall 1959 Plexi (Edge)",
      author: "TONE3000 · tonecast",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_plexi_edge.nam"),
      tags: ["Hendrix", "Classic", "Marshall", "NAM A2"],
      summaryZh:
        "100W Marshall 1959 Super Lead Plexi 低增益微破档（TONE3000 NAM A2），Jimi Hendrix *Little Wing* / *Wind Cries Mary* 晶莹带颗粒的经典英式清微破。",
      summaryEn:
        "Marshall 1959 Super Lead Plexi Low Gain (TONE3000 NAM A2)—glassy, expressive edge-of-breakup for Hendrix Little Wing cleans.",
      summaryJa: "100W 1959 Plexi のローゲイン（NAM A2）。Hendrix『Little Wing』のような艶やかな微クランチ。",
      familyID: "builtin.family.plexi1959",
      familyName: "Marshall 1959 Super Lead Plexi",
      stageLabel: "Edge",
      stageOrder: 0,
      stageGainCompensationDb: -1.0
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.plexi_driven",
      name: "Marshall 1959 Plexi (Driven)",
      author: "TONE3000 · tonecast",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_plexi_driven.nam"),
      tags: ["Hendrix", "Classic", "Marshall", "NAM A2"],
      summaryZh:
        "Jimi Hendrix *Voodoo Child (Slight Return)* 核心箱头！100W 1959 Super Lead Plexi 推开咆哮档（NAM A2），前级挂 Fuzz Face 瞬间释放迷幻摇滚火力。",
      summaryEn:
        "Jimi Hendrix Voodoo Child foundation! Driven 100W Marshall 1959 Super Lead Plexi (TONE3000 NAM A2)—roaring classic rock authority built for Fuzz Face.",
      summaryJa: "Hendrix『Voodoo Child』の要！ドライブさせた 100W 1959 Plexi（NAM A2）。Fuzz Face との相性抜群。",
      familyID: "builtin.family.plexi1959",
      familyName: "Marshall 1959 Super Lead Plexi",
      stageLabel: "Driven",
      stageOrder: 1,
      stageGainCompensationDb: -1.5
    ),
    ToneAssetDescriptor(
      id: "builtin.amp.plexi_hot",
      name: "Marshall 1959 Plexi (Hot)",
      author: "TONE3000 · tonecast",
      kind: .amp,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/amp_plexi_hot.nam"),
      tags: ["Hendrix", "Classic", "Lead", "NAM A2"],
      summaryZh: "1959 Super Lead Plexi 预推高饱和档（NAM A2），狂野长延音与火热中高频冲劲，适合迷幻摇滚高潮 Solo 与硬摇滚连复段。",
      summaryEn:
        "Boosted Marshall 1959 Super Lead Plexi (TONE3000 NAM A2)—fiery classic rock saturation and singing sustain.",
      summaryJa: "ブースト済みの 1959 Super Lead Plexi（NAM A2）。熱い倍音と伸びやかなクラシックロック・ソロ。",
      familyID: "builtin.family.plexi1959",
      familyName: "Marshall 1959 Super Lead Plexi",
      stageLabel: "Hot",
      stageOrder: 2,
      stageGainCompensationDb: 0.0
    ),
  ]

  // MARK: - Built-in Drive & Fuzz Pedal NAM A2 Models (16 captures across 7 Gear Families)

  public static let builtInPedals: [ToneAssetDescriptor] = [
    ToneAssetDescriptor(
      id: "builtin.pedal.bd2_edge",
      name: "Boss BD-2 Blues Driver (Edge)",
      author: "TONE3000 · maestrodimusica",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_bd2_edge.nam"),
      tags: ["Bocchi", "J-Rock", "Blues", "NAM A2"],
      summaryZh: "《孤独摇滚》后藤一里招牌单块！Boss BD-2 低中增益档（TONE3000 NAM A2，ESR 0.00021），清脆颗粒咬合感推 JCM900 绝配。",
      summaryEn:
        "Bocchi the Rock! signature pedal—Boss BD-2 Blues Driver Gain 10:30 (TONE3000 NAM A2, ESR 0.00021). Crisp, dynamic grit into Marshall amps.",
      summaryJa: "ぼっち・ざ・ろっく！定番 Boss BD-2（NAM A2，ESR 0.00021）。JCM900 を押すのに最適な歯切れ。",
      familyID: "builtin.family.bd2",
      familyName: "Boss BD-2 Blues Driver",
      stageLabel: "Edge",
      stageOrder: 0,
      stageGainCompensationDb: 4.0
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.bd2_crunch",
      name: "Boss BD-2 Blues Driver (Crunch)",
      author: "TONE3000 · maestrodimusica",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_bd2_crunch.nam"),
      tags: ["Bocchi", "J-Rock", "Crunch", "NAM A2"],
      summaryZh: "Boss BD-2 12 点过载档（NAM A2，ESR 0.00046），沙砾感十足的日系独立与吉他摇滚过载。",
      summaryEn:
        "Boss BD-2 Blues Driver Gain Noon (TONE3000 NAM A2, ESR 0.00046)—sparkling, gritty Japanese guitar-rock overdrive.",
      summaryJa: "ゲイン 12 時の Boss BD-2（NAM A2）。ジャキッとした邦ロック王道の歪み。",
      familyID: "builtin.family.bd2",
      familyName: "Boss BD-2 Blues Driver",
      stageLabel: "Crunch",
      stageOrder: 1,
      stageGainCompensationDb: -1.0
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.rat_crunch",
      name: "ProCo RAT 2 (Crunch)",
      author: "TONE3000 · gloo",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_rat_crunch.nam"),
      tags: ["Bocchi", "J-Rock", "Distortion", "NAM A2"],
      summaryZh: "《孤独摇滚》Solo 失真灵魂 ProCo RAT 2 节奏档（TONE3000 NAM A2），硬朗中频咬合、切音犀利。",
      summaryEn:
        "ProCo RAT 2 Crunch setting (TONE3000 NAM A2)—punchy LM308-style midrange grind for indie and J-Rock riffs.",
      summaryJa: "ぼっち定番 ProCo RAT 2 クランチ（NAM A2）。エッジの効いた中域の押し出し。",
      familyID: "builtin.family.rat2",
      familyName: "ProCo RAT 2",
      stageLabel: "Crunch",
      stageOrder: 0,
      stageGainCompensationDb: 12.0
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.rat_solo",
      name: "ProCo RAT 2 (Solo)",
      author: "TONE3000 · gloo",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_rat_solo.nam"),
      tags: ["Bocchi", "J-Rock", "Lead", "NAM A2"],
      summaryZh: "ProCo RAT 2 高增益 Solo 档（NAM A2），浓郁锯齿泛音与长延音，把 JCM900 / JC-120 一秒推入热血主音。",
      summaryEn:
        "ProCo RAT 2 Solo distortion (TONE3000 NAM A2)—saturated harmonic bite and singing sustain for fiery J-Rock leads.",
      summaryJa: "ProCo RAT 2 ソロ設定（NAM A2）。濃密な倍音でギターソロを一気に前に出します。",
      familyID: "builtin.family.rat2",
      familyName: "ProCo RAT 2",
      stageLabel: "Solo",
      stageOrder: 1,
      stageGainCompensationDb: 5.5
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.ts9_boost",
      name: "Ibanez TS9 (Clean Boost)",
      author: "TONE3000 · madhatteramplab",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_ts9_boost.nam"),
      tags: ["Boost", "J-Rock", "Tight", "NAM A2"],
      summaryZh: "Ibanez TS9 经典 Drive 0 / Level 满推子档（TONE3000 10.4 万下载 NAM A2），切除浑浊低频、收紧高增益箱头闷音。",
      summaryEn:
        "Ibanez TS9 'Drive 0 / Level 10' boost (TONE3000 NAM A2)—tightens flubby lows and sharpens high-gain amp attack.",
      summaryJa: "定番の「Drive 0 / Level 10」TS9 ブースト（NAM A2）。ハイゲインアンプの低域を引き締めます。",
      familyID: "builtin.family.ts9",
      familyName: "Ibanez Tube Screamer (TS9/TS10)",
      stageLabel: "Boost",
      stageOrder: 0,
      stageGainCompensationDb: 15.0
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.ts9_mid",
      name: "Ibanez TS9 (Mid Drive)",
      author: "TONE3000 · madhatteramplab",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_ts9_mid.nam"),
      tags: ["SRV", "Clapton", "Blues", "NAM A2"],
      summaryZh:
        "SRV *Pride and Joy* 与 Clapton 经典中频过载！Ibanez TS9 Drive 5 黄金档（NAM A2），标志性 720 Hz 温暖中频突起，推 Super Reverb / Tweed 绝配。",
      summaryEn:
        "Iconic SRV Pride & Joy & Clapton midrange push! Ibanez TS9 Drive 5 (TONE3000 NAM A2)—warm 720 Hz hump built for Fender amps.",
      summaryJa: "SRV『Pride and Joy』＆ Clapton 定番の TS9 Drive 5（NAM A2）。温かい 720 Hz 中域ブースト。",
      familyID: "builtin.family.ts9",
      familyName: "Ibanez Tube Screamer (TS9/TS10)",
      stageLabel: "TS9 Mid",
      stageOrder: 1,
      stageGainCompensationDb: 18.0
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.ts10_mid",
      name: "Ibanez TS10 (Classic)",
      author: "TONE3000 · jeanov1",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_ts10_mid.nam"),
      tags: ["John Mayer", "SRV", "Blues", "NAM A2"],
      summaryZh:
        "John Mayer 与 SRV 后期御用 Ibanez TS10（TONE3000 NAM A2），比 TS9 略柔和暖润的中频奶油质感，推 Twin / Two-Rock 极佳。",
      summaryEn:
        "Vintage Ibanez TS10 Classic (TONE3000 NAM A2)—John Mayer & SRV's smoother, warmer Tube Screamer flavor.",
      summaryJa: "John Mayer ＆ SRV 愛用の名機 Ibanez TS10（NAM A2）。TS9 より少し丸く艶のある中域。",
      familyID: "builtin.family.ts9",
      familyName: "Ibanez Tube Screamer (TS9/TS10)",
      stageLabel: "TS10",
      stageOrder: 2,
      stageGainCompensationDb: 10.0
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.ts9_hot",
      name: "Ibanez TS9 (Hot Lead)",
      author: "TONE3000 · madhatteramplab",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_ts9_hot.nam"),
      tags: ["SRV", "Blues", "Lead", "NAM A2"],
      summaryZh: "Ibanez TS9 Drive 8 高增益主音档（NAM A2），饱满压缩与炙热蓝调推弦延音。",
      summaryEn:
        "Cranked Ibanez TS9 Drive 8 (TONE3000 NAM A2)—thick midrange compression for singing blues solos.",
      summaryJa: "ゲイン高めの TS9 Drive 8（NAM A2）。太く伸びやかなブルースリード向け。",
      familyID: "builtin.family.ts9",
      familyName: "Ibanez Tube Screamer (TS9/TS10)",
      stageLabel: "Hot",
      stageOrder: 3,
      stageGainCompensationDb: 18.0
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.klon_mayer",
      name: "Klon Centaur (Mayer)",
      author: "TONE3000 · deadsignallab",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_klon_mayer.nam"),
      tags: ["John Mayer", "Blues", "Transparent", "NAM A2"],
      summaryZh: "专为 John Mayer 风格调校的 Klon 半人马过载（JHS Wanderer 校准 NAM A2），透明通透、保留单线圈木质起音。",
      summaryEn:
        "John Mayer-voiced Klon capture from JHS Wanderer (calibrated TONE3000 NAM A2)—glassy, transparent harmonic bloom.",
      summaryJa: "John Mayer 風に調整された Klon キャプチャ（NAM A2）。透明感のある艶と押し出し。",
      familyID: "builtin.family.klon_bb",
      familyName: "Klon + Bluesbreaker (Wanderer)",
      stageLabel: "Klon",
      stageOrder: 0,
      stageGainCompensationDb: 11.5
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.bb_core",
      name: "Bluesbreaker (Morning Glory)",
      author: "TONE3000 · deadsignallab",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_bb_core.nam"),
      tags: ["John Mayer", "Clapton", "Blues", "NAM A2"],
      summaryZh: "经典 Marshall Bluesbreaker / Morning Glory 核心微破（NAM A2），开放动态、轻拨清澈重拨立起弹性颗粒。",
      summaryEn:
        "Bluesbreaker / Morning Glory Core OD (calibrated TONE3000 NAM A2)—open, amp-like blues breakup.",
      summaryJa: "オープンでアンプライクな Bluesbreaker 系オーバードライブ（NAM A2）。",
      familyID: "builtin.family.klon_bb",
      familyName: "Klon + Bluesbreaker (Wanderer)",
      stageLabel: "Bluesbreaker",
      stageOrder: 1,
      stageGainCompensationDb: 6.0
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.klon_bb_stack",
      name: "Klon + Bluesbreaker Stack",
      author: "TONE3000 · deadsignallab",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_klon_bb_stack.nam"),
      tags: ["John Mayer", "Blues", "Stack", "NAM A2"],
      summaryZh:
        "John Mayer Trio 终极黄金双推串联！Klon 推进 Bluesbreaker（JHS Wanderer 校准 NAM A2），Mix 85% 混入干声推 Dumble / Two-Rock 堪称完美。",
      summaryEn:
        "John Mayer Trio holy grail dual stack! Klon into Bluesbreaker (calibrated TONE3000 NAM A2)—blend at 85% Mix into Dumble or Two-Rock.",
      summaryJa: "John Mayer Trio 王道の Klon → Bluesbreaker 直列スタック（NAM A2）。Mix 85% 付近が絶品。",
      familyID: "builtin.family.klon_bb",
      familyName: "Klon + Bluesbreaker (Wanderer)",
      stageLabel: "Klon+BB",
      stageOrder: 2,
      stageGainCompensationDb: 4.0
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.fuzz_bog",
      name: "Dunlop Fuzz Face (Band of Gypsys)",
      author: "TONE3000 · goshapinchuk",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_fuzz_bog.nam"),
      tags: ["Hendrix", "Fuzz", "Classic", "NAM A2"],
      summaryZh:
        "Jimi Hendrix *Voodoo Child* / Band of Gypsys 标志性硅管 Fuzz Face（TONE3000 NAM A2），比锗管更紧实有穿透力，推 1959 Plexi 瞬间炸出经典迷幻火力。",
      summaryEn:
        "Jimi Hendrix Band of Gypsys silicon Fuzz Face (TONE3000 NAM A2)—tighter, cutting fuzz roar tailor-made for a driven 1959 Plexi.",
      summaryJa: "Hendrix『Band of Gypsys』仕様のシリコン Fuzz Face（NAM A2）。1959 Plexi を押すと圧倒的迫力。",
      familyID: "builtin.family.fuzz_face",
      familyName: "Dunlop Fuzz Face (Hendrix)",
      stageLabel: "Band of Gypsys",
      stageOrder: 0,
      stageGainCompensationDb: -0.5
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.fuzz_ge",
      name: "Dunlop Fuzz Face (Germanium)",
      author: "TONE3000 · robyrocks",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_fuzz_ge.nam"),
      tags: ["Hendrix", "Fuzz", "Vintage", "NAM A2"],
      summaryZh:
        "经典美产 PNP 锗管红脸 Fuzz Face（TONE3000 1.5 万下载 NAM A2，ESR 0.00001），肥厚温暖、关小吉他音量钮秒变晶莹复古清音。",
      summaryEn:
        "USA PNP Germanium Red Fuzz Face (TONE3000 NAM A2, ESR 0.00001)—creamy vintage wool that cleans up magically with guitar volume.",
      summaryJa: "PNP ゲルマニウム赤 Fuzz Face（NAM A2，ESR 0.00001）。ギターのボリュームを絞ると極上クリーンに変化。",
      familyID: "builtin.family.fuzz_face",
      familyName: "Dunlop Fuzz Face (Hendrix)",
      stageLabel: "Germanium",
      stageOrder: 1,
      stageGainCompensationDb: -3.0
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.sd1_boost",
      name: "Boss SD-1 (Boost)",
      author: "TONE3000 · ampspedalspickups",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_sd1_boost.nam"),
      tags: ["J-Rock", "Marshall", "Boost", "NAM A2"],
      summaryZh: "Boss SD-1 小黄推子档（TONE3000 17 万下载爆款 NAM A2），非对称削波与 Marshall 箱头天作之合。",
      summaryEn:
        "Boss SD-1 Super Overdrive Boost (TONE3000 NAM A2)—classic asymmetric grit and Marshall's best friend.",
      summaryJa: "マーシャル系アンプの相棒 Boss SD-1 ブースト（NAM A2）。非対称歪みの鋭い食いつき。",
      familyID: "builtin.family.sd1",
      familyName: "Boss SD-1 Super Overdrive",
      stageLabel: "Boost",
      stageOrder: 0,
      stageGainCompensationDb: 6.5
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.sd1_drive",
      name: "Boss SD-1 (Drive)",
      author: "TONE3000 · ampspedalspickups",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_sd1_drive.nam"),
      tags: ["J-Rock", "Marshall", "Drive", "NAM A2"],
      summaryZh: "Boss SD-1 过载档（TONE3000 NAM A2），凌厉中高频颗粒感，推英式箱头弹日摇节奏与主音极具冲劲。",
      summaryEn:
        "Boss SD-1 Super Overdrive Drive III (TONE3000 NAM A2)—snappy asymmetric overdrive for British rock punch.",
      summaryJa: "Boss SD-1 ドライブ設定（NAM A2）。中高域が抜けるエネルギッシュな歪み。",
      familyID: "builtin.family.sd1",
      familyName: "Boss SD-1 Super Overdrive",
      stageLabel: "Drive",
      stageOrder: 1,
      stageGainCompensationDb: -1.0
    ),
    ToneAssetDescriptor(
      id: "builtin.pedal.ds1_crunch",
      name: "Boss DS-1 (Distortion)",
      author: "TONE3000 · gloo",
      kind: .pedal,
      architecture: "NAM A2",
      source: .bundled(relativePath: "TonePack/nam/pedal_ds1_crunch.nam"),
      tags: ["J-Rock", "Distortion", "Classic", "NAM A2"],
      summaryZh: "传奇小橙 Boss DS-1 硬削波失真（TONE3000 2.7 万下载 NAM A2），90s 车库与日摇经典直给失真墙。",
      summaryEn:
        "Classic orange Boss DS-1 Distortion (TONE3000 NAM A2)—punchy hard-clipped 90s alternative and J-Rock grit.",
      summaryJa: "定番 Boss DS-1 ディストーション（NAM A2）。90 年代オルタナ＆邦ロックの荒々しい歪み。",
      familyID: "builtin.family.ds1",
      familyName: "Boss DS-1 Distortion",
      stageLabel: "Crunch",
      stageOrder: 0,
      stageGainCompensationDb: 13.0
    ),
  ]

  // MARK: - Built-in Studio Cabinet IRs (10 pure TONE3000 IRs, 48 kHz trimmed <= 250 ms)

  public static let builtInIRs: [ToneAssetDescriptor] = [
    ToneAssetDescriptor(
      id: "builtin.ir.marsh_greenback",
      name: "Marshall 4x12 Greenback (G12M)",
      author: "TONE3000 · tonefactor",
      kind: .ir,
      architecture: "IR WAV",
      source: .bundled(relativePath: "TonePack/ir/ir_marsh_4x12_greenback.wav"),
      tags: ["J-Rock", "Bocchi", "Clapton", "British"],
      summaryZh:
        "ToneFactor XR Marshall 4x12 8Ω G12M 绿背箱体 IR（TONE3000），木质中频温暖紧凑，孤独摇滚 JCM900 与 Clapton Cream 绝配。",
      summaryEn:
        "ToneFactor XR Marshall 4x12 G12M Greenback IR (TONE3000). Woody, articulate British midrange ideal for Bocchi J-Rock and Clapton Cream.",
      summaryJa: "ToneFactor XR Marshall 4x12 グリーンバック IR。温かみのある英国中域で J-Rock にも Clapton にも最適。"
    ),
    ToneAssetDescriptor(
      id: "builtin.ir.marsh_71_fullstack",
      name: "'71 Marshall Fullstack (G12M/H)",
      author: "TONE3000 · tonefactor",
      kind: .ir,
      architecture: "IR WAV",
      source: .bundled(relativePath: "TonePack/ir/ir_marsh_71_fullstack.wav"),
      tags: ["Hendrix", "Classic", "British"],
      summaryZh:
        "ToneFactor XR 1971 Marshall Fullstack（G12M + G12H 绿背混录，SM57 拾音），Jimi Hendrix *Voodoo Child* 与 70s 经典摇滚宏大声场。",
      summaryEn:
        "ToneFactor XR '71 Marshall Fullstack G12M/G12H blend IR (TONE3000). Monumental classic-rock punch built for Hendrix 1959 Plexi.",
      summaryJa: "1971 年製 Marshall フルスタック（G12M/G12H 混合）IR。Hendrix 1959 Plexi のための壮大な響き。"
    ),
    ToneAssetDescriptor(
      id: "builtin.ir.mesa_v30_tf",
      name: "Mesa Boogie 4x12 V30 (SM57)",
      author: "TONE3000 · tonefactor",
      kind: .ir,
      architecture: "IR WAV",
      source: .bundled(relativePath: "TonePack/ir/ir_mesa_4x12_v30_tf.wav"),
      tags: ["MyGO", "J-Rock", "Lead", "V30"],
      summaryZh:
        "ToneFactor XR Mesa 4x12A Celestion V30（TONE3000 5.1 万下载），干脆透亮且不刺耳，MyGO 与现代日摇主音节奏万金油箱体。",
      summaryEn:
        "ToneFactor XR Mesa Boogie 4x12A V30 IR (TONE3000). Crisp, mix-ready Celestion V30 punch for MyGO and modern J-Rock.",
      summaryJa: "ToneFactor XR Mesa 4x12A V30 IR。現代邦ロック＆リードに万能な抜けの良い V30 サウンド。"
    ),
    ToneAssetDescriptor(
      id: "builtin.ir.mesa_os_v30",
      name: "Mesa Oversized 4x12 V30 (57+58)",
      author: "TONE3000 · jpisoutoftune",
      kind: .ir,
      architecture: "IR WAV",
      source: .bundled(relativePath: "TonePack/ir/ir_mesa_os_v30.wav"),
      tags: ["High Gain", "Rhythm", "Heavy", "V30"],
      summaryZh:
        "TONE3000 近 10 万下载爆款 Mesa Oversized 4x12 V30 双麦混录（SM57+SM58），低频厚实有力，配 EVH 5150 III 轰出重型副歌音墙。",
      summaryEn:
        "Top-downloaded Mesa Oversized 4x12 V30 SM57+SM58 blend IR (TONE3000). Massive low-end authority for heavy choruses and 5150 III.",
      summaryJa: "定番 Mesa Oversized 4x12 V30（SM57+SM58）IR。重厚なサビと 5150 III のタイトな刻みに最適。"
    ),
    ToneAssetDescriptor(
      id: "builtin.ir.roland_jc120",
      name: "Roland JC-120 2x12 (57+421)",
      author: "TONE3000 · guayabo2225",
      kind: .ir,
      architecture: "IR WAV",
      source: .bundled(relativePath: "TonePack/ir/ir_roland_jc120.wav"),
      tags: ["Clean", "J-Rock", "Bocchi", "MyGO"],
      summaryZh:
        "原汁原味 Roland JC-120 2x12 箱体双麦拾音 IR（SM57 + MD421，已重采样 48 kHz），还原日本排练房晶莹剔透的 JC-120 清音。",
      summaryEn:
        "Authentic Roland JC-120 2x12 SM57+MD421 cab IR (TONE3000, resampled to 48 kHz) for genuine Japanese livehouse cleans.",
      summaryJa: "本物の Roland JC-120 2x12 キャビネット IR（SM57+MD421）。日本のスタジオそのままの透明感。"
    ),
    ToneAssetDescriptor(
      id: "builtin.ir.fender_twin_c12n",
      name: "'65 Fender Twin 2x12 (C12N)",
      author: "TONE3000 · tonefactor",
      kind: .ir,
      architecture: "IR WAV",
      source: .bundled(relativePath: "TonePack/ir/ir_fender_65_twin_c12n.wav"),
      tags: ["Clean", "John Mayer", "Blues"],
      summaryZh:
        "ToneFactor XR 1965 Fender Twin Reverb 2x12（Jensen C12N，SM57+U87 70/30 混录），宽阔晶莹黑脸玻璃感，John Mayer 清音标杆。",
      summaryEn:
        "ToneFactor XR '65 Fender Twin Reverb 2x12 Jensen C12N (SM57+U87 blend, TONE3000). Glassy Blackface breadth for John Mayer cleans.",
      summaryJa: "ToneFactor XR '65 Twin Reverb 2x12（Jensen C12N）IR。John Mayer クリーンに最適な艶と広がり。"
    ),
    ToneAssetDescriptor(
      id: "builtin.ir.fender_deluxe_c12na",
      name: "'66 Fender Deluxe 1x12 (C12NA)",
      author: "TONE3000 · tonefactor",
      kind: .ir,
      architecture: "IR WAV",
      source: .bundled(relativePath: "TonePack/ir/ir_fender_66_deluxe_c12na.wav"),
      tags: ["Blues", "John Mayer", "Solo"],
      summaryZh:
        "ToneFactor XR 1966 Fender Deluxe Reverb 1x12（Jensen C12NA，SM57+R121 铝带混录），甜美圆润中频，搭 Dumble / Two-Rock 弹蓝调 Solo 绝佳。",
      summaryEn:
        "ToneFactor XR '66 Fender Deluxe Reverb 1x12 Jensen C12NA (SM57+R121 ribbon blend, TONE3000). Sweet, vocal focus for Mayer / Dumble solos.",
      summaryJa: "ToneFactor XR '66 Deluxe Reverb 1x12（SM57+R121）IR。Dumble 系リードが甘く歌います。"
    ),
    ToneAssetDescriptor(
      id: "builtin.ir.fender_super_4x10",
      name: "'65 Fender Super Reverb 4x10 (P10R)",
      author: "TONE3000 · outmodedelectronics",
      kind: .ir,
      architecture: "IR WAV",
      source: .bundled(relativePath: "TonePack/ir/ir_fender_65_super_4x10.wav"),
      tags: ["SRV", "Blues", "Texas"],
      summaryZh:
        "1965 Fender Super Reverb 开放式 4x10（Jensen P10R，SM57 拾音），SRV *Pride and Joy* 标志性 4x10 紧实起音与德州蓝调木质共鸣！",
      summaryEn:
        "1965 Fender Super Reverb 4x10 Jensen P10R IR (TONE3000). Snappy 10-inch attack and woody Texas blues bounce for SRV Pride & Joy.",
      summaryJa: "'65 Super Reverb 4x10（Jensen P10R）IR。10 インチ 4 発ならではの SRV テキサス・ブルースの弾力。"
    ),
    ToneAssetDescriptor(
      id: "builtin.ir.fender_tweed_pro",
      name: "'56 Fender Tweed Pro 1x15 (C15N)",
      author: "TONE3000 · tonefactor",
      kind: .ir,
      architecture: "IR WAV",
      source: .bundled(relativePath: "TonePack/ir/ir_fender_56_tweed_pro.wav"),
      tags: ["Clapton", "Blues", "Tweed"],
      summaryZh:
        "ToneFactor XR 1956 Fender Tweed Pro 1x15 复古花呢箱体 IR（TONE3000），饱满温厚的中低频弹性，Clapton Tweed 时期灵魂。",
      summaryEn:
        "ToneFactor XR '56 Fender Tweed Pro 1x15 C15N IR (TONE3000). Warm, woody vintage Tweed resonance for Clapton blues.",
      summaryJa: "ToneFactor XR '56 Tweed Pro 1x15 IR。温かく太いビンテージ・ツイードの鳴り。"
    ),
    ToneAssetDescriptor(
      id: "builtin.ir.vox_ac30_blue",
      name: "'64 Vox AC30 2x12 (Alnico Blue)",
      author: "TONE3000 · tonefactor",
      kind: .ir,
      architecture: "IR WAV",
      source: .bundled(relativePath: "TonePack/ir/ir_vox_64_ac30_blue.wav"),
      tags: ["Chime", "MyGO", "Indie", "Clean"],
      summaryZh:
        "ToneFactor XR 1964 Vox AC30 2x12 Celestion Alnico Blue 蓝磁喇叭（SM57+R121 混录），英伦铃铛泛音极具空气感。",
      summaryEn:
        "ToneFactor XR '64 Vox AC30 2x12 Celestion Alnico Blue (SM57+R121 blend, TONE3000). Iconic British chime and harmonic sparkle.",
      summaryJa: "ToneFactor XR '64 Vox AC30 2x12（Alnico Blue）IR。英国製ブルーアルニコ特有の煌びやかな倍音。"
    ),
    ToneAssetDescriptor(
      id: "builtin.ir.tworock_2x12_wgs65b",
      name: "Two-Rock 2x12 (WGS 65B)",
      author: "TONE3000 · tonefactor",
      kind: .ir,
      architecture: "IR WAV",
      source: .bundled(relativePath: "TonePack/ir/ir_tworock_2x12_wgs65b.wav"),
      tags: ["John Mayer", "Boutique", "Clean"],
      summaryZh:
        "ToneFactor XR Two-Rock 开放式 2x12（WGS 65B 喇叭，MD421 + M160 50/50 混录），温润宽阔的精品蓝调箱体。",
      summaryEn:
        "ToneFactor XR Two-Rock 2x12 Open Back WGS 65B (MD421 + M160 50/50 blend, TONE3000)—lush, wide boutique warmth for Two-Rock & Dumble.",
      summaryJa: "ToneFactor XR Two-Rock 2x12（WGS 65B／421+M160）IR。艶やかで立体的なブティックトーン。"
    ),
    ToneAssetDescriptor(
      id: "builtin.ir.evm12l_1x12",
      name: "Dumble / Mesa 1x12 (EVM12L)",
      author: "TONE3000 · tonefactor",
      kind: .ir,
      architecture: "IR WAV",
      source: .bundled(relativePath: "TonePack/ir/ir_evm12l_1x12.wav"),
      tags: ["John Mayer", "Dumble", "SRV"],
      summaryZh:
        "ToneFactor XR 经典 Electro-Voice EVM12L 1x12 箱体（SM57 拾音），Dumble Steel String Singer 与 SRV 招牌极高动态余量喇叭。",
      summaryEn:
        "ToneFactor XR 1x12 Electro-Voice EVM12L (SM57, TONE3000)—legendary high-headroom punch for Dumble Steel String Singer & SRV.",
      summaryJa: "ToneFactor XR 1x12 EVM12L（SM57）IR。Dumble SSS に欠かせない圧倒的ヘッドルームとパンチ。"
    ),
  ]

  public static var allBuiltInAssets: [ToneAssetDescriptor] {
    builtInAmps + builtInPedals + builtInIRs
  }

  public static func builtInAsset(id: String) -> ToneAssetDescriptor? {
    allBuiltInAssets.first { $0.id == id }
  }

  // MARK: - 10 Curated Read-Only Built-In Presets (100% Pure TONE3000 NAM A2 + IRs)

  /// Level-matched read-only factory presets calibrated via real C++20 DSP rendering so every
  /// preset lands around -22.5 .. -18.5 dBFS RMS on its matching studio DI loop with peaks <= -2.5
  /// dBFS and 0% brickwall limiting.
  public static let builtInPresets: [TonePreset] = [
    // 1. J-Rock Rhythm (Bocchi / STARRY / MyGO: Boss BD-2 Edge A2 -> Marshall JCM900 4100 Crunch A2
    // -> Greenback 4x12, tight dry rhythm staging)
    TonePreset(
      id: presetJRockID,
      name: "J-Rock Rhythm",
      category: .jrock,
      isBuiltIn: true,
      descriptionZh:
        "孤独摇滚 / STARRY / MyGO 经典失真节奏（纯 NAM A2）：Boss BD-2（Edge）→ Marshall JCM900 4100（Crunch）→ Marshall 4x12 Greenback。紧实 100 Hz 切低、干脆快噪音门与轻板式混响，扫开放和弦与闷音切分毫不浑浊；进主音直接切 J-Rock Solo。",
      descriptionEn:
        "Bocchi / STARRY / MyGO tight J-Rock rhythm (pure NAM A2): Boss BD-2 Edge into Marshall JCM900 4100 Crunch & Marshall 4x12 Greenback. Tight 100 Hz HPF, fast gate, and dry studio ambience keep fast chords & palm mutes crisp; switch to J-Rock Solo for leads.",
      descriptionJa:
        "ぼっち・ざ・ろっく！＆ MyGO 王道リフ・バッキング（純 NAM A2）：Boss BD-2 → Marshall JCM900 4100 Crunch → 4x12 Greenback。タイトな低域カットと乾いた抜け感で速い刻みも明瞭。ソロは J-Rock Solo へ。",
      gateEnabled: true, gateThresholdDb: -50, gateReleaseMs: 80,
      driveEnabled: true, driveMode: .pedalNam, driveAmount: 0.45, driveTone: 0.55,
      driveLevelDb: 1.0,
      pedalNamAssetID: "builtin.pedal.bd2_edge", pedalNamInputDb: 0.0,
      pedalNamMix: 1.00, pedalNamTone: 0.55,
      ampEnabled: true, ampNamAssetID: "builtin.amp.jcm900_crunch", ampInputTrimDb: 0.5,
      ampOutputDb: 2.0,
      cabEnabled: true, cabIrAssetID: "builtin.ir.marsh_greenback", cabHpfHz: 100, cabLpfHz: 8200,
      cabSteepLpf: false, cabLevelDb: 0.0,
      eqEnabled: true, eqBassDb: -0.5, eqMidDb: 2.0, eqTrebleDb: 1.0, eqPresenceDb: 1.5,
      compEnabled: false, compThresholdDb: -18, compRatio: 2.5,
      spaceEnabled: true, delayEnabled: false, delayPingPong: false, delaySyncBpm: true,
      delaySubdivision: .eighth,
      delayTimeMs: 162.0, delayFeedback: 0.18, delayToneHz: 3500, delayMix: 0.08,
      reverbEnabled: true, reverbDecay: 0.40, reverbDamping: 0.54, reverbMix: 0.12
    ),

    // 2. J-Rock Clean (Bocchi / MyGO / Kita: Roland JC-120 Clean A2 -> Roland JC-120 2x12 IR)
    TonePreset(
      id: presetJRockCleanID,
      name: "J-Rock Clean",
      category: .clean,
      isBuiltIn: true,
      descriptionZh:
        "日本排练房与 Livehouse 标配清音（纯 NAM A2）：Roland JC-120（Clean/Bright 双档）→ 原厂 JC-120 2x12 箱体 + 附点 1/8 乒乓延时，适合孤独摇滚 / MyGO 主歌分解和弦。",
      descriptionEn:
        "Japanese studio & livehouse clean standard (pure NAM A2): Roland JC-120 Clean into JC-120 2x12 IR with dotted-eighth ping-pong delay for crisp J-Rock arpeggios.",
      descriptionJa:
        "日本のスタジオ定番クリーン（純 NAM A2）：Roland JC-120 × JC-120 2x12 IR。透き通るアルペジオと付点8分ディレイ。",
      gateEnabled: true, gateThresholdDb: -66, gateReleaseMs: 140,
      driveEnabled: false, driveMode: .builtInCleanBoost, driveAmount: 0.20, driveTone: 0.55,
      driveLevelDb: 0.0,
      ampEnabled: true, ampNamAssetID: "builtin.amp.jc120_clean", ampInputTrimDb: 2.0,
      ampOutputDb: -3.0,
      cabEnabled: true, cabIrAssetID: "builtin.ir.roland_jc120", cabHpfHz: 85, cabLpfHz: 10500,
      cabSteepLpf: false, cabLevelDb: 0.0,
      eqEnabled: true, eqBassDb: 0.5, eqMidDb: -1.0, eqTrebleDb: 1.5, eqPresenceDb: 1.5,
      compEnabled: true, compThresholdDb: -22, compRatio: 2.4,
      spaceEnabled: true, delayEnabled: true, delayPingPong: true, delaySyncBpm: true,
      delaySubdivision: .dottedEighth,
      delayTimeMs: 280.0, delayFeedback: 0.28, delayToneHz: 4600, delayMix: 0.16,
      reverbEnabled: true, reverbDecay: 0.62, reverbDamping: 0.42, reverbMix: 0.22
    ),

    // 3. Mayer Clean (Gravity / Slow Dancing Rhythm: Blackface Twin Reverb Vibrato A2 -> '65 Twin
    // 2x12 C12N)
    TonePreset(
      id: presetMayerCleanID,
      name: "Mayer Clean",
      category: .blues,
      isBuiltIn: true,
      descriptionZh:
        "John Mayer《Gravity》/《Slow Dancing》节奏清音（纯 NAM A2）：Blackface Fender Twin Reverb Vibrato（可切换 Normal 或 Two-Rock）→ '65 Twin 2x12 Jensen C12N，经典黑脸玻璃感与暖弹簧感混响。",
      descriptionEn:
        "John Mayer Gravity / Slow Dancing rhythm clean (pure NAM A2): Blackfaced Fender Twin Reverb Vibrato into '65 Twin 2x12 Jensen C12N with classic Blackface glass and lush reverb.",
      descriptionJa:
        "John Mayer 風リズムクリーン（純 NAM A2）：Fender Twin Reverb Vibrato × '65 Twin 2x12 C12N。ブラックフェイス特有の煌びやかな艶。",
      gateEnabled: true, gateThresholdDb: -64, gateReleaseMs: 140,
      driveEnabled: false, driveMode: .builtInCleanBoost, driveAmount: 0.25, driveTone: 0.55,
      driveLevelDb: 0.0,
      ampEnabled: true, ampNamAssetID: "builtin.amp.twin_vib", ampInputTrimDb: 3.0,
      ampOutputDb: -0.5,
      cabEnabled: true, cabIrAssetID: "builtin.ir.fender_twin_c12n", cabHpfHz: 75, cabLpfHz: 8800,
      cabSteepLpf: false, cabLevelDb: 0.0,
      eqEnabled: true, eqBassDb: 1.5, eqMidDb: -1.5, eqTrebleDb: 1.0, eqPresenceDb: 0.5,
      compEnabled: true, compThresholdDb: -22, compRatio: 2.5,
      spaceEnabled: true, delayEnabled: false, delayPingPong: false, delaySyncBpm: true,
      delaySubdivision: .quarter,
      delayTimeMs: 360.0, delayFeedback: 0.20, delayToneHz: 3600, delayMix: 0.09,
      reverbEnabled: true, reverbDecay: 0.66, reverbDamping: 0.50, reverbMix: 0.26
    ),

    // 4. Mayer Solo (Gravity / Slow Dancing Solo: Klon+BB Stack A2 Mix 85% -> Dumble ODS #102
    // Bluesy A2 -> '66 Deluxe 1x12)
    TonePreset(
      id: presetMayerSoloID,
      name: "Mayer Solo",
      category: .blues,
      isBuiltIn: true,
      descriptionZh:
        "John Mayer《Slow Dancing》/《Gravity》主音配方（纯 NAM A2）：Klon + Bluesbreaker 双推串联（Mix 85%）→ Dumble ODS #102（Bluesy，支持 Clean/Bluesy/Lead 三档）→ '66 Deluxe 1x12 Jensen C12NA，推弦丝绒人声歌唱感。",
      descriptionEn:
        "John Mayer Gravity / Slow Dancing lead (pure NAM A2): Klon + Bluesbreaker Stack (85% Mix) into Dumble ODS #102 Bluesy & '66 Deluxe 1x12 C12NA for liquid vocal sustain.",
      descriptionJa:
        "John Mayer リード（純 NAM A2）：Klon + Bluesbreaker スタック（Mix 85%）→ Dumble ODS #102 Bluesy → '66 Deluxe 1x12。歌うような粘りと艶。",
      gateEnabled: true, gateThresholdDb: -60, gateReleaseMs: 130,
      driveEnabled: true, driveMode: .pedalNam, driveAmount: 0.45, driveTone: 0.52,
      driveLevelDb: 0.0,
      pedalNamAssetID: "builtin.pedal.klon_bb_stack", pedalNamInputDb: 0.0,
      pedalNamMix: 0.85, pedalNamTone: 0.52,
      ampEnabled: true, ampNamAssetID: "builtin.amp.dumble_bluesy", ampInputTrimDb: 1.0,
      ampOutputDb: -2.5,
      cabEnabled: true, cabIrAssetID: "builtin.ir.fender_deluxe_c12na", cabHpfHz: 75,
      cabLpfHz: 8000,
      cabSteepLpf: false, cabLevelDb: 0.0,
      eqEnabled: true, eqBassDb: 0.5, eqMidDb: 1.8, eqTrebleDb: 0.5, eqPresenceDb: 0.6,
      compEnabled: true, compThresholdDb: -19, compRatio: 2.3,
      spaceEnabled: true, delayEnabled: true, delayPingPong: false, delaySyncBpm: true,
      delaySubdivision: .dottedEighth,
      delayTimeMs: 340.0, delayFeedback: 0.22, delayToneHz: 3200, delayMix: 0.13,
      reverbEnabled: true, reverbDecay: 0.62, reverbDamping: 0.50, reverbMix: 0.22
    ),

    // 5. Clapton Cream (Beano / Cream Woman Tone: 1966 Marshall JTM45 Crunch A2 -> Marshall 4x12
    // Greenback)
    TonePreset(
      id: presetClaptonCreamID,
      name: "Clapton Cream",
      category: .blues,
      isBuiltIn: true,
      descriptionZh:
        "Eric Clapton Beano / Cream 时期正统英式蓝调（纯 NAM A2）：1966 Marshall JTM45（Bluesbreaker 血统）→ Marshall 4x12 Greenback，柔顺 6.5 kHz 低通收掉毛刺，关小琴体 Tone 钮秒出经典 Woman Tone。",
      descriptionEn:
        "Eric Clapton Beano / Cream vintage British blues (pure NAM A2): 1966 Marshall JTM45 Crunch into Marshall 4x12 Greenback with silky 6.5 kHz roll-off—roll back guitar Tone for classic Woman Tone.",
      descriptionJa:
        "Clapton Beano / Cream 期の王道ブリティッシュ・ブルース（純 NAM A2）：1966 Marshall JTM45 × 4x12 Greenback。ギターのトーンを絞れば名高いウーマントーン。",
      gateEnabled: true, gateThresholdDb: -58, gateReleaseMs: 120,
      driveEnabled: false, driveMode: .builtInCleanBoost, driveAmount: 0.30, driveTone: 0.48,
      driveLevelDb: 0.0,
      ampEnabled: true, ampNamAssetID: "builtin.amp.jtm45_crunch", ampInputTrimDb: 2.0,
      ampOutputDb: 2.0,
      cabEnabled: true, cabIrAssetID: "builtin.ir.marsh_greenback", cabHpfHz: 80, cabLpfHz: 6500,
      cabSteepLpf: false, cabLevelDb: 0.0,
      eqEnabled: true, eqBassDb: 0.5, eqMidDb: 2.0, eqTrebleDb: -1.0, eqPresenceDb: -0.5,
      compEnabled: false, compThresholdDb: -20, compRatio: 2.2,
      spaceEnabled: true, delayEnabled: false, delayPingPong: false, delaySyncBpm: true,
      delaySubdivision: .quarter,
      delayTimeMs: 320.0, delayFeedback: 0.16, delayToneHz: 2900, delayMix: 0.08,
      reverbEnabled: true, reverbDecay: 0.48, reverbDamping: 0.58, reverbMix: 0.16
    ),

    // 6. Clapton Tweed (From the Cradle / Old Love: Ibanez TS9 Mid A2 -> '57 Fender Tweed Deluxe
    // 5E3 A2 -> '56 Tweed Pro 1x15)
    TonePreset(
      id: presetClaptonTweedID,
      name: "Clapton Tweed",
      category: .blues,
      isBuiltIn: true,
      descriptionZh:
        "Eric Clapton 后期 Strat / Tweed 蓝调（纯 NAM A2）：Ibanez TS9 Mid 模拟中频激励 → 1957 Fender Tweed Deluxe 5E3 过载 → '56 Tweed Pro 1x15，温厚木质压缩与饱满推弦手感。",
      descriptionEn:
        "Late-era Clapton Strat & Tweed blues (pure NAM A2): Ibanez TS9 Mid Drive into 1957 Fender Tweed Deluxe 5E3 Crunch & '56 Tweed Pro 1x15 C15N for woody, vocal blues bite.",
      descriptionJa:
        "後期 Clapton の Strat × Tweed ブルース（純 NAM A2）：Ibanez TS9 Mid → '57 Tweed Deluxe 5E3 → '56 Tweed Pro 1x15。",
      gateEnabled: true, gateThresholdDb: -60, gateReleaseMs: 125,
      driveEnabled: true, driveMode: .pedalNam, driveAmount: 0.40, driveTone: 0.48,
      driveLevelDb: 0.0,
      pedalNamAssetID: "builtin.pedal.ts9_mid", pedalNamInputDb: 0.0,
      pedalNamMix: 1.00, pedalNamTone: 0.48,
      ampEnabled: true, ampNamAssetID: "builtin.amp.tweed_crunch", ampInputTrimDb: 1.0,
      ampOutputDb: -1.0,
      cabEnabled: true, cabIrAssetID: "builtin.ir.fender_tweed_pro", cabHpfHz: 75, cabLpfHz: 7400,
      cabSteepLpf: false, cabLevelDb: 0.0,
      eqEnabled: true, eqBassDb: 0.5, eqMidDb: 2.0, eqTrebleDb: 0.3, eqPresenceDb: 0.2,
      compEnabled: true, compThresholdDb: -20, compRatio: 2.2,
      spaceEnabled: true, delayEnabled: false, delayPingPong: false, delaySyncBpm: true,
      delaySubdivision: .quarter,
      delayTimeMs: 340.0, delayFeedback: 0.18, delayToneHz: 3000, delayMix: 0.08,
      reverbEnabled: true, reverbDecay: 0.56, reverbDamping: 0.54, reverbMix: 0.20
    ),

    // 7. SRV Pride & Joy (NEW: Ibanez TS9 Mid A2 -> 1964 Fender Super Reverb Pushed A2 -> '65 Super
    // Reverb 4x10 P10R)
    TonePreset(
      id: presetSRVPrideAndJoyID,
      name: "SRV Pride & Joy",
      category: .blues,
      isBuiltIn: true,
      descriptionZh:
        "Stevie Ray Vaughan《Pride and Joy》/《Texas Flood》正统德州蓝调（纯 NAM A2）：Ibanez TS9 Mid（可切 TS10）推满 1964 Pre-CBS Fender Super Reverb（Pushed）→ '65 Super Reverb 4x10 Jensen P10R，琴颈单线圈猛扫颗粒感拉满！",
      descriptionEn:
        "Stevie Ray Vaughan Pride & Joy Texas blues (pure NAM A2): Ibanez TS9 Mid pushing a 1964 Pre-CBS Fender Super Reverb (Pushed) into '65 Super Reverb 4x10 Jensen P10R—snappy Strat neck-pickup authority.",
      descriptionJa:
        "SRV『Pride and Joy』王道テキサス・ブルース（純 NAM A2）：Ibanez TS9 Mid → 1964 年製 Super Reverb → 4x10 Jensen P10R。フロントシングルの豪快なシャッフルに最適。",
      gateEnabled: true, gateThresholdDb: -58, gateReleaseMs: 120,
      driveEnabled: true, driveMode: .pedalNam, driveAmount: 0.50, driveTone: 0.56,
      driveLevelDb: 1.5,
      pedalNamAssetID: "builtin.pedal.ts9_mid", pedalNamInputDb: 1.5,
      pedalNamMix: 1.00, pedalNamTone: 0.56,
      ampEnabled: true, ampNamAssetID: "builtin.amp.super_pushed", ampInputTrimDb: 3.0,
      ampOutputDb: -2.0,
      cabEnabled: true, cabIrAssetID: "builtin.ir.fender_super_4x10", cabHpfHz: 80, cabLpfHz: 8200,
      cabSteepLpf: false, cabLevelDb: 0.0,
      eqEnabled: true, eqBassDb: 1.0, eqMidDb: 1.8, eqTrebleDb: 1.2, eqPresenceDb: 0.8,
      compEnabled: false, compThresholdDb: -19, compRatio: 2.2,
      spaceEnabled: true, delayEnabled: false, delayPingPong: false, delaySyncBpm: true,
      delaySubdivision: .quarter,
      delayTimeMs: 320.0, delayFeedback: 0.16, delayToneHz: 3000, delayMix: 0.06,
      reverbEnabled: true, reverbDecay: 0.56, reverbDamping: 0.50, reverbMix: 0.20
    ),

    // 8. Jimi Voodoo (NEW: Dunlop Fuzz Face Band of Gypsys A2 -> Marshall 1959 Plexi Driven A2 ->
    // '71 Marshall Fullstack)
    TonePreset(
      id: presetJimiVoodooID,
      name: "Jimi Voodoo",
      category: .blues,
      isBuiltIn: true,
      descriptionZh:
        "Jimi Hendrix《Voodoo Child (Slight Return)》/《Purple Haze》传奇迷幻摇滚（纯 NAM A2）：Dunlop Band of Gypsys Fuzz Face（Mix 90%，可一键切锗管红脸）→ 100W Marshall 1959 Super Lead Plexi（Driven）→ '71 Marshall Fullstack G12M/H，关小吉他音量钮即可收出《Little Wing》式晶莹微破。",
      descriptionEn:
        "Jimi Hendrix Voodoo Child / Purple Haze psychedelic rock (pure NAM A2): Dunlop Band of Gypsys Fuzz Face (90% Mix, switchable to Germanium Red) into driven 100W Marshall 1959 Super Lead Plexi & '71 Marshall Fullstack. Roll back guitar volume for glassy Little Wing cleans.",
      descriptionJa:
        "Jimi Hendrix『Voodoo Child』サイケデリック・ロック（純 NAM A2）：Dunlop Fuzz Face（Mix 90%）→ 100W Marshall 1959 Plexi → '71 Marshall フルスタック。ギターのボリューム調整で自在にクリーンまで変化。",
      gateEnabled: true, gateThresholdDb: -54, gateReleaseMs: 100,
      driveEnabled: true, driveMode: .pedalNam, driveAmount: 0.65, driveTone: 0.54,
      driveLevelDb: 0.5,
      pedalNamAssetID: "builtin.pedal.fuzz_bog", pedalNamInputDb: 0.0,
      pedalNamMix: 0.90, pedalNamTone: 0.54,
      ampEnabled: true, ampNamAssetID: "builtin.amp.plexi_driven", ampInputTrimDb: 1.0,
      ampOutputDb: 5.0,
      cabEnabled: true, cabIrAssetID: "builtin.ir.marsh_71_fullstack", cabHpfHz: 85, cabLpfHz: 7600,
      cabSteepLpf: false, cabLevelDb: 0.0,
      eqEnabled: true, eqBassDb: 0.5, eqMidDb: 1.5, eqTrebleDb: 1.0, eqPresenceDb: 1.2,
      compEnabled: false, compThresholdDb: -19, compRatio: 2.2,
      spaceEnabled: true, delayEnabled: false, delayPingPong: false, delaySyncBpm: true,
      delaySubdivision: .eighth,
      delayTimeMs: 260.0, delayFeedback: 0.18, delayToneHz: 3200, delayMix: 0.08,
      reverbEnabled: true, reverbDecay: 0.52, reverbDamping: 0.52, reverbMix: 0.18
    ),

    // 9. Mayer 3-Amp Trio (NEW: '64 Fender Vibroverb + Dumble Steel String Singer #002 + Two-Rock
    // Signature #83 3-in-1 Full Rig A2, cab baked in, Klon pre-loaded for 1-tap boost)
    TonePreset(
      id: presetMayer3AmpTrioID,
      name: "Mayer 3-Amp Trio",
      category: .blues,
      isBuiltIn: true,
      descriptionZh:
        "复刻 John Mayer 招牌三箱并联全链路（3-in-1 为纯 NAM A2 Full Rig，箱体已内置故默认旁路 Cab IR）：1964 Fender Vibroverb + Dumble Steel String Singer #002 + Two-Rock Signature #83 三箱合一，立体 3D 玻璃感与温暖泛音；前级已预挂 Klon 单块（默认关闭，一键开启即可进入 Solo 推升），箱头槽直切纯箱头 OD / Lead 档时会自动开启预载的 Two-Rock 2x12 箱体 IR。",
      descriptionEn:
        "John Mayer 3-in-1 parallel rig (3-in-1 is a pure NAM A2 Full Rig with cab baked in, so Cab IR starts bypassed): '64 Fender Vibroverb + Dumble Steel String Singer #002 + Two-Rock Signature #83 fused into one lush 3D clean-to-edge soundstage. Switching to the OD / Lead amp-head stages automatically enables the preloaded Two-Rock 2x12 Cab IR.",
      descriptionJa:
        "John Mayer 定番の3アンプ並列リグを再現（3-in-1 は純 NAM A2 Full Rig／キャビ内蔵）：'64 Vibroverb + Dumble SSS #002 + Two-Rock #83 を一体化した立体サウンド。OD / Lead アンプヘッド段へ切り替えるとプリロード済みの Two-Rock 2x12 キャビ IR が自動で有効になります。",
      gateEnabled: true, gateThresholdDb: -64, gateReleaseMs: 140,
      driveEnabled: false, driveMode: .pedalNam, driveAmount: 0.35, driveTone: 0.52,
      driveLevelDb: 0.0,
      pedalNamAssetID: "builtin.pedal.klon_mayer", pedalNamInputDb: 0.0,
      pedalNamMix: 0.75, pedalNamTone: 0.52,
      ampEnabled: true, ampNamAssetID: "builtin.amp.mayer_trio_3in1", ampInputTrimDb: 2.0,
      ampOutputDb: -1.0,
      cabEnabled: false, cabIrAssetID: "builtin.ir.tworock_2x12_wgs65b", cabHpfHz: 75,
      cabLpfHz: 8800,
      cabSteepLpf: false, cabLevelDb: 0.0,
      eqEnabled: true, eqBassDb: 0.8, eqMidDb: 0.6, eqTrebleDb: 0.8, eqPresenceDb: 0.8,
      compEnabled: true, compThresholdDb: -21, compRatio: 2.3,
      spaceEnabled: true, delayEnabled: false, delayPingPong: false, delaySyncBpm: true,
      delaySubdivision: .quarter,
      delayTimeMs: 350.0, delayFeedback: 0.20, delayToneHz: 3400, delayMix: 0.08,
      reverbEnabled: true, reverbDecay: 0.64, reverbDamping: 0.48, reverbMix: 0.24
    ),

    // 10. J-Rock Solo (NEW: ProCo RAT 2 Solo A2 -> Marshall JCM900 4100 Lead A2 -> Greenback 4x12,
    // +1.8 dB solo lift over J-Rock Rhythm, mid-pushed, silky 7 kHz LPF, warm delay + plate reverb)
    TonePreset(
      id: presetJRockSoloID,
      name: "J-Rock Solo",
      category: .jrock,
      isBuiltIn: true,
      descriptionZh:
        "孤独摇滚（波奇 RAT 2 灵魂）/ MyGO 热血主音 Solo（纯 NAM A2）：ProCo RAT 2（Solo）→ Marshall JCM900 4100（Lead）→ Marshall 4x12 Greenback。比 J-Rock Rhythm 响度抬升约 +2 dB、大推中频 +3 dB、柔顺 7 kHz 低通防高把位刺耳，并配暖色 3.2 kHz 延迟与板式混响托底。",
      descriptionEn:
        "Bocchi / MyGO singing J-Rock lead (pure NAM A2): ProCo RAT 2 Solo into Marshall JCM900 4100 Lead & Marshall 4x12 Greenback. Voiced ~2 dB hotter than J-Rock Rhythm with +3 dB mid push, silky 7 kHz top-end roll-off, and warm 3.2 kHz delay + plate reverb.",
      descriptionJa:
        "ぼっち（RAT 2）＆ MyGO リードソロ（純 NAM A2）：ProCo RAT 2 Solo → Marshall JCM900 4100 Lead → 4x12 Greenback。リズム比 +2 dB の音圧、豊かな中域ブースト、7 kHz ロールオフ＋温かみのあるディレイでソロが前に抜けます。",
      gateEnabled: true, gateThresholdDb: -56, gateReleaseMs: 120,
      driveEnabled: true, driveMode: .pedalNam, driveAmount: 0.60, driveTone: 0.48,
      driveLevelDb: 1.0,
      pedalNamAssetID: "builtin.pedal.rat_solo", pedalNamInputDb: 0.5,
      pedalNamMix: 1.00, pedalNamTone: 0.48,
      ampEnabled: true, ampNamAssetID: "builtin.amp.jcm900_lead", ampInputTrimDb: 0.5,
      ampOutputDb: 3.0,
      cabEnabled: true, cabIrAssetID: "builtin.ir.marsh_greenback", cabHpfHz: 85, cabLpfHz: 7000,
      cabSteepLpf: false, cabLevelDb: 0.0,
      eqEnabled: true, eqBassDb: 0.0, eqMidDb: 3.0, eqTrebleDb: 0.0, eqPresenceDb: 0.5,
      compEnabled: false, compThresholdDb: -18, compRatio: 2.5,
      spaceEnabled: true, delayEnabled: true, delayPingPong: false, delaySyncBpm: true,
      delaySubdivision: .quarter,
      delayTimeMs: 320.0, delayFeedback: 0.22, delayToneHz: 3200, delayMix: 0.15,
      reverbEnabled: true, reverbDecay: 0.56, reverbDamping: 0.54, reverbMix: 0.20
    ),
  ]

  public static func builtInPreset(id: UUID) -> TonePreset? {
    builtInPresets.first { $0.id == id }
  }
}

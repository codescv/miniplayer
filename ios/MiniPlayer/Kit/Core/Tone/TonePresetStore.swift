// Thread-safe JSON store for guitar TonePresets, custom/downloaded ToneAssetDescriptors
// (.nam & .wav IR cache), and ToneIOSettings.

import CryptoKit
import Foundation

public struct ToneStoreSnapshot: Codable, Sendable {
  public var version: Int
  public var presets: [TonePreset]
  public var customAssets: [ToneAssetDescriptor]
  public var ioSettings: ToneIOSettings
  public var selectedPresetID: UUID?
  public var arrangementsByTrackID: [String: SongToneArrangement]

  public init(
    version: Int = 6,
    presets: [TonePreset] = TonePackCatalog.builtInPresets,
    customAssets: [ToneAssetDescriptor] = [],
    ioSettings: ToneIOSettings = ToneIOSettings(),
    selectedPresetID: UUID? = TonePackCatalog.presetJRockID,
    arrangementsByTrackID: [String: SongToneArrangement] = [:]
  ) {
    self.version = version
    self.presets = presets
    self.customAssets = customAssets
    self.ioSettings = ioSettings
    self.selectedPresetID = selectedPresetID
    self.arrangementsByTrackID = arrangementsByTrackID
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = (try? c.decode(Int.self, forKey: .version)) ?? 1
    presets = (try? c.decode([TonePreset].self, forKey: .presets)) ?? TonePackCatalog.builtInPresets
    customAssets = (try? c.decode([ToneAssetDescriptor].self, forKey: .customAssets)) ?? []
    ioSettings = (try? c.decode(ToneIOSettings.self, forKey: .ioSettings)) ?? ToneIOSettings()
    selectedPresetID = try? c.decodeIfPresent(UUID.self, forKey: .selectedPresetID)
    arrangementsByTrackID =
      (try? c.decode([String: SongToneArrangement].self, forKey: .arrangementsByTrackID)) ?? [:]
  }
}

public final class TonePresetStore: @unchecked Sendable {
  private let lock = NSLock()
  private var state: ToneStoreSnapshot
  private let fileURL: URL?
  public let cacheRootURL: URL
  private let saveQueue = DispatchQueue(label: "miniplayer.tone.save", qos: .utility)

  public init(
    fileURL: URL? = TonePresetStore.defaultFileURL(),
    cacheRootURL: URL = TonePresetStore.defaultCacheRootURL()
  ) {
    self.fileURL = fileURL
    self.cacheRootURL = cacheRootURL
    try? FileManager.default.createDirectory(
      at: cacheRootURL.appendingPathComponent("nam", isDirectory: true),
      withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(
      at: cacheRootURL.appendingPathComponent("ir", isDirectory: true),
      withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(
      at: cacheRootURL.appendingPathComponent("img", isDirectory: true),
      withIntermediateDirectories: true)

    if let fileURL, let data = try? Data(contentsOf: fileURL),
      var decoded = try? JSONDecoder().decode(ToneStoreSnapshot.self, from: data)
    {
      // v1.4.x (v6): built-in presets are strictly read-only and always sourced from
      // `TonePackCatalog.builtInPresets` (10 pure TONE3000 NAM A2 presets). User custom presets
      // (`!isBuiltIn`) are retained verbatim with retired v1.1–v1.3 built-in asset IDs remapped
      // to their pure NAM A2 / TONE3000 IR successors so custom rigs never break on upgrade.
      var customOnly = decoded.presets.filter {
        !$0.isBuiltIn && !TonePackCatalog.isAnyKnownBuiltInPresetID($0.id)
      }
      let assetsRemapped = Self.remapLegacyAssetIDs(&customOnly)
      let canonicalPresets = TonePackCatalog.builtInPresets + customOnly
      var needsPersist =
        decoded.version < 6 || assetsRemapped || decoded.presets != canonicalPresets
      decoded.presets = canonicalPresets

      let validIDs = Set(canonicalPresets.map(\.id))
      if let sid = decoded.selectedPresetID {
        if let mapped = TonePackCatalog.migratedLegacyPresetID(sid), validIDs.contains(mapped) {
          decoded.selectedPresetID = mapped
          needsPersist = true
        } else if !validIDs.contains(sid) {
          decoded.selectedPresetID = TonePackCatalog.presetJRockID
          needsPersist = true
        }
      } else {
        decoded.selectedPresetID = TonePackCatalog.presetJRockID
        needsPersist = true
      }

      if Self.remapLegacyArrangementPresetIDs(&decoded.arrangementsByTrackID) {
        needsPersist = true
      }

      if decoded.version < 6 {
        decoded.version = 6
      }
      state = decoded
      if needsPersist { persistLocked() }
    } else {
      state = ToneStoreSnapshot()
    }
  }

  public static func defaultFileURL() -> URL {
    let base =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    let dir = base.appendingPathComponent("MiniPlayer", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("tone_presets.json")
  }

  public static func defaultCacheRootURL() -> URL {
    let base =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    return base.appendingPathComponent("MiniPlayer/ToneCache", isDirectory: true)
  }

  // MARK: - Read API

  public var presets: [TonePreset] { withLock { state.presets } }
  public var builtInPresets: [TonePreset] { withLock { state.presets.filter(\.isBuiltIn) } }
  public var customPresets: [TonePreset] { withLock { state.presets.filter { !$0.isBuiltIn } } }
  public var customAssets: [ToneAssetDescriptor] { withLock { state.customAssets } }
  public var ioSettings: ToneIOSettings { withLock { state.ioSettings } }
  public var selectedPresetID: UUID? { withLock { state.selectedPresetID } }
  public var arrangements: [SongToneArrangement] {
    withLock { state.arrangementsByTrackID.values.sorted { $0.updatedAt > $1.updatedAt } }
  }

  public func arrangement(forTrackID trackID: String) -> SongToneArrangement? {
    withLock { state.arrangementsByTrackID[trackID] }
  }

  public func saveArrangement(_ arrangement: SongToneArrangement) {
    guard !arrangement.trackID.isEmpty else { return }
    var updated = arrangement
    updated.sections.sort { $0.startMs < $1.startMs }
    updated.updatedAt = Date()
    mutate { s in
      s.arrangementsByTrackID[updated.trackID] = updated
    }
  }

  public func deleteArrangement(trackID: String) {
    mutate { s in
      s.arrangementsByTrackID.removeValue(forKey: trackID)
    }
  }

  public var allAssets: [ToneAssetDescriptor] {
    TonePackCatalog.allBuiltInAssets + customAssets
  }

  public func preset(id: UUID) -> TonePreset? {
    withLock { state.presets.first { $0.id == id } }
  }

  public func asset(id: String) -> ToneAssetDescriptor? {
    if let builtIn = TonePackCatalog.builtInAsset(id: id) { return builtIn }
    return withLock { state.customAssets.first { $0.id == id } }
  }

  /// Resolves the physical disk URL for any bundled, cached, or imported tone asset.
  public func resolveFileURL(for asset: ToneAssetDescriptor, searchBundles: [Bundle] = []) -> URL? {
    switch asset.source {
    case .bundled(let relPath):
      return TonePackCatalog.bundledFileURL(relativePath: relPath, searchBundles: searchBundles)
    case .cached(let fileName, _, _), .imported(let fileName):
      let sub = asset.kind == .ir ? "ir" : "nam"
      let url = cacheRootURL.appendingPathComponent(sub, isDirectory: true)
        .appendingPathComponent(Self.sanitizeFileName(fileName))
      return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
  }

  // MARK: - Mutations

  public func selectPreset(id: UUID) {
    mutate { $0.selectedPresetID = id }
  }

  /// Saves a custom preset (creating or updating it). Built-in factory presets are strictly
  /// read-only and cannot be modified in place — returns `false` if a built-in preset is targeted.
  @discardableResult
  public func savePreset(_ preset: TonePreset, select: Bool = true) -> Bool {
    guard !preset.isBuiltIn, !TonePackCatalog.isAnyKnownBuiltInPresetID(preset.id) else {
      return false
    }
    var updated = preset
    updated.isBuiltIn = false
    updated.updatedAt = Date()
    return withLock {
      if let idx = state.presets.firstIndex(where: { $0.id == updated.id }) {
        guard !state.presets[idx].isBuiltIn else { return false }
        state.presets[idx] = updated
      } else {
        state.presets.append(updated)
      }
      if select { state.selectedPresetID = updated.id }
      persistLocked()
      return true
    }
  }

  @discardableResult
  public func duplicatePreset(_ preset: TonePreset, newName: String) -> TonePreset {
    var copy = preset
    copy.id = UUID()
    copy.name = newName.nonBlank ?? (preset.name + " Copy")
    if preset.isBuiltIn {
      copy.descriptionZh = ""
      copy.descriptionEn = ""
      copy.descriptionJa = ""
    }
    copy.isBuiltIn = false
    copy.updatedAt = Date()
    _ = savePreset(copy)
    return copy
  }

  /// Renames a custom preset. Built-in presets are read-only and cannot be renamed.
  @discardableResult
  public func renamePreset(id: UUID, to newName: String) -> Bool {
    guard let trimmed = newName.nonBlank, !TonePackCatalog.isAnyKnownBuiltInPresetID(id) else {
      return false
    }
    return withLock {
      guard let idx = state.presets.firstIndex(where: { $0.id == id }),
        !state.presets[idx].isBuiltIn
      else { return false }
      state.presets[idx].name = trimmed
      state.presets[idx].updatedAt = Date()
      persistLocked()
      return true
    }
  }

  public func resetBuiltInPreset(id: UUID) -> TonePreset? {
    TonePackCatalog.builtInPreset(id: id)
  }

  public func deletePreset(id: UUID) -> Bool {
    guard !TonePackCatalog.isAnyKnownBuiltInPresetID(id) else { return false }
    return withLock {
      guard state.presets.count > 1 else { return false }
      guard let idx = state.presets.firstIndex(where: { $0.id == id }),
        !state.presets[idx].isBuiltIn
      else { return false }
      state.presets.remove(at: idx)
      if state.selectedPresetID == id {
        state.selectedPresetID = state.presets.first?.id
      }
      persistLocked()
      return true
    }
  }

  public func updateIOSettings(_ body: (inout ToneIOSettings) -> Void) {
    mutate { body(&$0.ioSettings) }
  }

  // MARK: - Local Import & TONE3000 Cache Registration

  /// Resolves the physical disk URL for a cached hardware gear photo thumbnail (if present).
  public func imageFileURL(for asset: ToneAssetDescriptor) -> URL? {
    guard let fileName = asset.imageFileName?.nonBlank else { return nil }
    let url = cacheRootURL.appendingPathComponent("img", isDirectory: true)
      .appendingPathComponent(Self.sanitizeFileName(fileName))
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  /// Persists a hardware photo thumbnail into `ToneCache/img/` and attaches it to one or more
  /// custom assets (e.g. all gain stages of a multi-stage TONE3000 pack sharing one image).
  @discardableResult
  public func saveAssetImage(
    _ data: Data, assetIDs: [String], fileKey: String? = nil, remoteURL: String? = nil
  ) -> URL? {
    guard !data.isEmpty, data.count <= 8 * 1024 * 1024, let firstID = assetIDs.first else {
      return nil
    }
    let imgDir = cacheRootURL.appendingPathComponent("img", isDirectory: true)
    try? FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)
    let fileName = "\(Self.sanitizeFileName(fileKey ?? firstID)).img"
    let dst = imgDir.appendingPathComponent(fileName)
    let idSet = Set(assetIDs)
    do {
      try data.write(to: dst, options: [.atomic])
      mutate { s in
        for idx in s.customAssets.indices where idSet.contains(s.customAssets[idx].id) {
          s.customAssets[idx].imageFileName = fileName
          if let remoteURL { s.customAssets[idx].remoteImageURL = remoteURL }
        }
      }
      return dst
    } catch {
      return nil
    }
  }

  /// Persists a hardware photo thumbnail into `ToneCache/img/` and attaches it to the custom asset.
  @discardableResult
  public func saveAssetImage(_ data: Data, assetID: String, remoteURL: String? = nil) -> URL? {
    saveAssetImage(data, assetIDs: [assetID], fileKey: assetID, remoteURL: remoteURL)
  }

  /// Imports raw bytes (`.nam` or `.wav`) safely into `ToneCache/` and registers a descriptor.
  public func saveAssetData(
    _ data: Data,
    suggestedFileName: String,
    name: String,
    author: String,
    kind: ToneAssetKind,
    architecture: String,
    sampleRate: Double = 48_000,
    inputLevelDbu: Double? = nil,
    toneID: String? = nil,
    modelID: String? = nil,
    summary: String = "",
    remoteImageURL: String? = nil,
    familyID: String? = nil,
    familyName: String? = nil,
    stageLabel: String? = nil,
    stageOrder: Int = 0
  ) throws -> ToneAssetDescriptor {
    let ext = kind == .ir ? "wav" : "nam"
    let baseSanitized = Self.sanitizeFileName(suggestedFileName)
    let stem = (baseSanitized as NSString).deletingPathExtension
    let digestHex = SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
    let uniqueTag = String(
      StableID.fnv1a64("\(toneID ?? "")|\(modelID ?? "")|\(name)|\(digestHex)").prefix(8))
    let safeName = "\(stem.isEmpty ? "tone" : stem)_\(uniqueTag).\(ext)"
    let subDir = kind == .ir ? "ir" : "nam"
    let targetDir = cacheRootURL.appendingPathComponent(subDir, isDirectory: true)
    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
    let dst = targetDir.appendingPathComponent(safeName)
    try data.write(to: dst, options: [.atomic])

    let id = toneID != nil ? "t3k.\(toneID!).\(modelID ?? uniqueTag)" : "import.\(uniqueTag)"
    let source: ToneAssetSource =
      toneID != nil
      ? .cached(fileName: safeName, toneID: toneID, modelID: modelID)
      : .imported(fileName: safeName)
    let resolvedFamilyID = familyID?.nonBlank ?? toneID.map { "tone3000.\($0)" }

    let descriptor = ToneAssetDescriptor(
      id: id,
      name: name.nonBlank ?? stem,
      author: author.nonBlank ?? "Imported",
      kind: kind,
      architecture: architecture,
      source: source,
      sampleRate: sampleRate,
      inputLevelDbu: inputLevelDbu,
      tags: toneID != nil ? ["TONE3000"] : ["Imported"],
      summaryZh: summary,
      summaryEn: summary,
      summaryJa: summary,
      remoteImageURL: remoteImageURL,
      familyID: resolvedFamilyID,
      familyName: familyName?.nonBlank,
      stageLabel: stageLabel?.nonBlank,
      stageOrder: stageOrder
    )
    mutate { s in
      s.customAssets.removeAll { $0.id == descriptor.id }
      s.customAssets.insert(descriptor, at: 0)
    }
    return descriptor
  }

  public func removeCustomAsset(id: String) {
    var fileToDelete: URL?
    var imageToDelete: URL?
    mutate { s in
      if let idx = s.customAssets.firstIndex(where: { $0.id == id }) {
        let a = s.customAssets.remove(at: idx)
        if let img = a.imageFileName?.nonBlank,
          !s.customAssets.contains(where: { $0.imageFileName == img })
        {
          imageToDelete = cacheRootURL.appendingPathComponent("img").appendingPathComponent(
            Self.sanitizeFileName(img))
        }
        switch a.source {
        case .cached(let fn, _, _), .imported(let fn):
          let sub = a.kind == .ir ? "ir" : "nam"
          fileToDelete = cacheRootURL.appendingPathComponent(sub).appendingPathComponent(
            Self.sanitizeFileName(fn))
        case .bundled:
          break
        }
      }
      // Clear any dangling references in saved custom presets (built-ins never reference custom
      // assets and remain immutable).
      for i in s.presets.indices where !s.presets[i].isBuiltIn {
        if s.presets[i].ampNamAssetID == id { s.presets[i].ampNamAssetID = nil }
        if s.presets[i].pedalNamAssetID == id { s.presets[i].pedalNamAssetID = nil }
        if s.presets[i].cabIrAssetID == id { s.presets[i].cabIrAssetID = nil }
      }
    }
    if let fileToDelete { try? FileManager.default.removeItem(at: fileToDelete) }
    if let imageToDelete { try? FileManager.default.removeItem(at: imageToDelete) }
  }

  /// Total disk bytes used by downloaded / imported `.nam` and `.wav` files.
  public func cacheSizeBytes() -> Int64 {
    guard
      let enumerator = FileManager.default.enumerator(
        at: cacheRootURL, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])
    else { return 0 }
    var total: Int64 = 0
    for case let url as URL in enumerator {
      if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
        total += Int64(size)
      }
    }
    return total
  }

  /// Strips path separators and unsafe characters to guarantee zero path traversal.
  public static func sanitizeFileName(_ raw: String) -> String {
    let base = (raw as NSString).lastPathComponent
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._- "))
    let cleaned = String(
      base.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
    ).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    return cleaned.isEmpty ? "tone_asset" : String(cleaned.prefix(80))
  }

  /// Blocks until all queued asynchronous JSON writes have finished flushing to disk.
  public func flush() {
    saveQueue.sync {}
  }

  // MARK: - v5 Legacy Built-In Arrangement Migration

  /// Remaps any retired v1.1–v1.3.3 built-in asset IDs inside stored custom presets to their pure
  /// TONE3000 NAM A2 / IR successors.
  @discardableResult
  static func remapLegacyAssetIDs(_ presets: inout [TonePreset]) -> Bool {
    var changed = false
    for idx in presets.indices {
      if let id = presets[idx].ampNamAssetID,
        let mapped = TonePackCatalog.migratedLegacyAssetID(id)
      {
        presets[idx].ampNamAssetID = mapped
        changed = true
      }
      if let id = presets[idx].pedalNamAssetID,
        let mapped = TonePackCatalog.migratedLegacyAssetID(id)
      {
        presets[idx].pedalNamAssetID = mapped
        changed = true
      }
      if let id = presets[idx].cabIrAssetID,
        let mapped = TonePackCatalog.migratedLegacyAssetID(id)
      {
        presets[idx].cabIrAssetID = mapped
        changed = true
      }
    }
    return changed
  }

  /// Remaps any retired v1.1–v1.3.0 built-in preset UUIDs inside stored song arrangements to their
  /// closest v1.3.1 built-in preset successor.
  @discardableResult
  static func remapLegacyArrangementPresetIDs(
    _ arrangements: inout [String: SongToneArrangement]
  ) -> Bool {
    var changed = false
    for (trackID, var arr) in arrangements {
      var arrChanged = false
      if let defID = arr.defaultPresetID,
        let mapped = TonePackCatalog.migratedLegacyPresetID(defID)
      {
        arr.defaultPresetID = mapped
        if let name = TonePackCatalog.builtInPreset(id: mapped)?.name {
          arr.defaultPresetName = name
        }
        arrChanged = true
      }
      for idx in arr.sections.indices {
        if let pid = arr.sections[idx].presetID,
          let mapped = TonePackCatalog.migratedLegacyPresetID(pid)
        {
          arr.sections[idx].presetID = mapped
          if let name = TonePackCatalog.builtInPreset(id: mapped)?.name {
            arr.sections[idx].presetName = name
          }
          arrChanged = true
        }
      }
      if arrChanged {
        arrangements[trackID] = arr
        changed = true
      }
    }
    return changed
  }

  // MARK: - Persistence helpers

  private func withLock<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }

  private func mutate(_ body: (inout ToneStoreSnapshot) -> Void) {
    lock.lock()
    body(&state)
    persistLocked()
    lock.unlock()
  }

  private func persistLocked() {
    guard let fileURL else { return }
    let snap = state
    saveQueue.async {
      try? FileManager.default.createDirectory(
        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      if let data = try? encoder.encode(snap) {
        try? data.write(to: fileURL, options: [.atomic])
      }
    }
  }
}

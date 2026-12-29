// Main-actor controller orchestrating MiniPlayer's NAM Guitar Tone Studio:
// presets, real-time C++20 DSP parameter push, background lock-free NAM/IR loading,
// audio route & feedback safety guard, Audient iD14 / RØDE AI-1 auto-recognition,
// TONE3000 OAuth 2.0 PKCE (ASWebAuthenticationSession), and Practice Mode preset binding.

import AVFoundation
import AuthenticationServices
import Combine
import Foundation
import SwiftUI
import UIKit

public struct AudioRouteSummary: Equatable, Sendable {
  public var inputName: String
  public var outputName: String
  public var isUSBInterface: Bool
  public var isWiredSafeOutput: Bool
  public var isBuiltInSpeaker: Bool
  public var sampleRateHz: Double
  public var roundTripLatencyMs: Double
  public var inputChannelCount: Int

  public static let disconnected = AudioRouteSummary(
    inputName: "",
    outputName: "Speaker",
    isUSBInterface: false,
    isWiredSafeOutput: false,
    isBuiltInSpeaker: true,
    sampleRateHz: 48_000,
    roundTripLatencyMs: 0,
    inputChannelCount: 1
  )
}

/// Isolated 30 Hz live-meter & chromatic tuner telemetry state. Kept separate from
/// `GuitarRigController` so high-frequency DSP metering never invalidates `PracticeToneStrip`,
/// `ToneQuickInlinePanel`, `ToneStudioView`'s signal chain / sliders, or `ScrollView` layouts
/// during 120 Hz ProMotion scrolling.
@MainActor
public final class GuitarTelemetry: ObservableObject {
  @Published public internal(set) var inputLevel: Float = 0
  @Published public internal(set) var inputPeakDb: Float = AudioMeterMath.silenceDb
  @Published public internal(set) var inputClipped = false
  @Published public internal(set) var outputLevel: Float = 0
  @Published public internal(set) var outputPeakDb: Float = AudioMeterMath.silenceDb
  @Published public internal(set) var limiterActive = false
  @Published public internal(set) var recordedDISeconds: Float = 0
  @Published public internal(set) var tunerNoteLabel = "--"
  @Published public internal(set) var tunerFrequencyHz: Float = 0
  @Published public internal(set) var tunerCents: Float = 0
  @Published public internal(set) var tunerValid = false

  public init() {}

  /// Applies meter updates only when values change beyond a perceptible epsilon, avoiding redundant
  /// `objectWillChange` broadcasts when idle or steady. Uses peak-hold dBFS ballistics
  /// (`AudioMeterMath.decayedDb`, 1.5 dB/tick fall-back on a logarithmic -60...0 dBFS scale).
  public func applyMeters(
    inputPeak: Float,
    outputPeak: Float,
    inputClipped: Bool,
    limiterActive: Bool,
    recordedDISeconds: Float
  ) {
    let nextInDb = AudioMeterMath.decayedDb(
      currentDb: inputPeakDb, incomingLinear: inputPeak)
    if abs(nextInDb - inputPeakDb) >= 0.2
      || (nextInDb <= AudioMeterMath.silenceDb && inputPeakDb != AudioMeterMath.silenceDb)
    {
      inputPeakDb = nextInDb
    }
    let nextIn = AudioMeterMath.normalizedLevel(fromDb: nextInDb)
    if abs(nextIn - inputLevel) >= 0.004 || (nextIn == 0 && inputLevel != 0) {
      inputLevel = nextIn
    }

    let nextOutDb = AudioMeterMath.decayedDb(
      currentDb: outputPeakDb, incomingLinear: outputPeak)
    if abs(nextOutDb - outputPeakDb) >= 0.2
      || (nextOutDb <= AudioMeterMath.silenceDb && outputPeakDb != AudioMeterMath.silenceDb)
    {
      outputPeakDb = nextOutDb
    }
    let nextOut = AudioMeterMath.normalizedLevel(fromDb: nextOutDb)
    if abs(nextOut - outputLevel) >= 0.004 || (nextOut == 0 && outputLevel != 0) {
      outputLevel = nextOut
    }

    if self.inputClipped != inputClipped { self.inputClipped = inputClipped }
    if self.limiterActive != limiterActive { self.limiterActive = limiterActive }
    if abs(recordedDISeconds - self.recordedDISeconds) >= 0.05
      || (recordedDISeconds == 0 && self.recordedDISeconds != 0)
    {
      self.recordedDISeconds = recordedDISeconds
    }
  }

  public func applyTuner(valid: Bool, frequencyHz: Float, noteLabel: String, cents: Float) {
    if tunerValid != valid { tunerValid = valid }
    guard valid else { return }
    if abs(frequencyHz - tunerFrequencyHz) >= 0.05 { tunerFrequencyHz = frequencyHz }
    if tunerNoteLabel != noteLabel { tunerNoteLabel = noteLabel }
    if abs(cents - tunerCents) >= 0.25 { tunerCents = cents }
  }

  public func resetLiveMeters() {
    if inputLevel != 0 { inputLevel = 0 }
    if inputPeakDb != AudioMeterMath.silenceDb { inputPeakDb = AudioMeterMath.silenceDb }
    if outputLevel != 0 { outputLevel = 0 }
    if outputPeakDb != AudioMeterMath.silenceDb { outputPeakDb = AudioMeterMath.silenceDb }
    if tunerValid { tunerValid = false }
  }

  public func clearClipLatches() {
    if inputClipped { inputClipped = false }
    if limiterActive { limiterActive = false }
  }
}

@MainActor
final class GuitarRigController: NSObject, ObservableObject {
  // MARK: - Published UI State

  let telemetry = GuitarTelemetry()
  /// Controlled by `RootView` (`tab == .tone && !showNowPlaying`) so hidden background meters skip
  /// SwiftUI updates while Practice Mode sheet is presented.
  var isMeterUIVisible = false

  @Published private(set) var presets: [TonePreset] = []
  @Published private(set) var customAssets: [ToneAssetDescriptor] = []
  @Published var editingPreset: TonePreset
  @Published var ioSettings: ToneIOSettings
  @Published private(set) var hasUnsavedChanges = false

  @Published private(set) var liveMonitorEnabled = false
  @Published var tunerVisible = false
  @Published var tunerMute = false { didSet { pushDSPParams() } }
  @Published var auditionMode: ToneAuditionMode = .liveInput
  @Published private(set) var isRecordingDI = false

  @Published private(set) var routeSummary: AudioRouteSummary = .disconnected
  @Published private(set) var feedbackSafetyBlocked = false
  @Published private(set) var activeAmpInfo: MiniPlayerNamModelInfo?
  @Published private(set) var activePedalInfo: MiniPlayerNamModelInfo?
  @Published private(set) var isLoadingAssets = false
  @Published private(set) var boundTrackPresetID: UUID?
  @Published private(set) var currentTrackArrangement: SongToneArrangement?
  @Published private(set) var activeArrangementSectionID: String?
  @Published var statusNotice: String?

  // TONE3000 state
  @Published var tone3000PublishableKey: String = ""
  @Published private(set) var tone3000SignedIn = false
  @Published private(set) var tone3000Loading = false
  @Published private(set) var tone3000Results: [Tone3000ToneSummary] = []
  @Published var tone3000Error: String?

  // MARK: - Dependencies

  let store: TonePresetStore
  let tone3000: Tone3000Client
  let ampEngine: MiniPlayerAmpEngine
  private weak var playback: PlaybackController?
  private let loadQueue = DispatchQueue(label: "miniplayer.tone.loader", qos: .userInitiated)
  private let tunerQueue = DispatchQueue(label: "miniplayer.tone.tuner", qos: .utility)
  private var meterTimer: Timer?
  private var gcTick = 0
  private var perfTick = 0
  private var perfReportTick = 0
  private var tunerTick = 0
  private var tunerInFlight = false
  private var lastMeterTickAt: CFAbsoluteTime = 0
  private var lastSpikeLogAt: CFAbsoluteTime = 0
  private var lastHitchLogAt: CFAbsoluteTime = 0
  private var activeAuthSession: ASWebAuthenticationSession?
  private var tone3000CatalogGeneration: UInt64 = 0
  private var tone3000AuthGeneration: UInt64 = 0
  private var cancellables: Set<AnyCancellable> = []
  private var lastLoadedAmpID: String?
  private var lastLoadedPedalID: String?
  private var lastLoadedIrID: String?
  private var lastRecalledTrackID: String?
  private var loadGeneration: UInt64 = 0
  private var lastEngineSampleRate: Double = 48_000
  private var manualOverrideSectionKey: String?
  private var activeSectionLevelOffsetDb: Float = 0
  private var activeSectionPan: Float = 0

  init(
    store: TonePresetStore = TonePresetStore(),
    tone3000: Tone3000Client = Tone3000Client(),
    playback: PlaybackController? = nil
  ) {
    self.store = store
    self.tone3000 = tone3000
    self.ampEngine = MiniPlayerAmpEngine(sampleRate: 48_000, maxBlockSize: 1024)
    self.playback = playback

    let loadedPresets = store.presets
    let initial =
      store.selectedPresetID.flatMap { id in loadedPresets.first { $0.id == id } }
      ?? loadedPresets.first
      ?? TonePackCatalog.builtInPresets[0]
    self.presets = loadedPresets
    self.customAssets = store.customAssets
    self.editingPreset = initial
    self.ioSettings = store.ioSettings
    self.tone3000PublishableKey = tone3000.publishableKey
    self.tone3000SignedIn = tone3000.isSignedIn

    super.init()

    playback?.audio.backingVolume = ioSettings.backingMixLevel
    playback?.audio.onAudioRouteChanged = { [weak self] event in
      Task { @MainActor in self?.handleAudioRouteChanged(event) }
    }

    if let playback {
      playback.sectionsProvider = { [weak self] trackID in
        guard let self else { return [] }
        if let arr = self.currentTrackArrangement, arr.trackID == trackID {
          return arr.sections
        }
        return self.store.arrangement(forTrackID: trackID)?.sections ?? []
      }
      // Keep Delay BPM sync and per-track TonePreset binding reactive to track changes.
      playback.$index
        .sink { [weak self] _ in
          Task { @MainActor in self?.syncWithCurrentTrack() }
        }
        .store(in: &cancellables)
      playback.$practiceState
        .map(\.preset.tonePresetID)
        .removeDuplicates()
        .sink { [weak self] boundID in
          Task { @MainActor in
            guard let self else { return }
            self.boundTrackPresetID = boundID
            self.handleBoundTonePresetChange(boundID)
          }
        }
        .store(in: &cancellables)
      boundTrackPresetID = playback.practiceState.preset.tonePresetID

      // Observe playhead synchronously on MainActor (eliminates out-of-order Task seek races).
      playback.clock.$positionMs
        .sink { [weak self] posMs in
          self?.evaluateArrangement(atMs: posMs)
        }
        .store(in: &cancellables)
    }

    refreshAudioRoute(autoRecognizeInterface: true)
    preloadBuiltInAuditionSamples()
    loadAssetsForEditingPreset(force: true)
    syncWithCurrentTrack()
    pushDSPParams()
  }

  // MARK: - Asset Catalog Helpers

  var allAssets: [ToneAssetDescriptor] { store.allAssets }
  var ampAssets: [ToneAssetDescriptor] {
    allAssets.filter { $0.kind == .amp || $0.kind == .fullRig }
  }
  var pedalAssets: [ToneAssetDescriptor] {
    allAssets.filter { $0.kind == .pedal }
  }
  var irAssets: [ToneAssetDescriptor] {
    allAssets.filter { $0.kind == .ir }
  }

  func asset(id: String?) -> ToneAssetDescriptor? {
    guard let id else { return nil }
    return store.asset(id: id)
  }

  func assetImageURL(for asset: ToneAssetDescriptor?) -> URL? {
    guard let asset else { return nil }
    return store.imageFileURL(for: asset)
  }

  /// Returns all gain/channel stages belonging to the same Gear Family as `asset`, sorted by
  /// `stageOrder`.
  func familyStages(for asset: ToneAssetDescriptor?, inSlot slot: ToneAssetKind)
    -> [ToneAssetDescriptor]
  {
    guard let asset else { return [] }
    let targetFamily = asset.effectiveFamilyID
    let pool: [ToneAssetDescriptor] = {
      switch slot {
      case .amp, .fullRig: return ampAssets
      case .pedal: return pedalAssets
      case .ir: return irAssets
      }
    }()
    return
      pool
      .filter { $0.effectiveFamilyID == targetFamily }
      .sorted {
        if $0.stageOrder != $1.stageOrder { return $0.stageOrder < $1.stageOrder }
        return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
      }
  }

  /// Switches to another capture stage within an Amp or Pedal slot. Stage loudness compensation
  /// (`stageGainCompensationDb`) is baked atomically into `SampleRateAdaptedNam` on `loadQueue` so
  /// the 20 ms crossfade stays volume-matched with zero pre-load spikes and zero drift on
  /// `ampOutputDb` / `driveLevelDb`.
  func selectStage(_ stage: ToneAssetDescriptor, inSlot slot: ToneAssetKind) {
    let wasFullRig = asset(id: editingPreset.ampNamAssetID)?.kind == .fullRig
    mutatePreset { p in
      switch slot {
      case .ir:
        p.cabIrAssetID = stage.id
        p.cabEnabled = true
      case .pedal:
        p.pedalNamAssetID = stage.id
        p.driveMode = .pedalNam
        p.driveEnabled = true
      case .fullRig:
        p.ampNamAssetID = stage.id
        p.ampEnabled = true
        p.cabEnabled = false
      case .amp:
        p.ampNamAssetID = stage.id
        p.ampEnabled = true
        if wasFullRig {
          p.cabEnabled = true
          if p.cabIrAssetID == nil {
            p.cabIrAssetID = "builtin.ir.fender_twin_c12n"
          }
        }
      }
    }
  }

  var activeArrangementSection: SongToneSection? {
    guard let arr = currentTrackArrangement, let sid = activeArrangementSectionID else {
      return nil
    }
    return arr.sections.first { $0.id == sid }
  }

  var currentTrackBPM: Double? { playback?.currentTrack?.bpm }

  var builtInPresets: [TonePreset] { presets.filter(\.isBuiltIn) }
  var customPresets: [TonePreset] { presets.filter { !$0.isBuiltIn } }
  var isEditingBuiltInPreset: Bool { editingPreset.isBuiltIn }

  var isActivePresetBoundToCurrentTrack: Bool {
    guard let boundID = boundTrackPresetID else { return false }
    let resolved = TonePackCatalog.migratedLegacyPresetID(boundID) ?? boundID
    return resolved == editingPreset.id
  }

  // MARK: - Preset Selection & Editing

  private var isRigAudioActive: Bool {
    liveMonitorEnabled || auditionMode != .liveInput
  }

  func selectPreset(id: UUID, fromAutoSwitch: Bool = false) {
    guard let found = presets.first(where: { $0.id == id }) else { return }
    if !fromAutoSwitch {
      if let arr = currentTrackArrangement, arr.autoSwitchEnabled {
        manualOverrideSectionKey = activeArrangementSectionID ?? "__default__"
      }
      // Clear section level/pan override when the user manually picks a preset.
      activeSectionLevelOffsetDb = 0
      activeSectionPan = 0
      store.selectPreset(id: id)
    }
    editingPreset = found
    hasUnsavedChanges = false
    VibeDiagnosticLog.shared.log(
      "GUITAR",
      "selectPreset name=\"\(found.name)\" auto=\(fromAutoSwitch) drive=\(found.driveMode.rawValue)(\(found.driveEnabled)) amp=\(found.ampNamAssetID ?? "none") pedal=\(found.pedalNamAssetID ?? "none") ir=\(found.cabIrAssetID ?? "none")"
    )
    if !fromAutoSwitch || isRigAudioActive {
      loadAssetsForEditingPreset(force: false)
    }
    pushDSPParams()
  }

  func stepPreset(by delta: Int) {
    guard !presets.isEmpty else { return }
    let idx = presets.firstIndex(where: { $0.id == editingPreset.id }) ?? 0
    let next = (idx + delta + presets.count) % presets.count
    selectPreset(id: presets[next].id)
  }

  func mutatePreset(_ body: (inout TonePreset) -> Void) {
    body(&editingPreset)
    recomputeDirtyFlag()
    loadAssetsForEditingPreset(force: false)
    pushDSPParams()
  }

  @discardableResult
  func saveCurrentPreset() -> Bool {
    guard !editingPreset.isBuiltIn, store.savePreset(editingPreset) else { return false }
    presets = store.presets
    hasUnsavedChanges = false
    return true
  }

  @discardableResult
  func saveAsNewPreset(name: String) -> TonePreset {
    duplicatePreset(editingPreset, newName: name)
  }

  @discardableResult
  func duplicatePreset(_ preset: TonePreset, newName: String) -> TonePreset {
    let created = store.duplicatePreset(preset, newName: newName)
    presets = store.presets
    editingPreset = created
    hasUnsavedChanges = false
    loadAssetsForEditingPreset(force: false)
    pushDSPParams()
    return created
  }

  @discardableResult
  func renamePreset(id: UUID, to name: String) -> Bool {
    guard store.renamePreset(id: id, to: name) else { return false }
    presets = store.presets
    if editingPreset.id == id, let fresh = presets.first(where: { $0.id == id }) {
      // Preserve unsaved DSP edits while updating the display name.
      editingPreset.name = fresh.name
      recomputeDirtyFlag()
    }
    return true
  }

  @discardableResult
  func renameCurrentPreset(to name: String) -> Bool {
    renamePreset(id: editingPreset.id, to: name)
  }

  @discardableResult
  func revertUnsavedChanges() -> Bool {
    guard
      let saved = store.preset(id: editingPreset.id)
        ?? TonePackCatalog.builtInPresets.first(where: { $0.id == editingPreset.id })
    else { return false }
    editingPreset = saved
    hasUnsavedChanges = false
    loadAssetsForEditingPreset(force: false)
    pushDSPParams()
    return true
  }

  func resetBuiltInCurrentPreset() {
    if let factory = store.resetBuiltInPreset(id: editingPreset.id) {
      presets = store.presets
      editingPreset = factory
      hasUnsavedChanges = false
      loadAssetsForEditingPreset(force: false)
      pushDSPParams()
    }
  }

  @discardableResult
  func deletePreset(id: UUID) -> Bool {
    guard store.deletePreset(id: id) else { return false }
    presets = store.presets
    if editingPreset.id == id,
      let next = store.selectedPresetID.flatMap({ sid in presets.first { $0.id == sid } })
        ?? presets.first
    {
      editingPreset = next
      hasUnsavedChanges = false
      loadAssetsForEditingPreset(force: false)
      pushDSPParams()
    }
    return true
  }

  func deleteCurrentPreset() -> Bool {
    deletePreset(id: editingPreset.id)
  }

  func toggleBindPresetToCurrentTrack() {
    guard let playback, playback.currentTrack != nil else { return }
    if isActivePresetBoundToCurrentTrack {
      playback.practice.setTonePresetID(nil)
    } else {
      playback.practice.setTonePresetID(editingPreset.id)
    }
  }

  private func recomputeDirtyFlag() {
    guard let saved = store.preset(id: editingPreset.id) else {
      hasUnsavedChanges = true
      return
    }
    var a = editingPreset
    var b = saved
    a.updatedAt = .distantPast
    b.updatedAt = .distantPast
    hasUnsavedChanges = (a != b)
  }

  private func syncWithCurrentTrack() {
    let trackID = playback?.currentTrack?.id
    if trackID != lastRecalledTrackID {
      lastRecalledTrackID = trackID
      activeArrangementSectionID = nil
      manualOverrideSectionKey = nil
      activeSectionLevelOffsetDb = 0
      activeSectionPan = 0
      currentTrackArrangement = trackID.flatMap { store.arrangement(forTrackID: $0) }
      if let arr = currentTrackArrangement, !arr.sections.isEmpty {
        evaluateArrangement(atMs: playback?.positionMs ?? 0)
      } else if let boundID = playback?.practiceState.preset.tonePresetID {
        handleBoundTonePresetChange(boundID)
      }
      playback?.syncPracticeLoop(atMs: playback?.positionMs ?? 0)
    }
    pushDSPParams()
  }

  private func handleBoundTonePresetChange(_ boundID: UUID?) {
    if let arr = currentTrackArrangement, arr.autoSwitchEnabled, !arr.sections.isEmpty {
      return
    }
    guard let rawID = boundID else { return }
    let resolvedID = TonePackCatalog.migratedLegacyPresetID(rawID) ?? rawID
    guard resolvedID != editingPreset.id else { return }
    if presets.contains(where: { $0.id == resolvedID }) {
      selectPreset(id: resolvedID, fromAutoSwitch: true)
    }
  }

  // MARK: - Song Tone Arrangement (Decoupled from Pure TonePreset)

  private func evaluateArrangement(atMs positionMs: Int64) {
    guard let arr = currentTrackArrangement, !arr.sections.isEmpty else {
      if activeArrangementSectionID != nil || activeSectionLevelOffsetDb != 0
        || activeSectionPan != 0
      {
        activeArrangementSectionID = nil
        activeSectionLevelOffsetDb = 0
        activeSectionPan = 0
        pushDSPParams()
      }
      return
    }
    let dur = max(playback?.durationMs ?? 0, playback?.currentTrack?.durationMs ?? 0)
    let displaySec = arr.sectionForLooping(atMs: positionMs, durationMs: dur)
    if !arr.autoSwitchEnabled {
      // Keep current section highlight in sync even when tone auto-switching is paused.
      let displayKey = displaySec?.id
      if activeArrangementSectionID != displayKey {
        activeArrangementSectionID = displayKey
      }
      if activeSectionLevelOffsetDb != 0 || activeSectionPan != 0 {
        activeSectionLevelOffsetDb = 0
        activeSectionPan = 0
        pushDSPParams()
      }
      return
    }
    let sec = arr.activeSection(atMs: positionMs) ?? displaySec
    let key = sec?.id ?? "__default__"
    guard key != activeArrangementSectionID else { return }

    activeArrangementSectionID = key
    if manualOverrideSectionKey != key {
      manualOverrideSectionKey = nil
    }
    activeSectionLevelOffsetDb = sec?.levelOffsetDb ?? 0
    activeSectionPan = sec?.pan ?? 0
    VibeDiagnosticLog.shared.log(
      "GUITAR",
      "arrangementSection label=\"\(sec?.label ?? "default")\" posMs=\(positionMs) muteTail=\(sec?.muteTail ?? false)"
    )
    if sec?.muteTail == true {
      ampEngine.clearSpaceTails()
    }
    guard manualOverrideSectionKey == nil else {
      pushDSPParams()
      return
    }
    if let target = arr.resolvePreset(for: sec, in: presets), target.id != editingPreset.id {
      selectPreset(id: target.id, fromAutoSwitch: true)
    } else {
      pushDSPParams()
    }
  }

  /// True when a section split divider can be added at `positionMs` (false at start, end, or too
  /// close to an existing divider).
  func canSplitSectionAt(positionMs: Int64, durationMs: Int64) -> Bool {
    SongToneArrangement.canSplit(
      sections: currentTrackArrangement?.sections ?? [],
      atMs: positionMs,
      durationMs: durationMs)
  }

  /// Adds a divider at the current playhead position (or `overridePositionMs` in tests), splitting
  /// the enclosing section into two contiguous sections. Returns the newly created right-hand
  /// section, or `nil` when splitting at the start/end or near an existing divider.
  @discardableResult
  func splitArrangementSectionAtPlayhead(
    overridePositionMs: Int64? = nil,
    overrideDurationMs: Int64? = nil
  ) -> SongToneSection? {
    guard let track = playback?.currentTrack, let playback else { return nil }
    let durationMs = overrideDurationMs ?? max(playback.durationMs, track.durationMs)
    let positionMs = overridePositionMs ?? playback.positionMs
    var arr =
      currentTrackArrangement
      ?? SongToneArrangement(
        trackID: track.id,
        trackTitle: track.displayTitle,
        trackArtist: track.displayArtist,
        bpm: track.bpm,
        defaultPresetID: editingPreset.id,
        defaultPresetName: editingPreset.name,
        autoSwitchEnabled: true,
        sections: []
      )
    let defaultPreset: TonePreset = {
      if let def = arr.resolvePreset(for: nil, in: presets) { return def }
      if let boundID = boundTrackPresetID {
        let resolvedID = TonePackCatalog.migratedLegacyPresetID(boundID) ?? boundID
        if let bound = presets.first(where: { $0.id == resolvedID }) { return bound }
      }
      return editingPreset
    }()
    guard
      let created = arr.splitSection(
        atMs: positionMs,
        durationMs: durationMs,
        defaultPreset: defaultPreset,
        newSectionPreset: editingPreset)
    else { return nil }
    store.saveArrangement(arr)
    currentTrackArrangement = arr
    activeArrangementSectionID = nil
    manualOverrideSectionKey = nil
    evaluateArrangement(atMs: positionMs)
    playback.syncPracticeLoop(atMs: positionMs)
    return created
  }

  func renameArrangementSection(id: String, to label: String) {
    guard let trimmed = label.nonBlank, var arr = currentTrackArrangement,
      let idx = arr.sections.firstIndex(where: { $0.id == id })
    else { return }
    arr.sections[idx].label = trimmed
    store.saveArrangement(arr)
    currentTrackArrangement = arr
  }

  func updateArrangementSectionPreset(id: String, preset: TonePreset) {
    guard var arr = currentTrackArrangement,
      let idx = arr.sections.firstIndex(where: { $0.id == id })
    else { return }
    arr.sections[idx].presetID = preset.id
    arr.sections[idx].presetName = preset.name
    store.saveArrangement(arr)
    currentTrackArrangement = arr
    if activeArrangementSectionID == id && arr.autoSwitchEnabled {
      manualOverrideSectionKey = nil
      selectPreset(id: preset.id, fromAutoSwitch: true)
    }
  }

  func toggleArrangementAutoSwitch() {
    guard let track = playback?.currentTrack else { return }
    var arr =
      currentTrackArrangement
      ?? SongToneArrangement(
        trackID: track.id,
        trackTitle: track.displayTitle,
        trackArtist: track.displayArtist,
        bpm: track.bpm,
        defaultPresetID: editingPreset.id,
        defaultPresetName: editingPreset.name,
        autoSwitchEnabled: false,
        sections: []
      )
    arr.autoSwitchEnabled.toggle()
    store.saveArrangement(arr)
    currentTrackArrangement = arr
    activeArrangementSectionID = nil
    manualOverrideSectionKey = nil
    evaluateArrangement(atMs: playback?.positionMs ?? 0)
  }

  func addArrangementSection(
    label: String, startMs: Int64, endMs: Int64, preset: TonePreset,
    levelOffsetDb: Float = 0, pan: Float = 0, muteTail: Bool = false
  ) {
    guard let track = playback?.currentTrack else { return }
    var arr =
      currentTrackArrangement
      ?? SongToneArrangement(
        trackID: track.id,
        trackTitle: track.displayTitle,
        trackArtist: track.displayArtist,
        bpm: track.bpm,
        defaultPresetID: editingPreset.id,
        defaultPresetName: editingPreset.name,
        autoSwitchEnabled: true,
        sections: []
      )
    let sec = SongToneSection(
      label: label.nonBlank ?? preset.name,
      startMs: startMs,
      endMs: endMs,
      presetID: preset.id,
      presetName: preset.name,
      levelOffsetDb: levelOffsetDb,
      pan: pan,
      muteTail: muteTail
    )
    arr.sections.append(sec)
    arr.sections.sort { $0.startMs < $1.startMs }
    store.saveArrangement(arr)
    currentTrackArrangement = arr
    activeArrangementSectionID = nil
    evaluateArrangement(atMs: playback?.positionMs ?? 0)
    playback?.syncPracticeLoop(atMs: playback?.positionMs ?? 0)
  }

  func deleteArrangementSection(id: String) {
    guard var arr = currentTrackArrangement else { return }
    arr.removeSectionAndMerge(id: id)
    if arr.sections.isEmpty {
      store.deleteArrangement(trackID: arr.trackID)
      currentTrackArrangement = nil
      activeArrangementSectionID = nil
      activeSectionLevelOffsetDb = 0
      activeSectionPan = 0
      pushDSPParams()
    } else {
      store.saveArrangement(arr)
      currentTrackArrangement = arr
      activeArrangementSectionID = nil
      evaluateArrangement(atMs: playback?.positionMs ?? 0)
    }
    playback?.syncPracticeLoop(atMs: playback?.positionMs ?? 0)
  }

  func jumpToArrangementSection(_ section: SongToneSection) {
    playback?.seek(toMs: section.startMs)
    manualOverrideSectionKey = nil
    activeArrangementSectionID = nil
    evaluateArrangement(atMs: section.startMs)
  }

  // MARK: - Store Reload & .playtone / .playarr Import-Export

  func reloadFromStore(selectPresetID: UUID? = nil) {
    presets = store.presets
    customAssets = store.customAssets
    if let selectPresetID, let hit = presets.first(where: { $0.id == selectPresetID }) {
      editingPreset = hit
      store.selectPreset(id: selectPresetID)
      hasUnsavedChanges = false
      loadAssetsForEditingPreset(force: false)
      pushDSPParams()
    } else if !hasUnsavedChanges,
      let refreshed = presets.first(where: { $0.id == editingPreset.id })
    {
      editingPreset = refreshed
      loadAssetsForEditingPreset(force: false)
      pushDSPParams()
    } else {
      recomputeDirtyFlag()
    }
  }

  func reloadArrangementsFromStore() {
    guard let trackID = playback?.currentTrack?.id else { return }
    currentTrackArrangement = store.arrangement(forTrackID: trackID)
    activeArrangementSectionID = nil
    manualOverrideSectionKey = nil
    evaluateArrangement(atMs: playback?.positionMs ?? 0)
    playback?.syncPracticeLoop(atMs: playback?.positionMs ?? 0)
  }

  func exportPresetsFile(onlyCurrent: Bool, embedCustomAssets: Bool = false) -> URL? {
    let target = onlyCurrent ? [editingPreset] : presets
    do {
      let data = try ToneInterchange.exportPresetsJSON(
        presets: target, store: store, embedCustomAssets: embedCustomAssets)
      let stem =
        onlyCurrent ? TonePresetStore.sanitizeFileName(editingPreset.name) : "Play_All_Presets"
      // Single `.playtone` extension matches exported UTI
      // (`com.miniplayer.app.playtone`).
      let outURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(stem).playtone")
      try data.write(to: outURL, options: [.atomic])
      return outURL
    } catch {
      statusNotice = error.localizedDescription
      return nil
    }
  }

  func exportCurrentArrangementFile() -> URL? {
    guard let track = playback?.currentTrack else { return nil }
    let arr =
      currentTrackArrangement
      ?? SongToneArrangement(
        trackID: track.id,
        trackTitle: track.displayTitle,
        trackArtist: track.displayArtist,
        bpm: track.bpm,
        defaultPresetID: editingPreset.id,
        defaultPresetName: editingPreset.name,
        autoSwitchEnabled: true,
        sections: []
      )
    do {
      let data = try ToneInterchange.exportArrangementsJSON(arrangements: [arr])
      let stem = TonePresetStore.sanitizeFileName(track.displayTitle)
      // Single `.playarr` extension matches exported UTI
      // (`com.miniplayer.app.playarr`).
      let outURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(stem).playarr")
      try data.write(to: outURL, options: [.atomic])
      return outURL
    } catch {
      statusNotice = error.localizedDescription
      return nil
    }
  }

  /// Fail-closed file reader off `@MainActor` (verifies regular file + 64 MB ceiling before
  /// reading).
  private nonisolated static func readBoundedFileData(at url: URL, maxBytes: Int = 64 * 1024 * 1024)
    throws -> Data
  {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let vals = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    guard vals.isRegularFile == true, let size = vals.fileSize, size > 0, size <= maxBytes else {
      throw NSError(
        domain: "MiniPlayerToneImport", code: 413,
        userInfo: [
          NSLocalizedDescriptionKey: L10n.t(.toneErrFileTooLarge, language: L10n.resolvedLanguage)
        ])
    }
    let data = try Data(contentsOf: url)
    guard data.count <= maxBytes else {
      throw NSError(
        domain: "MiniPlayerToneImport", code: 413,
        userInfo: [
          NSLocalizedDescriptionKey: L10n.t(.toneErrFileTooLarge, language: L10n.resolvedLanguage)
        ])
    }
    return data
  }

  func importInterchangeFile(
    url: URL, tracks: [Track], targetTrackID: String?, forceTargetTrack: Bool = false,
    language: ResolvedLanguage
  ) async -> (banner: String, importedPresets: Bool)? {
    guard url.isFileURL else { return nil }
    let storeRef = store
    do {
      let data = try await Task.detached(priority: .userInitiated) {
        try Self.readBoundedFileData(at: url)
      }.value
      let schema = ToneInterchange.detectSchema(in: data)
      if schema == PlayToneArrangementDocument.schemaV1 {
        let report = try await Task.detached(priority: .userInitiated) {
          try ToneInterchange.importArrangementsJSON(
            data, into: storeRef, tracks: tracks, targetTrackID: targetTrackID,
            forceTargetTrack: forceTargetTrack)
        }.value
        reloadArrangementsFromStore()
        return (
          L10n.f(
            .toneArrangementImportedBanner, language: language, report.importedArrangements.count),
          false
        )
      } else if schema == PlayTonePresetDocument.schemaV1 {
        let report = try await Task.detached(priority: .userInitiated) {
          try ToneInterchange.importPresetsJSON(
            data, into: storeRef, conflictPolicy: .keepBoth)
        }.value
        reloadFromStore(selectPresetID: report.importedPresets.first?.id)
        return (
          L10n.f(.tonePresetImportedBanner, language: language, report.importedPresets.count),
          true
        )
      } else {
        statusNotice = L10n.t(.toneErrUnsupportedSchema, language: language)
        return nil
      }
    } catch {
      statusNotice = error.localizedDescription
      return nil
    }
  }

  // MARK: - I/O Settings & Mix Balance

  func updateIOSettings(_ body: (inout ToneIOSettings) -> Void) {
    let oldBuffer = ioSettings.bufferFrames
    let oldOverride = ioSettings.allowSpeakerOverride
    store.updateIOSettings(body)
    ioSettings = store.ioSettings
    playback?.audio.backingVolume = ioSettings.backingMixLevel
    pushDSPParams()
    if oldBuffer != ioSettings.bufferFrames || oldOverride != ioSettings.allowSpeakerOverride {
      VibeDiagnosticLog.shared.log(
        "GUITAR",
        "ioSettingsChanged buf=\(ioSettings.bufferFrames)f allowSpk=\(ioSettings.allowSpeakerOverride) iface=\(ioSettings.interfacePreset.rawValue) inCh=\(ioSettings.inputChannel) live=\(liveMonitorEnabled)"
      )
    }

    if liveMonitorEnabled
      && (oldBuffer != ioSettings.bufferFrames
        || oldOverride != ioSettings.allowSpeakerOverride)
    {
      Task { await engageLiveGraph() }
    }
  }

  func selectInterfacePreset(_ preset: AudioInterfacePreset) {
    updateIOSettings { $0.applyInterfacePreset(preset) }
  }

  // MARK: - Live Monitoring, Feedback Safety & DI Audition Loop

  func toggleLiveMonitor() {
    if liveMonitorEnabled {
      setLiveMonitor(false)
    } else {
      setLiveMonitor(true)
    }
  }

  func setLiveMonitor(_ enabled: Bool) {
    refreshAudioRoute(autoRecognizeInterface: false)
    VibeDiagnosticLog.shared.log(
      "GUITAR",
      "setLiveMonitor enabled=\(enabled) buf=\(ioSettings.bufferFrames)f in=\"\(routeSummary.inputName)\" out=\"\(routeSummary.outputName)\" usb=\(routeSummary.isUSBInterface) wired=\(routeSummary.isWiredSafeOutput) sr=\(Int(routeSummary.sampleRateHz))"
    )
    if !enabled {
      flushRenderTelemetryIfNeeded(force: true, reason: "monitorOff")
      liveMonitorEnabled = false
      isRecordingDI = false
      feedbackSafetyBlocked = false
      pushDSPParams()
      updateAudioGraphState()
      return
    }

    // Feedback safety guard: block live high-gain output unless output is a safe wired/USB route
    // or the user explicitly enabled speaker override in I/O Settings.
    if isFeedbackUnsafeRoute && !ioSettings.allowSpeakerOverride {
      VibeDiagnosticLog.shared.log(
        "GUITAR", "setLiveMonitor blocked=feedbackSafety out=\"\(routeSummary.outputName)\"")
      feedbackSafetyBlocked = true
      liveMonitorEnabled = false
      pushDSPParams()
      return
    }

    feedbackSafetyBlocked = false
    Task {
      let granted = await requestRecordPermission()
      guard granted else {
        VibeDiagnosticLog.shared.log("GUITAR", "setLiveMonitor blocked=micPermissionDenied")
        self.statusNotice = L10n.t(.toneMicPermissionDenied, language: L10n.resolvedLanguage)
        return
      }
      self.refreshAudioRoute(autoRecognizeInterface: false)
      if self.isFeedbackUnsafeRoute && !self.ioSettings.allowSpeakerOverride {
        VibeDiagnosticLog.shared.log(
          "GUITAR",
          "setLiveMonitor blocked=feedbackSafetyPostPerm out=\"\(self.routeSummary.outputName)\"")
        self.feedbackSafetyBlocked = true
        self.liveMonitorEnabled = false
        self.pushDSPParams()
        return
      }
      self.auditionMode = .liveInput
      self.liveMonitorEnabled = true
      self.loadAssetsForEditingPreset(force: false)
      self.pushDSPParams()
      await self.engageLiveGraph(forceRebuild: false)
      // Re-verify AFTER `.playAndRecord` activates (catches Bluetooth A2DP -> .builtInReceiver
      // fallback).
      if self.liveMonitorEnabled && self.isFeedbackUnsafeRoute
        && !self.ioSettings.allowSpeakerOverride
      {
        VibeDiagnosticLog.shared.log(
          "GUITAR",
          "setLiveMonitor blocked=feedbackSafetyPostActivate out=\"\(self.routeSummary.outputName)\""
        )
        self.liveMonitorEnabled = false
        self.feedbackSafetyBlocked = true
        self.pushDSPParams()
        self.updateAudioGraphState()
      }
    }
  }

  private var isFeedbackUnsafeRoute: Bool {
    routeSummary.isBuiltInSpeaker || !routeSummary.isWiredSafeOutput
  }

  func setAuditionMode(_ mode: ToneAuditionMode) {
    if mode == .liveInput {
      auditionMode = .liveInput
      pushDSPParams()
      updateAudioGraphState()
      return
    }
    if mode == .recordedDI && telemetry.recordedDISeconds < 0.2 {
      return
    }
    auditionMode = mode
    loadAssetsForEditingPreset(force: false)
    pushDSPParams()
    Task {
      if liveMonitorEnabled {
        await engageLiveGraph()
      } else {
        await engageOfflineAuditionGraph()
      }
    }
  }

  func toggleRecordDI() {
    if isRecordingDI {
      isRecordingDI = false
      pushDSPParams()
      let m = ampEngine.readMetersAndResetClip(false)
      telemetry.recordedDISeconds = m.recordedDISeconds
      if telemetry.recordedDISeconds >= 0.3 {
        auditionMode = .recordedDI
        pushDSPParams()
      }
      updateAudioGraphState()
      return
    }
    Task {
      let granted = await requestRecordPermission()
      guard granted else {
        self.statusNotice = L10n.t(.toneMicPermissionDenied, language: L10n.resolvedLanguage)
        return
      }
      self.ampEngine.clearRecordedDI()
      self.telemetry.recordedDISeconds = 0
      self.auditionMode = .liveInput
      self.isRecordingDI = true
      self.pushDSPParams()
      await self.engageLiveGraph(forceRebuild: false)
    }
  }

  func clearRecordedDI() {
    isRecordingDI = false
    ampEngine.clearRecordedDI()
    telemetry.recordedDISeconds = 0
    if auditionMode == .recordedDI {
      auditionMode = .liveInput
    }
    pushDSPParams()
    updateAudioGraphState()
  }

  func toggleTuner() {
    tunerVisible.toggle()
    VibeDiagnosticLog.shared.log("GUITAR", "toggleTuner visible=\(tunerVisible)")
    if tunerVisible {
      Task {
        let granted = await requestRecordPermission()
        if granted && playback?.audio.guitarGraphMode != .liveInput {
          await engageLiveGraph()
        }
        startMeterTimerIfNeeded()
      }
    } else {
      tunerMute = false
      updateAudioGraphState()
    }
  }

  func clearInputClipLatch() {
    _ = ampEngine.readMetersAndResetClip(true)
    telemetry.clearClipLatches()
  }

  private func engageLiveGraph(forceRebuild: Bool = false) async {
    guard let audio = playback?.audio else { return }
    do {
      try await audio.engageGuitarRig(
        ampEngine: ampEngine,
        liveInput: true,
        bufferFrames: ioSettings.bufferFrames,
        allowSpeakerOverride: ioSettings.allowSpeakerOverride,
        forceRebuild: forceRebuild)
      refreshAudioRoute(autoRecognizeInterface: false)
      reloadAssetsIfSampleRateChanged()
      startMeterTimerIfNeeded()
    } catch {
      liveMonitorEnabled = false
      isRecordingDI = false
      statusNotice = error.localizedDescription
    }
  }

  private func engageOfflineAuditionGraph() async {
    guard let audio = playback?.audio else { return }
    do {
      try await audio.engageGuitarRig(
        ampEngine: ampEngine,
        liveInput: false,
        bufferFrames: ioSettings.bufferFrames,
        allowSpeakerOverride: true)
      refreshAudioRoute(autoRecognizeInterface: false)
      reloadAssetsIfSampleRateChanged()
      startMeterTimerIfNeeded()
    } catch {
      auditionMode = .liveInput
      statusNotice = error.localizedDescription
    }
  }

  private func reloadAssetsIfSampleRateChanged() {
    let sr = routeSummary.sampleRateHz
    if sr > 1000 && abs(sr - lastEngineSampleRate) > 100 {
      lastEngineSampleRate = sr
      preloadBuiltInAuditionSamples()
      loadAssetsForEditingPreset(force: true)
    }
  }

  private func preloadBuiltInAuditionSamples() {
    let pairs: [(MiniPlayerAuditionSource, URL)] = [
      ToneAuditionMode.builtInJRock,
      ToneAuditionMode.builtInLead,
      ToneAuditionMode.builtInBlues,
      ToneAuditionMode.builtInClean,
    ].compactMap { mode in
      guard let url = TonePackCatalog.bundledAuditionSampleURL(for: mode) else { return nil }
      return (mode.dspSource, url)
    }
    guard !pairs.isEmpty else { return }
    let engineRef = ampEngine
    loadQueue.async {
      for (src, url) in pairs {
        try? engineRef.loadAuditionSample(for: src, atPath: url.path)
      }
    }
  }

  private func updateAudioGraphState() {
    let needsLiveInput = liveMonitorEnabled || isRecordingDI || tunerVisible
    let needsOfflineAudition = !needsLiveInput && auditionMode != .liveInput
    if needsLiveInput {
      startMeterTimerIfNeeded()
      return
    }
    if needsOfflineAudition {
      Task { await engageOfflineAuditionGraph() }
      return
    }
    stopMeterTimer()
    playback?.audio.disengageGuitarRig()
  }

  private func requestRecordPermission() async -> Bool {
    await withCheckedContinuation { cont in
      AVAudioApplication.requestRecordPermission { ok in
        cont.resume(returning: ok)
      }
    }
  }

  // MARK: - Audio Route Monitoring

  func refreshAudioRoute(autoRecognizeInterface: Bool) {
    let session = AVAudioSession.sharedInstance()
    let route = session.currentRoute
    let inputPort = route.inputs.first
    let outputPort = route.outputs.first

    let inName = inputPort?.portName ?? ""
    let outName = outputPort?.portName ?? "Speaker"
    let isUSB =
      (inputPort?.portType == .usbAudio) || (outputPort?.portType == .usbAudio)
    let isWired =
      isUSB
      || outputPort?.portType == .headphones
      || outputPort?.portType == .lineOut
      || outputPort?.portType == .carAudio
    // Built-in speaker AND top earpiece (.builtInReceiver) both couple acoustically into iPhone
    // mics.
    let isBuiltIn =
      outputPort == nil
      || outputPort?.portType == .builtInSpeaker
      || outputPort?.portType == .builtInReceiver
    let sr = session.sampleRate > 1000 ? session.sampleRate : 48_000
    let rtlMs = (session.inputLatency + session.outputLatency + session.ioBufferDuration) * 1000.0
    let inCh = max(1, Int(session.inputNumberOfChannels))

    routeSummary = AudioRouteSummary(
      inputName: inName,
      outputName: outName,
      isUSBInterface: isUSB,
      isWiredSafeOutput: isWired,
      isBuiltInSpeaker: isBuiltIn,
      sampleRateHz: sr,
      roundTripLatencyMs: rtlMs,
      inputChannelCount: inCh
    )

    if autoRecognizeInterface && isUSB {
      let lower = (inName + " " + outName).lowercased()
      if lower.contains("id14") || lower.contains("audient") {
        if ioSettings.interfacePreset != .audientID14Mk2
          && ioSettings.interfacePreset != .audientID14Mk1
        {
          selectInterfacePreset(.audientID14Mk2)
        }
      } else if lower.contains("ai-1") || lower.contains("rode") || lower.contains("røde") {
        if ioSettings.interfacePreset != .rodeAI1 {
          selectInterfacePreset(.rodeAI1)
        }
      } else if lower.contains("scarlett") || lower.contains("focusrite") {
        if ioSettings.interfacePreset != .scarlettGen4 {
          selectInterfacePreset(.scarlettGen4)
        }
      }
    }
  }

  private func handleAudioRouteChanged(_ event: AudioRouteEvent) {
    refreshAudioRoute(autoRecognizeInterface: true)
    let needsLiveInput = liveMonitorEnabled || isRecordingDI || tunerVisible
    let sessionNeedsRebuild = playback?.audio.needsLiveGraphRebuildForCurrentSession() ?? true
    let shouldRebuildLive =
      needsLiveInput && (event.requiresLiveGraphRebuild || sessionNeedsRebuild)
    VibeDiagnosticLog.shared.log(
      "GUITAR",
      "handleRouteEvent kind=\(event.kind.rawValue) reason=\(event.reasonName) reqRebuild=\(event.requiresLiveGraphRebuild) sessionNeedsRebuild=\(sessionNeedsRebuild) rebuild=\(shouldRebuildLive) live=\(liveMonitorEnabled) in=\"\(routeSummary.inputName)\" out=\"\(routeSummary.outputName)\" sr=\(Int(routeSummary.sampleRateHz))"
    )
    if liveMonitorEnabled && isFeedbackUnsafeRoute && !ioSettings.allowSpeakerOverride {
      // USB audio interface or wired headphones unplugged while live! Immediately engage safety
      // mute.
      liveMonitorEnabled = false
      feedbackSafetyBlocked = true
      pushDSPParams()
      updateAudioGraphState()
    } else if shouldRebuildLive {
      // Re-bind inputNode to newly plugged interface format & sample rate cleanly.
      Task { await engageLiveGraph(forceRebuild: true) }
    } else if !needsLiveInput && auditionMode != .liveInput && event.requiresLiveGraphRebuild {
      Task { await engageOfflineAuditionGraph() }
    }
  }

  // MARK: - Background DSP Model / IR Loader (Zero UI Stutter, 20 ms Crossfade)

  private func loadAssetsForEditingPreset(force: Bool) {
    let ampID = editingPreset.ampNamAssetID
    let pedalID = (editingPreset.driveMode == .pedalNam) ? editingPreset.pedalNamAssetID : nil
    let irID = editingPreset.cabIrAssetID

    let needAmp = force || ampID != lastLoadedAmpID
    let needPedal = force || pedalID != lastLoadedPedalID
    let needIr = force || irID != lastLoadedIrID
    guard needAmp || needPedal || needIr else { return }

    lastLoadedAmpID = ampID
    lastLoadedPedalID = pedalID
    lastLoadedIrID = irID

    let ampAsset = ampID.flatMap { store.asset(id: $0) }
    let pedalAsset = pedalID.flatMap { store.asset(id: $0) }
    let ampURL = ampAsset.flatMap { store.resolveFileURL(for: $0) }
    let pedalURL = pedalAsset.flatMap { store.resolveFileURL(for: $0) }
    let ampCompDb = ampAsset?.stageGainCompensationDb ?? 0
    let pedalCompDb = pedalAsset?.stageGainCompensationDb ?? 0
    let irURL = irID.flatMap { store.asset(id: $0) }.flatMap { store.resolveFileURL(for: $0) }
    let engineRef = ampEngine
    loadGeneration &+= 1
    let gen = loadGeneration

    isLoadingAssets = true
    let loadStart = CFAbsoluteTimeGetCurrent()
    loadQueue.async { [weak self] in
      var loadedAmpInfo: MiniPlayerNamModelInfo?
      var loadedPedalInfo: MiniPlayerNamModelInfo?
      var errMsg: String?

      if needAmp {
        if let url = ampURL {
          do {
            loadedAmpInfo = try engineRef.loadAmpNam(
              atPath: url.path, stageCompensationDb: ampCompDb)
          } catch {
            errMsg = error.localizedDescription
          }
        } else {
          engineRef.clearAmpNam()
        }
      }
      if needPedal {
        if let url = pedalURL {
          do {
            loadedPedalInfo = try engineRef.loadPedalNam(
              atPath: url.path, stageCompensationDb: pedalCompDb)
          } catch {
            errMsg = error.localizedDescription
          }
        } else {
          engineRef.clearPedalNam()
        }
      }
      if needIr {
        if let url = irURL {
          do {
            try engineRef.loadCabIr(atPath: url.path)
          } catch {
            errMsg = error.localizedDescription
          }
        } else {
          engineRef.clearCabIr()
        }
      }

      let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - loadStart) * 1000).rounded())
      let ampDesc =
        loadedAmpInfo.map {
          "\($0.architecture)(\(Int($0.sampleRate))Hz,w=\($0.weightCount))"
        } ?? (needAmp ? (ampID ?? "clear") : "keep")
      let pedalDesc =
        loadedPedalInfo.map {
          "\($0.architecture)(\(Int($0.sampleRate))Hz,w=\($0.weightCount))"
        } ?? (needPedal ? (pedalID ?? "clear") : "keep")
      VibeDiagnosticLog.shared.log(
        "GUITAR",
        "loadAssets done elapsedMs=\(elapsedMs) amp=\(ampDesc) pedal=\(pedalDesc) ir=\(needIr ? (irID ?? "clear") : "keep") err=\(errMsg ?? "none")"
      )

      DispatchQueue.main.async { [weak self] in
        guard let self, gen == self.loadGeneration else { return }
        if needAmp { self.activeAmpInfo = loadedAmpInfo }
        if needPedal { self.activePedalInfo = loadedPedalInfo }
        self.isLoadingAssets = false
        if let errMsg { self.statusNotice = errMsg }
      }
    }
  }

  private func pushDSPParams() {
    let params = editingPreset.toAmpParameters(
      io: ioSettings,
      monitorEnabled: liveMonitorEnabled,
      tunerMute: tunerVisible && tunerMute,
      auditionMode: auditionMode,
      recordDI: isRecordingDI,
      trackBPM: currentTrackBPM,
      sectionLevelOffsetDb: activeSectionLevelOffsetDb,
      sectionPan: activeSectionPan
    )
    ampEngine.updateParameters(params)
  }

  // MARK: - 30 Hz Metering, Off-Main Tuner & Real-Time Render Telemetry

  private func startMeterTimerIfNeeded() {
    guard meterTimer == nil else { return }
    lastMeterTickAt = CFAbsoluteTimeGetCurrent()
    perfTick = 0
    perfReportTick = 0
    let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.pollMeters() }
    }
    RunLoop.main.add(t, forMode: .common)
    meterTimer = t
  }

  private func stopMeterTimer() {
    flushRenderTelemetryIfNeeded(force: true, reason: "stopTimer")
    meterTimer?.invalidate()
    meterTimer = nil
    lastMeterTickAt = 0
    telemetry.resetLiveMeters()
  }

  private func pollMeters() {
    let now = CFAbsoluteTimeGetCurrent()
    if lastMeterTickAt > 0 {
      let gapMs = (now - lastMeterTickAt) * 1000.0
      if gapMs >= 120.0 && now - lastHitchLogAt >= 2.0 {
        lastHitchLogAt = now
        VibeDiagnosticLog.shared.log(
          "UI_HITCH",
          "meterTimerGapMs=\(Int(gapMs.rounded())) playing=\(playback?.isPlaying ?? false) live=\(liveMonitorEnabled) tuner=\(tunerVisible) meterUI=\(isMeterUIVisible)"
        )
      }
    }
    lastMeterTickAt = now

    let shouldPublishUI = isMeterUIVisible || tunerVisible || isRecordingDI
    if shouldPublishUI {
      let m = ampEngine.readMetersAndResetClip(false)
      telemetry.applyMeters(
        inputPeak: m.inputPeakLinear,
        outputPeak: m.outputPeakLinear,
        inputClipped: m.inputClipped,
        limiterActive: m.limiterActive,
        recordedDISeconds: m.recordedDISeconds)
      if isRecordingDI && !m.isRecordingDI && m.recordedDISeconds >= 14.9 {
        // Reached 15 s max DI capture; auto-stop and audition.
        toggleRecordDI()
      }

      if tunerVisible {
        tunerTick += 1
        // Run YIN pitch detection off `@MainActor` at ~15 Hz to eliminate main-thread stalls.
        if tunerTick >= 2 && !tunerInFlight {
          tunerTick = 0
          tunerInFlight = true
          let engineRef = ampEngine
          tunerQueue.async { [weak self] in
            let tr = engineRef.computeTunerReading()
            let label = tr.valid ? TunerNoteFormatter.noteLabel(midiNote: tr.midiNote) : "--"
            DispatchQueue.main.async { [weak self] in
              guard let self else { return }
              self.tunerInFlight = false
              guard self.tunerVisible else { return }
              self.telemetry.applyTuner(
                valid: tr.valid,
                frequencyHz: tr.frequencyHz,
                noteLabel: label,
                cents: tr.centsOffset)
            }
          }
        }
      }
    }

    perfTick += 1
    perfReportTick += 1
    if perfTick >= 30 {
      perfTick = 0
      // Check every 1 s for render overruns, late callback gaps, or USB pull errors.
      let peek = ampEngine.peekRenderTelemetry()
      let hasSpike = peek.overrunCount > 0 || peek.lateGapCount > 0 || peek.pullErrorCount > 0
      if hasSpike && now - lastSpikeLogAt >= 2.0 {
        lastSpikeLogAt = now
        perfReportTick = 0
        flushRenderTelemetryIfNeeded(force: true, reason: "spike")
      } else if perfReportTick >= 150 {
        perfReportTick = 0
        flushRenderTelemetryIfNeeded(force: false, reason: "periodic")
      }
    }

    gcTick += 1
    if gcTick >= 60 {
      gcTick = 0
      let engineRef = ampEngine
      loadQueue.async { engineRef.collectGarbage() }
    }
  }

  func flushRenderTelemetryIfNeeded(force: Bool, reason: String) {
    let snap = ampEngine.drainRenderTelemetry()
    guard snap.callbackCount > 0 else { return }
    let hasIssue = snap.overrunCount > 0 || snap.lateGapCount > 0 || snap.pullErrorCount > 0
    guard force || hasIssue || isRigAudioActive else { return }
    let tag = hasIssue ? "AUDIO_PERF_SPIKE" : "AUDIO_PERF"
    let mode = playback?.audio.guitarGraphMode.rawValue ?? "none"
    let ioBufMs = AVAudioSession.sharedInstance().ioBufferDuration * 1000.0
    let line = Self.formatRenderTelemetry(
      snap,
      reason: reason,
      mode: mode,
      ioBufMs: ioBufMs,
      isPlaying: playback?.isPlaying ?? false,
      stemsActive: playback?.audio.isStemPathEngaged ?? false,
      timePitchBypass: playback?.audio.isTimePitchBypassed ?? true)
    VibeDiagnosticLog.shared.log(tag, line)
  }

  nonisolated static func formatRenderTelemetry(
    _ t: MiniPlayerAmpRenderTelemetry,
    reason: String,
    mode: String,
    ioBufMs: Double,
    isPlaying: Bool,
    stemsActive: Bool,
    timePitchBypass: Bool
  ) -> String {
    let cb = max(UInt64(1), t.callbackCount)
    let avgUs = (t.renderTotalNs / cb) / 1000
    let maxUs = t.renderMaxNs / 1000
    let pullAvgUs = (t.pullTotalNs / cb) / 1000
    let pullMaxUs = t.pullMaxNs / 1000
    let procMaxUs = t.processMaxNs / 1000
    let pedalUs = t.pedalNamMaxNs / 1000
    let ampUs = t.ampNamMaxNs / 1000
    let cabUs = t.cabIrMaxNs / 1000
    let gapMaxUs = t.maxCallbackGapNs / 1000
    let sr = t.sampleRate > 1000 ? t.sampleRate : 48_000
    let budgetUs =
      t.lastFrames > 0 ? Int((Double(t.lastFrames) / sr * 1_000_000.0).rounded()) : 0
    return
      "why=\(reason) mode=\(mode) opt=\(t.dspOptimized ? 1 : 0) play=\(isPlaying ? 1 : 0) stems=\(stemsActive ? 1 : 0) tpBypass=\(timePitchBypass ? 1 : 0) sr=\(Int(sr)) ioBufMs=\(String(format: "%.2f", ioBufMs)) cb=\(t.callbackCount) frames=\(t.minFrames)..\(t.maxFrames) budgetUs=\(budgetUs) renderAvgUs=\(avgUs) renderMaxUs=\(maxUs) pullAvgUs=\(pullAvgUs) pullMaxUs=\(pullMaxUs) procMaxUs=\(procMaxUs) stageMaxUs(pedal=\(pedalUs),amp=\(ampUs),cab=\(cabUs)) overruns=\(t.overrunCount) near=\(t.nearOverrunCount) lateGaps=\(t.lateGapCount) maxGapUs=\(gapMaxUs) pullErr=\(t.pullErrorCount)(\(t.lastPullStatus)) xfade=\(t.xfadeCallbacks) resample=amp:\(t.ampResampling ? 1 : 0),pedal:\(t.pedalResampling ? 1 : 0) irTail=\(t.irTailPartitions)"
  }

  /// Snapshot lines appended to `AppModel.diagnosticsText()` for one-tap log export & Agent
  /// feedback.
  func diagnosticsLines() -> [String] {
    var lines: [String] = []
    if let audio = playback?.audio {
      lines.append("AudioSession: \(audio.audioSessionDiagnosticSummary())")
    }
    let ampLabel =
      activeAmpInfo.map { "\($0.architecture) \(Int($0.sampleRate))Hz w=\($0.weightCount)" }
      ?? (editingPreset.ampNamAssetID ?? "none")
    let pedalLabel =
      editingPreset.driveMode == .pedalNam
      ? (activePedalInfo.map { "\($0.architecture) \(Int($0.sampleRate))Hz w=\($0.weightCount)" }
        ?? (editingPreset.pedalNamAssetID ?? "none"))
      : editingPreset.driveMode.rawValue
    lines.append(
      "GuitarRig: live=\(liveMonitorEnabled) audition=\(auditionMode.rawValue) tuner=\(tunerVisible) reqBuf=\(ioSettings.bufferFrames)f preset=\"\(editingPreset.name)\" drive=\(editingPreset.driveEnabled ? pedalLabel : "off") amp=\(editingPreset.ampEnabled ? ampLabel : "off") ir=\(editingPreset.cabEnabled ? (editingPreset.cabIrAssetID ?? "none") : "off") route=\"\(routeSummary.inputName)\"->\"\(routeSummary.outputName)\" rtl=\(String(format: "%.1f", routeSummary.roundTripLatencyMs))ms"
    )
    let perf = ampEngine.peekRenderTelemetry()
    lines.append(
      "RenderPerf: opt=\(perf.dspOptimized ? 1 : 0) lifeCb=\(perf.lifetimeCallbacks) lifeOverruns=\(perf.lifetimeOverruns) lifeLateGaps=\(perf.lifetimeLateGaps) lifePullErr=\(perf.lifetimePullErrors) lifeMaxRenderUs=\(perf.lifetimeMaxRenderNs / 1000) lifeMaxGapUs=\(perf.lifetimeMaxGapNs / 1000) lastFrames=\(perf.lastFrames) resample=amp:\(perf.ampResampling ? 1 : 0),pedal:\(perf.pedalResampling ? 1 : 0) irTail=\(perf.irTailPartitions)"
    )
    return lines
  }

  // MARK: - Local File Import (.nam / .wav)

  func importLocalFile(url: URL, targetSlot: ToneAssetKind) {
    guard url.isFileURL else { return }
    let storeRef = store
    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let data = try await Task.detached(priority: .userInitiated) {
          try Self.readBoundedFileData(at: url)
        }.value
        let ext = url.pathExtension.lowercased()
        let isRiffWav =
          data.count >= 12 && data.prefix(4) == Data("RIFF".utf8)
          && data[8..<12] == Data("WAVE".utf8)
        let isIR = (ext == "wav") || isRiffWav
        let isNam = (ext == "nam") || (!isIR && data.first == UInt8(ascii: "{"))
        guard isIR || isNam else {
          self.statusNotice = L10n.t(
            .toneErrUnsupportedToneFile, language: L10n.resolvedLanguage)
          return
        }
        let resolvedKind: ToneAssetKind = isIR ? .ir : (targetSlot == .ir ? .amp : targetSlot)
        let stem = url.deletingPathExtension().lastPathComponent

        let asset = try storeRef.saveAssetData(
          data,
          suggestedFileName: url.lastPathComponent,
          name: stem,
          author: "Local File",
          kind: resolvedKind,
          architecture: isIR ? "IR WAV" : "NAM",
          summary: url.lastPathComponent
        )
        self.customAssets = storeRef.customAssets
        self.applyImportedAsset(asset, preferredSlot: resolvedKind)
      } catch {
        self.statusNotice = error.localizedDescription
      }
    }
  }

  func applyImportedAsset(_ asset: ToneAssetDescriptor, preferredSlot: ToneAssetKind? = nil) {
    let slot = preferredSlot ?? asset.kind
    let wasFullRig = self.asset(id: editingPreset.ampNamAssetID)?.kind == .fullRig
    mutatePreset { p in
      switch slot {
      case .ir:
        p.cabIrAssetID = asset.id
        p.cabEnabled = true
      case .pedal:
        p.pedalNamAssetID = asset.id
        p.driveMode = .pedalNam
        p.driveEnabled = true
      case .fullRig:
        p.ampNamAssetID = asset.id
        p.ampEnabled = true
        p.cabEnabled = false  // Full Rig already includes cabinet
      case .amp:
        p.ampNamAssetID = asset.id
        p.ampEnabled = true
        if wasFullRig {
          p.cabEnabled = true
          if p.cabIrAssetID == nil {
            p.cabIrAssetID = "builtin.ir.fender_twin_c12n"
          }
        }
      }
    }
  }

  func removeCustomAsset(id: String) {
    if let existing = store.asset(id: id), let imgURL = store.imageFileURL(for: existing) {
      ToneAssetImageMemoryCache.shared.invalidate(url: imgURL)
    }
    store.removeCustomAsset(id: id)
    customAssets = store.customAssets
    presets = store.presets
    var needsReload = false
    if editingPreset.ampNamAssetID == id {
      editingPreset.ampNamAssetID = nil
      lastLoadedAmpID = nil
      activeAmpInfo = nil
      needsReload = true
    }
    if editingPreset.pedalNamAssetID == id {
      editingPreset.pedalNamAssetID = nil
      lastLoadedPedalID = nil
      activePedalInfo = nil
      needsReload = true
    }
    if editingPreset.cabIrAssetID == id {
      editingPreset.cabIrAssetID = nil
      lastLoadedIrID = nil
      needsReload = true
    }
    if lastLoadedAmpID == id { lastLoadedAmpID = nil }
    if lastLoadedPedalID == id { lastLoadedPedalID = nil }
    if lastLoadedIrID == id { lastLoadedIrID = nil }
    if needsReload {
      loadAssetsForEditingPreset(force: true)
      pushDSPParams()
    }
    recomputeDirtyFlag()
  }

  // MARK: - TONE3000 OAuth 2.0 PKCE + REST

  func saveTone3000PublishableKey(_ key: String) {
    tone3000.publishableKey = key
    tone3000PublishableKey = tone3000.publishableKey
    tone3000Error = nil
  }

  func signOutTone3000() {
    tone3000CatalogGeneration &+= 1
    tone3000AuthGeneration &+= 1
    let session = activeAuthSession
    activeAuthSession = nil
    session?.cancel()
    tone3000.signOut()
    tone3000SignedIn = false
    tone3000Loading = false
    tone3000Results = []
    tone3000Error = nil
  }

  private func syncTone3000SignedInState() {
    let signedIn = tone3000.isSignedIn
    if tone3000SignedIn != signedIn {
      tone3000SignedIn = signedIn
      if !signedIn {
        tone3000Results = []
      }
    }
  }

  /// Launches `ASWebAuthenticationSession` for TONE3000 OAuth 2.0 PKCE (either Standard Sign-In or
  /// official `prompt=select_tone` picker).
  func startTone3000OAuth(
    selectToneFlow: Bool,
    format: String = "nam",
    onToneSelected: ((String) -> Void)? = nil
  ) {
    tone3000Error = nil
    let pkce = Tone3000PKCEPair.generate()
    let authURL: URL
    do {
      authURL = try tone3000.buildAuthorizeURL(
        pkce: pkce, selectToneFlow: selectToneFlow, format: format)
    } catch {
      tone3000Error = error.localizedDescription
      return
    }

    activeAuthSession?.cancel()
    let authGen = tone3000AuthGeneration
    var sessionRef: ASWebAuthenticationSession?
    let session = ASWebAuthenticationSession(
      url: authURL, callbackURLScheme: Tone3000Client.callbackScheme
    ) { [weak self] callbackURL, error in
      Task { @MainActor in
        guard let self else { return }
        if self.activeAuthSession === sessionRef {
          self.activeAuthSession = nil
        }
        guard self.tone3000AuthGeneration == authGen else { return }
        if let error {
          if (error as NSError).code != ASWebAuthenticationSessionError.canceledLogin.rawValue {
            self.tone3000Error = error.localizedDescription
          }
          return
        }
        guard let callbackURL else { return }
        do {
          let result = try Tone3000Client.parseCallbackURL(callbackURL, expectedState: pkce.state)
          self.tone3000Loading = true
          try await self.tone3000.exchangeCodeForToken(code: result.code, pkce: pkce)
          guard self.tone3000AuthGeneration == authGen else { return }
          self.tone3000SignedIn = self.tone3000.isSignedIn
          self.tone3000Loading = false
          if let selectedID = result.selectedToneID {
            onToneSelected?(selectedID)
          }
        } catch is CancellationError {
          guard self.tone3000AuthGeneration == authGen else { return }
          self.syncTone3000SignedInState()
          self.tone3000Loading = false
        } catch {
          guard self.tone3000AuthGeneration == authGen else { return }
          self.syncTone3000SignedInState()
          self.tone3000Loading = false
          self.tone3000Error = error.localizedDescription
        }
      }
    }
    sessionRef = session
    session.presentationContextProvider = self
    session.prefersEphemeralWebBrowserSession = false
    activeAuthSession = session
    if !session.start() {
      activeAuthSession = nil
      tone3000Error = "Unable to start OAuth sign-in session."
    }
  }

  func fetchTone3000Catalog(
    feed: Tone3000Feed, query: String, gear: Tone3000GearFilter
  ) async {
    tone3000CatalogGeneration &+= 1
    let gen = tone3000CatalogGeneration
    tone3000Error = nil
    tone3000Loading = true
    defer {
      if tone3000CatalogGeneration == gen {
        tone3000Loading = false
      }
    }
    do {
      let results = try await tone3000.fetchTones(feed: feed, query: query, gear: gear)
      guard tone3000CatalogGeneration == gen, !Task.isCancelled else { return }
      tone3000Results = results
      syncTone3000SignedInState()
    } catch is CancellationError {
      guard tone3000CatalogGeneration == gen else { return }
      syncTone3000SignedInState()
    } catch {
      guard tone3000CatalogGeneration == gen else { return }
      syncTone3000SignedInState()
      tone3000Error = error.localizedDescription
    }
  }

  func fetchTone3000Models(toneID: String) async throws -> [Tone3000ModelVariant] {
    do {
      let models = try await tone3000.fetchModels(toneID: toneID)
      syncTone3000SignedInState()
      return models
    } catch {
      syncTone3000SignedInState()
      throw error
    }
  }

  func fetchTone3000Detail(toneID: String) async throws -> Tone3000ToneSummary {
    do {
      let detail = try await tone3000.fetchToneDetail(id: toneID)
      syncTone3000SignedInState()
      return detail
    } catch {
      syncTone3000SignedInState()
      throw error
    }
  }

  private static func deriveStageLabel(toneTitle: String, variant: Tone3000ModelVariant) -> String {
    let raw = variant.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let title = toneTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    if raw.isEmpty || raw.lowercased() == title.lowercased() {
      return variant.sizeLabel
    }
    var trimmed = raw
    if trimmed.lowercased().hasPrefix(title.lowercased()) {
      trimmed = String(trimmed.dropFirst(title.count))
        .trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|/()[]"))
    }
    if trimmed.isEmpty { return variant.sizeLabel }
    return trimmed.count > 22 ? String(trimmed.prefix(21)) + "…" : trimmed
  }

  func downloadAndApplyTone3000Variant(
    tone: Tone3000ToneSummary,
    variant: Tone3000ModelVariant,
    preferredSlot: ToneAssetKind?
  ) async throws -> ToneAssetDescriptor {
    let data: Data
    do {
      data = try await tone3000.downloadModelData(variant: variant)
      syncTone3000SignedInState()
    } catch {
      syncTone3000SignedInState()
      throw error
    }
    let isRiffWav =
      data.count >= 12 && data.prefix(4) == Data("RIFF".utf8)
      && data[8..<12] == Data("WAVE".utf8)
    let isIR =
      (variant.fileExtension == "wav") || isRiffWav || (tone.isIR && variant.fileExtension != "nam")
    let kind: ToneAssetKind = {
      if isIR { return .ir }
      if tone.isFullRig { return .fullRig }
      if preferredSlot == .pedal { return .pedal }
      if preferredSlot == .amp { return .amp }
      return tone.inferredKind
    }()
    let stageLabel = Self.deriveStageLabel(toneTitle: tone.title, variant: variant)
    let displayTitle =
      variant.name.lowercased() == tone.title.lowercased()
      ? tone.title : "\(tone.title) (\(stageLabel))"
    let asset = try store.saveAssetData(
      data,
      suggestedFileName: "\(tone.title)_\(variant.sizeLabel).\(variant.fileExtension)",
      name: displayTitle,
      author: tone.creator,
      kind: kind,
      architecture: variant.architecture,
      toneID: tone.id,
      modelID: variant.id,
      summary: tone.description,
      remoteImageURL: tone.primaryImageURL?.absoluteString,
      familyID: "tone3000.\(tone.id)",
      familyName: tone.title,
      stageLabel: stageLabel,
      stageOrder: 0
    )
    customAssets = store.customAssets
    applyImportedAsset(asset, preferredSlot: kind)

    // Cache primary hardware gear photo asynchronously for offline display.
    if let imgURL = tone.primaryImageURL {
      let assetID = asset.id
      let fileKey = "t3k_\(tone.id)"
      let remoteStr = imgURL.absoluteString
      Task { [weak self] in
        guard let self else { return }
        if let imgData = try? await self.tone3000.downloadImageData(from: imgURL),
          let savedURL = self.store.saveAssetImage(
            imgData, assetIDs: [assetID], fileKey: fileKey, remoteURL: remoteStr)
        {
          ToneAssetImageMemoryCache.shared.invalidate(url: savedURL)
          self.customAssets = self.store.customAssets
        }
      }
    }
    return asset
  }

  /// Batch-downloads up to 6 multi-stage variants from a single TONE3000 Tone as one grouped Gear
  /// Family (`tone3000.<tone.id>`), caching the hardware photo once across all stages. Downloads
  /// all payloads before persisting atomically so partial failures or cancellations never desync
  /// `customAssets` or leave orphaned files.
  func downloadAndApplyTone3000Pack(
    tone: Tone3000ToneSummary,
    variants: [Tone3000ModelVariant],
    preferredSlot: ToneAssetKind?,
    onProgress: @escaping @MainActor (Int, Int) -> Void
  ) async throws -> [ToneAssetDescriptor] {
    var seen = Set<String>()
    let chosen = Array(variants.filter { seen.insert($0.id).inserted }.prefix(6))
    guard !chosen.isEmpty else { return [] }
    let total = chosen.count

    var downloaded: [(variant: Tone3000ModelVariant, data: Data)] = []
    downloaded.reserveCapacity(total)
    for (idx, variant) in chosen.enumerated() {
      try Task.checkCancellation()
      onProgress(idx + 1, total)
      let data: Data
      do {
        data = try await tone3000.downloadModelData(variant: variant)
        syncTone3000SignedInState()
      } catch {
        syncTone3000SignedInState()
        throw error
      }
      downloaded.append((variant, data))
    }
    try Task.checkCancellation()

    var saved: [ToneAssetDescriptor] = []
    saved.reserveCapacity(total)
    for (idx, item) in downloaded.enumerated() {
      let variant = item.variant
      let data = item.data
      let isRiffWav =
        data.count >= 12 && data.prefix(4) == Data("RIFF".utf8)
        && data[8..<12] == Data("WAVE".utf8)
      let isIR =
        (variant.fileExtension == "wav") || isRiffWav
        || (tone.isIR && variant.fileExtension != "nam")
      let kind: ToneAssetKind = {
        if isIR { return .ir }
        if tone.isFullRig { return .fullRig }
        if preferredSlot == .pedal { return .pedal }
        if preferredSlot == .amp { return .amp }
        return tone.inferredKind
      }()
      let stageLabel = Self.deriveStageLabel(toneTitle: tone.title, variant: variant)
      let displayTitle = "\(tone.title) (\(stageLabel))"
      let asset = try store.saveAssetData(
        data,
        suggestedFileName: "\(tone.title)_\(idx + 1)_\(variant.sizeLabel).\(variant.fileExtension)",
        name: displayTitle,
        author: tone.creator,
        kind: kind,
        architecture: variant.architecture,
        toneID: tone.id,
        modelID: variant.id,
        summary: tone.description,
        remoteImageURL: tone.primaryImageURL?.absoluteString,
        familyID: "tone3000.\(tone.id)",
        familyName: tone.title,
        stageLabel: stageLabel,
        stageOrder: idx
      )
      saved.append(asset)
    }

    customAssets = store.customAssets
    if !Task.isCancelled, let first = saved.first {
      applyImportedAsset(first, preferredSlot: first.kind)
    }

    if let imgURL = tone.primaryImageURL, !saved.isEmpty {
      let ids = saved.map(\.id)
      let fileKey = "t3k_\(tone.id)"
      let remoteStr = imgURL.absoluteString
      Task { [weak self] in
        guard let self else { return }
        if let imgData = try? await self.tone3000.downloadImageData(from: imgURL),
          let savedURL = self.store.saveAssetImage(
            imgData, assetIDs: ids, fileKey: fileKey, remoteURL: remoteStr)
        {
          ToneAssetImageMemoryCache.shared.invalidate(url: savedURL)
          self.customAssets = self.store.customAssets
        }
      }
    }
    return saved
  }
}

extension GuitarRigController: ASWebAuthenticationPresentationContextProviding {
  nonisolated func presentationAnchor(for session: ASWebAuthenticationSession)
    -> ASPresentationAnchor
  {
    MainActor.assumeIsolated {
      UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap(\.windows)
        .first(where: \.isKeyWindow) ?? UIWindow()
    }
  }
}

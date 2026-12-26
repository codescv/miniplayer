package com.miniplayer.app.core.tone

import android.content.Context
import android.media.AudioDeviceInfo
import android.net.Uri
import android.provider.OpenableColumns
import com.miniplayer.app.core.diag.AppDiagLog
import com.miniplayer.app.core.model.MediaItem
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.URI
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Complete UI-observable state for Amp Studio, Sheets, Practice Mode Tone strip, and TONE3000. */
data class GuitarRigUiState(
    val presets: List<TonePreset> = TonePackCatalog.builtInPresets,
    val customAssets: List<ToneAssetDescriptor> = emptyList(),
    val editingPreset: TonePreset = TonePackCatalog.builtInPresets.first(),
    val ioSettings: ToneIOSettings = ToneIOSettings(),
    val hasUnsavedChanges: Boolean = false,
    val liveMonitorEnabled: Boolean = false,
    val tunerVisible: Boolean = false,
    val tunerMute: Boolean = false,
    val auditionMode: ToneAuditionMode = ToneAuditionMode.LIVE_INPUT,
    val isRecordingDI: Boolean = false,
    val routeSummary: AudioRouteSummary = AudioRouteSummary.DISCONNECTED,
    val feedbackSafetyBlocked: Boolean = false,
    val activeAmpInfo: NativeNamModelInfo? = null,
    val activePedalInfo: NativeNamModelInfo? = null,
    val isLoadingAssets: Boolean = false,
    val boundTrackPresetId: String? = null,
    val currentTrackBpm: Double? = null,
    val currentTrackArrangement: SongToneArrangement? = null,
    val activeArrangementSectionId: String? = null,
    val pendingWebSelectedToneId: String? = null,
    val pendingPermissionAction: PendingMicAction? = null,
    val tone3000PublishableKey: String = "",
    val tone3000SignedIn: Boolean = false,
    val tone3000Loading: Boolean = false,
    val tone3000Results: List<Tone3000ToneSummary> = emptyList(),
    val tone3000Error: String? = null,
    val directUsbActive: Boolean = false,
    val directUsbDevice: DirectUsbDeviceInfo? = null,
    val directUsbStatusSummary: String = "",
) {
    val builtInPresets: List<TonePreset>
        get() = presets.filter { it.isBuiltIn }

    val customPresets: List<TonePreset>
        get() = presets.filter { !it.isBuiltIn }

    val isEditingBuiltInPreset: Boolean
        get() = editingPreset.isBuiltIn

    val activeArrangementSection: SongToneSection?
        get() {
            val arr = currentTrackArrangement ?: return null
            val sid = activeArrangementSectionId ?: return null
            return arr.sections.firstOrNull { it.id == sid }
        }

    val isActivePresetBoundToCurrentTrack: Boolean
        get() {
            val bound = boundTrackPresetId ?: return false
            val resolved = TonePackCatalog.migratedLegacyPresetId(bound) ?: TonePackCatalog.canonicalUuid(bound)
            return TonePackCatalog.canonicalUuid(resolved) == TonePackCatalog.canonicalUuid(editingPreset.id)
        }

    val isRigAudioActive: Boolean
        get() = liveMonitorEnabled || auditionMode != ToneAuditionMode.LIVE_INPUT
}

/**
 * Process-scoped orchestrator for MiniPlayer Android's NAM Guitar Amp Studio.
 *
 * Parity with iOS v1.4.3 `GuitarRigController`:
 * - Wait-free packed parameter push to C++20 `AmpSignalChain`
 * - Background `Dispatchers.IO` asset loading with monotonic `loadGeneration` & 20 ms crossfade
 * - Full Rig vs Amp Head Cabinet IR auto-toggle rule (P3)
 * - Direct AAudio full-duplex live monitoring + offline output-only DI audition
 * - Debounced 350 ms USB hot-plug / disconnect recovery state machine
 * - Android 14/15 `GuitarAudioService` microphone FGS lifecycle (Amendment A1)
 * - Isolated 30 Hz `GuitarTelemetryState` flow + off-main 15 Hz YIN tuner polling + RT perf telemetry
 * - Practice Mode per-track preset binding, BPM delay sync, and Song Tone Arrangement auto-switching
 * - TONE3000 OAuth PKCE (process-death safe) + v1 catalog + batch pack download
 * - `.playtone` / `.playarr` v1.1 interchange import/export
 */
class GuitarRigController(
    private val context: Context?,
    val store: TonePresetStore,
    val tone3000: Tone3000Client,
    val ampEngine: AmpEnginePort,
    private val routeMonitor: AudioRouteMonitorPort,
    private val scope: CoroutineScope,
    private val assetByteLoader: (String) -> ByteArray?,
    private val fgsController: GuitarFgsPort,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val audioControlDispatcher: CoroutineDispatcher =
        Executors.newSingleThreadExecutor { r ->
            Thread(r, "miniplayer-amp-audio-ctrl").apply { isDaemon = true }
        }.asCoroutineDispatcher(),
    private val routeDebounceMs: Long = 350L,
    private val meterPollIntervalMs: Long = 33L,
    private val inputEffectGuard: InputEffectGuardPort =
        context?.let { AndroidInputEffectGuard(it) } ?: NoOpInputEffectGuard,
    private val directUsbPort: DirectUsbAudioPort =
        context?.let { AndroidDirectUsbAudioHost(it) } ?: NoOpDirectUsbAudioPort,
) {
    private val _uiState: MutableStateFlow<GuitarRigUiState>
    val uiState: StateFlow<GuitarRigUiState>

    private val _telemetry = MutableStateFlow(GuitarTelemetryState())
    val telemetry: StateFlow<GuitarTelemetryState> = _telemetry.asStateFlow()

    private val _notices = MutableSharedFlow<ToneNotice>(extraBufferCapacity = 16)
    val notices: SharedFlow<ToneNotice> = _notices.asSharedFlow()

    private val _openOAuthUrlEvents = MutableSharedFlow<String>(extraBufferCapacity = 4)
    val openOAuthUrlEvents: SharedFlow<String> = _openOAuthUrlEvents.asSharedFlow()

    @Volatile
    var isMeterUIVisible: Boolean = false

    @Volatile
    private var isAppInForeground: Boolean = true

    private var playbackPort: GuitarPlaybackPort? = null
    private var playbackJobs: MutableList<Job> = mutableListOf()

    private var preferredUsbOutputDevice: AudioDeviceInfo? = null
    @Volatile private var activeStreamLiveInput: Boolean? = null
    @Volatile private var activeStreamInputDeviceId: Int = 0
    @Volatile private var activeStreamOutputDeviceId: Int = 0
    @Volatile private var activeStreamInputPreset: Int = 0
    @Volatile private var activeStreamInputPresetActual: Int = 0
    @Volatile private var activeStreamInputSessionId: Int = 0
    @Volatile private var activeStreamOutputExclusive: Boolean = false
    @Volatile private var directUsbSessionActive: Boolean = false
    @Volatile private var directUsbOpening: Boolean = false
    @Volatile private var activeDirectUsbHandle: DirectUsbConnectionHandle? = null
    @Volatile private var lastDirectUsbDiagLine: String = ""
    @Volatile private var directUsbPermissionRequestedForDeviceId: Int = -1
    @Volatile private var directUsbFallbackSuppressedIdentity: String? = null
    private val streamOpGen = AtomicLong(0L)
    private val tone3000CatalogGen = AtomicLong(0L)
    private val tone3000AuthGen = AtomicLong(0L)
    private var activeOAuthCallbackJob: Job? = null
    @Volatile private var streamRebuildPending: Boolean = false
    private var consecutiveHalClipPolls: Int = 0
    private var halAutoFallbackTriggered: Boolean = false
    private var consecutiveHotUsbPolls: Int = 0
    private var usbAutoPadApplied: Boolean = false
    private var usbAutoPadDeviceId: Int = 0
    private var statusRefreshInFlight: Boolean = false
    @Volatile private var lastInputEffectsSummary: String = ""
    @Volatile private var lastRecordingConfigSummary: String = ""
    @Volatile private var diagWindowRawInPeak: Float = 0f
    @Volatile private var diagWindowRawInRms: Float = 0f
    @Volatile private var diagWindowInPeak: Float = 0f
    @Volatile private var diagWindowOutPeak: Float = 0f
    @Volatile private var diagWindowInClip: Boolean = false
    @Volatile private var diagWindowLimHit: Boolean = false
    private var routeDebounceJob: Job? = null
    private var meterLoopJob: Job? = null
    private var tunerInFlight: Boolean = false

    private var lastLoadedAmpId: String? = null
    private var lastLoadedPedalId: String? = null
    private var lastLoadedIrId: String? = null
    private var lastRecalledTrackId: String? = null
    private var loadGeneration: Long = 0L
    private var lastEngineSampleRate: Double = 48_000.0
    private var manualOverrideSectionKey: String? = null
    private var activeSectionLevelOffsetDb: Float = 0f
    private var activeSectionPan: Float = 0f

    private var gcTick = 0
    private var perfTick = 0
    private var perfReportTick = 0
    private var tunerTick = 0
    private var lastMeterTickMs = 0L
    private var lastSpikeLogMs = 0L
    private var lastHitchLogMs = 0L

    init {
        val loadedPresets = store.presets
        val initial = store.selectedPresetId?.let { id ->
            val norm = TonePackCatalog.canonicalUuid(id)
            loadedPresets.firstOrNull { TonePackCatalog.canonicalUuid(it.id) == norm }
        } ?: loadedPresets.firstOrNull() ?: TonePackCatalog.builtInPresets.first()

        _uiState = MutableStateFlow(
            GuitarRigUiState(
                presets = loadedPresets,
                customAssets = store.customAssets,
                editingPreset = initial,
                ioSettings = store.ioSettings,
                pendingWebSelectedToneId = tone3000.pendingWebSelectedToneId,
                tone3000PublishableKey = tone3000.publishableKey,
                tone3000SignedIn = tone3000.isSignedIn,
            ),
        )
        uiState = _uiState.asStateFlow()

        routeMonitor.startMonitoring {
            scope.launch { onSystemAudioRouteChanged() }
        }
        directUsbPort.startDetachMonitoring { detachedDeviceId ->
            scope.launch { onDirectUsbPhysicallyDetached(detachedDeviceId) }
        }

        refreshAudioRoute(autoRecognizeInterface = true)
        preloadBuiltInAuditionSamples()
        loadAssetsForEditingPreset(force = true)
        pushDSPParams()
    }

    // MARK: - Lifecycle & Playback Port Binding (Amendment A4)

    fun setAppInForeground(inForeground: Boolean) {
        if (isAppInForeground == inForeground) return
        isAppInForeground = inForeground
        AppDiagLog.log(AppDiagLog.TAG_GUITAR, "appForeground=$inForeground")
        val s = _uiState.value
        val needsLiveInput = s.liveMonitorEnabled || s.isRecordingDI || s.tunerVisible
        if (!inForeground) {
            // Offline DI audition has no FGS; suspend its output stream cleanly in background.
            if (!needsLiveInput && s.auditionMode != ToneAuditionMode.LIVE_INPUT) {
                stopMeterLoop()
                streamOpGen.incrementAndGet()
                streamRebuildPending = false
                scope.launch(audioControlDispatcher) {
                    stopAllStreamsOnAudioControl()
                }
            }
        } else {
            refreshAudioRoute(autoRecognizeInterface = false)
            if (!needsLiveInput && s.auditionMode != ToneAuditionMode.LIVE_INPUT) {
                scope.launch { engageOfflineAuditionStream() }
            }
        }
    }

    fun bindPlaybackPort(port: GuitarPlaybackPort) {
        if (playbackPort === port) return
        unbindPlaybackPort()
        playbackPort = port

        port.setBackingVolume(_uiState.value.ioSettings.backingMixLevel)
        port.setPreferredAudioDevice(preferredUsbOutputDevice)
        port.registerSectionsProvider { trackId ->
            val current = _uiState.value.currentTrackArrangement
            if (current != null && current.trackId == trackId) {
                current.sections
            } else {
                store.arrangement(trackId)?.sections.orEmpty()
            }
        }

        playbackJobs += scope.launch {
            port.playbackSnapshot
                .map { it.currentItem?.itemId }
                .distinctUntilChanged()
                .collect { syncWithCurrentTrack() }
        }
        playbackJobs += scope.launch {
            port.practiceState
                .map { it.tonePresetId }
                .distinctUntilChanged()
                .collect { boundId ->
                    _uiState.update { it.copy(boundTrackPresetId = boundId) }
                    handleBoundTonePresetChange(boundId)
                }
        }
        playbackJobs += scope.launch {
            port.practiceState
                .map { state -> if (state.itemId > 0L) state.exactBpm else null }
                .distinctUntilChanged()
                .collect { bpm ->
                    val effectiveBpm = if (port.playbackSnapshot.value.currentItem != null) bpm else null
                    if (_uiState.value.currentTrackBpm != effectiveBpm) {
                        _uiState.update { it.copy(currentTrackBpm = effectiveBpm) }
                        pushDSPParams()
                    }
                }
        }
        playbackJobs += scope.launch {
            port.playbackSnapshot
                .map { it.positionMs }
                .distinctUntilChanged()
                .collect { posMs ->
                    evaluateArrangement(posMs)
                }
        }
        playbackJobs += scope.launch {
            port.playbackSnapshot
                .map { it.isPlaying }
                .distinctUntilChanged()
                .collect { playing ->
                    // If the output stream is EXCLUSIVE or Direct USB (which detaches snd-usb-audio),
                    // yield back to SHARED AAudio when a Practice Mode backing track starts playing.
                    if (playing && (activeStreamOutputExclusive || directUsbSessionActive) && activeStreamLiveInput != null) {
                        AppDiagLog.log(
                            AppDiagLog.TAG_GUITAR,
                            "exclusiveOutputYield backingPlay=true live=$activeStreamLiveInput directUsb=$directUsbSessionActive",
                        )
                        if (activeStreamLiveInput == true) {
                            engageLiveStream(forceRebuild = true)
                        } else {
                            engageOfflineAuditionStream(forceRebuild = true)
                        }
                    }
                }
        }

        val initialPractice = port.practiceState.value
        val hasTrack = port.playbackSnapshot.value.currentItem != null
        _uiState.update {
            it.copy(
                boundTrackPresetId = initialPractice.tonePresetId,
                currentTrackBpm = if (hasTrack && initialPractice.itemId > 0L) initialPractice.exactBpm else null,
            )
        }
        syncWithCurrentTrack()
    }

    fun unbindPlaybackPort(port: GuitarPlaybackPort? = null) {
        if (port != null && playbackPort !== port) return
        val existing = playbackPort ?: return
        existing.registerSectionsProvider(null)
        playbackJobs.forEach { it.cancel() }
        playbackJobs.clear()
        playbackPort = null
    }

    internal fun onMicForegroundServiceFailed() {
        scope.launch {
            val s = _uiState.value
            if (s.liveMonitorEnabled || s.isRecordingDI || s.tunerVisible) {
                _uiState.update {
                    it.copy(
                        liveMonitorEnabled = false,
                        isRecordingDI = false,
                        tunerVisible = false,
                    )
                }
                pushDSPParams()
                updateAudioStreamState()
                emitNotice(ToneNotice.MicFgsStartBlocked)
            }
        }
    }

    // MARK: - Asset Catalog Helpers

    val allAssets: List<ToneAssetDescriptor>
        get() = store.allAssets

    val ampAssets: List<ToneAssetDescriptor>
        get() = allAssets.filter { it.kind == ToneAssetKind.AMP || it.kind == ToneAssetKind.FULL_RIG }

    val pedalAssets: List<ToneAssetDescriptor>
        get() = allAssets.filter { it.kind == ToneAssetKind.PEDAL }

    val irAssets: List<ToneAssetDescriptor>
        get() = allAssets.filter { it.kind == ToneAssetKind.IR }

    fun asset(id: String?): ToneAssetDescriptor? = id?.let { store.asset(it) }

    fun assetImageFile(asset: ToneAssetDescriptor?): File? = asset?.let { store.imageFile(it) }

    fun familyStages(asset: ToneAssetDescriptor?, slot: ToneAssetKind): List<ToneAssetDescriptor> {
        if (asset == null) return emptyList()
        val targetFamily = asset.effectiveFamilyId
        val pool = when (slot) {
            ToneAssetKind.AMP, ToneAssetKind.FULL_RIG -> ampAssets
            ToneAssetKind.PEDAL -> pedalAssets
            ToneAssetKind.IR -> irAssets
        }
        return pool
            .filter { it.effectiveFamilyId == targetFamily }
            .sortedWith(
                compareBy<ToneAssetDescriptor> { it.stageOrder }
                    .thenBy(String.CASE_INSENSITIVE_ORDER) { it.name },
            )
    }

    /**
     * Switches to another capture stage within an Amp, Full Rig, Pedal, or Cab IR slot.
     *
     * **Enforces P3 Full Rig vs Amp Head Cabinet IR Rule**:
     * - Switching to `FULL_RIG` sets `cabEnabled = false` (cab is baked in).
     * - Switching from `FULL_RIG` to `AMP` sets `cabEnabled = true` and defaults null `cabIrAssetId`
     *   to `"builtin.ir.fender_twin_c12n"`.
     */
    fun selectStage(stage: ToneAssetDescriptor, slot: ToneAssetKind) {
        val currentAmpId = _uiState.value.editingPreset.ampNamAssetId
        val wasFullRig = asset(currentAmpId)?.kind == ToneAssetKind.FULL_RIG
        val effectiveSlot = if ((slot == ToneAssetKind.AMP || slot == ToneAssetKind.FULL_RIG) && stage.kind == ToneAssetKind.FULL_RIG) {
            ToneAssetKind.FULL_RIG
        } else if (slot == ToneAssetKind.FULL_RIG && stage.kind == ToneAssetKind.AMP) {
            ToneAssetKind.AMP
        } else {
            slot
        }
        mutatePreset { p ->
            when (effectiveSlot) {
                ToneAssetKind.IR -> p.copy(cabIrAssetId = stage.id, cabEnabled = true)
                ToneAssetKind.PEDAL -> p.copy(
                    pedalNamAssetId = stage.id,
                    driveMode = ToneDriveMode.PEDAL_NAM,
                    driveEnabled = true,
                )
                ToneAssetKind.FULL_RIG -> p.copy(
                    ampNamAssetId = stage.id,
                    ampEnabled = true,
                    cabEnabled = false,
                )
                ToneAssetKind.AMP -> p.copy(
                    ampNamAssetId = stage.id,
                    ampEnabled = true,
                    cabEnabled = if (wasFullRig) true else p.cabEnabled,
                    cabIrAssetId = if (wasFullRig && p.cabIrAssetId == null) {
                        TonePackCatalog.DEFAULT_CAB_IR_ASSET_ID
                    } else {
                        p.cabIrAssetId
                    },
                )
            }
        }
    }

    fun applyImportedAsset(asset: ToneAssetDescriptor, preferredSlot: ToneAssetKind? = null) {
        val slot = preferredSlot ?: asset.kind
        val wasFullRig = asset(_uiState.value.editingPreset.ampNamAssetId)?.kind == ToneAssetKind.FULL_RIG
        mutatePreset { p ->
            when (slot) {
                ToneAssetKind.IR -> p.copy(cabIrAssetId = asset.id, cabEnabled = true)
                ToneAssetKind.PEDAL -> p.copy(
                    pedalNamAssetId = asset.id,
                    driveMode = ToneDriveMode.PEDAL_NAM,
                    driveEnabled = true,
                )
                ToneAssetKind.FULL_RIG -> p.copy(
                    ampNamAssetId = asset.id,
                    ampEnabled = true,
                    cabEnabled = false,
                )
                ToneAssetKind.AMP -> p.copy(
                    ampNamAssetId = asset.id,
                    ampEnabled = true,
                    cabEnabled = if (wasFullRig) true else p.cabEnabled,
                    cabIrAssetId = if (wasFullRig && p.cabIrAssetId == null) {
                        TonePackCatalog.DEFAULT_CAB_IR_ASSET_ID
                    } else {
                        p.cabIrAssetId
                    },
                )
            }
        }
    }

    // MARK: - Preset Selection & Editing

    fun selectPreset(id: String, fromAutoSwitch: Boolean = false) {
        val norm = TonePackCatalog.canonicalUuid(id)
        val found = _uiState.value.presets.firstOrNull { TonePackCatalog.canonicalUuid(it.id) == norm } ?: return
        if (!fromAutoSwitch) {
            val arr = _uiState.value.currentTrackArrangement
            if (arr != null && arr.autoSwitchEnabled) {
                manualOverrideSectionKey = _uiState.value.activeArrangementSectionId ?: "__default__"
            }
            activeSectionLevelOffsetDb = 0f
            activeSectionPan = 0f
            store.selectPreset(found.id)
        }
        _uiState.update { it.copy(editingPreset = found, hasUnsavedChanges = false) }
        AppDiagLog.log(
            AppDiagLog.TAG_GUITAR,
            "selectPreset name=\"${found.name}\" auto=$fromAutoSwitch drive=${found.driveMode.wireName}(${found.driveEnabled}) amp=${found.ampNamAssetId ?: "none"} pedal=${found.pedalNamAssetId ?: "none"} ir=${found.cabIrAssetId ?: "none"}",
        )
        if (!fromAutoSwitch || _uiState.value.isRigAudioActive) {
            loadAssetsForEditingPreset(force = false)
        }
        pushDSPParams()
    }

    fun stepPreset(delta: Int) {
        val list = _uiState.value.presets
        if (list.isEmpty()) return
        val curId = TonePackCatalog.canonicalUuid(_uiState.value.editingPreset.id)
        val idx = list.indexOfFirst { TonePackCatalog.canonicalUuid(it.id) == curId }.coerceAtLeast(0)
        val next = ((idx + delta) % list.size + list.size) % list.size
        selectPreset(list[next].id)
    }

    fun mutatePreset(transform: (TonePreset) -> TonePreset) {
        val nextPreset = transform(_uiState.value.editingPreset)
        val dirty = computeDirtyFlag(nextPreset)
        _uiState.update { it.copy(editingPreset = nextPreset, hasUnsavedChanges = dirty) }
        loadAssetsForEditingPreset(force = false)
        pushDSPParams()
    }

    fun saveCurrentPreset(): Boolean {
        val cur = _uiState.value.editingPreset
        if (cur.isBuiltIn || !store.savePreset(cur)) return false
        _uiState.update {
            it.copy(
                presets = store.presets,
                hasUnsavedChanges = false,
            )
        }
        emitNotice(ToneNotice.PresetSaved(cur.name))
        return true
    }

    fun saveAsNewPreset(name: String): TonePreset = duplicatePreset(_uiState.value.editingPreset, name)

    fun duplicatePreset(preset: TonePreset, newName: String): TonePreset {
        val created = store.duplicatePreset(preset, newName)
        _uiState.update {
            it.copy(
                presets = store.presets,
                editingPreset = created,
                hasUnsavedChanges = false,
            )
        }
        loadAssetsForEditingPreset(force = false)
        pushDSPParams()
        emitNotice(ToneNotice.PresetSaved(created.name))
        return created
    }

    fun renamePreset(id: String, name: String): Boolean {
        if (!store.renamePreset(id, name)) return false
        val refreshedList = store.presets
        val norm = TonePackCatalog.canonicalUuid(id)
        _uiState.update { s ->
            if (TonePackCatalog.canonicalUuid(s.editingPreset.id) == norm) {
                val fresh = refreshedList.firstOrNull { TonePackCatalog.canonicalUuid(it.id) == norm }
                val updatedEditing = if (fresh != null) s.editingPreset.copy(name = fresh.name) else s.editingPreset
                s.copy(
                    presets = refreshedList,
                    editingPreset = updatedEditing,
                    hasUnsavedChanges = computeDirtyFlag(updatedEditing),
                )
            } else {
                s.copy(presets = refreshedList)
            }
        }
        return true
    }

    fun renameCurrentPreset(name: String): Boolean = renamePreset(_uiState.value.editingPreset.id, name)

    fun revertUnsavedChanges(): Boolean {
        val curId = _uiState.value.editingPreset.id
        val saved = store.preset(curId) ?: TonePackCatalog.builtInPreset(curId) ?: return false
        _uiState.update { it.copy(editingPreset = saved, hasUnsavedChanges = false) }
        loadAssetsForEditingPreset(force = false)
        pushDSPParams()
        emitNotice(ToneNotice.PresetReverted(saved.name))
        return true
    }

    fun resetBuiltInCurrentPreset() {
        val factory = store.resetBuiltInPreset(_uiState.value.editingPreset.id) ?: return
        _uiState.update {
            it.copy(
                presets = store.presets,
                editingPreset = factory,
                hasUnsavedChanges = false,
            )
        }
        loadAssetsForEditingPreset(force = false)
        pushDSPParams()
    }

    fun deletePreset(id: String): Boolean {
        if (!store.deletePreset(id)) return false
        val refreshed = store.presets
        val norm = TonePackCatalog.canonicalUuid(id)
        val wasEditing = TonePackCatalog.canonicalUuid(_uiState.value.editingPreset.id) == norm
        if (wasEditing) {
            val next = store.selectedPresetId?.let { sid ->
                val sn = TonePackCatalog.canonicalUuid(sid)
                refreshed.firstOrNull { TonePackCatalog.canonicalUuid(it.id) == sn }
            } ?: refreshed.firstOrNull()
            if (next != null) {
                _uiState.update {
                    it.copy(presets = refreshed, editingPreset = next, hasUnsavedChanges = false)
                }
                loadAssetsForEditingPreset(force = false)
                pushDSPParams()
            } else {
                _uiState.update { it.copy(presets = refreshed) }
            }
        } else {
            _uiState.update { it.copy(presets = refreshed) }
        }
        return true
    }

    fun deleteCurrentPreset(): Boolean = deletePreset(_uiState.value.editingPreset.id)

    fun toggleBindPresetToCurrentTrack() {
        val port = playbackPort ?: return
        if (port.playbackSnapshot.value.currentItem == null) return
        val s = _uiState.value
        if (s.isActivePresetBoundToCurrentTrack) {
            port.setTonePresetId(null)
        } else {
            port.setTonePresetId(s.editingPreset.id)
        }
    }

    private fun computeDirtyFlag(editing: TonePreset): Boolean {
        val saved = store.preset(editing.id) ?: return true
        return editing.copy(updatedAtEpochMs = 0L) != saved.copy(updatedAtEpochMs = 0L)
    }

    private fun syncWithCurrentTrack() {
        val port = playbackPort
        val item = port?.playbackSnapshot?.value?.currentItem
        val trackId = item?.itemId?.toString()
        val bpm = if (item != null && port.practiceState.value.itemId > 0L) {
            port.practiceState.value.exactBpm
        } else {
            null
        }
        if (trackId != lastRecalledTrackId) {
            lastRecalledTrackId = trackId
            manualOverrideSectionKey = null
            activeSectionLevelOffsetDb = 0f
            activeSectionPan = 0f
            val arr = trackId?.let { store.arrangement(it) }
            _uiState.update {
                it.copy(
                    currentTrackBpm = bpm,
                    currentTrackArrangement = arr,
                    activeArrangementSectionId = null,
                )
            }
            val posMs = port?.playbackSnapshot?.value?.positionMs ?: 0L
            val durMs = max(port?.playbackSnapshot?.value?.durationMs ?: 0L, item?.durationMs ?: 0L)
            if (arr != null && arr.sections.isNotEmpty()) {
                evaluateArrangement(posMs)
            } else {
                handleBoundTonePresetChange(port?.practiceState?.value?.tonePresetId)
            }
            port?.syncPracticeLoop(arr?.sections.orEmpty(), posMs, durMs)
        } else if (_uiState.value.currentTrackBpm != bpm) {
            _uiState.update { it.copy(currentTrackBpm = bpm) }
        }
        pushDSPParams()
    }

    private fun handleBoundTonePresetChange(boundId: String?) {
        val arr = _uiState.value.currentTrackArrangement
        if (arr != null && arr.autoSwitchEnabled && arr.sections.isNotEmpty()) return
        val raw = boundId.nonBlankOrNull() ?: return
        val resolved = TonePackCatalog.migratedLegacyPresetId(raw) ?: TonePackCatalog.canonicalUuid(raw)
        if (TonePackCatalog.canonicalUuid(_uiState.value.editingPreset.id) == TonePackCatalog.canonicalUuid(resolved)) {
            return
        }
        if (_uiState.value.presets.any { TonePackCatalog.canonicalUuid(it.id) == TonePackCatalog.canonicalUuid(resolved) }) {
            selectPreset(resolved, fromAutoSwitch = true)
        }
    }

    // MARK: - Song Tone Arrangement

    private fun evaluateArrangement(positionMs: Long) {
        val s = _uiState.value
        val arr = s.currentTrackArrangement
        if (arr == null || arr.sections.isEmpty()) {
            if (s.activeArrangementSectionId != null || activeSectionLevelOffsetDb != 0f || activeSectionPan != 0f) {
                activeSectionLevelOffsetDb = 0f
                activeSectionPan = 0f
                _uiState.update { it.copy(activeArrangementSectionId = null) }
                pushDSPParams()
            }
            return
        }
        val snap = playbackPort?.playbackSnapshot?.value
        val dur = max(snap?.durationMs ?: 0L, snap?.currentItem?.durationMs ?: 0L)
        val displaySec = arr.sectionForLooping(positionMs, dur)
        if (!arr.autoSwitchEnabled) {
            val displayKey = displaySec?.id
            if (s.activeArrangementSectionId != displayKey) {
                _uiState.update { it.copy(activeArrangementSectionId = displayKey) }
            }
            if (activeSectionLevelOffsetDb != 0f || activeSectionPan != 0f) {
                activeSectionLevelOffsetDb = 0f
                activeSectionPan = 0f
                pushDSPParams()
            }
            return
        }
        val sec = arr.activeSection(positionMs) ?: displaySec
        val key = sec?.id ?: "__default__"
        if (key == s.activeArrangementSectionId) return

        _uiState.update { it.copy(activeArrangementSectionId = key) }
        if (manualOverrideSectionKey != key) {
            manualOverrideSectionKey = null
        }
        activeSectionLevelOffsetDb = sec?.levelOffsetDb ?: 0f
        activeSectionPan = sec?.pan ?: 0f
        AppDiagLog.log(
            AppDiagLog.TAG_GUITAR,
            "arrangementSection label=\"${sec?.label ?: "default"}\" posMs=$positionMs muteTail=${sec?.muteTail ?: false}",
        )
        if (sec?.muteTail == true) {
            ampEngine.clearSpaceTails()
        }
        if (manualOverrideSectionKey != null) {
            pushDSPParams()
            return
        }
        val target = arr.resolvePreset(sec, s.presets)
        if (target != null && TonePackCatalog.canonicalUuid(target.id) != TonePackCatalog.canonicalUuid(s.editingPreset.id)) {
            selectPreset(target.id, fromAutoSwitch = true)
        } else {
            pushDSPParams()
        }
    }

    fun canSplitSectionAt(positionMs: Long, durationMs: Long): Boolean =
        SongToneArrangement.canSplit(
            sections = _uiState.value.currentTrackArrangement?.sections.orEmpty(),
            positionMs = positionMs,
            durationMs = durationMs,
        )

    fun splitArrangementSectionAtPlayhead(
        overridePositionMs: Long? = null,
        overrideDurationMs: Long? = null,
    ): SongToneSection? {
        val port = playbackPort ?: return null
        val snap = port.playbackSnapshot.value
        val track = snap.currentItem ?: return null
        val durationMs = overrideDurationMs ?: max(snap.durationMs, track.durationMs)
        val positionMs = overridePositionMs ?: snap.positionMs
        val s = _uiState.value
        val existingArr = s.currentTrackArrangement ?: SongToneArrangement(
            trackId = track.itemId.toString(),
            trackTitle = track.title,
            trackArtist = track.artist,
            bpm = s.currentTrackBpm,
            defaultPresetId = s.editingPreset.id,
            defaultPresetName = s.editingPreset.name,
            autoSwitchEnabled = true,
            sections = emptyList(),
        )
        val defaultPreset = existingArr.resolvePreset(null, s.presets)
            ?: s.boundTrackPresetId?.let { bid ->
                val resolved = TonePackCatalog.migratedLegacyPresetId(bid) ?: TonePackCatalog.canonicalUuid(bid)
                s.presets.firstOrNull { TonePackCatalog.canonicalUuid(it.id) == TonePackCatalog.canonicalUuid(resolved) }
            }
            ?: s.editingPreset

        val (updatedArr, created) = existingArr.splitSection(
            positionMs = positionMs,
            durationMs = durationMs,
            defaultPreset = defaultPreset,
            newSectionPreset = s.editingPreset,
        ) ?: return null

        store.saveArrangement(updatedArr)
        manualOverrideSectionKey = null
        _uiState.update {
            it.copy(currentTrackArrangement = updatedArr, activeArrangementSectionId = null)
        }
        evaluateArrangement(positionMs)
        port.syncPracticeLoop(updatedArr.sections, positionMs, durationMs)
        return created
    }

    fun renameArrangementSection(id: String, label: String) {
        val trimmed = label.nonBlankOrNull() ?: return
        val arr = _uiState.value.currentTrackArrangement ?: return
        if (arr.sections.none { it.id == id }) return
        val updated = arr.copy(
            sections = arr.sections.map { if (it.id == id) it.copy(label = trimmed) else it },
        )
        store.saveArrangement(updated)
        _uiState.update { it.copy(currentTrackArrangement = updated) }
    }

    fun updateArrangementSectionPreset(id: String, preset: TonePreset) {
        val arr = _uiState.value.currentTrackArrangement ?: return
        if (arr.sections.none { it.id == id }) return
        val updated = arr.copy(
            sections = arr.sections.map {
                if (it.id == id) it.copy(presetId = preset.id, presetName = preset.name) else it
            },
        )
        store.saveArrangement(updated)
        _uiState.update { it.copy(currentTrackArrangement = updated) }
        if (_uiState.value.activeArrangementSectionId == id && updated.autoSwitchEnabled) {
            manualOverrideSectionKey = null
            selectPreset(preset.id, fromAutoSwitch = true)
        }
    }

    fun toggleArrangementAutoSwitch() {
        val port = playbackPort ?: return
        val snap = port.playbackSnapshot.value
        val track = snap.currentItem ?: return
        val s = _uiState.value
        val base = s.currentTrackArrangement ?: SongToneArrangement(
            trackId = track.itemId.toString(),
            trackTitle = track.title,
            trackArtist = track.artist,
            bpm = s.currentTrackBpm,
            defaultPresetId = s.editingPreset.id,
            defaultPresetName = s.editingPreset.name,
            autoSwitchEnabled = false,
            sections = emptyList(),
        )
        val updated = base.copy(autoSwitchEnabled = !base.autoSwitchEnabled)
        store.saveArrangement(updated)
        manualOverrideSectionKey = null
        _uiState.update {
            it.copy(currentTrackArrangement = updated, activeArrangementSectionId = null)
        }
        evaluateArrangement(snap.positionMs)
    }

    fun deleteArrangementSection(id: String) {
        val arr = _uiState.value.currentTrackArrangement ?: return
        val updated = arr.removeSectionAndMerge(id) ?: return
        val snap = playbackPort?.playbackSnapshot?.value
        val posMs = snap?.positionMs ?: 0L
        val durMs = max(snap?.durationMs ?: 0L, snap?.currentItem?.durationMs ?: 0L)
        if (updated.sections.isEmpty()) {
            store.deleteArrangement(arr.trackId)
            activeSectionLevelOffsetDb = 0f
            activeSectionPan = 0f
            _uiState.update {
                it.copy(currentTrackArrangement = null, activeArrangementSectionId = null)
            }
            pushDSPParams()
            playbackPort?.syncPracticeLoop(emptyList(), posMs, durMs)
        } else {
            store.saveArrangement(updated)
            _uiState.update {
                it.copy(currentTrackArrangement = updated, activeArrangementSectionId = null)
            }
            evaluateArrangement(posMs)
            playbackPort?.syncPracticeLoop(updated.sections, posMs, durMs)
        }
    }

    fun jumpToArrangementSection(section: SongToneSection) {
        playbackPort?.seekTo(section.startMs)
        manualOverrideSectionKey = null
        _uiState.update { it.copy(activeArrangementSectionId = null) }
        evaluateArrangement(section.startMs)
    }

    // MARK: - Store Reload & .playtone / .playarr Import-Export (P2)

    fun reloadFromStore(selectPresetId: String? = null) {
        val refreshedPresets = store.presets
        val refreshedAssets = store.customAssets
        val cur = _uiState.value
        val selectedHit = selectPresetId?.let { sid ->
            val norm = TonePackCatalog.canonicalUuid(sid)
            refreshedPresets.firstOrNull { TonePackCatalog.canonicalUuid(it.id) == norm }
        }
        if (selectedHit != null) {
            store.selectPreset(selectedHit.id)
            _uiState.update {
                it.copy(
                    presets = refreshedPresets,
                    customAssets = refreshedAssets,
                    editingPreset = selectedHit,
                    hasUnsavedChanges = false,
                )
            }
            loadAssetsForEditingPreset(force = false)
            pushDSPParams()
        } else if (!cur.hasUnsavedChanges) {
            val curNorm = TonePackCatalog.canonicalUuid(cur.editingPreset.id)
            val refreshedEditing = refreshedPresets.firstOrNull { TonePackCatalog.canonicalUuid(it.id) == curNorm }
                ?: cur.editingPreset
            _uiState.update {
                it.copy(
                    presets = refreshedPresets,
                    customAssets = refreshedAssets,
                    editingPreset = refreshedEditing,
                )
            }
            loadAssetsForEditingPreset(force = false)
            pushDSPParams()
        } else {
            _uiState.update {
                it.copy(
                    presets = refreshedPresets,
                    customAssets = refreshedAssets,
                    hasUnsavedChanges = computeDirtyFlag(it.editingPreset),
                )
            }
        }
    }

    fun reloadArrangementsFromStore() {
        val port = playbackPort ?: return
        val snap = port.playbackSnapshot.value
        val track = snap.currentItem ?: return
        val arr = store.arrangement(track.itemId.toString())
        manualOverrideSectionKey = null
        _uiState.update {
            it.copy(currentTrackArrangement = arr, activeArrangementSectionId = null)
        }
        evaluateArrangement(snap.positionMs)
        val durMs = max(snap.durationMs, track.durationMs)
        port.syncPracticeLoop(arr?.sections.orEmpty(), snap.positionMs, durMs)
    }

    fun exportPresetsToCacheFile(
        onlyCurrent: Boolean,
        embedCustomAssets: Boolean = false,
        exportsDir: File? = context?.cacheDir?.let { File(it, "exports") },
    ): File? {
        val dir = exportsDir ?: return null
        val s = _uiState.value
        val target = if (onlyCurrent) listOf(s.editingPreset) else s.presets
        return runCatching {
            val data = ToneInterchange.exportPresetsJson(
                presets = target,
                store = store,
                embedCustomAssets = embedCustomAssets,
            )
            val stem = if (onlyCurrent) TonePresetStore.sanitizeFileName(s.editingPreset.name) else "Play_All_Presets"
            dir.mkdirs()
            val outFile = File(dir, "$stem.playtone")
            TonePresetStore.writeAtomically(outFile, data)
            outFile
        }.onFailure { err ->
            emitNotice(ToneNotice.RawError(err.message ?: "Export failed"))
        }.getOrNull()
    }

    fun exportCurrentArrangementToCacheFile(
        exportsDir: File? = context?.cacheDir?.let { File(it, "exports") },
    ): File? {
        val dir = exportsDir ?: return null
        val snap = playbackPort?.playbackSnapshot?.value ?: return null
        val track = snap.currentItem ?: return null
        val s = _uiState.value
        val arr = s.currentTrackArrangement ?: SongToneArrangement(
            trackId = track.itemId.toString(),
            trackTitle = track.title,
            trackArtist = track.artist,
            bpm = s.currentTrackBpm,
            defaultPresetId = s.editingPreset.id,
            defaultPresetName = s.editingPreset.name,
            autoSwitchEnabled = true,
            sections = emptyList(),
        )
        return runCatching {
            val data = ToneInterchange.exportArrangementsJson(listOf(arr))
            val stem = TonePresetStore.sanitizeFileName(track.title)
            dir.mkdirs()
            val outFile = File(dir, "$stem.playarr")
            TonePresetStore.writeAtomically(outFile, data)
            outFile
        }.onFailure { err ->
            emitNotice(ToneNotice.RawError(err.message ?: "Export failed"))
        }.getOrNull()
    }

    suspend fun importInterchangeBytes(
        data: ByteArray,
        tracks: List<ToneTrackDescriptor>,
        targetTrackId: String? = null,
        forceTargetTrack: Boolean = false,
    ): Boolean {
        if (data.isEmpty() || data.size > ToneInterchange.MAX_FILE_BYTES) {
            emitNotice(ToneNotice.FileTooLarge)
            return false
        }
        return try {
            val schema = ToneInterchange.detectSchema(data)
            when (schema) {
                PlayToneArrangementDocument.SCHEMA_V1 -> {
                    val report = withContext(ioDispatcher) {
                        ToneInterchange.importArrangementsJson(
                            data = data,
                            store = store,
                            tracks = tracks,
                            targetTrackId = targetTrackId,
                            forceTargetTrack = forceTargetTrack,
                        )
                    }
                    reloadArrangementsFromStore()
                    emitNotice(ToneNotice.ArrangementsImported(report.importedArrangements.size))
                    false
                }
                PlayTonePresetDocument.SCHEMA_V1 -> {
                    val report = withContext(ioDispatcher) {
                        ToneInterchange.importPresetsJson(
                            data = data,
                            store = store,
                            conflictPolicy = PlayToneImportConflictPolicy.KEEP_BOTH,
                            bundledAssetBytesResolver = assetByteLoader,
                        )
                    }
                    reloadFromStore(selectPresetId = report.importedPresets.firstOrNull()?.id)
                    emitNotice(ToneNotice.PresetsImported(report.importedPresets.size))
                    true
                }
                else -> {
                    emitNotice(ToneNotice.UnsupportedSchema)
                    false
                }
            }
        } catch (e: ToneInterchangeException.UnsupportedSchema) {
            emitNotice(ToneNotice.UnsupportedSchema)
            false
        } catch (t: Throwable) {
            emitNotice(ToneNotice.RawError(t.message ?: "Import failed"))
            false
        }
    }

    suspend fun importInterchangeUri(
        uri: Uri,
        tracks: List<MediaItem>,
        targetTrackId: String? = null,
        forceTargetTrack: Boolean = false,
    ): Boolean {
        val data = readBoundedUriBytes(uri) ?: return false
        return importInterchangeBytes(
            data = data,
            tracks = tracks.map(ToneTrackDescriptor::fromMediaItem),
            targetTrackId = targetTrackId,
            forceTargetTrack = forceTargetTrack,
        )
    }

    // MARK: - I/O Settings & Mix Balance

    fun updateIOSettings(transform: (ToneIOSettings) -> ToneIOSettings) {
        val old = _uiState.value.ioSettings
        store.updateIOSettings(transform)
        val updated = store.ioSettings
        _uiState.update { it.copy(ioSettings = updated) }
        playbackPort?.setBackingVolume(updated.backingMixLevel)
        pushDSPParams()
        val streamConfigChanged = old.bufferFrames != updated.bufferFrames ||
            old.allowSpeakerOverride != updated.allowSpeakerOverride ||
            old.inputPreset != updated.inputPreset ||
            old.experimentalDirectUsb != updated.experimentalDirectUsb
        if (streamConfigChanged) {
            AppDiagLog.log(
                AppDiagLog.TAG_GUITAR,
                "ioSettingsChanged buf=${updated.bufferFrames}f allowSpk=${updated.allowSpeakerOverride} " +
                    "inPreset=${updated.inputPreset.wireName} directUsb=${updated.experimentalDirectUsb} " +
                    "iface=${updated.interfacePreset.wireName} " +
                    "inCh=${updated.inputChannel} inGainDb=${String.format(Locale.US, "%.1f", updated.inputGainDb)} " +
                    "live=${_uiState.value.liveMonitorEnabled}",
            )
        }
        val curState = _uiState.value
        val needsLiveInput = curState.liveMonitorEnabled || curState.isRecordingDI || curState.tunerVisible
        if (!old.experimentalDirectUsb && updated.experimentalDirectUsb) {
            directUsbPermissionRequestedForDeviceId = -1
            directUsbFallbackSuppressedIdentity = null
            val dev = directUsbPort.findAudioDevice(curState.routeSummary.inputName)
            _uiState.update { it.copy(directUsbDevice = dev) }
            if (dev != null && !dev.hasPermission && !needsLiveInput) {
                requestDirectUsbPermission(dev.deviceId)
            }
        } else if (old.experimentalDirectUsb && !updated.experimentalDirectUsb) {
            directUsbFallbackSuppressedIdentity = null
            _uiState.update { it.copy(directUsbStatusSummary = "") }
        }
        if (needsLiveInput && streamConfigChanged) {
            scope.launch { engageLiveStream(forceRebuild = true) }
        }
    }

    fun selectInterfacePreset(preset: AudioInterfacePreset) {
        updateIOSettings { it.withInterfacePreset(preset) }
    }

    // MARK: - Live Monitoring, Feedback Safety, Mic Permission & DI Audition

    private val isFeedbackUnsafeRoute: Boolean
        get() {
            val r = _uiState.value.routeSummary
            return r.isBuiltInSpeaker || !r.isWiredSafeOutput
        }

    fun toggleLiveMonitor() {
        setLiveMonitor(!_uiState.value.liveMonitorEnabled)
    }

    fun setLiveMonitor(enabled: Boolean) {
        refreshAudioRoute(autoRecognizeInterface = false)
        val s = _uiState.value
        AppDiagLog.log(
            AppDiagLog.TAG_GUITAR,
            "setLiveMonitor enabled=$enabled buf=${s.ioSettings.bufferFrames}f in=\"${s.routeSummary.inputName}\" out=\"${s.routeSummary.outputName}\" usb=${s.routeSummary.isUSBInterface} wired=${s.routeSummary.isWiredSafeOutput} sr=${s.routeSummary.sampleRateHz.toInt()}",
        )
        if (!enabled) {
            flushRenderTelemetryIfNeeded(force = true, reason = "monitorOff")
            _uiState.update {
                it.copy(
                    liveMonitorEnabled = false,
                    isRecordingDI = false,
                    feedbackSafetyBlocked = false,
                    pendingPermissionAction = null,
                )
            }
            pushDSPParams()
            updateAudioStreamState()
            return
        }

        if (isFeedbackUnsafeRoute && !s.ioSettings.allowSpeakerOverride) {
            AppDiagLog.log(
                AppDiagLog.TAG_GUITAR,
                "setLiveMonitor blocked=feedbackSafety out=\"${s.routeSummary.outputName}\"",
            )
            _uiState.update {
                it.copy(feedbackSafetyBlocked = true, liveMonitorEnabled = false)
            }
            pushDSPParams()
            return
        }

        if (!fgsController.hasRecordAudioPermission()) {
            _uiState.update { it.copy(pendingPermissionAction = PendingMicAction.LIVE_MONITOR) }
            return
        }

        activateLiveMonitorAfterPermission()
    }

    fun onRecordAudioPermissionResult(granted: Boolean) {
        val pending = _uiState.value.pendingPermissionAction
        _uiState.update { it.copy(pendingPermissionAction = null) }
        if (!granted) {
            AppDiagLog.log(AppDiagLog.TAG_GUITAR, "micPermissionDenied pending=$pending")
            if (pending == PendingMicAction.TUNER) {
                _uiState.update { it.copy(tunerVisible = false, tunerMute = false) }
            }
            emitNotice(ToneNotice.MicPermissionDenied)
            return
        }
        when (pending) {
            PendingMicAction.LIVE_MONITOR -> activateLiveMonitorAfterPermission()
            PendingMicAction.RECORD_DI -> activateRecordDIAfterPermission()
            PendingMicAction.TUNER -> activateTunerAfterPermission()
            null -> Unit
        }
    }

    private fun activateLiveMonitorAfterPermission() {
        refreshAudioRoute(autoRecognizeInterface = false)
        val s = _uiState.value
        if (isFeedbackUnsafeRoute && !s.ioSettings.allowSpeakerOverride) {
            AppDiagLog.log(
                AppDiagLog.TAG_GUITAR,
                "setLiveMonitor blocked=feedbackSafetyPostPerm out=\"${s.routeSummary.outputName}\"",
            )
            _uiState.update { it.copy(feedbackSafetyBlocked = true, liveMonitorEnabled = false) }
            pushDSPParams()
            return
        }
        _uiState.update {
            it.copy(
                feedbackSafetyBlocked = false,
                auditionMode = ToneAuditionMode.LIVE_INPUT,
                liveMonitorEnabled = true,
            )
        }
        loadAssetsForEditingPreset(force = false)
        pushDSPParams()
        scope.launch {
            engageLiveStream(forceRebuild = false)
            // Re-verify after stream activation
            if (_uiState.value.liveMonitorEnabled && isFeedbackUnsafeRoute && !_uiState.value.ioSettings.allowSpeakerOverride) {
                AppDiagLog.log(
                    AppDiagLog.TAG_GUITAR,
                    "setLiveMonitor blocked=feedbackSafetyPostActivate out=\"${_uiState.value.routeSummary.outputName}\"",
                )
                _uiState.update { it.copy(liveMonitorEnabled = false, feedbackSafetyBlocked = true) }
                pushDSPParams()
                updateAudioStreamState()
            }
        }
    }

    fun setAuditionMode(mode: ToneAuditionMode) {
        if (mode == ToneAuditionMode.LIVE_INPUT) {
            _uiState.update { it.copy(auditionMode = ToneAuditionMode.LIVE_INPUT) }
            pushDSPParams()
            updateAudioStreamState()
            return
        }
        if (mode == ToneAuditionMode.RECORDED_DI && _telemetry.value.recordedDISeconds < 0.2f) {
            return
        }
        _uiState.update { it.copy(auditionMode = mode) }
        loadAssetsForEditingPreset(force = false)
        pushDSPParams()
        scope.launch {
            if (_uiState.value.liveMonitorEnabled) {
                engageLiveStream(forceRebuild = false)
            } else {
                engageOfflineAuditionStream()
            }
        }
    }

    fun toggleRecordDI() {
        if (_uiState.value.isRecordingDI) {
            _uiState.update { it.copy(isRecordingDI = false) }
            pushDSPParams()
            val m = ampEngine.readMeters(resetClip = false)
            _telemetry.update { it.copy(recordedDISeconds = m.recordedDISeconds) }
            if (m.recordedDISeconds >= 0.3f) {
                _uiState.update { it.copy(auditionMode = ToneAuditionMode.RECORDED_DI) }
                pushDSPParams()
            }
            updateAudioStreamState()
            return
        }
        if (!fgsController.hasRecordAudioPermission()) {
            _uiState.update { it.copy(pendingPermissionAction = PendingMicAction.RECORD_DI) }
            return
        }
        activateRecordDIAfterPermission()
    }

    private fun activateRecordDIAfterPermission() {
        ampEngine.clearRecordedDI()
        _telemetry.update { it.copy(recordedDISeconds = 0f) }
        _uiState.update {
            it.copy(
                auditionMode = ToneAuditionMode.LIVE_INPUT,
                isRecordingDI = true,
            )
        }
        pushDSPParams()
        scope.launch { engageLiveStream(forceRebuild = false) }
    }

    fun clearRecordedDI() {
        ampEngine.clearRecordedDI()
        _telemetry.update { it.copy(recordedDISeconds = 0f) }
        _uiState.update {
            it.copy(
                isRecordingDI = false,
                auditionMode = if (it.auditionMode == ToneAuditionMode.RECORDED_DI) {
                    ToneAuditionMode.LIVE_INPUT
                } else {
                    it.auditionMode
                },
            )
        }
        pushDSPParams()
        updateAudioStreamState()
    }

    fun toggleTuner() {
        val nextVisible = !_uiState.value.tunerVisible
        AppDiagLog.log(AppDiagLog.TAG_GUITAR, "toggleTuner visible=$nextVisible")
        if (!nextVisible) {
            _uiState.update { it.copy(tunerVisible = false, tunerMute = false) }
            pushDSPParams()
            updateAudioStreamState()
            return
        }
        _uiState.update { it.copy(tunerVisible = true) }
        if (!fgsController.hasRecordAudioPermission()) {
            _uiState.update { it.copy(pendingPermissionAction = PendingMicAction.TUNER) }
            return
        }
        activateTunerAfterPermission()
    }

    private fun activateTunerAfterPermission() {
        scope.launch {
            if (activeStreamLiveInput != true) {
                engageLiveStream(forceRebuild = false)
            }
            startMeterLoopIfNeeded()
        }
    }

    fun setTunerMute(muted: Boolean) {
        if (_uiState.value.tunerMute == muted) return
        _uiState.update { it.copy(tunerMute = muted) }
        pushDSPParams()
    }

    fun clearInputClipLatch() {
        ampEngine.readMeters(resetClip = true)
        consecutiveHalClipPolls = 0
        _telemetry.update { it.clearClipLatches() }
    }

    /**
     * One-tap recovery when an Android USB HAL applies MEMS mic boost / -0.5 dBFS soft-limiting
     * under `UNPROCESSED`: switches to clean `GENERIC`, resets extreme negative workaround pads
     * back to 0 dB, and clears clip latches.
     */
    fun switchToCleanUsbInput() {
        consecutiveHalClipPolls = 0
        consecutiveHotUsbPolls = 0
        usbAutoPadApplied = false
        val alreadyGeneric = _uiState.value.ioSettings.inputPreset == AndroidInputPreset.GENERIC
        if (!alreadyGeneric) {
            streamRebuildPending = true
        }
        updateIOSettings { cur ->
            cur.copy(
                inputPreset = AndroidInputPreset.GENERIC,
                inputGainDb = if (cur.inputGainDb <= -6f) 0f else cur.inputGainDb,
            )
        }
        clearInputClipLatch()
    }

    // MARK: - AAudio & Experimental Tier-0 Direct USB Stream Engagement (§2.4)

    fun requestDirectUsbPermission(deviceId: Int? = null) {
        val target = deviceId ?: directUsbPort.findAudioDevice(_uiState.value.routeSummary.inputName)?.deviceId
            ?: return
        directUsbPermissionRequestedForDeviceId = target
        directUsbPort.requestPermission(target) { granted ->
            scope.launch {
                val dev = directUsbPort.findAudioDevice(_uiState.value.routeSummary.inputName)
                _uiState.update { it.copy(directUsbDevice = dev) }
                AppDiagLog.log(
                    AppDiagLog.TAG_GUITAR,
                    "directUsbPermission devId=$target granted=$granted",
                )
                if (!granted) {
                    emitNotice(ToneNotice.DirectUsbPermissionDenied)
                } else {
                    directUsbFallbackSuppressedIdentity = null
                    val cur = _uiState.value
                    val needsLive = cur.liveMonitorEnabled || cur.isRecordingDI || cur.tunerVisible
                    if (needsLive && cur.ioSettings.experimentalDirectUsb) {
                        engageLiveStream(forceRebuild = true)
                    }
                }
            }
        }
    }

    private fun stopAllStreamsOnAudioControl(keepTransitionGuard: Boolean = false): Boolean {
        inputEffectGuard.release()
        ampEngine.stopAudioStream()
        val handle = activeDirectUsbHandle
        activeDirectUsbHandle = null
        val wasDirect = handle != null || directUsbSessionActive
        directUsbSessionActive = false
        if (!keepTransitionGuard) {
            directUsbOpening = false
        }
        if (handle != null) {
            runCatching { handle.close() }
        }
        activeStreamLiveInput = null
        activeStreamInputSessionId = 0
        activeStreamOutputExclusive = false
        return wasDirect
    }

    private suspend fun waitForAlsaUsbReattach(
        opGen: Long,
        fallbackRoute: AudioRouteSummary,
    ): AudioRouteSummary {
        var latest = routeMonitor.queryRoute(null).summary
        if (routeDebounceMs <= 0L) return latest
        // Poll up to 800 ms in 50 ms increments until Linux `snd-usb-audio` re-exposes
        // both input and wired-safe USB output to Android AudioManager.
        var elapsed = 0L
        while (elapsed < 800L && streamOpGen.get() == opGen) {
            if (latest.isUSBInterface && latest.isWiredSafeOutput && !latest.isBuiltInSpeaker) {
                return latest
            }
            delay(50L)
            elapsed += 50L
            latest = routeMonitor.queryRoute(null).summary
        }
        return if (streamOpGen.get() == opGen) latest else fallbackRoute
    }

    private fun resolveDirectUsbIdentity(
        route: AudioRouteSummary,
        device: DirectUsbDeviceInfo?,
    ): String? = when {
        device != null -> "usb:${device.deviceId}"
        route.isUSBInterface -> "route:${route.inputDeviceId}:${route.outputDeviceId}"
        else -> null
    }

    private sealed class DirectUsbEngageOutcome {
        data object NotAttempted : DirectUsbEngageOutcome()
        data class Active(val device: DirectUsbDeviceInfo) : DirectUsbEngageOutcome()
        data class NeedPermission(val device: DirectUsbDeviceInfo) : DirectUsbEngageOutcome()
        data class Fallback(val reason: String, val device: DirectUsbDeviceInfo? = null) : DirectUsbEngageOutcome()
        data class BackingYield(val reason: String) : DirectUsbEngageOutcome()
    }

    private data class LiveEngageResult(
        val status: NativeAudioStatus,
        val fxSummary: String,
        val directOutcome: DirectUsbEngageOutcome,
        val resolvedRoute: AudioRouteSummary,
    )

    private suspend fun engageLiveStream(forceRebuild: Boolean) {
        // Strict foreground-only FGS start (Amendment A1 / §2.5)
        if (!isAppInForeground && !fgsController.isRunning) {
            AppDiagLog.log(AppDiagLog.TAG_GUITAR, "engageLiveStream blocked: background without active FGS")
            _uiState.update {
                it.copy(liveMonitorEnabled = false, isRecordingDI = false, tunerVisible = false, directUsbActive = false)
            }
            pushDSPParams()
            emitNotice(ToneNotice.MicFgsStartBlocked)
            return
        }
        if (!fgsController.isRunning) {
            val started = fgsController.startIfAllowed()
            if (!started) {
                AppDiagLog.log(AppDiagLog.TAG_GUITAR, "engageLiveStream blocked: FGS start failed")
                _uiState.update {
                    it.copy(liveMonitorEnabled = false, isRecordingDI = false, tunerVisible = false, directUsbActive = false)
                }
                pushDSPParams()
                emitNotice(ToneNotice.MicFgsStartBlocked)
                return
            }
        }

        val initialRoute = _uiState.value.routeSummary
        val bufFrames = _uiState.value.ioSettings.bufferFrames
        val reqInPreset = _uiState.value.ioSettings.inputPreset.aaudioValue
        val backingPlaying = playbackPort?.playbackSnapshot?.value?.isPlaying == true
        val allowExclusiveOutput = !backingPlaying
        val directUsbEnabled = _uiState.value.ioSettings.experimentalDirectUsb
        val usbDeviceHint = directUsbPort.findAudioDevice(initialRoute.inputName)
        val currentUsbIdentity = resolveDirectUsbIdentity(initialRoute, usbDeviceHint)
        if (forceRebuild) {
            directUsbFallbackSuppressedIdentity = null
        } else if (directUsbFallbackSuppressedIdentity != null &&
            directUsbFallbackSuppressedIdentity != currentUsbIdentity
        ) {
            directUsbFallbackSuppressedIdentity = null
        }
        val directUsbFallbackSuppressed = currentUsbIdentity != null &&
            directUsbFallbackSuppressedIdentity == currentUsbIdentity
        val wantDirectUsb = directUsbEnabled &&
            !backingPlaying &&
            !directUsbFallbackSuppressed &&
            (initialRoute.isUSBInterface || directUsbSessionActive || usbDeviceHint != null)

        val alreadyRunningSame = !forceRebuild &&
            activeStreamLiveInput == true &&
            ampEngine.isAudioStreamRunning() &&
            !ampEngine.isAudioStreamDisconnected() &&
            directUsbSessionActive == wantDirectUsb &&
            (directUsbSessionActive || (
                activeStreamInputDeviceId == initialRoute.inputDeviceId &&
                    activeStreamOutputDeviceId == initialRoute.outputDeviceId &&
                    activeStreamInputPreset == reqInPreset
                ))

        if (alreadyRunningSame) {
            startMeterLoopIfNeeded()
            return
        }

        val opGen = streamOpGen.incrementAndGet()
        streamRebuildPending = true
        lastRecordingConfigSummary = ""
        val result = withContext(audioControlDispatcher) {
            directUsbOpening = true
            try {
                val wasDirect = stopAllStreamsOnAudioControl(keepTransitionGuard = true)
                if (streamOpGen.get() != opGen) {
                    return@withContext LiveEngageResult(
                        NativeAudioStatus.unavailable(),
                        "",
                        DirectUsbEngageOutcome.NotAttempted,
                        initialRoute,
                    )
                }

                var directOutcome: DirectUsbEngageOutcome = DirectUsbEngageOutcome.NotAttempted
                var needAlsaReattachDelay = wasDirect

                if (wantDirectUsb) {
                    when (val openRes = directUsbPort.openForDirectAudio(initialRoute.inputName)) {
                        is DirectUsbOpenResult.Opened -> {
                            val handle = openRes.handle
                            val usbStatus = ampEngine.startDirectUsbAudioStream(
                                usbFd = handle.fd,
                                rawDescriptors = handle.rawDescriptors,
                                bufferFrames = bufFrames,
                                preferredSampleRate = 48_000,
                            )
                            val diag = ampEngine.getDirectUsbDiagnostics()
                            if (usbStatus.running && streamOpGen.get() == opGen) {
                                activeDirectUsbHandle = handle
                                directUsbSessionActive = true
                                lastDirectUsbDiagLine =
                                    "ACTIVE dev=${handle.device.productName}(${handle.device.vidPidHex}) " +
                                        "claim=[${handle.claimedInterfacesSummary}] $diag"
                                val directRoute = buildDirectUsbRouteSummary(handle, usbStatus)
                                return@withContext LiveEngageResult(
                                    status = usbStatus,
                                    fxSummary = "directUsb(uac=${usbStatus.directUsbUacVersion},pkts=${usbStatus.directUsbPacketsPerUrb})",
                                    directOutcome = DirectUsbEngageOutcome.Active(handle.device),
                                    resolvedRoute = directRoute,
                                )
                            } else {
                                ampEngine.stopAudioStream()
                                runCatching { handle.close() }
                                needAlsaReattachDelay = true
                                if (streamOpGen.get() != opGen) {
                                    return@withContext LiveEngageResult(
                                        NativeAudioStatus.unavailable(),
                                        "",
                                        DirectUsbEngageOutcome.NotAttempted,
                                        initialRoute,
                                    )
                                }
                                val reason = usbStatus.errorMessage.ifBlank { "Direct USB ISO start failed" }
                                lastDirectUsbDiagLine =
                                    "FALLBACK dev=${handle.device.productName}(${handle.device.vidPidHex}) " +
                                        "claim=[${handle.claimedInterfacesSummary}] reason=\"$reason\" $diag"
                                AppDiagLog.log(AppDiagLog.TAG_GUITAR, "directUsbFallback $lastDirectUsbDiagLine")
                                directOutcome = DirectUsbEngageOutcome.Fallback(reason, handle.device)
                            }
                        }

                        is DirectUsbOpenResult.PermissionRequired -> {
                            lastDirectUsbDiagLine =
                                "PERMISSION_REQUIRED dev=${openRes.device.productName}(${openRes.device.vidPidHex})"
                            AppDiagLog.log(AppDiagLog.TAG_GUITAR, "directUsb $lastDirectUsbDiagLine")
                            directOutcome = DirectUsbEngageOutcome.NeedPermission(openRes.device)
                        }

                        is DirectUsbOpenResult.Unavailable -> {
                            if (openRes.detachedKernel) needAlsaReattachDelay = true
                            lastDirectUsbDiagLine = "UNAVAILABLE reason=\"${openRes.reason}\""
                            AppDiagLog.log(AppDiagLog.TAG_GUITAR, "directUsb $lastDirectUsbDiagLine")
                            directOutcome = DirectUsbEngageOutcome.Fallback(openRes.reason, openRes.device)
                        }
                    }
                } else if (directUsbEnabled && backingPlaying && (initialRoute.isUSBInterface || wasDirect)) {
                    lastDirectUsbDiagLine = "YIELD_FOR_BACKING_TRACK"
                    directOutcome = DirectUsbEngageOutcome.BackingYield("Backing track active (AAudio SHARED)")
                }

                val effectiveRoute = if (needAlsaReattachDelay) {
                    waitForAlsaUsbReattach(opGen, initialRoute)
                } else {
                    initialRoute
                }
                if (streamOpGen.get() != opGen) {
                    return@withContext LiveEngageResult(
                        NativeAudioStatus.unavailable(),
                        "",
                        directOutcome,
                        effectiveRoute,
                    )
                }
                val unsafeFallback = (effectiveRoute.isBuiltInSpeaker || !effectiveRoute.isWiredSafeOutput) &&
                    !_uiState.value.ioSettings.allowSpeakerOverride
                if (needAlsaReattachDelay && unsafeFallback) {
                    AppDiagLog.log(
                        AppDiagLog.TAG_GUITAR,
                        "directUsbFallbackAborted unsafeRouteAfterReattach out=\"${effectiveRoute.outputName}\"",
                    )
                    return@withContext LiveEngageResult(
                        NativeAudioStatus.unavailable("USB audio interface did not re-attach to system audio"),
                        "",
                        directOutcome,
                        effectiveRoute,
                    )
                }
                val reqInCh = effectiveRoute.inputChannelCount.coerceIn(1, 16)
                val inputFlags = computeInputFlags(effectiveRoute, allowExclusiveOutput = allowExclusiveOutput)
                val started = ampEngine.startAudioStream(
                    liveInput = true,
                    inputDeviceId = effectiveRoute.inputDeviceId,
                    outputDeviceId = effectiveRoute.outputDeviceId,
                    bufferFrames = bufFrames,
                    requestedInputChannels = reqInCh,
                    requestedInputPreset = reqInPreset,
                    inputFlags = inputFlags,
                )
                if (!started.running) {
                    return@withContext LiveEngageResult(started, "", directOutcome, effectiveRoute)
                }
                if (streamOpGen.get() != opGen) {
                    // Superseded by a concurrent stop/rebuild while opening streams; tear down immediately.
                    stopAllStreamsOnAudioControl()
                    return@withContext LiveEngageResult(
                        NativeAudioStatus.unavailable(),
                        "",
                        directOutcome,
                        effectiveRoute,
                    )
                }
                val fx = if (started.inputSessionId > 0) {
                    inputEffectGuard.attachAndDisable(started.inputSessionId)
                } else {
                    "sid=0(mmap=${if (started.inputMMapUsed) 1 else 0},excl=${if (started.inputSharingExclusive) 1 else 0})"
                }
                LiveEngageResult(started, fx, directOutcome, effectiveRoute)
            } finally {
                directUsbOpening = false
            }
        }

        if (streamOpGen.get() != opGen) {
            return
        }
        streamRebuildPending = false

        val status = result.status
        val fxSummary = result.fxSummary
        val route = result.resolvedRoute

        if (status.running) {
            activeStreamLiveInput = true
            activeStreamInputDeviceId = route.inputDeviceId
            activeStreamOutputDeviceId = route.outputDeviceId
            activeStreamInputPreset = reqInPreset
            activeStreamInputPresetActual = status.inputPresetActual
            activeStreamInputSessionId = status.inputSessionId
            activeStreamOutputExclusive = status.outputSharingExclusive
            consecutiveHalClipPolls = 0
            halAutoFallbackTriggered = false
            consecutiveHotUsbPolls = 0
            if (usbAutoPadDeviceId != route.inputDeviceId) {
                usbAutoPadApplied = false
                usbAutoPadDeviceId = route.inputDeviceId
            }
            clearInputClipLatch()
            lastInputEffectsSummary = fxSummary
            val inputFlags = computeInputFlags(route, allowExclusiveOutput = allowExclusiveOutput)
            AppDiagLog.log(
                AppDiagLog.TAG_GUITAR,
                "inputSession tier=${if (status.directUsbActive) "DIRECT_USB" else "AAUDIO"} " +
                    "dev=${status.inputDeviceIdActual}(req=${route.inputDeviceId}) " +
                    "sharing=in:${if (status.inputSharingExclusive) "EXCL" else "SHARED"},out:${if (status.outputSharingExclusive) "EXCL" else "SHARED"} " +
                    "mmap=in:${if (status.inputMMapUsed) 1 else 0},out:${if (status.outputMMapUsed) 1 else 0}(api=${if (status.mmapQuerySupported) 1 else 0}) " +
                    "exclRc=in:${status.inputExclusiveResult},out:${status.outputExclusiveResult} " +
                    "directUsb=(active=${if (status.directUsbActive) 1 else 0},uac=${status.directUsbUacVersion},pkts=${status.directUsbPacketsPerUrb}) " +
                    "preset=${status.inputPresetLabel}(req=${_uiState.value.ioSettings.inputPreset.wireName}) " +
                    "fmt=in:${status.inputFormatLabel}(hw=${status.inputHardwareFormatLabel}),out:${status.outputFormatLabel}(hw=${status.outputHardwareFormatLabel}) " +
                    "buf=in:${status.inputBufferFrames},out:${status.outputBufferFrames} " +
                    "enc=[${route.inputEncodingsSummary.ifEmpty { "unknown" }}] " +
                    "unprocProp=${route.unprocessedInputSupported} flags=$inputFlags fx=($fxSummary)",
            )
            when (val out = result.directOutcome) {
                is DirectUsbEngageOutcome.Active -> {
                    directUsbFallbackSuppressedIdentity = null
                    val bitDepth = when (status.inputFormatActual) {
                        3 -> 24
                        4 -> 32
                        else -> 16
                    }
                    val srKhzLabel = formatSampleRateKhz(status.sampleRate)
                    _uiState.update {
                        it.copy(
                            directUsbActive = true,
                            directUsbDevice = out.device,
                            directUsbStatusSummary = "Tier 0 UAC${status.directUsbUacVersion} · ${bitDepth}-bit / $srKhzLabel kHz · ${status.directUsbPacketsPerUrb}ms URB",
                        )
                    }
                    emitNotice(ToneNotice.DirectUsbActive(out.device.productName, bitDepth, status.sampleRate))
                }

                is DirectUsbEngageOutcome.NeedPermission -> {
                    directUsbFallbackSuppressedIdentity = resolveDirectUsbIdentity(route, out.device)
                    _uiState.update {
                        it.copy(
                            directUsbActive = false,
                            directUsbDevice = out.device,
                            directUsbStatusSummary = "USB permission required (${out.device.productName})",
                        )
                    }
                    if (directUsbPermissionRequestedForDeviceId != out.device.deviceId) {
                        requestDirectUsbPermission(out.device.deviceId)
                    }
                }

                is DirectUsbEngageOutcome.Fallback -> {
                    directUsbFallbackSuppressedIdentity =
                        resolveDirectUsbIdentity(route, out.device ?: usbDeviceHint)
                    _uiState.update {
                        it.copy(
                            directUsbActive = false,
                            directUsbStatusSummary = out.reason,
                        )
                    }
                    if (!backingPlaying) {
                        emitNotice(ToneNotice.DirectUsbFallback(out.reason))
                    }
                }

                is DirectUsbEngageOutcome.BackingYield -> {
                    // Backing-track yield is temporary, NOT a Direct USB failure; keep suppression clear
                    // so pausing the backing track can reclaim Direct USB cleanly.
                    _uiState.update {
                        it.copy(
                            directUsbActive = false,
                            directUsbStatusSummary = out.reason,
                        )
                    }
                }

                DirectUsbEngageOutcome.NotAttempted -> {
                    _uiState.update { it.copy(directUsbActive = false) }
                }
            }
            // AudioFlinger registers activeRecordingConfigurations asynchronously right after
            // requestStart(); capture a snapshot shortly afterward for AAudio diagnostics.
            if (!status.directUsbActive) {
                val sidForProbe = status.inputSessionId
                scope.launch(ioDispatcher) {
                    delay(150L)
                    if (streamOpGen.get() == opGen &&
                        activeStreamLiveInput == true &&
                        !directUsbSessionActive &&
                        activeStreamInputSessionId == sidForProbe
                    ) {
                        val recSummary = inputEffectGuard.describeActiveRecording(sidForProbe)
                        lastRecordingConfigSummary = recSummary
                        AppDiagLog.log(AppDiagLog.TAG_GUITAR, "recConfig $recSummary")
                    }
                }
            }
            refreshAudioRoute(autoRecognizeInterface = false, status = status)
            reloadAssetsIfSampleRateChanged(status.sampleRate.toDouble())
            startMeterLoopIfNeeded()
            // Close the race where backing-track playback started while startAudioStream()
            // was opening an EXCLUSIVE / Direct USB stream: immediately yield to AAudio SHARED.
            if ((status.outputSharingExclusive || status.directUsbActive) &&
                playbackPort?.playbackSnapshot?.value?.isPlaying == true
            ) {
                AppDiagLog.log(
                    AppDiagLog.TAG_GUITAR,
                    "backingTrackStartedMidOpen yieldToAAudioShared mode=live directUsb=${status.directUsbActive}",
                )
                engageLiveStream(forceRebuild = true)
            }
        } else {
            activeStreamLiveInput = null
            activeStreamInputSessionId = 0
            activeStreamOutputExclusive = false
            fgsController.stop()
            _uiState.update { it.copy(liveMonitorEnabled = false, isRecordingDI = false, directUsbActive = false) }
            pushDSPParams()
            if (status.errorMessage.isNotBlank()) {
                emitNotice(ToneNotice.RawError(status.errorMessage))
            }
        }
    }

    private fun buildDirectUsbRouteSummary(
        handle: DirectUsbConnectionHandle,
        status: NativeAudioStatus,
    ): AudioRouteSummary = AudioRouteSummary(
        inputName = "USB Direct - ${handle.device.productName}",
        outputName = "USB Direct - ${handle.device.productName}",
        isUSBInterface = true,
        isWiredSafeOutput = true,
        isBuiltInSpeaker = false,
        sampleRateHz = if (status.sampleRate > 1000) status.sampleRate.toDouble() else 48_000.0,
        roundTripLatencyMs = status.estimatedRoundTripLatencyMs,
        inputChannelCount = status.inputChannels.coerceIn(1, 16),
        inputDeviceId = handle.device.deviceId,
        outputDeviceId = handle.device.deviceId,
        inputSupportsHighResPcm = status.inputFormatActual == 3 || status.inputFormatActual == 4,
        unprocessedInputSupported = true,
        inputEncodingsSummary = status.inputFormatLabel,
    )

    private suspend fun engageOfflineAuditionStream(forceRebuild: Boolean = false) {
        if (!isAppInForeground) return
        val route = _uiState.value.routeSummary
        val bufFrames = _uiState.value.ioSettings.bufferFrames
        val allowExclusiveOutput = !(playbackPort?.playbackSnapshot?.value?.isPlaying == true)
        val inputFlags = computeInputFlags(route, allowExclusiveOutput = allowExclusiveOutput)
        val alreadyRunningSame = !forceRebuild &&
            activeStreamLiveInput == false &&
            ampEngine.isAudioStreamRunning() &&
            !ampEngine.isAudioStreamDisconnected() &&
            activeStreamOutputDeviceId == route.outputDeviceId
        if (alreadyRunningSame) {
            startMeterLoopIfNeeded()
            return
        }

        val opGen = streamOpGen.incrementAndGet()
        val (status, resolvedOutDeviceId) = withContext(audioControlDispatcher) {
            directUsbOpening = true
            try {
                val wasDirect = stopAllStreamsOnAudioControl(keepTransitionGuard = true)
                val effectiveRoute = if (wasDirect) {
                    waitForAlsaUsbReattach(opGen, route)
                } else {
                    route
                }
                if (streamOpGen.get() != opGen) {
                    return@withContext NativeAudioStatus.unavailable() to 0
                }
                val effectiveFlags = computeInputFlags(effectiveRoute, allowExclusiveOutput = allowExclusiveOutput)
                ampEngine.startAudioStream(
                    liveInput = false,
                    inputDeviceId = 0,
                    outputDeviceId = effectiveRoute.outputDeviceId,
                    bufferFrames = bufFrames,
                    requestedInputChannels = 0,
                    inputFlags = effectiveFlags,
                ) to effectiveRoute.outputDeviceId
            } finally {
                directUsbOpening = false
            }
        }

        if (streamOpGen.get() != opGen) {
            return
        }

        if (status.running) {
            activeStreamLiveInput = false
            activeStreamInputDeviceId = 0
            activeStreamOutputDeviceId = resolvedOutDeviceId
            activeStreamInputSessionId = 0
            activeStreamOutputExclusive = status.outputSharingExclusive
            refreshAudioRoute(autoRecognizeInterface = false, status = status)
            reloadAssetsIfSampleRateChanged(status.sampleRate.toDouble())
            startMeterLoopIfNeeded()
            if (status.outputSharingExclusive && playbackPort?.playbackSnapshot?.value?.isPlaying == true) {
                AppDiagLog.log(AppDiagLog.TAG_GUITAR, "backingTrackStartedMidOpen yieldExclusive->SHARED mode=audition")
                engageOfflineAuditionStream(forceRebuild = true)
            }
        } else {
            activeStreamLiveInput = null
            activeStreamInputSessionId = 0
            activeStreamOutputExclusive = false
            _uiState.update { it.copy(auditionMode = ToneAuditionMode.LIVE_INPUT) }
            pushDSPParams()
            if (status.errorMessage.isNotBlank()) {
                emitNotice(ToneNotice.RawError(status.errorMessage))
            }
        }
    }

    private fun updateAudioStreamState() {
        val s = _uiState.value
        val needsLiveInput = s.liveMonitorEnabled || s.isRecordingDI || s.tunerVisible
        val needsOfflineAudition = !needsLiveInput && s.auditionMode != ToneAuditionMode.LIVE_INPUT
        if (needsLiveInput) {
            startMeterLoopIfNeeded()
            return
        }
        fgsController.stop()
        if (needsOfflineAudition) {
            scope.launch { engageOfflineAuditionStream() }
            return
        }
        stopMeterLoop()
        streamOpGen.incrementAndGet()
        streamRebuildPending = false
        _uiState.update { it.copy(directUsbActive = false) }
        scope.launch(audioControlDispatcher) {
            stopAllStreamsOnAudioControl()
        }
    }

    private fun reloadAssetsIfSampleRateChanged(actualSampleRate: Double) {
        if (actualSampleRate > 1000.0 && abs(actualSampleRate - lastEngineSampleRate) > 1.0) {
            AppDiagLog.log(
                AppDiagLog.TAG_GUITAR,
                "sampleRateChanged old=${lastEngineSampleRate.toInt()} new=${actualSampleRate.toInt()}",
            )
            lastEngineSampleRate = actualSampleRate
            preloadBuiltInAuditionSamples()
            loadAssetsForEditingPreset(force = true)
        }
    }

    // MARK: - Audio Route Monitoring & Debounced Recovery (§2.4)

    fun refreshAudioRoute(autoRecognizeInterface: Boolean, status: NativeAudioStatus? = null) {
        val effectiveStatus = status ?: if (activeStreamLiveInput != null) ampEngine.getAudioStatus() else null
        val directHandle = activeDirectUsbHandle
        if (directUsbSessionActive && directHandle != null && effectiveStatus != null && effectiveStatus.directUsbActive) {
            val directSummary = buildDirectUsbRouteSummary(directHandle, effectiveStatus)
            _uiState.update {
                it.copy(
                    routeSummary = directSummary,
                    directUsbActive = true,
                    directUsbDevice = directHandle.device,
                )
            }
            return
        }
        val query = routeMonitor.queryRoute(effectiveStatus)
        preferredUsbOutputDevice = query.preferredUsbOutputDevice
        playbackPort?.setPreferredAudioDevice(query.preferredUsbOutputDevice)
        val usbDev = directUsbPort.findAudioDevice(query.summary.inputName)
        _uiState.update {
            it.copy(
                routeSummary = query.summary,
                directUsbActive = false,
                directUsbDevice = usbDev,
            )
        }

        if (autoRecognizeInterface && query.summary.isUSBInterface) {
            val lower = "${query.summary.inputName} ${query.summary.outputName}".lowercase(Locale.ROOT)
            val curPreset = _uiState.value.ioSettings.interfacePreset
            when {
                lower.contains("id14") || lower.contains("audient") -> {
                    if (curPreset != AudioInterfacePreset.AUDIENT_ID14_MK2 &&
                        curPreset != AudioInterfacePreset.AUDIENT_ID14_MK1
                    ) {
                        selectInterfacePreset(AudioInterfacePreset.AUDIENT_ID14_MK2)
                    }
                }
                lower.contains("ai-1") || lower.contains("rode") || lower.contains("røde") -> {
                    if (curPreset != AudioInterfacePreset.RODE_AI1) {
                        selectInterfacePreset(AudioInterfacePreset.RODE_AI1)
                    }
                }
                lower.contains("scarlett") || lower.contains("focusrite") -> {
                    if (curPreset != AudioInterfacePreset.SCARLETT_GEN4) {
                        selectInterfacePreset(AudioInterfacePreset.SCARLETT_GEN4)
                    }
                }
            }
        }
    }

    private fun onDirectUsbPhysicallyDetached(detachedDeviceId: Int) {
        val activeHandle = activeDirectUsbHandle
        val shouldTearDown = when {
            activeHandle != null -> detachedDeviceId <= 0 || detachedDeviceId == activeHandle.device.deviceId
            directUsbOpening -> detachedDeviceId <= 0 ||
                directUsbPort.findAudioDevice(_uiState.value.routeSummary.inputName) == null
            else -> false
        }
        if (shouldTearDown) {
            AppDiagLog.log(
                AppDiagLog.TAG_GUITAR,
                "directUsbPhysicallyDetached devId=$detachedDeviceId active=${activeHandle?.device?.deviceId ?: -1}",
            )
            onSystemAudioRouteChanged(forceDisconnected = true)
        } else {
            val dev = directUsbPort.findAudioDevice(_uiState.value.routeSummary.inputName)
            _uiState.update { it.copy(directUsbDevice = dev) }
        }
    }

    internal fun onSystemAudioRouteChanged(forceDisconnected: Boolean = false) {
        // Claiming USB Audio interfaces detaches Linux `snd-usb-audio`, which causes Android
        // AudioManager to fire `onAudioDevicesRemoved`. Ignore those synthetic ALSA removals
        // while Direct USB is intentionally opening or running; real unplugs arrive via
        // ACTION_USB_DEVICE_DETACHED or ENODEV (`forceDisconnected = true`).
        if (!forceDisconnected && (directUsbOpening || directUsbSessionActive)) {
            AppDiagLog.log(
                AppDiagLog.TAG_GUITAR,
                "routeChangeIgnoredDuringDirectUsb opening=$directUsbOpening active=$directUsbSessionActive",
            )
            return
        }
        val prevRoute = _uiState.value.routeSummary
        val query = routeMonitor.queryRoute(null)
        val newRoute = query.summary
        val deviceChanged = newRoute.inputDeviceId != prevRoute.inputDeviceId ||
            newRoute.outputDeviceId != prevRoute.outputDeviceId ||
            newRoute.isUSBInterface != prevRoute.isUSBInterface ||
            newRoute.isWiredSafeOutput != prevRoute.isWiredSafeOutput

        val disconnected = forceDisconnected || ampEngine.isAudioStreamDisconnected()
        if (!disconnected && !deviceChanged) {
            return
        }

        directUsbFallbackSuppressedIdentity = null

        // Immediate feedback safety check on unplug before debounce
        val s = _uiState.value
        val newUnsafe = newRoute.isBuiltInSpeaker || !newRoute.isWiredSafeOutput
        if (s.liveMonitorEnabled && newUnsafe && !s.ioSettings.allowSpeakerOverride) {
            AppDiagLog.log(AppDiagLog.TAG_GUITAR, "routeUnplug immediate feedback safety disengage")
            _uiState.update {
                it.copy(
                    routeSummary = newRoute,
                    liveMonitorEnabled = false,
                    feedbackSafetyBlocked = true,
                    directUsbActive = false,
                )
            }
            pushDSPParams()
            val stillNeedsLive = _uiState.value.isRecordingDI || _uiState.value.tunerVisible
            if (!stillNeedsLive) {
                fgsController.stop()
            }
        }

        if (!newRoute.isUSBInterface) {
            usbAutoPadApplied = false
            usbAutoPadDeviceId = 0
            consecutiveHotUsbPolls = 0
            directUsbPermissionRequestedForDeviceId = -1
        }

        // Teardown immediately on audioControlDispatcher when stream was running
        if (activeStreamLiveInput != null || disconnected || directUsbSessionActive) {
            streamOpGen.incrementAndGet()
            streamRebuildPending = false
            _uiState.update { it.copy(directUsbActive = false) }
            scope.launch(audioControlDispatcher) {
                stopAllStreamsOnAudioControl()
            }
        }

        // Debounce 350 ms for dual-endpoint USB plug/unplug events
        routeDebounceJob?.cancel()
        routeDebounceJob = scope.launch {
            if (routeDebounceMs > 0L) delay(routeDebounceMs)
            refreshAudioRoute(autoRecognizeInterface = true)
            val cur = _uiState.value
            val needsLiveInput = cur.liveMonitorEnabled || cur.isRecordingDI || cur.tunerVisible
            val needsOfflineAudition = !needsLiveInput && cur.auditionMode != ToneAuditionMode.LIVE_INPUT
            AppDiagLog.log(
                AppDiagLog.TAG_GUITAR,
                "routeRecover live=${cur.liveMonitorEnabled} audition=${cur.auditionMode.wireName} fg=$isAppInForeground in=\"${cur.routeSummary.inputName}\" out=\"${cur.routeSummary.outputName}\"",
            )
            when {
                needsLiveInput -> {
                    if (cur.liveMonitorEnabled && isFeedbackUnsafeRoute && !cur.ioSettings.allowSpeakerOverride) {
                        _uiState.update { it.copy(liveMonitorEnabled = false, feedbackSafetyBlocked = true) }
                        pushDSPParams()
                        if (!cur.isRecordingDI && !cur.tunerVisible) {
                            fgsController.stop()
                            stopMeterLoop()
                        }
                    } else if (!isAppInForeground && !fgsController.isRunning) {
                        _uiState.update {
                            it.copy(liveMonitorEnabled = false, isRecordingDI = false, tunerVisible = false)
                        }
                        pushDSPParams()
                        stopMeterLoop()
                    } else {
                        engageLiveStream(forceRebuild = true)
                    }
                }
                needsOfflineAudition -> {
                    if (isAppInForeground) {
                        engageOfflineAuditionStream()
                    } else {
                        stopMeterLoop()
                    }
                }
                else -> {
                    fgsController.stop()
                    stopMeterLoop()
                }
            }
        }
    }

    // MARK: - Background DSP Asset Loader (Zero UI Stutter, Monotonic Generation)

    private fun preloadBuiltInAuditionSamples() {
        val pairs = TonePackCatalog.builtInAuditionModes.mapNotNull { mode ->
            val path = TonePackCatalog.bundledAuditionAssetPath(mode) ?: return@mapNotNull null
            mode.dspOrdinal to path
        }
        if (pairs.isEmpty()) return
        scope.launch(ioDispatcher) {
            for ((ordinal, relPath) in pairs) {
                val bytes = assetByteLoader(relPath) ?: continue
                ampEngine.loadAuditionSampleWavBytes(ordinal, bytes)
            }
        }
    }

    private fun loadAssetsForEditingPreset(force: Boolean) {
        val p = _uiState.value.editingPreset
        val ampId = p.ampNamAssetId
        val pedalId = if (p.driveMode == ToneDriveMode.PEDAL_NAM) p.pedalNamAssetId else null
        val irId = p.cabIrAssetId

        val needAmp = force || ampId != lastLoadedAmpId
        val needPedal = force || pedalId != lastLoadedPedalId
        val needIr = force || irId != lastLoadedIrId
        if (!needAmp && !needPedal && !needIr) return

        lastLoadedAmpId = ampId
        lastLoadedPedalId = pedalId
        lastLoadedIrId = irId

        val ampAsset = ampId?.let { store.asset(it) }
        val pedalAsset = pedalId?.let { store.asset(it) }
        val irAsset = irId?.let { store.asset(it) }

        loadGeneration++
        val gen = loadGeneration
        _uiState.update { it.copy(isLoadingAssets = true) }

        val startMs = System.currentTimeMillis()
        scope.launch {
            val result = withContext(ioDispatcher) {
                var ampInfo: NativeNamModelInfo? = null
                var pedalInfo: NativeNamModelInfo? = null
                var errMsg: String? = null

                if (needAmp) {
                    if (ampAsset != null) {
                        val r = loadNamForSlot(ampAsset, isAmp = true)
                        ampInfo = r.info
                        if (r.errorMessage != null) errMsg = r.errorMessage
                    } else {
                        ampEngine.clearAmpNam()
                    }
                }
                if (needPedal) {
                    if (pedalAsset != null) {
                        val r = loadNamForSlot(pedalAsset, isAmp = false)
                        pedalInfo = r.info
                        if (r.errorMessage != null) errMsg = r.errorMessage
                    } else {
                        ampEngine.clearPedalNam()
                    }
                }
                if (needIr) {
                    if (irAsset != null) {
                        val irErr = loadIrAsset(irAsset)
                        if (irErr != null) errMsg = irErr
                    } else {
                        ampEngine.clearCabIr()
                    }
                }
                Triple(ampInfo, pedalInfo, errMsg)
            }

            val elapsedMs = System.currentTimeMillis() - startMs
            val (loadedAmp, loadedPedal, errMsg) = result
            val ampDesc = loadedAmp?.let { "${it.architecture}(${it.sampleRate.toInt()}Hz,w=${it.weightCount})" }
                ?: if (needAmp) (ampId ?: "clear") else "keep"
            val pedalDesc = loadedPedal?.let { "${it.architecture}(${it.sampleRate.toInt()}Hz,w=${it.weightCount})" }
                ?: if (needPedal) (pedalId ?: "clear") else "keep"
            AppDiagLog.log(
                AppDiagLog.TAG_GUITAR,
                "loadAssets done elapsedMs=$elapsedMs amp=$ampDesc pedal=$pedalDesc ir=${if (needIr) (irId ?: "clear") else "keep"} err=${errMsg ?: "none"}",
            )

            if (gen != loadGeneration) return@launch
            _uiState.update { s ->
                s.copy(
                    activeAmpInfo = if (needAmp) loadedAmp else s.activeAmpInfo,
                    activePedalInfo = if (needPedal) loadedPedal else s.activePedalInfo,
                    isLoadingAssets = false,
                )
            }
            if (errMsg != null && ampEngine.isNativeAvailable) {
                emitNotice(ToneNotice.RawError(errMsg))
            }
        }
    }

    private fun loadNamForSlot(asset: ToneAssetDescriptor, isAmp: Boolean): NativeNamLoadResult {
        val comp = asset.stageGainCompensationDb
        return when (val src = asset.source) {
            is ToneAssetSource.Bundled -> {
                val bytes = assetByteLoader(src.relativePath)
                    ?: return NativeNamLoadResult(null, "Missing bundled asset ${src.relativePath}")
                if (isAmp) ampEngine.loadAmpNamJsonBytes(bytes, comp)
                else ampEngine.loadPedalNamJsonBytes(bytes, comp)
            }
            is ToneAssetSource.Cached, is ToneAssetSource.Imported -> {
                val file = store.resolveCustomFile(asset)
                    ?: return NativeNamLoadResult(null, "Missing cached file for ${asset.id}")
                if (isAmp) ampEngine.loadAmpNamFile(file.absolutePath, comp)
                else ampEngine.loadPedalNamFile(file.absolutePath, comp)
            }
        }
    }

    private fun loadIrAsset(asset: ToneAssetDescriptor): String? = when (val src = asset.source) {
        is ToneAssetSource.Bundled -> {
            val bytes = assetByteLoader(src.relativePath)
                ?: return "Missing bundled IR ${src.relativePath}"
            ampEngine.loadCabIrWavBytes(bytes)
        }
        is ToneAssetSource.Cached, is ToneAssetSource.Imported -> {
            val file = store.resolveCustomFile(asset)
                ?: return "Missing cached IR for ${asset.id}"
            ampEngine.loadCabIrFile(file.absolutePath)
        }
    }

    private fun pushDSPParams() {
        val s = _uiState.value
        val packed = s.editingPreset.toPackedParameters(
            io = s.ioSettings,
            monitorEnabled = s.liveMonitorEnabled,
            tunerMute = s.tunerVisible && s.tunerMute,
            auditionMode = s.auditionMode,
            recordDI = s.isRecordingDI,
            trackBpm = s.currentTrackBpm,
            sectionLevelOffsetDb = activeSectionLevelOffsetDb,
            sectionPan = activeSectionPan,
        )
        ampEngine.updateParametersPacked(packed.bools, packed.ints, packed.floats)
    }

    // MARK: - 30 Hz Metering, Off-Main 15 Hz Tuner & Real-Time Render Telemetry (P2)

    private fun startMeterLoopIfNeeded() {
        if (meterLoopJob?.isActive == true) return
        lastMeterTickMs = System.currentTimeMillis()
        perfTick = 0
        perfReportTick = 0
        meterLoopJob = scope.launch {
            while (isActive) {
                delay(meterPollIntervalMs)
                pollMetersOnce()
            }
        }
    }

    private fun stopMeterLoop() {
        flushRenderTelemetryIfNeeded(force = true, reason = "stopTimer")
        diagWindowRawInPeak = 0f
        diagWindowRawInRms = 0f
        diagWindowInPeak = 0f
        diagWindowOutPeak = 0f
        diagWindowInClip = false
        diagWindowLimHit = false
        meterLoopJob?.cancel()
        meterLoopJob = null
        lastMeterTickMs = 0L
        _telemetry.update { it.resetLiveMeters() }
    }

    internal fun pollMetersOnce() {
        val nowMs = System.currentTimeMillis()
        if (lastMeterTickMs > 0L) {
            val gapMs = nowMs - lastMeterTickMs
            if (gapMs >= 120L && nowMs - lastHitchLogMs >= 2000L) {
                lastHitchLogMs = nowMs
                val s = _uiState.value
                AppDiagLog.log(
                    AppDiagLog.TAG_UI_HITCH,
                    "meterTimerGapMs=$gapMs playing=${playbackPort?.playbackSnapshot?.value?.isPlaying ?: false} live=${s.liveMonitorEnabled} tuner=${s.tunerVisible} meterUI=$isMeterUIVisible",
                )
            }
        }
        lastMeterTickMs = nowMs

        // Poll native AAudio disconnect state at 30 Hz (§2.3 / §2.4)
        if (activeStreamLiveInput != null && ampEngine.isAudioStreamDisconnected()) {
            onSystemAudioRouteChanged(forceDisconnected = true)
            return
        }

        val s = _uiState.value
        val shouldPublishUI = isMeterUIVisible || s.tunerVisible || s.isRecordingDI
        val m = ampEngine.readMeters(resetClip = false)
        if (m.rawInputPeakLinear > diagWindowRawInPeak) diagWindowRawInPeak = m.rawInputPeakLinear
        if (m.rawInputRmsLinear > diagWindowRawInRms) diagWindowRawInRms = m.rawInputRmsLinear
        if (m.inputPeakLinear > diagWindowInPeak) diagWindowInPeak = m.inputPeakLinear
        if (m.outputPeakLinear > diagWindowOutPeak) diagWindowOutPeak = m.outputPeakLinear
        if (m.inputClipped) diagWindowInClip = true
        if (m.limiterActive) diagWindowLimHit = true

        // Detect pre-app OS/HAL brickwall limiting (crushed crest factor pinned at >= -0.58 dBFS).
        // Skip OEM HAL heuristics when Tier-0 Direct USB is active (HAL is bypassed).
        var halPreClipLatched = _telemetry.value.halPreClipActive
        var triggeredAutoFallback = false
        if (activeStreamLiveInput == true && !streamRebuildPending && !directUsbSessionActive && s.routeSummary.isUSBInterface) {
            if (m.rawInputPeakLinear >= 0.935f && m.rawInputRmsLinear >= 0.20f) {
                consecutiveHalClipPolls++
                if (consecutiveHalClipPolls >= 2) {
                    halPreClipLatched = true
                    if (activeStreamInputPresetActual == AndroidInputPreset.UNPROCESSED.aaudioValue &&
                        s.ioSettings.inputPreset == AndroidInputPreset.AUTO &&
                        !halAutoFallbackTriggered
                    ) {
                        halAutoFallbackTriggered = true
                        halPreClipLatched = false
                        triggeredAutoFallback = true
                        AppDiagLog.log(
                            AppDiagLog.TAG_GUITAR,
                            "halPreClip autoFallback UNPROC->GENERIC rawPk=${String.format(Locale.US, "%.3f", m.rawInputPeakLinear)}",
                        )
                        switchToCleanUsbInput()
                    }
                }
            } else if (m.rawInputPeakLinear in 0.05f..0.85f) {
                consecutiveHalClipPolls = 0
            }

            // Smart Android USB headroom auto-trim: many OEM USB HALs (e.g. Qualcomm/Oplus
            // hw=I16 capture) boost USB guitar DI by ~+18 dB and soft-limit at ~0.75 (-2.5 dBFS),
            // slamming NAM models well above their -18..-12 dBFS guitar DI sweet spot without
            // tripping the 0.935 UNPROCESSED brickwall detector. Auto-pad to -18 dB once per
            // USB device session when sustained hot signal hits >= -5 dBFS post-trim peak &
            // >= -17 dBFS raw RMS, never double-applying or fighting manual overrides.
            if (!triggeredAutoFallback &&
                !usbAutoPadApplied &&
                s.ioSettings.inputGainDb <= 0.1f &&
                s.ioSettings.inputGainDb > -12f
            ) {
                if (m.rawInputPeakLinear >= 0.56f &&
                    m.inputPeakLinear >= 0.56f &&
                    m.rawInputRmsLinear >= 0.14f
                ) {
                    consecutiveHotUsbPolls++
                    if (consecutiveHotUsbPolls >= 4) {
                        usbAutoPadApplied = true
                        consecutiveHotUsbPolls = 0
                        AppDiagLog.log(
                            AppDiagLog.TAG_GUITAR,
                            "usbHotInput autoTrim=-18.0dB preset=${NativeAudioStatus.presetLabel(activeStreamInputPresetActual)} " +
                                "rawPk=${String.format(Locale.US, "%.3f", m.rawInputPeakLinear)} " +
                                "rawRms=${String.format(Locale.US, "%.3f", m.rawInputRmsLinear)} " +
                                "prevGainDb=${String.format(Locale.US, "%.1f", s.ioSettings.inputGainDb)}",
                        )
                        updateIOSettings { it.copy(inputGainDb = -18f) }
                        clearInputClipLatch()
                        emitNotice(ToneNotice.UsbHotInputAutoTrimApplied(-18))
                    }
                } else if (m.inputPeakLinear in 0.03f..0.45f) {
                    consecutiveHotUsbPolls = 0
                }
            }
        }
        if (shouldPublishUI && !triggeredAutoFallback) {
            _telemetry.update {
                it.withAppliedMeters(
                    inputPeak = m.inputPeakLinear,
                    outputPeak = m.outputPeakLinear,
                    inputClipped = if (streamRebuildPending) false else m.inputClipped,
                    limiterActive = m.limiterActive,
                    recordedDISeconds = m.recordedDISeconds,
                    rawInputPeak = m.rawInputPeakLinear,
                    halPreClipActive = if (streamRebuildPending) false else halPreClipLatched,
                )
            }
            if (s.isRecordingDI && !m.isRecordingDI && m.recordedDISeconds >= 14.9f) {
                toggleRecordDI()
            }
            if (s.tunerVisible) {
                tunerTick++
                if (tunerTick >= 2 && !tunerInFlight) {
                    tunerTick = 0
                    tunerInFlight = true
                    scope.launch {
                        val tr = withContext(ioDispatcher) { ampEngine.computeTunerReading() }
                        tunerInFlight = false
                        if (!_uiState.value.tunerVisible) return@launch
                        val label = if (tr.valid) TunerNoteFormatter.noteLabel(tr.midiNote) else "--"
                        _telemetry.update {
                            it.withAppliedTuner(
                                valid = tr.valid,
                                frequencyHz = tr.frequencyHz,
                                noteLabel = label,
                                cents = tr.centsOffset,
                            )
                        }
                    }
                }
            }
        }

        perfTick++
        perfReportTick++
        if (perfTick >= 30) {
            perfTick = 0
            // Refresh live measured timestamp RTL off the main thread so controlMutex_
            // contention during stream rebuilds never stalls the UI thread.
            if (activeStreamLiveInput != null && !streamRebuildPending && !statusRefreshInFlight) {
                statusRefreshInFlight = true
                scope.launch {
                    try {
                        val liveStatus = withContext(ioDispatcher) { ampEngine.getAudioStatus() }
                        if (activeStreamLiveInput != null &&
                            !streamRebuildPending &&
                            liveStatus.running &&
                            liveStatus.estimatedRoundTripLatencyMs > 0.1
                        ) {
                            val curRtl = _uiState.value.routeSummary.roundTripLatencyMs
                            if (abs(liveStatus.estimatedRoundTripLatencyMs - curRtl) >= 0.3) {
                                _uiState.update { st ->
                                    st.copy(
                                        routeSummary = st.routeSummary.copy(
                                            roundTripLatencyMs = liveStatus.estimatedRoundTripLatencyMs,
                                        ),
                                    )
                                }
                            }
                        }
                    } finally {
                        statusRefreshInFlight = false
                    }
                }
            }
            val peek = ampEngine.peekRenderTelemetry()
            val hasSpike = peek.overrunCount > 0 || peek.lateGapCount > 0 || peek.pullErrorCount > 0
            if (hasSpike && nowMs - lastSpikeLogMs >= 2000L) {
                lastSpikeLogMs = nowMs
                perfReportTick = 0
                flushRenderTelemetryIfNeeded(force = true, reason = "spike")
            } else if (perfReportTick >= 150) {
                perfReportTick = 0
                flushRenderTelemetryIfNeeded(force = false, reason = "periodic")
            }
        }

        gcTick++
        if (gcTick >= 60) {
            gcTick = 0
            scope.launch(ioDispatcher) { ampEngine.collectGarbage() }
        }
    }

    fun flushRenderTelemetryIfNeeded(force: Boolean, reason: String) {
        val snap = ampEngine.drainRenderTelemetry()
        if (snap.callbackCount <= 0L) return
        val hasIssue = snap.overrunCount > 0 || snap.lateGapCount > 0 || snap.pullErrorCount > 0
        if (!force && !hasIssue && !_uiState.value.isRigAudioActive) return
        val tag = if (hasIssue) AppDiagLog.TAG_AUDIO_PERF_SPIKE else AppDiagLog.TAG_AUDIO_PERF
        val audioStatus = ampEngine.getAudioStatus()
        val mode = when (activeStreamLiveInput) {
            true -> "liveInput"
            false -> "offlineAudition"
            null -> "none"
        }
        val line = formatRenderTelemetry(
            t = snap,
            status = audioStatus,
            reason = reason,
            mode = mode,
            isPlaying = playbackPort?.playbackSnapshot?.value?.isPlaying ?: false,
            inputGainDb = _uiState.value.ioSettings.inputGainDb,
            rawInPeakLinear = diagWindowRawInPeak,
            rawInRmsLinear = diagWindowRawInRms,
            inPeakLinear = diagWindowInPeak,
            outPeakLinear = diagWindowOutPeak,
            inClip = diagWindowInClip,
            limHit = diagWindowLimHit,
            requestedInputDeviceId = activeStreamInputDeviceId,
        )
        diagWindowRawInPeak = 0f
        diagWindowRawInRms = 0f
        diagWindowInPeak = 0f
        diagWindowOutPeak = 0f
        diagWindowInClip = false
        diagWindowLimHit = false
        AppDiagLog.log(tag, line)
    }

    /** Snapshot lines appended to diagnostic log exports (calls `flushRenderTelemetryIfNeeded`). */
    fun diagnosticsLines(): List<String> {
        flushRenderTelemetryIfNeeded(force = true, reason = "diagExport")
        val s = _uiState.value
        val status = ampEngine.getAudioStatus()
        val perf = ampEngine.peekRenderTelemetry()
        val lines = ArrayList<String>(3)
        val tel = _telemetry.value
        lines.add(
            "AudioRoute: in=\"${s.routeSummary.inputName}\"(id=${s.routeSummary.inputDeviceId},actualId=${status.inputDeviceIdActual},ch=${s.routeSummary.inputChannelCount}) " +
                "out=\"${s.routeSummary.outputName}\"(id=${s.routeSummary.outputDeviceId}) usb=${s.routeSummary.isUSBInterface} " +
                "wired=${s.routeSummary.isWiredSafeOutput} sr=${s.routeSummary.sampleRateHz.toInt()} " +
                "rtl=${String.format(Locale.US, "%.1f", s.routeSummary.roundTripLatencyMs)}ms" +
                "(ts=in:${String.format(Locale.US, "%.1f", status.measuredInputLatencyMs)},out:${String.format(Locale.US, "%.1f", status.measuredOutputLatencyMs)}) " +
                "perfMode=${if (status.outputLowLatency) "LOW_LATENCY" else "NONE"} " +
                "sharing=in:${if (status.inputSharingExclusive) "EXCL" else "SHARED"},out:${if (status.outputSharingExclusive) "EXCL" else "SHARED"} " +
                "mmap=in:${if (status.inputMMapUsed) 1 else 0},out:${if (status.outputMMapUsed) 1 else 0}(api=${if (status.mmapQuerySupported) 1 else 0}) " +
                "exclRc=in:${status.inputExclusiveResult},out:${status.outputExclusiveResult} " +
                "inPreset=${status.inputPresetLabel}(req=${s.ioSettings.inputPreset.wireName}) " +
                "inFmt=${status.inputFormatLabel}(hw=${status.inputHardwareFormatLabel}) " +
                "outFmt=${status.outputFormatLabel}(hw=${status.outputHardwareFormatLabel}) " +
                "inEnc=[${s.routeSummary.inputEncodingsSummary.ifEmpty { "--" }}] " +
                "unprocProp=${s.routeSummary.unprocessedInputSupported} sid=${status.inputSessionId} " +
                "adpf=${if (status.adpfActive) 1 else 0} " +
                "burst=in:${status.inputBurstFrames},out:${status.outputBurstFrames} " +
                "buf=in:${status.inputBufferFrames},out:${status.outputBufferFrames} " +
                "xruns=in:${status.inputXRuns},out:${status.outputXRuns} underruns=${status.ringUnderruns} overruns=${status.ringOverruns}",
        )
        if (s.ioSettings.experimentalDirectUsb ||
            status.directUsbActive ||
            lastDirectUsbDiagLine.isNotBlank() ||
            s.directUsbDevice != null
        ) {
            lines.add(
                "DirectUsb: enabled=${s.ioSettings.experimentalDirectUsb} active=${status.directUsbActive} " +
                    "uac=${status.directUsbUacVersion} pkts=${status.directUsbPacketsPerUrb} " +
                    "isoErr=${status.directUsbIsoErrors} " +
                    "dev=${s.directUsbDevice?.let { "${it.productName}(${it.vidPidHex},perm=${it.hasPermission})" } ?: "none"} " +
                    "detail=(${lastDirectUsbDiagLine.ifBlank { ampEngine.getDirectUsbDiagnostics().ifBlank { "--" } }})",
            )
        }
        if (lastInputEffectsSummary.isNotBlank() || lastRecordingConfigSummary.isNotBlank()) {
            lines.add(
                "InputEffects: fx=(${lastInputEffectsSummary.ifBlank { "--" }}) " +
                    "rec=(${lastRecordingConfigSummary.ifBlank { "--" }})",
            )
        }
        val p = s.editingPreset
        val ampLabel = s.activeAmpInfo?.let { "${it.architecture} ${it.sampleRate.toInt()}Hz w=${it.weightCount}" }
            ?: (p.ampNamAssetId ?: "none")
        val pedalLabel = if (p.driveMode == ToneDriveMode.PEDAL_NAM) {
            s.activePedalInfo?.let { "${it.architecture} ${it.sampleRate.toInt()}Hz w=${it.weightCount}" }
                ?: (p.pedalNamAssetId ?: "none")
        } else {
            p.driveMode.wireName
        }
        lines.add(
            "GuitarRig: live=${s.liveMonitorEnabled} audition=${s.auditionMode.wireName} tuner=${s.tunerVisible} " +
                "reqBuf=${s.ioSettings.bufferFrames}f inGainDb=${String.format(Locale.US, "%.1f", s.ioSettings.inputGainDb)} " +
                "calToModel=${s.ioSettings.calibrateToModel} dbu=${String.format(Locale.US, "%.1f", s.ioSettings.interfaceDbu)} " +
                "rawInDb=${AudioMeterMath.formatDb(tel.rawInputPeakDb)} inDb=${AudioMeterMath.formatDb(tel.inputPeakDb)} " +
                "outDb=${AudioMeterMath.formatDb(tel.outputPeakDb)} inClip=${if (tel.inputClipped) 1 else 0} lim=${if (tel.limiterActive) 1 else 0} " +
                "preset=\"${p.name}\" " +
                "drive=${if (p.driveEnabled) pedalLabel else "off"} " +
                "amp=${if (p.ampEnabled) ampLabel else "off"} " +
                "ir=${if (p.cabEnabled) (p.cabIrAssetId ?: "none") else "off"}",
        )
        lines.add(
            "RenderPerf: opt=${if (perf.dspOptimized) 1 else 0} lifeCb=${perf.lifetimeCallbacks} " +
                "lifeOverruns=${perf.lifetimeOverruns} lifeLateGaps=${perf.lifetimeLateGaps} " +
                "lifePullErr=${perf.lifetimePullErrors} lifeMaxRenderUs=${perf.lifetimeMaxRenderNs / 1000L} " +
                "lifeMaxGapUs=${perf.lifetimeMaxGapNs / 1000L} lastFrames=${perf.lastFrames} " +
                "resample=amp:${if (perf.ampResampling) 1 else 0},pedal:${if (perf.pedalResampling) 1 else 0} " +
                "irTail=${perf.irTailPartitions}",
        )
        return lines
    }

    fun activeInputEffectsSummary(): String = lastInputEffectsSummary

    fun cacheSizeBytes(): Long = store.cacheSizeBytes()

    fun flush() = store.flush()

    // MARK: - Local File Import (.nam / .wav)

    fun importLocalToneBytes(
        data: ByteArray,
        fileName: String,
        targetSlot: ToneAssetKind,
    ): ToneAssetDescriptor? {
        if (data.isEmpty() || data.size > ToneInterchange.MAX_FILE_BYTES) {
            emitNotice(ToneNotice.FileTooLarge)
            return null
        }
        val ext = fileName.substringAfterLast('.', "").lowercase(Locale.ROOT)
        val isRiffWav = ToneInterchange.isValidWavHeader(data)
        val isIr = ext == "wav" || isRiffWav
        val isNam = ext == "nam" || (!isIr && data.firstOrNull() == '{'.code.toByte())
        if (!isIr && !isNam) {
            emitNotice(ToneNotice.UnsupportedToneFile)
            return null
        }
        val resolvedKind = if (isIr) {
            ToneAssetKind.IR
        } else if (targetSlot == ToneAssetKind.IR) {
            ToneAssetKind.AMP
        } else {
            targetSlot
        }
        val stem = fileName.substringAfterLast('/').substringBeforeLast('.', fileName)
        return runCatching {
            val asset = store.saveAssetData(
                data = data,
                suggestedFileName = fileName,
                name = stem,
                author = "Local File",
                kind = resolvedKind,
                architecture = if (isIr) "IR WAV" else "NAM",
                summary = fileName,
            )
            _uiState.update { it.copy(customAssets = store.customAssets) }
            applyImportedAsset(asset, preferredSlot = resolvedKind)
            asset
        }.onFailure { err ->
            emitNotice(ToneNotice.RawError(err.message ?: "Import failed"))
        }.getOrNull()
    }

    suspend fun importLocalToneUri(
        uri: Uri,
        displayName: String? = null,
        targetSlot: ToneAssetKind,
    ): ToneAssetDescriptor? {
        val data = readBoundedUriBytes(uri) ?: return null
        val name = displayName.nonBlankOrNull() ?: resolveUriDisplayName(uri) ?: "tone_asset.nam"
        return withContext(ioDispatcher) {
            importLocalToneBytes(data, name, targetSlot)
        }
    }

    fun removeCustomAsset(id: String) {
        store.removeCustomAsset(id)
        var needsReload = false
        val cur = _uiState.value.editingPreset
        var nextPreset = cur
        if (cur.ampNamAssetId == id) {
            nextPreset = nextPreset.copy(ampNamAssetId = null)
            lastLoadedAmpId = null
            needsReload = true
        }
        if (cur.pedalNamAssetId == id) {
            nextPreset = nextPreset.copy(pedalNamAssetId = null)
            lastLoadedPedalId = null
            needsReload = true
        }
        if (cur.cabIrAssetId == id) {
            nextPreset = nextPreset.copy(cabIrAssetId = null)
            lastLoadedIrId = null
            needsReload = true
        }
        if (lastLoadedAmpId == id) lastLoadedAmpId = null
        if (lastLoadedPedalId == id) lastLoadedPedalId = null
        if (lastLoadedIrId == id) lastLoadedIrId = null

        _uiState.update { s ->
            s.copy(
                customAssets = store.customAssets,
                presets = store.presets,
                editingPreset = nextPreset,
                activeAmpInfo = if (cur.ampNamAssetId == id) null else s.activeAmpInfo,
                activePedalInfo = if (cur.pedalNamAssetId == id) null else s.activePedalInfo,
                hasUnsavedChanges = computeDirtyFlag(nextPreset),
            )
        }
        if (needsReload) {
            loadAssetsForEditingPreset(force = true)
            pushDSPParams()
        }
    }

    // MARK: - TONE3000 OAuth 2.0 PKCE + REST

    fun saveTone3000PublishableKey(key: String) {
        tone3000.publishableKey = key
        _uiState.update {
            it.copy(tone3000PublishableKey = tone3000.publishableKey, tone3000Error = null)
        }
    }

    fun signOutTone3000() {
        tone3000CatalogGen.incrementAndGet()
        tone3000AuthGen.incrementAndGet()
        activeOAuthCallbackJob?.cancel()
        activeOAuthCallbackJob = null
        tone3000.signOut()
        _uiState.update {
            it.copy(
                tone3000SignedIn = false,
                tone3000Loading = false,
                tone3000Results = emptyList(),
                tone3000Error = null,
            )
        }
    }

    private fun syncTone3000SignedInState() {
        val signedIn = tone3000.isSignedIn
        if (_uiState.value.tone3000SignedIn != signedIn) {
            _uiState.update {
                it.copy(
                    tone3000SignedIn = signedIn,
                    tone3000Results = if (signedIn) it.tone3000Results else emptyList(),
                )
            }
        }
    }

    /** Generates & persists a PKCE pair in [ToneSecretStore] and emits the authorize URL for Browser launch. */
    fun startTone3000OAuth(
        selectToneFlow: Boolean,
        format: String = "nam",
    ): String? {
        _uiState.update { it.copy(tone3000Error = null) }
        val pkce = Tone3000PKCEPair.generate()
        return try {
            val authUri = tone3000.buildAuthorizeUrl(
                pkce = pkce,
                selectToneFlow = selectToneFlow,
                format = format,
            )
            tone3000.savePendingPkce(pkce)
            val urlStr = authUri.toString()
            _openOAuthUrlEvents.tryEmit(urlStr)
            urlStr
        } catch (t: Throwable) {
            _uiState.update { it.copy(tone3000Error = t.message) }
            null
        }
    }

    fun handleOAuthCallbackUri(uri: Uri) {
        handleOAuthCallbackUriString(uri.toString())
    }

    fun handleOAuthCallbackUriString(uriString: String) {
        val pending = tone3000.loadPendingPkce()
        if (pending == null) {
            _uiState.update { it.copy(tone3000Error = "No pending OAuth session — please try signing in again.") }
            return
        }
        val authGen = tone3000AuthGen.get()
        activeOAuthCallbackJob?.cancel()
        activeOAuthCallbackJob = scope.launch {
            try {
                val parsed = Tone3000Client.parseCallbackUrl(URI(uriString), expectedState = pending.state)
                if (tone3000AuthGen.get() != authGen) return@launch
                _uiState.update { it.copy(tone3000Loading = true, tone3000Error = null) }
                tone3000.exchangeCodeForToken(parsed.code, pending)
                if (tone3000AuthGen.get() != authGen) return@launch
                tone3000.clearPendingPkce()
                if (parsed.selectedToneId != null) {
                    tone3000.pendingWebSelectedToneId = parsed.selectedToneId
                }
                _uiState.update {
                    it.copy(
                        tone3000SignedIn = tone3000.isSignedIn,
                        tone3000Loading = false,
                        pendingWebSelectedToneId = parsed.selectedToneId ?: it.pendingWebSelectedToneId,
                    )
                }
            } catch (e: CancellationException) {
                if (tone3000AuthGen.get() == authGen) {
                    val signedIn = tone3000.isSignedIn
                    _uiState.update {
                        it.copy(
                            tone3000SignedIn = signedIn,
                            tone3000Results = if (signedIn) it.tone3000Results else emptyList(),
                            tone3000Loading = false,
                        )
                    }
                }
                throw e
            } catch (t: Throwable) {
                if (tone3000AuthGen.get() == authGen) {
                    tone3000.clearPendingPkce()
                    val signedIn = tone3000.isSignedIn
                    _uiState.update {
                        it.copy(
                            tone3000SignedIn = signedIn,
                            tone3000Results = if (signedIn) it.tone3000Results else emptyList(),
                            tone3000Loading = false,
                            tone3000Error = t.message,
                        )
                    }
                }
            }
        }
    }

    fun consumePendingWebSelectedToneId(): String? {
        val id = _uiState.value.pendingWebSelectedToneId ?: tone3000.pendingWebSelectedToneId
        tone3000.pendingWebSelectedToneId = null
        _uiState.update { it.copy(pendingWebSelectedToneId = null) }
        return id
    }

    suspend fun fetchTone3000Catalog(
        feed: Tone3000Feed,
        query: String,
        gear: Tone3000GearFilter,
    ) {
        val gen = tone3000CatalogGen.incrementAndGet()
        _uiState.update { it.copy(tone3000Error = null, tone3000Loading = true) }
        try {
            val results = tone3000.fetchTones(feed = feed, query = query, gear = gear)
            if (tone3000CatalogGen.get() != gen) return
            val signedIn = tone3000.isSignedIn
            _uiState.update {
                it.copy(
                    tone3000SignedIn = signedIn,
                    tone3000Results = if (signedIn) results else emptyList(),
                    tone3000Loading = false,
                )
            }
        } catch (e: CancellationException) {
            if (tone3000CatalogGen.get() == gen) {
                val signedIn = tone3000.isSignedIn
                _uiState.update {
                    it.copy(
                        tone3000SignedIn = signedIn,
                        tone3000Results = if (signedIn) it.tone3000Results else emptyList(),
                        tone3000Loading = false,
                    )
                }
            }
            throw e
        } catch (t: Throwable) {
            if (tone3000CatalogGen.get() != gen) return
            val signedIn = tone3000.isSignedIn
            _uiState.update {
                it.copy(
                    tone3000SignedIn = signedIn,
                    tone3000Results = if (signedIn) it.tone3000Results else emptyList(),
                    tone3000Error = t.message,
                    tone3000Loading = false,
                )
            }
        }
    }

    suspend fun fetchTone3000Models(toneId: String): List<Tone3000ModelVariant> = try {
        tone3000.fetchModels(toneId).also { syncTone3000SignedInState() }
    } catch (t: Throwable) {
        syncTone3000SignedInState()
        throw t
    }

    suspend fun fetchTone3000Detail(toneId: String): Tone3000ToneSummary = try {
        tone3000.fetchToneDetail(toneId).also { syncTone3000SignedInState() }
    } catch (t: Throwable) {
        syncTone3000SignedInState()
        throw t
    }

    suspend fun downloadAndApplyTone3000Variant(
        tone: Tone3000ToneSummary,
        variant: Tone3000ModelVariant,
        preferredSlot: ToneAssetKind? = null,
    ): ToneAssetDescriptor {
        val data = try {
            tone3000.downloadModelData(variant).also { syncTone3000SignedInState() }
        } catch (t: Throwable) {
            syncTone3000SignedInState()
            throw t
        }
        val kind = resolveDownloadedKind(tone, variant, data, preferredSlot)
        val stageLabel = deriveStageLabel(tone.title, variant)
        val displayTitle = if (variant.name.equals(tone.title, ignoreCase = true)) {
            tone.title
        } else {
            "${tone.title} ($stageLabel)"
        }
        val asset = withContext(ioDispatcher) {
            store.saveAssetData(
                data = data,
                suggestedFileName = "${tone.title}_${variant.sizeLabel}.${variant.fileExtension}",
                name = displayTitle,
                author = tone.creator,
                kind = kind,
                architecture = variant.architecture,
                toneId = tone.id,
                modelId = variant.id,
                summary = tone.description,
                remoteImageUrl = tone.primaryImageUrl,
                familyId = "tone3000.${tone.id}",
                familyName = tone.title,
                stageLabel = stageLabel,
                stageOrder = 0,
            )
        }
        _uiState.update { it.copy(customAssets = store.customAssets) }
        applyImportedAsset(asset, preferredSlot = kind)

        tone.primaryImageUrl?.let { imgUrl ->
            scope.launch(ioDispatcher) {
                runCatching {
                    val imgBytes = tone3000.downloadImageData(imgUrl)
                    store.saveAssetImage(imgBytes, listOf(asset.id), fileKey = "t3k_${tone.id}", remoteUrl = imgUrl)
                    _uiState.update { it.copy(customAssets = store.customAssets) }
                }
            }
        }
        return asset
    }

    suspend fun downloadAndApplyTone3000Pack(
        tone: Tone3000ToneSummary,
        variants: List<Tone3000ModelVariant>,
        preferredSlot: ToneAssetKind? = null,
        onProgress: (Int, Int) -> Unit = { _, _ -> },
    ): List<ToneAssetDescriptor> {
        val seen = HashSet<String>()
        val chosen = variants.filter { seen.add(it.id) }.take(6)
        if (chosen.isEmpty()) return emptyList()
        val total = chosen.size

        val downloaded = ArrayList<Pair<Tone3000ModelVariant, ByteArray>>(total)
        for ((idx, variant) in chosen.withIndex()) {
            onProgress(idx + 1, total)
            val data = try {
                tone3000.downloadModelData(variant).also { syncTone3000SignedInState() }
            } catch (t: Throwable) {
                syncTone3000SignedInState()
                throw t
            }
            downloaded.add(variant to data)
        }

        val saved = withContext(ioDispatcher) {
            downloaded.mapIndexed { idx, (variant, data) ->
                val kind = resolveDownloadedKind(tone, variant, data, preferredSlot)
                val stageLabel = deriveStageLabel(tone.title, variant)
                store.saveAssetData(
                    data = data,
                    suggestedFileName = "${tone.title}_${idx + 1}_${variant.sizeLabel}.${variant.fileExtension}",
                    name = "${tone.title} ($stageLabel)",
                    author = tone.creator,
                    kind = kind,
                    architecture = variant.architecture,
                    toneId = tone.id,
                    modelId = variant.id,
                    summary = tone.description,
                    remoteImageUrl = tone.primaryImageUrl,
                    familyId = "tone3000.${tone.id}",
                    familyName = tone.title,
                    stageLabel = stageLabel,
                    stageOrder = idx,
                )
            }
        }

        _uiState.update { it.copy(customAssets = store.customAssets) }
        saved.firstOrNull()?.let { first ->
            applyImportedAsset(first, preferredSlot = first.kind)
        }
        emitNotice(ToneNotice.PackLoaded(tone.title, saved.size))

        tone.primaryImageUrl?.let { imgUrl ->
            if (saved.isNotEmpty()) {
                val ids = saved.map { it.id }
                scope.launch(ioDispatcher) {
                    runCatching {
                        val imgBytes = tone3000.downloadImageData(imgUrl)
                        store.saveAssetImage(imgBytes, ids, fileKey = "t3k_${tone.id}", remoteUrl = imgUrl)
                        _uiState.update { it.copy(customAssets = store.customAssets) }
                    }
                }
            }
        }
        return saved
    }

    // MARK: - Internal Helpers

    private fun resolveDownloadedKind(
        tone: Tone3000ToneSummary,
        variant: Tone3000ModelVariant,
        data: ByteArray,
        preferredSlot: ToneAssetKind?,
    ): ToneAssetKind {
        val isIr = variant.fileExtension == "wav" ||
            ToneInterchange.isValidWavHeader(data) ||
            (tone.isIR && variant.fileExtension != "nam")
        return when {
            isIr -> ToneAssetKind.IR
            tone.isFullRig -> ToneAssetKind.FULL_RIG
            preferredSlot == ToneAssetKind.PEDAL -> ToneAssetKind.PEDAL
            preferredSlot == ToneAssetKind.AMP -> ToneAssetKind.AMP
            else -> tone.inferredKind
        }
    }

    private suspend fun readBoundedUriBytes(uri: Uri): ByteArray? = withContext(ioDispatcher) {
        val ctx = context ?: return@withContext null
        runCatching {
            ctx.contentResolver.openInputStream(uri)?.use { stream ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(16 * 1024)
                var total = 0
                while (true) {
                    val n = stream.read(buf)
                    if (n < 0) break
                    total += n
                    if (total > ToneInterchange.MAX_FILE_BYTES) {
                        emitNotice(ToneNotice.FileTooLarge)
                        return@withContext null
                    }
                    out.write(buf, 0, n)
                }
                if (total == 0) {
                    emitNotice(ToneNotice.UnsupportedToneFile)
                    null
                } else {
                    out.toByteArray()
                }
            }
        }.onFailure { err ->
            emitNotice(ToneNotice.RawError(err.message ?: "Failed to read file"))
        }.getOrNull()
    }

    private fun resolveUriDisplayName(uri: Uri): String? {
        val ctx = context ?: return uri.lastPathSegment
        return runCatching {
            ctx.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        }.getOrNull() ?: uri.lastPathSegment
    }

    private fun emitNotice(notice: ToneNotice) {
        _notices.tryEmit(notice)
    }

    companion object {
        internal fun formatSampleRateKhz(sampleRateHz: Int): String =
            if (sampleRateHz % 1000 == 0) {
                (sampleRateHz / 1000).toString()
            } else {
                String.format(Locale.US, "%.1f", sampleRateHz / 1000.0)
            }

        internal fun deriveStageLabel(toneTitle: String, variant: Tone3000ModelVariant): String {
            val raw = variant.name.trim()
            val title = toneTitle.trim()
            if (raw.isEmpty() || raw.equals(title, ignoreCase = true)) {
                return variant.sizeLabel
            }
            var trimmed = raw
            if (trimmed.lowercase(Locale.ROOT).startsWith(title.lowercase(Locale.ROOT))) {
                trimmed = trimmed.drop(title.length).trim { it in " -–—:|/()[]" }
            }
            if (trimmed.isEmpty()) return variant.sizeLabel
            return if (trimmed.length > 22) trimmed.take(21) + "…" else trimmed
        }

        internal fun computeInputFlags(
            route: AudioRouteSummary,
            allowExclusiveOutput: Boolean = true,
        ): Int {
            var flags = 0
            if (route.inputSupportsHighResPcm || (route.isUSBInterface && route.inputEncodingsSummary.isEmpty())) {
                flags = flags or NativeAmpBridge.INPUT_FLAG_PREFER_HIGH_RES
            }
            if (!route.unprocessedInputSupported) {
                flags = flags or NativeAmpBridge.INPUT_FLAG_UNPROCESSED_UNSUPPORTED
            }
            if (route.isUSBInterface) {
                flags = flags or NativeAmpBridge.INPUT_FLAG_USB_DEVICE
            }
            if (allowExclusiveOutput) {
                flags = flags or NativeAmpBridge.INPUT_FLAG_ALLOW_EXCLUSIVE_OUTPUT
            }
            return flags
        }

        internal fun formatRenderTelemetry(
            t: NativeAmpRenderTelemetry,
            status: NativeAudioStatus,
            reason: String,
            mode: String,
            isPlaying: Boolean,
            inputGainDb: Float = 0f,
            rawInPeakLinear: Float = 0f,
            rawInRmsLinear: Float = 0f,
            inPeakLinear: Float = 0f,
            outPeakLinear: Float = 0f,
            inClip: Boolean = false,
            limHit: Boolean = false,
            requestedInputDeviceId: Int = 0,
        ): String {
            val cb = max(1L, t.callbackCount)
            val avgUs = (t.renderTotalNs / cb) / 1000L
            val maxUs = t.renderMaxNs / 1000L
            val pullAvgUs = (t.pullTotalNs / cb) / 1000L
            val pullMaxUs = t.pullMaxNs / 1000L
            val procMaxUs = t.processMaxNs / 1000L
            val pedalUs = t.pedalNamMaxNs / 1000L
            val ampUs = t.ampNamMaxNs / 1000L
            val cabUs = t.cabIrMaxNs / 1000L
            val gapMaxUs = t.maxCallbackGapNs / 1000L
            val sr = if (t.sampleRate > 1000.0) t.sampleRate else 48_000.0
            val framesForBudget = if (t.maxFrames > 0) t.maxFrames else t.lastFrames
            val budgetUs = if (framesForBudget > 0) ((framesForBudget.toDouble() / sr) * 1_000_000.0).roundToInt() else 0
            val rawPeakDb = AudioMeterMath.linearToDb(rawInPeakLinear)
            val rawRmsDb = AudioMeterMath.linearToDb(rawInRmsLinear)
            val rawInDbStr = if (rawPeakDb <= AudioMeterMath.SILENCE_DB) {
                "-∞"
            } else {
                String.format(Locale.US, "%.1f[pk=%.3f,rms=%s]", rawPeakDb, rawInPeakLinear, AudioMeterMath.formatDb(rawRmsDb))
            }
            val inDbStr = AudioMeterMath.formatDb(AudioMeterMath.linearToDb(inPeakLinear))
            val outDbStr = AudioMeterMath.formatDb(AudioMeterMath.linearToDb(outPeakLinear))
            return "why=$reason mode=$mode tier=${if (status.directUsbActive) "DIRECT_USB" else "AAUDIO"} " +
                "opt=${if (t.dspOptimized) 1 else 0} adpf=${if (status.adpfActive) 1 else 0} " +
                "play=${if (isPlaying) 1 else 0} " +
                "perfMode=${if (status.outputLowLatency) "LOW_LATENCY" else "NONE"} " +
                "sharingMode=in:${if (status.inputSharingExclusive) "EXCL" else "SHARED"},out:${if (status.outputSharingExclusive) "EXCL" else "SHARED"} " +
                "mmap=in:${if (status.inputMMapUsed) 1 else 0},out:${if (status.outputMMapUsed) 1 else 0} " +
                "directUsb=${if (status.directUsbActive) 1 else 0}(pkts=${status.directUsbPacketsPerUrb},isoErr=${status.directUsbIsoErrors}) " +
                "inDev=${status.inputDeviceIdActual}(req=$requestedInputDeviceId) sid=${status.inputSessionId} " +
                "inPreset=${status.inputPresetLabel} inFmt=${status.inputFormatLabel}(hw=${status.inputHardwareFormatLabel}) " +
                "burstFrames=in:${status.inputBurstFrames},out:${status.outputBurstFrames} " +
                "bufFrames=in:${status.inputBufferFrames},out:${status.outputBufferFrames} " +
                "rtl=${String.format(Locale.US, "%.1f", status.estimatedRoundTripLatencyMs)}ms " +
                "sr=${sr.toInt()} cb=${t.callbackCount} frames=${t.minFrames}..${t.maxFrames} budgetUs=$budgetUs " +
                "renderAvgUs=$avgUs renderMaxUs=$maxUs pullAvgUs=$pullAvgUs pullMaxUs=$pullMaxUs procMaxUs=$procMaxUs " +
                "stageMaxUs(pedal=$pedalUs,amp=$ampUs,cab=$cabUs) " +
                "inGainDb=${String.format(Locale.US, "%.1f", inputGainDb)} levels(rawIn=$rawInDbStr,in=$inDbStr,out=$outDbStr,clip=${if (inClip) 1 else 0},lim=${if (limHit) 1 else 0}) " +
                "xruns=in:${status.inputXRuns},out:${status.outputXRuns} underruns=${status.ringUnderruns} " +
                "overruns=${t.overrunCount} near=${t.nearOverrunCount} lateGaps=${t.lateGapCount} maxGapUs=$gapMaxUs " +
                "pullErr=${t.pullErrorCount}(${t.lastPullStatus}) xfade=${t.xfadeCallbacks} " +
                "resample=amp:${if (t.ampResampling) 1 else 0},pedal:${if (t.pedalResampling) 1 else 0} irTail=${t.irTailPartitions}"
        }
    }
}

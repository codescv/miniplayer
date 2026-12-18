package com.miniplayer.app.player

import com.miniplayer.app.core.diag.AppDiagLog
import com.miniplayer.app.core.model.BeatGrid
import com.miniplayer.app.core.model.BeatGridConfidence
import com.miniplayer.app.core.model.BeatGridSource
import com.miniplayer.app.core.model.CountInMode
import com.miniplayer.app.core.model.PracticeBookmark
import com.miniplayer.app.core.model.PracticeLoopMode
import com.miniplayer.app.core.model.PracticeMath
import com.miniplayer.app.core.model.PracticeState
import com.miniplayer.app.core.model.SpeedTrainerConfig
import com.miniplayer.app.core.model.StemMixConfig
import com.miniplayer.app.core.model.StemType
import com.miniplayer.app.core.model.VideoSeekMode
import com.miniplayer.app.core.tone.SongToneArrangement
import com.miniplayer.app.core.tone.SongToneSection
import kotlin.math.abs
import kotlin.math.roundToLong
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

enum class AbLoopUiState {
    IDLE,
    A_SET_WAITING,
    ACTIVE_OR_SUSPENDED,
}

/** §3.9 outcome when a `.stems`-based grid arrives after separation finishes. */
enum class StemsRegridDecision {
    /** Current grid is MANUAL: never touched. */
    KEEP_MANUAL,
    /** Same phase (|Δanchor| < T/4) and |Δbpm| < 0.3: replace without user-visible change. */
    REPLACE_SILENTLY,
    /** Old grid was low-confidence: replace and re-snap loops. */
    REPLACE_AND_RESNAP,
    /** Old grid was confident: keep it and offer the new one ("检测到更准的节拍网格 — 应用?"). */
    OFFER_TO_USER,
}

enum class PreviousButtonOutcome {
    RESTARTED_FROM_A,
    JUMPED_TO_TRACK_START,
    SKIPPED_TO_PREVIOUS_TRACK,
}

interface LoopPlayerPort {
    val currentPositionMs: Long
    val durationMs: Long
    val isPlaying: Boolean
    fun scheduleBoundaryMessage(positionMs: Long, onReached: () -> Unit)
    fun cancelBoundaryMessage()
    fun applyPlaybackParameters(speed: Float, pitch: Float)
    fun applyStemMix(stemMix: StemMixConfig) {}
    fun configureExactSeek()
    fun configureFastVideoKeyframeSeek()
    fun seekToPosition(positionMs: Long)
    fun play()
    fun pause()
    fun skipToPreviousItem(): Boolean
}

/**
 * Sample-accurate A-B practice loop state machine, bar-boundary snap coordinator, formant & 5-stem
 * DSP parameter controller, adaptive GOP seek coordinator, and progressive Speed Trainer engine.
 * All player interactions go through [LoopPlayerPort], which executes strictly on
 * `exoPlayer.applicationLooper`.
 */
class PracticeLoopEngine(
    private val port: LoopPlayerPort,
    private val metronome: CountInMetronome,
    private val onStatePersisted: (PracticeState) -> Unit = {},
    private val onHapticEvent: () -> Unit = {},
    private val onStemSliderActivated: () -> Unit = {},
) {
    private val _practiceState = MutableStateFlow(PracticeState(itemId = -1L))
    val practiceState: StateFlow<PracticeState> = _practiceState.asStateFlow()

    private val _isPracticeModeActive = MutableStateFlow(false)
    val isPracticeModeActive: StateFlow<Boolean> = _isPracticeModeActive.asStateFlow()

    private val _speedTrainer = MutableStateFlow(SpeedTrainerConfig())
    val speedTrainer: StateFlow<SpeedTrainerConfig> = _speedTrainer.asStateFlow()

    private val _completedLoopCount = MutableStateFlow(0)
    val completedLoopCount: StateFlow<Int> = _completedLoopCount.asStateFlow()

    private val _usingFastVideoSeek = MutableStateFlow(false)
    val usingFastVideoSeek: StateFlow<Boolean> = _usingFastVideoSeek.asStateFlow()

    private val _activeBookmarkId = MutableStateFlow<Long?>(null)
    val activeBookmarkId: StateFlow<Long?> = _activeBookmarkId.asStateFlow()

    /**
     * Ephemeral loop bounds installed by 3-way [PracticeLoopMode] (`SECTION` / `TRACK`).
     * NEVER persisted to [PracticeState.activeAMs] / [PracticeState.activeBMs] (Amendment A3).
     */
    private var ephemeralLoopBounds: Pair<Long, Long>? = null
    private val _ephemeralLoopBounds = MutableStateFlow<Pair<Long, Long>?>(null)
    val ephemeralLoopBoundsFlow: StateFlow<Pair<Long, Long>?> = _ephemeralLoopBounds.asStateFlow()

    private var currentIsVideo: Boolean = false
    private var clickSoundEnabled: Boolean = true
    private var pendingLoopSeekStartElapsedMs: Long? = null
    private var lastPrevTapElapsedMs: Long? = null

    val isClickSoundEnabled: Boolean
        get() = clickSoundEnabled

    val abUiState: AbLoopUiState
        get() {
            val s = _practiceState.value
            return when {
                s.activeAMs != null && s.activeBMs != null -> AbLoopUiState.ACTIVE_OR_SUSPENDED
                s.activeAMs != null -> AbLoopUiState.A_SET_WAITING
                else -> AbLoopUiState.IDLE
            }
        }

    /**
     * Effective active loop region respecting Option (b) precedence:
     * 1. `practiceLoopMode == SECTION` or `TRACK` -> [ephemeralLoopBounds] (manual A-B suspended, not erased).
     * 2. `practiceLoopMode == OFF` -> manual A-B `[activeAMs, activeBMs]` when `loopEnabled`.
     */
    val effectiveLoopBounds: Pair<Long, Long>?
        get() {
            if (!_isPracticeModeActive.value) return null
            val s = _practiceState.value
            if (s.practiceLoopMode != PracticeLoopMode.OFF) {
                return ephemeralLoopBounds?.takeIf { it.second > it.first }
            }
            val a = s.activeAMs
            val b = s.activeBMs
            return if (s.loopEnabled && a != null && b != null && b > a) a to b else null
        }

    val abLoopOwnsRepeat: Boolean
        get() = effectiveLoopBounds != null

    fun setClickSoundEnabled(enabled: Boolean) {
        clickSoundEnabled = enabled
    }

    /**
     * Binds a new track's [PracticeState] and sets whether Practice Mode is active. Always cancels
     * any previous track's `PlayerMessage` and `CountInMetronome` timer first.
     */
    fun bindTrack(
        state: PracticeState,
        isVideo: Boolean,
        activatePracticeMode: Boolean,
        jumpBookmark: PracticeBookmark? = null,
        autoTriggerInitialLoop: Boolean = false,
    ) {
        metronome.cancel()
        metronome.resetTapHistory()
        pendingLoopSeekStartElapsedMs = null
        lastPrevTapElapsedMs = null
        currentIsVideo = isVideo
        _usingFastVideoSeek.value = false
        _completedLoopCount.value = 0
        _speedTrainer.update { it.copy(enabled = false, currentLoopInStep = 0) }
        ephemeralLoopBounds = null
        _ephemeralLoopBounds.value = null

        val effectiveState = if (jumpBookmark != null) {
            state.copy(
                activeAMs = jumpBookmark.aMs,
                activeBMs = jumpBookmark.bMs,
                loopEnabled = true,
                practiceLoopMode = PracticeLoopMode.OFF,
                practiceSpeed = jumpBookmark.savedSpeed?.let(PracticeMath::clampSpeed) ?: state.practiceSpeed,
            )
        } else {
            state
        }
        _activeBookmarkId.value = jumpBookmark?.bookmarkId
        _practiceState.value = effectiveState
        _isPracticeModeActive.value = activatePracticeMode

        syncSonicParameters()
        syncSeekModeForTrack()
        syncLoopBoundaryMessage()

        if (jumpBookmark != null && activatePracticeMode) {
            onStatePersisted(effectiveState)
        }
        val hasActiveLoop = effectiveState.loopEnabled &&
            effectiveState.activeAMs != null &&
            effectiveState.activeBMs != null &&
            effectiveState.activeBMs > effectiveState.activeAMs
        if (activatePracticeMode && hasActiveLoop && (jumpBookmark != null || autoTriggerInitialLoop)) {
            triggerJumpToA(autoPlay = true)
        }
    }

    fun setPracticeModeActive(active: Boolean) {
        if (_isPracticeModeActive.value == active) return
        AppDiagLog.log(AppDiagLog.TAG_PRACTICE, "mode active=$active")
        metronome.cancel()
        _isPracticeModeActive.value = active
        if (!active) {
            port.cancelBoundaryMessage()
            port.configureExactSeek()
            port.applyStemMix(StemMixConfig())
            port.applyPlaybackParameters(1.0f, 1.0f)
            _speedTrainer.update { it.copy(currentLoopInStep = 0) }
        } else {
            syncSonicParameters()
            syncSeekModeForTrack()
            syncLoopBoundaryMessage()
        }
    }

    fun setTonePresetId(presetId: String?) {
        val clean = presetId?.trim()?.takeIf { it.isNotEmpty() }
        if (_practiceState.value.tonePresetId == clean) return
        updatePracticeState { it.copy(tonePresetId = clean) }
    }

    /**
     * Switches the 3-way Practice Loop Mode (`OFF` / `TRACK` / `SECTION`).
     *
     * Amendment A3 (Suspend, NOT Erase): when entering `SECTION` or `TRACK`, sets
     * `loopEnabled = false` and installs [ephemeralLoopBounds], while preserving persisted
     * `activeAMs` / `activeBMs` completely untouched.
     */
    fun setPracticeLoopMode(
        mode: PracticeLoopMode,
        sections: List<SongToneSection> = emptyList(),
        positionMs: Long = port.currentPositionMs,
        durationMs: Long = port.durationMs,
    ) {
        val resolved = mode.resolved(sections.size > 1)
        metronome.cancel()
        if (resolved == PracticeLoopMode.OFF) {
            ephemeralLoopBounds = null
            _ephemeralLoopBounds.value = null
            updatePracticeState { it.copy(practiceLoopMode = PracticeLoopMode.OFF) }
            syncLoopBoundaryMessage()
            return
        }

        val nextBounds = resolveEphemeralBounds(resolved, sections, positionMs, durationMs)
        ephemeralLoopBounds = nextBounds
        _ephemeralLoopBounds.value = nextBounds
        _completedLoopCount.value = 0
        _speedTrainer.update { it.copy(currentLoopInStep = 0) }
        updatePracticeState {
            it.copy(
                practiceLoopMode = resolved,
                loopEnabled = false,
            )
        }
        syncLoopBoundaryMessage()
    }

    fun cyclePracticeLoopMode(
        sections: List<SongToneSection>,
        positionMs: Long = port.currentPositionMs,
        durationMs: Long = port.durationMs,
    ) {
        val nextMode = _practiceState.value.practiceLoopMode.next(sections.size > 1)
        setPracticeLoopMode(nextMode, sections, positionMs, durationMs)
    }

    /**
     * Synchronizes ephemeral loop bounds for `SECTION` or `TRACK` mode after a seek, track load,
     * section split, or section merge. Merging back to `<= 1` section automatically downgrades
     * `SECTION -> OFF` and clears [ephemeralLoopBounds]. Never mutates persisted `activeAMs`/`activeBMs`.
     */
    fun syncPracticeLoop(
        sections: List<SongToneSection>,
        positionMs: Long = port.currentPositionMs,
        durationMs: Long = port.durationMs,
    ) {
        val current = _practiceState.value
        val resolved = current.practiceLoopMode.resolved(sections.size > 1)
        if (resolved != current.practiceLoopMode) {
            ephemeralLoopBounds = null
            _ephemeralLoopBounds.value = null
            updatePracticeState { it.copy(practiceLoopMode = resolved) }
            syncLoopBoundaryMessage()
            return
        }

        when (resolved) {
            PracticeLoopMode.OFF -> {
                if (ephemeralLoopBounds != null) {
                    ephemeralLoopBounds = null
                    _ephemeralLoopBounds.value = null
                    syncLoopBoundaryMessage()
                }
            }
            PracticeLoopMode.TRACK, PracticeLoopMode.SECTION -> {
                val nextBounds = resolveEphemeralBounds(resolved, sections, positionMs, durationMs)
                val changed = nextBounds != ephemeralLoopBounds
                ephemeralLoopBounds = nextBounds
                _ephemeralLoopBounds.value = nextBounds
                if (current.loopEnabled) {
                    updatePracticeState { it.copy(loopEnabled = false) }
                }
                if (changed) {
                    _completedLoopCount.value = 0
                    _speedTrainer.update { it.copy(currentLoopInStep = 0) }
                    syncLoopBoundaryMessage()
                }
            }
        }
    }

    private fun resolveEphemeralBounds(
        mode: PracticeLoopMode,
        sections: List<SongToneSection>,
        positionMs: Long,
        durationMs: Long,
    ): Pair<Long, Long>? = when (mode) {
        PracticeLoopMode.OFF -> null
        PracticeLoopMode.TRACK -> {
            if (durationMs >= PracticeMath.MIN_LOOP_SPAN_MS) 0L to durationMs else null
        }
        PracticeLoopMode.SECTION -> {
            val sec = SongToneArrangement.sectionForLooping(sections, positionMs, durationMs) ?: return null
            val range = SongToneArrangement.resolvedRange(sec, sections, durationMs) ?: return null
            PracticeMath.normalizeLoopPoints(range.first, range.last, durationMs)
        }
    }

    fun markPointA(atMs: Long = port.currentPositionMs) {
        metronome.cancel()
        _activeBookmarkId.value = null
        ephemeralLoopBounds = null
        _ephemeralLoopBounds.value = null
        val current = _practiceState.value
        val rawA = atMs.coerceAtLeast(0L)
        val safeA = if (_isPracticeModeActive.value && current.barSnapEnabled) {
            current.beatGrid().snapPointA(rawA, port.durationMs)
        } else {
            rawA
        }
        updatePracticeState {
            it.copy(
                activeAMs = safeA,
                activeBMs = null,
                loopEnabled = false,
                practiceLoopMode = PracticeLoopMode.OFF,
            )
        }
        syncLoopBoundaryMessage()
    }

    fun markPointBAndLoop(atMs: Long = port.currentPositionMs) {
        val current = _practiceState.value
        val rawA = current.activeAMs ?: 0L
        val dur = port.durationMs
        val (candA, candB) = if (_isPracticeModeActive.value && current.barSnapEnabled) {
            val grid = current.beatGrid()
            if (atMs < rawA) {
                val snappedLo = grid.snapPointA(atMs.coerceAtLeast(0L), dur)
                val snappedHi = grid.snapPointB(snappedLo, rawA, dur)
                snappedLo to snappedHi
            } else {
                rawA to grid.snapPointB(rawA, atMs, dur)
            }
        } else {
            rawA to atMs
        }
        val normalized = PracticeMath.normalizeLoopPoints(candA, candB, dur) ?: return
        metronome.cancel()
        _activeBookmarkId.value = null
        ephemeralLoopBounds = null
        _ephemeralLoopBounds.value = null
        _completedLoopCount.value = 0
        _speedTrainer.update { it.copy(currentLoopInStep = 0) }
        updatePracticeState {
            it.copy(
                activeAMs = normalized.first,
                activeBMs = normalized.second,
                loopEnabled = true,
                practiceLoopMode = PracticeLoopMode.OFF,
            )
        }
        syncLoopBoundaryMessage()
        triggerJumpToA(autoPlay = true)
    }

    fun setLoopPointsFromDrag(
        aMs: Long,
        bMs: Long,
        commitPersist: Boolean,
        draggingHandle: String? = null,
    ) {
        val current = _practiceState.value
        val dur = port.durationMs
        val (candA, candB) = if (_isPracticeModeActive.value && current.barSnapEnabled) {
            current.beatGrid().snapDraggedLoopPoints(aMs, bMs, draggingHandle, dur)
        } else {
            aMs to bMs
        }
        val normalized = PracticeMath.normalizeLoopPoints(candA, candB, dur) ?: return
        metronome.cancel()
        _activeBookmarkId.value = null
        ephemeralLoopBounds = null
        _ephemeralLoopBounds.value = null
        val next = current.copy(
            activeAMs = normalized.first,
            activeBMs = normalized.second,
            loopEnabled = true,
            practiceLoopMode = PracticeLoopMode.OFF,
        )
        _practiceState.value = next
        if (commitPersist) {
            if (next.itemId > 0L) {
                onStatePersisted(next)
            }
            syncLoopBoundaryMessage()
            if (port.currentPositionMs >= normalized.second && _isPracticeModeActive.value) {
                triggerJumpToA(autoPlay = port.isPlaying)
            }
        } else {
            port.cancelBoundaryMessage()
        }
    }

    fun nudgePointA(deltaMs: Long) {
        val current = _practiceState.value
        val aMs = current.activeAMs ?: return
        val dur = port.durationMs.takeIf { it > 0L } ?: Long.MAX_VALUE
        val maxA = current.activeBMs?.let { (it - PracticeMath.MIN_LOOP_SPAN_MS).coerceAtLeast(0L) } ?: dur
        val nextA = (aMs + deltaMs).coerceIn(0L, maxA)
        if (nextA == aMs) return

        metronome.cancel()
        _activeBookmarkId.value = null
        ephemeralLoopBounds = null
        _ephemeralLoopBounds.value = null
        updatePracticeState { it.copy(activeAMs = nextA, practiceLoopMode = PracticeLoopMode.OFF) }
        syncLoopBoundaryMessage()
        onHapticEvent()
    }

    fun nudgePointB(deltaMs: Long) {
        val current = _practiceState.value
        val aMs = current.activeAMs ?: return
        val bMs = current.activeBMs ?: return
        val dur = port.durationMs.takeIf { it > 0L } ?: Long.MAX_VALUE
        val minB = (aMs + PracticeMath.MIN_LOOP_SPAN_MS).coerceAtMost(dur)
        val nextB = (bMs + deltaMs).coerceIn(minB, dur)
        if (nextB == bMs) return

        metronome.cancel()
        _activeBookmarkId.value = null
        ephemeralLoopBounds = null
        _ephemeralLoopBounds.value = null
        updatePracticeState { it.copy(activeBMs = nextB, practiceLoopMode = PracticeLoopMode.OFF) }
        syncLoopBoundaryMessage()
        onHapticEvent()

        if (_isPracticeModeActive.value && _practiceState.value.loopEnabled && port.currentPositionMs >= nextB) {
            triggerJumpToA(autoPlay = port.isPlaying)
        }
    }

    fun toggleLoopSuspended() {
        val current = _practiceState.value
        if (current.activeAMs == null || current.activeBMs == null) return
        val nextEnabled = !current.loopEnabled
        AppDiagLog.log(
            AppDiagLog.TAG_PRACTICE,
            "abLoop enabled=$nextEnabled a=${current.activeAMs} b=${current.activeBMs}",
        )
        metronome.cancel()
        _speedTrainer.update { it.copy(currentLoopInStep = 0) }
        if (nextEnabled) {
            ephemeralLoopBounds = null
            _ephemeralLoopBounds.value = null
        }
        updatePracticeState {
            it.copy(
                loopEnabled = nextEnabled,
                practiceLoopMode = if (nextEnabled) PracticeLoopMode.OFF else it.practiceLoopMode,
            )
        }
        syncLoopBoundaryMessage()
        if (nextEnabled && _isPracticeModeActive.value) {
            val pos = port.currentPositionMs
            if (pos < current.activeAMs || pos >= current.activeBMs) {
                triggerJumpToA(autoPlay = port.isPlaying)
            }
        }
    }

    fun clearLoop() {
        metronome.cancel()
        _activeBookmarkId.value = null
        ephemeralLoopBounds = null
        _ephemeralLoopBounds.value = null
        _completedLoopCount.value = 0
        _speedTrainer.update { it.copy(enabled = false, currentLoopInStep = 0) }
        updatePracticeState {
            it.copy(
                activeAMs = null,
                activeBMs = null,
                loopEnabled = false,
                practiceLoopMode = PracticeLoopMode.OFF,
            )
        }
        syncLoopBoundaryMessage()
    }

    fun restartFromA() {
        val s = _practiceState.value
        val activeBounds = effectiveLoopBounds
        if (activeBounds != null) {
            metronome.cancel()
            _speedTrainer.update { it.copy(currentLoopInStep = 0) }
            syncLoopBoundaryMessage()
            triggerJumpToA(autoPlay = true)
            return
        }
        val aMs = s.activeAMs
        if (aMs == null) {
            metronome.cancel()
            port.seekToPosition(0L)
            return
        }
        metronome.cancel()
        _speedTrainer.update { it.copy(currentLoopInStep = 0) }
        if (s.activeBMs != null && !s.loopEnabled) {
            ephemeralLoopBounds = null
            _ephemeralLoopBounds.value = null
            updatePracticeState { it.copy(loopEnabled = true, practiceLoopMode = PracticeLoopMode.OFF) }
        }
        syncLoopBoundaryMessage()
        triggerJumpToA(autoPlay = true)
    }

    fun activateBookmark(bookmark: PracticeBookmark) {
        metronome.cancel()
        port.cancelBoundaryMessage()
        _activeBookmarkId.value = bookmark.bookmarkId
        ephemeralLoopBounds = null
        _ephemeralLoopBounds.value = null
        _completedLoopCount.value = 0
        _speedTrainer.update { it.copy(currentLoopInStep = 0) }
        updatePracticeState { state ->
            state.copy(
                activeAMs = bookmark.aMs,
                activeBMs = bookmark.bMs,
                loopEnabled = true,
                practiceLoopMode = PracticeLoopMode.OFF,
                practiceSpeed = bookmark.savedSpeed?.let(PracticeMath::clampSpeed) ?: state.practiceSpeed,
            )
        }
        if (!_isPracticeModeActive.value) {
            _isPracticeModeActive.value = true
        }
        syncSonicParameters()
        syncLoopBoundaryMessage()
        triggerJumpToA(autoPlay = true)
    }

    fun handlePreviousButtonTap(nowElapsedMs: Long = CountInMetronome.monotonicNowMs()): PreviousButtonOutcome {
        val hasActiveLoop = effectiveLoopBounds != null

        if (hasActiveLoop) {
            val prevTap = lastPrevTapElapsedMs
            val isDoubleTap = prevTap != null && (nowElapsedMs - prevTap) <= DOUBLE_TAP_WINDOW_MS
            if (isDoubleTap) {
                lastPrevTapElapsedMs = null
                metronome.cancel()
                return if (port.currentPositionMs > 3_000L || !port.skipToPreviousItem()) {
                    port.seekToPosition(0L)
                    syncLoopBoundaryMessage()
                    PreviousButtonOutcome.JUMPED_TO_TRACK_START
                } else {
                    PreviousButtonOutcome.SKIPPED_TO_PREVIOUS_TRACK
                }
            } else {
                lastPrevTapElapsedMs = nowElapsedMs
                restartFromA()
                return PreviousButtonOutcome.RESTARTED_FROM_A
            }
        }

        metronome.cancel()
        return if (port.currentPositionMs > 3_000L || !port.skipToPreviousItem()) {
            port.seekToPosition(0L)
            syncLoopBoundaryMessage()
            PreviousButtonOutcome.JUMPED_TO_TRACK_START
        } else {
            PreviousButtonOutcome.SKIPPED_TO_PREVIOUS_TRACK
        }
    }

    fun setPracticeSpeed(speed: Float, fromManualControl: Boolean = true) {
        val clamped = PracticeMath.clampSpeed(speed)
        if (fromManualControl) {
            _speedTrainer.update { it.copy(currentLoopInStep = 0) }
        }
        updatePracticeState { it.copy(practiceSpeed = clamped) }
        syncSonicParameters()
        AppDiagLog.log(AppDiagLog.TAG_PRACTICE, "speed=$clamped manual=$fromManualControl")
    }

    fun stepPracticeSpeed(delta: Float) {
        setPracticeSpeed(_practiceState.value.practiceSpeed + delta, fromManualControl = true)
    }

    fun setPitchShift(semitones: Int, cents: Int = _practiceState.value.pitchCents) {
        val st = semitones.coerceIn(-6, 6)
        val ct = cents.coerceIn(-50, 50)
        updatePracticeState { it.copy(pitchSemitones = st, pitchCents = ct) }
        syncSonicParameters()
        AppDiagLog.log(AppDiagLog.TAG_PRACTICE, "pitch=${st}st/${ct}c")
    }

    fun setStemMix(stemMix: StemMixConfig) {
        val clean = stemMix.sanitized()
        updatePracticeState { it.copy(stemMix = clean) }
        syncSonicParameters()
        if (!clean.isUnity) {
            onStemSliderActivated()
        }
    }

    fun setStemVolume(stem: StemType, gain: Float, commitPersist: Boolean = true) {
        val updatedMix = _practiceState.value.stemMix.withSliderGain(stem, gain)
        val next = _practiceState.value.copy(stemMix = updatedMix)
        _practiceState.value = next
        syncSonicParameters()
        if (commitPersist && next.itemId > 0L) {
            onStatePersisted(next)
        }
        if (!updatedMix.isUnity) {
            onStemSliderActivated()
        }
    }

    fun toggleStemMute(stem: StemType) {
        val cur = _practiceState.value.stemMix
        val nextMuted = if (stem in cur.mutedStems) cur.mutedStems - stem else cur.mutedStems + stem
        val nextSolo = if (cur.soloStem == stem && stem in nextMuted) null else cur.soloStem
        setStemMix(cur.copy(mutedStems = nextMuted, soloStem = nextSolo))
        onHapticEvent()
    }

    fun toggleStemSolo(stem: StemType) {
        val cur = _practiceState.value.stemMix
        val nextSolo = if (cur.soloStem == stem) null else stem
        val nextMuted = if (nextSolo != null) cur.mutedStems - nextSolo else cur.mutedStems
        setStemMix(cur.copy(mutedStems = nextMuted, soloStem = nextSolo))
        onHapticEvent()
    }

    fun resetStemMix() {
        setStemMix(StemMixConfig())
        onHapticEvent()
    }

    /**
     * Beat-only 1-tap toggle (`OFF <-> BEAT_4`).
     */
    fun cycleCountInMode() {
        val next = if (_practiceState.value.countInMode == CountInMode.OFF) {
            CountInMode.BEAT_4
        } else {
            CountInMode.OFF
        }
        metronome.cancel()
        updatePracticeState { it.copy(countInMode = next) }
    }

    fun setCountInMode(mode: CountInMode) {
        metronome.cancel()
        updatePracticeState { it.copy(countInMode = mode.normalizeBeatOnly()) }
    }

    fun togglePreRoll() {
        updatePracticeState { it.copy(preRollEnabled = !it.preRollEnabled) }
    }

    fun toggleBarSnap() {
        setBarSnapEnabled(!_practiceState.value.barSnapEnabled)
    }

    fun setBarSnapEnabled(enabled: Boolean) {
        updatePracticeState { state ->
            if (enabled && state.activeAMs != null && state.activeBMs != null) {
                val snapped = state.beatGrid().snapDraggedLoopPoints(
                    aMs = state.activeAMs,
                    bMs = state.activeBMs,
                    draggingHandle = null,
                    durationMs = port.durationMs,
                )
                val normalized = PracticeMath.normalizeLoopPoints(snapped.first, snapped.second, port.durationMs)
                if (normalized != null) {
                    state.copy(
                        barSnapEnabled = true,
                        activeAMs = normalized.first,
                        activeBMs = normalized.second,
                    )
                } else {
                    state.copy(barSnapEnabled = true)
                }
            } else if (enabled && state.activeAMs != null) {
                state.copy(
                    barSnapEnabled = true,
                    activeAMs = state.beatGrid().snapPointA(state.activeAMs, port.durationMs),
                )
            } else {
                state.copy(barSnapEnabled = enabled)
            }
        }
        syncLoopBoundaryMessage()
        onHapticEvent()
    }

    /**
     * Sets the bar anchor (Beat 1) to [posMs] **without** modulo-folding it into the first bar and marks
     * the grid [BeatGridSource.MANUAL]. When [snapToExistingBeat] is true (default: only when the current
     * grid came from a detector), the position is first snapped to the nearest beat of the existing grid
     * so the user only fixes the bar phase and never introduces reaction-time jitter.
     */
    fun alignDownbeatToCurrentPosition(
        posMs: Long = port.currentPositionMs,
        snapToExistingBeat: Boolean? = null,
    ) {
        val dur = port.durationMs
        updatePracticeState { state ->
            val safePos = posMs.coerceAtLeast(0L)
            val oldGrid = state.beatGrid()
            val shouldSnap = snapToExistingBeat ?: state.beatGridSource.isDetectorGrid()
            val newDownbeat = if (shouldSnap) nearestBeatMs(oldGrid, safePos) else safePos
            val updated = state.copy(
                firstDownbeatMs = newDownbeat,
                beatGridSource = BeatGridSource.MANUAL,
            )
            reSnapLoopForUpdatedBeatGrid(updated, dur, shouldReSnapActiveLoop = state.barSnapEnabled)
        }
        syncLoopBoundaryMessage()
        onHapticEvent()
    }

    /**
     * Rekordbox-style insurance: moves Beat 1 by whole beats (`-1`, `+1`, `+2` = half-bar flip) on the
     * existing precise grid. Loops that sat on the old bar grid are translated by the same amount.
     */
    fun shiftDownbeatByBeats(deltaBeats: Int) {
        if (deltaBeats == 0) return
        val state = _practiceState.value
        val deltaMs = (deltaBeats * state.beatGrid().beatDurationMs).roundToLong()
        moveDownbeatBy(deltaMs)
    }

    /** Fine-nudges Beat 1 by [deltaMs] (UI uses ±10 ms) and marks the grid [BeatGridSource.MANUAL]. */
    fun nudgeDownbeatMs(deltaMs: Long) {
        if (deltaMs == 0L) return
        moveDownbeatBy(deltaMs)
    }

    private fun moveDownbeatBy(deltaMs: Long) {
        val dur = port.durationMs
        updatePracticeState { state ->
            val oldGrid = state.beatGrid()
            val updated = state.copy(
                firstDownbeatMs = state.firstDownbeatMs + deltaMs,
                beatGridSource = BeatGridSource.MANUAL,
            )
            translateLoopIfOnGrid(oldGrid, updated, deltaMs, dur)
        }
        syncLoopBoundaryMessage()
        onHapticEvent()
    }

    /** Manual integer BPM (±1 buttons, tap tempo, LAN). Keeps the anchor; marks [BeatGridSource.MANUAL]. */
    fun setBpm(bpm: Int) {
        setBpmPrecise(PracticeMath.clampBpm(bpm).toDouble())
    }

    /** Manual fractional BPM. Keeps the anchor; marks [BeatGridSource.MANUAL]. */
    fun setBpmPrecise(bpm: Double) {
        val dur = port.durationMs
        updatePracticeState { state ->
            reSnapLoopForUpdatedBeatGrid(
                state.withBpmPrecise(bpm).copy(beatGridSource = BeatGridSource.MANUAL),
                dur,
                shouldReSnapActiveLoop = _activeBookmarkId.value == null,
            )
        }
        syncLoopBoundaryMessage()
    }

    /** ±N BPM buttons: keeps the fractional part of a detected tempo (120.4 + 1 = 121.4). */
    fun adjustBpmBy(delta: Int) {
        if (delta == 0) return
        setBpmPrecise(_practiceState.value.exactBpm + delta)
    }

    fun applyAutoDetectedBpm(bpm: Int) {
        if (_practiceState.value.beatGridSource == BeatGridSource.MANUAL) return
        val safe = PracticeMath.clampBpm(bpm)
        updatePracticeState { it.withBpmPrecise(safe.toDouble()) }
    }

    /**
     * Applies a detector [grid] **atomically** (tempo, anchor, meter, phrase offset and source in one
     * state transition). Overwrites iff the current grid is not [BeatGridSource.MANUAL] or [force] is
     * set (the user pressed "重新检测"); a non-forced mix-based grid never downgrades an `AUTO_STEMS`
     * grid. When [reSnapLoops] is true, loops that were snapped to the old bar grid are re-snapped.
     *
     * @return true if the practice state was changed.
     */
    fun applyAutoDetectedBeatGrid(grid: BeatGrid, force: Boolean = false, reSnapLoops: Boolean = true): Boolean {
        val current = _practiceState.value
        if (!shouldApplyAutoDetectedGrid(current, grid, force)) return false
        val dur = port.durationMs
        val candidate = applyGridFields(current, grid)
        if (candidate == current) return false
        val oldGrid = current.beatGrid()
        updatePracticeState { state ->
            val updated = applyGridFields(state, grid)
            reSnapLoopForUpdatedBeatGrid(
                state = updated,
                durationMs = dur,
                shouldReSnapActiveLoop = reSnapLoops &&
                    _activeBookmarkId.value == null &&
                    loopIsOnGrid(oldGrid, state, dur),
            )
        }
        syncLoopBoundaryMessage()
        return true
    }

    private fun reSnapLoopForUpdatedBeatGrid(
        state: PracticeState,
        durationMs: Long,
        shouldReSnapActiveLoop: Boolean,
    ): PracticeState {
        if (!shouldReSnapActiveLoop || !state.barSnapEnabled || durationMs <= 0L) {
            return state
        }
        val updatedGrid = state.beatGrid()
        return if (state.activeAMs != null && state.activeBMs != null) {
            val snapped = updatedGrid.snapDraggedLoopPoints(
                aMs = state.activeAMs,
                bMs = state.activeBMs,
                draggingHandle = null,
                durationMs = durationMs,
            )
            val normalized = PracticeMath.normalizeLoopPoints(snapped.first, snapped.second, durationMs)
            state.copy(
                activeAMs = normalized?.first ?: state.activeAMs,
                activeBMs = normalized?.second ?: state.activeBMs,
            )
        } else if (state.activeAMs != null) {
            state.copy(activeAMs = updatedGrid.snapPointA(state.activeAMs, durationMs))
        } else {
            state
        }
    }

    fun tapTempo(nowElapsedMs: Long = CountInMetronome.monotonicNowMs()): Int {
        val computed = metronome.recordTapTempo(nowElapsedMs)
        if (computed != null) {
            setBpm(computed)
            onHapticEvent()
            return computed
        }
        return _practiceState.value.bpm
    }

    fun configureSpeedTrainer(config: SpeedTrainerConfig) {
        val start = PracticeMath.clampSpeed(config.startSpeed)
        val target = PracticeMath.clampSpeed(config.targetSpeed).coerceAtLeast(start)
        val step = config.stepSpeed.coerceIn(0.01f, 0.25f)
        val loops = config.loopsPerStep.coerceIn(1, 32)
        val sanitized = config.copy(
            startSpeed = start,
            targetSpeed = target,
            stepSpeed = step,
            loopsPerStep = loops,
            currentLoopInStep = 0,
        )
        _speedTrainer.value = sanitized
        if (sanitized.enabled) {
            setPracticeSpeed(start, fromManualControl = false)
        }
    }

    fun toggleVideoMirror() {
        updatePracticeState { it.copy(videoMirror = !it.videoMirror) }
    }

    fun setVideoZoom(zoom: Float, persist: Boolean = false) {
        val clamped = zoom.coerceIn(1.0f, 4.0f)
        val next = _practiceState.value.copy(videoZoom = clamped)
        _practiceState.value = next
        if (persist && next.itemId > 0L) {
            onStatePersisted(next)
        }
    }

    fun toggleHudDockTop() {
        updatePracticeState { it.copy(hudDockTop = !it.hudDockTop) }
    }

    fun setVideoSeekMode(mode: VideoSeekMode) {
        updatePracticeState { it.copy(videoSeekMode = mode) }
        if (mode == VideoSeekMode.EXACT) {
            _usingFastVideoSeek.value = false
        }
        syncSeekModeForTrack()
    }

    fun onUserPaused() {
        metronome.cancel()
        _speedTrainer.update { it.copy(currentLoopInStep = 0) }
    }

    fun onUserManualSeek(targetMs: Long) {
        metronome.cancel()
        pendingLoopSeekStartElapsedMs = null
        val safeTarget = targetMs.coerceAtLeast(0L)
        val finalTarget = if (abLoopOwnsRepeat && _practiceState.value.barSnapEnabled) {
            _practiceState.value.beatGrid().snapToNearestBar(safeTarget, port.durationMs)
        } else {
            safeTarget
        }
        port.seekToPosition(finalTarget)
        syncLoopBoundaryMessage()
    }

    fun onExternalSeek() {
        metronome.cancel()
        pendingLoopSeekStartElapsedMs = null
        syncLoopBoundaryMessage()
    }

    fun onVideoFrameOrReadyRendered(nowElapsedMs: Long = CountInMetronome.monotonicNowMs()) {
        val seekStart = pendingLoopSeekStartElapsedMs ?: return
        pendingLoopSeekStartElapsedMs = null
        val elapsed = nowElapsedMs - seekStart
        val state = _practiceState.value
        if (currentIsVideo &&
            state.videoSeekMode == VideoSeekMode.AUTO &&
            !_usingFastVideoSeek.value &&
            elapsed > PracticeMath.VIDEO_FAST_SEEK_THRESHOLD_MS
        ) {
            _usingFastVideoSeek.value = true
            port.configureFastVideoKeyframeSeek()
        }
    }

    internal fun onLoopBoundaryReached() {
        val bounds = effectiveLoopBounds ?: return
        if (bounds.second <= bounds.first) return

        _completedLoopCount.update { it + 1 }
        advanceSpeedTrainerIfEnabled()
        triggerJumpToA(autoPlay = true)
    }

    private fun advanceSpeedTrainerIfEnabled() {
        val trainer = _speedTrainer.value
        if (!trainer.enabled) return
        val currentSpeed = _practiceState.value.practiceSpeed
        if (currentSpeed >= trainer.targetSpeed) {
            _speedTrainer.update { it.copy(currentLoopInStep = 0) }
            return
        }
        val nextLoopCount = trainer.currentLoopInStep + 1
        if (nextLoopCount >= trainer.loopsPerStep) {
            val nextSpeed = PracticeMath.clampSpeed(
                minOf(trainer.targetSpeed, currentSpeed + trainer.stepSpeed),
            )
            _speedTrainer.value = trainer.copy(currentLoopInStep = 0)
            setPracticeSpeed(nextSpeed, fromManualControl = false)
            if (nextSpeed >= trainer.targetSpeed) {
                onHapticEvent()
            }
        } else {
            _speedTrainer.value = trainer.copy(currentLoopInStep = nextLoopCount)
        }
    }

    private fun triggerJumpToA(autoPlay: Boolean) {
        val state = _practiceState.value
        val aMs = effectiveLoopBounds?.first ?: state.activeAMs ?: return
        val targetStartMs = if (state.preRollEnabled) {
            (aMs - PRE_ROLL_LEAD_MS).coerceAtLeast(0L)
        } else {
            aMs
        }

        if (_isPracticeModeActive.value && state.countInMode != CountInMode.OFF) {
            // Scenario A (§7.1): Pre-prime exact `A` frame at t=0 of Count-In and pause so play() at t=end is 0ms!
            port.configureExactSeek()
            pendingLoopSeekStartElapsedMs = null
            port.seekToPosition(targetStartMs)
            port.pause()
            syncLoopBoundaryMessage()

            if (autoPlay) {
                metronome.start(
                    mode = state.countInMode,
                    bpm = state.exactBpm,
                    practiceSpeed = state.practiceSpeed,
                    playClickSound = clickSoundEnabled,
                    onComplete = {
                        syncSeekModeForTrack()
                        syncLoopBoundaryMessage()
                        port.play()
                    },
                )
            }
        } else {
            // Scenario B (§7.1): Continuous loop wrap without Count-In; measure video GOP seek latency!
            syncSeekModeForTrack()
            if (currentIsVideo && state.videoSeekMode == VideoSeekMode.AUTO && !_usingFastVideoSeek.value) {
                pendingLoopSeekStartElapsedMs = CountInMetronome.monotonicNowMs()
            } else {
                pendingLoopSeekStartElapsedMs = null
            }
            port.seekToPosition(targetStartMs)
            syncLoopBoundaryMessage()
            if (autoPlay) {
                port.play()
            }
        }
    }

    private fun syncSonicParameters() {
        if (_isPracticeModeActive.value) {
            val s = _practiceState.value
            val speed = PracticeMath.clampSpeed(s.practiceSpeed)
            val pitch = PracticeMath.computePitchFactor(s.pitchSemitones, s.pitchCents)
            port.applyStemMix(s.stemMix)
            port.applyPlaybackParameters(speed, pitch)
        } else {
            port.applyStemMix(StemMixConfig())
            port.applyPlaybackParameters(1.0f, 1.0f)
        }
    }

    private fun syncSeekModeForTrack() {
        if (!currentIsVideo) {
            port.configureExactSeek()
            return
        }
        val state = _practiceState.value
        if (state.videoSeekMode == VideoSeekMode.AUTO && _usingFastVideoSeek.value) {
            port.configureFastVideoKeyframeSeek()
        } else {
            port.configureExactSeek()
        }
    }

    private fun syncLoopBoundaryMessage() {
        port.cancelBoundaryMessage()
        val bounds = effectiveLoopBounds
        if (bounds != null && bounds.second > bounds.first) {
            port.scheduleBoundaryMessage(bounds.second) {
                onLoopBoundaryReached()
            }
        }
    }

    private fun updatePracticeState(transform: (PracticeState) -> PracticeState) {
        val updated = transform(_practiceState.value)
        _practiceState.value = updated
        if (updated.itemId > 0L) {
            onStatePersisted(updated)
        }
    }

    private fun translateLoopIfOnGrid(
        oldGrid: BeatGrid,
        state: PracticeState,
        deltaMs: Long,
        durationMs: Long,
    ): PracticeState {
        if (!state.barSnapEnabled || _activeBookmarkId.value != null || !loopIsOnGrid(oldGrid, state, durationMs)) {
            return state
        }
        val a = state.activeAMs ?: return state
        val b = state.activeBMs
        if (b == null) {
            val maxDur = if (durationMs > 0L) durationMs else Long.MAX_VALUE
            return state.copy(activeAMs = (a + deltaMs).coerceIn(0L, maxDur))
        }
        val shifted = PracticeMath.normalizeLoopPoints(a + deltaMs, b + deltaMs, durationMs) ?: return state
        return state.copy(activeAMs = shifted.first, activeBMs = shifted.second)
    }

    companion object {
        const val PRE_ROLL_LEAD_MS = 2_000L
        const val DOUBLE_TAP_WINDOW_MS = 400L

        /** Loop points within this distance of a bar boundary count as "snapped to the grid". */
        const val ON_GRID_TOLERANCE_MS = 3L

        /** `downbeatMargin` below this (log-lik units, §3.5) is "low confidence". */
        const val LOW_DOWNBEAT_MARGIN = 2.0f

        /** §3.9 silent-replace thresholds. */
        const val STEMS_SILENT_MAX_BPM_DELTA = 0.3

        fun shouldApplyAutoDetectedGrid(state: PracticeState, grid: BeatGrid, force: Boolean): Boolean {
            if (force) return true
            return when (state.beatGridSource) {
                BeatGridSource.MANUAL -> false
                BeatGridSource.AUTO_STEMS ->
                    grid.source != BeatGridSource.AUTO_MIX && grid.source != BeatGridSource.AUTO_LEGACY
                else -> true
            }
        }

        /** Copies every grid field of [grid] onto [state] in one go (no partial updates). */
        fun applyGridFields(state: PracticeState, grid: BeatGrid): PracticeState =
            state.withBpmPrecise(grid.bpmPrecise).copy(
                firstDownbeatMs = grid.firstDownbeatMs,
                beatsPerBar = grid.beatsPerBar.coerceIn(2, 8),
                phraseOffsetBars = grid.phraseOffsetBars,
                beatGridSource = if (grid.source == BeatGridSource.MANUAL) BeatGridSource.AUTO_MIX else grid.source,
            )

        fun nearestBeatMs(grid: BeatGrid, positionMs: Long): Long {
            val beat = grid.beatDurationMs
            if (beat <= 1.0) return positionMs
            val k = ((positionMs - grid.firstDownbeatMs) / beat).roundToLong()
            return (grid.firstDownbeatMs + k * beat).roundToLong()
        }

        /** Distance (ms) from [positionMs] to the nearest bar boundary of [grid] (unclamped). */
        fun distanceToNearestBarMs(grid: BeatGrid, positionMs: Long): Double {
            val bar = grid.barDurationMs
            if (bar <= 1.0) return 0.0
            val rel = (positionMs - grid.firstDownbeatMs) / bar
            return abs(rel - rel.roundToLong()) * bar
        }

        /** True when the active A (and B, if set) sit on [grid]'s bar boundaries (or the track ends). */
        fun loopIsOnGrid(grid: BeatGrid, state: PracticeState, durationMs: Long): Boolean {
            val a = state.activeAMs ?: return false
            fun onGrid(p: Long): Boolean =
                p == 0L ||
                    (durationMs > 0L && p == durationMs) ||
                    distanceToNearestBarMs(grid, p) <= ON_GRID_TOLERANCE_MS
            return onGrid(a) && (state.activeBMs?.let(::onGrid) ?: true)
        }

        /**
         * §3.9: decides what to do with a fresh `.stems` grid while the current grid is auto-detected.
         * [oldConfidence] is the confidence of the grid currently in use (null = unknown/legacy).
         */
        fun decideStemsRegrid(
            state: PracticeState,
            oldConfidence: BeatGridConfidence?,
            newGrid: BeatGrid,
        ): StemsRegridDecision {
            if (state.beatGridSource == BeatGridSource.MANUAL) return StemsRegridDecision.KEEP_MANUAL
            val oldGrid = state.beatGrid()
            val beat = oldGrid.beatDurationMs
            val bar = oldGrid.barDurationMs
            val deltaAnchor = (newGrid.firstDownbeatMs - oldGrid.firstDownbeatMs).toDouble()
            val phaseDelta = if (bar > 1.0) deltaAnchor - (deltaAnchor / bar).roundToLong() * bar else deltaAnchor
            val deltaBpm = abs(newGrid.bpmPrecise - oldGrid.bpmPrecise)
            if (abs(phaseDelta) < beat / 4.0 && deltaBpm < STEMS_SILENT_MAX_BPM_DELTA &&
                newGrid.beatsPerBar == oldGrid.beatsPerBar
            ) {
                return StemsRegridDecision.REPLACE_SILENTLY
            }
            val oldWasWeak = state.beatGridSource == BeatGridSource.AUTO_LEGACY ||
                oldConfidence == null ||
                oldConfidence == BeatGridConfidence.UNKNOWN ||
                oldConfidence.halfBarAmbiguous ||
                oldConfidence.downbeatMargin < LOW_DOWNBEAT_MARGIN
            return if (oldWasWeak) StemsRegridDecision.REPLACE_AND_RESNAP else StemsRegridDecision.OFFER_TO_USER
        }

        private fun BeatGridSource.isDetectorGrid(): Boolean =
            this == BeatGridSource.AUTO_MIX || this == BeatGridSource.AUTO_STEMS || this == BeatGridSource.EMBEDDED_TAG
    }
}

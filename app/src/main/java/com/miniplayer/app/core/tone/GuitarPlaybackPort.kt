package com.miniplayer.app.core.tone

import android.media.AudioDeviceInfo
import com.miniplayer.app.core.model.PracticeState
import com.miniplayer.app.player.PlaybackSnapshot
import kotlinx.coroutines.flow.StateFlow

/**
 * Explicit playback wiring port bridging [GuitarRigController] (process-scoped) with
 * `PlayerController` (ViewModel-scoped). Supports clean `bindPlaybackPort` / `unbindPlaybackPort`
 * across ViewModel lifecycles (Amendment A4).
 */
interface GuitarPlaybackPort {
    val playbackSnapshot: StateFlow<PlaybackSnapshot>
    val practiceState: StateFlow<PracticeState>
    val isPracticeModeActive: StateFlow<Boolean>

    fun seekTo(positionMs: Long)
    fun setTonePresetId(presetId: String?)
    fun setBackingVolume(gain: Float)
    fun setPreferredAudioDevice(device: AudioDeviceInfo?)
    fun syncPracticeLoop(sections: List<SongToneSection>, positionMs: Long, durationMs: Long)
    fun registerSectionsProvider(provider: ((trackId: String) -> List<SongToneSection>)?)
}

package com.miniplayer.app.core.tone

import android.media.AudioDeviceInfo
import com.miniplayer.app.core.model.PracticeState
import com.miniplayer.app.player.PlaybackSnapshot
import com.miniplayer.app.player.PlayerController
import kotlinx.coroutines.flow.StateFlow

/** Production [GuitarPlaybackPort] backed by [PlayerController]. */
class PlayerControllerGuitarPlaybackPort(
    private val playerController: PlayerController,
) : GuitarPlaybackPort {
    override val playbackSnapshot: StateFlow<PlaybackSnapshot>
        get() = playerController.snapshot

    override val practiceState: StateFlow<PracticeState>
        get() = playerController.loopEngine.practiceState

    override val isPracticeModeActive: StateFlow<Boolean>
        get() = playerController.loopEngine.isPracticeModeActive

    override fun seekTo(positionMs: Long) {
        playerController.seekTo(positionMs)
    }

    override fun setTonePresetId(presetId: String?) {
        playerController.loopEngine.setTonePresetId(presetId)
    }

    override fun setBackingVolume(gain: Float) {
        playerController.setBackingVolume(gain)
    }

    override fun setPreferredAudioDevice(device: AudioDeviceInfo?) {
        playerController.setPreferredAudioDevice(device)
    }

    override fun syncPracticeLoop(sections: List<SongToneSection>, positionMs: Long, durationMs: Long) {
        playerController.syncPracticeLoop(sections, positionMs, durationMs)
    }

    override fun registerSectionsProvider(provider: ((trackId: String) -> List<SongToneSection>)?) {
        playerController.registerSectionsProvider(provider)
    }
}

package com.miniplayer.app.core.tone

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecordingConfiguration
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AudioEffect
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.os.Build

/**
 * Abstraction for disabling Android pre-processing [AudioEffect]s (AGC / NS / AEC) on an active
 * AAudio `SHARED` input session and inspecting [AudioManager.getActiveRecordingConfigurations].
 */
interface InputEffectGuardPort {
    /**
     * Attaches to [sessionId] and explicitly disables AGC, NS, and AEC while keeping handles
     * alive until [release] so the platform does not re-enable default OEM capture effects.
     * Returns a compact single-line diagnostic summary.
     */
    fun attachAndDisable(sessionId: Int): String

    /** Releases any held [AudioEffect] handles (call before stopping/rebuilding the stream). */
    fun release()

    /** Returns a compact summary of the active [AudioRecordingConfiguration] for [sessionId]. */
    fun describeActiveRecording(sessionId: Int): String
}

object NoOpInputEffectGuard : InputEffectGuardPort {
    override fun attachAndDisable(sessionId: Int): String = "sid=$sessionId noop"
    override fun release() {}
    override fun describeActiveRecording(sessionId: Int): String = "none"
}

/**
 * Production Android implementation using `android.media.audiofx` and `AudioManager`.
 * All framework calls are wrapped in `runCatching` so vendor HAL quirks never crash live audio.
 */
class AndroidInputEffectGuard(
    context: Context,
) : InputEffectGuardPort {
    private val appContext = context.applicationContext
    private val audioManager: AudioManager? =
        runCatching { appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager }.getOrNull()

    private val lock = Any()
    private val heldEffects = ArrayList<AudioEffect>(3)

    override fun attachAndDisable(sessionId: Int): String {
        synchronized(lock) {
            releaseLocked()
            if (sessionId <= 0) return "sid=0 skipped"
            val parts = ArrayList<String>(4)
            parts.add("sid=$sessionId")
            parts.add(disableOne("agc", { AutomaticGainControl.isAvailable() }) { AutomaticGainControl.create(sessionId) })
            parts.add(disableOne("ns", { NoiseSuppressor.isAvailable() }) { NoiseSuppressor.create(sessionId) })
            parts.add(disableOne("aec", { AcousticEchoCanceler.isAvailable() }) { AcousticEchoCanceler.create(sessionId) })
            return parts.joinToString(" ")
        }
    }

    override fun release() {
        synchronized(lock) { releaseLocked() }
    }

    private fun releaseLocked() {
        for (fx in heldEffects) {
            runCatching { fx.release() }
        }
        heldEffects.clear()
    }

    private fun disableOne(
        label: String,
        isAvailable: () -> Boolean,
        factory: () -> AudioEffect?,
    ): String {
        return runCatching {
            if (!isAvailable()) return@runCatching "$label=unavail"
            val fx = factory() ?: return@runCatching "$label=null"
            val was = runCatching { fx.enabled }.getOrDefault(false)
            val setRes = runCatching { fx.setEnabled(false) }.getOrDefault(AudioEffect.ERROR)
            val now = runCatching { fx.enabled }.getOrDefault(was)
            heldEffects.add(fx)
            val wasStr = if (was) "on" else "off"
            val nowStr = if (now) "on" else "off"
            if (setRes == AudioEffect.SUCCESS) {
                "$label=$nowStr(was=$wasStr)"
            } else {
                "$label=$nowStr(was=$wasStr,rc=$setRes)"
            }
        }.getOrElse { err ->
            "$label=err(${err.javaClass.simpleName})"
        }
    }

    override fun describeActiveRecording(sessionId: Int): String {
        val am = audioManager ?: return "noAudioMgr"
        return runCatching {
            val configs = am.activeRecordingConfigurations
            if (configs.isNullOrEmpty()) return@runCatching "active=0"
            val chosen: AudioRecordingConfiguration =
                configs.firstOrNull { sessionId > 0 && it.clientAudioSessionId == sessionId }
                    ?: configs.first()
            val dev = chosen.audioDevice
            val devLabel = dev?.let {
                val name = it.productName?.toString()?.trim()?.ifEmpty { "type:${it.type}" } ?: "type:${it.type}"
                "\"$name\"(id=${it.id},type=${it.type})"
            } ?: "none"
            val fmt = chosen.format
            val fmtLabel = "${encodingLabel(fmt.encoding)}/${fmt.sampleRate}/ch${fmt.channelCount}"
            val cliSrc = audioSourceLabel(chosen.clientAudioSource)
            val actualSrc = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                audioSourceLabel(chosen.audioSource)
            } else {
                cliSrc
            }
            val fxPart = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val sysFx = formatDescriptors(chosen.effects)
                val cliFx = formatDescriptors(chosen.clientEffects)
                " fx=[$sysFx] cliFx=[$cliFx]"
            } else {
                ""
            }
            val silenced = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && chosen.isClientSilenced) {
                " silenced=1"
            } else {
                ""
            }
            "n=${configs.size} sid=${chosen.clientAudioSessionId} src=$actualSrc(cli=$cliSrc) dev=$devLabel fmt=$fmtLabel$fxPart$silenced"
        }.getOrElse { err ->
            "err(${err.javaClass.simpleName})"
        }
    }

    companion object {
        internal fun formatDescriptors(list: List<AudioEffect.Descriptor>?): String {
            if (list.isNullOrEmpty()) return "none"
            return list.joinToString(",") { d ->
                val name = d.name?.trim()?.takeIf { it.isNotEmpty() } ?: d.type.toString().take(8)
                val impl = d.implementor?.trim()?.takeIf { it.isNotEmpty() }
                if (impl != null) "$name/$impl" else name
            }
        }

        @SuppressLint("InlinedApi")
        internal fun encodingLabel(encoding: Int): String = when (encoding) {
            AudioFormat.ENCODING_PCM_16BIT -> "I16"
            AudioFormat.ENCODING_PCM_FLOAT -> "F32"
            AudioFormat.ENCODING_PCM_24BIT_PACKED -> "I24"
            AudioFormat.ENCODING_PCM_32BIT -> "I32"
            AudioFormat.ENCODING_PCM_8BIT -> "U8"
            else -> "enc($encoding)"
        }

        internal fun audioSourceLabel(src: Int): String = when (src) {
            0 -> "DEFAULT"
            1 -> "MIC"
            5 -> "CAMCORDER"
            6 -> "VOICE_REC"
            7 -> "VOICE_COMM"
            9 -> "UNPROC"
            10 -> "VOICE_PERF"
            else -> "src($src)"
        }
    }
}

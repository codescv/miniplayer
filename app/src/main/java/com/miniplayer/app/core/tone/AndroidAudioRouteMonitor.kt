package com.miniplayer.app.core.tone

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper

/** Resolved Android audio route snapshot including optional preferred USB output [AudioDeviceInfo]. */
data class AudioRouteQueryResult(
    val summary: AudioRouteSummary,
    val preferredUsbOutputDevice: AudioDeviceInfo? = null,
)

/** Abstraction for querying and monitoring Android audio routes (USB interfaces, headsets, speaker). */
interface AudioRouteMonitorPort {
    fun queryRoute(status: NativeAudioStatus? = null): AudioRouteQueryResult
    fun startMonitoring(onRouteChanged: () -> Unit)
    fun stopMonitoring()
}

/**
 * Monitors Android [AudioManager] devices via [AudioDeviceCallback] to detect USB Audio
 * interfaces (Audient iD14, RØDE AI-1, Scarlett 4th Gen, generic class-compliant USB-C interfaces),
 * wired headsets, and speaker fallbacks on API 26+.
 */
class AndroidAudioRouteMonitor(
    context: Context,
) : AudioRouteMonitorPort {
    private val appContext = context.applicationContext
    private val audioManager: AudioManager? =
        runCatching { appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager }.getOrNull()
    private val mainHandler = runCatching { Handler(Looper.getMainLooper()) }.getOrNull()

    private var callback: AudioDeviceCallback? = null

    @SuppressLint("InlinedApi")
    override fun queryRoute(status: NativeAudioStatus?): AudioRouteQueryResult {
        val am = audioManager ?: return AudioRouteQueryResult(AudioRouteSummary.DISCONNECTED)
        val inputs = runCatching { am.getDevices(AudioManager.GET_DEVICES_INPUTS).toList() }.getOrDefault(emptyList())
        val outputs = runCatching { am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).toList() }.getOrDefault(emptyList())

        val usbIn = inputs.firstOrNull { isUsbDevice(it.type) }
        val wiredIn = inputs.firstOrNull { it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET }
        val builtInIn = inputs.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_MIC }
        val chosenIn = usbIn ?: wiredIn ?: builtInIn ?: inputs.firstOrNull()

        val usbOut = outputs.firstOrNull { isUsbDevice(it.type) }
        val wiredOut = outputs.firstOrNull { isWiredSafeOutput(it.type) }
        val btOut = outputs.firstOrNull { isBluetoothOutput(it.type) }
        val speakerOut = outputs.firstOrNull {
            it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER || it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
        }
        val chosenOut = usbOut ?: wiredOut ?: btOut ?: speakerOut ?: outputs.firstOrNull()

        val isUsb = usbIn != null || usbOut != null
        val isWiredSafe = chosenOut != null && (isUsbDevice(chosenOut.type) || isWiredSafeOutput(chosenOut.type))
        val isBuiltInSpeaker = chosenOut == null ||
            chosenOut.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER ||
            chosenOut.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE

        val inName = chosenIn?.productName?.toString()?.trim()?.takeIf { it.isNotEmpty() }
            ?: defaultInputLabel(chosenIn?.type)
        val outName = chosenOut?.productName?.toString()?.trim()?.takeIf { it.isNotEmpty() }
            ?: defaultOutputLabel(chosenOut?.type)

        val propSr = runCatching {
            am.getProperty(AudioManager.PROPERTY_OUTPUT_SAMPLE_RATE)?.toDoubleOrNull()
        }.getOrNull()
        val sr = when {
            status != null && status.running && status.sampleRate > 1000 -> status.sampleRate.toDouble()
            propSr != null && propSr > 1000.0 -> propSr
            else -> 48_000.0
        }

        val reportedChannels = chosenIn?.channelCounts?.maxOrNull() ?: 0
        val inChannels = when {
            status != null && status.running && status.liveInput && status.inputChannels > 0 -> status.inputChannels
            reportedChannels > 0 -> reportedChannels.coerceIn(1, 16)
            usbIn != null -> 2 // USB audio interfaces with empty channelCounts typically offer >= 2 inputs
            else -> 1
        }

        val rtlMs = if (status != null && status.running && status.estimatedRoundTripLatencyMs > 0.0) {
            status.estimatedRoundTripLatencyMs
        } else {
            0.0
        }

        val encSet = LinkedHashSet<Int>()
        chosenIn?.encodings?.forEach { encSet.add(it) }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            chosenIn?.audioProfiles?.forEach { prof -> encSet.add(prof.format) }
        }
        val supportsHighRes = encSet.any {
            it == AudioFormat.ENCODING_PCM_24BIT_PACKED || it == AudioFormat.ENCODING_PCM_32BIT
        }
        val encodingsSummary = encSet.map { AndroidInputEffectGuard.encodingLabel(it) }
            .distinct()
            .joinToString(",")
        // Per AOSP / Android CDD, PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED returns "true"
        // when supported and `null` when NOT supported.
        val unprocessedSupported = runCatching {
            am.getProperty(AudioManager.PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED)
        }.fold(
            onSuccess = { it.equals("true", ignoreCase = true) },
            onFailure = { true },
        )

        val summary = AudioRouteSummary(
            inputName = inName,
            outputName = outName,
            isUSBInterface = isUsb,
            isWiredSafeOutput = isWiredSafe,
            isBuiltInSpeaker = isBuiltInSpeaker,
            sampleRateHz = sr,
            roundTripLatencyMs = rtlMs,
            inputChannelCount = inChannels,
            inputDeviceId = chosenIn?.id ?: 0,
            outputDeviceId = chosenOut?.id ?: 0,
            inputSupportsHighResPcm = supportsHighRes,
            unprocessedInputSupported = unprocessedSupported,
            inputEncodingsSummary = encodingsSummary,
        )
        return AudioRouteQueryResult(
            summary = summary,
            preferredUsbOutputDevice = usbOut,
        )
    }

    override fun startMonitoring(onRouteChanged: () -> Unit) {
        val am = audioManager ?: return
        stopMonitoring()
        val cb = object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
                onRouteChanged()
            }

            override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
                onRouteChanged()
            }
        }
        callback = cb
        runCatching { am.registerAudioDeviceCallback(cb, mainHandler) }
    }

    override fun stopMonitoring() {
        val am = audioManager ?: return
        val cb = callback ?: return
        callback = null
        runCatching { am.unregisterAudioDeviceCallback(cb) }
    }

    companion object {
        private fun isUsbDevice(type: Int): Boolean =
            type == AudioDeviceInfo.TYPE_USB_DEVICE ||
                type == AudioDeviceInfo.TYPE_USB_HEADSET ||
                type == AudioDeviceInfo.TYPE_USB_ACCESSORY

        private fun isWiredSafeOutput(type: Int): Boolean =
            type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                type == AudioDeviceInfo.TYPE_LINE_ANALOG ||
                type == AudioDeviceInfo.TYPE_LINE_DIGITAL ||
                type == AudioDeviceInfo.TYPE_AUX_LINE

        private fun isBluetoothOutput(type: Int): Boolean =
            type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                type == AudioDeviceInfo.TYPE_BLE_SPEAKER

        private fun defaultInputLabel(type: Int?): String = when (type) {
            AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_ACCESSORY ->
                "USB Audio"
            AudioDeviceInfo.TYPE_WIRED_HEADSET -> "Wired Mic"
            AudioDeviceInfo.TYPE_BUILTIN_MIC -> "Built-in Mic"
            else -> ""
        }

        private fun defaultOutputLabel(type: Int?): String = when (type) {
            AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_ACCESSORY ->
                "USB Audio"
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_WIRED_HEADSET -> "Headphones"
            AudioDeviceInfo.TYPE_LINE_ANALOG, AudioDeviceInfo.TYPE_LINE_DIGITAL, AudioDeviceInfo.TYPE_AUX_LINE ->
                "Line Out"
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "Bluetooth"
            else -> "Speaker"
        }
    }
}

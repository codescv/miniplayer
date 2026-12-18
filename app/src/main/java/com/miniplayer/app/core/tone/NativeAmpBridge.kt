package com.miniplayer.app.core.tone

import java.util.concurrent.locks.ReentrantReadWriteLock
import kotlin.concurrent.read
import kotlin.concurrent.write

class NativeAmpBridge(sampleRate: Double = 48_000.0, maxBlockSize: Int = 1024) : AutoCloseable {
    companion object {
        const val BOOL_COUNT = 15
        const val INT_COUNT = 3
        const val FLOAT_COUNT = 32

        // Bitmask flags for startAudioStream(..., inputFlags) (mirrors AndroidAudioEngine::kInputFlag*)
        const val INPUT_FLAG_PREFER_HIGH_RES = 1 shl 0
        const val INPUT_FLAG_UNPROCESSED_UNSUPPORTED = 1 shl 1
        const val INPUT_FLAG_USB_DEVICE = 1 shl 2
        const val INPUT_FLAG_ALLOW_EXCLUSIVE_OUTPUT = 1 shl 3

        // Bool indices [0..14]
        const val B_MONITOR_ENABLED = 0
        const val B_TUNER_MUTE = 1
        const val B_CALIBRATE_TO_MODEL = 2
        const val B_RECORD_DI = 3
        const val B_GATE_ENABLED = 4
        const val B_DRIVE_ENABLED = 5
        const val B_AMP_ENABLED = 6
        const val B_CAB_ENABLED = 7
        const val B_CAB_STEEP_LPF = 8
        const val B_EQ_ENABLED = 9
        const val B_COMP_ENABLED = 10
        const val B_SPACE_ENABLED = 11
        const val B_DELAY_ENABLED = 12
        const val B_DELAY_PING_PONG = 13
        const val B_REVERB_ENABLED = 14

        // Int indices [0..2]
        const val I_INPUT_CHANNEL = 0   // 0=Ch1, 1=Ch2, 2=StereoSum
        const val I_DRIVE_MODE = 1      // 0=TS808, 1=CleanBoost, 2=PedalNam, 3=BD2, 4=RAT
        const val I_AUDITION_SOURCE = 2 // 0=Live, 1=JRock, 2=Blues, 3=Clean, 4=RecordedDI, 5=Lead

        // Float indices [0..31]
        const val F_INTERFACE_DBU = 0
        const val F_INPUT_GAIN_DB = 1
        const val F_MASTER_GAIN_LINEAR = 2
        const val F_GATE_THRESHOLD_DB = 3
        const val F_GATE_RELEASE_MS = 4
        const val F_DRIVE_AMOUNT = 5
        const val F_DRIVE_TONE = 6
        const val F_DRIVE_LEVEL_DB = 7
        const val F_PEDAL_NAM_INPUT_DB = 8
        const val F_PEDAL_NAM_MIX = 9
        const val F_PEDAL_NAM_TONE = 10
        const val F_AMP_INPUT_TRIM_DB = 11
        const val F_AMP_OUTPUT_DB = 12
        const val F_AMP_SLIM_RATIO = 13
        const val F_CAB_HPF_HZ = 14
        const val F_CAB_LPF_HZ = 15
        const val F_CAB_LEVEL_DB = 16
        const val F_EQ_BASS_DB = 17
        const val F_EQ_MID_DB = 18
        const val F_EQ_TREBLE_DB = 19
        const val F_EQ_PRESENCE_DB = 20
        const val F_COMP_THRESHOLD_DB = 21
        const val F_COMP_RATIO = 22
        const val F_DELAY_TIME_MS = 23
        const val F_DELAY_FEEDBACK = 24
        const val F_DELAY_TONE_HZ = 25
        const val F_DELAY_MIX = 26
        const val F_REVERB_DECAY = 27
        const val F_REVERB_DAMPING = 28
        const val F_REVERB_MIX = 29
        const val F_SECTION_LEVEL_OFFSET_DB = 30
        const val F_SECTION_PAN = 31

        val isAvailable: Boolean = try {
            System.loadLibrary("miniplayer_amp")
            true
        } catch (_: UnsatisfiedLinkError) {
            false
        } catch (_: SecurityException) {
            false
        }

        @JvmStatic
        external fun nativeRunStandaloneNamJsonBytes(
            utf8Bytes: ByteArray,
            input: FloatArray,
            output: FloatArray,
        ): String?

        @JvmStatic
        external fun nativeRunStandaloneConvolver(
            impulse: FloatArray,
            input: FloatArray,
            output: FloatArray,
        ): Boolean

        @JvmStatic
        external fun nativeProbeUsbAudioDescriptors(
            rawDescriptors: ByteArray,
            preferredSampleRate: Int,
        ): String

        @JvmStatic
        external fun nativeReconnectUsbKernelDriver(
            usbFd: Int,
            interfaceNumber: Int,
        ): Int
    }

    private val rwLock = ReentrantReadWriteLock()
    private var handle: Long = if (isAvailable) nativeCreate(sampleRate, maxBlockSize) else 0L

    // --- Lifecycle & AAudio Stream Control ---

    fun prepare(sampleRate: Double, maxBlockSize: Int) = rwLock.read {
        val h = handle
        if (h != 0L) nativePrepare(h, sampleRate, maxBlockSize)
    }

    fun reset() = rwLock.read {
        val h = handle
        if (h != 0L) nativeReset(h)
    }

    fun startAudioStream(
        liveInput: Boolean,
        inputDeviceId: Int,
        outputDeviceId: Int,
        bufferFrames: Int,
        requestedInputChannels: Int,
        requestedInputPreset: Int = 0,
        inputFlags: Int = 0,
    ): NativeAudioStatus = rwLock.read {
        val h = handle
        if (h != 0L) {
            nativeStartAudioStream(
                h,
                liveInput,
                inputDeviceId,
                outputDeviceId,
                bufferFrames,
                requestedInputChannels,
                requestedInputPreset,
                inputFlags,
            )
        } else {
            NativeAudioStatus.unavailable("Native DSP library unavailable")
        }
    }

    fun startDirectUsbAudioStream(
        usbFd: Int,
        rawDescriptors: ByteArray,
        bufferFrames: Int,
        preferredSampleRate: Int = 48_000,
    ): NativeAudioStatus = rwLock.read {
        val h = handle
        if (h != 0L) {
            nativeStartDirectUsbAudioStream(
                h,
                usbFd,
                rawDescriptors,
                bufferFrames,
                preferredSampleRate,
            )
        } else {
            NativeAudioStatus.unavailable("Native DSP library unavailable")
        }
    }

    fun getDirectUsbDiagnostics(): String = rwLock.read {
        val h = handle
        if (h != 0L) nativeGetDirectUsbDiagnostics(h) else ""
    }

    fun stopAudioStream() = rwLock.read {
        val h = handle
        if (h != 0L) nativeStopAudioStream(h)
    }

    fun isAudioStreamRunning(): Boolean = rwLock.read {
        val h = handle
        h != 0L && nativeIsAudioStreamRunning(h)
    }

    fun isAudioStreamDisconnected(): Boolean = rwLock.read {
        val h = handle
        h != 0L && nativeIsAudioStreamDisconnected(h)
    }

    fun getAudioStatus(): NativeAudioStatus = rwLock.read {
        val h = handle
        if (h != 0L) nativeGetAudioStatus(h) else NativeAudioStatus.unavailable()
    }

    // --- Wait-Free Parameter Push (exact lengths: 15 bools, 3 ints, 32 floats) ---

    fun updateParametersPacked(bools: BooleanArray, ints: IntArray, floats: FloatArray) {
        require(bools.size == BOOL_COUNT) { "bools must have length $BOOL_COUNT, got ${bools.size}" }
        require(ints.size == INT_COUNT) { "ints must have length $INT_COUNT, got ${ints.size}" }
        require(floats.size == FLOAT_COUNT) { "floats must have length $FLOAT_COUNT, got ${floats.size}" }
        rwLock.read {
            val h = handle
            if (h != 0L) nativeUpdateParametersPacked(h, bools, ints, floats)
        }
    }

    // --- Background Asset Loading ---

    fun loadAmpNamFile(path: String, stageCompensationDb: Float = 0f): NativeNamLoadResult = rwLock.read {
        val h = handle
        if (h != 0L) {
            nativeLoadAmpNamFile(h, path, stageCompensationDb)
        } else {
            NativeNamLoadResult(null, "Native DSP library unavailable")
        }
    }

    fun loadAmpNamJsonBytes(utf8Bytes: ByteArray, stageCompensationDb: Float = 0f): NativeNamLoadResult = rwLock.read {
        val h = handle
        if (h != 0L) {
            nativeLoadAmpNamJsonBytes(h, utf8Bytes, stageCompensationDb)
        } else {
            NativeNamLoadResult(null, "Native DSP library unavailable")
        }
    }

    fun clearAmpNam() = rwLock.read {
        val h = handle
        if (h != 0L) nativeClearAmpNam(h)
    }

    fun loadPedalNamFile(path: String, stageCompensationDb: Float = 0f): NativeNamLoadResult = rwLock.read {
        val h = handle
        if (h != 0L) {
            nativeLoadPedalNamFile(h, path, stageCompensationDb)
        } else {
            NativeNamLoadResult(null, "Native DSP library unavailable")
        }
    }

    fun loadPedalNamJsonBytes(utf8Bytes: ByteArray, stageCompensationDb: Float = 0f): NativeNamLoadResult = rwLock.read {
        val h = handle
        if (h != 0L) {
            nativeLoadPedalNamJsonBytes(h, utf8Bytes, stageCompensationDb)
        } else {
            NativeNamLoadResult(null, "Native DSP library unavailable")
        }
    }

    fun clearPedalNam() = rwLock.read {
        val h = handle
        if (h != 0L) nativeClearPedalNam(h)
    }

    fun loadCabIrFile(path: String): String? = rwLock.read {
        val h = handle
        if (h != 0L) nativeLoadCabIrFile(h, path) else "Native DSP library unavailable"
    }

    fun loadCabIrWavBytes(wavBytes: ByteArray): String? = rwLock.read {
        val h = handle
        if (h != 0L) nativeLoadCabIrWavBytes(h, wavBytes) else "Native DSP library unavailable"
    }

    fun loadCabIrSamples(samples: FloatArray): String? = rwLock.read {
        val h = handle
        if (h != 0L) nativeLoadCabIrSamples(h, samples) else "Native DSP library unavailable"
    }

    fun clearCabIr() = rwLock.read {
        val h = handle
        if (h != 0L) nativeClearCabIr(h)
    }

    fun loadAuditionSampleFile(sourceOrdinal: Int, path: String): String? = rwLock.read {
        val h = handle
        if (h != 0L) nativeLoadAuditionSampleFile(h, sourceOrdinal, path) else "Native DSP library unavailable"
    }

    fun loadAuditionSampleWavBytes(sourceOrdinal: Int, wavBytes: ByteArray): String? = rwLock.read {
        val h = handle
        if (h != 0L) nativeLoadAuditionSampleWavBytes(h, sourceOrdinal, wavBytes) else "Native DSP library unavailable"
    }

    fun clearSpaceTails() = rwLock.read {
        val h = handle
        if (h != 0L) nativeClearSpaceTails(h)
    }

    fun collectGarbage() = rwLock.read {
        val h = handle
        if (h != 0L) nativeCollectGarbage(h)
    }

    fun clearRecordedDI() = rwLock.read {
        val h = handle
        if (h != 0L) nativeClearRecordedDI(h)
    }

    // --- Telemetry, Meters & YIN Tuner ---

    fun readMeters(resetClip: Boolean): NativeAmpMeters = rwLock.read {
        val h = handle
        if (h != 0L) nativeReadMeters(h, resetClip) else NativeAmpMeters.empty()
    }

    fun computeTunerReading(): NativeTunerReading = rwLock.read {
        val h = handle
        if (h != 0L) nativeComputeTunerReading(h) else NativeTunerReading.empty()
    }

    fun drainRenderTelemetry(): NativeAmpRenderTelemetry = rwLock.read {
        val h = handle
        if (h != 0L) nativeDrainRenderTelemetry(h) else NativeAmpRenderTelemetry.empty()
    }

    fun peekRenderTelemetry(): NativeAmpRenderTelemetry = rwLock.read {
        val h = handle
        if (h != 0L) nativePeekRenderTelemetry(h) else NativeAmpRenderTelemetry.empty()
    }

    fun resetRenderTelemetry() = rwLock.read {
        val h = handle
        if (h != 0L) nativeResetRenderTelemetry(h)
    }

    // --- Offline Deterministic Render ---

    fun processOffline(
        inL: FloatArray?,
        inR: FloatArray?,
        outL: FloatArray,
        outR: FloatArray,
        frameCount: Int,
    ) = rwLock.read {
        val h = handle
        if (h != 0L) nativeProcessOffline(h, inL, inR, outL, outR, frameCount)
    }

    override fun close() = rwLock.write {
        val h = handle
        if (h != 0L) {
            nativeStopAudioStream(h)
            nativeDestroy(h)
            handle = 0L
        }
    }

    // --- JNI Declarations (exact 1:1 match with JniAmpBridge.cc) ---

    private external fun nativeCreate(sampleRate: Double, maxBlockSize: Int): Long
    private external fun nativeDestroy(handle: Long)
    private external fun nativePrepare(handle: Long, sampleRate: Double, maxBlockSize: Int)
    private external fun nativeReset(handle: Long)
    private external fun nativeStartAudioStream(
        handle: Long,
        liveInput: Boolean,
        inputDeviceId: Int,
        outputDeviceId: Int,
        bufferFrames: Int,
        requestedInputChannels: Int,
        requestedInputPreset: Int,
        inputFlags: Int,
    ): NativeAudioStatus
    private external fun nativeStartDirectUsbAudioStream(
        handle: Long,
        usbFd: Int,
        rawDescriptors: ByteArray,
        bufferFrames: Int,
        preferredSampleRate: Int,
    ): NativeAudioStatus
    private external fun nativeGetDirectUsbDiagnostics(handle: Long): String
    private external fun nativeStopAudioStream(handle: Long)
    private external fun nativeIsAudioStreamRunning(handle: Long): Boolean
    private external fun nativeIsAudioStreamDisconnected(handle: Long): Boolean
    private external fun nativeGetAudioStatus(handle: Long): NativeAudioStatus
    private external fun nativeUpdateParametersPacked(
        handle: Long,
        bools: BooleanArray,
        ints: IntArray,
        floats: FloatArray,
    )
    private external fun nativeLoadAmpNamFile(
        handle: Long,
        path: String,
        stageCompensationDb: Float,
    ): NativeNamLoadResult
    private external fun nativeLoadAmpNamJsonBytes(
        handle: Long,
        utf8Bytes: ByteArray,
        stageCompensationDb: Float,
    ): NativeNamLoadResult
    private external fun nativeClearAmpNam(handle: Long)
    private external fun nativeLoadPedalNamFile(
        handle: Long,
        path: String,
        stageCompensationDb: Float,
    ): NativeNamLoadResult
    private external fun nativeLoadPedalNamJsonBytes(
        handle: Long,
        utf8Bytes: ByteArray,
        stageCompensationDb: Float,
    ): NativeNamLoadResult
    private external fun nativeClearPedalNam(handle: Long)
    private external fun nativeLoadCabIrFile(handle: Long, path: String): String?
    private external fun nativeLoadCabIrWavBytes(handle: Long, wavBytes: ByteArray): String?
    private external fun nativeLoadCabIrSamples(handle: Long, samples: FloatArray): String?
    private external fun nativeClearCabIr(handle: Long)
    private external fun nativeLoadAuditionSampleFile(handle: Long, sourceOrdinal: Int, path: String): String?
    private external fun nativeLoadAuditionSampleWavBytes(handle: Long, sourceOrdinal: Int, wavBytes: ByteArray): String?
    private external fun nativeClearSpaceTails(handle: Long)
    private external fun nativeCollectGarbage(handle: Long)
    private external fun nativeClearRecordedDI(handle: Long)
    private external fun nativeReadMeters(handle: Long, resetClip: Boolean): NativeAmpMeters
    private external fun nativeComputeTunerReading(handle: Long): NativeTunerReading
    private external fun nativeDrainRenderTelemetry(handle: Long): NativeAmpRenderTelemetry
    private external fun nativePeekRenderTelemetry(handle: Long): NativeAmpRenderTelemetry
    private external fun nativeResetRenderTelemetry(handle: Long)
    private external fun nativeProcessOffline(
        handle: Long,
        inL: FloatArray?,
        inR: FloatArray?,
        outL: FloatArray,
        outR: FloatArray,
        frameCount: Int,
    )
}

data class NativeNamLoadResult(
    val info: NativeNamModelInfo?,
    val errorMessage: String?,
)

data class NativeNamModelInfo(
    val architecture: String,
    val version: String,
    val sampleRate: Double,
    val hasInputLevelDbu: Boolean,
    val inputLevelDbu: Double,
    val isSlimmable: Boolean,
    val allowedChannels: IntArray,
    val weightCount: Int,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is NativeNamModelInfo) return false
        return architecture == other.architecture &&
            version == other.version &&
            sampleRate == other.sampleRate &&
            hasInputLevelDbu == other.hasInputLevelDbu &&
            inputLevelDbu == other.inputLevelDbu &&
            isSlimmable == other.isSlimmable &&
            allowedChannels.contentEquals(other.allowedChannels) &&
            weightCount == other.weightCount
    }

    override fun hashCode(): Int {
        var result = architecture.hashCode()
        result = 31 * result + version.hashCode()
        result = 31 * result + sampleRate.hashCode()
        result = 31 * result + hasInputLevelDbu.hashCode()
        result = 31 * result + inputLevelDbu.hashCode()
        result = 31 * result + isSlimmable.hashCode()
        result = 31 * result + allowedChannels.contentHashCode()
        result = 31 * result + weightCount
        return result
    }
}

data class NativeAmpMeters(
    val inputPeakLinear: Float,
    val inputRmsLinear: Float,
    val inputClipped: Boolean,
    val outputPeakLinear: Float,
    val outputRmsLinear: Float,
    val limiterActive: Boolean,
    val recordedDISeconds: Float,
    val isRecordingDI: Boolean,
    val rawInputPeakLinear: Float = 0f,
    val rawInputRmsLinear: Float = 0f,
) {
    companion object {
        fun empty(): NativeAmpMeters = NativeAmpMeters(0f, 0f, false, 0f, 0f, false, 0f, false, 0f, 0f)
    }
}

data class NativeTunerReading(
    val valid: Boolean,
    val frequencyHz: Float,
    val midiNote: Int,
    val centsOffset: Float,
    val confidence: Float,
) {
    companion object {
        fun empty(): NativeTunerReading = NativeTunerReading(false, 0f, 0, 0f, 0f)
    }
}

data class NativeAudioStatus(
    val running: Boolean,
    val liveInput: Boolean,
    val sampleRate: Int,
    val inputChannels: Int,
    val inputBurstFrames: Int,
    val outputBurstFrames: Int,
    val inputBufferFrames: Int,
    val outputBufferFrames: Int,
    val inputSharingExclusive: Boolean,
    val outputSharingExclusive: Boolean,
    val inputLowLatency: Boolean,
    val outputLowLatency: Boolean,
    val inputPresetActual: Int,
    val inputXRuns: Int,
    val outputXRuns: Int,
    val ringUnderruns: Int,
    val ringOverruns: Int,
    val estimatedRoundTripLatencyMs: Double,
    val errorCode: Int,
    val errorMessage: String,
    val inputDeviceIdActual: Int = 0,
    val inputFormatActual: Int = 0,
    val inputHardwareFormat: Int = 0,
    val adpfActive: Boolean = false,
    val inputSessionId: Int = 0,
    val inputMMapUsed: Boolean = false,
    val outputMMapUsed: Boolean = false,
    val measuredInputLatencyMs: Double = 0.0,
    val measuredOutputLatencyMs: Double = 0.0,
    val outputFormatActual: Int = 0,
    val outputHardwareFormat: Int = 0,
    val mmapQuerySupported: Boolean = false,
    val inputExclusiveResult: Int = 0,
    val outputExclusiveResult: Int = 0,
    val directUsbActive: Boolean = false,
    val directUsbUacVersion: Int = 0,
    val directUsbPacketsPerUrb: Int = 0,
    val directUsbIsoErrors: Int = 0,
) {
    val inputFormatLabel: String
        get() = formatLabel(inputFormatActual)

    val inputHardwareFormatLabel: String
        get() = formatLabel(inputHardwareFormat)

    val outputFormatLabel: String
        get() = formatLabel(outputFormatActual)

    val outputHardwareFormatLabel: String
        get() = formatLabel(outputHardwareFormat)

    val inputPresetLabel: String
        get() = presetLabel(inputPresetActual)

    companion object {
        fun formatLabel(aaudioFormat: Int): String = when (aaudioFormat) {
            1 -> "I16"
            2 -> "F32"
            3 -> "I24"
            4 -> "I32"
            0 -> "--"
            else -> "fmt($aaudioFormat)"
        }

        fun presetLabel(aaudioPreset: Int): String = when (aaudioPreset) {
            1 -> "GENERIC"
            5 -> "CAMCORDER"
            6 -> "VOICE_REC"
            7 -> "VOICE_COMM"
            9 -> "UNPROC"
            10 -> "VOICE_PERF"
            0 -> "--"
            else -> "preset($aaudioPreset)"
        }

        fun unavailable(message: String = ""): NativeAudioStatus = NativeAudioStatus(
            running = false,
            liveInput = false,
            sampleRate = 48_000,
            inputChannels = 0,
            inputBurstFrames = 0,
            outputBurstFrames = 0,
            inputBufferFrames = 0,
            outputBufferFrames = 0,
            inputSharingExclusive = false,
            outputSharingExclusive = false,
            inputLowLatency = false,
            outputLowLatency = false,
            inputPresetActual = 0,
            inputXRuns = 0,
            outputXRuns = 0,
            ringUnderruns = 0,
            ringOverruns = 0,
            estimatedRoundTripLatencyMs = 0.0,
            errorCode = 0,
            errorMessage = message,
            inputDeviceIdActual = 0,
            inputFormatActual = 0,
            inputHardwareFormat = 0,
            adpfActive = false,
            inputSessionId = 0,
            inputMMapUsed = false,
            outputMMapUsed = false,
            measuredInputLatencyMs = 0.0,
            measuredOutputLatencyMs = 0.0,
            outputFormatActual = 0,
            outputHardwareFormat = 0,
            mmapQuerySupported = false,
            inputExclusiveResult = 0,
            outputExclusiveResult = 0,
            directUsbActive = false,
            directUsbUacVersion = 0,
            directUsbPacketsPerUrb = 0,
            directUsbIsoErrors = 0,
        )
    }
}

data class NativeAmpRenderTelemetry(
    val callbackCount: Long,
    val minFrames: Int,
    val maxFrames: Int,
    val lastFrames: Int,
    val renderTotalNs: Long,
    val renderMaxNs: Long,
    val pullTotalNs: Long,
    val pullMaxNs: Long,
    val processMaxNs: Long,
    val pedalNamMaxNs: Long,
    val ampNamMaxNs: Long,
    val cabIrMaxNs: Long,
    val maxCallbackGapNs: Long,
    val overrunCount: Int,
    val nearOverrunCount: Int,
    val lateGapCount: Int,
    val pullErrorCount: Int,
    val lastPullStatus: Int,
    val xfadeCallbacks: Int,
    val sampleRate: Double,
    val ampLoaded: Boolean,
    val pedalLoaded: Boolean,
    val cabLoaded: Boolean,
    val ampResampling: Boolean,
    val pedalResampling: Boolean,
    val irTailPartitions: Int,
    val dspOptimized: Boolean,
    val lifetimeCallbacks: Long,
    val lifetimeOverruns: Long,
    val lifetimeLateGaps: Long,
    val lifetimePullErrors: Long,
    val lifetimeMaxRenderNs: Long,
    val lifetimeMaxGapNs: Long,
) {
    companion object {
        fun empty(): NativeAmpRenderTelemetry = NativeAmpRenderTelemetry(
            callbackCount = 0L,
            minFrames = 0,
            maxFrames = 0,
            lastFrames = 0,
            renderTotalNs = 0L,
            renderMaxNs = 0L,
            pullTotalNs = 0L,
            pullMaxNs = 0L,
            processMaxNs = 0L,
            pedalNamMaxNs = 0L,
            ampNamMaxNs = 0L,
            cabIrMaxNs = 0L,
            maxCallbackGapNs = 0L,
            overrunCount = 0,
            nearOverrunCount = 0,
            lateGapCount = 0,
            pullErrorCount = 0,
            lastPullStatus = 0,
            xfadeCallbacks = 0,
            sampleRate = 48_000.0,
            ampLoaded = false,
            pedalLoaded = false,
            cabLoaded = false,
            ampResampling = false,
            pedalResampling = false,
            irTailPartitions = 0,
            dspOptimized = false,
            lifetimeCallbacks = 0L,
            lifetimeOverruns = 0L,
            lifetimeLateGaps = 0L,
            lifetimePullErrors = 0L,
            lifetimeMaxRenderNs = 0L,
            lifetimeMaxGapNs = 0L,
        )
    }
}

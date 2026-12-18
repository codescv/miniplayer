package com.miniplayer.app.core.tone

/**
 * Testable abstraction over [NativeAmpBridge] so [GuitarRigController] can be thoroughly unit-tested
 * on the JVM without requiring native `.so` libraries or physical USB audio hardware.
 */
interface AmpEnginePort : AutoCloseable {
    val isNativeAvailable: Boolean

    fun prepare(sampleRate: Double, maxBlockSize: Int)
    fun reset()

    fun startAudioStream(
        liveInput: Boolean,
        inputDeviceId: Int,
        outputDeviceId: Int,
        bufferFrames: Int,
        requestedInputChannels: Int,
        requestedInputPreset: Int = 0,
        inputFlags: Int = 0,
    ): NativeAudioStatus

    fun startDirectUsbAudioStream(
        usbFd: Int,
        rawDescriptors: ByteArray,
        bufferFrames: Int,
        preferredSampleRate: Int = 48_000,
    ): NativeAudioStatus = NativeAudioStatus.unavailable("Direct USB unsupported")

    fun getDirectUsbDiagnostics(): String = ""

    fun stopAudioStream()
    fun isAudioStreamRunning(): Boolean
    fun isAudioStreamDisconnected(): Boolean
    fun getAudioStatus(): NativeAudioStatus

    fun updateParametersPacked(bools: BooleanArray, ints: IntArray, floats: FloatArray)

    fun loadAmpNamFile(path: String, stageCompensationDb: Float = 0f): NativeNamLoadResult
    fun loadAmpNamJsonBytes(utf8Bytes: ByteArray, stageCompensationDb: Float = 0f): NativeNamLoadResult
    fun clearAmpNam()

    fun loadPedalNamFile(path: String, stageCompensationDb: Float = 0f): NativeNamLoadResult
    fun loadPedalNamJsonBytes(utf8Bytes: ByteArray, stageCompensationDb: Float = 0f): NativeNamLoadResult
    fun clearPedalNam()

    fun loadCabIrFile(path: String): String?
    fun loadCabIrWavBytes(wavBytes: ByteArray): String?
    fun loadCabIrSamples(samples: FloatArray): String?
    fun clearCabIr()

    fun loadAuditionSampleFile(sourceOrdinal: Int, path: String): String?
    fun loadAuditionSampleWavBytes(sourceOrdinal: Int, wavBytes: ByteArray): String?

    fun clearSpaceTails()
    fun collectGarbage()
    fun clearRecordedDI()

    fun readMeters(resetClip: Boolean): NativeAmpMeters
    fun computeTunerReading(): NativeTunerReading
    fun drainRenderTelemetry(): NativeAmpRenderTelemetry
    fun peekRenderTelemetry(): NativeAmpRenderTelemetry
    fun resetRenderTelemetry()

    fun processOffline(
        inL: FloatArray?,
        inR: FloatArray?,
        outL: FloatArray,
        outR: FloatArray,
        frameCount: Int,
    )
}

/** Production adapter delegating directly to [NativeAmpBridge]. */
class NativeAmpEnginePort(
    private val bridge: NativeAmpBridge = NativeAmpBridge(),
) : AmpEnginePort {
    override val isNativeAvailable: Boolean
        get() = NativeAmpBridge.isAvailable

    override fun prepare(sampleRate: Double, maxBlockSize: Int) = bridge.prepare(sampleRate, maxBlockSize)
    override fun reset() = bridge.reset()

    override fun startAudioStream(
        liveInput: Boolean,
        inputDeviceId: Int,
        outputDeviceId: Int,
        bufferFrames: Int,
        requestedInputChannels: Int,
        requestedInputPreset: Int,
        inputFlags: Int,
    ): NativeAudioStatus = bridge.startAudioStream(
        liveInput = liveInput,
        inputDeviceId = inputDeviceId,
        outputDeviceId = outputDeviceId,
        bufferFrames = bufferFrames,
        requestedInputChannels = requestedInputChannels,
        requestedInputPreset = requestedInputPreset,
        inputFlags = inputFlags,
    )

    override fun startDirectUsbAudioStream(
        usbFd: Int,
        rawDescriptors: ByteArray,
        bufferFrames: Int,
        preferredSampleRate: Int,
    ): NativeAudioStatus = bridge.startDirectUsbAudioStream(
        usbFd = usbFd,
        rawDescriptors = rawDescriptors,
        bufferFrames = bufferFrames,
        preferredSampleRate = preferredSampleRate,
    )

    override fun getDirectUsbDiagnostics(): String = bridge.getDirectUsbDiagnostics()

    override fun stopAudioStream() = bridge.stopAudioStream()
    override fun isAudioStreamRunning(): Boolean = bridge.isAudioStreamRunning()
    override fun isAudioStreamDisconnected(): Boolean = bridge.isAudioStreamDisconnected()
    override fun getAudioStatus(): NativeAudioStatus = bridge.getAudioStatus()

    override fun updateParametersPacked(bools: BooleanArray, ints: IntArray, floats: FloatArray) =
        bridge.updateParametersPacked(bools, ints, floats)

    override fun loadAmpNamFile(path: String, stageCompensationDb: Float): NativeNamLoadResult =
        bridge.loadAmpNamFile(path, stageCompensationDb)

    override fun loadAmpNamJsonBytes(utf8Bytes: ByteArray, stageCompensationDb: Float): NativeNamLoadResult =
        bridge.loadAmpNamJsonBytes(utf8Bytes, stageCompensationDb)

    override fun clearAmpNam() = bridge.clearAmpNam()

    override fun loadPedalNamFile(path: String, stageCompensationDb: Float): NativeNamLoadResult =
        bridge.loadPedalNamFile(path, stageCompensationDb)

    override fun loadPedalNamJsonBytes(utf8Bytes: ByteArray, stageCompensationDb: Float): NativeNamLoadResult =
        bridge.loadPedalNamJsonBytes(utf8Bytes, stageCompensationDb)

    override fun clearPedalNam() = bridge.clearPedalNam()

    override fun loadCabIrFile(path: String): String? = bridge.loadCabIrFile(path)
    override fun loadCabIrWavBytes(wavBytes: ByteArray): String? = bridge.loadCabIrWavBytes(wavBytes)
    override fun loadCabIrSamples(samples: FloatArray): String? = bridge.loadCabIrSamples(samples)
    override fun clearCabIr() = bridge.clearCabIr()

    override fun loadAuditionSampleFile(sourceOrdinal: Int, path: String): String? =
        bridge.loadAuditionSampleFile(sourceOrdinal, path)

    override fun loadAuditionSampleWavBytes(sourceOrdinal: Int, wavBytes: ByteArray): String? =
        bridge.loadAuditionSampleWavBytes(sourceOrdinal, wavBytes)

    override fun clearSpaceTails() = bridge.clearSpaceTails()
    override fun collectGarbage() = bridge.collectGarbage()
    override fun clearRecordedDI() = bridge.clearRecordedDI()

    override fun readMeters(resetClip: Boolean): NativeAmpMeters = bridge.readMeters(resetClip)
    override fun computeTunerReading(): NativeTunerReading = bridge.computeTunerReading()
    override fun drainRenderTelemetry(): NativeAmpRenderTelemetry = bridge.drainRenderTelemetry()
    override fun peekRenderTelemetry(): NativeAmpRenderTelemetry = bridge.peekRenderTelemetry()
    override fun resetRenderTelemetry() = bridge.resetRenderTelemetry()

    override fun processOffline(
        inL: FloatArray?,
        inR: FloatArray?,
        outL: FloatArray,
        outR: FloatArray,
        frameCount: Int,
    ) = bridge.processOffline(inL, inR, outL, outR, frameCount)

    override fun close() = bridge.close()
}

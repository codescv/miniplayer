package com.miniplayer.app.core.tone

import com.miniplayer.app.core.i18n.ResolvedLanguage
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

internal fun String?.nonBlankOrNull(): String? = this?.trim()?.takeIf { it.isNotEmpty() }

/** Category of a NAM or IR audio asset. */
@Serializable
enum class ToneAssetKind(val wireName: String) {
    @SerialName("amp")
    AMP("amp"),

    @SerialName("fullRig")
    FULL_RIG("fullRig"),

    @SerialName("pedal")
    PEDAL("pedal"),

    @SerialName("ir")
    IR("ir"),
    ;

    companion object {
        fun fromWireName(raw: String?): ToneAssetKind? = when (raw?.trim()?.lowercase(Locale.ROOT)) {
            "amp" -> AMP
            "fullrig", "full_rig", "amp-cab", "amp_cab" -> FULL_RIG
            "pedal" -> PEDAL
            "ir" -> IR
            else -> null
        }
    }
}

/** Where a tone model or IR file lives on disk or inside APK assets. */
@Serializable
sealed class ToneAssetSource {
    @Serializable
    @SerialName("bundled")
    data class Bundled(val relativePath: String) : ToneAssetSource()

    @Serializable
    @SerialName("cached")
    data class Cached(
        val fileName: String,
        val toneId: String? = null,
        val modelId: String? = null,
    ) : ToneAssetSource()

    @Serializable
    @SerialName("imported")
    data class Imported(val fileName: String) : ToneAssetSource()
}

/** Metadata + localized description for a bundled, cached, or imported NAM/IR asset. */
@Serializable
data class ToneAssetDescriptor(
    val id: String,
    val name: String,
    val author: String = "",
    val kind: ToneAssetKind,
    val architecture: String = "NAM",
    val source: ToneAssetSource,
    val sampleRate: Double = 48_000.0,
    val inputLevelDbu: Double? = null,
    val tags: List<String> = emptyList(),
    val summaryZh: String = "",
    val summaryEn: String = "",
    val summaryJa: String = "",
    val imageFileName: String? = null,
    val remoteImageUrl: String? = null,
    val familyId: String? = null,
    val familyName: String? = null,
    val stageLabel: String? = null,
    val stageOrder: Int = 0,
    val stageGainCompensationDb: Float = 0f,
) {
    /** Stable family identifier: explicit [familyId], else `tone3000.<toneId>`, else unique [id]. */
    val effectiveFamilyId: String
        get() {
            familyId.nonBlankOrNull()?.let { return it }
            if (source is ToneAssetSource.Cached) {
                source.toneId.nonBlankOrNull()?.let { return "tone3000.$it" }
            }
            return id
        }

    val displayFamilyName: String
        get() = familyName.nonBlankOrNull() ?: name

    val displayStageLabel: String
        get() {
            stageLabel.nonBlankOrNull()?.let { return it }
            val open = name.lastIndexOf('(')
            val close = name.lastIndexOf(')')
            if (open >= 0 && close > open + 1) {
                val inner = name.substring(open + 1, close).trim()
                if (inner.isNotEmpty()) return inner
            }
            return name
        }

    fun summary(language: ResolvedLanguage): String = when (language) {
        ResolvedLanguage.ZH -> summaryZh.nonBlankOrNull() ?: summaryEn
        ResolvedLanguage.EN -> summaryEn.nonBlankOrNull() ?: summaryZh
        ResolvedLanguage.JA -> summaryJa.nonBlankOrNull() ?: summaryEn
    }
}

typealias ToneAsset = ToneAssetDescriptor
typealias ToneStage = ToneAssetDescriptor

/**
 * Logical Gear Family collapsing multiple gain/channel captures of the same amp head or pedal
 * into a single browseable card with clickable stage pills.
 *
 * `FULL_RIG` is bucketed into the `AMP` slot (`"amp::${asset.effectiveFamilyId}"`) so mixed
 * families like `John Mayer 3-Amp Trio` (`3-in-1` Full Rig + `OD` Amp + `Lead` Amp) collapse
 * into one family card.
 */
data class ToneAssetFamily(
    val id: String,
    val name: String,
    val author: String,
    val kind: ToneAssetKind,
    val stages: List<ToneAssetDescriptor>,
) {
    val representative: ToneAssetDescriptor
        get() = stages.first()

    val isMultiStage: Boolean
        get() = stages.size > 1

    companion object {
        fun group(assets: List<ToneAssetDescriptor>): List<ToneAssetFamily> {
            val order = ArrayList<String>()
            val buckets = LinkedHashMap<String, MutableList<ToneAssetDescriptor>>()
            for (asset in assets) {
                val slotBucket = if (asset.kind == ToneAssetKind.FULL_RIG) {
                    ToneAssetKind.AMP.wireName
                } else {
                    asset.kind.wireName
                }
                val key = "$slotBucket::${asset.effectiveFamilyId}"
                val list = buckets[key]
                if (list == null) {
                    order.add(key)
                    buckets[key] = mutableListOf(asset)
                } else {
                    list.add(asset)
                }
            }
            return order.mapNotNull { key ->
                val list = buckets[key]
                if (list.isNullOrEmpty()) return@mapNotNull null
                val sorted = list.sortedWith(
                    compareBy<ToneAssetDescriptor> { it.stageOrder }
                        .thenBy(String.CASE_INSENSITIVE_ORDER) { it.name },
                )
                val rep = sorted.first()
                val resolvedName = sorted.firstNotNullOfOrNull { it.familyName.nonBlankOrNull() }
                    ?: run {
                        if (sorted.size > 1) {
                            val paren = rep.name.lastIndexOf(" (")
                            if (paren > 0) {
                                val prefix = rep.name.substring(0, paren).trim()
                                if (prefix.isNotEmpty()) return@run prefix
                            }
                        }
                        rep.name
                    }
                ToneAssetFamily(
                    id = rep.effectiveFamilyId,
                    name = resolvedName,
                    author = rep.author,
                    kind = rep.kind,
                    stages = sorted,
                )
            }
        }
    }
}

/** Musical grouping for Tone Presets. */
@Serializable
enum class TonePresetCategory(val wireName: String) {
    @SerialName("jrock")
    JROCK("jrock"),

    @SerialName("blues")
    BLUES("blues"),

    @SerialName("clean")
    CLEAN("clean"),

    @SerialName("highGain")
    HIGH_GAIN("highGain"),

    @SerialName("custom")
    CUSTOM("custom"),
}

/**
 * Multi-mode Drive block setting (Built-in C++ DSP circuits vs TONE3000 Pedal NAM).
 * [dspOrdinal] matches `NativeAmpBridge.I_DRIVE_MODE` (`0=TS808, 1=CleanBoost, 2=PedalNam, 3=BD2, 4=RAT`).
 */
@Serializable
enum class ToneDriveMode(val wireName: String, val dspOrdinal: Int) {
    @SerialName("builtInTS808")
    BUILT_IN_TS808("builtInTS808", 0),

    @SerialName("builtInBD2")
    BUILT_IN_BD2("builtInBD2", 3),

    @SerialName("builtInRAT")
    BUILT_IN_RAT("builtInRAT", 4),

    @SerialName("builtInCleanBoost")
    BUILT_IN_CLEAN_BOOST("builtInCleanBoost", 1),

    @SerialName("pedalNam")
    PEDAL_NAM("pedalNam", 2),
}

/** Rhythmic subdivision when Delay syncs to the active track's BPM. */
@Serializable
enum class DelaySubdivision(val wireName: String, val shortLabel: String) {
    @SerialName("quarter")
    QUARTER("quarter", "1/4"),

    @SerialName("eighth")
    EIGHTH("eighth", "1/8"),

    @SerialName("dottedEighth")
    DOTTED_EIGHTH("dottedEighth", "1/8·"),
    ;

    fun milliseconds(bpm: Double): Float {
        val safeBpm = if (bpm.isFinite()) bpm.coerceIn(40.0, 260.0) else 120.0
        val quarterMs = 60_000.0 / safeBpm
        val raw = when (this) {
            QUARTER -> quarterMs
            EIGHTH -> quarterMs * 0.5
            DOTTED_EIGHTH -> quarterMs * 0.75
        }
        return raw.coerceIn(40.0, 1000.0).toFloat()
    }
}

/**
 * Built-in DI audition riff or user recorded dry loop.
 * [dspOrdinal] matches `NativeAmpBridge.I_AUDITION_SOURCE` (`0=Live, 1=JRock, 2=Blues, 3=Clean, 4=RecordedDI, 5=Lead`).
 */
@Serializable
enum class ToneAuditionMode(val wireName: String, val dspOrdinal: Int) {
    @SerialName("liveInput")
    LIVE_INPUT("liveInput", 0),

    @SerialName("builtInJRock")
    BUILT_IN_JROCK("builtInJRock", 1),

    @SerialName("builtInLead")
    BUILT_IN_LEAD("builtInLead", 5),

    @SerialName("builtInBlues")
    BUILT_IN_BLUES("builtInBlues", 2),

    @SerialName("builtInClean")
    BUILT_IN_CLEAN("builtInClean", 3),

    @SerialName("recordedDI")
    RECORDED_DI("recordedDI", 4),
}

/** Quick hardware calibration presets for popular USB audio interfaces. */
@Serializable
enum class AudioInterfacePreset(
    val wireName: String,
    val displayName: String,
    val defaultChannel: Int,
    val defaultDbu: Float,
) {
    @SerialName("audientID14Mk2")
    AUDIENT_ID14_MK2("audientID14Mk2", "Audient iD14 MKII", 0, 10.0f),

    @SerialName("audientID14Mk1")
    AUDIENT_ID14_MK1("audientID14Mk1", "Audient iD14 MKI", 0, 9.0f),

    @SerialName("rodeAI1")
    RODE_AI1("rodeAI1", "RØDE AI-1", 0, 12.0f),

    @SerialName("scarlettGen4")
    SCARLETT_GEN4("scarlettGen4", "Focusrite Scarlett 4th Gen", 1, 12.5f),

    @SerialName("custom")
    CUSTOM("custom", "Custom", 0, 12.0f),
    ;

    fun hint(language: ResolvedLanguage): String = when (this) {
        AUDIENT_ID14_MK2 -> when (language) {
            ResolvedLanguage.ZH -> "接入前面板 JFET D.I. 孔（Ch 1），物理 Gain 旋钮归零，满幅 +10.0 dBu。"
            ResolvedLanguage.EN -> "Plug into front JFET D.I. (Ch 1) with hardware gain at 0 (+10.0 dBu max)."
            ResolvedLanguage.JA -> "前面 JFET D.I.（Ch 1）に接続し、ゲインを最小（+10.0 dBu）に設定。"
        }
        AUDIENT_ID14_MK1 -> when (language) {
            ResolvedLanguage.ZH -> "接入前面板 JFET D.I. 孔（Ch 1），物理 Gain 旋钮归零，满幅 +9.0 dBu。"
            ResolvedLanguage.EN -> "Plug into front JFET D.I. (Ch 1) with hardware gain at 0 (+9.0 dBu max)."
            ResolvedLanguage.JA -> "前面 JFET D.I.（Ch 1）に接続し、ゲインを最小（+9.0 dBu）に設定。"
        }
        RODE_AI1 -> when (language) {
            ResolvedLanguage.ZH -> "接入前面板 6.35mm 乐器口（Ch 1），物理 Gain 旋钮归零，满幅 +12.0 dBu。"
            ResolvedLanguage.EN -> "Plug into front 1/4\" instrument input (Ch 1) with gain at 0 (+12.0 dBu max)."
            ResolvedLanguage.JA -> "前面 6.35mm 楽器入力（Ch 1）に接続し、ゲイン最小（+12.0 dBu）。"
        }
        SCARLETT_GEN4 -> when (language) {
            ResolvedLanguage.ZH -> "开启 Inst 高阻模式（Ch 2），物理 Gain 归零，满幅 +12.5 dBu。"
            ResolvedLanguage.EN -> "Enable Inst Hi-Z (Ch 2) with hardware gain at 0 (+12.5 dBu max)."
            ResolvedLanguage.JA -> "Inst モード（Ch 2）をオン、ゲイン最小（+12.5 dBu）。"
        }
        CUSTOM -> when (language) {
            ResolvedLanguage.ZH -> "手动选择声卡乐器通道与 0 dBFS 对应 dBu 标定值。"
            ResolvedLanguage.EN -> "Manually pick your interface channel and 0 dBFS dBu calibration."
            ResolvedLanguage.JA -> "入力チャンネルと 0 dBFS の dBu 校正値を手動設定します。"
        }
    }
}

typealias ToneInterfacePreset = AudioInterfacePreset

/** Packed wait-free DSP parameter arrays ready for [NativeAmpBridge.updateParametersPacked]. */
data class PackedAmpParameters(
    val bools: BooleanArray,
    val ints: IntArray,
    val floats: FloatArray,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is PackedAmpParameters) return false
        return bools.contentEquals(other.bools) &&
            ints.contentEquals(other.ints) &&
            floats.contentEquals(other.floats)
    }

    override fun hashCode(): Int {
        var r = bools.contentHashCode()
        r = 31 * r + ints.contentHashCode()
        r = 31 * r + floats.contentHashCode()
        return r
    }
}

/**
 * Complete, editable, persistable guitar rig preset.
 * Exact 1:1 parity with all 52 stored properties of iOS `ToneModels.swift` (`TonePreset`).
 */
@Serializable
data class TonePreset(
    // Metadata (8)
    val id: String = UUID.randomUUID().toString().uppercase(Locale.ROOT),
    val name: String = "Tone",
    val category: TonePresetCategory = TonePresetCategory.CUSTOM,
    val isBuiltIn: Boolean = false,
    val updatedAtEpochMs: Long = System.currentTimeMillis(),
    val descriptionZh: String = "",
    val descriptionEn: String = "",
    val descriptionJa: String = "",
    // Gate (3)
    val gateEnabled: Boolean = true,
    val gateThresholdDb: Float = -52f,
    val gateReleaseMs: Float = 90f,
    // Drive (9)
    val driveEnabled: Boolean = false,
    val driveMode: ToneDriveMode = ToneDriveMode.BUILT_IN_TS808,
    val driveAmount: Float = 0.45f,
    val driveTone: Float = 0.55f,
    val driveLevelDb: Float = 0f,
    val pedalNamAssetId: String? = null,
    val pedalNamInputDb: Float = 0f,
    val pedalNamMix: Float = 1.0f,
    val pedalNamTone: Float = 0.5f,
    // Amp (5)
    val ampEnabled: Boolean = true,
    val ampNamAssetId: String? = null,
    val ampInputTrimDb: Float = 0f,
    val ampOutputDb: Float = 0f,
    val ampSlimRatio: Float = 1.0f,
    // IR Cabinet (6)
    val cabEnabled: Boolean = true,
    val cabIrAssetId: String? = null,
    val cabHpfHz: Float = 85f,
    val cabLpfHz: Float = 8500f,
    val cabSteepLpf: Boolean = false,
    val cabLevelDb: Float = 0f,
    // EQ & Post-Comp (8)
    val eqEnabled: Boolean = true,
    val eqBassDb: Float = 0f,
    val eqMidDb: Float = 0f,
    val eqTrebleDb: Float = 0f,
    val eqPresenceDb: Float = 0f,
    val compEnabled: Boolean = false,
    val compThresholdDb: Float = -18f,
    val compRatio: Float = 3.0f,
    // Space: Delay + Reverb (13)
    val spaceEnabled: Boolean = true,
    val delayEnabled: Boolean = true,
    val delayPingPong: Boolean = true,
    val delaySyncBpm: Boolean = true,
    val delaySubdivision: DelaySubdivision = DelaySubdivision.DOTTED_EIGHTH,
    val delayTimeMs: Float = 236.8f,
    val delayFeedback: Float = 0.30f,
    val delayToneHz: Float = 4200f,
    val delayMix: Float = 0.14f,
    val reverbEnabled: Boolean = true,
    val reverbDecay: Float = 0.55f,
    val reverbDamping: Float = 0.45f,
    val reverbMix: Float = 0.16f,
) {
    fun description(language: ResolvedLanguage): String = when (language) {
        ResolvedLanguage.ZH -> descriptionZh.nonBlankOrNull() ?: descriptionEn
        ResolvedLanguage.EN -> descriptionEn.nonBlankOrNull() ?: descriptionZh
        ResolvedLanguage.JA -> descriptionJa.nonBlankOrNull() ?: descriptionEn
    }

    /** Resolves delay time in ms (syncing to track BPM when [delaySyncBpm] is on and BPM > 30). */
    fun effectiveDelayMs(trackBpm: Double?): Float {
        if (delaySyncBpm && trackBpm != null && trackBpm.isFinite() && trackBpm > 30.0) {
            return delaySubdivision.milliseconds(trackBpm)
        }
        return delayTimeMs
    }

    /** Builds the packed `[15 bools, 3 ints, 32 floats]` arrays matching [NativeAmpBridge]. */
    fun toPackedParameters(
        io: ToneIOSettings,
        monitorEnabled: Boolean,
        tunerMute: Boolean,
        auditionMode: ToneAuditionMode,
        recordDI: Boolean,
        trackBpm: Double?,
        sectionLevelOffsetDb: Float = 0f,
        sectionPan: Float = 0f,
    ): PackedAmpParameters {
        val bools = BooleanArray(NativeAmpBridge.BOOL_COUNT).apply {
            this[NativeAmpBridge.B_MONITOR_ENABLED] = monitorEnabled
            this[NativeAmpBridge.B_TUNER_MUTE] = tunerMute
            this[NativeAmpBridge.B_CALIBRATE_TO_MODEL] = io.calibrateToModel
            this[NativeAmpBridge.B_RECORD_DI] = recordDI
            this[NativeAmpBridge.B_GATE_ENABLED] = gateEnabled
            this[NativeAmpBridge.B_DRIVE_ENABLED] = driveEnabled
            this[NativeAmpBridge.B_AMP_ENABLED] = ampEnabled
            this[NativeAmpBridge.B_CAB_ENABLED] = cabEnabled
            this[NativeAmpBridge.B_CAB_STEEP_LPF] = cabSteepLpf
            this[NativeAmpBridge.B_EQ_ENABLED] = eqEnabled
            this[NativeAmpBridge.B_COMP_ENABLED] = compEnabled
            this[NativeAmpBridge.B_SPACE_ENABLED] = spaceEnabled
            this[NativeAmpBridge.B_DELAY_ENABLED] = delayEnabled
            this[NativeAmpBridge.B_DELAY_PING_PONG] = delayPingPong
            this[NativeAmpBridge.B_REVERB_ENABLED] = reverbEnabled
        }
        val ints = IntArray(NativeAmpBridge.INT_COUNT).apply {
            this[NativeAmpBridge.I_INPUT_CHANNEL] = io.inputChannel.coerceIn(0, 2)
            this[NativeAmpBridge.I_DRIVE_MODE] = driveMode.dspOrdinal
            this[NativeAmpBridge.I_AUDITION_SOURCE] = auditionMode.dspOrdinal
        }
        val floats = FloatArray(NativeAmpBridge.FLOAT_COUNT).apply {
            this[NativeAmpBridge.F_INTERFACE_DBU] = io.interfaceDbu
            this[NativeAmpBridge.F_INPUT_GAIN_DB] = io.inputGainDb
            this[NativeAmpBridge.F_MASTER_GAIN_LINEAR] = io.guitarMixLevel
            this[NativeAmpBridge.F_GATE_THRESHOLD_DB] = gateThresholdDb
            this[NativeAmpBridge.F_GATE_RELEASE_MS] = gateReleaseMs
            this[NativeAmpBridge.F_DRIVE_AMOUNT] = driveAmount
            this[NativeAmpBridge.F_DRIVE_TONE] = driveTone
            this[NativeAmpBridge.F_DRIVE_LEVEL_DB] = driveLevelDb
            this[NativeAmpBridge.F_PEDAL_NAM_INPUT_DB] = pedalNamInputDb
            this[NativeAmpBridge.F_PEDAL_NAM_MIX] = pedalNamMix
            this[NativeAmpBridge.F_PEDAL_NAM_TONE] = pedalNamTone
            this[NativeAmpBridge.F_AMP_INPUT_TRIM_DB] = ampInputTrimDb
            this[NativeAmpBridge.F_AMP_OUTPUT_DB] = ampOutputDb
            this[NativeAmpBridge.F_AMP_SLIM_RATIO] = ampSlimRatio
            this[NativeAmpBridge.F_CAB_HPF_HZ] = cabHpfHz
            this[NativeAmpBridge.F_CAB_LPF_HZ] = cabLpfHz
            this[NativeAmpBridge.F_CAB_LEVEL_DB] = cabLevelDb
            this[NativeAmpBridge.F_EQ_BASS_DB] = eqBassDb
            this[NativeAmpBridge.F_EQ_MID_DB] = eqMidDb
            this[NativeAmpBridge.F_EQ_TREBLE_DB] = eqTrebleDb
            this[NativeAmpBridge.F_EQ_PRESENCE_DB] = eqPresenceDb
            this[NativeAmpBridge.F_COMP_THRESHOLD_DB] = compThresholdDb
            this[NativeAmpBridge.F_COMP_RATIO] = compRatio
            this[NativeAmpBridge.F_DELAY_TIME_MS] = effectiveDelayMs(trackBpm)
            this[NativeAmpBridge.F_DELAY_FEEDBACK] = delayFeedback
            this[NativeAmpBridge.F_DELAY_TONE_HZ] = delayToneHz
            this[NativeAmpBridge.F_DELAY_MIX] = delayMix
            this[NativeAmpBridge.F_REVERB_DECAY] = reverbDecay
            this[NativeAmpBridge.F_REVERB_DAMPING] = reverbDamping
            this[NativeAmpBridge.F_REVERB_MIX] = reverbMix
            this[NativeAmpBridge.F_SECTION_LEVEL_OFFSET_DB] = sectionLevelOffsetDb
            this[NativeAmpBridge.F_SECTION_PAN] = sectionPan
        }
        return PackedAmpParameters(bools = bools, ints = ints, floats = floats)
    }
}

/**
 * Selectable Android AAudio input capture preset.
 * OEM USB audio HALs can apply wildly different mic-gain / AGC curves depending on the
 * AudioSource / AAudioInputPreset; letting the guitarist switch presets (defaulting to [AUTO])
 * allows bypassing hot OEM capture paths without touching hardware gain knobs.
 */
@Serializable
enum class AndroidInputPreset(
    val wireName: String,
    val aaudioValue: Int,
    val shortLabel: String,
) {
    @SerialName("auto")
    AUTO("auto", 0, "Auto"),

    @SerialName("unprocessed")
    UNPROCESSED("unprocessed", 9, "Unprocessed"),

    @SerialName("generic")
    GENERIC("generic", 1, "Generic"),

    @SerialName("voicePerformance")
    VOICE_PERFORMANCE("voicePerformance", 10, "Voice Perf"),

    @SerialName("voiceRecognition")
    VOICE_RECOGNITION("voiceRecognition", 6, "Voice Rec"),

    @SerialName("camcorder")
    CAMCORDER("camcorder", 5, "Camcorder"),
}

/** Persisted global audio I/O & calibration settings for the guitar rig. */
@Serializable
data class ToneIOSettings(
    val interfacePreset: AudioInterfacePreset = AudioInterfacePreset.AUDIENT_ID14_MK2,
    val inputChannel: Int = 0,          // 0 = Ch 1, 1 = Ch 2, 2 = Stereo Sum
    val interfaceDbu: Float = 10.0f,
    val calibrateToModel: Boolean = false,
    val inputGainDb: Float = 0.0f,
    val bufferFrames: Int = 64,         // 32 / 64 / 128 / 256
    val guitarMixLevel: Float = 1.0f,   // 0.0 .. 1.5
    val backingMixLevel: Float = 0.85f, // 0.0 .. 1.5
    val allowSpeakerOverride: Boolean = false,
    val inputPreset: AndroidInputPreset = AndroidInputPreset.AUTO,
    val ioMigrationVersion: Int = 0,
    val experimentalDirectUsb: Boolean = false,
) {
    companion object {
        const val CURRENT_IO_MIGRATION_VERSION = 2
    }

    fun withInterfacePreset(preset: AudioInterfacePreset): ToneIOSettings =
        if (preset == AudioInterfacePreset.CUSTOM) {
            copy(interfacePreset = preset)
        } else {
            copy(
                interfacePreset = preset,
                inputChannel = preset.defaultChannel,
                interfaceDbu = preset.defaultDbu,
            )
        }
}

typealias GuitarAudioIOSettings = ToneIOSettings

/** Logarithmic dBFS math for Tone Studio IN / OUT meters (-60..0 dBFS mapped onto 0..1). */
object AudioMeterMath {
    const val MIN_DB: Float = -60.0f
    const val MAX_DB: Float = 0.0f
    const val SILENCE_DB: Float = -80.0f

    fun linearToDb(linear: Float): Float {
        if (!linear.isFinite() || linear <= 1e-4f) return SILENCE_DB
        return 20.0f * log10(linear)
    }

    fun normalizedLevelFromDb(db: Float): Float {
        if (!db.isFinite()) return 0f
        val t = (db - MIN_DB) / (MAX_DB - MIN_DB)
        return min(1.0f, max(0.0f, t))
    }

    fun normalizedLevelFromLinear(linear: Float): Float =
        normalizedLevelFromDb(linearToDb(linear))

    fun decayedDb(
        currentDb: Float,
        incomingLinear: Float,
        decayDbPerTick: Float = 1.5f,
    ): Float {
        val incomingDb = linearToDb(incomingLinear)
        val base = if (currentDb.isFinite()) currentDb else SILENCE_DB
        val fallen = max(SILENCE_DB, base - decayDbPerTick)
        return max(incomingDb, fallen)
    }

    fun formatDb(db: Float): String {
        if (!db.isFinite() || db < -59.5f) return "-∞"
        val rounded = db.roundToInt()
        return if (rounded >= 0) "0" else rounded.toString()
    }
}

/** Musical note formatter for chromatic tuner readout. */
object TunerNoteFormatter {
    private val names = arrayOf("C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B")

    fun noteLabel(midiNote: Int): String {
        if (midiNote !in 0..127) return "--"
        val pitchClass = ((midiNote % 12) + 12) % 12
        val octave = (midiNote / 12) - 1
        return "${names[pitchClass]}$octave"
    }
}

/** Summary of the active audio I/O route on Android (USB audio interface, wired headset, or speaker). */
data class AudioRouteSummary(
    val inputName: String = "",
    val outputName: String = "Speaker",
    val isUSBInterface: Boolean = false,
    val isWiredSafeOutput: Boolean = false,
    val isBuiltInSpeaker: Boolean = true,
    val sampleRateHz: Double = 48_000.0,
    val roundTripLatencyMs: Double = 0.0,
    val inputChannelCount: Int = 1,
    val inputDeviceId: Int = 0,
    val outputDeviceId: Int = 0,
    val inputSupportsHighResPcm: Boolean = false,
    val unprocessedInputSupported: Boolean = true,
    val inputEncodingsSummary: String = "",
) {
    companion object {
        val DISCONNECTED = AudioRouteSummary()
    }
}

/**
 * Isolated 30 Hz live-meter & chromatic tuner telemetry state.
 * Exposed on its own `StateFlow` so high-frequency metering never invalidates non-meter composables.
 */
data class GuitarTelemetryState(
    val inputLevel: Float = 0f,
    val inputPeakDb: Float = AudioMeterMath.SILENCE_DB,
    val rawInputPeakDb: Float = AudioMeterMath.SILENCE_DB,
    val inputClipped: Boolean = false,
    val halPreClipActive: Boolean = false,
    val outputLevel: Float = 0f,
    val outputPeakDb: Float = AudioMeterMath.SILENCE_DB,
    val limiterActive: Boolean = false,
    val recordedDISeconds: Float = 0f,
    val tunerNoteLabel: String = "--",
    val tunerFrequencyHz: Float = 0f,
    val tunerCents: Float = 0f,
    val tunerValid: Boolean = false,
) {
    fun withAppliedMeters(
        inputPeak: Float,
        outputPeak: Float,
        inputClipped: Boolean,
        limiterActive: Boolean,
        recordedDISeconds: Float,
        rawInputPeak: Float = inputPeak,
        halPreClipActive: Boolean = this.halPreClipActive,
    ): GuitarTelemetryState {
        val nextInDb = AudioMeterMath.decayedDb(inputPeakDb, inputPeak)
        val resolvedInDb = if (
            abs(nextInDb - inputPeakDb) >= 0.2f ||
            (nextInDb <= AudioMeterMath.SILENCE_DB && inputPeakDb != AudioMeterMath.SILENCE_DB)
        ) {
            nextInDb
        } else {
            inputPeakDb
        }
        val nextRawInDb = AudioMeterMath.decayedDb(rawInputPeakDb, rawInputPeak)
        val resolvedRawInDb = if (
            abs(nextRawInDb - rawInputPeakDb) >= 0.2f ||
            (nextRawInDb <= AudioMeterMath.SILENCE_DB && rawInputPeakDb != AudioMeterMath.SILENCE_DB)
        ) {
            nextRawInDb
        } else {
            rawInputPeakDb
        }
        val nextIn = AudioMeterMath.normalizedLevelFromDb(resolvedInDb)
        val resolvedIn = if (abs(nextIn - inputLevel) >= 0.004f || (nextIn == 0f && inputLevel != 0f)) {
            nextIn
        } else {
            inputLevel
        }

        val nextOutDb = AudioMeterMath.decayedDb(outputPeakDb, outputPeak)
        val resolvedOutDb = if (
            abs(nextOutDb - outputPeakDb) >= 0.2f ||
            (nextOutDb <= AudioMeterMath.SILENCE_DB && outputPeakDb != AudioMeterMath.SILENCE_DB)
        ) {
            nextOutDb
        } else {
            outputPeakDb
        }
        val nextOut = AudioMeterMath.normalizedLevelFromDb(resolvedOutDb)
        val resolvedOut = if (abs(nextOut - outputLevel) >= 0.004f || (nextOut == 0f && outputLevel != 0f)) {
            nextOut
        } else {
            outputLevel
        }

        val resolvedRec = if (
            abs(recordedDISeconds - this.recordedDISeconds) >= 0.05f ||
            (recordedDISeconds == 0f && this.recordedDISeconds != 0f)
        ) {
            recordedDISeconds
        } else {
            this.recordedDISeconds
        }

        return copy(
            inputLevel = resolvedIn,
            inputPeakDb = resolvedInDb,
            rawInputPeakDb = resolvedRawInDb,
            inputClipped = inputClipped,
            halPreClipActive = halPreClipActive,
            outputLevel = resolvedOut,
            outputPeakDb = resolvedOutDb,
            limiterActive = limiterActive,
            recordedDISeconds = resolvedRec,
        )
    }

    fun withAppliedTuner(
        valid: Boolean,
        frequencyHz: Float,
        noteLabel: String,
        cents: Float,
    ): GuitarTelemetryState {
        if (!valid) return if (tunerValid) copy(tunerValid = false) else this
        return copy(
            tunerValid = true,
            tunerFrequencyHz = if (abs(frequencyHz - tunerFrequencyHz) >= 0.05f) frequencyHz else tunerFrequencyHz,
            tunerNoteLabel = if (noteLabel != tunerNoteLabel) noteLabel else tunerNoteLabel,
            tunerCents = if (abs(cents - tunerCents) >= 0.25f) cents else tunerCents,
        )
    }

    fun resetLiveMeters(): GuitarTelemetryState = copy(
        inputLevel = 0f,
        inputPeakDb = AudioMeterMath.SILENCE_DB,
        rawInputPeakDb = AudioMeterMath.SILENCE_DB,
        outputLevel = 0f,
        outputPeakDb = AudioMeterMath.SILENCE_DB,
        halPreClipActive = false,
        tunerValid = false,
    )

    fun clearClipLatches(): GuitarTelemetryState = copy(
        inputClipped = false,
        halPreClipActive = false,
        limiterActive = false,
    )
}

/** Pending action waiting for `RECORD_AUDIO` runtime permission grant from Activity UI. */
enum class PendingMicAction {
    LIVE_MONITOR,
    RECORD_DI,
    TUNER,
}

/** Deterministic FNV-1a 64-bit hex hash helper (matches iOS `StableID.fnv1a64`). */
internal object ToneStableHash {
    fun fnv1a64Hex(input: String): String {
        var hash = -0x340d631b7bdddcdbL // 0xcbf29ce484222325UL
        val prime = 0x100000001b3L
        val bytes = input.toByteArray(Charsets.UTF_8)
        for (b in bytes) {
            hash = hash xor (b.toLong() and 0xffL)
            hash *= prime
        }
        return java.lang.Long.toUnsignedString(hash, 16).padStart(16, '0')
    }
}

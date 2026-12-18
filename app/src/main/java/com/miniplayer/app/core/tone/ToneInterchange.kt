package com.miniplayer.app.core.tone

import com.miniplayer.app.core.model.MediaItem
import java.security.MessageDigest
import java.time.Instant
import java.time.OffsetDateTime
import java.time.format.DateTimeFormatter
import java.util.Base64
import java.util.Locale
import java.util.UUID
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encodeToString
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/**
 * ISO-8601 serializer strictly emitting UTC timestamps WITHOUT fractional seconds
 * (e.g. `2026-12-18T12:34:56Z`) for 100% compatibility with iOS Swift `JSONDecoder.dateDecodingStrategy = .iso8601`
 * (Amendment A6). Decoding tolerates optional fractional seconds, offsets, and epoch-ms fallbacks.
 */
object Iso8601EpochMsSerializer : KSerializer<Long> {
    override val descriptor: SerialDescriptor =
        PrimitiveSerialDescriptor("Iso8601EpochMs", PrimitiveKind.STRING)

    fun format(epochMs: Long): String {
        val sec = Math.floorDiv(epochMs, 1000L)
        return DateTimeFormatter.ISO_INSTANT.format(Instant.ofEpochSecond(sec))
    }

    fun parse(raw: String): Long {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return System.currentTimeMillis()
        runCatching { return Instant.parse(trimmed).toEpochMilli() }
        runCatching { return OffsetDateTime.parse(trimmed).toInstant().toEpochMilli() }
        trimmed.toLongOrNull()?.let { num ->
            return if (num < 10_000_000_000L) num * 1000L else num
        }
        return System.currentTimeMillis()
    }

    override fun serialize(encoder: Encoder, value: Long) {
        encoder.encodeString(format(value))
    }

    override fun deserialize(decoder: Decoder): Long {
        return runCatching { parse(decoder.decodeString()) }.getOrElse { System.currentTimeMillis() }
    }
}

/** Validates and canonicalizes a string as an RFC-4122 UUID, returning null if malformed. */
internal fun parseValidUuidOrNull(raw: String?): String? {
    val trimmed = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
    return runCatching { UUID.fromString(trimmed).toString().uppercase(Locale.ROOT) }.getOrNull()
}

// MARK: - Song Tone Arrangement Models (Decoupled from TonePreset)

/** One timed section inside a song arrangement referencing a pure [TonePreset]. */
@Serializable
data class SongToneSection(
    val id: String = UUID.randomUUID().toString().uppercase(Locale.ROOT),
    val label: String = "Section",
    @SerialName("start_ms") val startMs: Long = 0L,
    @SerialName("end_ms") val endMs: Long = 0L,
    @SerialName("preset_id") val presetId: String? = null,
    @SerialName("preset_name") val presetName: String = "",
    @SerialName("level_offset_db") val levelOffsetDb: Float = 0f,
    val pan: Float = 0f,
    @SerialName("mute_tail") val muteTail: Boolean = false,
) {
    fun sanitized(): SongToneSection {
        val safeStart = startMs.coerceAtLeast(0L)
        val safeEnd = endMs.coerceAtLeast(safeStart)
        val safeLvl = if (levelOffsetDb.isFinite()) levelOffsetDb.coerceIn(-12f, 12f) else 0f
        val safePan = if (pan.isFinite()) pan.coerceIn(-1f, 1f) else 0f
        return copy(
            id = id.nonBlankOrNull() ?: UUID.randomUUID().toString().uppercase(Locale.ROOT),
            label = label.nonBlankOrNull() ?: "Section",
            startMs = safeStart,
            endMs = safeEnd,
            presetId = parseValidUuidOrNull(presetId),
            levelOffsetDb = safeLvl,
            pan = safePan,
        )
    }
}

/** Song-level tone arrangement mapping time ranges to pure reusable [TonePreset]s. */
@Serializable
data class SongToneArrangement(
    val id: String = UUID.randomUUID().toString().uppercase(Locale.ROOT),
    @SerialName("track_id") val trackId: String = "",
    @SerialName("track_title") val trackTitle: String = "",
    @SerialName("track_artist") val trackArtist: String = "",
    val bpm: Double? = null,
    @SerialName("default_preset_id") val defaultPresetId: String? = null,
    @SerialName("default_preset_name") val defaultPresetName: String? = null,
    @SerialName("auto_switch_enabled") val autoSwitchEnabled: Boolean = true,
    val sections: List<SongToneSection> = emptyList(),
    @SerialName("updated_at")
    @Serializable(with = Iso8601EpochMsSerializer::class)
    val updatedAtEpochMs: Long = System.currentTimeMillis(),
) {
    fun sanitized(): SongToneArrangement = copy(
        id = parseValidUuidOrNull(id) ?: UUID.randomUUID().toString().uppercase(Locale.ROOT),
        defaultPresetId = parseValidUuidOrNull(defaultPresetId),
        sections = sections.map { it.sanitized() }.sortedBy { it.startMs },
    )

    /** Deterministically finds the active section for [positionMs]; overlapping ranges prefer latest `startMs`. */
    fun activeSection(positionMs: Long): SongToneSection? {
        val clamped = positionMs.coerceAtLeast(0L)
        var best: SongToneSection? = null
        for (sec in sections) {
            val inRange = if (sec.endMs > sec.startMs) {
                clamped >= sec.startMs && clamped < sec.endMs
            } else {
                clamped >= sec.startMs
            }
            if (inRange) {
                if (best == null || sec.startMs >= best.startMs) {
                    best = sec
                }
            }
        }
        return best
    }

    /** Resolves the target [TonePreset] for [section] (or falls back to `defaultPreset`). */
    fun resolvePreset(section: SongToneSection?, presets: List<TonePreset>): TonePreset? {
        if (section != null) {
            section.presetId?.let { pid ->
                val norm = TonePackCatalog.canonicalUuid(pid)
                presets.firstOrNull { TonePackCatalog.canonicalUuid(it.id) == norm }?.let { return it }
            }
            val targetName = section.presetName.trim().lowercase(Locale.ROOT)
            if (targetName.isNotEmpty()) {
                presets.firstOrNull { it.name.trim().lowercase(Locale.ROOT) == targetName }?.let { return it }
            }
        }
        defaultPresetId?.let { defId ->
            val norm = TonePackCatalog.canonicalUuid(defId)
            presets.firstOrNull { TonePackCatalog.canonicalUuid(it.id) == norm }?.let { return it }
        }
        val defName = defaultPresetName?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (defName.isNotEmpty()) {
            presets.firstOrNull { it.name.trim().lowercase(Locale.ROOT) == defName }?.let { return it }
        }
        return null
    }

    fun resolvedRange(section: SongToneSection, durationMs: Long): LongRange? =
        Companion.resolvedRange(section, sections, durationMs)

    fun sectionForLooping(positionMs: Long, durationMs: Long): SongToneSection? =
        Companion.sectionForLooping(sections, positionMs, durationMs)

    /**
     * Splits the enclosing section at [positionMs], returning `(updatedArrangement, createdRightSection)`
     * or `null` if splitting at [positionMs] violates [minSpanMs].
     */
    fun splitSection(
        positionMs: Long,
        durationMs: Long,
        defaultPreset: TonePreset,
        newSectionPreset: TonePreset,
        minSpanMs: Long = MIN_SPLIT_SECTION_SPAN_MS,
    ): Pair<SongToneArrangement, SongToneSection>? {
        val sorted = sections.sortedBy { it.startMs }.toMutableList()
        if (!canSplit(sorted, positionMs, durationMs, minSpanMs)) return null

        val now = System.currentTimeMillis()
        if (sorted.isEmpty()) {
            val left = SongToneSection(
                label = "S1",
                startMs = 0L,
                endMs = positionMs,
                presetId = defaultPreset.id,
                presetName = defaultPreset.name,
            )
            val right = SongToneSection(
                label = "S2",
                startMs = positionMs,
                endMs = durationMs,
                presetId = newSectionPreset.id,
                presetName = newSectionPreset.name,
            )
            val updated = copy(sections = listOf(left, right), updatedAtEpochMs = now)
            return updated to right
        }

        val interval = enclosingInterval(sorted, positionMs, durationMs)
        val idx = interval.sectionIndex
        if (idx != null) {
            val original = sorted[idx]
            sorted[idx] = original.copy(endMs = positionMs)
            val rightLabel = nextAutoSectionLabel(sorted)
            val right = SongToneSection(
                label = rightLabel,
                startMs = positionMs,
                endMs = interval.end,
                presetId = newSectionPreset.id,
                presetName = newSectionPreset.name,
                levelOffsetDb = original.levelOffsetDb,
                pan = original.pan,
                muteTail = original.muteTail,
            )
            sorted.add(idx + 1, right)
            sorted.sortBy { it.startMs }
            return copy(sections = sorted, updatedAtEpochMs = now) to right
        }

        // Legacy arrangement with a gap containing positionMs: fill the gap with two contiguous halves.
        val leftLabel = nextAutoSectionLabel(sorted)
        val left = SongToneSection(
            label = leftLabel,
            startMs = interval.start,
            endMs = positionMs,
            presetId = defaultPreset.id,
            presetName = defaultPreset.name,
        )
        sorted.add(left)
        val rightLabel = nextAutoSectionLabel(sorted)
        val right = SongToneSection(
            label = rightLabel,
            startMs = positionMs,
            endMs = interval.end,
            presetId = newSectionPreset.id,
            presetName = newSectionPreset.name,
        )
        sorted.add(right)
        sorted.sortBy { it.startMs }
        return copy(sections = sorted, updatedAtEpochMs = now) to right
    }

    /**
     * Removes the section with [sectionId] and merges its time range into its adjacent section
     * so the timeline remains contiguous. Returns `null` if [sectionId] was not found.
     */
    fun removeSectionAndMerge(sectionId: String): SongToneArrangement? {
        val sorted = sections.sortedBy { it.startMs }.toMutableList()
        val idx = sorted.indexOfFirst { it.id == sectionId }
        if (idx < 0) return null
        val now = System.currentTimeMillis()
        if (sorted.size <= 1) {
            sorted.removeAt(idx)
            return copy(sections = sorted, updatedAtEpochMs = now)
        }
        val removed = sorted.removeAt(idx)
        if (idx > 0) {
            val prev = sorted[idx - 1]
            val mergedEnd = if (removed.endMs > removed.startMs) {
                maxOf(prev.endMs, removed.endMs)
            } else {
                prev.startMs
            }
            sorted[idx - 1] = prev.copy(endMs = mergedEnd)
        } else {
            val first = sorted[0]
            sorted[0] = first.copy(startMs = minOf(first.startMs, removed.startMs))
        }
        return copy(sections = sorted, updatedAtEpochMs = now)
    }

    companion object {
        const val MIN_SPLIT_SECTION_SPAN_MS: Long = 500L

        private data class IntervalMatch(
            val start: Long,
            val end: Long,
            val sectionIndex: Int?,
        )

        fun resolvedRange(
            section: SongToneSection,
            sections: List<SongToneSection>,
            durationMs: Long,
        ): LongRange? {
            val start = section.startMs.coerceAtLeast(0L)
            val end = if (section.endMs > section.startMs) {
                if (durationMs > 0L) minOf(section.endMs, durationMs) else section.endMs
            } else {
                val sorted = sections.sortedBy { it.startMs }
                val idx = sorted.indexOfFirst { it.id == section.id }
                if (idx >= 0 && idx + 1 < sorted.size) {
                    maxOf(start, sorted[idx + 1].startMs)
                } else {
                    maxOf(start, durationMs)
                }
            }
            return if (end > start) start..end else null
        }

        fun sectionForLooping(
            sections: List<SongToneSection>,
            positionMs: Long,
            durationMs: Long,
        ): SongToneSection? {
            if (sections.isEmpty()) return null
            val clamped = positionMs.coerceAtLeast(0L)
            val sorted = sections.sortedBy { it.startMs }
            var best: SongToneSection? = null
            for (sec in sorted) {
                val range = resolvedRange(sec, sorted, durationMs) ?: continue
                if (clamped >= range.first && clamped < range.last) {
                    if (best == null || sec.startMs >= best.startMs) {
                        best = sec
                    }
                }
            }
            if (best != null) return best
            val last = sorted.last()
            if (clamped >= last.startMs) return last
            sorted.lastOrNull { it.startMs <= clamped }?.let { return it }
            return sorted.first()
        }

        private fun enclosingInterval(
            sorted: List<SongToneSection>,
            pos: Long,
            durationMs: Long,
        ): IntervalMatch {
            if (sorted.isEmpty()) return IntervalMatch(0L, durationMs, null)
            var matchedIndex: Int? = null
            var matchedRange: LongRange? = null
            for ((idx, sec) in sorted.withIndex()) {
                val r = resolvedRange(sec, sorted, durationMs) ?: continue
                if (pos >= r.first && pos < r.last) {
                    val prev = matchedIndex
                    if (prev == null || sec.startMs >= sorted[prev].startMs) {
                        matchedIndex = idx
                        matchedRange = r
                    }
                }
            }
            if (matchedIndex != null && matchedRange != null) {
                return IntervalMatch(matchedRange.first, matchedRange.last, matchedIndex)
            }
            var gapStart = 0L
            var gapEnd = durationMs
            for (sec in sorted) {
                val r = resolvedRange(sec, sorted, durationMs) ?: continue
                if (r.last <= pos) gapStart = maxOf(gapStart, r.last)
                if (r.first >= pos) gapEnd = minOf(gapEnd, r.first)
            }
            return IntervalMatch(gapStart, maxOf(gapStart, gapEnd), null)
        }

        fun canSplit(
            sections: List<SongToneSection>,
            positionMs: Long,
            durationMs: Long,
            minSpanMs: Long = MIN_SPLIT_SECTION_SPAN_MS,
        ): Boolean {
            if (minSpanMs <= 0L || durationMs < minSpanMs * 2L) return false
            if (positionMs < minSpanMs || positionMs > durationMs - minSpanMs) return false
            val sorted = sections.sortedBy { it.startMs }
            if (sorted.isEmpty()) return true
            val interval = enclosingInterval(sorted, positionMs, durationMs)
            return (positionMs - interval.start) >= minSpanMs && (interval.end - positionMs) >= minSpanMs
        }

        private fun nextAutoSectionLabel(existing: List<SongToneSection>): String {
            val used = existing.map { it.label.trim() }.toSet()
            var k = 1
            while ("S$k" in used) k++
            return "S$k"
        }
    }
}

// MARK: - Pure Tone Preset Interchange Schema (`miniplayer.tone.preset.v1`)

@Serializable
data class PlayTone3000Ref(
    @SerialName("tone_id") val toneId: String? = null,
    @SerialName("model_id") val modelId: String? = null,
    val name: String? = null,
)

@Serializable
data class PlayToneAssetRef(
    @SerialName("asset_id") val assetId: String? = null,
    @SerialName("file_name") val fileName: String? = null,
    val kind: ToneAssetKind? = null,
    val sha256: String? = null,
    val tone3000: PlayTone3000Ref? = null,
)

@Serializable
data class PlayToneEmbeddedAsset(
    @SerialName("asset_id") val assetId: String? = null,
    @SerialName("file_name") val fileName: String,
    val kind: ToneAssetKind,
    val name: String? = null,
    val author: String? = null,
    val architecture: String? = null,
    val encoding: String? = "base64",
    @SerialName("data_base64") val dataBase64: String,
)

@Serializable
data class PlayToneLocalizedText(
    val zh: String? = null,
    val en: String? = null,
    val ja: String? = null,
)

@Serializable
data class PlayToneIOHint(
    @SerialName("interface_dbu") val interfaceDbu: Float? = null,
    @SerialName("calibrate_to_model") val calibrateToModel: Boolean? = null,
    @SerialName("input_gain_db") val inputGainDb: Float? = null,
)

@Serializable
data class PlayToneGatePayload(
    val enabled: Boolean? = null,
    @SerialName("threshold_db") val thresholdDb: Float? = null,
    @SerialName("release_ms") val releaseMs: Float? = null,
)

@Serializable
data class PlayToneDrivePayload(
    val enabled: Boolean? = null,
    val mode: String? = null,
    val amount: Float? = null,
    val tone: Float? = null,
    @SerialName("level_db") val levelDb: Float? = null,
    @SerialName("pedal_nam_input_db") val pedalNamInputDb: Float? = null,
    @SerialName("pedal_nam_mix") val pedalNamMix: Float? = null,
    @SerialName("pedal_nam_tone") val pedalNamTone: Float? = null,
    @SerialName("pedal_asset") val pedalAsset: PlayToneAssetRef? = null,
)

@Serializable
data class PlayToneAmpPayload(
    val enabled: Boolean? = null,
    @SerialName("input_trim_db") val inputTrimDb: Float? = null,
    @SerialName("output_db") val outputDb: Float? = null,
    @SerialName("slim_ratio") val slimRatio: Float? = null,
    val asset: PlayToneAssetRef? = null,
)

@Serializable
data class PlayToneCabPayload(
    val enabled: Boolean? = null,
    @SerialName("hpf_hz") val hpfHz: Float? = null,
    @SerialName("lpf_hz") val lpfHz: Float? = null,
    @SerialName("steep_lpf_48db") val steepLpf48Db: Boolean? = null,
    @SerialName("level_db") val levelDb: Float? = null,
    val asset: PlayToneAssetRef? = null,
)

@Serializable
data class PlayToneEQPayload(
    val enabled: Boolean? = null,
    @SerialName("bass_db") val bassDb: Float? = null,
    @SerialName("mid_db") val midDb: Float? = null,
    @SerialName("treble_db") val trebleDb: Float? = null,
    @SerialName("presence_db") val presenceDb: Float? = null,
)

@Serializable
data class PlayToneCompPayload(
    val enabled: Boolean? = null,
    @SerialName("threshold_db") val thresholdDb: Float? = null,
    val ratio: Float? = null,
)

@Serializable
data class PlayToneDelayPayload(
    val enabled: Boolean? = null,
    @SerialName("ping_pong") val pingPong: Boolean? = null,
    @SerialName("sync_bpm") val syncBpm: Boolean? = null,
    val subdivision: String? = null,
    @SerialName("time_ms") val timeMs: Float? = null,
    val feedback: Float? = null,
    @SerialName("tone_hz") val toneHz: Float? = null,
    val mix: Float? = null,
)

@Serializable
data class PlayToneReverbPayload(
    val enabled: Boolean? = null,
    val decay: Float? = null,
    val damping: Float? = null,
    val mix: Float? = null,
)

@Serializable
data class PlayToneSpacePayload(
    val enabled: Boolean? = null,
    val delay: PlayToneDelayPayload? = null,
    val reverb: PlayToneReverbPayload? = null,
)

@Serializable
data class PlayToneChainPayload(
    val gate: PlayToneGatePayload? = null,
    val drive: PlayToneDrivePayload? = null,
    val amp: PlayToneAmpPayload? = null,
    val cab: PlayToneCabPayload? = null,
    val eq: PlayToneEQPayload? = null,
    val comp: PlayToneCompPayload? = null,
    val space: PlayToneSpacePayload? = null,
)

@Serializable
data class PlayTonePresetPayload(
    val id: String? = null,
    val name: String = "Imported Tone",
    val category: String? = null,
    val description: PlayToneLocalizedText? = null,
    @SerialName("io_hint") val ioHint: PlayToneIOHint? = null,
    val chain: PlayToneChainPayload = PlayToneChainPayload(),
)

@Serializable
data class PlayTonePresetDocument(
    val schema: String = SCHEMA_V1,
    @SerialName("exported_at") val exportedAt: String? = Iso8601EpochMsSerializer.format(System.currentTimeMillis()),
    @SerialName("source_app") val sourceApp: String? = "Play-Android/1.4.6",
    val presets: List<PlayTonePresetPayload>,
    @SerialName("embedded_assets") val embeddedAssets: List<PlayToneEmbeddedAsset>? = null,
) {
    companion object {
        const val SCHEMA_V1 = "miniplayer.tone.preset.v1"
    }
}

@Serializable
data class PlayToneArrangementDocument(
    val schema: String = SCHEMA_V1,
    @SerialName("exported_at") val exportedAt: String? = Iso8601EpochMsSerializer.format(System.currentTimeMillis()),
    @SerialName("source_app") val sourceApp: String? = "Play-Android/1.4.6",
    val arrangements: List<SongToneArrangement>,
) {
    companion object {
        const val SCHEMA_V1 = "miniplayer.tone.arrangement.v1"
    }
}

enum class PlayToneImportConflictPolicy {
    OVERWRITE_CUSTOM,
    KEEP_BOTH,
}

data class PlayToneImportReport(
    val importedPresets: List<TonePreset>,
    val importedAssetsCount: Int,
    val unresolvedTone3000Refs: List<PlayTone3000Ref>,
)

data class PlayArrangementImportReport(
    val importedArrangements: List<SongToneArrangement>,
    val unmatchedTrackTitles: List<String>,
)

/** Lightweight pure-JVM track descriptor used for cross-device arrangement matching (Amendment A5). */
data class ToneTrackDescriptor(
    val id: String,
    val title: String,
    val artist: String,
) {
    companion object {
        fun fromMediaItem(item: MediaItem): ToneTrackDescriptor = ToneTrackDescriptor(
            id = item.itemId.toString(),
            title = item.title,
            artist = item.artist,
        )
    }
}

sealed class ToneInterchangeException(message: String) : Exception(message) {
    class UnsupportedSchema(val schema: String) : ToneInterchangeException("Unsupported schema: $schema")
    class EmptyPayload : ToneInterchangeException("File contains no presets or arrangements.")
    class InvalidEmbeddedAsset(val detail: String) : ToneInterchangeException("Invalid embedded asset: $detail")
}

object ToneInterchange {
    const val MAX_FILE_BYTES: Int = 64 * 1024 * 1024
    private const val MAX_EMBEDDED_ASSET_BYTES: Int = 64 * 1024 * 1024
    private const val MAX_EMBEDDED_ASSET_COUNT: Int = 16
    private const val MAX_CUMULATIVE_EMBEDDED_BYTES: Int = 64 * 1024 * 1024

    internal val json: Json = Json {
        prettyPrint = true
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = false
    }

    // MARK: - Preset Export (Pure Tone Only)

    fun makePresetDocument(
        presets: List<TonePreset>,
        store: TonePresetStore,
        embedCustomAssets: Boolean = false,
        sourceApp: String = "Play-Android/1.4.6",
    ): PlayTonePresetDocument {
        val embeddedMap = LinkedHashMap<String, PlayToneEmbeddedAsset>()

        fun assetRef(assetId: String?): PlayToneAssetRef? {
            if (assetId.isNullOrBlank()) return null
            val desc = store.asset(assetId) ?: return PlayToneAssetRef(assetId = assetId)
            var fileName: String? = null
            var t3k: PlayTone3000Ref? = null
            when (val src = desc.source) {
                is ToneAssetSource.Bundled -> {
                    fileName = src.relativePath.substringAfterLast('/')
                }
                is ToneAssetSource.Cached -> {
                    fileName = src.fileName
                    if (src.toneId != null || src.modelId != null) {
                        t3k = PlayTone3000Ref(toneId = src.toneId, modelId = src.modelId, name = desc.name)
                    }
                }
                is ToneAssetSource.Imported -> {
                    fileName = src.fileName
                }
            }

            var shaHex: String? = null
            if (desc.source !is ToneAssetSource.Bundled) {
                val diskFile = store.resolveCustomFile(desc)
                val data = diskFile?.takeIf { it.isFile && it.length() <= MAX_EMBEDDED_ASSET_BYTES }?.let {
                    runCatching { it.readBytes() }.getOrNull()
                }
                if (data != null) {
                    shaHex = sha256Hex(data)
                    if (embedCustomAssets && desc.id !in embeddedMap) {
                        embeddedMap[desc.id] = PlayToneEmbeddedAsset(
                            assetId = desc.id,
                            fileName = fileName ?: "${desc.id}.${if (desc.kind == ToneAssetKind.IR) "wav" else "nam"}",
                            kind = desc.kind,
                            name = desc.name,
                            author = desc.author,
                            architecture = desc.architecture,
                            encoding = "base64",
                            dataBase64 = Base64.getEncoder().encodeToString(data),
                        )
                    }
                }
            }

            return PlayToneAssetRef(
                assetId = desc.id,
                fileName = fileName,
                kind = desc.kind,
                sha256 = shaHex,
                tone3000 = t3k,
            )
        }

        val io = store.ioSettings
        val payloads = presets.map { p ->
            val descObj = if (p.descriptionZh.isEmpty() && p.descriptionEn.isEmpty() && p.descriptionJa.isEmpty()) {
                null
            } else {
                PlayToneLocalizedText(
                    zh = p.descriptionZh.nonBlankOrNull(),
                    en = p.descriptionEn.nonBlankOrNull(),
                    ja = p.descriptionJa.nonBlankOrNull(),
                )
            }
            val chain = PlayToneChainPayload(
                gate = PlayToneGatePayload(
                    enabled = p.gateEnabled,
                    thresholdDb = p.gateThresholdDb,
                    releaseMs = p.gateReleaseMs,
                ),
                drive = PlayToneDrivePayload(
                    enabled = p.driveEnabled,
                    mode = encodeDriveMode(p.driveMode),
                    amount = p.driveAmount,
                    tone = p.driveTone,
                    levelDb = p.driveLevelDb,
                    pedalNamInputDb = p.pedalNamInputDb,
                    pedalNamMix = p.pedalNamMix,
                    pedalNamTone = p.pedalNamTone,
                    pedalAsset = assetRef(p.pedalNamAssetId),
                ),
                amp = PlayToneAmpPayload(
                    enabled = p.ampEnabled,
                    inputTrimDb = p.ampInputTrimDb,
                    outputDb = p.ampOutputDb,
                    slimRatio = p.ampSlimRatio,
                    asset = assetRef(p.ampNamAssetId),
                ),
                cab = PlayToneCabPayload(
                    enabled = p.cabEnabled,
                    hpfHz = p.cabHpfHz,
                    lpfHz = p.cabLpfHz,
                    steepLpf48Db = p.cabSteepLpf,
                    levelDb = p.cabLevelDb,
                    asset = assetRef(p.cabIrAssetId),
                ),
                eq = PlayToneEQPayload(
                    enabled = p.eqEnabled,
                    bassDb = p.eqBassDb,
                    midDb = p.eqMidDb,
                    trebleDb = p.eqTrebleDb,
                    presenceDb = p.eqPresenceDb,
                ),
                comp = PlayToneCompPayload(
                    enabled = p.compEnabled,
                    thresholdDb = p.compThresholdDb,
                    ratio = p.compRatio,
                ),
                space = PlayToneSpacePayload(
                    enabled = p.spaceEnabled,
                    delay = PlayToneDelayPayload(
                        enabled = p.delayEnabled,
                        pingPong = p.delayPingPong,
                        syncBpm = p.delaySyncBpm,
                        subdivision = encodeSubdivision(p.delaySubdivision),
                        timeMs = p.delayTimeMs,
                        feedback = p.delayFeedback,
                        toneHz = p.delayToneHz,
                        mix = p.delayMix,
                    ),
                    reverb = PlayToneReverbPayload(
                        enabled = p.reverbEnabled,
                        decay = p.reverbDecay,
                        damping = p.reverbDamping,
                        mix = p.reverbMix,
                    ),
                ),
            )

            PlayTonePresetPayload(
                id = parseValidUuidOrNull(p.id) ?: UUID.randomUUID().toString().uppercase(Locale.ROOT),
                name = p.name,
                category = encodeCategory(p.category),
                description = descObj,
                ioHint = PlayToneIOHint(
                    interfaceDbu = io.interfaceDbu,
                    calibrateToModel = io.calibrateToModel,
                    inputGainDb = io.inputGainDb,
                ),
                chain = chain,
            )
        }

        val embeddedList = embeddedMap.values.sortedBy { it.assetId.orEmpty() }
        return PlayTonePresetDocument(
            schema = PlayTonePresetDocument.SCHEMA_V1,
            exportedAt = Iso8601EpochMsSerializer.format(System.currentTimeMillis()),
            sourceApp = sourceApp,
            presets = payloads,
            embeddedAssets = embeddedList.ifEmpty { null },
        )
    }

    fun exportPresetsJson(
        presets: List<TonePreset>,
        store: TonePresetStore,
        embedCustomAssets: Boolean = false,
        sourceApp: String = "Play-Android/1.4.6",
    ): ByteArray {
        val doc = makePresetDocument(
            presets = presets,
            store = store,
            embedCustomAssets = embedCustomAssets,
            sourceApp = sourceApp,
        )
        return json.encodeToString(doc).toByteArray(Charsets.UTF_8)
    }

    // MARK: - Preset Import (4-Tier AssetRef Resolution, Atomic Upfront Validation)

    fun importPresetsJson(
        data: ByteArray,
        store: TonePresetStore,
        conflictPolicy: PlayToneImportConflictPolicy = PlayToneImportConflictPolicy.KEEP_BOTH,
        bundledAssetBytesResolver: ((String) -> ByteArray?)? = null,
    ): PlayToneImportReport {
        if (data.size > MAX_FILE_BYTES) {
            throw ToneInterchangeException.InvalidEmbeddedAsset("File exceeds 64 MB ceiling")
        }
        val doc = json.decodeFromString<PlayTonePresetDocument>(data.toString(Charsets.UTF_8))
        if (doc.schema != PlayTonePresetDocument.SCHEMA_V1) {
            throw ToneInterchangeException.UnsupportedSchema(doc.schema)
        }
        if (doc.presets.isEmpty()) {
            throw ToneInterchangeException.EmptyPayload()
        }

        // Atomic upfront validation of ALL embedded assets before touching disk.
        val rawEmbedded = doc.embeddedAssets.orEmpty()
        if (rawEmbedded.size > MAX_EMBEDDED_ASSET_COUNT) {
            throw ToneInterchangeException.InvalidEmbeddedAsset(
                "Too many embedded assets (max $MAX_EMBEDDED_ASSET_COUNT)",
            )
        }
        val validated = ArrayList<Pair<PlayToneEmbeddedAsset, ByteArray>>(rawEmbedded.size)
        var cumulativeBytes = 0L
        val maxBase64Chars = (MAX_EMBEDDED_ASSET_BYTES.toLong() * 4L) / 3L + 128L

        for (emb in rawEmbedded) {
            val enc = (emb.encoding ?: "base64").lowercase(Locale.ROOT)
            if (enc != "base64") {
                throw ToneInterchangeException.InvalidEmbeddedAsset("Unsupported encoding: $enc")
            }
            if (emb.dataBase64.length > maxBase64Chars) {
                throw ToneInterchangeException.InvalidEmbeddedAsset("Embedded asset too large: ${emb.fileName}")
            }
            val cleanedB64 = emb.dataBase64.filterNot { it.isWhitespace() }
            val raw = runCatching { Base64.getDecoder().decode(cleanedB64) }.getOrNull()
                ?: throw ToneInterchangeException.InvalidEmbeddedAsset("Bad base64 payload for ${emb.fileName}")
            if (raw.isEmpty() || raw.size > MAX_EMBEDDED_ASSET_BYTES) {
                throw ToneInterchangeException.InvalidEmbeddedAsset("Invalid size for ${emb.fileName}")
            }
            cumulativeBytes += raw.size
            if (cumulativeBytes > MAX_CUMULATIVE_EMBEDDED_BYTES) {
                throw ToneInterchangeException.InvalidEmbeddedAsset("Total embedded assets exceed 64 MB limit")
            }
            if (emb.kind == ToneAssetKind.IR) {
                if (!isValidWavHeader(raw)) {
                    throw ToneInterchangeException.InvalidEmbeddedAsset("Not a RIFF WAVE file: ${emb.fileName}")
                }
            } else {
                if (!isValidNamJsonHeader(raw)) {
                    throw ToneInterchangeException.InvalidEmbeddedAsset("Not a valid NAM JSON: ${emb.fileName}")
                }
            }
            validated.add(emb to raw)
        }

        val importedByOldId = HashMap<String, String>()
        val importedByFile = HashMap<String, String>()
        var importedAssetsCount = 0

        for ((emb, raw) in validated) {
            val baseStem = emb.fileName.substringAfterLast('/').substringBeforeLast('.')
            val desc = store.saveAssetData(
                data = raw,
                suggestedFileName = emb.fileName,
                name = emb.name.nonBlankOrNull() ?: baseStem,
                author = emb.author.nonBlankOrNull() ?: "PlayTone Import",
                kind = emb.kind,
                architecture = emb.architecture.nonBlankOrNull()
                    ?: if (emb.kind == ToneAssetKind.IR) "IR WAV" else "NAM",
            )
            importedAssetsCount++
            emb.assetId.nonBlankOrNull()?.let { importedByOldId[it] = desc.id }
            importedByFile[emb.fileName.substringAfterLast('/').lowercase(Locale.ROOT)] = desc.id
        }

        val allLocal = store.allAssets
        var shaLookup: Map<String, String>? = null
        val unresolvedT3k = ArrayList<PlayTone3000Ref>()

        fun resolveAssetRef(ref: PlayToneAssetRef?): String? {
            if (ref == null) return null
            // Tier 1: Exact asset_id match (built-in, custom, legacy migrated, or newly embedded)
            ref.assetId.nonBlankOrNull()?.let { aid ->
                if (store.asset(aid) != null) return aid
                TonePackCatalog.migratedLegacyAssetId(aid)?.let { mapped ->
                    if (store.asset(mapped) != null) return mapped
                }
                importedByOldId[aid]?.let { return it }
            }
            // Tier 2a: file_name case-insensitive match
            ref.fileName.nonBlankOrNull()?.let { fn ->
                val base = fn.substringAfterLast('/').lowercase(Locale.ROOT)
                allLocal.firstOrNull { assetFileName(it).lowercase(Locale.ROOT) == base }?.let { return it.id }
                importedByFile[base]?.let { return it }
            }
            // Tier 2b: SHA-256 content match
            ref.sha256.nonBlankOrNull()?.lowercase(Locale.ROOT)?.let { wantSha ->
                val lookup = shaLookup ?: buildMap {
                    for (a in allLocal) {
                        val bytes = when (val src = a.source) {
                            is ToneAssetSource.Bundled -> bundledAssetBytesResolver?.invoke(src.relativePath)
                            is ToneAssetSource.Cached, is ToneAssetSource.Imported ->
                                store.resolveCustomFile(a)?.takeIf { it.isFile }?.let { runCatching { it.readBytes() }.getOrNull() }
                        }
                        if (bytes != null) {
                            put(sha256Hex(bytes), a.id)
                        }
                    }
                }.also { shaLookup = it }
                lookup[wantSha]?.let { return it }
            }
            // Tier 4: Preserve TONE3000 reference for deferred download
            val t3k = ref.tone3000
            if (t3k != null && (t3k.toneId != null || t3k.modelId != null)) {
                unresolvedT3k.add(t3k)
            }
            return null
        }

        val imported = ArrayList<TonePreset>(doc.presets.size)
        for (entry in doc.presets) {
            val parsedUuid = parseValidUuidOrNull(entry.id)
            val finalId = if (parsedUuid != null) {
                if (TonePackCatalog.isAnyKnownBuiltInPresetId(parsedUuid)) {
                    UUID.randomUUID().toString().uppercase(Locale.ROOT)
                } else {
                    val existing = store.preset(parsedUuid)
                    if (existing != null && (existing.isBuiltIn || conflictPolicy == PlayToneImportConflictPolicy.KEEP_BOTH)) {
                        UUID.randomUUID().toString().uppercase(Locale.ROOT)
                    } else {
                        parsedUuid
                    }
                }
            } else {
                UUID.randomUUID().toString().uppercase(Locale.ROOT)
            }

            val c = entry.chain
            val preset = TonePreset(
                id = finalId,
                name = entry.name.nonBlankOrNull() ?: "Imported Tone",
                category = decodeCategory(entry.category),
                isBuiltIn = false,
                updatedAtEpochMs = System.currentTimeMillis(),
                descriptionZh = entry.description?.zh.orEmpty(),
                descriptionEn = entry.description?.en.orEmpty(),
                descriptionJa = entry.description?.ja.orEmpty(),
                gateEnabled = c.gate?.enabled ?: true,
                gateThresholdDb = clampFloat(c.gate?.thresholdDb ?: -52f, -80f, -20f),
                gateReleaseMs = clampFloat(c.gate?.releaseMs ?: 90f, 20f, 400f),
                driveEnabled = c.drive?.enabled ?: false,
                driveMode = decodeDriveMode(c.drive?.mode),
                driveAmount = clampFloat(c.drive?.amount ?: 0.45f, 0f, 1f),
                driveTone = clampFloat(c.drive?.tone ?: 0.55f, 0f, 1f),
                driveLevelDb = clampFloat(c.drive?.levelDb ?: 0f, -12f, 12f),
                pedalNamAssetId = resolveAssetRef(c.drive?.pedalAsset),
                pedalNamInputDb = clampFloat(c.drive?.pedalNamInputDb ?: 0f, -18f, 18f),
                pedalNamMix = clampFloat(c.drive?.pedalNamMix ?: 1.0f, 0f, 1f),
                pedalNamTone = clampFloat(c.drive?.pedalNamTone ?: 0.5f, 0f, 1f),
                ampEnabled = c.amp?.enabled ?: true,
                ampNamAssetId = resolveAssetRef(c.amp?.asset),
                ampInputTrimDb = clampFloat(c.amp?.inputTrimDb ?: 0f, -24f, 24f),
                ampOutputDb = clampFloat(c.amp?.outputDb ?: 0f, -24f, 24f),
                ampSlimRatio = clampFloat(c.amp?.slimRatio ?: 1.0f, 0.25f, 1.0f),
                cabEnabled = c.cab?.enabled ?: true,
                cabIrAssetId = resolveAssetRef(c.cab?.asset),
                cabHpfHz = clampFloat(c.cab?.hpfHz ?: 85f, 20f, 250f),
                cabLpfHz = clampFloat(c.cab?.lpfHz ?: 8500f, 3000f, 16000f),
                cabSteepLpf = c.cab?.steepLpf48Db ?: false,
                cabLevelDb = clampFloat(c.cab?.levelDb ?: 0f, -12f, 12f),
                eqEnabled = c.eq?.enabled ?: true,
                eqBassDb = clampFloat(c.eq?.bassDb ?: 0f, -12f, 12f),
                eqMidDb = clampFloat(c.eq?.midDb ?: 0f, -12f, 12f),
                eqTrebleDb = clampFloat(c.eq?.trebleDb ?: 0f, -12f, 12f),
                eqPresenceDb = clampFloat(c.eq?.presenceDb ?: 0f, -12f, 12f),
                compEnabled = c.comp?.enabled ?: false,
                compThresholdDb = clampFloat(c.comp?.thresholdDb ?: -18f, -36f, 0f),
                compRatio = clampFloat(c.comp?.ratio ?: 3.0f, 1.0f, 10.0f),
                spaceEnabled = c.space?.enabled ?: true,
                delayEnabled = c.space?.delay?.enabled ?: false,
                delayPingPong = c.space?.delay?.pingPong ?: true,
                delaySyncBpm = c.space?.delay?.syncBpm ?: true,
                delaySubdivision = decodeSubdivision(c.space?.delay?.subdivision),
                delayTimeMs = clampFloat(c.space?.delay?.timeMs ?: 240f, 40f, 1000f),
                delayFeedback = clampFloat(c.space?.delay?.feedback ?: 0.25f, 0f, 0.85f),
                delayToneHz = clampFloat(c.space?.delay?.toneHz ?: 4000f, 1200f, 10000f),
                delayMix = clampFloat(c.space?.delay?.mix ?: 0.14f, 0f, 0.80f),
                reverbEnabled = c.space?.reverb?.enabled ?: true,
                reverbDecay = clampFloat(c.space?.reverb?.decay ?: 0.50f, 0.1f, 0.92f),
                reverbDamping = clampFloat(c.space?.reverb?.damping ?: 0.45f, 0.05f, 0.95f),
                reverbMix = clampFloat(c.space?.reverb?.mix ?: 0.16f, 0f, 0.80f),
            )
            store.savePreset(preset, select = false)
            imported.add(preset)
        }

        return PlayToneImportReport(
            importedPresets = imported,
            importedAssetsCount = importedAssetsCount,
            unresolvedTone3000Refs = unresolvedT3k,
        )
    }

    // MARK: - Song Arrangement Export / Import (`.playarr`)

    fun exportArrangementsJson(
        arrangements: List<SongToneArrangement>,
        sourceApp: String = "Play-Android/1.4.6",
    ): ByteArray {
        val sanitized = arrangements.map { it.sanitized() }
        val doc = PlayToneArrangementDocument(
            schema = PlayToneArrangementDocument.SCHEMA_V1,
            exportedAt = Iso8601EpochMsSerializer.format(System.currentTimeMillis()),
            sourceApp = sourceApp,
            arrangements = sanitized,
        )
        return json.encodeToString(doc).toByteArray(Charsets.UTF_8)
    }

    fun importArrangementsJsonFromMediaItems(
        data: ByteArray,
        store: TonePresetStore,
        tracks: List<MediaItem>,
        targetTrackId: String? = null,
        forceTargetTrack: Boolean = false,
    ): PlayArrangementImportReport = importArrangementsJson(
        data = data,
        store = store,
        tracks = tracks.map(ToneTrackDescriptor::fromMediaItem),
        targetTrackId = targetTrackId,
        forceTargetTrack = forceTargetTrack,
    )

    fun importArrangementsJson(
        data: ByteArray,
        store: TonePresetStore,
        tracks: List<ToneTrackDescriptor>,
        targetTrackId: String? = null,
        forceTargetTrack: Boolean = false,
    ): PlayArrangementImportReport {
        if (data.size > MAX_FILE_BYTES) {
            throw ToneInterchangeException.InvalidEmbeddedAsset("File exceeds 64 MB ceiling")
        }
        val doc = json.decodeFromString<PlayToneArrangementDocument>(data.toString(Charsets.UTF_8))
        if (doc.schema != PlayToneArrangementDocument.SCHEMA_V1) {
            throw ToneInterchangeException.UnsupportedSchema(doc.schema)
        }
        if (doc.arrangements.isEmpty()) {
            throw ToneInterchangeException.EmptyPayload()
        }

        val currentPresets = store.presets
        val singleEntry = doc.arrangements.size == 1
        val imported = ArrayList<SongToneArrangement>(doc.arrangements.size)
        val unmatched = ArrayList<String>()

        for (rawArr in doc.arrangements) {
            var arr = rawArr.sanitized()
            val forced = targetTrackId.nonBlankOrNull()
            val matchedTrack: ToneTrackDescriptor? = when {
                forceTargetTrack && singleEntry && forced != null ->
                    tracks.firstOrNull { it.id == forced }
                arr.trackId.isNotEmpty() && tracks.any { it.id == arr.trackId } ->
                    tracks.firstOrNull { it.id == arr.trackId }
                else ->
                    matchTrackByMetadata(arr.trackTitle, arr.trackArtist, tracks)
                        ?: if (singleEntry && forced != null) tracks.firstOrNull { it.id == forced } else null
            }

            arr = if (matchedTrack != null) {
                arr.copy(
                    trackId = matchedTrack.id,
                    trackTitle = arr.trackTitle.ifEmpty { matchedTrack.title },
                    trackArtist = arr.trackArtist.ifEmpty { matchedTrack.artist },
                )
            } else if (forceTargetTrack && singleEntry && forced != null) {
                arr.copy(trackId = forced)
            } else {
                if (arr.trackTitle.isNotEmpty()) unmatched.add(arr.trackTitle)
                if (arr.trackId.isEmpty()) {
                    val slug = ToneStableHash.fnv1a64Hex(
                        "${arr.trackTitle.lowercase(Locale.ROOT)}|${arr.trackArtist.lowercase(Locale.ROOT)}",
                    )
                    arr.copy(trackId = "unmatched_$slug")
                } else {
                    arr
                }
            }

            // Link section presetIds strictly by the section's own ID/name (NEVER fall back to defaultPreset).
            val linkedSections = arr.sections.map { sec ->
                val byId = sec.presetId?.let { pid ->
                    val norm = TonePackCatalog.canonicalUuid(pid)
                    val resolved = TonePackCatalog.migratedLegacyPresetId(norm) ?: norm
                    currentPresets.firstOrNull { TonePackCatalog.canonicalUuid(it.id) == resolved }
                }
                if (byId != null) {
                    sec.copy(presetId = byId.id, presetName = sec.presetName.ifEmpty { byId.name })
                } else {
                    val wantName = sec.presetName.trim().lowercase(Locale.ROOT)
                    val byName = if (wantName.isNotEmpty()) {
                        currentPresets.firstOrNull { it.name.trim().lowercase(Locale.ROOT) == wantName }
                    } else {
                        null
                    }
                    if (byName != null) {
                        sec.copy(presetId = byName.id)
                    } else {
                        sec.copy(presetId = null)
                    }
                }
            }.sortedBy { it.startMs }

            val defResolved = arr.resolvePreset(null, currentPresets)
            arr = arr.copy(
                defaultPresetId = defResolved?.id ?: arr.defaultPresetId,
                defaultPresetName = defResolved?.name ?: arr.defaultPresetName,
                sections = linkedSections,
                updatedAtEpochMs = System.currentTimeMillis(),
            )
            store.saveArrangement(arr)
            imported.add(arr)
        }

        return PlayArrangementImportReport(
            importedArrangements = imported,
            unmatchedTrackTitles = unmatched,
        )
    }

    /** Auto-detects whether raw JSON data is a `.playtone` or `.playarr` document. */
    fun detectSchema(data: ByteArray): String? = runCatching {
        val el: JsonElement = json.parseToJsonElement(data.toString(Charsets.UTF_8))
        (el as? JsonObject)?.get("schema")?.let { (it as? JsonPrimitive)?.contentOrNull }
    }.getOrNull()

    // MARK: - Helpers

    private fun matchTrackByMetadata(
        title: String,
        artist: String,
        tracks: List<ToneTrackDescriptor>,
    ): ToneTrackDescriptor? {
        val normTitle = normalizeKey(title)
        if (normTitle.isEmpty()) return null
        val normArtist = normalizeKey(artist)
        if (normArtist.isNotEmpty()) {
            tracks.firstOrNull {
                normalizeKey(it.title) == normTitle && normalizeKey(it.artist) == normArtist
            }?.let { return it }
        }
        return tracks.firstOrNull { normalizeKey(it.title) == normTitle }
    }

    private fun normalizeKey(s: String): String = s.trim().lowercase(Locale.ROOT)

    private fun assetFileName(asset: ToneAssetDescriptor): String = when (val src = asset.source) {
        is ToneAssetSource.Bundled -> src.relativePath.substringAfterLast('/')
        is ToneAssetSource.Cached -> src.fileName
        is ToneAssetSource.Imported -> src.fileName
    }

    internal fun sha256Hex(data: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(data)
        val sb = StringBuilder(digest.size * 2)
        for (b in digest) {
            val v = b.toInt() and 0xff
            sb.append(HEX_CHARS[v ushr 4])
            sb.append(HEX_CHARS[v and 0x0f])
        }
        return sb.toString()
    }

    private val HEX_CHARS = "0123456789abcdef".toCharArray()

    internal fun isValidWavHeader(data: ByteArray): Boolean {
        if (data.size < 12) return false
        return data[0] == 0x52.toByte() && data[1] == 0x49.toByte() &&
            data[2] == 0x46.toByte() && data[3] == 0x46.toByte() && // RIFF
            data[8] == 0x57.toByte() && data[9] == 0x41.toByte() &&
            data[10] == 0x56.toByte() && data[11] == 0x45.toByte() // WAVE
    }

    internal fun isValidNamJsonHeader(data: ByteArray): Boolean = runCatching {
        val obj = json.parseToJsonElement(data.toString(Charsets.UTF_8)) as? JsonObject ?: return false
        val arch = obj["architecture"] as? JsonPrimitive
        val cfg = obj["config"] as? JsonObject
        arch != null && arch.isString && !arch.content.isBlank() && cfg != null
    }.getOrDefault(false)

    private fun clampFloat(v: Float, lo: Float, hi: Float): Float =
        if (v.isFinite()) v.coerceIn(lo, hi) else lo

    private fun encodeDriveMode(m: ToneDriveMode): String = when (m) {
        ToneDriveMode.BUILT_IN_TS808 -> "built_in_ts808"
        ToneDriveMode.BUILT_IN_BD2 -> "built_in_bd2"
        ToneDriveMode.BUILT_IN_RAT -> "built_in_rat"
        ToneDriveMode.BUILT_IN_CLEAN_BOOST -> "built_in_clean_boost"
        ToneDriveMode.PEDAL_NAM -> "pedal_nam"
    }

    private fun decodeDriveMode(raw: String?): ToneDriveMode = when (raw?.trim()?.lowercase(Locale.ROOT)) {
        "pedal_nam", "pedalnam" -> ToneDriveMode.PEDAL_NAM
        "built_in_bd2", "builtinbd2", "bd2", "bd-2" -> ToneDriveMode.BUILT_IN_BD2
        "built_in_rat", "builtinrat", "rat" -> ToneDriveMode.BUILT_IN_RAT
        "built_in_clean_boost", "builtincleanboost", "clean_boost" -> ToneDriveMode.BUILT_IN_CLEAN_BOOST
        else -> ToneDriveMode.BUILT_IN_TS808
    }

    private fun encodeCategory(c: TonePresetCategory): String = when (c) {
        TonePresetCategory.JROCK -> "jrock"
        TonePresetCategory.BLUES -> "blues"
        TonePresetCategory.CLEAN -> "clean"
        TonePresetCategory.HIGH_GAIN -> "high_gain"
        TonePresetCategory.CUSTOM -> "custom"
    }

    private fun decodeCategory(raw: String?): TonePresetCategory = when (raw?.trim()?.lowercase(Locale.ROOT)) {
        "jrock", "j-rock" -> TonePresetCategory.JROCK
        "blues" -> TonePresetCategory.BLUES
        "clean" -> TonePresetCategory.CLEAN
        "high_gain", "highgain" -> TonePresetCategory.HIGH_GAIN
        else -> TonePresetCategory.CUSTOM
    }

    private fun encodeSubdivision(s: DelaySubdivision): String = when (s) {
        DelaySubdivision.QUARTER -> "quarter"
        DelaySubdivision.EIGHTH -> "eighth"
        DelaySubdivision.DOTTED_EIGHTH -> "dotted_eighth"
    }

    private fun decodeSubdivision(raw: String?): DelaySubdivision = when (raw?.trim()?.lowercase(Locale.ROOT)) {
        "quarter", "1/4" -> DelaySubdivision.QUARTER
        "eighth", "1/8" -> DelaySubdivision.EIGHTH
        else -> DelaySubdivision.DOTTED_EIGHTH
    }
}

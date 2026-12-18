package com.miniplayer.app.core.tone

import java.io.File
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

@Serializable
data class ToneStoreSnapshot(
    val version: Int = CURRENT_VERSION,
    val presets: List<TonePreset> = TonePackCatalog.builtInPresets,
    val customAssets: List<ToneAssetDescriptor> = emptyList(),
    val ioSettings: ToneIOSettings = ToneIOSettings(
        ioMigrationVersion = ToneIOSettings.CURRENT_IO_MIGRATION_VERSION,
    ),
    val selectedPresetId: String? = TonePackCatalog.PRESET_JROCK_ID,
    val arrangementsByTrackId: Map<String, SongToneArrangement> = emptyMap(),
) {
    companion object {
        const val CURRENT_VERSION = 6
    }
}

/**
 * Pure-JVM thread-safe JSON store for guitar [TonePreset]s, custom/downloaded
 * [ToneAssetDescriptor]s (`.nam` & `.wav` IR cache), [ToneIOSettings], and per-song
 * [SongToneArrangement]s under `filesDir/tone/`.
 *
 * Enforces strict read-only protection on all 10 built-in presets (rejecting in-place save,
 * rename, or delete even if `isBuiltIn` is spoofed to `false`).
 */
class TonePresetStore(
    private val file: File?,
    val cacheRootDir: File,
) {
    private val lock = ReentrantLock()
    private val saveExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "miniplayer-tone-save").apply { isDaemon = true }
    }
    private var state: ToneStoreSnapshot

    private val json: Json = Json {
        prettyPrint = true
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = false
    }

    init {
        File(cacheRootDir, "nam").mkdirs()
        File(cacheRootDir, "ir").mkdirs()
        File(cacheRootDir, "img").mkdirs()

        val loaded = file?.takeIf { it.isFile }?.let { f ->
            runCatching { json.decodeFromString<ToneStoreSnapshot>(f.readText(Charsets.UTF_8)) }.getOrNull()
        }

        if (loaded != null) {
            // v1.4.x (v6): built-in presets are strictly read-only and always sourced from
            // TonePackCatalog.builtInPresets. Custom presets are retained with retired v1-v5
            // asset IDs remapped to their pure NAM A2 / IR successors.
            val rawCustom = loaded.presets.filter {
                !it.isBuiltIn && !TonePackCatalog.isAnyKnownBuiltInPresetId(it.id)
            }
            val (remappedCustom, assetsRemapped) = remapLegacyAssetIds(rawCustom)
            val canonicalPresets = TonePackCatalog.builtInPresets + remappedCustom
            var needsPersist = loaded.version < ToneStoreSnapshot.CURRENT_VERSION ||
                assetsRemapped ||
                loaded.presets != canonicalPresets

            val validIds = canonicalPresets.map { TonePackCatalog.canonicalUuid(it.id) }.toSet()
            var nextSelectedId = loaded.selectedPresetId?.let(TonePackCatalog::canonicalUuid)
            if (nextSelectedId != null) {
                val mapped = TonePackCatalog.migratedLegacyPresetId(nextSelectedId)
                if (mapped != null && TonePackCatalog.canonicalUuid(mapped) in validIds) {
                    nextSelectedId = TonePackCatalog.canonicalUuid(mapped)
                    needsPersist = true
                } else if (nextSelectedId !in validIds) {
                    nextSelectedId = TonePackCatalog.PRESET_JROCK_ID
                    needsPersist = true
                }
            } else {
                nextSelectedId = TonePackCatalog.PRESET_JROCK_ID
                needsPersist = true
            }

            val (remappedArrangements, arrChanged) = remapLegacyArrangementPresetIds(loaded.arrangementsByTrackId)
            if (arrChanged) needsPersist = true

            // v1.4.5 one-time I/O migration: v1.4.3/v1.4.4 defaulted USB capture to
            // UNPROCESSED, which triggers a +20..30 dB MEMS gain + -0.5 dBFS soft-limiter
            // on OnePlus/Oplus/Qualcomm USB HALs (forcing users to dial -18..-30 dB trim).
            // Migrate saved UNPROCESSED -> AUTO (now USB-clean GENERIC first) and restore
            // extreme workaround pads (<= -18 dB) back to 0 dB once.
            var migratedIo = loaded.ioSettings
            if (migratedIo.ioMigrationVersion < ToneIOSettings.CURRENT_IO_MIGRATION_VERSION) {
                val hadBrokenUnproc = migratedIo.inputPreset == AndroidInputPreset.UNPROCESSED
                val nextPreset = if (hadBrokenUnproc) AndroidInputPreset.AUTO else migratedIo.inputPreset
                val nextGainDb = if (
                    migratedIo.inputGainDb <= -18f &&
                    (hadBrokenUnproc || migratedIo.inputPreset == AndroidInputPreset.AUTO)
                ) {
                    0f
                } else {
                    migratedIo.inputGainDb
                }
                migratedIo = migratedIo.copy(
                    inputPreset = nextPreset,
                    inputGainDb = nextGainDb,
                    ioMigrationVersion = ToneIOSettings.CURRENT_IO_MIGRATION_VERSION,
                )
                needsPersist = true
            }

            state = loaded.copy(
                version = ToneStoreSnapshot.CURRENT_VERSION,
                presets = canonicalPresets,
                ioSettings = migratedIo,
                selectedPresetId = nextSelectedId,
                arrangementsByTrackId = remappedArrangements,
            )
            if (needsPersist) {
                persistLocked()
            }
        } else {
            state = ToneStoreSnapshot()
        }
    }

    // MARK: - Read API

    val presets: List<TonePreset>
        get() = lock.withLock { state.presets }

    val builtInPresets: List<TonePreset>
        get() = lock.withLock { state.presets.filter { it.isBuiltIn } }

    val customPresets: List<TonePreset>
        get() = lock.withLock { state.presets.filter { !it.isBuiltIn } }

    val customAssets: List<ToneAssetDescriptor>
        get() = lock.withLock { state.customAssets }

    val ioSettings: ToneIOSettings
        get() = lock.withLock { state.ioSettings }

    val selectedPresetId: String?
        get() = lock.withLock { state.selectedPresetId }

    val arrangements: List<SongToneArrangement>
        get() = lock.withLock {
            state.arrangementsByTrackId.values.sortedByDescending { it.updatedAtEpochMs }
        }

    val allAssets: List<ToneAssetDescriptor>
        get() = TonePackCatalog.allBuiltInAssets + customAssets

    fun arrangement(trackId: String): SongToneArrangement? =
        lock.withLock { state.arrangementsByTrackId[trackId] }

    fun saveArrangement(arrangement: SongToneArrangement) {
        if (arrangement.trackId.isBlank()) return
        val updated = arrangement.sanitized().copy(updatedAtEpochMs = System.currentTimeMillis())
        mutate { s ->
            val next = s.arrangementsByTrackId.toMutableMap()
            next[updated.trackId] = updated
            s.copy(arrangementsByTrackId = next)
        }
    }

    fun deleteArrangement(trackId: String) {
        mutate { s ->
            if (trackId !in s.arrangementsByTrackId) return@mutate s
            val next = s.arrangementsByTrackId.toMutableMap()
            next.remove(trackId)
            s.copy(arrangementsByTrackId = next)
        }
    }

    fun preset(id: String): TonePreset? {
        val norm = TonePackCatalog.canonicalUuid(id)
        return lock.withLock {
            state.presets.firstOrNull { TonePackCatalog.canonicalUuid(it.id) == norm }
        }
    }

    fun asset(id: String): ToneAssetDescriptor? {
        TonePackCatalog.builtInAsset(id)?.let { return it }
        return lock.withLock { state.customAssets.firstOrNull { it.id == id } }
    }

    /** Resolves the physical disk [File] for a cached or imported tone asset (null for bundled assets). */
    fun resolveCustomFile(asset: ToneAssetDescriptor): File? = when (val src = asset.source) {
        is ToneAssetSource.Bundled -> null
        is ToneAssetSource.Cached -> {
            val sub = if (asset.kind == ToneAssetKind.IR) "ir" else "nam"
            val f = File(File(cacheRootDir, sub), sanitizeFileName(src.fileName))
            f.takeIf { it.isFile }
        }
        is ToneAssetSource.Imported -> {
            val sub = if (asset.kind == ToneAssetKind.IR) "ir" else "nam"
            val f = File(File(cacheRootDir, sub), sanitizeFileName(src.fileName))
            f.takeIf { it.isFile }
        }
    }

    /** Resolves the cached hardware gear photo thumbnail [File] (if present). */
    fun imageFile(asset: ToneAssetDescriptor): File? {
        val fileName = asset.imageFileName.nonBlankOrNull() ?: return null
        val f = File(File(cacheRootDir, "img"), sanitizeFileName(fileName))
        return f.takeIf { it.isFile }
    }

    // MARK: - Mutations

    fun selectPreset(id: String) {
        val norm = TonePackCatalog.canonicalUuid(id)
        mutate { it.copy(selectedPresetId = norm) }
    }

    /**
     * Saves a custom preset (creating or updating it). Built-in factory presets are strictly
     * read-only and cannot be modified in place (returns `false` even if `isBuiltIn` is spoofed).
     */
    fun savePreset(preset: TonePreset, select: Boolean = true): Boolean {
        if (preset.isBuiltIn || TonePackCatalog.isAnyKnownBuiltInPresetId(preset.id)) {
            return false
        }
        val canonicalId = parseValidUuidOrNull(preset.id)
            ?: UUID.randomUUID().toString().uppercase(Locale.ROOT)
        if (TonePackCatalog.isAnyKnownBuiltInPresetId(canonicalId)) {
            return false
        }
        val updated = preset.copy(
            id = canonicalId,
            isBuiltIn = false,
            updatedAtEpochMs = System.currentTimeMillis(),
        )
        return lock.withLock {
            val list = state.presets.toMutableList()
            val idx = list.indexOfFirst { TonePackCatalog.canonicalUuid(it.id) == canonicalId }
            if (idx >= 0) {
                if (list[idx].isBuiltIn) return@withLock false
                list[idx] = updated
            } else {
                list.add(updated)
            }
            state = state.copy(
                presets = list,
                selectedPresetId = if (select) updated.id else state.selectedPresetId,
            )
            persistLocked()
            true
        }
    }

    fun duplicatePreset(preset: TonePreset, newName: String): TonePreset {
        val copy = preset.copy(
            id = UUID.randomUUID().toString().uppercase(Locale.ROOT),
            name = newName.nonBlankOrNull() ?: "${preset.name} Copy",
            isBuiltIn = false,
            updatedAtEpochMs = System.currentTimeMillis(),
            descriptionZh = if (preset.isBuiltIn) "" else preset.descriptionZh,
            descriptionEn = if (preset.isBuiltIn) "" else preset.descriptionEn,
            descriptionJa = if (preset.isBuiltIn) "" else preset.descriptionJa,
        )
        savePreset(copy, select = true)
        return copy
    }

    /** Renames a custom preset. Built-in presets are strictly read-only. */
    fun renamePreset(id: String, newName: String): Boolean {
        val trimmed = newName.nonBlankOrNull() ?: return false
        if (TonePackCatalog.isAnyKnownBuiltInPresetId(id)) return false
        val norm = TonePackCatalog.canonicalUuid(id)
        return lock.withLock {
            val list = state.presets.toMutableList()
            val idx = list.indexOfFirst { TonePackCatalog.canonicalUuid(it.id) == norm }
            if (idx < 0 || list[idx].isBuiltIn) return@withLock false
            list[idx] = list[idx].copy(name = trimmed, updatedAtEpochMs = System.currentTimeMillis())
            state = state.copy(presets = list)
            persistLocked()
            true
        }
    }

    fun resetBuiltInPreset(id: String): TonePreset? = TonePackCatalog.builtInPreset(id)

    /** Deletes a custom preset. Built-in presets are strictly read-only and protected. */
    fun deletePreset(id: String): Boolean {
        if (TonePackCatalog.isAnyKnownBuiltInPresetId(id)) return false
        val norm = TonePackCatalog.canonicalUuid(id)
        return lock.withLock {
            if (state.presets.size <= 1) return@withLock false
            val list = state.presets.toMutableList()
            val idx = list.indexOfFirst { TonePackCatalog.canonicalUuid(it.id) == norm }
            if (idx < 0 || list[idx].isBuiltIn) return@withLock false
            list.removeAt(idx)
            val nextSelected = if (state.selectedPresetId?.let(TonePackCatalog::canonicalUuid) == norm) {
                list.firstOrNull()?.id
            } else {
                state.selectedPresetId
            }
            state = state.copy(presets = list, selectedPresetId = nextSelected)
            persistLocked()
            true
        }
    }

    fun updateIOSettings(transform: (ToneIOSettings) -> ToneIOSettings) {
        mutate { it.copy(ioSettings = transform(it.ioSettings)) }
    }

    // MARK: - Local Import & TONE3000 Cache Registration

    fun saveAssetImage(
        data: ByteArray,
        assetIds: List<String>,
        fileKey: String? = null,
        remoteUrl: String? = null,
    ): File? {
        if (data.isEmpty() || data.size > 8 * 1024 * 1024) return null
        val firstId = assetIds.firstOrNull() ?: return null
        val imgDir = File(cacheRootDir, "img").apply { mkdirs() }
        val fileName = "${sanitizeFileName(fileKey ?: firstId)}.img"
        val dst = File(imgDir, fileName)
        val idSet = assetIds.toSet()
        return runCatching {
            writeAtomically(dst, data)
            mutate { s ->
                val updated = s.customAssets.map { a ->
                    if (a.id in idSet) {
                        a.copy(
                            imageFileName = fileName,
                            remoteImageUrl = remoteUrl ?: a.remoteImageUrl,
                        )
                    } else {
                        a
                    }
                }
                s.copy(customAssets = updated)
            }
            dst
        }.getOrNull()
    }

    fun saveAssetImage(data: ByteArray, assetId: String, remoteUrl: String? = null): File? =
        saveAssetImage(data, listOf(assetId), fileKey = assetId, remoteUrl = remoteUrl)

    fun saveAssetData(
        data: ByteArray,
        suggestedFileName: String,
        name: String,
        author: String,
        kind: ToneAssetKind,
        architecture: String,
        sampleRate: Double = 48_000.0,
        inputLevelDbu: Double? = null,
        toneId: String? = null,
        modelId: String? = null,
        summary: String = "",
        remoteImageUrl: String? = null,
        familyId: String? = null,
        familyName: String? = null,
        stageLabel: String? = null,
        stageOrder: Int = 0,
    ): ToneAssetDescriptor {
        val ext = if (kind == ToneAssetKind.IR) "wav" else "nam"
        val baseSanitized = sanitizeFileName(suggestedFileName)
        val stem = baseSanitized.substringBeforeLast('.', baseSanitized)
        val digestHex = ToneInterchange.sha256Hex(data).take(12)
        val uniqueTag = ToneStableHash.fnv1a64Hex("${toneId.orEmpty()}|${modelId.orEmpty()}|$name|$digestHex").take(8)
        val safeName = "${stem.ifEmpty { "tone" }}_$uniqueTag.$ext"
        val subDir = if (kind == ToneAssetKind.IR) "ir" else "nam"
        val targetDir = File(cacheRootDir, subDir).apply { mkdirs() }
        val dst = File(targetDir, safeName)
        writeAtomically(dst, data)

        val id = if (toneId != null) "t3k.$toneId.${modelId ?: uniqueTag}" else "import.$uniqueTag"
        val source = if (toneId != null) {
            ToneAssetSource.Cached(fileName = safeName, toneId = toneId, modelId = modelId)
        } else {
            ToneAssetSource.Imported(fileName = safeName)
        }
        val resolvedFamilyId = familyId.nonBlankOrNull() ?: toneId?.let { "tone3000.$it" }

        val descriptor = ToneAssetDescriptor(
            id = id,
            name = name.nonBlankOrNull() ?: stem,
            author = author.nonBlankOrNull() ?: "Imported",
            kind = kind,
            architecture = architecture,
            source = source,
            sampleRate = sampleRate,
            inputLevelDbu = inputLevelDbu,
            tags = if (toneId != null) listOf("TONE3000") else listOf("Imported"),
            summaryZh = summary,
            summaryEn = summary,
            summaryJa = summary,
            remoteImageUrl = remoteImageUrl,
            familyId = resolvedFamilyId,
            familyName = familyName.nonBlankOrNull(),
            stageLabel = stageLabel.nonBlankOrNull(),
            stageOrder = stageOrder,
        )
        mutate { s ->
            val nextAssets = ArrayList<ToneAssetDescriptor>(s.customAssets.size + 1)
            nextAssets.add(descriptor)
            s.customAssets.filterTo(nextAssets) { it.id != descriptor.id }
            s.copy(customAssets = nextAssets)
        }
        return descriptor
    }

    fun removeCustomAsset(id: String) {
        var fileToDelete: File? = null
        var imageToDelete: File? = null
        mutate { s ->
            val idx = s.customAssets.indexOfFirst { it.id == id }
            if (idx < 0) return@mutate s
            val remainingAssets = s.customAssets.toMutableList()
            val removed = remainingAssets.removeAt(idx)
            val img = removed.imageFileName.nonBlankOrNull()
            if (img != null && remainingAssets.none { it.imageFileName == img }) {
                imageToDelete = File(File(cacheRootDir, "img"), sanitizeFileName(img))
            }
            when (val src = removed.source) {
                is ToneAssetSource.Cached -> {
                    val sub = if (removed.kind == ToneAssetKind.IR) "ir" else "nam"
                    fileToDelete = File(File(cacheRootDir, sub), sanitizeFileName(src.fileName))
                }
                is ToneAssetSource.Imported -> {
                    val sub = if (removed.kind == ToneAssetKind.IR) "ir" else "nam"
                    fileToDelete = File(File(cacheRootDir, sub), sanitizeFileName(src.fileName))
                }
                is ToneAssetSource.Bundled -> Unit
            }
            val cleanedPresets = s.presets.map { p ->
                if (p.isBuiltIn) {
                    p
                } else {
                    p.copy(
                        ampNamAssetId = if (p.ampNamAssetId == id) null else p.ampNamAssetId,
                        pedalNamAssetId = if (p.pedalNamAssetId == id) null else p.pedalNamAssetId,
                        cabIrAssetId = if (p.cabIrAssetId == id) null else p.cabIrAssetId,
                    )
                }
            }
            s.copy(customAssets = remainingAssets, presets = cleanedPresets)
        }
        runCatching { fileToDelete?.delete() }
        runCatching { imageToDelete?.delete() }
    }

    /** Total disk bytes used by downloaded / imported `.nam`, `.wav`, and gear thumbnail files. */
    fun cacheSizeBytes(): Long {
        if (!cacheRootDir.exists()) return 0L
        var total = 0L
        fun walk(dir: File) {
            val children = dir.listFiles() ?: return
            for (child in children) {
                if (child.isDirectory) walk(child) else if (child.isFile) total += child.length()
            }
        }
        walk(cacheRootDir)
        return total
    }

    /** Blocks until all queued asynchronous JSON writes have finished flushing to disk. */
    fun flush() {
        runCatching { saveExecutor.submit {}.get() }
    }

    // MARK: - Persistence Helpers

    private fun mutate(transform: (ToneStoreSnapshot) -> ToneStoreSnapshot) {
        lock.withLock {
            state = transform(state)
            persistLocked()
        }
    }

    private fun persistLocked() {
        val target = file ?: return
        val snap = state
        saveExecutor.execute {
            runCatching {
                target.parentFile?.mkdirs()
                val encoded = json.encodeToString(snap).toByteArray(Charsets.UTF_8)
                writeAtomically(target, encoded)
            }
        }
    }

    companion object {
        fun defaultStoreFile(filesDir: File): File =
            File(File(filesDir, "tone"), "tone_presets.json")

        fun defaultCacheRootDir(filesDir: File): File =
            File(File(filesDir, "tone"), "cache")

        /** Strips path separators and unsafe characters to guarantee zero path traversal. */
        fun sanitizeFileName(raw: String): String {
            val base = raw.replace('\\', '/').substringAfterLast('/')
            val sb = StringBuilder(base.length)
            for (ch in base) {
                if (ch.isLetterOrDigit() || ch == '.' || ch == '_' || ch == '-' || ch == ' ') {
                    sb.append(ch)
                } else {
                    sb.append('_')
                }
            }
            val cleaned = sb.toString().trim { it == '.' || it == ' ' }
            return if (cleaned.isEmpty()) "tone_asset" else cleaned.take(80)
        }

        internal fun writeAtomically(target: File, bytes: ByteArray) {
            target.parentFile?.mkdirs()
            val tmp = File(target.parentFile, "${target.name}.tmp.${System.nanoTime()}")
            tmp.writeBytes(bytes)
            if (!tmp.renameTo(target)) {
                target.writeBytes(bytes)
                tmp.delete()
            }
        }

        internal fun remapLegacyAssetIds(presets: List<TonePreset>): Pair<List<TonePreset>, Boolean> {
            var changed = false
            val out = presets.map { p ->
                var next = p
                p.ampNamAssetId?.let { id ->
                    TonePackCatalog.migratedLegacyAssetId(id)?.let { mapped ->
                        next = next.copy(ampNamAssetId = mapped)
                        changed = true
                    }
                }
                p.pedalNamAssetId?.let { id ->
                    TonePackCatalog.migratedLegacyAssetId(id)?.let { mapped ->
                        next = next.copy(pedalNamAssetId = mapped)
                        changed = true
                    }
                }
                p.cabIrAssetId?.let { id ->
                    TonePackCatalog.migratedLegacyAssetId(id)?.let { mapped ->
                        next = next.copy(cabIrAssetId = mapped)
                        changed = true
                    }
                }
                next
            }
            return out to changed
        }

        internal fun remapLegacyArrangementPresetIds(
            arrangements: Map<String, SongToneArrangement>,
        ): Pair<Map<String, SongToneArrangement>, Boolean> {
            var changed = false
            val out = LinkedHashMap<String, SongToneArrangement>(arrangements.size)
            for ((trackId, rawArr) in arrangements) {
                var arr = rawArr
                var arrChanged = false
                arr.defaultPresetId?.let { defId ->
                    TonePackCatalog.migratedLegacyPresetId(defId)?.let { mapped ->
                        val name = TonePackCatalog.builtInPreset(mapped)?.name ?: arr.defaultPresetName
                        arr = arr.copy(defaultPresetId = mapped, defaultPresetName = name)
                        arrChanged = true
                    }
                }
                val newSections = arr.sections.map { sec ->
                    val mapped = sec.presetId?.let(TonePackCatalog::migratedLegacyPresetId)
                    if (mapped != null) {
                        arrChanged = true
                        val name = TonePackCatalog.builtInPreset(mapped)?.name ?: sec.presetName
                        sec.copy(presetId = mapped, presetName = name)
                    } else {
                        sec
                    }
                }
                if (arrChanged) {
                    arr = arr.copy(sections = newSections)
                    changed = true
                }
                out[trackId] = arr
            }
            return out to changed
        }
    }
}
